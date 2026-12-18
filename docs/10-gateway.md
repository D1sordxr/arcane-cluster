# 10. Gateway API, Traefik и точка входа Tailscale

Трафик к веб-приложениям идёт внутри tailnet через три звена:

    браузер (tailnet)
      │  HTTPS :443  (и :8443 для listener alt)
      ▼
    tailscale serve на воркере (TLS Let's Encrypt на <WORKER_NAME>.<tailnet>.ts.net)
      │  HTTP 127.0.0.1:30080  (и :30081)
      ▼
    Traefik v3 (Gateway API: traefik/traefik-gateway)
      │  HTTPRoute в namespace приложения
      ▼
    Service → поды приложения

Почему выбраны именно Traefik v3 + Gateway API и `NodePort` + `tailscale serve`
(а не `ingress-nginx` и не MetalLB) — см. [decisions](decisions.md#traefik-v3--gateway-api-а-не-ingress-nginx).

## 1. CRD Gateway API

Установить вендоренные CRD (`v1.7.0`, канал `standard`):

    ./platform/gateway-api/_apply.sh

Внутри используется `kubectl apply --server-side`: CRD `httproutes.gateway.networking.k8s.io`
весит больше 400 КБ и не помещается в аннотацию `last-applied-configuration`
(лимит 256 КБ у клиентского `apply`). После применения скрипт ждёт статуса
`Established` у ключевых CRD.

Обновить версию CRD:

    VERSION=v1.7.1 ./platform/gateway-api/load-crds.sh

Проверка:

    kubectl --context <KUBE_CONTEXT> get crd | grep gateway.networking.k8s.io

## 2. Traefik v3

Установить контроллер (версия чарта прибита — `43.3.1`, Traefik `v3.8.2`):

    ./platform/helm/traefik.sh

### Что в values и зачем

Файл `platform/helm/values/traefik.yaml`:

- **Только Gateway API.** `providers.kubernetesGateway.enabled: true`, а
  устаревший `Ingress`, Traefik CRD и дашборд выключены. Чарт создаёт
  `GatewayClass` `traefik` и `Gateway` `traefik-gateway` в namespace `traefik`.
- **Два listener'а с доступом из любых namespace (`from: All`):**
  - `web` — порт контейнера `8000`, `NodePort 30080` (основной origin на `:443`);
  - `alt` — порт контейнера `8001`, `NodePort 30081` (дополнительный порт `:8443`
    для сервисов, которым нужен корень `/` без перезаписи пути, например
    S3-совместимое хранилище и presigned PUT).
- **`ports.websecure.enabled: false`.** TLS терминирует `tailscale serve` на
  ноде, внутри кластера до Traefik идёт локальный HTTP.
- **`forwardedHeaders.trustedIPs`.** Доверие к `127.0.0.1/32`, `10.0.0.0/8` и
  `100.64.0.0/10` (SNAT `kube-proxy` и адреса Tailscale), чтобы Traefik
  сохранял `X-Forwarded-Proto: https` и `X-Forwarded-For` от `tailscale serve`,
  а не перезаписывал протокол на `http`.
- **Таймауты и размер тела.** `readTimeout: 0s`, `writeTimeout: 0s`,
  `idleTimeout: 180s` на обоих entrypoint'ах. Долгие WebSocket-соединения
  (с heartbeat-пингами со стороны приложения) и загрузки файлов от 10 МБ и
  больше не обрываются по таймауту; жёсткого лимита на размер тела запроса
  нет ни у `tailscale serve`, ни у Traefik по умолчанию. Заголовки
  `Upgrade: websocket`, `Origin` и `X-Request-ID` проходят без изменений.
- **`service.spec.type: NodePort`.** Фиксированные порты `30080` и `30081`,
  совместимые с rolling update на одном воркере.

Проверка:

    kubectl --context <KUBE_CONTEXT> get pods,svc,gateway -n traefik
    kubectl --context <KUBE_CONTEXT> get gatewayclass

Под `traefik-*` в `1/1 Running`, у `traefik-gateway` `PROGRAMMED: True`, у
сервиса `traefik` тип `NodePort` с портами `80:30080/TCP` и `8081:30081/TCP`.

## 3. Публикация через `tailscale serve`

Перед настройкой убедитесь, что в админке Tailscale включён HTTPS
(DNS → HTTPS Certificates) и `tailscale status --json | jq '.CertDomains'`
на воркере возвращает домен ноды.

На **воркере** (`WORKER_NAME`, где работает под Traefik — трафик идёт
локально без лишнего VXLAN-перехода через control-plane):

    sudo tailscale serve --bg --https=443 http://127.0.0.1:30080

Если приложению нужен второй HTTPS-порт (например, для S3-совместимого
хранилища с presigned URL от корня `/`):

    sudo tailscale serve --bg --https=8443 http://127.0.0.1:30081

Проверка на воркере:

    tailscale serve status

Конфигурация `tailscale serve` сохраняется `tailscaled` и переживает
перезагрузку ноды. Сбросить её целиком: `sudo tailscale serve reset`.

Проверка с рабочей машины (внутри tailnet):

    curl -i https://<WORKER_NAME>.<tailnet>.ts.net/

Ожидаемо: валидный TLS-сертификат Let's Encrypt и ответ `404 page not found`
от Traefik (пока в кластере нет ни одного `HTTPRoute`).

## 4. Как приложение публикует маршруты

Приложение создаёт `HTTPRoute` в **своём** namespace и ссылается на общий
`Gateway` с указанием `sectionName` (`web` для `:443`, `alt` для `:8443`).
Если `sectionName` не указать, маршрут прикрепится сразу к обоим listener'ам.

    apiVersion: gateway.networking.k8s.io/v1
    kind: HTTPRoute
    metadata:
      name: app
      namespace: my-app
    spec:
      parentRefs:
        - name: traefik-gateway
          namespace: traefik
          sectionName: web
      rules:
        - matches:
            - path:
                type: PathPrefix
                value: /api
          backendRefs:
            - name: backend
              port: 8080
        - matches:
            - path:
                type: PathPrefix
                value: /
          backendRefs:
            - name: frontend
              port: 80

Поле `hostnames` можно не указывать — маршрут примет любой хост на выбранном
listener'е, и в репозитории приложения не придётся хранить имя tailnet.
Если `hostnames` всё же задаётся, в Gateway API указывается имя без порта
(`<WORKER_NAME>.<tailnet>.ts.net`), в том числе для listener `alt` (`:8443`).
