#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "$0")" || exit
. ../lib/guard.sh
require CP_NAME CP_IP WORKER_NAME WORKER_IP POD_SUBNET

fails=0
warns=0
ok() { printf 'OK    %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
warn() { printf 'WARN  %s\n' "$*"; warns=$((warns + 1)); }
info() { printf 'INFO  %s\n' "$*"; }

k() { kubectl --context "$KUBE_CONTEXT" "$@"; }

check_pods_ready() {
    local ns=$1 label=$2 min=$3
    local rows total ready title=$ns
    if [ -n "$label" ]; then
        title="$ns ($label)"
        rows=$(k get pods -n "$ns" -l "$label" -o jsonpath='{range .items[*]}{.metadata.name} {.status.phase} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' 2>/dev/null)
    else
        rows=$(k get pods -n "$ns" -o jsonpath='{range .items[*]}{.metadata.name} {.status.phase} {range .status.conditions[?(@.type=="Ready")]}{.status}{end}{"\n"}{end}' 2>/dev/null)
    fi
    if [ -z "$rows" ]; then
        fail "$title: no pods found"
        return
    fi
    total=$(printf '%s\n' "$rows" | grep -c . || true)
    ready=$(printf '%s\n' "$rows" | grep -c ' Running True$' || true)
    if [ "$total" -lt "$min" ]; then
        fail "$title: found $total pod(s), expected at least $min"
    elif [ "$ready" -ne "$total" ]; then
        fail "$title: $ready/$total pods Ready"
    else
        ok "$title: $ready/$total Ready"
    fi
}

for pair in "${CP_NAME}:${CP_IP}" "${WORKER_NAME}:${WORKER_IP}"; do
    node=${pair%%:*}
    expected_ip=${pair#*:}
    ready=$(k get node "$node" -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}' 2>/dev/null)
    ip=$(k get node "$node" -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}' 2>/dev/null)
    if [ "$ready" != True ]; then
        fail "node $node is not Ready (status: ${ready:-missing})"
    elif [ "$ip" != "$expected_ip" ]; then
        fail "node $node InternalIP is ${ip:-missing}, expected $expected_ip"
    else
        ok "node $node Ready ($ip)"
    fi
done

check_pods_ready kube-flannel app=flannel 2

sc_default=$(k get sc local-path -o jsonpath='{.metadata.annotations.storageclass\.kubernetes\.io/is-default-class}' 2>/dev/null)
sc_reclaim=$(k get sc local-path -o jsonpath='{.reclaimPolicy}' 2>/dev/null)
sc_mode=$(k get sc local-path -o jsonpath='{.volumeBindingMode}' 2>/dev/null)
if [ "$sc_default" = true ] && [ "$sc_reclaim" = Delete ] && [ "$sc_mode" = WaitForFirstConsumer ]; then
    ok "StorageClass local-path (default, Delete, WaitForFirstConsumer)"
else
    fail "StorageClass local-path mismatch (default=${sc_default:-no}, reclaim=${sc_reclaim:-?}, mode=${sc_mode:-?})"
fi

scr_reclaim=$(k get sc local-path-retain -o jsonpath='{.reclaimPolicy}' 2>/dev/null)
scr_mode=$(k get sc local-path-retain -o jsonpath='{.volumeBindingMode}' 2>/dev/null)
if [ "$scr_reclaim" = Retain ] && [ "$scr_mode" = WaitForFirstConsumer ]; then
    ok "StorageClass local-path-retain (Retain, WaitForFirstConsumer)"
else
    fail "StorageClass local-path-retain mismatch (reclaim=${scr_reclaim:-missing}, mode=${scr_mode:-?})"
fi
check_pods_ready local-path-storage app=local-path-provisioner 1

ms_avail=$(k get apiservice v1beta1.metrics.k8s.io -o jsonpath='{.status.conditions[?(@.type=="Available")].status}' 2>/dev/null)
if [ "$ms_avail" = True ] && k top nodes >/dev/null 2>&1; then
    ok "metrics-server Available and kubectl top nodes works"
else
    fail "metrics-server not ready (Available=${ms_avail:-missing})"
fi

gc_acc=$(k get gatewayclass traefik -o jsonpath='{.status.conditions[?(@.type=="Accepted")].status}' 2>/dev/null)
gw_prog=$(k get gateway traefik-gateway -n traefik -o jsonpath='{.status.conditions[?(@.type=="Programmed")].status}' 2>/dev/null)
if [ "$gc_acc" = True ] && [ "$gw_prog" = True ]; then
    ok "GatewayClass traefik Accepted, Gateway traefik/traefik-gateway Programmed"
else
    fail "Gateway not ready (GatewayClass Accepted=${gc_acc:-missing}, Gateway Programmed=${gw_prog:-missing})"
fi

svc_type=$(k get svc traefik -n traefik -o jsonpath='{.spec.type}' 2>/dev/null)
svc_ports=$(k get svc traefik -n traefik -o jsonpath='{range .spec.ports[*]}{.nodePort} {end}' 2>/dev/null)
if [ "$svc_type" = NodePort ] && grep -qw 30080 <<< "$svc_ports" && grep -qw 30081 <<< "$svc_ports"; then
    ok "Service traefik/traefik NodePort (30080, 30081)"
else
    fail "Service traefik/traefik mismatch (type=${svc_type:-missing}, nodePorts='${svc_ports:-none}')"
fi
check_pods_ready traefik "" 1

vault_port=$(k get svc vault -n vault -o jsonpath='{.spec.ports[?(@.port==8200)].port}' 2>/dev/null)
vault_port_name=$(k get svc vault -n vault -o jsonpath='{.spec.ports[?(@.port==8200)].name}' 2>/dev/null)
if [ "$vault_port" = 8200 ] && [ "$vault_port_name" = https ]; then
    ok "Service vault/vault on port 8200 (https)"
else
    fail "Service vault/vault mismatch (port=${vault_port:-missing}, name=${vault_port_name:-missing}, expected 8200/https)"
fi

pvc_phase=$(k get pvc data-vault-0 -n vault -o jsonpath='{.status.phase}' 2>/dev/null)
pvc_sc=$(k get pvc data-vault-0 -n vault -o jsonpath='{.spec.storageClassName}' 2>/dev/null)
if [ "$pvc_phase" = Bound ] && [ "$pvc_sc" = local-path-retain ]; then
    ok "Vault PVC data-vault-0 Bound (local-path-retain)"
else
    fail "Vault PVC data-vault-0 mismatch (phase=${pvc_phase:-missing}, storageClass=${pvc_sc:-none})"
fi

vault_tls_dir=$(mktemp -d)
trap 'rm -rf "$vault_tls_dir"' EXIT
vault_tls_key=$(k get secret vault-tls -n vault -o jsonpath='{.data.tls\.key}' 2>/dev/null)
k get secret vault-tls -n vault -o jsonpath='{.data.tls\.crt}' 2>/dev/null | base64 -d > "$vault_tls_dir/tls.crt" 2>/dev/null || true
k get configmap vault-ca -n vault -o jsonpath='{.data.ca\.crt}' 2>/dev/null > "$vault_tls_dir/ca.crt" || true
if [ -z "$vault_tls_key" ] || [ ! -s "$vault_tls_dir/tls.crt" ] || [ ! -s "$vault_tls_dir/ca.crt" ]; then
    fail "Vault TLS material missing (Secret vault/vault-tls or ConfigMap vault/vault-ca)"
elif ! command -v openssl >/dev/null 2>&1; then
    ok "Vault TLS Secret vault/vault-tls and ConfigMap vault/vault-ca present"
    warn "openssl not found on workstation: skipping Vault TLS certificate verification"
elif ! openssl verify -CAfile "$vault_tls_dir/ca.crt" "$vault_tls_dir/tls.crt" >/dev/null 2>&1; then
    fail "Vault TLS certificate in Secret vault/vault-tls does not verify against ConfigMap vault/vault-ca"
else
    cert_end=$(openssl x509 -in "$vault_tls_dir/tls.crt" -noout -enddate 2>/dev/null | cut -d= -f2-)
    if ! openssl x509 -in "$vault_tls_dir/tls.crt" -noout -checkend 0 >/dev/null 2>&1; then
        fail "Vault TLS certificate expired ($cert_end); run ./platform/vault/tls.sh --renew"
    elif ! openssl x509 -in "$vault_tls_dir/tls.crt" -noout -checkend 2592000 >/dev/null 2>&1; then
        ok "Vault TLS Secret vault/vault-tls verified against ConfigMap vault/vault-ca"
        warn "Vault TLS certificate expires within 30 days ($cert_end); run ./platform/vault/tls.sh --renew"
    else
        ok "Vault TLS Secret vault/vault-tls verified against ConfigMap vault/vault-ca (expires $cert_end)"
    fi
fi

vault_addr=$(k exec -n vault vault-0 -- printenv VAULT_ADDR 2>/dev/null)
vault_cacert=$(k exec -n vault vault-0 -- printenv VAULT_CACERT 2>/dev/null)
vault_status=$(k exec -n vault vault-0 -- vault status -address=https://vault.vault.svc:8200 -format=json 2>/dev/null)
if [ "$vault_addr" != "https://127.0.0.1:8200" ] || [ -z "$vault_cacert" ]; then
    fail "Vault pod TLS env mismatch (VAULT_ADDR=${vault_addr:-unset}, VAULT_CACERT=${vault_cacert:-unset})"
elif [ -z "$vault_status" ]; then
    fail "Vault: cannot read vault status over TLS at https://vault.vault.svc:8200 from vault-0"
else
    v_init=$(grep -oE '"initialized":[[:space:]]*(true|false)' <<< "$vault_status" | grep -oE 'true|false')
    v_sealed=$(grep -oE '"sealed":[[:space:]]*(true|false)' <<< "$vault_status" | grep -oE 'true|false')
    v_storage=$(grep -oE '"storage_type":[[:space:]]*"[^"]+"' <<< "$vault_status" | cut -d'"' -f4)
    if [ "$v_init" != true ]; then
        fail "Vault is not initialized (see docs/07-vault.md)"
    elif [ "$v_sealed" != false ]; then
        fail "Vault is sealed (unseal vault-0, see docs/07-vault.md)"
    else
        ok "Vault initialized and unsealed over TLS (https://vault.vault.svc:8200, storage_type=${v_storage:-?})"
        if [ "$v_storage" != file ]; then
            warn "Vault storage_type is '${v_storage:-?}', expected 'file'"
        fi
    fi
fi

if [ -n "${VAULT_TOKEN:-}" ] && [ "${v_init:-}" = true ] && [ "${v_sealed:-}" = false ]; then
    quoted_token="'${VAULT_TOKEN//\'/\'\\\'\'}'"
    v_secrets=$(printf 'export VAULT_TOKEN=%s\nvault secrets list -detailed\n' "$quoted_token" | k exec -i -n vault vault-0 -- sh 2>/dev/null)
    v_auth=$(printf 'export VAULT_TOKEN=%s\nvault auth list -format=json\n' "$quoted_token" | k exec -i -n vault vault-0 -- sh 2>/dev/null)
    if grep -Eq '^secret/.*version:2' <<< "$v_secrets"; then
        ok "Vault KV v2 mounted at secret/"
    else
        fail "Vault KV v2 missing at secret/"
    fi
    if grep -q '"kubernetes/"' <<< "$v_auth"; then
        ok "Vault kubernetes auth mounted at kubernetes/"
    else
        fail "Vault kubernetes auth missing at kubernetes/"
    fi
else
    info "Vault mounts check skipped (pass VAULT_TOKEN=... ./platform/_verify.sh to verify secret/ and kubernetes/)"
fi

for crd in externalsecrets.external-secrets.io secretstores.external-secrets.io; do
    crd_v1=$(k get crd "$crd" -o jsonpath='{.spec.versions[?(@.name=="v1")].served}' 2>/dev/null)
    if [ "$crd_v1" = true ]; then
        ok "CRD $crd (v1)"
    else
        fail "CRD $crd v1 not served"
    fi
done
check_pods_ready external-secrets "" 3

check_pods_ready reloader "" 1

echo
echo "$fails fail, $warns warn"
[ "$fails" -eq 0 ]
