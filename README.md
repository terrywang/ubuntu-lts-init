# ubuntu_init_sh

Opinionated Ubuntu Server LTS post-provisioning scripts — because life is too short to configure the same 30 things by hand every time you spin up a VM.

`TL;DR` Shell scripts that turn a freshly provisioned Ubuntu LTS into a properly tuned server: disable the junk, install the essentials, harden the basics, tune the kernel. Run once as root, reboot, get to work.

> Supported: Ubuntu LTS {20.04, 22.04, 24.04} on `x86_64`/`amd64` and `aarch64`/`arm64`.

## Scripts

| Script | Purpose |
|--------|---------|
| `ubuntu_lts_init.sh` | General-purpose Ubuntu Server LTS initialization |
| `ubuntu_rke2.sh` | Extended variant for Rancher RKE2 server + agent nodes |

Both scripts share the same structure and conventions. The RKE2 variant is a superset — it adds kernel modules, CNI interface exclusions, and Kubernetes-specific sysctl tuning on top of the baseline.

## Usage

```sh
# general-purpose server
sudo bash ubuntu_lts_init.sh

# RKE2 cluster node
sudo bash ubuntu_rke2.sh
```

> **IMPORTANT**: If the system is a minimized Ubuntu install, the scripts will refuse to run and ask you to `unminimize` first. This can be bypassed by comment the `check_minimized` line main function. Minimized images are missing too many packages (`net-tools`, `netplan.io`, etc.) — running init on top of that is asking for trouble.

## What It Does

In order of execution:

1. **Guard checks** — must be `root`, must not be minimized
2. **User setup** — create user, configure **passwordless** sudo
3. **Timezone / Locale** — UTC, `en_US.UTF-8` only (other locales purged from `/etc/locale.gen` to save disk space)
4. **Service cleanup** — disable `snapd`, `apport`, `apparmor`, `fwupd`, `unattended-upgrades`, `multipathd`, `ufw`, and friends; mask `apt-daily` timers
5. **Package purge** — remove `ubuntu-pro-client`, `snapd`, `lxd`, `landscape`, `cloud-init`, `modemmanager`, `udisks2`, `multipath-tools` (filtered to actually-installed packages, won't fail if some are missing) + cleanup residual configs and leftover directories
6. **Package install** — the essentials: `vim`, `tmux`, `rsync`, `git`, `tig`, `sysstat`, `auditd`, `acct`, `rsyslog`, `nmap`, `curl`, `netplan.io`, etc.
7. **Logging** — enable rsyslog auth/cron logging, cap journald at 256M, enable sysstat with `-S XALL`
8. **Kernel tuning** — sysctl (`vm.swappiness=0`, `ip_forward=1`, rp_filter), TCP BBR congestion control
9. **Swap** — disabled completely (accept the OOM consequences)
10. **Filesystem** — reduce ext4 reserved blocks from 5% to 0.1% on `/`
11. **SSH hardening** — `X11Forwarding` off, `PrintMotd` on, `PrintLastLog` off (via drop-in, validated before reload)
12. **Housekeeping** — dangling symlink cleanup, `rc.local` setup

The RKE2 variant additionally:

- Loads kernel modules: `br_netfilter`, `overlay`, `ebtable_filter`, `iptable_nat`, `iptable_filter`
- Adds `net.bridge.bridge-nf-call-iptables=1`, `net.bridge.bridge-nf-call-ip6tables=1`, `vm.overcommit_memory=1`, `inotify` tuning
- Configures NetworkManager to ignore flannel/calico/wireguard CNI interfaces

## Design Decisions

- **No swap, `vm.swappiness=0`** — if RAM runs out, let the OOM killer do its job. No paging to disk, no degraded performance pretending everything is fine. Accept the hard reboot.
- **No unattended-upgrades** — servers get upgraded deliberately, not at 3am when you're sleeping.
- **No AppArmor** — if you need MAC, you'll configure it properly for your workload, not rely on Ubuntu's defaults.
- **cloud-init purged** — init scripts run post-provisioning, cloud-init has already done its job (or hasn't, either way it's dead weight now).
- **Scripts are re-runnable** — existence checks everywhere, `2>/dev/null || true` on optional operations. Run it twice, nothing explodes.

## Use Cases

1. Rancher RKE2 cluster nodes (server + agent)
2. VPN / overlay network servers (WireGuard, nebula, 3x-ui)
3. General-purpose Ubuntu servers (Hermes Agent, OpenClaw, nanobot, etc.)

## Style

Scripts follow [Google's Shell Style Guide](https://google.github.io/styleguide/shellguide.html):

- `#!/usr/bin/env bash` + `set -euo pipefail`
- One function per logical step, called from `main()`
- `DEBIAN_FRONTEND=noninteractive` for all apt operations
- `-->` prefixed status output

## Reference

- `ubuntu_lts_init.md` — the source of truth document detailing every configuration choice
- `idea.md` — project context and use cases

## To-Do

- [ ] SSH `AllowUsers` configuration (currently omitted — too environment-specific for a generic script)
- [ ] `/etc/security/limits.conf` (`pam_limits`) tuning
- [ ] Modern utils installer (`zoxide`, `direnv`, `pv`, `lv`, `progress` into `~/bin`)
