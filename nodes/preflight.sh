#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "$0")"
. ../lib/env.sh
require K8S_MINOR CP_NAME CP_IP WORKER_NAME WORKER_IP CP_ENDPOINT FLANNEL_IFACE

fails=0
warns=0
ok() { printf 'OK    %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; fails=$((fails + 1)); }
warn() { printf 'WARN  %s\n' "$*"; warns=$((warns + 1)); }
info() { printf 'INFO  %s\n' "$*"; }
minor() { grep -oE 'v[0-9]+\.[0-9]+' | head -1; }

if [ "$CP_NAME" = "$WORKER_NAME" ] || [ "$CP_IP" = "$WORKER_IP" ]; then
    fail "cluster.env: control-plane and worker must have different names and addresses"
fi

ts_ip=$(tailscale ip -4 2>/dev/null)
case "$ts_ip" in
    "$CP_IP") role=control-plane; name=$CP_NAME; peer=$WORKER_IP ;;
    "$WORKER_IP") role=worker; name=$WORKER_NAME; peer=$CP_IP ;;
    "") fail "tailscale: not installed or not logged in"; role=unknown ;;
    *) fail "tailscale: address $ts_ip is neither CP_IP nor WORKER_IP"; role=unknown ;;
esac

if [ "$role" != unknown ]; then
    ok "tailscale: $ts_ip, this node is the $role"
    if [ "$(hostname)" = "$name" ]; then
        ok "hostname is $name"
    else
        warn "hostname is $(hostname), cluster.env expects $name; node names must differ"
    fi
    pong=$(timeout 30 tailscale ping -c 5 "$peer" 2>&1 | grep pong | tail -1)
    if [ -z "$pong" ]; then
        fail "tailscale ping $peer: no answer"
    elif echo "$pong" | grep -q 'via DERP'; then
        warn "tailscale ping $peer: only through a DERP relay, pod traffic will be slow"
    else
        ok "tailscale ping $peer: direct connection"
    fi
fi

if ip link show "$FLANNEL_IFACE" >/dev/null 2>&1; then
    ok "interface $FLANNEL_IFACE exists"
else
    fail "interface $FLANNEL_IFACE is missing"
fi

if [ -z "$(swapon --noheadings --show 2>/dev/null)" ]; then
    ok "swap is off"
else
    fail "swap is on: kubelet will not start"
fi
if grep -Eq '^[^#].*\sswap\s' /etc/fstab; then
    fail "swap is still in /etc/fstab: it comes back after a reboot"
fi

for module in overlay br_netfilter; do
    if ! lsmod | grep -qw "^$module"; then
        fail "module $module is not loaded"
    elif ! grep -rqsx "$module" /etc/modules-load.d/; then
        warn "module $module is loaded but not in /etc/modules-load.d, gone after a reboot"
    else
        ok "module $module"
    fi
done

for key in net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables; do
    if [ "$(sysctl -n "$key" 2>/dev/null)" = 1 ]; then
        ok "sysctl $key = 1"
    else
        fail "sysctl $key is not 1"
    fi
done

if systemctl cat docker.service >/dev/null 2>&1 || command -v dockerd >/dev/null; then
    warn "Docker is installed: check the containerd items below and see docs/00-prerequisites.md"
fi

config=/etc/containerd/config.toml
if ! systemctl is-active --quiet containerd; then
    fail "containerd is not running"
elif [ ! -f "$config" ]; then
    fail "containerd: no $config, defaults use cgroupfs"
else
    ok "containerd is running"
    if grep -Eq '^\s*disabled_plugins.*"cri"' "$config"; then
        fail "containerd: CRI plugin is disabled in $config, kubelet cannot talk to it"
    fi
    if grep -q 'SystemdCgroup = true' "$config"; then
        ok "containerd: SystemdCgroup = true"
    else
        fail "containerd: SystemdCgroup is not true"
    fi
fi

kubeadm_v=$(kubeadm version -o short 2>/dev/null | minor)
kubelet_v=$(kubelet --version 2>/dev/null | minor)
kubectl_v=$(kubectl version --client 2>/dev/null | minor)
if [ -z "$kubeadm_v" ] || [ -z "$kubelet_v" ] || [ -z "$kubectl_v" ]; then
    fail "kubeadm, kubelet or kubectl is not installed"
elif [ "$kubeadm_v" != "$kubelet_v" ] || [ "$kubeadm_v" != "$kubectl_v" ]; then
    fail "versions differ: kubeadm $kubeadm_v, kubelet $kubelet_v, kubectl $kubectl_v"
else
    ok "kubeadm, kubelet, kubectl: $kubeadm_v"
    if [ "$kubeadm_v" != "$K8S_MINOR" ]; then
        warn "installed $kubeadm_v, cluster.env says K8S_MINOR=$K8S_MINOR"
    fi
fi
held=$(apt-mark showhold 2>/dev/null)
for package in kubeadm kubelet kubectl; do
    if ! echo "$held" | grep -qx "$package"; then
        warn "$package is not on hold: apt upgrade can move it past the cluster version"
    fi
done

if systemctl show kubelet -p After --value 2>/dev/null | grep -qw tailscaled.service; then
    ok "kubelet starts after tailscaled"
else
    fail "kubelet does not wait for tailscaled: no drop-in in kubelet.service.d"
fi

resolved=$(getent hosts "$CP_ENDPOINT" | awk '{print $1; exit}')
if [ "$resolved" = "$CP_IP" ]; then
    ok "$CP_ENDPOINT resolves to $CP_IP"
else
    fail "$CP_ENDPOINT resolves to '${resolved:-nothing}', expected $CP_IP"
fi

if [ "$role" = worker ]; then
    if grep -q -- "--node-ip=$WORKER_IP" /etc/default/kubelet 2>/dev/null; then
        ok "kubelet node-ip is $WORKER_IP"
    else
        fail "kubelet node-ip is not set in /etc/default/kubelet"
    fi
fi

if [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]; then
    ok "clock is synchronized"
else
    warn "clock is not synchronized: certificates depend on it"
fi

if ls /sys/class/power_supply/BAT* >/dev/null 2>&1; then
    if grep -rqs '^HandleLidSwitch=ignore' /etc/systemd/logind.conf /etc/systemd/logind.conf.d/; then
        ok "laptop: lid close is ignored"
    else
        warn "laptop: closing the lid will suspend the node"
    fi
    if [ "$(systemctl is-enabled sleep.target 2>/dev/null)" = masked ]; then
        ok "laptop: sleep is disabled"
    else
        warn "laptop: the node can go to sleep"
    fi
fi

uuid=$(cat /sys/class/dmi/id/product_uuid 2>/dev/null)
if [ -n "$uuid" ]; then
    info "product_uuid $uuid: must differ from the other node"
else
    info "product_uuid is readable only as root: sudo cat /sys/class/dmi/id/product_uuid"
fi

echo
echo "$fails fail, $warns warn"
[ "$fails" -eq 0 ]
