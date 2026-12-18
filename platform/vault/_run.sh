#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

for _ in $(seq 1 30); do
    if kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault >/dev/null 2>&1; then
        break
    fi
    sleep 2
done
kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready pod/vault-0 -n vault --timeout=300s

kubectl --context "$KUBE_CONTEXT" exec -i -n vault vault-0 -- sh < auth-kubernetes.sh
