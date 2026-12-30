# Что кластер гарантирует потребителям

Репозитории приложений опираются только на то, что перечислено здесь.
Остальное — детали реализации, их можно менять без предупреждения.

| Что | Значение | Проверка |
|---|---|---|
| Контекст kubeconfig | `KUBE_CONTEXT` из `cluster.env` | `kubectl config current-context` |
| StorageClass по умолчанию | `local-path`, `WaitForFirstConsumer`, `Delete` | `kubectl get sc` |
| StorageClass с сохранением | `local-path-retain`, `WaitForFirstConsumer`, `Retain` | `kubectl get sc` |
| Адрес Vault изнутри кластера | `https://vault.vault.svc:8200` | `kubectl get svc -n vault vault` |
| Публичный CA Vault (TLS) | `ConfigMap` `vault/vault-ca`, ключ `ca.crt` (PEM) | `kubectl get cm -n vault vault-ca` |
| KV v2 | mount `secret/` | `vault secrets list` |
| Kubernetes auth | mount `kubernetes/` | `vault auth list` |
| ESO | API `external-secrets.io/v1` | `kubectl get crd \| grep external-secrets` |
| Reloader | аннотация `reloader.stakater.com/auto: "true"` на Deployment | `kubectl get pods -n reloader` |
| Метрики | `metrics.k8s.io/v1beta1` (`metrics-server`) | `kubectl top nodes` |
| Gateway API | `gateway.networking.k8s.io/v1`, `GatewayClass` `traefik`, `Gateway` `traefik/traefik-gateway` (`from: All`) | `kubectl get gateway -n traefik` |
| Внешний вход (TLS) | `https://<WORKER_NAME>.<tailnet>.ts.net` (`sectionName: web`, `NodePort 30080`, `tailscale serve --https=443`) и опционально `:8443` (`sectionName: alt`, `NodePort 30081`, `tailscale serve --https=8443`) | `tailscale serve status` на воркере |
| Контейнерные образы | внешний registry (`ghcr.io`), без локального registry в кластере | — |
| Сеть подов | `POD_SUBNET` из `cluster.env` | `kubectl get nodes -o jsonpath='{..podCIDR}'` |
| MTU сети подов | 1230 поверх Tailscale | `cat /run/flannel/subnet.env` на ноде |

## Вход для веб-приложений (Gateway API и TLS)

- **Обязательный доверенный HTTPS.** TLS терминирует `tailscale serve` на
  воркере сертификатом Let's Encrypt на MagicDNS-имя ноды (secure context
  для браузерных API и `Secure`-кук). Голый HTTP наружу не публикуется.
- **Изоляция маршрутов через `sectionName`.** Приложение привязывает
  `HTTPRoute` к `traefik/traefik-gateway` в своём namespace, указывая
  `sectionName: web` (основной origin на `:443`, единый хост для `/`, `/api`,
  `/ws` и т.д.) или `sectionName: alt` (отдельный HTTPS-порт `:8443` для
  сервисов, которым нужен корень `/` без перезаписи пути, например
  S3-совместимое хранилище с presigned PUT напрямую из браузера).
- **Заголовки.** `X-Forwarded-Proto: https`, `X-Forwarded-For`,
  `Upgrade: websocket`, `Origin` и `X-Request-ID` пробрасываются до бэкенда
  без искажений.
- **Размер тела и WebSocket-таймауты.** Ни `tailscale serve`, ни Traefik не
  накладывают жёсткого ограничения на размер тела запроса (загрузка файлов от
  10 МБ и больше проходит потоково). На обоих entrypoint'ах Traefik
  выставлены `readTimeout: 0s` и `writeTimeout: 0s`, `idleTimeout: 180s` —
  долгие WebSocket-соединения с периодическими ping/pong со стороны
  приложения не обрываются прокси.

## Контейнерные образы

Локального registry в кластере нет. Публичные образы тянутся напрямую из
внешнего registry (по умолчанию `ghcr.io`). Для приватных образов
приложение само хранит `dockerconfigjson` в Vault и доставляет
`imagePullSecret` в свой namespace через ESO.

## Чего кластер не делает

**Не создаёт namespace'ы приложений.** Их объявляет репозиторий приложения.

**Не пишет политики, роли и секреты в Vault.** Кластер включает KV и
kubernetes auth, дальше приложение само заводит политику на свои пути и роль,
которая связывает его ServiceAccount с этой политикой.

**Не хранит данные надёжно.** Том `local-path` живёт на одной ноде и
удаляется вместе с PVC. Подробно — [06-storage](06-storage.md).

## Vault (standalone + TLS)

Хранилище `file` на PVC (`local-path-retain`, `1Gi`): политики, роли и
секреты переживают перезапуск пода `vault-0` и перезагрузку ноды. После
перезапуска Vault стартует запечатанным (`0/1 Running`, `Sealed: true`) и
требует ручной распечатки двумя из трёх ключей Шамира (`vault operator
unseal`), см. [07-vault](07-vault.md#распечатка-unseal). Уже
синхронизированные Kubernetes `Secret` продолжают работать, пока Vault
запечатан.

Внутрикластерный транспорт Vault закрыт TLS (`https://vault.vault.svc:8200`)
с сертификатом, подписанным внутренним CA кластера. Публичный сертификат CA
лежит в `ConfigMap` `vault/vault-ca` под ключом `ca.crt`.

Namespaced `SecretStore` в ESO не позволяет указывать чужой namespace в
`caProvider`, поэтому потребительский репозиторий синхронизирует
`ConfigMap` `vault-ca` в свой namespace (через `./platform/vault/sync-ca.sh
<ns>` или копированием `vault/vault-ca`) и ссылается на него в `SecretStore`:

```yaml
spec:
  provider:
    vault:
      server: https://vault.vault.svc:8200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: vault-ca
        key: ca.crt
```

Подробности выпуска, продления сертификата и доставки CA — в
[07-vault](07-vault.md) и [08-eso-reloader](08-eso-reloader.md).

Проверить весь контракт кластера одной read-only командой:

    ./platform/_verify.sh
