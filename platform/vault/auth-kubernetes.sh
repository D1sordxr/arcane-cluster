#!/usr/bin/env sh
set -eu

vault secrets list -format=json | grep -q '"secret/"' || vault secrets enable -path=secret kv-v2

vault auth list -format=json | grep -q '"kubernetes/"' || vault auth enable kubernetes

vault write auth/kubernetes/config \
    kubernetes_host="https://kubernetes.default.svc:443"

vault secrets list
vault auth list
