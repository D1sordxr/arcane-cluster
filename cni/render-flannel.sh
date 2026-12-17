#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/env.sh
require FLANNEL_IFACE CP_IP POD_SUBNET

INPUT=kube-flannel.upstream.yml
OUTPUT=kube-flannel.yml
APISERVER_PORT=${APISERVER_PORT:-6443}

if [ ! -f "$INPUT" ]; then
    echo "missing $INPUT: run ./load-flannel.sh first" >&2
    exit 1
fi

tmp=$(mktemp "${OUTPUT}.XXXXXX")
trap 'rm -f "$tmp"' EXIT

awk -v iface="$FLANNEL_IFACE" -v host="$CP_IP" -v port="$APISERVER_PORT" -v net="$POD_SUBNET" '
    /^      "Network": "10\.244\.0\.0\/16",$/ {
        print "      \"Network\": \"" net "\","
        next
    }
    { print }
    /^        - --kube-subnet-mgr$/ {
        print "        - --iface=" iface
    }
    /^        env:$/ {
        print "        - name: KUBERNETES_SERVICE_HOST"
        print "          value: \"" host "\""
        print "        - name: KUBERNETES_SERVICE_PORT"
        print "          value: \"" port "\""
    }
' "$INPUT" > "$tmp"

expect_once() {
    local count
    count=$(grep -cxF -- "$1" "$tmp" || true)
    if [ "$count" -ne 1 ]; then
        echo "patch failed: expected 1 match for '$1', got $count" >&2
        exit 1
    fi
}

expect_once "        - --iface=${FLANNEL_IFACE}"
expect_once "        - name: KUBERNETES_SERVICE_HOST"
expect_once "        - name: KUBERNETES_SERVICE_PORT"
expect_once "      \"Network\": \"${POD_SUBNET}\","

chmod 0644 "$tmp"
mv "$tmp" "$OUTPUT"

echo "iface:     $FLANNEL_IFACE"
echo "apiserver: ${CP_IP}:${APISERVER_PORT}"
echo "network:   $POD_SUBNET"
echo "output:    $(pwd)/$OUTPUT"
