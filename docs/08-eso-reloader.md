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
