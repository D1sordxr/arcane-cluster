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

kubectl --context "$KUBE_CONTEXT" get pods -n vault
