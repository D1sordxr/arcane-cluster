# 4. Воркер

На control-plane:

    kubeadm token create --print-join-command

Вывод выполнить на воркере, под sudo. На control-plane preflight откажет:
`/etc/kubernetes/kubelet.conf` там уже существует. Токен по умолчанию живёт
24 часа, просроченный нужно просто выпустить заново той же командой.

## Проверка

    kubectl get nodes -o wide

Обе ноды `Ready`. В колонке `INTERNAL-IP` у control-plane — `CP_IP`, у
воркера — `WORKER_IP`.

Если у воркера там локальный адрес, kubelet выбрал адрес сам: у
control-plane `node-ip` задан в `kubeadm.yaml`, а у `join` из командной
строки такой настройки нет. Задать явно, на воркере:

    echo "KUBELET_EXTRA_ARGS=--node-ip=<WORKER_IP>" | sudo tee /etc/default/kubelet
    sudo systemctl restart kubelet

Drop-in kubeadm для kubelet читает этот файл, а адрес ноды обновится после
рестарта. Лучше сделать это до `join`.

Чем грозит чужой адрес: по `INTERNAL-IP` apiserver ходит в kubelet за
`kubectl logs` и `kubectl exec`. Пока обе ноды в одной локальной сети, это
работает, а сменится сеть — перестанет, хотя поды при этом живы.
