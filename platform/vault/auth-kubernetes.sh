#!/usr/bin/env sh
set -eu

secrets=$(vault secrets list -detailed)
if printf '%s\n' "$secrets" | grep -q '^secret/'; then
    if ! printf '%s\n' "$secrets" | grep '^secret/' | grep -q 'version:2'; then
        echo "secret/ is already mounted but is not kv v2" >&2
        exit 1
    fi
else
    vault secrets enable -path=secret kv-v2
fi

auths=$(vault auth list -format=json)
if ! printf '%s\n' "$auths" | grep -q '"kubernetes/"'; then
    vault auth enable kubernetes
fi

vault write auth/kubernetes/config \
    kubernetes_host="https://kubernetes.default.svc:443"

vault secrets list
vault auth list
