#!/usr/bin/env bash

# Abort on any error
set -euo pipefail

# Ensure the script is run as root
check_root() {
    if [ "$(id -u)" -ne 0 ]; then
        echo "This script must be run as root" >&2
        exit 1
    fi
}

# Abort if the system is a minimized install — requires human intervention first
check_minimized() {
    if [ -x /usr/local/sbin/unminimize ] || [ -f /etc/dpkg/dpkg.cfg.d/excludes ]; then
        echo "ERROR: This system is a minimized Ubuntu install." >&2
        echo "Run 'unminimize' first, then re-run this script." >&2
        exit 1
    fi
}

# Set systemd default target
set_default_target() {
    echo "--> Setting systemd default target to multi-user.target"
    systemctl set-default multi-user.target
}

# Create user if not exists
create_user() {
    local username=${1:-terry}
    echo "--> Creating user '$username'"

    if id "$username" &>/dev/null; then
        echo "User '$username' already exists. Skipping."
    else
        useradd -m -s /bin/bash "$username"
    fi
}

# Configure passwordless sudo
configure_sudo() {
    local username=${1:-terry}
    echo "--> Configuring passwordless sudo for '$username'"

    cat <<EOF > /etc/sudoers.d/"$username"
# password-less sudo
$username ALL=(ALL) NOPASSWD:ALL
Defaults log_year, logfile=/var/log/sudo.log
Defaults timestamp_timeout=0
EOF
    chmod 0440 /etc/sudoers.d/"$username"
}

# Disable and mask services
manage_services() {
    echo "--> Disabling and removing unnecessary services"

    # Services to disable
    local disable_services=(
        iscsid.service iscsi.service open-iscsi.service
        ufw.service thermald.service
        snapd.service snapd.socket
        unattended-upgrades.service
        ubuntu-advantage.service ua-reboot-cmds.service ua-timer.timer ua-license-check.path
        motd-news.timer
        multipathd.socket multipathd.service
        netfilter-persistent.service vgauth.service
        ModemManager.service udisks2.service
        apparmor.service
        apport.service apport-autoreport.timer apport-autoreport.path apport-forward.socket
    )

    # Services to mask
    local mask_services=(
        fwupd.service fwupd-refresh.service fwupd-refresh.timer
        apt-daily.service apt-daily.timer apt-daily-upgrade.service apt-daily-upgrade.timer
    )

    # Disable services
    for service in "${disable_services[@]}"; do
        if systemctl list-unit-files "${service}" &>/dev/null; then
            echo "  Disabling ${service}"
            systemctl disable --now "${service}" 2>/dev/null || true
        fi
    done

    # Mask services
    for service in "${mask_services[@]}"; do
        if systemctl list-unit-files "${service}" &>/dev/null; then
            echo "  Masking ${service}"
            systemctl disable --now "${service}" 2>/dev/null || true
            systemctl mask "${service}" 2>/dev/null || true
        fi
    done

    systemctl daemon-reload
}

# Purge unnecessary packages
purge_packages() {
    echo "--> Purging unnecessary packages"

    local candidates=(
        ubuntu-pro-client ufw modemmanager udisks2
        snapd
        lxd lxd-client lxd-agent-loader lxc-common lxcfs
        landscape-client landscape-common
        multipath-tools
        cloud-init
    )

    # Filter to only packages that are actually installed
    local installed=()
    for pkg in "${candidates[@]}"; do
        if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "^install ok installed"; then
            installed+=("$pkg")
        fi
    done

    if [ ${#installed[@]} -gt 0 ]; then
        echo "  Purging: ${installed[*]}"
        DEBIAN_FRONTEND=noninteractive apt-get purge -y "${installed[@]}"
    else
        echo "  Nothing to purge."
    fi

    # Clean up residual config from purged packages
    dpkg -l | awk '/^rc/ { print $2 }' | xargs -r dpkg -P 2>/dev/null || true

    # Remove snapd leftover directories
    rm -rf /snap /var/snap /var/lib/snapd ~/snap

    # Remove cloud-init residue
    rm -rf /etc/cloud /var/lib/cloud
}

# Install required packages
install_packages() {
    echo "--> Installing required packages"
    DEBIAN_FRONTEND=noninteractive apt-get update

    local packages=(
        bash vim tmux rsync iproute2 net-tools nfs-kernel-server
        sysstat rsyslog systemd-journal-remote auditd acct pv lv progress
        nmap curl wget openssl
        binutils moreutils coreutils procps psmisc symlinks
        git tig cron
        netplan.io
    )

    DEBIAN_FRONTEND=noninteractive apt-get install -y "${packages[@]}"
}

# Set server timezone to UTC
set_timezone() {
    local tz=${1:-UTC}
    echo "--> Setting timezone to $tz"
    timedatectl set-timezone "$tz"
}

# Set server locale — only en_US.UTF-8 is generated to save disk space
set_locale() {
    local target_locale=${1:-en_US.UTF-8}
    echo "--> Configuring locale ($target_locale)"

    DEBIAN_FRONTEND=noninteractive apt-get install -y language-pack-en-base locales

    # Comment out every locale in /etc/locale.gen, then enable only the target
    local locale_gen="/etc/locale.gen"
    if [ -f "$locale_gen" ]; then
        # Comment all currently-uncommented locale lines
        sed -i -E 's/^([^#].*UTF-8.*)$/# \1/' "$locale_gen"
        sed -i -E 's/^([^#].*ISO-8859.*)$/# \1/' "$locale_gen"

        # Uncomment the target locale line (escape dots for regex)
        local escaped=${target_locale//./\\.}
        sed -i -E "s|^# *(${escaped} UTF-8)$|\1|" "$locale_gen"
    fi

    # Purge already-generated locales then regenerate only what's enabled
    locale-gen --purge

    localectl set-locale LANG="$target_locale"
}

# Configure rsyslog
configure_rsyslog() {
    echo "--> Configuring rsyslog"
    local config_file="/etc/rsyslog.d/50-default.conf"

    # Check if config file exists
    if [ ! -f "$config_file" ]; then
        echo "Warning: $config_file not found. Skipping rsyslog configuration."
        return
    fi

    # Enable auth/cron logging
    sed -i -E \
        -e 's/^#(auth,authpriv\.\*)/\1/' \
        -e 's/^#(\*.*;auth,authpriv\.none)/\1/' \
        -e 's/^#(cron\.\*)/\1/' \
        "$config_file"

    systemctl restart rsyslog
}

# Configure sysstat
configure_sysstat() {
    echo "--> Configuring sysstat"
    local defaults_file="/etc/default/sysstat"
    local config_file="/etc/sysstat/sysstat"

    if [ -f "$defaults_file" ]; then
        sed -i 's/^ENABLED="false"/ENABLED="true"/' "$defaults_file"
    fi

    if [ -f "$config_file" ]; then
        sed -i 's/^SADC_OPTIONS=.*/SADC_OPTIONS="-S XALL"/' "$config_file"
    fi

    systemctl enable --now sysstat.service 2>/dev/null || true
}

# Configure systemd-journald size limit
configure_journald() {
    echo "--> Configuring journald size limit"
    local journald_conf="/etc/systemd/journald.conf"

    if [ ! -f "$journald_conf" ]; then
        echo "  $journald_conf not found. Skipping."
        return
    fi

    # Set max disk usage for journal
    sed -i 's/^#\?SystemMaxUse=.*/SystemMaxUse=256M/' "$journald_conf"

    systemctl restart systemd-journald
}

# Configure sysctl parameters for RKE2
configure_sysctl() {
    echo "--> Configuring sysctl (RKE2)"
    local sysctl_file="/etc/sysctl.d/99-custom.conf"

    cat <<EOF > "$sysctl_file"
kernel.sysrq = 1
vm.swappiness = 0
vm.overcommit_memory = 1
net.ipv4.ip_forward = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.conf.all.rp_filter = 1
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 8192
EOF

    sysctl --system
}

# Configure TCP BBR congestion control
configure_tcp_bbr() {
    echo "--> Configuring TCP BBR congestion control"

    # Check if kernel supports BBR (try multiple methods)
    local kernel_config="/boot/config-$(uname -r)"
    local bbr_supported=false

    # Method 1: Check kernel config file
    if [ -f "$kernel_config" ]; then
        if grep -Eq 'CONFIG_TCP_CONG_BBR|CONFIG_SCH_FQ' "$kernel_config"; then
            bbr_supported=true
        fi
    else
        # Method 2: Check /proc/sys availability or try modprobe
        if [ -f /proc/sys/net/ipv4/tcp_available_congestion_control ]; then
            if grep -q bbr /proc/sys/net/ipv4/tcp_available_congestion_control; then
                bbr_supported=true
            fi
        fi
    fi

    if [ "$bbr_supported" = false ]; then
        echo "Warning: Kernel doesn't support BBR or FQ scheduler. TCP optimization skipped."
        return
    fi

    # Apply to running kernel via procfs
    echo "fq" > /proc/sys/net/core/default_qdisc 2>/dev/null || true
    echo "bbr" > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || true

    # Persist
    local bbr_config="/etc/sysctl.d/99-tcp-bbr.conf"
    cat <<EOF > "$bbr_config"
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

    # Apply
    sysctl -p "$bbr_config" 2>/dev/null || true

    # Verify
    echo "Current qdisc: $(cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo 'N/A')"
    echo "Current congestion control: $(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo 'N/A')"
}

# Disable swap — kubelet requires swap off
disable_swap() {
    echo "--> Disabling swap"

    # Turn off all swap immediately
    swapoff -a 2>/dev/null || true

    # Disable swap unit if it exists
    if systemctl list-unit-files swap.img.swap &>/dev/null; then
        systemctl disable --now swap.img.swap 2>/dev/null || true
    fi

    # Comment out swap entries in fstab
    sed -i '/\sswap\s/s/^/#/' /etc/fstab
}

# Reduce ext4 reserved blocks on root partition
tune_filesystem() {
    echo "--> Tuning ext4 reserved blocks"

    local root_dev
    root_dev=$(findmnt -no SOURCE /)

    if [ -z "$root_dev" ]; then
        echo "  Could not determine root device. Skipping."
        return
    fi

    local fstype
    fstype=$(findmnt -no FSTYPE /)

    if [ "$fstype" != "ext4" ]; then
        echo "  Root filesystem is $fstype, not ext4. Skipping."
        return
    fi

    echo "  Setting reserved blocks to 0.1% on $root_dev"
    tune2fs -m 0.1 "$root_dev"
}

# Harden OpenSSH
configure_sshd() {
    echo "--> Hardening OpenSSH"
    local sshd_config="/etc/ssh/sshd_config"

    if [ ! -f "$sshd_config" ]; then
        echo "  $sshd_config not found. Skipping."
        return
    fi

    local sshd_drop="/etc/ssh/sshd_config.d/99-hardening.conf"

    cat <<'EOF' > "$sshd_drop"
X11Forwarding no
PrintMotd yes
PrintLastLog no
EOF

    # Validate config before restarting
    if sshd -t 2>/dev/null; then
        systemctl reload sshd 2>/dev/null || systemctl reload ssh 2>/dev/null || true
    else
        echo "  WARNING: sshd config validation failed. Removing drop-in."
        rm -f "$sshd_drop"
    fi
}

# Load kernel modules required by RKE2
create_modules_load() {
    echo "--> Creating modules-load configuration for RKE2"
    local modules_file="/etc/modules-load.d/rke2.conf"

    cat <<'EOF' > "$modules_file"
br_netfilter
overlay
ebtable_filter
iptable_nat
iptable_filter
EOF

    # Load modules immediately
    echo "--> Loading kernel modules"
    modprobe br_netfilter 2>/dev/null || true
    modprobe overlay 2>/dev/null || true
    modprobe ebtable_filter 2>/dev/null || true
    modprobe iptable_nat 2>/dev/null || true
    modprobe iptable_filter 2>/dev/null || true

    systemctl restart systemd-modules-load.service
}

# Configure NetworkManager to ignore RKE2 CNI interfaces
configure_nm_unmanaged() {
    echo "--> Configuring NetworkManager for RKE2"

    # Check if NetworkManager is installed
    if ! systemctl list-unit-files NetworkManager.service &>/dev/null; then
        echo "  NetworkManager not installed. Skipping."
        return
    fi

    local nm_config_dir="/etc/NetworkManager/conf.d"
    local nm_config_file="$nm_config_dir/rke2-canal.conf"

    mkdir -p "$nm_config_dir"

    cat <<'EOF' > "$nm_config_file"
[keyfile]
unmanaged-devices=interface-name:flannel*;interface-name:cali*;interface-name:tunl*;interface-name:vxlan.calico;interface-name:vxlan-v6.calico;interface-name:wireguard.cali;interface-name:wg-v6.cali
EOF

    # Reload NetworkManager if it's running
    if systemctl is-active --quiet NetworkManager.service; then
        systemctl reload NetworkManager.service
    fi
}

# Cleanup dangling symlinks under /usr
cleanup_dangling_symlinks() {
    echo "--> Cleaning dangling symlinks"

    if ! command -v symlinks &>/dev/null; then
        echo "  symlinks not installed. Skipping."
        return
    fi

    local dangling
    dangling=$(symlinks -r /usr 2>/dev/null | grep -c dangling || true)
    echo "  Found $dangling dangling symlink(s) under /usr"

    if [ "$dangling" -gt 0 ]; then
        symlinks -r -d /usr
    fi
}

# Set up rc.local backward compatibility
setup_rc_local() {
    echo "--> Setting up /etc/rc.local"
    local rc_local="/etc/rc.local"

    if [ -f "$rc_local" ]; then
        echo "  $rc_local already exists. Skipping."
        return
    fi

    cat <<'EOF' > "$rc_local"
#!/usr/bin/env bash

exit 0
EOF

    chmod +x "$rc_local"
}

# Main function
main() {
    echo "### Starting Ubuntu Server LTS Configuration (RKE2) ###"

    check_root
    check_minimized
    set_default_target
    create_user "terry"
    configure_sudo "terry"
    set_timezone "UTC"
    set_locale "en_US.UTF-8"
    manage_services
    purge_packages
    install_packages
    configure_rsyslog
    configure_sysstat
    configure_journald
    configure_sysctl
    configure_tcp_bbr
    disable_swap
    tune_filesystem
    configure_sshd
    create_modules_load
    configure_nm_unmanaged
    cleanup_dangling_symlinks
    setup_rc_local

    echo "### Configuration Complete ###"
    echo "A reboot is recommended."
}

# Execute main function
main "$@"
