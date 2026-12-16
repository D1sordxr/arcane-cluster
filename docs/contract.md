# Что кластер гарантирует потребителям

Репозитории приложений опираются только на то, что перечислено здесь.
Остальное — детали реализации, их можно менять без предупреждения.

| Что | Значение | Проверка |
|---|---|---|
| Контекст kubeconfig | `KUBE_CONTEXT` из `cluster.env` | `kubectl config current-context` |
| StorageClass по умолчанию | `local-path`, `WaitForFirstConsumer`, `Delete` | `kubectl get sc` |
| Адрес Vault изнутри кластера | `http://vault.vault.svc:8200` | `kubectl get svc -n vault vault` |
| KV v2 | mount `secret/` | `vault secrets list` |
| Kubernetes auth | mount `kubernetes/` | `vault auth list` |
| ESO | API `external-secrets.io/v1` | `kubectl get crd \| grep external-secrets` |
| Reloader | аннотация `reloader.stakater.com/auto: "true"` на Deployment | `kubectl get pods -n reloader` |
| Сеть подов | `POD_SUBNET` из `cluster.env` | `kubectl get nodes -o jsonpath='{..podCIDR}'` |
| MTU сети подов | 1230 поверх Tailscale | `cat /run/flannel/subnet.env` на ноде |
| Ingress | пока нет | — |

## Чего кластер не делает

**Не создаёт namespace'ы приложений.** Их объявляет репозиторий приложения.

**Не пишет политики, роли и секреты в Vault.** Кластер включает KV и
kubernetes auth, дальше приложение само заводит политику на свои пути и роль,
которая связывает его ServiceAccount с этой политикой.

**Не хранит данные надёжно.** Том `local-path` живёт на одной ноде и
удаляется вместе с PVC. Подробно — [06-storage](06-storage.md).

## Vault в dev-режиме

Root-токен `root`, хранилище в памяти. После перезапуска пода `vault-0`
состояние пропадает целиком, поэтому порядок восстановления такой:

    ./platform/vault/_run.sh

и затем настройка Vault в каждом репозитории приложения. Перевод в боевой
режим изменит этот пункт контракта.
