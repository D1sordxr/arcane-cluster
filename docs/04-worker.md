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

Адрес воркера задаёт `prepare.sh` через `/etc/default/kubelet`: у
control-plane `node-ip` записан в `kubeadm.yaml`, а у `join` из командной
строки такой настройки нет. Если у воркера в `INTERNAL-IP` всё же локальный
адрес — скорее всего, нода подключена раньше, чем отработал `prepare.sh`.
Тогда на воркере:

    sudo ./nodes/prepare.sh
    sudo systemctl restart kubelet

Drop-in kubeadm для kubelet читает `/etc/default/kubelet` при каждом старте,
адрес ноды обновится после рестарта.

Чем грозит чужой адрес: по `INTERNAL-IP` apiserver ходит в kubelet за
`kubectl logs` и `kubectl exec`. Пока обе ноды в одной локальной сети, это
работает, а сменится сеть — перестанет, хотя поды при этом живы.
