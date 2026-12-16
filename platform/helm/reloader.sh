#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add stakater https://stakater.github.io/stakater-charts
helm repo update stakater

helm upgrade --install reloader stakater/reloader \
  --namespace reloader \
  --version 2.2.21 \
  --wait

kubectl get pods -n reloader
