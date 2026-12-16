#!/usr/bin/env bash
set -euo pipefail

VERSION=${VERSION:-v0.28.11}
UPSTREAM=https://github.com/flannel-io/flannel/releases/download/${VERSION}/kube-flannel.yml
OUTPUT=kube-flannel.upstream.yml

cd "$(dirname "$0")"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

curl -fsSL "$UPSTREAM" -o "$tmp"
cat "$tmp" > "$OUTPUT"

echo "version:  $VERSION"
echo "upstream: $(sha256sum < "$OUTPUT" | cut -d' ' -f1)"
