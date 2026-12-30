#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

if ! kubectl --context "$KUBE_CONTEXT" get secret vault-tls -n vault >/dev/null 2>&1 \
    || ! kubectl --context "$KUBE_CONTEXT" get configmap vault-ca -n vault >/dev/null 2>&1; then
    echo "Secret vault/vault-tls or ConfigMap vault/vault-ca not found: run ./platform/vault/tls.sh first" >&2
    exit 1
fi

helm repo add --force-update hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp

helm upgrade --install vault hashicorp/vault \
  --kube-context "$KUBE_CONTEXT" \
  --namespace vault \
  --version 0.35.0 \
  -f ./values/vault.yaml

phase=""
for _ in $(seq 1 90); do
    phase=$(kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault -o jsonpath='{.status.phase}' 2>/dev/null || true)
    if [ "$phase" = Running ]; then
        break
    fi
    sleep 2
done

kubectl --context "$KUBE_CONTEXT" get pods,pvc -n vault

if [ "$phase" != Running ]; then
    echo "vault-0 is not Running yet (phase: ${phase:-missing}); check kubectl describe pod -n vault vault-0" >&2
    exit 1
fi

current_rev=$(kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault -o jsonpath='{.metadata.labels.controller-revision-hash}' 2>/dev/null || true)
update_rev=$(kubectl --context "$KUBE_CONTEXT" get statefulset vault -n vault -o jsonpath='{.status.updateRevision}' 2>/dev/null || true)
if [ -n "$update_rev" ] && [ -n "$current_rev" ] && [ "$current_rev" != "$update_rev" ]; then
    echo "vault-0 is running revision $current_rev, StatefulSet expects $update_rev (updateStrategy: OnDelete)"
    echo "recreate pod/vault-0 to apply the new spec, then unseal it:"
    echo "  kubectl --context $KUBE_CONTEXT delete pod vault-0 -n vault"
    exit 0
fi

status_rc=0
kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status || status_rc=$?
if [ "$status_rc" -eq 2 ]; then
    echo "vault-0 is sealed or uninitialized: follow docs/07-vault.md for init/unseal, then run ./platform/vault/_run.sh"
elif [ "$status_rc" -ne 0 ]; then
    echo "vault status failed with exit code $status_rc" >&2
    exit "$status_rc"
fi
