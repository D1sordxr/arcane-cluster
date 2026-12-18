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
  -f ./values/vault.yaml \
  --wait

for _ in $(seq 1 30); do
    if kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault >/dev/null 2>&1; then
        break
    fi
    sleep 2
done
kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready pod/vault-0 -n vault --timeout=300s

kubectl --context "$KUBE_CONTEXT" get pods -n vault
