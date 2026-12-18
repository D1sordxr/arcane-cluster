#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

MANIFEST=standard-install.yaml
if [ ! -f "$MANIFEST" ]; then
    echo "missing $MANIFEST: run ./load-crds.sh first" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" apply --server-side -f "$MANIFEST"
kubectl --context "$KUBE_CONTEXT" wait --for=condition=Established --timeout=60s \
  crd/gatewayclasses.gateway.networking.k8s.io \
  crd/gateways.gateway.networking.k8s.io \
  crd/httproutes.gateway.networking.k8s.io
