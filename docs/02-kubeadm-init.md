# 2. Control-plane

## Конфиг

Если репозиторий на control-plane, всё на месте:

    ./nodes/render-kubeadm.sh
    sudo kubeadm init --config nodes/kubeadm.yaml

С рабочей машины — отрендерить и скопировать:

    ./nodes/render-kubeadm.sh
    scp nodes/kubeadm.yaml <CP_NAME>:~/

и на control-plane:

    sudo kubeadm init --config kubeadm.yaml

`<CP_NAME>` здесь и дальше — имя, под которым нода доступна по ssh:
hostname, MagicDNS-имя или алиас из `~/.ssh/config`.

## Что в конфиге и зачем

Шаблон — `nodes/kubeadm.yaml.tmpl`, значения подставляются из `cluster.env`.

`advertiseAddress` — адрес, на который биндятся apiserver и etcd и на
который выписывается SAN сертификата etcd. Ключевая строка всего файла.
Одного `controlPlaneEndpoint` для этого мало: сертификат etcd выписывается
на адрес ноды, и никакое имя эндпоинта этого не меняет. Уедет адрес — etcd
перестанет отвечать, даже `kubeadm reset` повиснет.

`nodeRegistration.kubeletExtraArgs` с `node-ip` — каким адресом нода
регистрируется. Без него kubelet выберет адрес сам, скорее всего из
локальной сети, и Flannel пойдёт следом.

`controlPlaneEndpoint` — имя, которое попадёт в kubeconfig'и и в ConfigMap
`cluster-info`, по которому работает `join`.

`certSANs` — все адреса, по которым можно обратиться к apiserver.
MagicDNS-имя здесь для того, чтобы рабочая машина ходила в кластер из любой сети
без правки `/etc/hosts` и без `tls-server-name` в kubeconfig.

Синтаксис `kubeletExtraArgs` в `v1beta4` — список пар `name`/`value`. В
старых примерах из интернета это словарь. Сверять с
`kubeadm config print init-defaults`.

## Проверка сертификатов

Сразу после init — ради неё всё и затевалось:

    sudo openssl x509 -in /etc/kubernetes/pki/etcd/server.crt -noout -ext subjectAltName
    sudo openssl x509 -in /etc/kubernetes/pki/apiserver.crt -noout -ext subjectAltName

В SAN'ах etcd должен быть `CP_IP` и ни одного локального адреса. У
apiserver — `CP_ENDPOINT`, `CP_DNS_NAME` и `CP_IP`.

## kubectl на самой ноде

    mkdir -p ~/.kube
    sudo cp /etc/kubernetes/admin.conf ~/.kube/config
    sudo chown "$(id -u):$(id -g)" ~/.kube/config
    kubectl get nodes

Нода в `NotReady`, поды coredns в `Pending` — так и должно быть до
следующего шага: сети подов ещё нет.

Если дальше запускать `cni/_apply.sh` или `platform/` с самой control-plane,
сразу переименуй контекст в `KUBE_CONTEXT` (иначе `lib/guard.sh` откажет):

    kubectl config rename-context kubernetes-admin@kubernetes <KUBE_CONTEXT>
