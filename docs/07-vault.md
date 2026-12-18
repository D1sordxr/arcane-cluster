# 7. Vault

## Установка

    ./platform/helm/vault.sh

Скрипт запускается с рабочей машины. Внутри:

- `upgrade --install` вместо `install` — скрипт можно перезапускать;
  второй `install` упал бы с `cannot re-use a name that is still in use`;
- `--version 0.35.0` — версия чарта прибита;
- `-f values/vault.yaml` — dev-режим и выключенный инжектор, см. ниже;
- `--wait` — Helm ждёт готовности ресурсов, которые сам умеет отслеживать;
- `kubectl wait --for=condition=Ready pod/vault-0` — явное ожидание готовности
  пода. Чарт HashiCorp ставит у `StatefulSet` стратегию `OnDelete` (чтобы
  обновление чарта не перезапускало и не запечатывало Vault без команды), а
  для `StatefulSet` с `OnDelete` флаг Helm `--wait` не ждёт подов и сразу
  возвращает `deployed`, пока `vault-0` ещё в `ContainerCreating`. То же
  ожидание стоит в `platform/vault/_run.sh` перед `kubectl exec`.

Проверка:

    kubectl get pods -n vault -o wide

`vault-0` в `1/1 Running`. Пода `vault-agent-injector` быть не должно.

## Почему dev-режим

Боевой Vault стартует запечатанным и неинициализированным. Под встанет в
`Running 0/1` и останется там навсегда: readiness probe дёргает
`vault status`, а тот отвечает «sealed», пока не сделать
`vault operator init` и не распечатать ключами Шамира. Helm при этом
отчитается `deployed`: он следит за релизом, а не за здоровьем подов.

Dev-режим это снимает: Vault поднимается распечатанным, root-токен `root`,
хранилище в памяти. PVC не запрашивается вовсе.

Плата — состояние теряется при перезапуске пода, поэтому вся настройка
живёт в скриптах и воспроизводится за одну команду. Перевод в боевой режим
(init, unseal, хранилище на PVC) — в планах, см. README.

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

## Знакомство

    kubectl exec -n vault -it vault-0 -- sh

Внутри пода `VAULT_ADDR` и `VAULT_TOKEN` уже выставлены dev-режимом:

    vault status
    vault secrets list

В `vault status` два поля подтверждают всё сказанное выше: `Sealed false`
и `Storage Type inmem`.

Пишется секрет через `secret/...`, а в политиках и в ESO тот же секрет
адресуется как `secret/data/...`. Это KV v2: данные лежат на уровень
глубже, чем выглядит в CLI. Самая частая ошибка у потребителей.

## Kubernetes auth

    ./platform/vault/_run.sh

Скрипт с рабочей машины сверяет контекст, ждёт готовности `pod/vault-0` и
передаёт `auth-kubernetes.sh` в под через stdin (`kubectl exec -i ... -- sh`),
не оставляя временного файла внутри контейнера. vault CLI на рабочей машине
не нужен, он есть в образе.

Отсюда разные шебанги, и это не небрежность: `_run.sh` — bash на хосте,
`auth-kubernetes.sh` — sh в образе Vault, где bash нет. По той же причине
в нём нет `pipefail`.

Что делает `auth-kubernetes.sh`:

`vault secrets enable -path=secret kv-v2` — монтирует KV v2, если `secret/`
ещё не существует. Если путь уже есть, скрипт проверяет по выводу
`vault secrets list -detailed`, что это именно KV v2, а при другом типе
останавливается с ошибкой. В dev-режиме KV v2 уже включён; в боевом режиме
без этой строки пути `secret/` не будет.

`vault auth enable kubernetes` — поднимает эндпоинт
`/v1/auth/kubernetes/login`. Обе проверки сначала сохраняют вывод CLI в
переменную: при ошибке Vault (например, sealed или нет токена) `set -eu`
сразу останавливает скрипт, не пытаясь вызывать `enable`.

`vault write auth/kubernetes/config kubernetes_host=...` — адрес, по
которому Vault проверяет предъявленные токены через TokenReview API.
Больше ничего задавать не нужно: Vault живёт внутри кластера и берёт CA и
свой токен из `/var/run/secrets/kubernetes.io/serviceaccount/`. Право
спрашивать «кто это?» ему даёт ClusterRoleBinding на
`system:auth-delegator`, который поставил чарт.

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

    kubectl exec -n vault vault-0 -- vault auth list
    kubectl exec -n vault vault-0 -- vault secrets list -detailed

В первом списке `kubernetes/`, во втором `secret/` с типом `kv` и
`map[version:2]` в колонке `Options`.
