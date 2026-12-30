#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../../lib/guard.sh

if ! command -v openssl >/dev/null 2>&1; then
    echo "openssl is required on this machine" >&2
    exit 1
fi

mode=init
case "${1:-}" in
    "")
        ;;
    --renew)
        mode=renew
        ;;
    --rotate-ca)
        mode=rotate-ca
        ;;
    *)
        echo "usage: ./platform/vault/tls.sh [--renew|--rotate-ca]" >&2
        exit 1
        ;;
esac

if [ "$#" -gt 1 ]; then
    echo "usage: ./platform/vault/tls.sh [--renew|--rotate-ca]" >&2
    exit 1
fi

ca_days="${VAULT_CA_DAYS:-3650}"
tls_days="${VAULT_TLS_DAYS:-365}"

for days_var in "$ca_days" "$tls_days"; do
    case "$days_var" in
        ""|*[!0-9]*|0)
            echo "VAULT_CA_DAYS and VAULT_TLS_DAYS must be positive integers" >&2
            exit 1
            ;;
    esac
done

k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

if ! k get namespace vault >/dev/null 2>&1; then
    echo "namespace vault not found: run ./platform/namespaces/_apply.sh first" >&2
    exit 1
fi

umask 077
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

apply_ca_secret() {
    k create secret generic vault-ca -n vault \
      --from-file=ca.crt="$tmp/ca.crt" \
      --from-file=ca.key="$tmp/ca.key" \
      --dry-run=client -o yaml \
      | k apply --server-side --force-conflicts -f -
}

apply_ca_configmap() {
    k create configmap vault-ca -n vault \
      --from-file=ca.crt="$tmp/ca.crt" \
      --dry-run=client -o yaml \
      | k apply --server-side --force-conflicts -f -
}

apply_tls_secret() {
    k create secret generic vault-tls -n vault \
      --from-file=tls.crt="$tmp/tls.crt" \
      --from-file=tls.key="$tmp/tls.key" \
      --from-file=ca.crt="$tmp/ca.crt" \
      --dry-run=client -o yaml \
      | k apply --server-side --force-conflicts -f -
}

load_existing_ca() {
    if ! k get secret vault-ca -n vault >/dev/null 2>&1; then
        echo "Secret vault/vault-ca not found: run ./platform/vault/tls.sh first" >&2
        exit 1
    fi
    k get secret vault-ca -n vault -o jsonpath='{.data.ca\.crt}' | base64 -d > "$tmp/ca.crt"
    k get secret vault-ca -n vault -o jsonpath='{.data.ca\.key}' | base64 -d > "$tmp/ca.key"
    if [ ! -s "$tmp/ca.crt" ] || [ ! -s "$tmp/ca.key" ]; then
        echo "Secret vault/vault-ca is missing ca.crt or ca.key" >&2
        exit 1
    fi
}

generate_ca() {
    cat > "$tmp/ca.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = v3_ca
prompt = no

[dn]
CN = arcane-cluster-vault-ca

[v3_ca]
basicConstraints = critical, CA:TRUE, pathlen:0
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always
EOF
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$tmp/ca.key" 2>/dev/null
    openssl req -x509 -new -key "$tmp/ca.key" -sha256 -days "$ca_days" \
      -config "$tmp/ca.cnf" -out "$tmp/ca.crt"
}

generate_server_cert() {
    cat > "$tmp/server.cnf" <<'EOF'
[req]
distinguished_name = dn
req_extensions = v3_req
prompt = no

[dn]
CN = vault.vault.svc

[v3_req]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectAltName = @alt_names

[v3_ext]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = serverAuth
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid,issuer
subjectAltName = @alt_names

[alt_names]
DNS.1 = vault
DNS.2 = vault.vault
DNS.3 = vault.vault.svc
DNS.4 = vault.vault.svc.cluster.local
DNS.5 = vault-0
DNS.6 = vault-0.vault-internal
DNS.7 = vault-0.vault-internal.vault.svc
DNS.8 = vault-0.vault-internal.vault.svc.cluster.local
DNS.9 = vault-internal
DNS.10 = vault-internal.vault.svc
DNS.11 = vault-internal.vault.svc.cluster.local
DNS.12 = localhost
IP.1 = 127.0.0.1
IP.2 = ::1
EOF
    openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$tmp/tls.key" 2>/dev/null
    openssl req -new -key "$tmp/tls.key" -config "$tmp/server.cnf" -out "$tmp/tls.csr"
    openssl x509 -req -in "$tmp/tls.csr" \
      -CA "$tmp/ca.crt" -CAkey "$tmp/ca.key" \
      -CAcreateserial -CAserial "$tmp/ca.srl" \
      -out "$tmp/tls.crt" -days "$tls_days" -sha256 \
      -extfile "$tmp/server.cnf" -extensions v3_ext 2>/dev/null
    openssl verify -CAfile "$tmp/ca.crt" "$tmp/tls.crt"
}

ca_exists=0
tls_exists=0
if k get secret vault-ca -n vault >/dev/null 2>&1; then
    ca_exists=1
fi
if k get secret vault-tls -n vault >/dev/null 2>&1; then
    tls_exists=1
fi

case "$mode" in
    init)
        if [ "$ca_exists" -eq 1 ] && [ "$tls_exists" -eq 1 ]; then
            if ! k get configmap vault-ca -n vault >/dev/null 2>&1; then
                load_existing_ca
                apply_ca_configmap
            fi
            echo "vault-ca and vault-tls already exist in namespace vault (use --renew or --rotate-ca to replace)"
            exit 0
        fi
        if [ "$ca_exists" -eq 1 ]; then
            load_existing_ca
        else
            generate_ca
            apply_ca_secret
        fi
        generate_server_cert
        apply_tls_secret
        apply_ca_configmap
        ;;
    renew)
        load_existing_ca
        generate_server_cert
        apply_tls_secret
        apply_ca_configmap
        ;;
    rotate-ca)
        generate_ca
        generate_server_cert
        apply_ca_secret
        apply_tls_secret
        apply_ca_configmap
        ;;
esac

openssl x509 -in "$tmp/ca.crt" -noout -subject -dates
openssl x509 -in "$tmp/tls.crt" -noout -subject -dates

if [ "$mode" = renew ]; then
    echo "server certificate renewed: recreate pod/vault-0 (kubectl --context $KUBE_CONTEXT delete pod vault-0 -n vault) and unseal it"
elif [ "$mode" = rotate-ca ]; then
    echo "CA and server certificate rotated: sync ConfigMap vault-ca to consumer namespaces (./platform/vault/sync-ca.sh <ns>...), recreate pod/vault-0, and unseal it"
fi
