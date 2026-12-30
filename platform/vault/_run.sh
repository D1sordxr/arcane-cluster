#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

if ! kubectl --context "$KUBE_CONTEXT" get pod vault-0 -n vault >/dev/null 2>&1; then
    echo "vault-0 not found: run ./platform/helm/vault.sh first" >&2
    exit 1
fi

vault_addr=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- printenv VAULT_ADDR 2>/dev/null || true)
vault_cacert=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- printenv VAULT_CACERT 2>/dev/null || true)
if [ "$vault_addr" != "https://127.0.0.1:8200" ] || [ -z "$vault_cacert" ]; then
    echo "vault-0 is not configured for TLS (VAULT_ADDR=${vault_addr:-unset}, VAULT_CACERT=${vault_cacert:-unset}): run ./platform/helm/vault.sh and recreate pod/vault-0" >&2
    exit 1
fi

status_json=$(kubectl --context "$KUBE_CONTEXT" exec -n vault vault-0 -- vault status -format=json 2>/dev/null || true)
if [ -z "$status_json" ]; then
    echo "cannot read vault status over TLS from vault-0: check TLS secret and pod logs" >&2
    exit 1
fi
if grep -q '"initialized":[[:space:]]*false' <<< "$status_json"; then
    echo "vault is not initialized: run vault operator init and unseal first, see docs/07-vault.md" >&2
    exit 1
fi
if grep -q '"sealed":[[:space:]]*true' <<< "$status_json"; then
    echo "vault is sealed: unseal vault-0 first, see docs/07-vault.md" >&2
    exit 1
fi

kubectl --context "$KUBE_CONTEXT" wait --for=condition=Ready pod/vault-0 -n vault --timeout=120s

if [ -z "${VAULT_TOKEN:-}" ]; then
    if [ -t 0 ]; then
        read -rs -p "Vault token: " VAULT_TOKEN
        echo >&2
    else
        echo "VAULT_TOKEN is not set" >&2
        exit 1
    fi
fi

if [ -z "${VAULT_TOKEN:-}" ]; then
    echo "VAULT_TOKEN is empty" >&2
    exit 1
fi

case "$VAULT_TOKEN" in
    *$'\n'*)
        echo "VAULT_TOKEN must not contain newlines" >&2
        exit 1
        ;;
esac

quoted_token="'${VAULT_TOKEN//\'/\'\\\'\'}'"
{
    printf 'export VAULT_TOKEN=%s\n' "$quoted_token"
    cat auth-kubernetes.sh
} | kubectl --context "$KUBE_CONTEXT" exec -i -n vault vault-0 -- sh
