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
    vault/tls.sh
    helm/vault.sh
    helm/eso.sh
    helm/reloader.sh
)

for step in "${steps[@]}"; do
    echo "==> $step"
    "./$step"
done

echo "==> vault/_run.sh"
status_json=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status -format=json 2>/dev/null || true)
if grep -q '"initialized":[[:space:]]*true' <<< "$status_json" && grep -q '"sealed":[[:space:]]*false' <<< "$status_json"; then
    if [ -n "${VAULT_TOKEN:-}" ]; then
        ./vault/_run.sh
    else
        echo "vault is unsealed; set VAULT_TOKEN and run ./platform/vault/_run.sh to configure KV v2 and kubernetes auth"
    fi
else
    echo "vault is uninitialized or sealed: complete init/unseal per docs/07-vault.md, then run ./platform/vault/_run.sh"
fi
