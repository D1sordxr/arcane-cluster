# Грабли

Каждый пункт: что видно, почему так, что делать. Многое из этого ловит
`nodes/preflight.sh` ещё до `kubeadm init`.

## kubelet перезапускается каждые несколько секунд сразу после установки

**Причина.** Это не ошибка. До `kubeadm init` или `join` у kubelet нет
конфигурации, и он ждёт её в цикле перезапусков.

**Лечение.** Не нужно. Тревожиться стоит, если цикл продолжается после init.

## kubeadm init: timed out waiting for the condition, в журнале kubelet unknown service runtime.v1.RuntimeService

**Причина.** containerd с выключенным плагином CRI. Так бывает, когда
containerd поставлен вместе с Docker: его `config.toml` содержит
`disabled_plugins = ["cri"]`.

**Лечение.** Машина без Docker, либо перегенерировать конфиг containerd с
`SystemdCgroup = true`, см. [00-prerequisites](00-prerequisites.md#docker).

## После перезагрузки ноды kubelet не стартует, в журнале про swap

**Причина.** Swap выключили через `swapoff -a`, но он остался в
`/etc/fstab` и вернулся при загрузке.

**Лечение.** Закомментировать строку swap в `/etc/fstab`; это делает
`prepare.sh`, проверяет `preflight.sh`.

## Нода периодически уходит в NotReady и возвращается

**Причина.** Если нода — ноутбук, она засыпает от закрытой крышки или по
таймеру и выпадает из tailnet.

**Лечение.** `prepare.sh` на машине с батареей отключает реакцию на крышку и
сон, см. [00-prerequisites](00-prerequisites.md#ноутбук-в-роли-ноды).

## kubectl: connection refused 127.0.0.1:8080

**Причина.** У kubectl нет kubeconfig. Это не «apiserver лежит», а «мне не
сказали, куда ходить»: древнее умолчание на несуществующий небезопасный
порт.

**Лечение.** `~/.kube/config` или `KUBECONFIG`, см.
[02-kubeadm-init](02-kubeadm-init.md#kubectl-на-самой-ноде).

## Нода не регистрируется после init, в логах kubelet ошибки резолва

**Причина.** `CP_ENDPOINT` не резолвится на ноде. `kubeadm init` его не
резолвит, а только вписывает в сертификаты, зато kubelet по нему ходит.

**Лечение.** Строка в `/etc/hosts` до любых команд kubeadm, проверка
`getent hosts <CP_ENDPOINT>`.

## apiserver недоступен по эндпоинту с самой control-plane

**Причина.** Эндпоинт назван так же, как hostname ноды, а в `/etc/hosts`
есть `127.0.1.1 <hostname>`. Нода ходит в loopback, которого нет в SAN'ах
apiserver.

**Лечение.** Отдельное имя для эндпоинта, см. [01-nodes](01-nodes.md#имя-эндпоинта).

## После смены адреса ноды etcd не отвечает, kubeadm reset виснет

**Причина.** Сертификат etcd выписан на адрес ноды. `controlPlaneEndpoint`
на это не влияет.

**Лечение.** Стабильный адрес с самого начала (`advertiseAddress` в
`kubeadm.yaml`). Если уже случилось — reset с
`--skip-phases=remove-etcd-member` и очистка `/var/lib/etcd`, см.
[teardown](teardown.md).

## kubeadm init: /var/lib/etcd is not empty

**Причина.** При сносе control-plane с `--skip-phases=remove-etcd-member`
`kubeadm reset` не удаляет каталог `/var/lib/etcd` со старыми данными.

**Лечение.** Убедиться, что старый кластер действительно снесён, удалить
каталог `sudo rm -rf /var/lib/etcd` и повторить `kubeadm init`.

## Flannel на control-plane: CrashLoopBackOff, dial tcp 10.96.0.1:443: i/o timeout

**Причина.** CNI нужен API, чтобы поднять сеть, а ClusterIP `10.96.0.1`
работает благодаря сети. На воркере при этом всё нормально.

**Лечение.** `KUBERNETES_SERVICE_HOST` и `KUBERNETES_SERVICE_PORT` в
манифесте Flannel, их ставит `cni/render-flannel.sh`.

## Нода Ready, а сети нет

**Причина.** `Ready` означает только, что в `/etc/cni/net.d` лежит конфиг.
Кладёт его init-контейнер, которому API не нужен; сам flanneld при этом
может падать.

**Лечение.** Проверять под Flannel, `/run/flannel/subnet.env` и
`flannel.1`, см. [03-cni](03-cni.md#проверка-сети).

## Приложение случайно зависает, мелкие запросы ходят

**Причина.** Рассогласованный MTU: Flannel взял не тот интерфейс, и в
`subnet.env` 1450 вместо 1230. Крупные пакеты молча теряются.

**Лечение.** `--iface` в манифесте Flannel и замер границы через
`ping -M do`, см. [03-cni](03-cni.md#проверка-сети).

## Поды на разных нодах не видят друг друга, на одной ноде — видят

**Причина.** Не проходит VXLAN Flannel: 8472/udp между нодами закрыт ACL
tailnet или файрволом. Ноды при этом `Ready`, поды `Running`.

**Лечение.** Открыть 8472/udp между нодами, см. [00-prerequisites](00-prerequisites.md#acl).

## Сеть подов медленная, задержки в десятки миллисекунд

**Причина.** Tailscale не смог установить прямое соединение, и трафик идёт
через ретранслятор DERP.

**Лечение.** `tailscale ping <другая нода>` должен показывать
`via <адрес>:<порт>`, а не `via DERP`. Обычно мешает NAT или файрвол,
который режет UDP; `tailscale netcheck` показывает, что именно.

## join на control-plane: kubelet.conf already exists

**Причина.** Команда `join` выполнена не на той машине.

**Лечение.** Выполнять на воркере. Разные пользователи на нодах — хорошая
встроенная страховка: приглашение шелла сразу показывает, где ты.

## Через полгода нода выпала из кластера без видимой причины

**Причина.** Истёк ключ Tailscale (по умолчанию 180 дней).

**Лечение.** Disable key expiry для обеих нод, см. [00-prerequisites](00-prerequisites.md#ключи-без-срока).

## После перезагрузки ноды apiserver или etcd не стартуют

**Причина.** kubelet поднялся раньше `tailscaled`, адреса `100.x` ещё нет.

**Лечение.** Drop-in `nodes/20-after-tailscale.conf`, его ставит `prepare.sh`. Проверка — `preflight.sh`.

## Через год: x509: certificate has expired

**Причина.** kubeadm выписывает клиентские и серверные сертификаты на
год. `kubeadm upgrade` продлевает их сам, кластер без обновлений — нет.

**Лечение.** `sudo kubeadm certs check-expiration`, затем
`sudo kubeadm certs renew all` на control-plane и рестарт статических
подов. `admin.conf` после этого забрать заново.

## PVC висит в Pending

**Причина.** Либо нет StorageClass по умолчанию, либо так и должно быть:
при `WaitForFirstConsumer` том создаётся только после назначения пода на
ноду.

**Лечение.** `kubectl get sc` — у `local-path` должно стоять `(default)`.
Тревожиться, только если `Pending` держится после того, как под назначен.

## Под с томом не стартует: volume node affinity conflict

**Причина.** Том `local-path` прибит к ноде, а под уехал на другую.

**Лечение.** Это свойство локального хранилища, см.
[06-storage](06-storage.md#где-данные-лежат-физически).

## helm upgrade Vault: conflict with "vault-k8s" ... caBundle

**Причина.** Инжектор сам вписал сертификат в свой вебхук и стал владельцем
поля, server-side apply не даёт Helm его перезаписать.

**Лечение.** Инжектор выключен в values; если он уже стоял — удалить
`mutatingwebhookconfiguration vault-agent-injector-cfg`, см.
[07-vault](07-vault.md#почему-инжектор-выключен).

## vault/_run.sh сразу после helm/vault.sh: container not found ("vault")

**Причина.** Чарт Vault создаёт `StatefulSet` со стратегией обновления
`OnDelete`, а Helm `--wait` не ждёт готовности подов у `StatefulSet` с
`OnDelete` — релиз переходит в `deployed`, пока `vault-0` ещё в
`ContainerCreating`.

**Лечение.** `platform/helm/vault.sh` ждёт фазы `Running` у `pod/vault-0`, а
`platform/vault/_run.sh` проверяет `vault status` и `condition=Ready` перед
`exec`.

## vault-0 висит в 0/1 Running после установки или ребута ноды

**Причина.** В `standalone`-режиме Vault стартует неинициализированным (при
первом запуске) или запечатанным (`Sealed: true` после рестарта/ребута).
Readiness probe проверяет `vault status` и помечает под неготовым, пока
Vault запечатан.

**Лечение.** При первом запуске выполнить `vault operator init` и `unseal`,
после ребута — только `vault operator unseal` двумя ключами Шамира, см.
[07-vault](07-vault.md#распечатка-unseal).

## helm upgrade vault: Forbidden: updates to statefulset spec

**Причина.** При переходе с `dev`-режима на `standalone` в `StatefulSet`
добавляется `volumeClaimTemplates`, а Kubernetes запрещает менять это поле
у существующего `StatefulSet`.

**Лечение.** Удалить старый `dev`-релиз (`helm --kube-context <KUBE_CONTEXT>
uninstall vault -n vault`) и заново запустить `./platform/helm/vault.sh`.

## Vault: permission denied на secret/... при правильной политике

**Причина.** KV v2: в CLI путь `secret/x`, а в политике и в ESO он
`secret/data/x`.

**Лечение.** Политики писать с `data/`. Подсказка от самого Vault:
`vault kv get -output-curl-string secret/x`.

## После helm upgrade vault-0 всё ещё слушает HTTP или старый сертификат

**Причина.** `StatefulSet` чарта Vault использует `updateStrategy: OnDelete`,
поэтому `helm upgrade` обновляет шаблон `StatefulSet` и `ConfigMap`, но не
пересоздаёт уже запущенный под `vault-0`.

**Лечение.** Пересоздать под вручную и распечатать Vault двумя ключами
Шамира:

    kubectl --context <KUBE_CONTEXT> delete pod vault-0 -n vault

## Vault: Client sent an HTTP request to an HTTPS server

**Причина.** После включения TLS Vault принимает только HTTPS, но
потребительский `SecretStore` или локальная переменная `VAULT_ADDR` всё ещё
указывает на `http://vault.vault.svc:8200`.

**Лечение.** Обновить адрес на `https://vault.vault.svc:8200`, убедиться в
наличии `caProvider` / `VAULT_CACERT` и проверить статус `SecretStore`.

## Vault или ESO: x509: certificate signed by unknown authority

**Причина.** Сертификат Vault подписан внутренним CA кластера, а клиент не
получил `ca.crt` (не задан `VAULT_CACERT`, в `SecretStore` не указан
`caProvider` или в namespace потребителя отсутствует/устарел `ConfigMap`
`vault-ca`).

**Лечение.** Внутри `vault-0` проверить `VAULT_CACERT=/vault/userconfig/vault-tls/ca.crt`;
для потребительского namespace синхронизировать `ConfigMap` `vault-ca` через
`./platform/vault/sync-ca.sh <ns>` и подключить его в `SecretStore` через
`caProvider`, см. [08-eso-reloader](08-eso-reloader.md#подключение-secretstore-к-vault-по-tls).

## SecretStore: webhook отклоняет caProvider.namespace

**Причина.** В `external-secrets.io/v1` namespaced `SecretStore` может
ссылаться только на `ConfigMap` или `Secret` в своём namespace; кросс-namespace
поле `caProvider.namespace` разрешено только для `ClusterSecretStore`.

**Лечение.** Убрать `namespace` из `caProvider`, скопировать `ConfigMap`
`vault/vault-ca` в namespace приложения (`./platform/vault/sync-ca.sh <ns>`)
и ссылаться на локальный `ConfigMap` `vault-ca`.

## Через год: Vault TLS certificate has expired

**Причина.** Серверный сертификат Vault выписывается на 365 дней.
`./platform/_verify.sh` предупреждает за 30 дней до истечения.

**Лечение.** Продлить серверный сертификат тем же CA, пересоздать `vault-0`
и распечатать двумя ключами Шамира (потребительские `SecretStore` и
`ConfigMap` `vault-ca` менять не нужно), см.
[07-vault](07-vault.md#продление-сертификата-и-ротация-ca).

## kubectl apply не принимает ExternalSecret из примера

**Причина.** Пример под `external-secrets.io/v1beta1`, а чарт 2.x — это `v1`.

**Лечение.** Сверить `apiVersion`, схема — `kubectl explain externalsecret.spec`.

## too many open files или no space left on device при свободном диске

**Причина.** Нехватка `inotify`-лимитов ядра. На машинах с 2–4 GiB RAM
значение `fs.inotify.max_user_watches` по умолчанию порядка 20–30 тысяч, а
`max_user_instances` — 128; `kubelet`, `containerd`, контроллеры и поды
быстро его исчерпывают.

**Лечение.** Поднять лимиты через `sudo ./nodes/prepare.sh` (пишет
`262144` / `512` в `/etc/sysctl.d/k8s.conf`), проверка — `./nodes/preflight.sh`.

## kubectl apply на CRD Gateway API: metadata.annotations: Too long

**Причина.** CRD `httproutes.gateway.networking.k8s.io` больше 400 КБ и не
помещается в аннотацию `kubectl.kubernetes.io/last-applied-configuration`
(лимит 256 КБ у клиентского `apply`).

**Лечение.** Применять с `--server-side`: `platform/gateway-api/_apply.sh`
использует `kubectl apply --server-side -f standard-install.yaml`.

## Приложение за tailscale serve видит X-Forwarded-Proto: http вместо https

**Причина.** `tailscale serve` терминирует TLS и ходит в `NodePort` Traefik
по локальному HTTP, проставляя `X-Forwarded-Proto: https`. Если Traefik не
доверяет адресу `kube-proxy`/Tailscale в `forwardedHeaders.trustedIPs`, он
перезаписывает заголовок на `http`.

**Лечение.** Указать `127.0.0.1/32`, `10.0.0.0/8` и `100.64.0.0/10` в
`ports.<name>.forwardedHeaders.trustedIPs` (уже задано в
`platform/helm/values/traefik.yaml`).
