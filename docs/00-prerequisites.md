# 0. Что нужно до начала

## Машины

Две Linux-машины с systemd. Одна станет control-plane, вторая воркером.
Здесь и дальше их имена из `cluster.env.example`: `k8s-cp` и `k8s-w1`.

На обеих до kubeadm должны стоять:

- containerd с `SystemdCgroup = true`;
- kubeadm, kubelet и kubectl одной минорной версии, пакеты на hold;
- выключенный swap;
- модули ядра `overlay` и `br_netfilter`, включённый форвардинг.

Пошаговая установка здесь пока не записана. До тех пор — официальная
инструкция: [Installing kubeadm](https://kubernetes.io/docs/setup/production-environment/tools/kubeadm/install-kubeadm/).

## Проверка нод

Каждая строка — отдельное условие. Часть из них kubeadm проверяет в
preflight, без остальных молча ломается сеть.

    swapon --show
    lsmod | grep -E 'overlay|br_netfilter'
    sysctl net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables
    sudo containerd config dump | grep SystemdCgroup
    kubeadm version -o short
    kubelet --version
    apt-mark showhold

Ожидаемо: `swapon` ничего не печатает, оба модуля загружены, оба sysctl
равны 1, `SystemdCgroup = true`, версии kubeadm и kubelet совпадают, все
три пакета в hold.

`SystemdCgroup` важен потому, что kubeadm с версии 1.22 настраивает kubelet
на cgroup-драйвер systemd. Если containerd остался на cgroupfs, на машине
два менеджера cgroup, и поды перезапускаются без внятной причины.

`br_netfilter` и `bridge-nf-call-iptables` нужны Flannel: трафик подов
идёт через Linux-бридж `cni0`, и без них iptables его не видит — Service'ы
перестают работать между подами на одной ноде.

## Tailscale

Кластер строится внутри одного tailnet: обе ноды и ноутбук в нём, MagicDNS
включён. Все адреса в конфигурации — адреса Tailscale `100.x`, локальные
адреса машин не участвуют нигде. Почему —
[decisions](decisions.md#адреса-tailscale-а-не-локальные).

Адрес и имя, на каждой ноде:

    tailscale ip -4
    tailscale status --json | jq -r .Self.DNSName

Первое — это `CP_IP` или `WORKER_IP`. Второе на control-plane — `CP_DNS_NAME`,
без точки в конце. То же имя видно в админке Tailscale → Machines.

Связность между нодами:

    tailscale ping <другая нода>

Ожидаемо `pong ... via <адрес>:<порт>` — прямое соединение. `via DERP`
означает, что трафик идёт через ретранслятор Tailscale: кластер соберётся,
но сеть подов будет медленной. Обычно причина в NAT или файрволе, который
режет UDP.

## Ноутбук

В том же tailnet. Из программ: kubectl, helm, curl и envsubst (пакет
`gettext-base`).

## cluster.env

    cp cluster.env.example cluster.env

| Переменная | Что это |
|---|---|
| `KUBE_CONTEXT` | имя контекста в kubeconfig; на него завязан `lib/guard.sh` |
| `CP_NAME` | hostname control-plane |
| `CP_IP` | адрес Tailscale control-plane; на него биндятся apiserver и etcd |
| `CP_ENDPOINT` | имя эндпоинта API для нод, резолвится через `/etc/hosts` |
| `CP_DNS_NAME` | MagicDNS-имя control-plane; по нему ходит kubectl с ноутбука |
| `WORKER_NAME` | hostname воркера |
| `WORKER_IP` | адрес Tailscale воркера |
| `POD_SUBNET` | сеть подов; одна и та же в kubeadm и Flannel |
| `FLANNEL_IFACE` | интерфейс Tailscale, поверх которого Flannel строит VXLAN: `tailscale0` |
