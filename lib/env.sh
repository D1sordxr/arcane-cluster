ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if [ ! -f "$ROOT/cluster.env" ]; then
    echo "missing $ROOT/cluster.env: copy cluster.env.example and fill it in" >&2
    exit 1
fi

set -a
. "$ROOT/cluster.env"
set +a

require() {
    for name in "$@"; do
        if [ -z "${!name:-}" ]; then
            echo "cluster.env: $name is empty" >&2
            exit 1
        fi
    done
}
