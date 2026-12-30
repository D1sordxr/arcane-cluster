#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

if [ "$#" -lt 1 ]; then
    echo "usage: ./platform/vault/sync-ca.sh <namespace> [namespace ...]" >&2
    exit 1
fi

k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

if ! k get configmap vault-ca -n vault -o jsonpath='{.data.ca\.crt}' > "$tmp/ca.crt" 2>/dev/null || [ ! -s "$tmp/ca.crt" ]; then
    echo "ConfigMap vault/vault-ca (key ca.crt) not found: run ./platform/vault/tls.sh first" >&2
    exit 1
fi

for ns in "$@"; do
    if [ "$ns" = vault ]; then
        echo "skipping vault (source namespace)"
        continue
    fi
    if ! k get namespace "$ns" >/dev/null 2>&1; then
        echo "namespace '$ns' not found" >&2
        exit 1
    fi
    k create configmap vault-ca -n "$ns" \
      --from-file=ca.crt="$tmp/ca.crt" \
      --dry-run=client -o yaml \
      | k apply --server-side --force-conflicts -f -
done
