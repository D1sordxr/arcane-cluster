# 8. External Secrets Operator и Reloader

## ESO

    ./platform/helm/eso.sh

Проверка:

    kubectl get pods -n external-secrets
    kubectl get crd | grep external-secrets

Три пода, у каждого своя работа: контроллер синхронизирует, webhook
валидирует `SecretStore` и `ExternalSecret` в момент `apply`,
cert-controller выпускает и продлевает TLS-сертификат для этого вебхука.

Версия чарта 2.15.0. CRD ставятся сами: в values чарта `installCRDs: true`
по умолчанию.

### Зачем он нужен

Приложение не обязано знать про Vault: оно читает переменные окружения, и
тот же бинарь запускается локально, где Vault нет. ESO — мост: контроллер
ходит в Vault и кладёт значения в обычный Secret, который под подключает
через `envFrom`.

    Vault --ESO читает--> Secret --envFrom--> env пода

Альтернативы хуже. Учить приложение ходить в Vault — приложение начинает
зависеть от инфраструктуры. `kubectl create secret` руками — значения
оседают в истории команд, синхронизации нет. vault-agent-injector кладёт
секреты файлами в том пода и требует аннотаций на каждом Deployment.

### Три объекта

`SecretStore` — профиль подключения: адрес Vault, mount и версия KV, роль и
ServiceAccount, которым представляться. Сам ничего не переносит, у него
только статус `Valid`. Кластерный аналог — `ClusterSecretStore`.

`ExternalSecret` — задание: что взять и в какой Secret положить.

`Secret` — результат, его создаёт контроллер.

Тянет не под и не SecretStore, а контроллер ESO: через TokenRequest API он
просит у кубернетеса токен для нужного ServiceAccount и предъявляет его
Vault. Поэтому ServiceAccount'ы приложению нужны раньше, чем Deployment'ы:
это удостоверения, а не рабочая нагрузка.

### Почему отдельный namespace

ESO — кластерный оператор: он ставит CRD, вебхук и контроллер
сертификатов. Его жизненный цикл не должен зависеть от приложения — удалишь
namespace приложения, оператор обязан выжить.

### Про версию API

Чарт 2.x означает API-группу `external-secrets.io/v1`. Большая часть
примеров в интернете написана под `v1beta1` — это предыдущее поколение, его
`kubectl apply` не примет. Сверяй `apiVersion` в чужих манифестах.

### Подключение `SecretStore` к Vault по TLS

Vault слушает только HTTPS (`https://vault.vault.svc:8200`) с сертификатом от
внутреннего CA кластера (`ConfigMap` `vault/vault-ca`, ключ `ca.crt`).

В `external-secrets.io/v1` admission webhook запрещает указывать `namespace`
внутри `caProvider` у namespaced `SecretStore`: объект с CA обязан лежать в
том же namespace, что и сам `SecretStore` (почему выбран этот подход, а не
`caBundle` или `ClusterSecretStore` — см.
[decisions](decisions.md#раздача-ca-vault-через-configmap-в-namespace-потребителя-а-не-cabundle-и-не-clustersecretstore)).

Доставка `ConfigMap` `vault-ca` в namespace приложения (сам namespace к этому
моменту уже создан манифестами приложения):

    ./platform/vault/sync-ca.sh <app-ns>

Тот же шаг можно выполнить прямо из скрипта деплоя приложения, опираясь
только на [контракт кластера](contract.md) без вызова скриптов из этого
репозитория:

    kubectl --context <KUBE_CONTEXT> get configmap vault-ca -n vault -o jsonpath='{.data.ca\.crt}' \
      | kubectl --context <KUBE_CONTEXT> create configmap vault-ca -n <app-ns> \
          --from-file=ca.crt=/dev/stdin --dry-run=client -o yaml \
      | kubectl --context <KUBE_CONTEXT> apply --server-side --force-conflicts -f -

После этого `SecretStore` в namespace `<app-ns>` подключается к Vault по TLS:

```yaml
apiVersion: external-secrets.io/v1
kind: SecretStore
metadata:
  name: vault
  namespace: <app-ns>
spec:
  provider:
    vault:
      server: https://vault.vault.svc:8200
      path: secret
      version: v2
      caProvider:
        type: ConfigMap
        name: vault-ca
        key: ca.crt
      auth:
        kubernetes:
          mountPath: kubernetes
          role: <vault-role>
          serviceAccountRef:
            name: <service-account>
```

Проверка после применения `SecretStore` и `ExternalSecret`:

    kubectl --context <KUBE_CONTEXT> get configmap vault-ca -n <app-ns>
    kubectl --context <KUBE_CONTEXT> get secretstore,externalsecret -n <app-ns>

Ожидаемо: `SecretStore` в статусе `Valid` (`Ready=True`), все
`ExternalSecret` в статусе `SecretSynced` (`Ready=True`).

## Reloader

    ./platform/helm/reloader.sh

Проверка:

    kubectl get pods -n reloader

### Зачем он нужен

ESO обновит Secret, когда значение в Vault поменяется. Но работающий под
этого не заметит: `envFrom` читается один раз, при старте контейнера, это
свойство процесса, а не кубернетеса. Reloader следит за Secret'ами и
ConfigMap'ами и перезапускает Deployment'ы, которые на них ссылаются.

Включается аннотацией на Deployment:

    metadata:
      annotations:
        reloader.stakater.com/auto: "true"

### Когда изменение доедет

`refreshInterval` у ExternalSecret — это опрос, watch со стороны Vault нет.
С `1h` правка в Vault доедет до Secret'а в худшем случае через час.
Разбудить принудительно (проверив контекст `KUBE_CONTEXT`):

    kubectl --context <KUBE_CONTEXT> annotate es <имя> -n <ns> force-sync=$(date +%s) --overwrite

Работает потому, что правка metadata — изменение объекта, а на них
контроллер реагирует сразу; значение аннотации роли не играет.
`refreshInterval: 0` означает не «постоянно», а «никогда, только при
изменении манифеста».
