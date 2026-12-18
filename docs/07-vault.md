# 7. Vault

Vault работает в `standalone`-режиме с хранением данных на PVC
(`storage "file"`, класс `local-path-retain`). Секреты, политики и роли
переживают рестарт пода и перезагрузку ноды. Почему выбран `standalone`, а
не `dev` и не HA — см. [decisions](decisions.md#vault-в-standalone-режиме-file--pvc-а-не-dev-и-не-ha).

## Установка

    ./platform/helm/vault.sh

Скрипт запускается с рабочей машины. Внутри:

- `upgrade --install` вместо `install` — скрипт можно перезапускать;
- `--version 0.35.0` — версия чарта прибита;
- `-f values/vault.yaml` — `standalone`-режим, PVC `1Gi` в классе
  `local-path-retain`, `persistentVolumeClaimRetentionPolicy: Retain` и
  выключенный инжектор;
- **без `--wait`**: новый или перезапущенный `standalone`-под стартует
  неинициализированным/запечатанным (`0/1 Running`), потому что readiness
  probe дёргает `vault status`, а тот возвращает код `2` (`sealed`), пока
  Vault не распечатан. Поэтому скрипт ждёт фазы `Running`, печатает статус
  пода/PVC и вывод `vault status`.

Если раньше на кластере стоял Vault в `dev`-режиме, перед переходом на
`standalone` нужно удалить старый релиз (у `StatefulSet` поле
`volumeClaimTemplates` неизменяемо):

    helm --kube-context <KUBE_CONTEXT> uninstall vault -n vault

Проверка после установки:

    kubectl --context <KUBE_CONTEXT> get pods,pvc -n vault -o wide

`vault-0` в `0/1 Running`, PVC `data-vault-0` в статусе `Bound` на классе
`local-path-retain`. Пода `vault-agent-injector` быть не должно.

## Инициализация (один раз)

На свежеустановленном Vault — с рабочей машины, убедившись в контексте
`KUBE_CONTEXT` (`vault-init.json` в `.gitignore`):

    kubectl --context <KUBE_CONTEXT> exec -n vault vault-0 -- \
        vault operator init -key-shares=3 -key-threshold=2 -format=json > vault-init.json
    chmod 600 vault-init.json

Схема `3 / 2` (три ключа Шамира, для распечатки нужны любые два) удобна для
homelab: достаточно компактно для ручного unseal и остаётся запас на потерю
одного ключа.

Сразу перенесите `unseal_keys_b64` (3 ключа) и `root_token` из
`vault-init.json` в менеджер паролей или зашифрованное хранилище вне
репозитория и удалите незашифрованный файл с диска:

    rm vault-init.json

Ключи распечатки и root-токен показываются **ровно один раз** при `init`.
Если потерять порог ключей, зашифрованные данные на PVC восстановить нельзя.

## Распечатка (unseal)

Выполняется сразу после `init`, а также после каждого перезапуска пода
`vault-0` или перезагрузки воркера. Введите два разных ключа Шамира
интерактивно (ключи не попадут в историю shell):

    kubectl --context <KUBE_CONTEXT> exec -it -n vault vault-0 -- vault operator unseal
    kubectl --context <KUBE_CONTEXT> exec -it -n vault vault-0 -- vault operator unseal

Проверка:

    kubectl --context <KUBE_CONTEXT> exec -n vault vault-0 -- vault status
    kubectl --context <KUBE_CONTEXT> get pods -n vault

Ожидаемо: `Initialized true`, `Sealed false`, `Storage Type file`, а
`vault-0` переходит в `1/1 Running`.

Пока Vault запечатан после ребута, уже синхронизированные `Secret` в
Kubernetes остаются на месте и приложения продолжают работать; паузится
только обновление секретов через ESO до момента `unseal`.

## Почему инжектор выключен

Он не используется: секреты доезжают через ESO. Но дело не только в лишнем
поде — с включённым инжектором повторный `helm upgrade` падает:

    conflict occurred while applying object /vault-agent-injector-cfg
    MutatingWebhookConfiguration: conflict with "vault-k8s" using
    .webhooks[name="vault.hashicorp.com"].clientConfig.caBundle

Причина — server-side apply. У каждого поля объекта в кластере записан
владелец, его видно в `metadata.managedFields`:

    kubectl get mutatingwebhookconfiguration vault-agent-injector-cfg \
        -o yaml --show-managed-fields | grep -A6 managedFields

Чарт создаёт вебхук с пустым `caBundle`. Затем под инжектора при старте
выпускает себе самоподписанный сертификат, сам вписывает его в этот же
объект и становится владельцем поля под именем `vault-k8s`. На следующем
`helm upgrade` Helm пытается вернуть полю шаблонное значение, API-сервер
видит чужого владельца и отказывает.

Это не баг, а защита: иначе установщик молча затирал бы то, что записал
контроллер. Общий класс проблемы — контроллер, который правит собственный
объект, против декларативного установщика. Встречается у всего, что
подкладывает себе CA-сертификаты.

Если инжектор уже был установлен, перед первым запуском с новыми values
убедись, что активен контекст `KUBE_CONTEXT`, и удали вебхук:

    kubectl --context <KUBE_CONTEXT> delete mutatingwebhookconfiguration vault-agent-injector-cfg

## KV v2 и Kubernetes auth

В `standalone`-режиме в контейнере уже задан `VAULT_ADDR=http://127.0.0.1:8200`,
но `VAULT_TOKEN` пуст. Скрипт `_run.sh` сверяет контекст, проверяет, что
Vault инициализирован и распечатан, и принимает токен из переменной
окружения `VAULT_TOKEN` или запрашивает его без эха в терминале:

    ./platform/vault/_run.sh

Токен передаётся внутрь `vault-0` через `stdin`, не попадает в аргументы
командной строки (`ps`), в логи apiserver и во временные файлы внутри пода.
vault CLI на рабочей машине не нужен, он есть в образе.

Отсюда разные шебанги, и это не небрежность: `_run.sh` — bash на хосте,
`auth-kubernetes.sh` — sh в образе Vault, где bash нет. По той же причине
в нём нет `pipefail`.

Что делает `auth-kubernetes.sh`:

`vault secrets enable -path=secret kv-v2` — монтирует KV v2, если `secret/`
ещё не существует (в `standalone`-режиме его изначально нет). Если путь уже
есть, скрипт проверяет по выводу `vault secrets list -detailed`, что это
именно KV v2, а при другом типе останавливается с ошибкой.

`vault auth enable kubernetes` — поднимает эндпоинт
`/v1/auth/kubernetes/login`. Обе проверки сначала сохраняют вывод CLI в
переменную: при ошибке Vault (например, sealed или неверный токен) `set -eu`
сразу останавливает скрипт, не пытаясь вызывать `enable`.

`vault write auth/kubernetes/config kubernetes_host=...` — адрес, по
которому Vault проверяет предъявленные токены через TokenReview API.
Больше ничего задавать не нужно: Vault живёт внутри кластера и берёт CA и
свой токен из `/var/run/secrets/kubernetes.io/serviceaccount/`. Право
спрашивать «кто это?» ему даёт ClusterRoleBinding на
`system:auth-delegator`, который поставил чарт.

Пишется секрет через `secret/...`, а в политиках и в ESO тот же секрет
адресуется как `secret/data/...`. Это KV v2: данные лежат на уровень
глубже, чем выглядит в CLI. Самая частая ошибка у потребителей.

Политики и роли здесь не создаются. Это часть приложения: оно знает свои
пути и свои ServiceAccount'ы. Кластер даёт механизм, приложение — правила.

## Направление доверия

Кубернетес здесь паспортный стол, которому Vault звонит проверить документ:

    ESO --login(role, jwt)--> Vault --TokenReview--> kubernetes.default.svc
                                |                          |
                                |<----- "это <ns>:<sa>" ---+
                                v
                       сверка с bound_service_account_*
                                |
    ESO <--- vault-токен с политикой роли ---+

Vault не доверяет токену. Vault доверяет издателю токена.

## Проверка

Через общий скрипт проверки платформы (с токеном проверит и mount'ы `secret/`
и `kubernetes/`, без токена — статус `initialized`/`unsealed` и PVC):

    VAULT_TOKEN=<токен> ./platform/_verify.sh

Либо напрямую в поде (войти через `vault login`, чтобы не светить токен в
аргументах):

    kubectl --context <KUBE_CONTEXT> exec -it -n vault vault-0 -- sh
    vault login
    vault status
    vault auth list
    vault secrets list -detailed

В `vault status` — `Initialized true`, `Sealed false`, `Storage Type file`;
в `vault auth list` — `kubernetes/`; в `vault secrets list -detailed` —
`secret/` с типом `kv` и `map[version:2]`.
