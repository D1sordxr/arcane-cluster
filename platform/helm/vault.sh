#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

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

status_rc=0
kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status || status_rc=$?
if [ "$status_rc" -eq 2 ]; then
    echo "vault-0 is sealed or uninitialized: follow docs/07-vault.md for init/unseal, then run ./platform/vault/_run.sh"
fi
