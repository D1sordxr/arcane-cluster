# Arcane Chat — Cluster

English · [Русский](README.ru.md)

> Two-node kubeadm Kubernetes homelab over Tailscale: control-plane and worker on persistent tailnet addresses, Flannel over `tailscale0`, local storage, `metrics-server`, Gateway API with Traefik v3 behind `tailscale serve`, and a secrets platform built on Vault, External Secrets Operator, and Reloader.

![Kubernetes](https://img.shields.io/badge/Kubernetes%20v1.37-326CE5?style=flat-square&logo=kubernetes&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-242424?style=flat-square&logo=tailscale&logoColor=white)
![Traefik](https://img.shields.io/badge/Traefik%20v3.8-24A1C1?style=flat-square&logo=traefikproxy&logoColor=white)
![Vault](https://img.shields.io/badge/Vault-000000?style=flat-square&logo=vault&logoColor=white)
![Helm](https://img.shields.io/badge/Helm-0F1689?style=flat-square&logo=helm&logoColor=white)
![Bash](https://img.shields.io/badge/Bash-4EAA25?style=flat-square&logo=gnubash&logoColor=white)

Part of the **Arcane Chat** ecosystem: **Cluster** · [Contracts](https://github.com/D1sordxr/arcane-chat-contracts) · [Backend](https://github.com/D1sordxr/arcane-chat-backend) · [Frontend](https://github.com/D1sordxr/arcane-chat-frontend) · [Deploy](https://github.com/D1sordxr/arcane-chat-deploy)

Built by hand without k3s or Ansible so every layer that distributions hide stays visible: etcd certificates, CNI, StorageClass, and trust between Vault and the API server. Every step in [docs/](docs/) *(in Russian)* ends with a verification command, and known pitfalls live in [troubleshooting](docs/troubleshooting.md).

## Why Tailscale

The entire cluster lives inside a single tailnet: nodes talk to each other over `100.x` addresses, and the workstation reaches the cluster only through `100.x` and MagicDNS names. A Tailscale IP stays pinned to a machine until it is removed from the tailnet, independent of the local network it sits on. Because etcd and apiserver certificates are issued for those addresses, stability is a requirement rather than a convenience.

Side benefit: `kubectl` works from the workstation on any network without port forwarding or a separate VPN. Trade-off: pod network MTU is `1230` instead of `1450`, and node startup depends on `tailscaled`. Details: [decisions](docs/decisions.md#адреса-tailscale-а-не-локальные).

```mermaid
flowchart LR
    WS["Workstation<br/>kubectl · helm"] -- "HTTPS :6443<br/>MagicDNS" --> CP

    subgraph TN["tailnet (100.x)"]
        CP["CP_NAME (CP_IP)<br/>control-plane: etcd · apiserver · kubelet"]
        WK["WORKER_NAME (WORKER_IP)<br/>worker: kubelet · tailscale serve"]
        CP <-- "Flannel VXLAN<br/>tailscale0 · MTU 1230" --> WK
    end

    WK --> GW["Traefik Gateway API<br/>:30080 (web) · :30081 (alt)"]
    WK --> PL["Platform<br/>local-path · metrics-server<br/>Vault · ESO · Reloader"]
```

## Before you start

- **Nodes are dedicated machines, not your workstation.** Teardown resets iptables completely, `kubelet` reserves memory, and volumes live under `/opt`.
- **No running Docker.** Its `containerd.io` package disables CRI by default, and the daemon sets `FORWARD DROP` in iptables. `prepare.sh` refuses to run if `docker.service` or `docker.socket` is active or enabled; if Docker is installed but stopped and disabled, the script warns and verifies the `containerd` config.
- **Swap disabled permanently,** including in `/etc/fstab`, otherwise `kubelet` will not start after reboot.
- **Nodes are not clones of one image:** hostname, MAC, and `product_uuid` must be distinct.
- **A laptop node must not sleep.** When a battery is present, `prepare.sh` disables lid-switch and sleep actions. It also raises `inotify` limits and caps `journald` size, while intentionally **not** removing system packages or disabling unrelated services (Wi-Fi, `snapd`, unattended upgrades) — see [01-nodes](docs/01-nodes.md#дополнительная-чистка-ubuntu-server-по-желанию).
- **Two nodes are not HA.** Single etcd instance; control-plane carries a taint so workloads run on the worker.
- **Debian or Ubuntu** on nodes: provisioning scripts use `apt`.

Rationale: [00-prerequisites](docs/00-prerequisites.md#перед-началом).

## Prerequisites

- One tailnet containing both nodes and the workstation, with MagicDNS enabled.
- Two Debian or Ubuntu machines with Tailscale and `git` installed — `prepare.sh` installs the rest (requires cgroup v2 and `containerd` 2.x+).
- On the workstation: `kubectl`, `helm`, `curl`, `openssl`, `envsubst`.

## Setup order

Clone this repository on both nodes and on the workstation. Real addresses live in one shared gitignored file; only the template is committed:

```bash
cp cluster.env.example cluster.env
```

| Step | Where | Doc |
|---|---|---|
| 0. Tailscale, repo, `cluster.env` | nodes & workstation | [00-prerequisites](docs/00-prerequisites.md) |
| 1. `prepare.sh` and `preflight.sh` | each node | [01-nodes](docs/01-nodes.md) |
| 2. Control-plane | control-plane | [02-kubeadm-init](docs/02-kubeadm-init.md) |
| 3. Pod network | wherever `kubectl` runs | [03-cni](docs/03-cni.md) |
| 4. Worker | worker | [04-worker](docs/04-worker.md) |
| 5. kubeconfig | workstation | [05-kubeconfig](docs/05-kubeconfig.md) |
| 6. StorageClass | workstation | [06-storage](docs/06-storage.md) |
| 7. Vault | workstation | [07-vault](docs/07-vault.md) |
| 8. ESO and Reloader | workstation | [08-eso-reloader](docs/08-eso-reloader.md) |
| 9. `metrics-server` | workstation | [09-metrics-server](docs/09-metrics-server.md) |
| 10. Gateway API, Traefik, and `tailscale serve` | workstation + worker | [10-gateway](docs/10-gateway.md) |

Only steps 1, 2, 4, and the `tailscale serve` part of step 10 are tied to a specific machine. Everything else talks to the Kubernetes API and can run from the control-plane or workstation — see [00-prerequisites](docs/00-prerequisites.md#откуда-запускать).

On a bootstrapped cluster, the cluster-side platform (steps 6–10) comes up with a single command:

```bash
./platform/_apply-all.sh
```

After the first run, initialize and unseal Vault ([07-vault](docs/07-vault.md)), then run `./platform/vault/_run.sh`. Verify the entire platform contract with one read-only command (20 checks with `VAULT_TOKEN`, 18 without it):

```bash
VAULT_TOKEN=... ./platform/_verify.sh
```

To tear everything down and start over, see [teardown](docs/teardown.md).

## Cluster contract

Application repositories (such as [arcane-chat-deploy](https://github.com/D1sordxr/arcane-chat-deploy)) depend only on the [contract](docs/contract.md): kubeconfig context name, default and retain `StorageClass`, `Gateway` (`traefik/traefik-gateway` with `web` on `:443` / `NodePort 30080` and `alt` on `:8443` / `NodePort 30081`), `metrics-server`, Vault TLS address (`https://vault.vault.svc:8200`), public CA (`ConfigMap` `vault/vault-ca`), and `kubernetes/` auth path, ESO `external-secrets.io/v1` API, and external image registry policy (`ghcr.io`). Everything else is an implementation detail.

## CI

[ci.yml](.github/workflows/ci.yml) runs on pushes to `main` and pull requests:

- Script permission checks (`lib/*.sh` `0644`, other `*.sh` `0755`).
- No-comments check on scripts and owned manifests/templates/configs.
- `sh -n` / `bash -n` syntax checks and `ShellCheck`.
- Render smoke test (`render-kubeadm.sh`, `render-flannel.sh`) and YAML parsing.
- Manifest validation with `kubeconform` (`v0.8.0`).
- Secret scanning across git history with `gitleaks` (`8.30.1`).

## Repository layout

```text
.github/workflows/
  ci.yml                   # lint, render smoke test, kubeconform, gitleaks
cluster.env.example        # template variables; cluster.env is gitignored
lib/                       # env.sh loads cluster.env, guard.sh checks kubeconfig context
nodes/
  prepare.sh               # node setup: swap, modules, sysctl/inotify, containerd, journald, packages
  preflight.sh             # read-only node verification
  kubeadm.yaml.tmpl        # kubeadm config template
  render-kubeadm.sh        # renders kubeadm.yaml from the template
  20-after-tailscale.conf  # systemd drop-in: start kubelet after tailscaled
cni/                       # vendored Flannel manifest, render-flannel.sh, _apply.sh
platform/
  _apply-all.sh            # installs the full platform in order
  _verify.sh               # read-only platform contract check (20 checks with VAULT_TOKEN, 18 without)
  namespaces/              # platform namespace manifests
  storage/                 # local-path-provisioner and local-path / local-path-retain StorageClasses
  gateway-api/             # vendored Gateway API CRDs (standard channel)
  helm/                    # metrics-server, Traefik, Vault, ESO, Reloader with pinned chart versions
  vault/                   # Vault internal TLS PKI, CA sync helper, KV v2 and kubernetes auth setup
docs/                      # step-by-step guides, contract, decisions, troubleshooting (Russian)
```

## Conventions

- **Entrypoints in data directories start with `_`.** Run those directly; neighboring files are manifests or helpers they consume.
- **Every mutating script sources `lib/guard.sh`** and aborts if the active kubeconfig context does not match `KUBE_CONTEXT`.
- **Node scripts are idempotent.** `prepare.sh` applies only what is missing; `preflight.sh` is strictly read-only.
- **Upstream manifests are vendored and reviewed.** `load-*` scripts fetch an upstream tag and print its checksum; output is committed so rollout never fetches from the network. Rendered files containing real addresses stay gitignored.
- **Helm chart versions are pinned.** Re-running a script later installs the exact same chart release.
- **No comments in scripts or owned manifests** (except the shebang). Explanations live in [docs/](docs/) and CI enforces the rule.

## Status

| Component | State |
|---|---|
| `prepare.sh`, `preflight.sh`, `kubeadm.yaml.tmpl` render | verified on both nodes (Ubuntu 24.04, `containerd` 2.4.3, `0 fail, 0 warn`) |
| `kubeadm` `v1.37`, Flannel `v0.28.11` (`cniVersion 1.0.0`, `cni/_apply.sh`) | deployed and verified (MTU 1230 over Tailscale) |
| `local-path` (`v0.0.39`) and `local-path-retain` | deployed and verified |
| Vault chart `0.35.0` (`standalone` + PVC, `init`/`unseal` 3/2, `auth-kubernetes.sh`, internal TLS) | deployed and verified (`storage_type=file`, `https://vault.vault.svc:8200`, `secret/` KV v2, `kubernetes/` auth) |
| ESO chart `2.15.0`, Reloader chart `2.2.21` | deployed and verified |
| `metrics-server` chart `3.14.0` | deployed and verified (`kubectl top nodes/pods`) |
| Gateway API `v1.7.0`, Traefik chart `43.3.1` (`v3.8.2`), `tailscale serve` | deployed and verified (`Gateway` `Programmed`, HTTPS `:443` and `:8443`) |
| `platform/_verify.sh` | verified (`20/20`, `0 fail, 0 warn`) |

## Next

- etcd backups and a documented `kubeadm upgrade` procedure across minor versions.

## License

MIT, see [LICENSE](LICENSE).
