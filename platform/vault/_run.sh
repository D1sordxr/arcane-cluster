#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

kubectl --context "$KUBE_CONTEXT" exec -i -n vault vault-0 -- sh < auth-kubernetes.sh
