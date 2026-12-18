# 9. metrics-server

`metrics-server` собирает текущее потребление CPU и памяти с kubelet на
каждой ноде и отдаёт его через API `metrics.k8s.io/v1beta1`. Без него не
работают `kubectl top` и `HorizontalPodAutoscaler`.

## Установка

    ./platform/helm/metrics-server.sh

Чарт ставится в системный namespace `kube-system`, версия прибита (`3.14.0`).

## Что в values и зачем

Файл `platform/helm/values/metrics-server.yaml`:

- `--kubelet-insecure-tls` — kubeadm по умолчанию выписывает kubelet
  самоподписанный серверный сертификат, который не подписан кластерным CA.
  Без этого флага `metrics-server` отказывается опрашивать kubelet.
- `--kubelet-preferred-address-types=InternalIP,ExternalIP,Hostname` — уже
  идёт в `defaultArgs` чарта, поэтому `metrics-server` ходит на адреса
  Tailscale из колонки `INTERNAL-IP`.
- `resources` — умеренные requests/limits под воркер с небольшим объёмом
  RAM (`50m` / `64Mi` request, `192Mi` limit).

Поскольку под `metrics-server` запускается на воркере, а опрашивает kubelet
на обеих нодах, в ACL tailnet порт `10250/tcp` должен быть открыт в обе
стороны, см. [00-prerequisites](00-prerequisites.md#acl).

## Проверка

Через 15–30 секунд после старта (период первого сбора метрик):

    kubectl --context <KUBE_CONTEXT> get apiservice v1beta1.metrics.k8s.io
    kubectl --context <KUBE_CONTEXT> top nodes
    kubectl --context <KUBE_CONTEXT> top pods -A

В `AVAILABLE` у `APIService` должно быть `True`, а `kubectl top` — печатать
CPU и память по обеим нодам и подам.
