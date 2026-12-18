#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add --force-update traefik https://traefik.github.io/charts
helm repo update traefik

helm upgrade --install traefik traefik/traefik \
  --kube-context "$KUBE_CONTEXT" \
  --namespace traefik \
  --version 43.3.1 \
  -f ./values/traefik.yaml \
  --wait

kubectl --context "$KUBE_CONTEXT" get pods,svc,gateway -n traefik
