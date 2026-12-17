# arcane-cluster

Kubernetes-кластер из двух машин в сети Tailscale. kubeadm, control-plane
и воркер на постоянных адресах tailnet, Flannel поверх `tailscale0`,
локальные тома и платформа для секретов — Vault, External Secrets
Operator, Reloader.

Homelab, собранный руками, без k3s и без Ansible. Задача — увидеть каждый
слой, который дистрибутивы прячут: сертификаты etcd, CNI, StorageClass,
доверие между Vault и API-сервером. Каждый шаг в [docs/](docs/) заканчивается
проверкой, грабли собраны в [troubleshooting](docs/troubleshooting.md).

## Почему Tailscale

Весь кластер живёт в tailnet: ноды знают друг друга, а рабочая машина
знает кластер только по адресам `100.x` и MagicDNS-именам. Адрес Tailscale
закреплён за машиной, пока её не удалили из tailnet, и не зависит от
локальной сети, в которой она стоит. На этих адресах выписаны сертификаты
etcd и apiserver, поэтому их постоянство — условие, а не удобство.

Побочный выигрыш: `kubectl` работает с рабочей машины из любой сети, без
проброса портов и VPN. Цена: MTU сети подов 1230 вместо 1450 и зависимость
от `tailscaled` при старте ноды. Подробнее — [decisions](docs/decisions.md#адреса-tailscale-а-не-локальные).

    рабочая машина ──kubectl──> https://CP_DNS_NAME:6443   MagicDNS

    tailnet
    ├── CP_NAME          CP_IP       control-plane: etcd, apiserver, kubelet
    ├── WORKER_NAME      WORKER_IP   воркер: kubelet
    └── рабочая машина               kubectl, helm

    сеть подов:  Flannel VXLAN поверх tailscale0, MTU 1230
    платформа:   local-path · Vault (dev) · ESO · Reloader

## Перед началом

- **Ноды — отдельные машины, не рабочий компьютер.** Снос кластера
  сбрасывает iptables целиком, kubelet держит память, тома лежат в `/opt`.
- **Без запущенного Docker.** Его пакет `containerd.io` по умолчанию
  выключает CRI, а демон ставит `FORWARD DROP` в iptables. `prepare.sh`
  откажется работать, если `docker.service` или `docker.socket` активны или
  включены в автозапуск; если Docker установлен, но остановлен и отключён,
  скрипт предупредит и проверит конфиг `containerd`.
- **Swap выключен насовсем,** в том числе в `/etc/fstab`, иначе после
  перезагрузки kubelet не стартует.
- **Машины не клоны одного образа:** hostname, MAC и `product_uuid` у нод
  разные.
- **Нода-ноутбук не должна засыпать.** `prepare.sh` при наличии батареи
  отключает реакцию на крышку и сон. Также он поднимает лимиты `inotify` и
  ограничивает размер `journald`, но намеренно **не** удаляет системные
  пакеты и не отключает посторонние сервисы (Wi-Fi, `snapd`, автообновления)
  — подробнее в [01-nodes](docs/01-nodes.md#дополнительная-чистка-ubuntu-server-по-желанию).
- **Две ноды — не HA.** Один etcd, на control-plane taint: рабочие поды
  живут на воркере.
- **Debian или Ubuntu** на нодах: скрипты подготовки используют apt.

Почему так — [00-prerequisites](docs/00-prerequisites.md#перед-началом).

## Что нужно

- один tailnet, в нём обе ноды и рабочая машина, MagicDNS включён;
- две машины с Debian или Ubuntu, на которых стоят Tailscale и git —
  остальное поставит `prepare.sh`;
- на рабочей машине: kubectl, helm, curl, envsubst.

## Порядок

Репозиторий клонируется на обе ноды и на рабочую машину. Конфигурация с
реальными адресами одна на всех, в git попадает только пример:

    cp cluster.env.example cluster.env

| Шаг | Где | Документ |
|---|---|---|
| 0. Tailscale, репозиторий, `cluster.env` | ноды и рабочая машина | [00-prerequisites](docs/00-prerequisites.md) |
| 1. `prepare.sh` и `preflight.sh` | каждая нода | [01-nodes](docs/01-nodes.md) |
| 2. Control-plane | control-plane | [02-kubeadm-init](docs/02-kubeadm-init.md) |
| 3. Сеть подов | где есть kubectl | [03-cni](docs/03-cni.md) |
| 4. Воркер | воркер | [04-worker](docs/04-worker.md) |
| 5. kubeconfig | рабочая машина | [05-kubeconfig](docs/05-kubeconfig.md) |
| 6. StorageClass | рабочая машина | [06-storage](docs/06-storage.md) |
| 7. Vault | рабочая машина | [07-vault](docs/07-vault.md) |
| 8. ESO и Reloader | рабочая машина | [08-eso-reloader](docs/08-eso-reloader.md) |

Привязаны к машине только шаги 1, 2 и 4. Остальное — клиенты API, их можно
запускать с control-plane или с рабочей машины, см.
[откуда запускать](docs/00-prerequisites.md#откуда-запускать). Платформа
(6–8) на готовом кластере поднимается одной командой, внутри те же шаги в
том же порядке:

    ./platform/_apply-all.sh

Снести всё и начать заново — [teardown](docs/teardown.md).

## Что кластер гарантирует

Репозитории приложений опираются только на [контракт](docs/contract.md):
имя контекста, StorageClass по умолчанию, адрес Vault и путь kubernetes
auth, версия API у ESO. Остальное — детали реализации.

## Структура

    cluster.env.example     переменные; копия cluster.env не коммитится
    lib/                    env.sh читает cluster.env, guard.sh сверяет контекст
    nodes/
      prepare.sh            подготовка ноды: swap, модули, sysctl/inotify, containerd, journald, пакеты
      preflight.sh          проверка ноды, только читает
      kubeadm.yaml.tmpl     шаблон конфига kubeadm
      render-kubeadm.sh     рендер kubeadm.yaml из шаблона
      20-after-tailscale.conf  drop-in systemd: старт kubelet после tailscaled
    cni/                    вендоренный Flannel, render-flannel.sh и _apply.sh
    platform/
      _apply-all.sh         вся платформа по порядку
      namespaces/           namespace'ы платформы
      storage/              local-path-provisioner и свой StorageClass
      helm/                 Vault, ESO, Reloader с прибитыми версиями чартов
      vault/                включение KV и kubernetes auth внутри пода Vault
    docs/                   шаги, контракт, решения, грабли

## Соглашения

**Точка входа в каталоге с данными начинается с `_`.** Её запускают;
остальное рядом — манифесты или вспомогательные скрипты, которые она
обрабатывает.

**Каждый скрипт, меняющий кластер, подключает `lib/guard.sh`** и
отказывается работать, если текущий контекст не `KUBE_CONTEXT`. В
kubeconfig рядом часто лежат боевые кластеры, и ошибиться здесь дороже,
чем один раз проверить в коде.

**Скрипты на нодах повторяемы.** `prepare.sh` делает только то, чего не
хватает, `preflight.sh` только читает.

**Чужие манифесты вендорятся и проходят ревью.** Скрипт `load-*` качает
апстрим по тегу и печатает контрольную сумму, результат коммитится. При
раскатке в сеть никто не ходит. Файлы, в которые подставлены реальные
адреса, генерируются из шаблонов и лежат в `.gitignore`.

**Версии чартов прибиты.** Без `--version` тот же скрипт через месяц
поставит другой релиз.

## Состояние

| Компонент | Состояние |
|---|---|
| kubeadm, Flannel поверх Tailscale | собрано и проверено на Kubernetes v1.35 и Flannel v0.28.9 |
| local-path StorageClass | собрано и проверено (v0.0.37) |
| Vault в dev-режиме, ESO | собрано и проверено (Vault 0.34.1, ESO 2.10.0) |
| Шаблоны `cluster.env`, рендер kubeadm | рендер совпадает с конфигом, на котором собран кластер; init из шаблона не прогонялся |
| Рендер и применение Flannel v0.28.11 (`cni/_apply.sh`) | написано, не прогонялось (`cniVersion` поднята до `1.0.0`) |
| `prepare.sh`, `preflight.sh` | написано, на нодах не прогонялось |
| Reloader, проверка/монтирование KV v2 в `auth-kubernetes.sh` | написано, не прогонялось |

В репозитории версии уже новее проверенных: Kubernetes v1.37, Flannel
v0.28.11, local-path v0.0.39, чарты Vault 0.35.0, ESO 2.15.0 и Reloader
2.2.21. Пересборка и проверка всех скриптов на этих версиях — следующий шаг.

## Дальше

- Пересборка кластера с нуля на версиях из репозитория и верификация
  `prepare.sh`, `preflight.sh`, `kubeadm.yaml.tmpl`, Flannel v0.28.11,
  Reloader и `auth-kubernetes.sh`.
- `metrics-server` (с флагами для kubeadm и Tailscale `InternalIP`).
- Точка входа для веб-приложений: Traefik v3 + Gateway API (`HTTPRoute`),
  публикация через `NodePort` и `tailscale serve` (автоматический HTTPS на
  `*.ts.net`, без MetalLB, так как `tailscale0` — L3-интерфейс без ARP).
- Внешний registry образов (GHCR) и обновление `docs/contract.md`.
- Vault в боевом режиме: init, unseal, хранилище на PVC с `Retain`.

## Лицензия

MIT, см. [LICENSE](LICENSE).
