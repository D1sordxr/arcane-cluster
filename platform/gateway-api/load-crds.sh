#!/usr/bin/env bash
set -euo pipefail

VERSION=${VERSION:-v1.7.0}
UPSTREAM=https://github.com/kubernetes-sigs/gateway-api/releases/download/${VERSION}/standard-install.yaml
OUTPUT=standard-install.yaml

cd "$(dirname "$0")"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

curl -fsSL "$UPSTREAM" -o "$tmp"
cat "$tmp" > "$OUTPUT"

echo "version:  $VERSION"
echo "upstream: $(sha256sum < "$OUTPUT" | cut -d' ' -f1)"
