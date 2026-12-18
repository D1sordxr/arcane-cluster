#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"
. ../lib/env.sh
require K8S_MINOR CP_IP WORKER_IP CP_ENDPOINT

export DEBIAN_FRONTEND=noninteractive

step() { echo "==> $*"; }
note() { echo "    $*"; }
die() { echo "$*" >&2; exit 1; }

apt_updated=0
apt_update() {
    if [ "$apt_updated" -eq 0 ]; then
        apt-get update
        apt_updated=1
    fi
}

[ "$(id -u)" -eq 0 ] || die "run as root: sudo $0"
command -v apt-get >/dev/null || die "only Debian and Ubuntu are supported"
[[ "$K8S_MINOR" =~ ^v[0-9]+\.[0-9]+$ ]] || die "cluster.env: K8S_MINOR must look like v1.37"
[ -f /sys/fs/cgroup/cgroup.controllers ] || die "cgroup v2 is required for Kubernetes ${K8S_MINOR}"

if systemctl is-active --quiet docker.service 2>/dev/null \
    || systemctl is-active --quiet docker.socket 2>/dev/null \
    || systemctl is-enabled --quiet docker.service 2>/dev/null \
    || systemctl is-enabled --quiet docker.socket 2>/dev/null; then
    die "Docker is active or enabled: stop and disable docker.service and docker.socket, see docs/00-prerequisites.md"
elif systemctl cat docker.service >/dev/null 2>&1 || command -v dockerd >/dev/null; then
    note "Docker is installed but disabled; keep docker.service and docker.socket off"
fi

command -v tailscale >/dev/null || die "Tailscale is not installed, see docs/00-prerequisites.md"
ts_ip=$(tailscale ip -4 2>/dev/null) || die "Tailscale is not logged in: sudo tailscale up"

case "$ts_ip" in
    "$CP_IP") role=control-plane ;;
    "$WORKER_IP") role=worker ;;
    *) die "this node's Tailscale address $ts_ip is neither CP_IP nor WORKER_IP in cluster.env" ;;
esac
echo "node: $(hostname), $ts_ip, $role"

step "swap"
swapoff -a
if grep -Eq '^[^#].*\sswap\s' /etc/fstab; then
    cp /etc/fstab "/etc/fstab.bak.$(date +%s)"
    sed -Ei 's/^([^#].*\sswap\s.*)$/#\1/' /etc/fstab
    note "swap commented out in /etc/fstab, backup saved next to it"
else
    note "no swap in /etc/fstab"
fi

step "kernel modules"
printf 'overlay\nbr_netfilter\n' > /etc/modules-load.d/k8s.conf
modprobe overlay
modprobe br_netfilter

step "sysctl"
printf 'net.ipv4.ip_forward = 1\nnet.bridge.bridge-nf-call-iptables = 1\nnet.bridge.bridge-nf-call-ip6tables = 1\nfs.inotify.max_user_watches = 262144\nfs.inotify.max_user_instances = 512\n' > /etc/sysctl.d/k8s.conf
sysctl --system >/dev/null

step "containerd"
if ! command -v containerd >/dev/null; then
    apt_update
    apt-get install -y containerd
fi
containerd_ver=$(containerd --version 2>/dev/null || true)
containerd_major=$(printf '%s\n' "$containerd_ver" | grep -oE 'v?[0-9]+\.[0-9]+' | head -1 | tr -d 'v' | cut -d. -f1 || true)
if [ -z "$containerd_major" ] || [ "$containerd_major" -lt 2 ]; then
    die "containerd 2.x or newer is required for Kubernetes ${K8S_MINOR} (found: ${containerd_ver:-unknown})"
fi
config=/etc/containerd/config.toml
if [ -f "$config" ] \
    && grep -Eq '^[[:space:]]*SystemdCgroup[[:space:]]*=[[:space:]]*true([[:space:]]|$)' "$config" \
    && ! grep -Eq '^[[:space:]]*disabled_plugins[[:space:]]*=.*["'\'']cri["'\'']' "$config"; then
    chown root:root "$config"
    chmod 0644 "$config"
    note "config already has SystemdCgroup = true and CRI enabled, left as is"
else
    if [ -f "$config" ]; then
        cp "$config" "$config.bak.$(date +%s)"
    fi
    mkdir -p /etc/containerd
    containerd config default > "$config"
    sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' "$config"
    chown root:root "$config"
    chmod 0644 "$config"
    grep -Eq '^[[:space:]]*SystemdCgroup[[:space:]]*=[[:space:]]*true([[:space:]]|$)' "$config" \
        || die "could not enable SystemdCgroup in $config"
    systemctl restart containerd
    note "config regenerated with SystemdCgroup = true"
fi
systemctl enable --now containerd

step "crictl config"
printf 'runtime-endpoint: unix:///run/containerd/containerd.sock\nimage-endpoint: unix:///run/containerd/containerd.sock\ntimeout: 10\ndebug: false\n' > /etc/crictl.yaml
chmod 0644 /etc/crictl.yaml

step "kubeadm, kubelet, kubectl"
if command -v kubeadm >/dev/null && command -v kubelet >/dev/null && command -v kubectl >/dev/null; then
    note "already installed: $(kubeadm version -o short); upgrades go through kubeadm upgrade, not this script"
else
    apt_update
    apt-get install -y apt-transport-https ca-certificates curl gpg gettext-base
    install -d -m 0755 /etc/apt/keyrings
    curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/Release.key" \
        | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
    echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_MINOR}/deb/ /" \
        > /etc/apt/sources.list.d/kubernetes.list
    apt-get update
    apt_updated=1
    apt-get install -y kubelet kubeadm kubectl
    apt-mark hold kubelet kubeadm kubectl
fi
if ! command -v envsubst >/dev/null; then
    apt_update
    apt-get install -y gettext-base
fi
systemctl enable --now kubelet

step "journald size limit"
install -d -m 0755 /etc/systemd/journald.conf.d
journald_conf=/etc/systemd/journald.conf.d/k8s.conf
journald_tmp=$(mktemp)
printf '[Journal]\nSystemMaxUse=200M\nRuntimeMaxUse=50M\nMaxRetentionSec=14day\n' > "$journald_tmp"
if [ -f "$journald_conf" ] && cmp -s "$journald_tmp" "$journald_conf"; then
    rm -f "$journald_tmp"
    note "already configured"
else
    install -m 0644 "$journald_tmp" "$journald_conf"
    rm -f "$journald_tmp"
    systemctl restart systemd-journald
    note "set SystemMaxUse=200M, RuntimeMaxUse=50M, MaxRetentionSec=14day"
fi
journalctl --vacuum-size=200M >/dev/null 2>&1 || true

step "kubelet starts after tailscaled"
install -D -m 644 20-after-tailscale.conf /etc/systemd/system/kubelet.service.d/20-after-tailscale.conf
systemctl daemon-reload

step "$CP_ENDPOINT in /etc/hosts"
current=$(getent ahostsv4 "$CP_ENDPOINT" | awk '{print $1; exit}' || true)
if [ "$current" = "$CP_IP" ]; then
    note "already resolves to $CP_IP"
elif [ -z "$current" ]; then
    echo "$CP_IP $CP_ENDPOINT" >> /etc/hosts
    note "added: $CP_IP $CP_ENDPOINT"
else
    die "$CP_ENDPOINT resolves to $current, expected $CP_IP: fix /etc/hosts by hand"
fi

if [ "$role" = worker ]; then
    step "kubelet node-ip"
    file=/etc/default/kubelet
    line="KUBELET_EXTRA_ARGS=--node-ip=$WORKER_IP"
    existing=$(cat "$file" 2>/dev/null || true)
    if [ "$existing" = "$line" ]; then
        note "already set"
    elif [ -z "$existing" ] || [ "$existing" = "KUBELET_EXTRA_ARGS=" ]; then
        echo "$line" > "$file"
        note "set, takes effect on the next kubelet start"
    else
        die "$file already has other settings: add --node-ip=$WORKER_IP to KUBELET_EXTRA_ARGS by hand"
    fi
fi

if compgen -G '/sys/class/power_supply/BAT*' >/dev/null; then
    step "laptop: ignore lid, disable sleep"
    install -d /etc/systemd/logind.conf.d
    printf '[Login]\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\n' \
        > /etc/systemd/logind.conf.d/k8s-lid.conf
    systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target >/dev/null 2>&1
    note "lid close is ignored after the next reboot, sleep targets are masked"
fi

echo
echo "done, now run: ./nodes/preflight.sh"
