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

## Сеть между нодами

Кластер построен на адресах Tailscale: они закреплены за машиной навсегда,
в отличие от адресов в чужой локальной сети. Почему это важно —
[decisions](decisions.md#адреса-tailscale-а-не-локальные).

Без Tailscale: `CP_IP` — локальный адрес control-plane, `FLANNEL_IFACE` —
локальный интерфейс, шаги про `tailscaled` пропустить. Единственное жёсткое
условие — адрес control-plane не должен меняться: на нём выписан
сертификат etcd.

## Ноутбук

kubectl, helm, curl и envsubst (пакет `gettext-base`).

## cluster.env

    cp cluster.env.example cluster.env

| Переменная | Что это |
|---|---|
| `KUBE_CONTEXT` | имя контекста в kubeconfig; на него завязан `lib/guard.sh` |
| `CP_NAME` | hostname control-plane |
| `CP_IP` | адрес control-plane; на него биндятся apiserver и etcd |
| `CP_ENDPOINT` | имя эндпоинта API, резолвится через `/etc/hosts` на нодах |
| `CP_DNS_NAME` | MagicDNS-имя control-plane для доступа с ноутбука; можно оставить пустым |
| `WORKER_NAME` | hostname воркера |
| `WORKER_IP` | адрес воркера |
| `POD_SUBNET` | сеть подов; одна и та же в kubeadm и Flannel |
| `FLANNEL_IFACE` | интерфейс, поверх которого Flannel строит VXLAN |
