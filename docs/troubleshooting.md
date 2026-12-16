# Грабли

Каждый пункт: что видно, почему так, что делать.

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
`--skip-phases=remove-etcd-member`, см. [teardown](teardown.md).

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

**Лечение.** Открыть 8472/udp между нодами, см. [01-nodes](01-nodes.md#acl).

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

**Лечение.** Disable key expiry для обеих нод, см. [01-nodes](01-nodes.md).

## После перезагрузки ноды apiserver или etcd не стартуют

**Причина.** kubelet поднялся раньше `tailscaled`, адреса `100.x` ещё нет.

**Лечение.** Drop-in `nodes/20-after-tailscale.conf`.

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

## Vault: permission denied на secret/... при правильной политике

**Причина.** KV v2: в CLI путь `secret/x`, а в политике и в ESO он
`secret/data/x`.

**Лечение.** Политики писать с `data/`. Подсказка от самого Vault:
`vault kv get -output-curl-string secret/x`.

## kubectl apply не принимает ExternalSecret из примера

**Причина.** Пример под `external-secrets.io/v1beta1`, а чарт 2.x — это `v1`.

**Лечение.** Сверить `apiVersion`, схема — `kubectl explain externalsecret.spec`.
