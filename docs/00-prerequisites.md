# 0. Что нужно до начала

## Перед началом

### Ноды — отдельные машины

Не рабочий компьютер. Снос кластера сбрасывает iptables целиком, kubelet
держит память под поды, тома `local-path` лежат в `/opt` на нодах.

### Docker

Удалять его не обязательно, но он ломает kubeadm незаметно. Docker ставит
containerd пакетом `containerd.io` и кладёт свой `/etc/containerd/config.toml`
с `disabled_plugins = ["cri"]`: самому Docker CRI не нужен. А kubelet
разговаривает с containerd только через CRI. В итоге `kubeadm init` ждёт
control-plane и падает по таймауту, а в журнале kubelet
`unknown service runtime.v1.RuntimeService`. Вдобавок Docker ставит политику
`FORWARD DROP` в iptables, которая мешает трафику подов.

Лечится отключением демона и перегенерацией конфига containerd, но для
чистоты лучше машина без Docker. `prepare.sh` откажется работать, если
`docker.service` или `docker.socket` активны или включены в автозапуск; если
пакеты Docker стоят, но оба юнита остановлены и отключены, скрипт выдаст
предупреждение и продолжит (`preflight.sh` в этом случае покажет `WARN`, а
при активном или включённом Docker — `FAIL`).

### containerd 2.x и cgroup v2

Kubernetes 1.36+ прекратил поддержку `containerd` 1.x и требует
`containerd` 2.0+, а с версии 1.35 kubelet по умолчанию отказывается
стартовать без cgroup v2. В Ubuntu 24.04 (`noble-updates`) пакет
`containerd` уже версии 2.2+, также подходит `containerd.io` 2.x. Оба
условия проверяют `prepare.sh` и `preflight.sh`.

### Swap

kubelet по умолчанию не стартует при включённом swap. `swapoff -a` действует
только до перезагрузки, поэтому swap убирается и из `/etc/fstab`; в Ubuntu
это обычно файл `/swap.img`. `prepare.sh` комментирует строку и оставляет
резервную копию, сам файл можно удалить руками.

Swap можно включить и осознанно, через настройки kubelet, но это отдельная
тема.

### Машины не клоны

Kubernetes отличает ноды друг от друга по hostname, MAC-адресу и
`product_uuid`. У машин, склонированных из одного образа, они могут
совпасть, и тогда установка ломается непредсказуемо. `preflight.sh` сверяет
hostname с `cluster.env` и печатает `product_uuid` — его нужно сравнить на
двух нодах.

### Ноутбук в роли ноды

Закрытая крышка или таймер сна усыпляют ноду: она выпадает из tailnet, а в
кластере становится `NotReady`. `prepare.sh`, если видит батарею, отключает
реакцию на крышку (вступает в силу после перезагрузки) и маскирует цели сна.
Вернуть сон:

    sudo systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target

### Две ноды — не HA

Один etcd и один apiserver: лёг control-plane — кластером нельзя управлять,
хотя поды на воркере продолжают работать. kubeadm вешает на control-plane
taint `node-role.kubernetes.io/control-plane:NoSchedule`, поэтому платформа
и приложения живут на воркере. Для двух нод это осознанный выбор:
control-plane не делит память с нагрузкой.

## Машины

Две машины с Debian или Ubuntu и systemd: control-plane и воркер. Здесь и
дальше их имена из `cluster.env.example`: `k8s-cp` и `k8s-w1`. Руками на них
ставятся только Tailscale и git, остальное делает `prepare.sh`.

## Tailscale

Установить и войти на обеих нодах и на рабочей машине —
[инструкция Tailscale](https://tailscale.com/download/linux), затем
`sudo tailscale up`. В админке включить MagicDNS: DNS → MagicDNS.

Все адреса в конфигурации — адреса Tailscale `100.x`, локальные адреса
машин не участвуют нигде. Почему —
[decisions](decisions.md#адреса-tailscale-а-не-локальные).

### Ключи без срока

Админка Tailscale → Machines → нода → ⋯ → Disable key expiry, для обеих нод.
По умолчанию ключ живёт 180 дней. Истечёт — нода выпадет из tailnet, и
кластер развалится без видимой причины.

### Адреса и имена

На каждой ноде:

    tailscale ip -4
    tailscale status --json | jq -r .Self.DNSName

Первое — это `CP_IP` или `WORKER_IP`. Второе на control-plane — `CP_DNS_NAME`,
без точки в конце (если `jq` не установлен, то же имя видно в админке
Tailscale → Machines или в `tailscale status`).

### Связность

    tailscale ping <другая нода>

Ожидаемо `pong ... via <адрес>:<порт>` — прямое соединение. `via DERP`
означает, что трафик идёт через ретранслятор Tailscale: кластер соберётся,
но сеть подов будет медленной. Обычно причина в NAT или файрволе, который
режет UDP; подробности покажет `tailscale netcheck`.

### ACL

С политикой tailnet по умолчанию («всё всем») ничего делать не нужно. Если
ACL настроены, должны быть открыты:

| Откуда | Куда | Порт | Зачем |
|---|---|---|---|
| воркер | control-plane | 6443/tcp | kubelet ходит в apiserver |
| обе ноды | обе ноды | 10250/tcp | apiserver ходит в kubelet за `logs`/`exec`, `metrics-server` собирает метрики с обеих нод |
| обе ноды | обе ноды | 8472/udp | VXLAN Flannel, вся сеть подов |
| рабочая машина | control-plane | 6443/tcp | kubectl |
| клиенты tailnet | воркер | 443/tcp (и 8443/tcp) | HTTPS через `tailscale serve` до Gateway (и listener `alt`) |

Закрытый 8472/udp — коварный случай: ноды в `Ready`, поды запускаются, но
поды на разных нодах друг друга не видят.

## Репозиторий и cluster.env

Репозиторий нужен на обеих нодах, там запускаются `prepare.sh` и
`preflight.sh`, и на рабочей машине.

    git clone https://github.com/D1sordxr/arcane-cluster.git arcane-cluster
    cd arcane-cluster
    cp cluster.env.example cluster.env

`cluster.env` один на всех: заполнить на одной машине и скопировать на
остальные, например `scp cluster.env <нода>:arcane-cluster/`. В git он не
попадает.

| Переменная | Что это |
|---|---|
| `KUBE_CONTEXT` | имя контекста в kubeconfig; на него завязан `lib/guard.sh` |
| `K8S_MINOR` | минорная версия Kubernetes, например `v1.37`; по ней `prepare.sh` выбирает репозиторий пакетов |
| `CP_NAME` | hostname control-plane |
| `CP_IP` | адрес Tailscale control-plane; на него биндятся apiserver и etcd |
| `CP_ENDPOINT` | имя эндпоинта API для нод, резолвится через `/etc/hosts` |
| `CP_DNS_NAME` | MagicDNS-имя control-plane; по нему ходит kubectl с рабочей машины |
| `WORKER_NAME` | hostname воркера |
| `WORKER_IP` | адрес Tailscale воркера |
| `POD_SUBNET` | сеть подов; одна и та же в kubeadm и Flannel |
| `FLANNEL_IFACE` | интерфейс Tailscale, поверх которого Flannel строит VXLAN: `tailscale0` |

## Рабочая машина

В том же tailnet. Из программ: kubectl той же минорной версии, что
кластер (допустимо ±1), helm, curl, openssl и envsubst (пакет `gettext-base`).

## Откуда запускать

Привязаны к машине только три вещи, всё остальное — клиенты API:

| Что | Где |
|---|---|
| `prepare.sh`, `preflight.sh` | на каждой ноде |
| `kubeadm init` | на control-plane |
| `kubeadm join` | на воркере |
| `kubectl`, `helm`, скрипты `platform/` | где есть kubeconfig и доступ к `:6443` |

**С control-plane.** После init там уже есть kubectl и kubeconfig,
`kubeadm.yaml` рендерится на месте, копировать ничего не нужно. Для
`platform/` придётся доставить helm. Контекст в `~/.kube/config` на ноде
называется `kubernetes-admin@kubernetes`, а `guard.sh` ждёт `KUBE_CONTEXT`:

    kubectl config rename-context kubernetes-admin@kubernetes <KUBE_CONTEXT>

На воркер — по ssh: ключами или через Tailscale SSH
(`sudo tailscale set --ssh`, разрешения задаются в ACL tailnet).

**С рабочей машины.** `kubeadm.yaml` копируется на control-plane через scp,
команды на нодах выполняются по ssh. После шага 5 вся работа идёт отсюда.

Удобнее всего сочетать: шаги 1–4 на нодах, начиная с шага 5 — с рабочей
машины, где git, редактор и kubeconfig с проверкой контекста.
