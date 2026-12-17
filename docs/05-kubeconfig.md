# 5. kubeconfig на рабочую машину

На control-plane:

    sudo cp /etc/kubernetes/admin.conf ~/admin.conf
    sudo chown "$USER" ~/admin.conf

На рабочей машине, в корне репозитория (`admin.conf` в `.gitignore`):

    scp <CP_NAME>:~/admin.conf ./admin.conf

## Переименовать

kubeadm называет кластер `kubernetes`, пользователя `kubernetes-admin`, а
контекст `kubernetes-admin@kubernetes`, и так у любого кластера, собранного
kubeadm. При слиянии kubeconfig'ов для совпадающих имён молча побеждает
первый файл, поэтому новый кластер либо пропадёт, либо смешается с чужим.
Все три имени меняются на `KUBE_CONTEXT`:

    sed -i \
        -e 's/kubernetes-admin@kubernetes/<KUBE_CONTEXT>/' \
        -e 's/: kubernetes-admin$/: <KUBE_CONTEXT>/' \
        -e 's/: kubernetes$/: <KUBE_CONTEXT>/' \
        admin.conf

Сервер — на MagicDNS-имя:

    kubectl --kubeconfig admin.conf config set-cluster <KUBE_CONTEXT> \
        --server=https://<CP_DNS_NAME>:6443

Имя есть в SAN'ах apiserver, поэтому проверка сертификата проходит честно,
без `tls-server-name`, и работает из любой сети.

## Влить в ~/.kube/config

Если `~/.kube/config` ещё нет, создай каталог `mkdir -p ~/.kube` и просто
перенеси `mv admin.conf ~/.kube/config`. Если рядом уже есть другие
контексты — сделай резервную копию и слей файлы:

    mkdir -p ~/.kube
    [ -f ~/.kube/config ] && cp ~/.kube/config ~/.kube/config.bak
    KUBECONFIG=~/.kube/config:./admin.conf kubectl config view --flatten > ~/.kube/config.new
    mv ~/.kube/config.new ~/.kube/config
    chmod 600 ~/.kube/config
    rm admin.conf

И удали временную копию на control-plane:

    rm ~/admin.conf

`admin.conf` — это права cluster-admin по клиентскому сертификату.
Отдельной копией ему лежать незачем, а права `0600` убирают предупреждение
`kubectl` о доступности файла на чтение другим пользователям.

## Проверка

    kubectl config use-context <KUBE_CONTEXT>
    kubectl get nodes -o wide

Имя контекста должно совпадать с `KUBE_CONTEXT` в точности: на него завязан
`lib/guard.sh`, и с другим именем все скрипты платформы откажутся работать.
