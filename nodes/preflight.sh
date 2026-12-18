#!/usr/bin/env bash
set -uo pipefail

cd "$(dirname "$0")" || exit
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

if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
    ok "cgroup v2"
else
    fail "cgroup v2 is required for Kubernetes ${K8S_MINOR}"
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
    elif grep -q 'via DERP' <<< "$pong"; then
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
    if ! grep -Eq "^${module}[[:space:]]" /proc/modules && [ ! -d "/sys/module/${module}" ]; then
        fail "module $module is not loaded"
    elif ! grep -rqsx "$module" /etc/modules-load.d/; then
        warn "module $module is loaded but not in /etc/modules-load.d, gone after a reboot"
    else
        ok "module $module"
    fi
done

for key in net.ipv4.ip_forward net.bridge.bridge-nf-call-iptables net.bridge.bridge-nf-call-ip6tables; do
    if [ "$(sysctl -n "$key" 2>/dev/null)" != 1 ]; then
        fail "sysctl $key is not 1"
    elif ! grep -rqsE "^[[:space:]]*${key//./\\.}[[:space:]]*=[[:space:]]*1([[:space:]]|$)" /etc/sysctl.conf /etc/sysctl.d/; then
        warn "sysctl $key is 1 now but not in /etc/sysctl.d, gone after a reboot"
    else
        ok "sysctl $key = 1"
    fi
done

watches=$(sysctl -n fs.inotify.max_user_watches 2>/dev/null)
instances=$(sysctl -n fs.inotify.max_user_instances 2>/dev/null)
if [ -n "$watches" ] && [ "$watches" -ge 262144 ] && [ -n "$instances" ] && [ "$instances" -ge 512 ]; then
    ok "inotify: watches=$watches, instances=$instances"
else
    warn "inotify is low (watches=${watches:-?}, instances=${instances:-?}); run prepare.sh to raise to 262144/512"
fi

if grep -rqsE '^[[:space:]]*SystemMaxUse=' /etc/systemd/journald.conf /etc/systemd/journald.conf.d/; then
    ok "journald size limit is configured"
else
    warn "journald has no SystemMaxUse limit: logs can grow up to 10% of the disk"
fi

if [ -r /etc/ufw/ufw.conf ] && grep -Eq '^[[:space:]]*ENABLED=yes([[:space:]]|$)' /etc/ufw/ufw.conf; then
    warn "ufw is enabled: make sure 6443/tcp, 10250/tcp and 8472/udp are allowed on $FLANNEL_IFACE"
fi

if systemctl is-active --quiet docker.service 2>/dev/null \
    || systemctl is-active --quiet docker.socket 2>/dev/null \
    || systemctl is-enabled --quiet docker.service 2>/dev/null \
    || systemctl is-enabled --quiet docker.socket 2>/dev/null; then
    fail "Docker is active or enabled: stop and disable docker.service and docker.socket, see docs/00-prerequisites.md"
elif systemctl cat docker.service >/dev/null 2>&1 || command -v dockerd >/dev/null; then
    warn "Docker is installed but disabled: check the containerd items below and see docs/00-prerequisites.md"
fi

config=/etc/containerd/config.toml
if ! systemctl is-active --quiet containerd; then
    fail "containerd is not running"
elif [ ! -f "$config" ]; then
    fail "containerd: no $config, defaults use cgroupfs"
else
    ok "containerd is running"
    containerd_ver=$(containerd --version 2>/dev/null)
    containerd_major=$(printf '%s\n' "$containerd_ver" | grep -oE 'v?[0-9]+\.[0-9]+' | head -1 | tr -d 'v' | cut -d. -f1)
    if [ -n "$containerd_major" ] && [ "$containerd_major" -ge 2 ]; then
        ok "containerd version: $containerd_ver"
    else
        fail "containerd 2.x or newer is required for Kubernetes ${K8S_MINOR} (found: ${containerd_ver:-unknown})"
    fi
    if grep -Eq '^[[:space:]]*disabled_plugins[[:space:]]*=.*["'\'']cri["'\'']' "$config"; then
        fail "containerd: CRI plugin is disabled in $config, kubelet cannot talk to it"
    fi
    if grep -Eq '^[[:space:]]*SystemdCgroup[[:space:]]*=[[:space:]]*true([[:space:]]|$)' "$config"; then
        ok "containerd: SystemdCgroup = true"
    else
        fail "containerd: SystemdCgroup is not true"
    fi
fi

if [ -f /etc/crictl.yaml ] \
    && grep -Eq '^[[:space:]]*runtime-endpoint:[[:space:]]*unix:///run/containerd/containerd\.sock([[:space:]]|$)' /etc/crictl.yaml; then
    ok "crictl points to containerd"
else
    warn "crictl config /etc/crictl.yaml is missing or does not point to containerd"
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
    if ! grep -qx "$package" <<< "$held"; then
        warn "$package is not on hold: apt upgrade can move it past the cluster version"
    fi
done

kubelet_after=$(systemctl show kubelet -p After --value 2>/dev/null)
if grep -qw tailscaled.service <<< "$kubelet_after"; then
    ok "kubelet starts after tailscaled"
else
    fail "kubelet does not wait for tailscaled: no drop-in in kubelet.service.d"
fi

resolved=$(getent ahostsv4 "$CP_ENDPOINT" | awk '{print $1; exit}')
if [ "$resolved" = "$CP_IP" ]; then
    ok "$CP_ENDPOINT resolves to $CP_IP"
else
    fail "$CP_ENDPOINT resolves to '${resolved:-nothing}', expected $CP_IP"
fi

if [ "$role" = control-plane ]; then
    if command -v envsubst >/dev/null; then
        ok "envsubst is installed"
    else
        warn "envsubst is not installed: install gettext-base to run render-kubeadm.sh on this node"
    fi
fi

if [ "$role" = worker ]; then
    if grep -Eq "^[[:space:]]*KUBELET_EXTRA_ARGS=.*--node-ip=${WORKER_IP//./\\.}([[:space:]'\"]|$)" /etc/default/kubelet 2>/dev/null; then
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

if compgen -G '/sys/class/power_supply/BAT*' >/dev/null; then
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
