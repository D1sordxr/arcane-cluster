#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/guard.sh

steps=(
    namespaces/_apply.sh
    storage/_apply.sh
    gateway-api/_apply.sh
    helm/metrics-server.sh
    helm/traefik.sh
    helm/vault.sh
    vault/_run.sh
    helm/eso.sh
    helm/reloader.sh
)

for step in "${steps[@]}"; do
    echo "==> $step"
    "./$step"
done
