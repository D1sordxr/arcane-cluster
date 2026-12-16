#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/env.sh
require CP_IP CP_ENDPOINT POD_SUBNET
export CP_DNS_NAME=${CP_DNS_NAME:-$CP_ENDPOINT}

envsubst '${CP_IP} ${CP_ENDPOINT} ${CP_DNS_NAME} ${POD_SUBNET}' < kubeadm.yaml.tmpl > kubeadm.yaml

if grep -qF '${' kubeadm.yaml; then
    echo "render failed: unresolved variables left in kubeadm.yaml" >&2
    exit 1
fi

echo "rendered:   $(pwd)/kubeadm.yaml"
echo "/etc/hosts: $CP_IP $CP_ENDPOINT"
