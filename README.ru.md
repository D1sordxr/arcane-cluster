# Arcane Chat — Cluster

[English](README.md) · Русский

> Kubernetes-кластер из двух машин в сети Tailscale: kubeadm, control-plane и воркер на постоянных адресах tailnet, Flannel поверх `tailscale0`, локальные тома, `metrics-server`, Gateway API на Traefik v3 с входом через `tailscale serve` и платформа секретов на базе Vault, External Secrets Operator и Reloader.

![Kubernetes](https://img.shields.io/badge/Kubernetes%20v1.37-326CE5?style=flat-square&logo=kubernetes&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-242424?style=flat-square&logo=tailscale&logoColor=white)
![Traefik](https://img.shields.io/badge/Traefik%20v3.8-24A1C1?style=flat-square&logo=traefikproxy&logoColor=white)
![Vault](https://img.shields.io/badge/Vault-000000?style=flat-square&logo=vault&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?style=flat-square&logo=helm&logoColor=white)
![Bash](https://img.shields.io/badge/Bash-4EAA25?style=flat-square&logo=gnubash&logoColor=white)

Часть экосистемы **Arcane Chat**: **Cluster** · [Contracts](https://github.com/D1sordxr/arcane-chat-contracts) · [Backend](https://github.com/D1sordxr/arcane-chat-backend) · [Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · [Deploy](https://github.com/D1sordxr/arcane-chat-deploy)

Homelab, собранный руками, без k3s и без Ansible. Задача — увидеть каждый слой, который дистрибутивы прячут: сертификаты etcd, CNI, StorageClass, доверие между Vault и API-сервером. Каждый шаг в [docs/](docs/) заканчивается проверкой, грабли собраны в [troubleshooting](docs/troubleshooting.md).

## Почему Tailscale

Весь кластер живёт в одном tailnet: ноды знают друг друга по адресам `100.x`, а рабочая машина видит кластер только по `100.x` и MagicDNS-именам. Адрес Tailscale закреплён за машиной, пока её не удалили из tailnet, и не зависит от локальной сети, в которой она стоит. На этих адресах выписаны сертификаты etcd и apiserver, поэтому их постоянство — условие, а не удобство.

Побочный выигрыш: `kubectl` работает с рабочей машины из любой сети, без проброса портов и отдельного VPN. Цена: MTU сети подов `1230` вместо `1450` и зависимость от `tailscaled` при старте ноды. Подробнее — [decisions](docs/decisions.md#адреса-tailscale-а-не-локальные).

```mermaid
flowchart LR
    WS["Рабочая машина<br/>kubectl · helm"] -- "HTTPS :6443<br/>MagicDNS" --> CP

    subgraph TN["tailnet (100.x)"]
        CP["CP_NAME (CP_IP)<br/>control-plane: etcd · apiserver · kubelet"]
        WK["WORKER_NAME (WORKER_IP)<br/>воркер: kubelet · tailscale serve"]
        CP <-- "Flannel VXLAN<br/>tailscale0 · MTU 1230" --> WK
    end

    WK --> GW["Traefik Gateway API<br/>:30080 (web) · :30081 (alt)"]
    WK --> PL["Платформа<br/>local-path · metrics-server<br/>Vault · ESO · Reloader"]
```

## Перед началом

- **Ноды — отдельные машины, не рабочий компьютер.** Снос кластера сбрасывает iptables целиком, `kubelet` держит память, тома лежат в `/opt`.
- **Без запущенного Docker.** Его пакет `containerd.io` по умолчанию выключает CRI, а демон ставит `FORWARD DROP` в iptables. `prepare.sh` откажется работать, если `docker.service` или `docker.socket` активны или включены в автозапуск; если Docker установлен, но остановлен и отключён, скрипт предупредит и проверит конфиг `containerd`.
- **Swap выключен насовсем,** в том числе в `/etc/fstab`, иначе после перезагрузки `kubelet` не стартует.
- **Машины не клоны одного образа:** hostname, MAC и `product_uuid` у нод разные.
- **Нода-ноутбук не должна засыпать.** При наличии батареи `prepare.sh` отключает реакцию на крышку и сон. Также он поднимает лимиты `inotify` и ограничивает размер `journald`, но намеренно **не** удаляет системные пакеты и не отключает посторонние сервисы (Wi-Fi, `snapd`, автообновления) — подробнее в [01-nodes](docs/01-nodes.md#дополнительная-чистка-ubuntu-server-по-желанию).
- **Две ноды — не HA.** Один etcd, на control-plane taint: рабочие поды живут на воркере.
- **Debian или Ubuntu** на нодах: скрипты подготовки используют `apt`.

Почему так — [00-prerequisites](docs/00-prerequisites.md#перед-началом).

## Что нужно

- Один tailnet, в нём обе ноды и рабочая машина, MagicDNS включён.
- Две машины с Debian или Ubuntu, на которых стоят Tailscale и `git` — остальное поставит `prepare.sh` (требуются cgroup v2 и `containerd` 2.x+).
- На рабочей машине: `kubectl`, `helm`, `curl`, `openssl`, `envsubst`.

## Порядок

Репозиторий клонируется на обе ноды и на рабочую машину. Конфигурация с реальными адресами одна на всех и лежит в `.gitignore`, в git попадает только шаблон:

```bash
cp cluster.env.example cluster.env
```

| Шаг | Где | Документ |
|---|---|---|
| 0. Tailscale, репозиторий, `cluster.env` | ноды и рабочая машина | [00-prerequisites](docs/00-prerequisites.md) |
| 1. `prepare.sh` и `preflight.sh` | каждая нода | [01-nodes](docs/01-nodes.md) |
| 2. Control-plane | control-plane | [02-kubeadm-init](docs/02-kubeadm-init.md) |
| 3. Сеть подов | где есть `kubectl` | [03-cni](docs/03-cni.md) |
| 4. Воркер | воркер | [04-worker](docs/04-worker.md) |
| 5. kubeconfig | рабочая машина | [05-kubeconfig](docs/05-kubeconfig.md) |
| 6. StorageClass | рабочая машина | [06-storage](docs/06-storage.md) |
| 7. Vault | рабочая машина | [07-vault](docs/07-vault.md) |
| 8. ESO и Reloader | рабочая машина | [08-eso-reloader](docs/08-eso-reloader.md) |
| 9. `metrics-server` | рабочая машина | [09-metrics-server](docs/09-metrics-server.md) |
| 10. Gateway API, Traefik и `tailscale serve` | рабочая машина + воркер | [10-gateway](docs/10-gateway.md) |

Привязаны к машине только шаги 1, 2, 4 и `tailscale serve` из шага 10. Остальное — клиенты API, их можно запускать с control-plane или с рабочей машины, см. [откуда запускать](docs/00-prerequisites.md#откуда-запускать).

Платформа (шаги 6–10 в части кластера) на готовом кластере поднимается одной командой:

```bash
./platform/_apply-all.sh
```

После первого запуска нужно инициализировать и распечатать Vault ([07-vault](docs/07-vault.md)), затем выполнить `./platform/vault/_run.sh`. Проверить весь контракт платформы одной read-only командой (20 проверок с `VAULT_TOKEN`, 18 без него):

```bash
VAULT_TOKEN=... ./platform/_verify.sh
```

Снести всё и начать заново — [teardown](docs/teardown.md).

## Что кластер гарантирует

Репозитории приложений (например, [arcane-chat-deploy](https://github.com/D1sordxr/arcane-chat-deploy)) опираются только на [контракт](docs/contract.md): имя контекста, `StorageClass` по умолчанию и с сохранением, `Gateway` (`traefik/traefik-gateway` с `web` на `:443` / `NodePort 30080` и `alt` на `:8443` / `NodePort 30081`), `metrics-server`, TLS-адрес Vault (`https://vault.vault.svc:8200`), публичный CA (`ConfigMap` `vault/vault-ca`) и путь `kubernetes/` auth, версию API `external-secrets.io/v1` у ESO, политику внешних образов (`ghcr.io`). Остальное — детали реализации.

## CI

[ci.yml](.github/workflows/ci.yml) запускается на push в `main` и pull request:

- Проверка прав на скрипты (`lib/*.sh` — `0644`, остальные `*.sh` — `0755`).
- Проверка отсутствия комментариев в скриптах и собственных манифестах/шаблонах/конфигах.
- Проверка синтаксиса `sh -n` / `bash -n` и `ShellCheck`.
- Smoke-тест рендера (`render-kubeadm.sh`, `render-flannel.sh`) и парсинг YAML.
- Валидация манифестов через `kubeconform` (`v0.8.0`).
- Поиск секретов по истории git через `gitleaks` (`8.30.1`).

## Структура

```text
.github/workflows/
  ci.yml                   # линт, smoke-тест рендера, kubeconform, gitleaks
cluster.env.example        # шаблон переменных; cluster.env не коммитится
lib/                       # env.sh читает cluster.env, guard.sh сверяет контекст
nodes/
  prepare.sh               # подготовка ноды: swap, модули, sysctl/inotify, containerd, journald, пакеты
  preflight.sh             # read-only проверка ноды
  kubeadm.yaml.tmpl        # шаблон конфига kubeadm
  render-kubeadm.sh        # рендер kubeadm.yaml из шаблона
  20-after-tailscale.conf  # drop-in systemd: старт kubelet после tailscaled
cni/                       # вендоренный Flannel, render-flannel.sh и _apply.sh
platform/
  _apply-all.sh            # вся платформа по порядку
  _verify.sh               # read-only проверка контракта (20 проверок с VAULT_TOKEN, 18 без него)
  namespaces/              # namespace'ы платформы
  storage/                 # local-path-provisioner и классы local-path / local-path-retain
  gateway-api/             # вендоренные CRD Gateway API (канал standard)
  helm/                    # metrics-server, Traefik, Vault, ESO, Reloader с прибитыми версиями чартов
  vault/                   # внутренний TLS PKI Vault, синк CA, включение KV v2 и kubernetes auth
docs/                      # шаги, контракт, решения, грабли
```

## Соглашения

- **Точка входа в каталоге с данными начинается с `_`.** Её запускают напрямую; остальное рядом — манифесты или вспомогательные скрипты.
- **Каждый скрипт, меняющий кластер, подключает `lib/guard.sh`** и отказывается работать, если текущий контекст не совпадает с `KUBE_CONTEXT`.
- **Скрипты на нодах повторяемы.** `prepare.sh` делает только то, чего не хватает; `preflight.sh` только читает.
- **Чужие манифесты вендорятся и проходят ревью.** Скрипт `load-*` качает апстрим по тегу и печатает контрольную сумму, результат коммитится. При раскатке в сеть никто не ходит; отрендеренные файлы с реальными адресами лежат в `.gitignore`.
- **Версии Helm-чартов прибиты.** Повторный запуск ставит точно тот же релиз чарта.
- **Никаких комментариев в скриптах и собственных манифестах** (кроме шебанга). Все пояснения живут в [docs/](docs/), правило проверяется в CI.

## Состояние

| Компонент | Состояние |
|---|---|
| `prepare.sh`, `preflight.sh`, рендер `kubeadm.yaml.tmpl` | проверено на обеих нодах (Ubuntu 24.04, `containerd` 2.4.3, `0 fail, 0 warn`) |
| `kubeadm` `v1.37`, Flannel `v0.28.11` (`cniVersion 1.0.0`, `cni/_apply.sh`) | собрано и проверено (MTU 1230 поверх Tailscale) |
| `local-path` (`v0.0.39`) и `local-path-retain` | собрано и проверено |
| Vault (чарт `0.35.0`, `standalone` + PVC, `init`/`unseal` 3/2, `auth-kubernetes.sh`, внутренний TLS) | собрано и проверено (`storage_type=file`, `https://vault.vault.svc:8200`, `secret/` KV v2, `kubernetes/` auth) |
| ESO (чарт `2.15.0`), Reloader (чарт `2.2.21`) | собрано и проверено |
| `metrics-server` (чарт `3.14.0`) | собрано и проверено (`kubectl top nodes/pods`) |
| Gateway API `v1.7.0`, Traefik (чарт `43.3.1` / `v3.8.2`), `tailscale serve` | собрано и проверено (`Gateway` `Programmed`, HTTPS `:443` и `:8443`) |
| `platform/_verify.sh` | проверено (`20/20`, `0 fail, 0 warn`) |

## Дальше

- Бэкап etcd и процедура `kubeadm upgrade` между минорными версиями.

## Лицензия

MIT, см. [LICENSE](LICENSE).
