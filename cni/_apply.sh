#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

MANIFEST=kube-flannel.yml
if [ ! -f "$MANIFEST" ]; then
    echo "missing $MANIFEST: run ./render-flannel.sh first" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" apply -f "$MANIFEST"
