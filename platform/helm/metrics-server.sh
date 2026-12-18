#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add --force-update metrics-server https://kubernetes-sigs.github.io/metrics-server/
helm repo update metrics-server

helm upgrade --install metrics-server metrics-server/metrics-server \
  --kube-context "$KUBE_CONTEXT" \
  --namespace kube-system \
  --version 3.14.0 \
  -f ./values/metrics-server.yaml \
  --wait

kubectl --context "$KUBE_CONTEXT" get pods -n kube-system -l app.kubernetes.io/name=metrics-server
