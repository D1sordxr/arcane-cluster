# arcane-cluster

Kubernetes на двух машинах через kubeadm: control-plane и воркер, сеть
поверх Tailscale, Flannel, локальные тома и платформа для секретов —
Vault, External Secrets Operator, Reloader.

Homelab, собранный руками, без k3s и без Ansible. Задача — увидеть каждый
слой, который дистрибутивы прячут: сертификаты etcd, CNI, StorageClass,
доверие между Vault и API-сервером. Каждый шаг в [docs/](docs/) заканчивается
проверкой, грабли собраны в [troubleshooting](docs/troubleshooting.md).

    ноутбук ──kubectl──> CP_ENDPOINT:6443
                              │
         ┌────────────────────┴────────────────────┐
         │  CP_NAME                   WORKER_NAME  │
         │  etcd, apiserver           kubelet      │
         │  kubelet                                │
         │       └──── Flannel VXLAN, tailscale0 ──┘
         └─────────────────────────────────────────┘
    платформа: local-path · Vault (dev) · ESO · Reloader

## Что нужно

- две Linux-машины с systemd, containerd и kubeadm одной версии;
- Tailscale на обеих — желательно, без него см. [decisions](docs/decisions.md);
- на ноутбуке: kubectl, helm, curl, envsubst.

Подробно — [docs/00-prerequisites.md](docs/00-prerequisites.md).

## Порядок

Сначала конфигурация с реальными адресами. Файл в `.gitignore`, в git
попадает только пример:

    cp cluster.env.example cluster.env

| Шаг | Где | Документ |
|---|---|---|
| 0. Требования и проверка нод | ноды | [00-prerequisites](docs/00-prerequisites.md) |
| 1. Подготовка нод | ноды | [01-nodes](docs/01-nodes.md) |
| 2. Control-plane | control-plane | [02-kubeadm-init](docs/02-kubeadm-init.md) |
| 3. Сеть подов | ноутбук + кластер | [03-cni](docs/03-cni.md) |
| 4. Воркер | воркер | [04-worker](docs/04-worker.md) |
| 5. kubeconfig | ноутбук | [05-kubeconfig](docs/05-kubeconfig.md) |
| 6. StorageClass | ноутбук | [06-storage](docs/06-storage.md) |
| 7. Vault | ноутбук | [07-vault](docs/07-vault.md) |
| 8. ESO и Reloader | ноутбук | [08-eso-reloader](docs/08-eso-reloader.md) |

Шаги 0–5 выполняются на нодах руками. Платформа (6–8) на готовом кластере
поднимается одной командой, внутри те же шаги в том же порядке:

    ./platform/_apply-all.sh

Снести всё и начать заново — [teardown](docs/teardown.md).

## Что кластер гарантирует

Репозитории приложений опираются только на [контракт](docs/contract.md):
имя контекста, StorageClass по умолчанию, адрес Vault и путь kubernetes
auth, версия API у ESO. Остальное — детали реализации.

## Структура

    cluster.env.example     переменные; копия cluster.env не коммитится
    lib/                    env.sh читает cluster.env, guard.sh сверяет контекст
    nodes/                  шаблон kubeadm.yaml и drop-in для kubelet
    cni/                    вендоренный Flannel и рендер правок под cluster.env
    platform/
      _apply-all.sh         вся платформа по порядку
      namespaces/           namespace'ы платформы
      storage/              local-path-provisioner и свой StorageClass
      helm/                 Vault, ESO, Reloader с прибитыми версиями чартов
      vault/                включение KV и kubernetes auth внутри пода Vault
    docs/                   шаги, контракт, решения, грабли

## Соглашения

**Точка входа начинается с `_`.** Её запускают; остальное в каталоге —
данные, которые она обрабатывает.

**Каждый скрипт, меняющий кластер, подключает `lib/guard.sh`** и
отказывается работать, если текущий контекст не `KUBE_CONTEXT`. В
kubeconfig рядом часто лежат боевые кластеры, и ошибиться здесь дороже,
чем один раз проверить в коде.

**Чужие манифесты вендорятся и проходят ревью.** Скрипт `load-*` качает
апстрим по тегу и печатает контрольную сумму, результат коммитится. При
раскатке в сеть никто не ходит. Файлы, в которые подставлены реальные
адреса, генерируются из шаблонов и лежат в `.gitignore`.

**Версии чартов прибиты.** Без `--version` тот же скрипт через месяц
поставит другой релиз.

## Состояние

| Компонент | Состояние |
|---|---|
| kubeadm, Flannel поверх Tailscale | собрано и проверено |
| local-path StorageClass | собрано и проверено |
| Vault в dev-режиме, ESO | собрано и проверено |
| Шаблоны `cluster.env`, рендер kubeadm и Flannel | написано, не прогонялось |
| Reloader, монтирование KV в `auth-kubernetes.sh` | написано, не прогонялось |

## Дальше

- Ingress. ingress-nginx с марта 2026 не поддерживается, выбор между
  Traefik и Gateway API.
- LoadBalancer для bare metal: MetalLB или hostPort у контроллера.
- metrics-server.
- Vault в боевом режиме: init, unseal, хранилище на PVC.
- Бэкап etcd и `kubeadm upgrade`.
