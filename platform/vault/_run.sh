#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

kubectl cp auth-kubernetes.sh vault/vault-0:/tmp/auth-kubernetes.sh
kubectl exec -n vault vault-0 -- sh /tmp/auth-kubernetes.sh
