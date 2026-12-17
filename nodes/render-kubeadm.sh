#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/env.sh
require CP_IP CP_ENDPOINT CP_DNS_NAME POD_SUBNET

OUTPUT=kubeadm.yaml
tmp=$(mktemp "${OUTPUT}.XXXXXX")
trap 'rm -f "$tmp"' EXIT

envsubst "\${CP_IP} \${CP_ENDPOINT} \${CP_DNS_NAME} \${POD_SUBNET}" < kubeadm.yaml.tmpl > "$tmp"

if grep -qF "\${" "$tmp"; then
    echo "render failed: unresolved variables left in $OUTPUT" >&2
    exit 1
fi

chmod 0644 "$tmp"
mv "$tmp" "$OUTPUT"

echo "rendered:   $(pwd)/$OUTPUT"
echo "/etc/hosts: $CP_IP $CP_ENDPOINT"
