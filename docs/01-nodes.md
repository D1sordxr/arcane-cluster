# 1. Подготовка нод

Всё в этом шаге — на обеих нодах, до `kubeadm init`.

## Ключи Tailscale без срока

Админка Tailscale → Machines → нода → ⋯ → Disable key expiry. По умолчанию
ключ живёт 180 дней. Истечёт — нода выпадет из tailnet, и кластер
развалится без видимой причины.

## tailscaled раньше kubelet

etcd и apiserver биндятся на адрес Tailscale, значит интерфейс
`tailscale0` должен существовать до старта kubelet. Drop-in лежит в
`nodes/20-after-tailscale.conf`:

    scp nodes/20-after-tailscale.conf <нода>:/tmp/

На ноде:

    sudo install -D -m 644 /tmp/20-after-tailscale.conf \
        /etc/systemd/system/kubelet.service.d/20-after-tailscale.conf
    sudo systemctl daemon-reload

Проверка:

    systemctl show kubelet -p After | tr ' ' '\n' | grep tailscaled

## Имя эндпоинта

`CP_ENDPOINT` должен резолвиться на обеих нодах до любых команд kubeadm.
`./nodes/render-kubeadm.sh` печатает готовую строку для `/etc/hosts`:

    echo "<CP_IP> <CP_ENDPOINT>" | sudo tee -a /etc/hosts
    getent hosts <CP_ENDPOINT>

Имя отдельное, а не hostname control-plane, намеренно. В Ubuntu в
`/etc/hosts` уже есть строка `127.0.1.1 <hostname>`, и нода резолвила бы
собственный эндпоинт в loopback, которого нет в SAN'ах apiserver.

Порядок здесь важен: `kubeadm init` имя не резолвит, а только вписывает в
сертификаты. Зато kubelet по нему ходит и при ошибке молча не регистрирует
ноду.
