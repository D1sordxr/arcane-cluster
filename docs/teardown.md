# Снос кластера

Сначала воркер:

    sudo kubeadm reset -f

Потом control-plane:

    sudo kubeadm reset -f --skip-phases=remove-etcd-member
    sudo rm -rf /var/lib/etcd

Без `--skip-phases` reset пытается вывести локального члена из etcd-кластера
и виснет в бесконечных ретраях, если сертификат etcd не совпадает с текущим
адресом ноды. При единственном control-plane этот шаг не нужен, но вместе с
ним пропускается и очистка `/var/lib/etcd` — поэтому каталог удаляется
вручную, иначе следующий `kubeadm init` упадёт с `/var/lib/etcd is not empty`.

На обеих нодах добить то, что reset не чистит (включая `~/.kube`, если
kubeconfig копировался и на воркер):

    sudo rm -rf /etc/cni/net.d /var/lib/cni /run/flannel ~/.kube
    sudo ip link delete cni0 2>/dev/null || true
    sudo ip link delete flannel.1 2>/dev/null || true
    sudo iptables -P INPUT ACCEPT
    sudo iptables -P FORWARD ACCEPT
    sudo iptables -P OUTPUT ACCEPT
    sudo iptables -F && sudo iptables -t nat -F
    sudo iptables -t mangle -F && sudo iptables -X
    sudo systemctl restart tailscaled

Последняя строка нужна потому, что flush снёс и цепочки Tailscale, а
`tailscaled` создаёт их заново только при старте.

На рабочей машине убрать контекст, кластер и пользователя:

    kubectl config delete-context <KUBE_CONTEXT>
    kubectl config delete-cluster <KUBE_CONTEXT>
    kubectl config delete-user <KUBE_CONTEXT>

Тома `local-path` reset не трогает: каталог `/opt/local-path-provisioner`
на нодах остаётся, его удаляют руками, если данные не нужны.
