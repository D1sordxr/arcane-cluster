# 7. Vault

Vault работает в `standalone`-режиме с хранением данных на PVC
(`storage "file"`, класс `local-path-retain`) и внутрикластерным TLS
(`https://vault.vault.svc:8200`). Секреты, политики и роли переживают
рестарт пода и перезагрузку ноды. Почему выбран `standalone` — см.
[decisions](decisions.md#vault-в-standalone-режиме-file--pvc-а-не-dev-и-не-ha),
почему TLS сделан лёгким PKI-скриптом без `cert-manager` — см.
[decisions](decisions.md#внутренний-pki-скрипт-для-tls-vault-а-не-cert-manager-и-не-csr-api).

## TLS-сертификат и CA

Перед установкой (или обновлением на TLS) выпускается внутренний корневой CA
и серверный сертификат Vault. На рабочей машине должен быть установлен
`openssl`, а активный контекст kubeconfig — совпадать с `KUBE_CONTEXT`:

    ./platform/vault/tls.sh

Скрипт идемпотентен: если `Secret/vault-ca` и `Secret/vault-tls` уже
существуют, повторный запуск ничего не перезаписывает. Внутри:

- генерирует корневой CA на ECDSA P-256 (`CN=arcane-cluster-vault-ca`, срок
  по умолчанию `VAULT_CA_DAYS=3650` дней) и сохраняет пару `ca.crt`/`ca.key`
  в `Secret` `vault/vault-ca` (этот Secret не монтируется ни в один под и
  используется только для продления серверного сертификата);
- публикует только публичный `ca.crt` в `ConfigMap` `vault/vault-ca` —
  канонический источник доверия для потребителей по [контракту](contract.md);
- генерирует серверный ключ и сертификат на ECDSA P-256 (срок по умолчанию
  `VAULT_TLS_DAYS=365` дней) со списком SAN: `vault`, `vault.vault`,
  `vault.vault.svc`, `vault.vault.svc.cluster.local`, `vault-0`,
  `vault-0.vault-internal`, `vault-0.vault-internal.vault.svc`,
  `vault-0.vault-internal.vault.svc.cluster.local`, `vault-internal`,
  `vault-internal.vault.svc`, `vault-internal.vault.svc.cluster.local`,
  `localhost`, `127.0.0.1`, `::1`;
- проверяет цепочку через `openssl verify` и кладёт `tls.crt`, `tls.key` и
  `ca.crt` в `Secret` `vault/vault-tls` (без приватного ключа CA).

Все временные файлы создаются в каталоге с `umask 077` и удаляются по
завершении скрипта; в рабочее дерево репозитория ключи не попадают.

Проверка:

    kubectl --context <KUBE_CONTEXT> get secret vault-ca vault-tls -n vault
    kubectl --context <KUBE_CONTEXT> get configmap vault-ca -n vault

Оба `Secret` и `ConfigMap` `vault-ca` существуют в namespace `vault`.

## Установка

    ./platform/helm/vault.sh

Скрипт запускается с рабочей машины. Внутри:

- проверяет наличие `Secret/vault-tls` и `ConfigMap/vault-ca` в namespace
  `vault`, чтобы не запустить под без сертификата;
- `upgrade --install` вместо `install` — скрипт можно перезапускать;
- `--version 0.35.0` — версия чарта прибита;
- `-f values/vault.yaml`:
  - `global.tlsDisable: false` — включает HTTPS в шаблонах чарта: в поде
    выставляются `VAULT_ADDR=https://127.0.0.1:8200` и
    `VAULT_API_ADDR=https://$(POD_IP):8200`, порт `8200` у `Service/vault` и
    контейнера получает имя `https`, а пробы используют `scheme: HTTPS`;
  - `server.extraVolumes` монтирует `Secret/vault-tls` read-only в
    `/vault/userconfig/vault-tls` с `defaultMode: 288` (`0440`, читаемо для
    группы `fsGroup: 1000` контейнера Vault);
  - `server.extraEnvironmentVars.VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt`
    — все вызовы `vault` CLI внутри `vault-0` проверяют сертификат по
    внутреннему CA без `-tls-skip-verify`;
  - `server.standalone.config` задаёт `listener "tcp"` с `tls_disable = 0`,
    `tls_cert_file`, `tls_key_file` и `storage "file"` на `/vault/data`;
  - `readinessProbe` ходит по HTTPS в `/v1/sys/health?standbyok=true` (код
    `200` только у распечатанного Vault, `501`/`503` — пока не инициализирован
    или запечатан);
  - `livenessProbe` ходит по HTTPS в
    `/v1/sys/health?standbyok=true&sealedcode=204&uninitcode=204`, чтобы
    kubelet не перезапускал `vault-0` в цикле, пока Vault ждёт ручного `init`
    или `unseal`;
  - PVC `1Gi` в классе `local-path-retain`,
    `persistentVolumeClaimRetentionPolicy: Retain` и выключенный инжектор;
- **без `--wait`**: новый или перезапущенный `standalone`-под стартует
  неинициализированным/запечатанным (`0/1 Running`). Скрипт ждёт фазы
  `Running`, сверяет `controller-revision-hash` пода с `updateRevision`
  `StatefulSet` и печатает статус пода/PVC и вывод `vault status`.

Чарт создаёт `StatefulSet` со стратегией обновления `OnDelete`: при
обновлении уже работающего Vault (например, при переходе с HTTP на TLS или
смене values) `helm upgrade` обновляет шаблон `StatefulSet` и `ConfigMap`, но
не пересоздаёт работающий под автоматически. Если `vault.sh` сообщает о
расхождении ревизий, пересоздайте под вручную и затем распечатайте его:

    kubectl --context <KUBE_CONTEXT> delete pod vault-0 -n vault

Если раньше на кластере стоял Vault в `dev`-режиме, перед переходом на
`standalone` нужно удалить старый релиз (у `StatefulSet` поле
`volumeClaimTemplates` неизменяемо):

    helm --kube-context <KUBE_CONTEXT> uninstall vault -n vault

Проверка после установки:

    kubectl --context <KUBE_CONTEXT> get pods,pvc,svc -n vault -o wide

`vault-0` в `0/1 Running`, PVC `data-vault-0` в статусе `Bound` на классе
`local-path-retain`, у `Service/vault` порт `8200` имеет имя `https`. Пода
`vault-agent-injector` быть не должно.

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

Ожидаемо: `Initialized true`, `Sealed false`, `Storage Type file` (запрос
идёт по `https://127.0.0.1:8200` с проверкой `VAULT_CACERT`), а `vault-0`
переходит в `1/1 Running`.

Пока Vault запечатан после ребута или обновления, уже синхронизированные
`Secret` в Kubernetes остаются на месте и приложения продолжают работать;
паузится только обновление секретов через ESO до момента `unseal`.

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

В контейнере `vault-0` уже заданы `VAULT_ADDR=https://127.0.0.1:8200` и
`VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt`, а `VAULT_TOKEN` пуст.
Скрипт `_run.sh` сверяет контекст, проверяет TLS-переменные пода и то, что
Vault инициализирован и распечатан, и принимает токен из переменной окружения
`VAULT_TOKEN` или запрашивает его без эха в терминале:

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

Кубернетес здесь паспортный стол, которому Vault звонит проверить документ, а
соединение между ESO и Vault защищено TLS с проверкой внутреннего CA:

    ESO --HTTPS login(role, jwt)--> Vault --HTTPS TokenReview--> kubernetes.default.svc
                                      |                                    |
                                      |<----------- "это <ns>:<sa>" -------+
                                      v
                             сверка с bound_service_account_*
                                      |
    ESO <---HTTPS vault-токен---------+

Vault не доверяет токену — Vault доверяет издателю токена. ESO не доверяет
сети — ESO проверяет сертификат Vault по `ConfigMap` `vault-ca`.

## Продление сертификата и ротация CA

Срок действия серверного сертификата — 365 дней; `./platform/_verify.sh`
выдаёт `WARN`, когда до истечения остаётся меньше 30 дней, и `FAIL`, если
сертификат истёк.

Продлить серверный сертификат тем же CA (потребительские `SecretStore` и
`ConfigMap` `vault-ca` менять не нужно):

    ./platform/vault/tls.sh --renew
    kubectl --context <KUBE_CONTEXT> delete pod vault-0 -n vault

После пересоздания пода распечатайте Vault двумя ключами Шамира и проверьте
платформу через `./platform/_verify.sh`.

Полная ротация корневого CA (по умолчанию нужен раз в 10 лет или при
компрометации `Secret/vault-ca`):

    ./platform/vault/tls.sh --rotate-ca
    ./platform/vault/sync-ca.sh <ns1> <ns2>
    kubectl --context <KUBE_CONTEXT> delete pod vault-0 -n vault

После пересоздания пода распечатайте Vault двумя ключами Шамира и убедитесь,
что `SecretStore` и `ExternalSecret` в потребительских namespace снова
синхронизируются (`SecretSynced=True`).

## Проверка

Через общий скрипт проверки платформы (проверит порт `https`, `Secret/vault-tls`,
`ConfigMap/vault-ca`, цепочку и срок сертификата, `vault status` по
`https://vault.vault.svc:8200`, а с токеном — mount'ы `secret/` и
`kubernetes/`):

    VAULT_TOKEN=<токен> ./platform/_verify.sh

Либо напрямую в поде (проверка строгого TLS по сервисному имени и вход без
передачи токена в аргументах):

    kubectl --context <KUBE_CONTEXT> exec -n vault vault-0 -- \
        vault status -address=https://vault.vault.svc:8200
    kubectl --context <KUBE_CONTEXT> exec -it -n vault vault-0 -- sh
    vault login
    vault auth list
    vault secrets list -detailed

В `vault status` — `Initialized true`, `Sealed false`, `Storage Type file`
без флага `-tls-skip-verify`; в `vault auth list` — `kubernetes/`; в
`vault secrets list -detailed` — `secret/` с типом `kv` и `map[version:2]`.
