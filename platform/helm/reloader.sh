#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add --force-update stakater https://stakater.github.io/stakater-charts
helm repo update stakater

helm upgrade --install reloader stakater/reloader \
  --kube-context "$KUBE_CONTEXT" \
  --namespace reloader \
  --version 2.2.21 \
  --wait

kubectl --context "$KUBE_CONTEXT" get pods -n reloader
