# 1. Подготовка нод

На каждой ноде, из корня репозитория:

    sudo ./nodes/prepare.sh
    ./nodes/preflight.sh

`prepare.sh` по адресу Tailscale понимает, на какой он ноде, и делает только
то, чего не хватает. Повторный запуск безопасен: на уже работающей ноде он
ничего не перезапускает без нужды. Перед `kubeadm init` `preflight.sh`
должен показать ноль FAIL на обеих нодах.

После `prepare.sh` на свежей ноде kubelet перезапускается каждые несколько
секунд. Так и должно быть до `init` или `join`: ему ещё нечего запускать.

## Что делает prepare.sh

Отказывается работать без root, не на Debian или Ubuntu, при некорректном
формате `K8S_MINOR`, без cgroup v2, при активных или включённых
`docker.service`/`docker.socket` и без залогиненного Tailscale — почему, см.
[00-prerequisites](00-prerequisites.md#перед-началом). Пакеты `apt-get`
ставятся с `DEBIAN_FRONTEND=noninteractive`, чтобы установка не зависала на
интерактивных запросах.

**Swap.** `swapoff -a` и комментарий в `/etc/fstab` с резервной копией.

**Модули и sysctl.** `overlay` и `br_netfilter` в
`/etc/modules-load.d/k8s.conf`, форвардинг и `bridge-nf-call-iptables` в
`/etc/sysctl.d/k8s.conf`. `br_netfilter` нужен Flannel: трафик подов идёт
через Linux-бридж `cni0`, и без него iptables этот трафик не видит —
Service'ы перестают работать между подами на одной ноде.

**containerd.** Если бинарь не найден, ставит пакет `containerd` из
дистрибутива; затем проверяет, что версия `2.x` или новее (требование
Kubernetes 1.36+). Для конфига `/etc/containerd/config.toml` проверяет
незакомментированные `SystemdCgroup = true` и отсутствие `"cri"`/`'cri'` в
`disabled_plugins`. kubeadm с версии 1.22 настраивает kubelet на
cgroup-драйвер systemd. Если containerd остался на cgroupfs, на машине два
менеджера cgroup, и поды перезапускаются без внятной причины. Конфиг
перегенерируется с правами `root:root 0644`, только если он неправильный;
старый сохраняется рядом.

**kubeadm, kubelet, kubectl и `gettext-base`.** Из репозитория pkgs.k8s.io
для `K8S_MINOR`, пакеты на hold. Если все три бинаря уже стоят, шаг
пропускается: обновление кластера — это `kubeadm upgrade`, а не apt.
Отдельно проверяется `envsubst` (пакет `gettext-base`), чтобы на
control-plane можно было сразу запускать `render-kubeadm.sh`.

**kubelet после tailscaled.** Drop-in `nodes/20-after-tailscale.conf`. etcd и
apiserver биндятся на адрес Tailscale, поэтому интерфейс `tailscale0` должен
существовать до старта kubelet. Иначе после перезагрузки control-plane не
поднимется.

**`CP_ENDPOINT` в `/etc/hosts`**, см. ниже. Если имя уже резолвится в другой
адрес, скрипт останавливается: такую строку правят руками.

**node-ip на воркере.** `KUBELET_EXTRA_ARGS=--node-ip=<WORKER_IP>` в
`/etc/default/kubelet`. У control-plane адрес задан в `kubeadm.yaml`, а у
`join` такой настройки нет, и без неё kubelet выберет адрес сам, скорее
всего локальный. Зачем это важно — [04-worker](04-worker.md).

**Ноутбук.** Если есть батарея: `HandleLidSwitch=ignore` в
`/etc/systemd/logind.conf.d/` и замаскированные цели сна.

## Имя эндпоинта

`CP_ENDPOINT` должен резолвиться на обеих нодах до любых команд kubeadm.
Порядок здесь важен: `kubeadm init` имя не резолвит, а только вписывает в
сертификаты. Зато kubelet по нему ходит и при ошибке молча не регистрирует
ноду.

Имя отдельное, а не hostname control-plane, намеренно. В Ubuntu в
`/etc/hosts` уже есть строка `127.0.1.1 <hostname>`, и нода резолвила бы
собственный эндпоинт в loopback, которого нет в SAN'ах apiserver.

## Что проверяет preflight.sh

Только читает. По каждому пункту печатает OK, WARN или FAIL и завершается с
ошибкой, если есть хоть один FAIL. Проверяет всё, что делает `prepare.sh`,
и сверх того:

- cgroup v2 и версию `containerd` (2.x или новее);
- `tailscale ping` до другой ноды: прямое соединение или ретранслятор DERP;
- hostname совпадает с `CP_NAME` или `WORKER_NAME`, а значит, имена нод
  различаются;
- `sysctl` (`ip_forward`, `bridge-nf-call-iptables`, `bridge-nf-call-ip6tables`)
  и то, что значения сохранены в `/etc/sysctl.d`;
- версии kubeadm, kubelet и kubectl совпадают между собой и с `K8S_MINOR`;
- наличие `envsubst` на control-plane;
- часы синхронизированы — от них зависят сертификаты;
- `product_uuid` (под sudo): его нужно сравнить с другой нодой вручную.

Запускать его стоит и после перезагрузки ноды: половина пунктов — про то,
что должно пережить ребут.
