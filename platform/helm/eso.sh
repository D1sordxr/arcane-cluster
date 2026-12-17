#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add --force-update external-secrets https://charts.external-secrets.io
helm repo update external-secrets

helm upgrade --install external-secrets external-secrets/external-secrets \
  --kube-context "$KUBE_CONTEXT" \
  --namespace external-secrets \
  --version 2.15.0 \
  --wait

kubectl --context "$KUBE_CONTEXT" get pods -n external-secrets
