# 3. Сеть подов: Flannel

## Манифест

Апстрим вендорится в репозиторий и проходит ревью, правки с адресами
накладываются отдельно, при рендере:

    ./cni/load-flannel.sh
    ./cni/render-flannel.sh

Первый скрипт качает манифест по тегу в `cni/kube-flannel.upstream.yml` и
печатает контрольную сумму, этот файл коммитится. Второй накладывает правки
из `cluster.env` и пишет `cni/kube-flannel.yml` — в нём реальный адрес
control-plane, поэтому он в `.gitignore`. Поднять версию:
`VERSION=v0.29.0 ./cni/load-flannel.sh`.

Применить на control-plane, где уже есть kubectl:

    scp cni/kube-flannel.yml <CP_NAME>:~/
    kubectl apply -f kube-flannel.yml

## Правки

`--iface=FLANNEL_IFACE` — какой интерфейс Flannel берёт для
инкапсуляции. По умолчанию — интерфейс с маршрутом по умолчанию, то есть
локальную сеть, и вся затея с Tailscale теряет смысл для сети подов.

`KUBERNETES_SERVICE_HOST` и `KUBERNETES_SERVICE_PORT` заставляют Flannel
ходить в API напрямую, мимо ClusterIP `10.96.0.1`. Без них на
control-plane он падает в CrashLoopBackOff с
`dial tcp 10.96.0.1:443: i/o timeout`. Это курица и яйцо: CNI нужен API,
чтобы поднять сеть, а ClusterIP работает благодаря сети. На воркере при
этом всё нормально, ошибка вылезает только на мастере.

`"Network"` в ConfigMap Flannel заменяется на `POD_SUBNET`. kubeadm
нарезает подсети нодам из `podSubnet`, Flannel раздаёт адреса из своего
`Network`, и они обязаны совпадать. Пока `POD_SUBNET` равен апстримному
`10.244.0.0/16`, правка ничего не меняет.

## Проверка сети

Статус ноды ничего не доказывает. `Ready` означает только, что в
`/etc/cni/net.d` лежит валидный конфиг, а кладёт его init-контейнер,
которому API не нужен. Нода может час светиться зелёным, пока flanneld
падает в CrashLoop.

Настоящие проверки, на каждой ноде:

    kubectl get pods -n kube-flannel -o wide
    cat /run/flannel/subnet.env
    ip link show flannel.1

Под Flannel в `1/1`, `FLANNEL_MTU=1230`, у `flannel.1` тоже `mtu 1230`.

Откуда 1230: у `tailscale0` MTU 1280 (WireGuard уже ужал), Flannel вычитает
50 байт на заголовки VXLAN. Если видно 1450 — Flannel уехал не на тот
интерфейс, и чинить это надо сразу. Симптом рассогласованного MTU самый
неприятный: мелкие пакеты ходят, крупные молча теряются, а выглядит это
как случайные зависания приложения.

Контрольный замер границы — с control-plane на под, живущий на воркере:

    ping -c2 -M do -s 1202 <ip пода>
    ping -c2 -M do -s 1203 <ip пода>

Первый проходит: 1202 байта данных плюс 28 байт заголовков ICMP и IP дают
ровно 1230. Второй получает `message too long, mtu=1230`. Ровно одна
команда проходит — граница там, где должна быть.
