#!/usr/bin/env bash
set -euo pipefail

VERSION=${VERSION:-v0.0.39}
UPSTREAM=https://raw.githubusercontent.com/rancher/local-path-provisioner/${VERSION}/deploy/local-path-storage.yaml
OUTPUT=local-path-provisioner.yaml

cd "$(dirname "$0")"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT

curl -fsSL "$UPSTREAM" -o "$tmp"

awk '
  function flush() {
      if (buf != "") {
          if (buf !~ /\nkind: StorageClass\n/ && buf !~ /^kind: StorageClass\n/) {
              if (n++) printf "---\n"
              printf "%s", buf
          }
      }
      buf = ""
  }
  /^---$/ { flush(); next }
  { buf = buf $0 "\n" }
  END { flush() }
' "$tmp" > "$OUTPUT"

echo "version:  $VERSION"
echo "upstream: $(sha256sum < "$tmp" | cut -d' ' -f1)"
echo "output:   $(sha256sum < "$OUTPUT" | cut -d' ' -f1)"
