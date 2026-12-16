#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

helm repo add hashicorp https://helm.releases.hashicorp.com
helm repo update hashicorp

helm upgrade --install vault hashicorp/vault \
  --namespace vault \
  --version 0.35.0 \
  -f ./values/vault.yaml \
  --wait

kubectl get pods -n vault
