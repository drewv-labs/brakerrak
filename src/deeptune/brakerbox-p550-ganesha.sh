#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-P550:Ganesha
# Path: brakerrak/src/deeptune/brakerbox-p550-ganesha.sh
#
# Usage:
#   bash src/deeptune/brakerbox-p550-ganesha.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-p550-ganesha.sh apply
#   bash src/deeptune/brakerbox-p550-ganesha.sh status
#
# Preconditions (fail-fast):
#   • SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x SiFive P550 OoO harts @ 1.80 GHz
#     unlocked on RockOS 6.6.88-win2030, >= 14 GiB usable Linux RAM)
#   • Dedicated PCIe Gen3 x4 payload NVMe block device (OS boots off soldered HS400 eMMC)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nfs_vault mounted (85%VG Btrfs),
#     nfs-ganesha.service & /etc/ganesha/ganesha.conf present
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 RVDK drift):
#   1. Clean transition guard (strips stale Slonik/BlackDrive/BlackVault drop-ins
#      & unblocks btrfs), Pure-Ganesha kernel modules (bonding, tcp_bbr, btrfs, dm_mod —
#      no xfs auto-load), Race-Car blacklist (eic7700_npu/dsp, pvrsrvkm, fusb303b, ALSA,
#      BT/WiFi), 512M/2048M @ 500/3000cs VM writeback (-11.1% 4-lane soak SeqW p99 vs 256M)
#      & L3-matched 4 MiB BBR TCP with tcp_limit_output_bytes=1 MiB (eliminates 256 KiB TSQ
#      starvation of 1 MiB NFS read replies: +23.0% bidir, -23.1% cold read p99), RPS=0,
#      RFS=0, busy_poll=0 & netdev_budget=1200 (beats RPS=0xc +7.0% 4K RR / +8.1% soak SeqW)
#   2. Golden-Image-safe dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100) in
#      /usr/lib/NetworkManager/system-connections/ + zero-MAC /run ExecStartPre permanent
#      end0 MAC injector + 15s NetworkManager-wait-online cap
#   3. Warning-free Pure-TCP NFS-Ganesha 5.9 config (/etc/ganesha/ganesha-p550-ganesha.conf:
#      Enable_UDP=false, Enable_NLM/RQUOTA/NFSACL=false, Minor_Versions=0,1 avoiding Ganesha
#      5.9-5 NFSv4.2 READ_PLUS EIO bug on Linux 6.6+ clients, Enable_NFS_Stats=false,
#      Only_Numeric_Owners=true, Delegations=None/false, RPC_Ioq_ThrdMax=64 [+13.3% 8K mixed
#      vs 16], MDCACHE NParts=31 / 524288 entries / 8192/2048 chunks / Dir_Chunk=256, 1 MiB I/O)
#      + VIP cgroup QoS (CPUWeight=200, IOWeight=500, Nice=-5, LimitNOFILE=1048576,
#      MemoryHigh=18G [10G on 16GB], overriding RVDK yield drop-in cleanly)
#   4. Dual-media storage udev rule (NVMe none/rqa=1/add_random=0/ra=128 matched 1:1 to
#      EIC7700X arm-smmu-v3 max_hw_sectors_kb=128 [+20.8% cold 4K RR, -21.6% p99] +
#      HS400 eMMC none/rqa=1/add_random=0/ra=128 with Linux 6.12+ add_random-before-ra order),
#      SN850X APST=0/PS=0 hardening, Btrfs compress=lzo,noatime (+75.9% local / +8.4% wire
#      compressible write vs zstd:3 at 3.56x ratio, #1 cold read, -11.0% soak L1d misses),
#      eMMC root/boot noatime,nodiratime,commit=60 & 32M journald cap
#   5. Pure-Ganesha service enforcement & Race-Car trim (disables/masks PG18, MQTT,
#      PigeonCoop, nfs-kernel-server, rpcbind, rpc-statd & nfs-ganesha-lock; installs
#      01-brakerbox-nodoc; pins 45 core Ganesha/Btrfs/LVM2/NVMe/RVDK Pass-2 pkgs; purges
#      PG18, PGDG cache, MQTT, ESWIN NPU/DSP SDK, toolchain, fio/iperf3/Ceph/Gluster &
#      docs/locales/fw; masks unused timers & systemd-gpt-auto-generator for mmcblk0p2)
#   6. Cycle-free boot-persistent runtime tune unit (brakerbox-p550-ganesha-tune.service,
#      After=network-online.target local-fs.target): locks 1.80 GHz performance, pwm1=60%
#      (~4,185 RPM, <=39.0 C across 4-lane soak), cures fusb303b/NPU/DSP/GPU & idle xfs,
#      locks SN850X APST=0/PS=0, remounts Btrfs lzo & eMMC commit=60, pins 4-hart PLIC IRQs
#      (CPU0=NVMe, CPU1=mmc0/i2c/fan/pvt/usb3/ttyS2, CPU2=end0, CPU3=end1/usb1), and tunes
#      both st_gmac slaves (1024/1024 rings, rx=25us [24us HW floor] / tx=1000us / 32f,
#      GRO on, RPS=0, RFS=0)
# ==============================================================================

set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    _SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
_REPO_ROOT=""
[[ -n "$_SCRIPT_DIR" ]] && _REPO_ROOT="$(cd "${_SCRIPT_DIR}/../.." && pwd)"

if [[ -n "$_REPO_ROOT" && -f "${_REPO_ROOT}/src/scripts/lib-common.sh" ]]; then
    # shellcheck disable=SC1091
    source "${_REPO_ROOT}/src/scripts/lib-common.sh"
    brak_log_init "BRAKERRAK:P550-GANESHA"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:P550-GANESHA]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_atomic_write() {
        local _dst="$1" _mode="${2:-0644}" _own="${3:-}" _tmp
        mkdir -p "$(dirname "$_dst")"
        _tmp="$(mktemp "$(dirname "$_dst")/.$(basename "$_dst").brak.XXXXXX")"
        cat > "$_tmp"
        chmod "$_mode" "$_tmp"
        [[ -n "$_own" ]] && chown "$_own" "$_tmp"
        mv -f "$_tmp" "$_dst"
    }
fi

ACTION="apply"
PRE_FORGE="false"
while [[ $# -gt 0 ]]; do
    case "$1" in
        check|apply|status) ACTION="$1"; shift ;;
        --pre-forge) PRE_FORGE="true"; shift ;;
        -h|--help)
            cat <<'EOF'
Usage:
  brakerbox-p550-ganesha.sh check [--pre-forge]
  sudo brakerbox-p550-ganesha.sh apply
  brakerbox-p550-ganesha.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

NET_MODS_FILE="/etc/modules-load.d/96-brakerbox-p550-ganesha-net.conf"
BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-p550-ganesha-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-p550-ganesha.conf"
NM_SYS_DIR="/usr/lib/NetworkManager/system-connections"
NM_BOND0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0.nmconnection"
NM_END0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end0.nmconnection"
NM_END1_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end1.nmconnection"
NM_BOND0_MAC_SCRIPT="/usr/local/sbin/brakerbox-bond0-mac.sh"
NM_BOND0_MAC_DROPIN="/etc/systemd/system/NetworkManager.service.d/90-brakerbox-bond0-mac.conf"
NM_WAIT_DROPIN="/etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-ganesha.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-p550-ganesha.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-ganesha.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-p550-ganesha-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-p550-ganesha.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
TRIM_STAMP="/var/lib/brakerrak/racecar-trimmed.stamp"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-p550-ganesha-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-p550-ganesha-tune.service"

_detect_payload_nvme() {
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    dev_root="${dev_root%/}"
    local root_src="" os_pk="" d base
    if [[ "$dev_root" == "/dev" ]]; then
        root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
        if [[ -n "$root_src" && -b "$root_src" ]]; then
            os_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
        fi
    fi
    for d in "${dev_root}"/nvme*n1; do
        [[ -e "$d" ]] || continue
        if [[ "$dev_root" == "/dev" && ! -b "$d" ]]; then
            continue
        fi
        base="$(basename "$d")"
        [[ -n "$os_pk" && "$base" == "$os_pk" ]] && continue
        printf '%s\n' "$d"
        return 0
    done
    printf ''
}

_detect_mem_gb() {
    awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0
}

_check_preconditions() {
    local -a missing=()

    # 1. SiFive HiFive Premier P550 / ESWIN EIC7700X silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model="" dt_compat=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -cd '[:print:]' < "${dt_root%/}/model" 2>/dev/null || true)"
    [[ -r "${dt_root%/}/compatible" ]] && dt_compat="$(tr '\0' ' ' < "${dt_root%/}/compatible" 2>/dev/null || true)"
    if [[ -z "$dt_model" && -z "$dt_compat" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-P550:Ganesha requires bare-metal SiFive HiFive Premier P550 (ESWIN EIC7700X)")
    elif ! grep -qiE 'premier p550|eic7700|megrez|starpro64' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-P550:Ganesha requires SiFive HiFive Premier P550 / ESWIN EIC7700X)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(_detect_mem_gb)"
    if (( harts < 4 )); then
        missing+=("CPU harts=${harts} < 4 (ESWIN EIC7700X requires 4x SiFive P550 OoO harts)")
    fi
    if (( mem_gb < 14 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 14 GiB (HiFive Premier P550 16GB/32GB LPDDR5 required)")
    fi

    # 2. Dedicated PCIe payload NVMe hardware presence (non-OS)
    local payload_dev
    payload_dev="$(_detect_payload_nvme)"
    if [[ -z "$payload_dev" ]]; then
        missing+=("Dedicated PCIe payload NVMe missing: no non-OS /dev/nvme*n1 block device detected (verify PCIe riser and NVMe seating)")
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 2/5B runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
        sysfs="${sysfs%/}"
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "${sysfs}/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak --role brakerbox --tune ganesha')")
            fi
        fi
        if ! mountpoint -q /mnt/nfs_vault 2>/dev/null; then
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted (vg_braker/lv_nfsvault 85%VG Btrfs required)")
        fi
        if [[ ! -f "$GANESHA_CONF_SRC" ]]; then
            missing+=("NFS-Ganesha base config (${GANESHA_CONF_SRC}) not found")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-P550:Ganesha:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-P550:Ganesha preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-P550:Ganesha (Pure NFS-Ganesha 5.9 TCP :2049)"
    _pdev="$(_detect_payload_nvme)"
    _pbase=""
    [[ -n "$_pdev" ]] && _pbase="$(basename "$_pdev")"
    _nvme_lba="n/a"
    _nvme_ra="n/a"
    _nvme_rqa="n/a"
    _nvme_sched="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _nvme_lba="$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo n/a)"
        _nvme_ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
        _nvme_rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _nvme_sched="$(cat "/sys/block/${_pbase}/queue/scheduler" 2>/dev/null || echo n/a)"
    fi
    _emmc_sched="$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null || echo n/a)"
    _emmc_ra="$(cat /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _cpu_mhz="$(( $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 0) / 1000 ))"
    _cpu_gov="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo n/a)"
    _bond_mode="$(cat /sys/class/net/bond0/bonding/mode 2>/dev/null || echo absent)"
    _bond_slaves="$(cat /sys/class/net/bond0/bonding/slaves 2>/dev/null || echo none)"
    _rps_end0="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)"
    _vault_fs="$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || echo unmounted)"
    _vault_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || echo n/a)"
    _gan_state="$(systemctl is-active nfs-ganesha.service 2>/dev/null || echo inactive)"
    _mem_av="$(awk '/^MemAvailable:/ {printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _fusb_state="quiet (unloaded)"
    if awk '$1 == "fusb303b" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        _fusb_state="LOADED (IRQ chatter active!)"
    fi
    _bloat_mods="quiet (unloaded)"
    if awk '$1 == "eic7700_npu" || $1 == "eic7700_dsp" || $1 == "pvrsrvkm" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        _bloat_mods="LOADED"
    fi
    _fan_pwm="n/a"
    _fan_rpm="n/a"
    for _h in /sys/class/hwmon/hwmon*; do
        [[ -r "${_h}/name" ]] || continue
        if [[ "$(cat "${_h}/name" 2>/dev/null || true)" == "eswin_fan_control" ]]; then
            _fan_pwm="$(cat "${_h}/pwm1" 2>/dev/null || echo n/a)"
            _fan_rpm="$(cat "${_h}/fan1_input" 2>/dev/null || echo n/a)"
            break
        fi
    done
    _aux_svcs="clean (absent)"
    for _svc in postgresql@18-main.service postgresql.service mosquitto.service pigeoncoop.service rpcbind.service; do
        if systemctl is-active --quiet "$_svc" 2>/dev/null; then
            _aux_svcs="ACTIVE (${_svc}!)"
            break
        fi
    done
    printf "  • CPU / Cooling     : %s MHz (%s) | fan pwm1=%s%% (%s RPM)\n" "$_cpu_mhz" "$_cpu_gov" "$_fan_pwm" "$_fan_rpm"
    printf "  • Dual-1GbE bond0   : mode=%s | slaves=[%s] | RPS=%s\n" "$_bond_mode" "$_bond_slaves" "$_rps_end0"
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra"
    printf "  • NFS Vault Mount   : /mnt/nfs_vault (%s | %s)\n" "$_vault_fs" "$_vault_opts"
    printf "  • eMMC Queue        : sched=%s, ra=%s KiB\n" "$_emmc_sched" "$_emmc_ra"
    printf "  • Module Guards     : fusb303b=%s | npu/dsp/gpu=%s\n" "$_fusb_state" "$_bloat_mods"
    printf "  • Pure-NFS Isolation: auxiliary brokers=%s\n" "$_aux_svcs"
    printf "  • Kernel Sysctl     : %s (cc=%s, rfs=%s, MemAvailable=%s MiB)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)" "$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo n/a)" "$_mem_av"
    printf "  • Ganesha 5.9 Conf  : %s (service=%s)\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "missing")" "$_gan_state"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Race-Car Stamp    : %s\n" "$([[ -f "$TRIM_STAMP" ]] && echo "converged (${TRIM_STAMP})" || echo "absent")"
    printf "  • Boot Tune Service : %s\n" "$(systemctl is-enabled brakerbox-p550-ganesha-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-p550-ganesha.sh apply'."
fi

_check_preconditions

# Resolve 32 GB (25.4 GiB usable Linux RAM after 6 GiB MMZ reserve) vs 16 GB P550 pure-Ganesha profile.
# Stripping PostgreSQL, MQTT & PigeonCoop unlocks ~25 GiB LPDDR5 for Linux VFS page cache & Ganesha MDCACHE.
MEM_GB="$(_detect_mem_gb)"
if (( MEM_GB >= 20 )); then
    VM_DIRTY_BG_BYTES="536870912"   # 512 MiB
    VM_DIRTY_BYTES="2147483648"     # 2048 MiB
    GANESHA_MEM_HIGH="18G"
    MDCACHE_ENTRIES="524288"
    MDCACHE_CHUNKS_HW="8192"
    MDCACHE_CHUNKS_LW="2048"
else
    VM_DIRTY_BG_BYTES="268435456"   # 256 MiB
    VM_DIRTY_BYTES="1073741824"     # 1024 MiB
    GANESHA_MEM_HIGH="10G"
    MDCACHE_ENTRIES="262144"
    MDCACHE_CHUNKS_HW="4096"
    MDCACHE_CHUNKS_LW="1024"
fi

# ------------------------------------------------------------------------------
# 1. Clean transition guard (Slonik/BlackDrive/BlackVault -> Ganesha),
#    Pure-Ganesha kernel modules, Race-Car blacklist & VM / L3-matched BBR TCP
# ------------------------------------------------------------------------------
_STALE_ED=(
    /etc/modules-load.d/96-brakerbox-p550-slonik-net.conf
    /etc/modules-load.d/96-brakerbox-p550-slonik18-net.conf
    /etc/modules-load.d/96-brakerbox-p550-slonik19-net.conf
    /etc/modules-load.d/96-brakerbox-p550-blackdrive-net.conf
    /etc/modules-load.d/96-brakerbox-p550-blackvault-net.conf
    /etc/modprobe.d/95-brakerbox-p550-slonik-blacklist.conf
    /etc/modprobe.d/95-brakerbox-p550-slonik18-blacklist.conf
    /etc/modprobe.d/95-brakerbox-p550-slonik19-blacklist.conf
    /etc/modprobe.d/95-brakerbox-p550-blackdrive-blacklist.conf
    /etc/modprobe.d/95-brakerbox-p550-blackvault-blacklist.conf
    /etc/sysctl.d/96-brakerbox-p550-slonik.conf
    /etc/sysctl.d/96-brakerbox-p550-slonik18.conf
    /etc/sysctl.d/96-brakerbox-p550-slonik19.conf
    /etc/sysctl.d/96-brakerbox-p550-blackdrive.conf
    /etc/sysctl.d/96-brakerbox-p550-blackvault.conf
    /etc/udev/rules.d/61-brakerbox-p550-slonik-storage.rules
    /etc/udev/rules.d/61-brakerbox-p550-slonik18-storage.rules
    /etc/udev/rules.d/61-brakerbox-p550-slonik19-storage.rules
    /etc/udev/rules.d/61-brakerbox-p550-blackdrive-storage.rules
    /etc/udev/rules.d/61-brakerbox-p550-blackvault-storage.rules
    /etc/systemd/journald.conf.d/96-brakerbox-p550-slonik.conf
    /etc/systemd/journald.conf.d/96-brakerbox-p550-slonik18.conf
    /etc/systemd/journald.conf.d/96-brakerbox-p550-slonik19.conf
    /etc/systemd/journald.conf.d/96-brakerbox-p550-blackdrive.conf
    /etc/systemd/journald.conf.d/96-brakerbox-p550-blackvault.conf
    /etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-slonik.conf
    /etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-slonik18.conf
    /etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-slonik19.conf
    /etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-blackdrive.conf
    /etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-blackvault.conf
    /etc/systemd/system/brakerbox-p550-slonik-tune.service
    /usr/local/sbin/brakerbox-p550-slonik-tune.sh
    /etc/systemd/system/brakerbox-p550-slonik18-tune.service
    /usr/local/sbin/brakerbox-p550-slonik18-tune.sh
    /etc/systemd/system/brakerbox-p550-slonik19-tune.service
    /usr/local/sbin/brakerbox-p550-slonik19-tune.sh
    /etc/systemd/system/brakerbox-p550-blackdrive-tune.service
    /usr/local/sbin/brakerbox-p550-blackdrive-tune.sh
    /etc/systemd/system/brakerbox-p550-blackvault-tune.service
    /usr/local/sbin/brakerbox-p550-blackvault-tune.sh
    /etc/systemd/system/eic7700x-irq-affinity.service.d/95-brakerbox-p550-blackvault.conf
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-blackdrive.conf
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-blackvault.conf
    /etc/ganesha/ganesha-blackdrive.conf
    /etc/ganesha/ganesha-blackvault.conf
)
_CLEANED_STALE="false"
for _f in "${_STALE_ED[@]}"; do
    if [[ -e "$_f" ]]; then
        case "$_f" in
            *brakerbox-p550-*-tune.service)
                systemctl disable --now "$(basename "$_f")" >/dev/null 2>&1 || true ;;
        esac
        rm -f "$_f"
        _CLEANED_STALE="true"
    fi
done
if [[ "$_CLEANED_STALE" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Removed legacy P550 Slonik/BlackDrive/BlackVault drop-ins during transition to Ganesha"
fi

WANT_NET_MODS="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
bonding
tcp_bbr
btrfs
dm_mod"

if ! printf '%s\n' "$WANT_NET_MODS" | cmp -s - "$NET_MODS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NET_MODS" | brak_atomic_write "$NET_MODS_FILE" 0644
    log_ok "Configured boot-time pure-Ganesha & bond0 kernel modules (${NET_MODS_FILE})"
else
    log_skip "Boot-time pure-Ganesha & bond0 kernel modules already converged (${NET_MODS_FILE})"
fi
for _kmod in bonding tcp_bbr btrfs dm_mod; do
    modprobe "$_kmod" 2>/dev/null || true
done

WANT_BLACKLIST="# Managed by BrakerRak (brakerbox-p550-ganesha.sh | Pure NFS-Ganesha Race Car)
# Suppresses ESWIN NPU/DSP, PowerVR GPU, HF106C USB-C fusb303b IRQ storm, ALSA, BT & WiFi.
# NEVER blacklists btrfs, bonding, or dm_mod.
blacklist eic7700_npu
blacklist eic7700_dsp
blacklist pvrsrvkm
blacklist fusb303b
install fusb303b /bin/false
blacklist esw_es8328_codec
blacklist snd_soc_hdmi_codec
blacklist snd_soc_audio_graph_card
blacklist snd_soc_simple_card_utils
blacklist snd_soc_i2s
blacklist snd_pcm_dmaengine
blacklist snd_soc_core
blacklist snd_pcm
blacklist snd_timer
blacklist snd
blacklist soundcore
blacklist bluetooth
blacklist btusb
blacklist btrtl
blacklist btbcm
blacklist btintel
blacklist cfg80211
blacklist mac80211"

if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$BLACKLIST_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$BLACKLIST_FILE" 0644
    log_ok "Installed pure-Ganesha kernel module blacklist (${BLACKLIST_FILE})"
else
    log_skip "Pure-Ganesha kernel module blacklist already converged (${BLACKLIST_FILE})"
fi
for _rmmod in eic7700_npu eic7700_dsp pvrsrvkm; do
    if awk -v m="$_rmmod" '$1 == m {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        rmmod "$_rmmod" 2>/dev/null || modprobe -r "$_rmmod" 2>/dev/null || true
    fi
done
if awk '$1 == "xfs" && $3 == 0 {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
    rmmod xfs 2>/dev/null || true
fi

# Scrub dead HugePages sysctl drop-in when kernel lacks CONFIG_HUGETLBFS (RockOS 6.6.88-win2030)
if [[ ! -e /proc/sys/vm/nr_hugepages && -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf ]]; then
    rm -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    log_ok "Removed dead HugePages sysctl drop-in (kernel lacks CONFIG_HUGETLBFS)"
fi

# Empirical P550 pure-NFS sysctls:
# - 512M/2048M @ 500/3000cs cuts 4-lane soak SeqW p99 -11.1% vs 256M/1024M & wins #1 8K mixed
# - 4 MiB L3-matched BBR TCP + tcp_limit_output_bytes=1 MiB eliminates 256 KiB TSQ starvation of
#   1 MiB Ganesha NFS read replies (+23.0% bidir 1,853.4 Mbps 0/0 retrs, -23.1% cold read p99)
# - RPS=0 / RFS=0 / busy_poll=0 beat RPS=0xc (+7.0% 4K RR, +8.1% 4-lane soak SeqW) & busy_poll=50 (-30.3% stat)
WANT_SYSCTL="# DREW-V Labs // BrakerBox-P550:Ganesha Pure NFS-Ganesha 5.9 VM & Dual-1GbE BBR Tuning
# Target: SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x P550 OoO @ 1.80 GHz, 4 MiB L3, RockOS 6.6.88)
vm.dirty_background_bytes = ${VM_DIRTY_BG_BYTES}
vm.dirty_bytes = ${VM_DIRTY_BYTES}
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

# Dual-1GbE bond0 (balance-alb) BBR + L3-matched 4 MiB TCP + 1 MiB TSQ + RPS=0/RFS=0/busy_poll=0
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 4194304
net.ipv4.tcp_wmem = 4096 262144 4194304
net.ipv4.tcp_limit_output_bytes = 1048576
net.core.netdev_budget = 1200
net.core.netdev_max_backlog = 16384
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 0
net.core.busy_poll = 0
net.core.busy_read = 0"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied Ganesha kernel VM (512M/2048M) & L3-matched 4 MiB BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")"
    _cur_nb="$(sysctl -n net.core.netdev_budget 2>/dev/null || echo 0)"
    _cur_db="$(sysctl -n vm.dirty_bytes 2>/dev/null || echo 0)"
    if [[ "$_cur_cc" != "bbr" || "$_cur_nb" != "1200" || "$_cur_db" != "$VM_DIRTY_BYTES" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "Ganesha kernel VM & L3-matched 4 MiB BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. Golden-Image-safe Dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100)
#    Stored under /usr/lib/NetworkManager/system-connections/ (MAC-free DHCP) +
#    RAM-only /run ExecStartPre permanent end0 MAC injector (zero hardcoded MACs).
# ------------------------------------------------------------------------------
if systemctl list-unit-files NetworkManager.service >/dev/null 2>&1 && [[ -d /sys/class/net/end0 && -d /sys/class/net/end1 ]]; then
    WANT_NM_BOND0="[connection]
id=brakerbox-bond0
uuid=b5500000-0000-4000-8000-000000000001
type=bond
interface-name=bond0
autoconnect=true
autoconnect-priority=300
autoconnect-slaves=1

[bond]
miimon=100
mode=balance-alb

[ipv4]
dhcp-client-id=mac
method=auto

[ipv6]
addr-gen-mode=default
method=auto"

    WANT_NM_END0="[connection]
id=brakerbox-bond0-end0
uuid=b5500000-0000-4000-8000-000000000002
type=ethernet
interface-name=end0
controller=bond0
port-type=bond
autoconnect=true
autoconnect-priority=200

[ethernet]"

    WANT_NM_END1="[connection]
id=brakerbox-bond0-end1
uuid=b5500000-0000-4000-8000-000000000003
type=ethernet
interface-name=end1
controller=bond0
port-type=bond
autoconnect=true
autoconnect-priority=100

[ethernet]"

    read -r -d '' WANT_BOND0_MAC_SH <<'EOF' || true
#!/usr/bin/env bash
# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
# Pins bond0 to the physical board's permanent end0 hardware MAC in RAM-only /run
# before NetworkManager starts (zero hardcoded MAC addresses in Golden Images).
set -Eeuo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

mac=""
if command -v ethtool >/dev/null 2>&1 && [[ -d /sys/class/net/end0 ]]; then
    mac="$(ethtool -P end0 2>/dev/null | awk '{print tolower($3)}' || true)"
fi
if [[ ! "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ || "$mac" == "00:00:00:00:00:00" ]]; then
    [[ -r /sys/class/net/end0/address ]] && mac="$(tr '[:upper:]' '[:lower:]' < /sys/class/net/end0/address 2>/dev/null || true)"
fi
[[ "$mac" =~ ^([0-9a-f]{2}:){5}[0-9a-f]{2}$ && "$mac" != "00:00:00:00:00:00" ]] || exit 0

mkdir -p /run/NetworkManager/system-connections
tmp="$(mktemp /run/NetworkManager/system-connections/.90-brakerbox-bond0.XXXXXX)"
cat > "$tmp" <<CONN
[connection]
id=brakerbox-bond0
uuid=b5500000-0000-4000-8000-000000000001
type=bond
interface-name=bond0
autoconnect=true
autoconnect-priority=300
autoconnect-slaves=1

[ethernet]
cloned-mac-address=${mac}

[bond]
miimon=100
mode=balance-alb

[ipv4]
dhcp-client-id=mac
method=auto

[ipv6]
addr-gen-mode=default
method=auto
CONN
chmod 0600 "$tmp"
mv -f "$tmp" /run/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection
EOF

    WANT_BOND0_MAC_DROPIN="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
# Ensures bond0 inherits end0 permanent MAC in /run before NetworkManager starts.
[Service]
ExecStartPre=-${NM_BOND0_MAC_SCRIPT}"

    BOND_PROFILES_CHANGED="false"
    if ! printf '%s\n' "$WANT_NM_BOND0" | cmp -s - "$NM_BOND0_FILE" 2>/dev/null; then
        printf '%s\n' "$WANT_NM_BOND0" | brak_atomic_write "$NM_BOND0_FILE" 0600 "0:0"
        BOND_PROFILES_CHANGED="true"
    fi
    if ! printf '%s\n' "$WANT_NM_END0" | cmp -s - "$NM_END0_FILE" 2>/dev/null; then
        printf '%s\n' "$WANT_NM_END0" | brak_atomic_write "$NM_END0_FILE" 0600 "0:0"
        BOND_PROFILES_CHANGED="true"
    fi
    if ! printf '%s\n' "$WANT_NM_END1" | cmp -s - "$NM_END1_FILE" 2>/dev/null; then
        printf '%s\n' "$WANT_NM_END1" | brak_atomic_write "$NM_END1_FILE" 0600 "0:0"
        BOND_PROFILES_CHANGED="true"
    fi
    if ! printf '%s\n' "$WANT_BOND0_MAC_SH" | cmp -s - "$NM_BOND0_MAC_SCRIPT" 2>/dev/null; then
        printf '%s\n' "$WANT_BOND0_MAC_SH" | brak_atomic_write "$NM_BOND0_MAC_SCRIPT" 0755 "0:0"
        BOND_PROFILES_CHANGED="true"
    fi
    if ! printf '%s\n' "$WANT_BOND0_MAC_DROPIN" | cmp -s - "$NM_BOND0_MAC_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_BOND0_MAC_DROPIN" | brak_atomic_write "$NM_BOND0_MAC_DROPIN" 0644 "0:0"
        systemctl daemon-reload
        BOND_PROFILES_CHANGED="true"
    fi

    if [[ ! -f /run/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection ]]; then
        "$NM_BOND0_MAC_SCRIPT" || true
        BOND_PROFILES_CHANGED="true"
    fi

    if [[ "$BOND_PROFILES_CHANGED" == "true" ]]; then
        command -v nmcli >/dev/null 2>&1 && nmcli connection reload >/dev/null 2>&1 || true
        log_ok "Installed Golden-Image-safe NetworkManager bond0 (end0+end1 balance-alb, permanent end0 MAC) profiles (${NM_SYS_DIR})"
    else
        log_skip "NetworkManager bond0 (end0+end1 balance-alb, permanent end0 MAC) profiles already converged (${NM_SYS_DIR})"
    fi

    _cur_slaves="$(cat /sys/class/net/bond0/bonding/slaves 2>/dev/null || true)"
    if [[ "$_cur_slaves" != *"end0"* ]] && command -v nmcli >/dev/null 2>&1 && systemctl is-active --quiet NetworkManager.service 2>/dev/null; then
        nmcli connection up brakerbox-bond0 >/dev/null 2>&1 || true
        nmcli connection up brakerbox-bond0-end0 >/dev/null 2>&1 || true
        nmcli connection up brakerbox-bond0-end1 >/dev/null 2>&1 || true
        log_ok "Activated dual-1GbE bond0 (balance-alb) live via NetworkManager"
    fi
fi

WANT_NM_WAIT="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
# Prevents an unplugged secondary bond0 slave from stalling boot for 90+ seconds.
[Service]
ExecStart=
ExecStart=/usr/bin/nm-online -q -t 15"

if systemctl list-unit-files NetworkManager-wait-online.service >/dev/null 2>&1; then
    if ! printf '%s\n' "$WANT_NM_WAIT" | cmp -s - "$NM_WAIT_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_NM_WAIT" | brak_atomic_write "$NM_WAIT_DROPIN" 0644
        systemctl daemon-reload
        log_ok "Applied fast 15s NetworkManager-wait-online drop-in (${NM_WAIT_DROPIN})"
    else
        log_skip "Fast 15s NetworkManager-wait-online drop-in already converged (${NM_WAIT_DROPIN})"
    fi
fi

# ------------------------------------------------------------------------------
# 3. Warning-free Pure-TCP NFS-Ganesha 5.9 config + VIP cgroup QoS drop-in
#    - CRITICAL: RockOS nfs-ganesha 5.9-5 advertises broken NFSv4.2 READ_PLUS
#      causing EIO on Linux 6.6+ clients. Minor_Versions = 0, 1 forces clean
#      1 MiB NFSv4.1 auto-negotiation for plain `mount -t nfs4`.
#    - Leaves /etc/ganesha/ganesha.conf & 90-rvdk-qos.conf untouched so upstream
#      RVDK mods/nfs-vault stays [SKIP] on Pass 2, dynamically inheriting every
#      EXPORT block (zero hardcoded LAN CIDRs).
# ------------------------------------------------------------------------------
_render_ganesha_v5_exports() {
    local src="$1"
    awk '
        function flush_export() {
            if (eid != "" && path != "") {
                if (pseudo == "") pseudo = path
                if (squash == "") squash = "Root_Squash"
                if (clients == "") clients = "127.0.0.1"
                printf "\nEXPORT {\n"
                printf "    Export_Id = %s;\n", eid
                printf "    Path = \"%s\";\n", path
                printf "    Pseudo = \"%s\";\n", pseudo
                printf "    Protocols = 4;\n"
                printf "    Transports = TCP;\n"
                printf "    Access_Type = None;\n"
                printf "    Squash = %s;\n", squash
                printf "    SecType = sys;\n"
                printf "    MaxRead = 1048576;\n"
                printf "    MaxWrite = 1048576;\n"
                printf "    PrefRead = 1048576;\n"
                printf "    PrefWrite = 1048576;\n"
                printf "    Attr_Expiration_Time = 60;\n"
                printf "    Delegations = None;\n"
                printf "    FSAL {\n"
                printf "        Name = VFS;\n"
                printf "    }\n"
                printf "    CLIENT {\n"
                printf "        Protocols = 4;\n"
                printf "        Clients = %s;\n", clients
                printf "        Access_Type = RW;\n"
                printf "        Squash = %s;\n", squash
                printf "    }\n"
                printf "}\n"
            }
            eid = ""; path = ""; pseudo = ""; squash = ""; clients = ""
        }
        /^[[:space:]]*EXPORT[[:space:]]*\{/ { in_exp = 1; depth = 1; next }
        in_exp {
            if ($0 ~ /\{/) depth++
            if ($0 ~ /\}/) depth--
            if ($0 ~ /^[[:space:]]*Export_Id[[:space:]]*=/) {
                val = $0; sub(/^[^=]*=[[:space:]]*/, "", val); sub(/[;[:space:]]*$/, "", val); eid = val
            } else if ($0 ~ /^[[:space:]]*Path[[:space:]]*=/) {
                val = $0; sub(/^[^=]*=[[:space:]]*"?/, "", val); sub(/"?[;[:space:]]*$/, "", val); path = val
            } else if ($0 ~ /^[[:space:]]*Pseudo[[:space:]]*=/) {
                val = $0; sub(/^[^=]*=[[:space:]]*"?/, "", val); sub(/"?[;[:space:]]*$/, "", val); pseudo = val
            } else if ($0 ~ /^[[:space:]]*Clients[[:space:]]*=/) {
                val = $0; sub(/^[^=]*=[[:space:]]*/, "", val); sub(/[;[:space:]]*$/, "", val); clients = val
            } else if ($0 ~ /^[[:space:]]*Squash[[:space:]]*=/) {
                val = $0; sub(/^[^=]*=[[:space:]]*/, "", val); sub(/[;[:space:]]*$/, "", val); squash = val
            }
            if (depth <= 0) {
                flush_export()
                in_exp = 0
            }
        }
    ' "$src"
}

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1 && [[ -f "$GANESHA_CONF_SRC" ]]; then
    _GANESHA_EXPORTS="$(_render_ganesha_v5_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-P550:Ganesha Pure NFSv4.1 Server Config (Ganesha 5.9)
# Managed by: brakerrak/src/deeptune/brakerbox-p550-ganesha.sh
# - Pure TCP :2049 only (Enable_UDP=false, Enable_NLM/RQUOTA/NFSACL=false)
# - Minor_Versions = 0, 1 avoids Ganesha 5.9-5 NFSv4.2 READ_PLUS EIO bug on Linux 6.6+
# - Empirical P550 OoO wins: RPC_Ioq_ThrdMax=64 (+13.3% 8K mixed vs 16),
#   Enable_NFS_Stats=false, Only_Numeric_Owners=true, Delegations=None/false, 1 MiB I/O
# - Unlocked MDCACHE (NParts=31, ${MDCACHE_ENTRIES} entries, Dir_Chunk=256)
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    Enable_NFSACL = false;
    Enable_TCP_keepalive = true;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Enable_NFS_Stats = false;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1;
    Only_Numeric_Owners = true;
    Delegations = false;
}

MDCACHE {
    NParts = 31;
    Entries_HWMark = ${MDCACHE_ENTRIES};
    Chunks_HWMark = ${MDCACHE_CHUNKS_HW};
    Chunks_LWMark = ${MDCACHE_CHUNKS_LW};
    Dir_Chunk = 256;
    FD_Limit_Percent = 95;
    FD_HWMark_Percent = 90;
    FD_LWMark_Percent = 50;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
# Pure NFS-Ganesha VIP QoS (overrides RVDK 90-rvdk-qos.conf yield without mutating it)
[Unit]
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
ExecStart=
ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f ${GANESHA_CONF_ED} -N NIV_EVENT
CPUWeight=200
IOWeight=500
Nice=-5
IOSchedulingClass=best-effort
IOSchedulingPriority=0
LimitNOFILE=1048576
MemoryHigh=${GANESHA_MEM_HIGH}"

        GANESHA_DIRTY="false"
        if ! printf '%s\n' "$WANT_GANESHA_CONF" | cmp -s - "$GANESHA_CONF_ED" 2>/dev/null; then
            printf '%s\n' "$WANT_GANESHA_CONF" | brak_atomic_write "$GANESHA_CONF_ED" 0644
            GANESHA_DIRTY="true"
        fi
        if ! printf '%s\n' "$WANT_GANESHA_DROPIN" | cmp -s - "$GANESHA_DROPIN" 2>/dev/null; then
            printf '%s\n' "$WANT_GANESHA_DROPIN" | brak_atomic_write "$GANESHA_DROPIN" 0644
            GANESHA_DIRTY="true"
        fi
        if [[ "$GANESHA_DIRTY" == "true" ]]; then
            systemctl daemon-reload
            systemctl enable nfs-ganesha.service >/dev/null 2>&1 || true
            systemctl restart nfs-ganesha.service
            log_ok "Applied warning-free Pure-TCP NFS-Ganesha 5.9 config & VIP QoS (${GANESHA_CONF_ED})"
        elif ! systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
            systemctl enable --now nfs-ganesha.service
            log_ok "Started Pure-TCP NFS-Ganesha 5.9 service (${GANESHA_CONF_ED})"
        else
            log_skip "Pure-TCP NFS-Ganesha 5.9 config & VIP QoS already converged (${GANESHA_CONF_ED})"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 4. Dual-media storage udev rule (NVMe ra=128K SMMU-matched + HS400 eMMC),
#    SN850X APST=0/PS=0, Btrfs compress=lzo remount, eMMC endurance & 32M journald
#    NOTE: EIC7700X PCIe arm-smmu-v3 strict mode caps max_hw_sectors_kb=128.
#    Matching NVMe read_ahead_kb=128 eliminates DMA splits & SMMU over-fetch:
#    +20.8% cold 4K RR (18,343 vs 15,184 IOPS), -21.6% p99, 111.9 MiB/s cold 1M.
#    NOTE: add_random MUST precede read_ahead_kb for Linux 6.12+ forward safety.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-P550:Ganesha Dual-Media Storage Queue Tuning
# - NVMe (PCIe Gen3 x4 4Kn behind arm-smmu-v3 max_hw_sectors_kb=128): none, rq_affinity=1, add_random=0, ra=128K
# - eMMC (128GB HS400 sdhci-eswin): none, rq_affinity=1, add_random=0, ra=128K
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"'

STORAGE_NEEDS_APPLY="false"
if ! printf '%s\n' "$WANT_STORAGE_UDEV" | cmp -s - "$STORAGE_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_STORAGE_UDEV" | brak_atomic_write "$STORAGE_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    STORAGE_NEEDS_APPLY="true"
else
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        _ns="$(cat "${_nv}/queue/scheduler" 2>/dev/null || true)"
        _nra="$(cat "${_nv}/queue/read_ahead_kb" 2>/dev/null || true)"
        _nrq="$(cat "${_nv}/queue/rq_affinity" 2>/dev/null || true)"
        if [[ "$_ns" != *"[none]"* || "$_nra" != "128" || "$_nrq" != "1" ]]; then
            STORAGE_NEEDS_APPLY="true"
            break
        fi
    done
    if [[ "$STORAGE_NEEDS_APPLY" == "false" ]]; then
        for _mmc in /sys/block/mmcblk[0-9]*; do
            [[ -d "${_mmc}/queue" ]] || continue
            [[ "$(basename "$_mmc")" == *boot* || "$(basename "$_mmc")" == *rpmb* ]] && continue
            _ms="$(cat "${_mmc}/queue/scheduler" 2>/dev/null || true)"
            _mra="$(cat "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true)"
            _mrq="$(cat "${_mmc}/queue/rq_affinity" 2>/dev/null || true)"
            if [[ "$_ms" != *"[none]"* || "$_mra" != "128" || "$_mrq" != "1" ]]; then
                STORAGE_NEEDS_APPLY="true"
                break
            fi
        done
    fi
fi

if [[ "$STORAGE_NEEDS_APPLY" == "true" ]]; then
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/scheduler" ]] && echo none > "${_nv}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_nv}/queue/rq_affinity" ]] && echo 1 > "${_nv}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]] && echo 0 > "${_nv}/queue/add_random" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 128 > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ "$(basename "$_mmc")" == *boot* || "$(basename "$_mmc")" == *rpmb* ]] && continue
        [[ -w "${_mmc}/queue/scheduler" ]] && echo none > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 1 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 128 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied dual-media NVMe (ra=128K SMMU-matched) & HS400 eMMC udev rules (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe (ra=128K) & HS400 eMMC udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
fi

# Disable NVMe APST & lock Power State 0 live (SN850X ships APST=Enabled -> PS4)
_NVME_CTRL=""
_PDEV_CUR="$(_detect_payload_nvme)"
if [[ -n "$_PDEV_CUR" ]]; then
    _NVME_CTRL="${_PDEV_CUR%n*}"
fi
if [[ -n "$_NVME_CTRL" && -c "$_NVME_CTRL" ]] && command -v nvme >/dev/null 2>&1; then
    _apst_val="$(nvme get-feature "$_NVME_CTRL" -f 0x0c </dev/null 2>/dev/null | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2; exit}' || true)"
    _ps_val="$(nvme get-feature "$_NVME_CTRL" -f 0x02 </dev/null 2>/dev/null | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2; exit}' || true)"
    _cur_ps_lat="$(cat /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || echo "")"
    if [[ "$_apst_val" != "0x00000000" && "$_apst_val" != "00000000" ]] || [[ "$_ps_val" != "0x00000000" && "$_ps_val" != "00000000" ]] || [[ "$_cur_ps_lat" != "0" ]]; then
        nvme set-feature "$_NVME_CTRL" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$_NVME_CTRL" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
        [[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
        log_ok "Disabled NVMe APST & locked Power State 0 on ${_NVME_CTRL}"
    else
        log_skip "NVMe APST=0 & Power State 0 already converged on ${_NVME_CTRL}"
    fi
fi

# Align /mnt/nfs_vault Btrfs compression to lzo live (boot-persisted via tune service so RVDK fstab stays [SKIP])
# Empirical P550 winner: +75.9% local / +8.4% wire compressible write vs zstd:3 (3.56x ratio), #1 cold read, -11.0% soak L1d misses
_nfs_fstype="$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)"
_nfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"
if [[ "$_nfs_fstype" == "btrfs" ]]; then
    if [[ ",${_nfs_opts}," != *",compress=lzo,"* || ",${_nfs_opts}," != *",noatime,"* ]]; then
        mount -o remount,compress=lzo,noatime /mnt/nfs_vault 2>/dev/null || true
        log_ok "Remounted /mnt/nfs_vault Btrfs compression -> compress=lzo,noatime (boot-persisted)"
    else
        log_skip "/mnt/nfs_vault Btrfs compression already aligned (compress=lzo,noatime)"
    fi
fi

# Persist & live-remount eMMC root/boot ext4 (RockOS fstab uses ext4 or auto) with noatime,nodiratime,commit=60
if [[ -f /etc/fstab ]]; then
    _fstab_updated="$(python3 - <<'PY'
from pathlib import Path
p = Path("/etc/fstab")
lines = p.read_text(encoding="utf-8").splitlines()
out = []
for line in lines:
    s = line.strip()
    if not s or s.startswith("#"):
        out.append(line)
        continue
    parts = line.split()
    if len(parts) >= 4 and parts[1] in ("/", "/boot") and parts[2] in ("ext4", "auto"):
        opts = [o for o in parts[3].split(",") if o not in ("relatime", "atime", "strictatime")]
        for req in ("noatime", "nodiratime", "commit=60"):
            if not any(o == req or (req.startswith("commit=") and o.startswith("commit=")) for o in opts):
                opts.append(req)
        parts[3] = ",".join(opts)
        out.append("\t".join(parts))
    else:
        out.append(line)
print("\n".join(out))
PY
)"
    _emmc_changed="false"
    if [[ "$_fstab_updated" != "$(cat /etc/fstab)" ]]; then
        printf '%s\n' "$_fstab_updated" | brak_atomic_write /etc/fstab 0644
        _emmc_changed="true"
    fi
    for _mnt in / /boot; do
        mountpoint -q "$_mnt" 2>/dev/null || continue
        _mopts="$(findmnt -no OPTIONS "$_mnt" 2>/dev/null || true)"
        if [[ ",${_mopts}," != *",noatime,"* || ",${_mopts}," != *",commit=60,"* ]]; then
            mount -o remount,noatime,nodiratime,commit=60 "$_mnt" 2>/dev/null || true
            _emmc_changed="true"
        fi
    done
    if [[ "$_emmc_changed" == "true" ]]; then
        log_ok "Converged HS400 eMMC ext4 mounts (noatime,nodiratime,commit=60)"
    else
        log_skip "HS400 eMMC ext4 mounts already aligned (noatime,nodiratime,commit=60)"
    fi
fi

WANT_JOURNALD="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
[Journal]
Storage=persistent
SystemMaxUse=32M
SystemKeepFree=512M
RuntimeMaxUse=16M
SyncIntervalSec=30s"

if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=32M >/dev/null 2>&1 || true
    log_ok "Tightened eMMC-safe journald cap to 32M (${JOURNALD_DROPIN})"
else
    log_skip "eMMC-safe journald 32M cap already converged"
fi

# ------------------------------------------------------------------------------
# 5. Pure-Ganesha service enforcement & Race-Car bloat trim
#    Strictly preserves Ganesha 5.9, Btrfs, LVM2, NVMe & RVDK Pass-2 (keeps
#    rpcbind pkg installed as Debian dep while masked; keeps xfsprogs so RVDK
#    mods/nvme-4kn remains [SKIP] on Pass 2).
# ------------------------------------------------------------------------------
_AUX_UNITS=(
    postgresql.service
    postgresql@18-main.service
    mosquitto.service
    pigeoncoop.service
    nfs-server.service
    nfs-kernel-server.service
    nfs-ganesha-lock.service
    rpc-statd.service
    rpcbind.socket
    rpcbind.service
    pigeoneer.service
)
_DISABLED_AUX="false"
for _au in "${_AUX_UNITS[@]}"; do
    _ast="$(systemctl is-enabled "$_au" 2>/dev/null || true)"
    _aact="false"
    systemctl is-active --quiet "$_au" 2>/dev/null && _aact="true"
    if [[ "$_aact" == "true" || "$_ast" == "enabled" || "$_ast" == "static" || "$_ast" == "indirect" ]]; then
        if [[ "$_au" == "pigeoneer.service" ]]; then
            if [[ "$_aact" == "true" || "$_ast" == "enabled" ]]; then
                systemctl disable --now "$_au" >/dev/null 2>&1 || true
                _DISABLED_AUX="true"
            fi
        elif [[ "$_ast" != "masked" && "$_ast" != "masked-runtime" && "$_ast" != "not-found" ]]; then
            systemctl disable --now "$_au" >/dev/null 2>&1 || true
            systemctl mask "$_au" >/dev/null 2>&1 || true
            _DISABLED_AUX="true"
        fi
    fi
done
if [[ "$_DISABLED_AUX" == "true" ]]; then
    log_ok "Disabled & masked non-Ganesha services & legacy NFSv2/v3 units (PG18/MQTT/PigeonCoop/rpcbind/statd)"
else
    log_skip "Non-Ganesha services & legacy NFSv2/v3 units already disabled/masked"
fi

_CLEANED_AUX_PATHS="false"
for _ap in \
    /etc/postgresql /var/lib/postgresql /var/log/postgresql \
    /var/lib/rvdk/pgdg-riscv64 /etc/apt/sources.list.d/pgdg.list /etc/apt/sources.list.d/rvdk-local-pgdg.list /etc/apt/sources.list.d/rvdk-local-pgdg-19.list \
    /etc/security/limits.d/95-brakerbox-p550-slonik-postgres.conf \
    /etc/security/limits.d/95-brakerbox-p550-slonik18-postgres.conf \
    /etc/security/limits.d/95-brakerbox-p550-slonik19-postgres.conf \
    /etc/security/limits.d/95-brakerbox-p550-blackdrive-postgres.conf \
    /etc/security/limits.d/95-brakerbox-p550-blackvault-postgres.conf \
    /etc/systemd/system/postgresql@18-main.service.d \
    /etc/systemd/system/postgresql@19-main.service.d \
    /usr/local/bin/pigeoncoop /usr/local/bin/pigeoneer /etc/pigeoncoop /var/lib/pigeoncoop \
    /etc/systemd/system/pigeoncoop.service /etc/systemd/system/pigeoncoop.service.d \
    /etc/mosquitto /var/lib/mosquitto /var/log/mosquitto; do
    if [[ -e "$_ap" ]]; then
        rm -rf "$_ap"
        _CLEANED_AUX_PATHS="true"
    fi
done
if [[ "$_CLEANED_AUX_PATHS" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Removed auxiliary PostgreSQL, PGDG cache, Mosquitto & PigeonCoop files"
fi

_apply_racecar_trim() {
    local want_nodoc="# Managed by BrakerRak (brakerbox-p550-ganesha.sh)
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/locale.alias"

    if ! printf '%s\n' "$want_nodoc" | cmp -s - "$DPKG_NODOC" 2>/dev/null; then
        printf '%s\n' "$want_nodoc" | brak_atomic_write "$DPKG_NODOC" 0644
        log_ok "Installed dpkg nodoc/en-only filter (${DPKG_NODOC})"
    else
        log_skip "dpkg nodoc/en-only filter already converged (${DPKG_NODOC})"
    fi

    # Ensure lightweight runtime & first-boot image tools before purging/cleaning APT
    local -a missing_tools=()
    command -v ethtool >/dev/null 2>&1 || missing_tools+=(ethtool)
    command -v setpci >/dev/null 2>&1 || missing_tools+=(pciutils)
    command -v sgdisk >/dev/null 2>&1 || missing_tools+=(gdisk)
    command -v growpart >/dev/null 2>&1 || missing_tools+=(cloud-guest-utils)
    command -v zerofree >/dev/null 2>&1 || missing_tools+=(zerofree)
    if (( ${#missing_tools[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
        if DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y --no-install-recommends "${missing_tools[@]}" >/dev/null 2>&1; then
            apt-get clean >/dev/null 2>&1 || true
            log_ok "Installed required runtime/firstboot utilities (${missing_tools[*]})"
        else
            log_warn "Could not install runtime utilities (${missing_tools[*]}) — install manually if offline"
        fi
    fi

    # Pin essential Pure-Ganesha runtime & RVDK Pass-2 packages before purge/autoremove
    if command -v apt-mark >/dev/null 2>&1; then
        local -a pin_pkgs=(
            nfs-ganesha nfs-ganesha-vfs nfs-common rpcbind libntirpc5.8 libnfsidmap1 keyutils
            btrfs-progs liblzo2-2 lvm2 dmeventd xfsprogs e2fsprogs parted nvme-cli util-linux
            openssh-server network-manager ethtool pciutils iproute2 nftables
            git gnupg curl python3 zstd rsync gdisk cloud-guest-utils zerofree
            linux-perf sudo systemd-timesyncd locales ca-certificates kmod udev
            procps iputils-ping jq bc btop openssl lz4
        )
        local -a installed_pins=()
        local p st
        for p in "${pin_pkgs[@]}"; do
            st="$(dpkg-query -Wf '${Status}' "$p" 2>/dev/null || true)"
            [[ "$st" == "install ok installed" ]] && installed_pins+=("$p")
        done
        if (( ${#installed_pins[@]} > 0 )); then
            apt-mark manual "${installed_pins[@]}" >/dev/null 2>&1 || true
        fi
    fi

    # Surgical installed-only purge list (NEVER touches gcc-14-base, libc-l10n, git-man,
    # gnupg-l10n, btop, rpcbind, nfs-ganesha*, btrfs-progs, libreiserfscore0t64, or xfsprogs)
    local -a purge_candidates=(
        postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
        libpq5 liburing2 ssl-cert
        mosquitto mosquitto-clients libmosquitto1
        es-sdk-npu es-sdk-dsp es-sdk-memory es-sdk-sys es-sdk-common es-sdk-log es-sdk-numa
        es-hae es-sdk-video-utils es-hw-watcher
        es-sdk-sample-npu-runtime es-sdk-sample-npu-resnet50 es-sdk-sample-npu-mobilenetv2 es-sdk-sample-npu-rtmpose
        eswin-eic7x-gpu ap12275-firmware
        build-essential gcc g++ cpp
        gcc-14 g++-14 cpp-14
        gcc-14-riscv64-linux-gnu g++-14-riscv64-linux-gnu cpp-14-riscv64-linux-gnu
        binutils binutils-common binutils-riscv64-linux-gnu libbinutils libgprofng0
        make autoconf automake autotools-dev libtool m4 bison flex
        dpkg-dev debhelper po-debconf autopoint gettext gettext-base
        docbook-xsl docbook-xml sgml-data xsltproc
        gdb icu-devtools postgresql-common-dev
        libasan8 libtsan2 liblsan0 libubsan1 libtcl8.6
        fio iperf3 libiperf0 libsctp1 sysstat
        librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0 libgfxdr0
        libibverbs1 librdmacm1t64 libnbd0 libboost-iostreams1.83.0 libboost-thread1.83.0 libfmt9
        libsensors5 libsensors-config
        man-db manpages manpages-dev groff-base fastfetch
        libjs-jquery libjs-underscore xdg-user-dirs
        cron bluez alsa-utils
        linux-headers-6.6.88-win2030 linux-headers-generic
    )
    local devpkg
    while IFS= read -r devpkg; do
        [[ -n "$devpkg" ]] && purge_candidates+=("$devpkg")
    done < <(dpkg-query -Wf '${Package}\n' 2>/dev/null | grep -E -- '-dev$' || true)

    local -a to_purge=()
    local -A seen_p=()
    local pkg pst
    for pkg in "${purge_candidates[@]}"; do
        [[ -n "${seen_p[$pkg]:-}" ]] && continue
        seen_p[$pkg]=1
        pst="$(dpkg-query -Wf '${Status}' "$pkg" 2>/dev/null || true)"
        [[ "$pst" == "install ok installed" ]] && to_purge+=("$pkg")
    done

    if (( ${#to_purge[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 purge -y "${to_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 autoremove --purge -y >/dev/null
        local -a rc_pkgs=()
        mapfile -t rc_pkgs < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files" {print $2}')
        if (( ${#rc_pkgs[@]} > 0 )); then
            dpkg --purge "${rc_pkgs[@]}" >/dev/null 2>&1 || true
        fi
        apt-get clean >/dev/null 2>&1 || true
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /var/cache/man/* /opt/eswin 2>/dev/null || true
        log_ok "Race-car purged ${#to_purge[@]} non-Ganesha/bloat/build/NPU packages + orphan dependencies"
    else
        log_skip "Race-car pure-Ganesha package footprint already converged"
    fi

    # Strip non-copyright docs, manpages, non-EN locales & unused NPU/WiFi firmware
    local stripped="false"
    local fw_p
    for fw_p in /lib/firmware/dsp_kernels /lib/firmware/eic7700_* /lib/firmware/*bcm43752* /lib/firmware/nvram_ap12275* /opt/eswin; do
        if [[ -e "$fw_p" ]]; then
            rm -rf "$fw_p" 2>/dev/null || true
            stripped="true"
        fi
    done
    if [[ -d /usr/share/man ]] && [[ -n "$(find /usr/share/man -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)" ]]; then
        rm -rf /usr/share/man/* /usr/share/info/* /usr/share/groff/* /usr/share/lintian/* 2>/dev/null || true
        stripped="true"
    fi
    if [[ -d /usr/share/locale ]] && [[ -n "$(find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' 2>/dev/null | head -n 1)" ]]; then
        find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
        stripped="true"
    fi
    if [[ -d /usr/share/doc ]] && [[ -n "$(find /usr/share/doc -mindepth 2 -type f ! -name copyright 2>/dev/null | head -n 1)" ]]; then
        find /usr/share/doc -depth -mindepth 2 -type f ! -name copyright -delete 2>/dev/null || true
        stripped="true"
    fi
    if [[ "$stripped" == "true" ]]; then
        log_ok "Stripped docs, manpages, non-EN locales & unused NPU/WiFi firmware"
    else
        log_skip "Docs, manpages, non-EN locales & unused firmware already trimmed"
    fi

    local -a mask_units=(
        bluetooth.service cron.service firstboot.service
        dpkg-db-backup.timer apt-daily.timer apt-daily-upgrade.timer
        man-db.timer e2scrub_all.timer fstrim.timer xfs_scrub_all.timer sysstat-rotate.timer
    )
    local masked_cnt=0 u st_u
    for u in "${mask_units[@]}"; do
        st_u="$(systemctl is-enabled "$u" 2>/dev/null || true)"
        if [[ "$st_u" == "disabled" && -f "/etc/systemd/system/${u}" && ! -L "/etc/systemd/system/${u}" ]]; then
            continue
        fi
        if [[ "$st_u" != "masked" && "$st_u" != "not-found" && -n "$st_u" ]]; then
            systemctl disable --now "$u" >/dev/null 2>&1 || true
            systemctl mask "$u" >/dev/null 2>&1 || true
            masked_cnt=$((masked_cnt + 1))
        fi
    done
    if (( masked_cnt > 0 )); then
        log_ok "Disabled & masked ${masked_cnt} non-Ganesha services/timers"
    else
        log_skip "Non-Ganesha background services/timers already masked"
    fi

    # Mask systemd-gpt-auto-generator so RockOS's unformatted GPT swap partition (mmcblk0p2)
    # does not generate a failed .swap unit and degrade `systemctl is-system-running` on cold boot.
    local gpt_gen="/etc/systemd/system-generators/systemd-gpt-auto-generator"
    if [[ ! -L "$gpt_gen" || "$(readlink "$gpt_gen" 2>/dev/null || true)" != "/dev/null" ]]; then
        mkdir -p /etc/systemd/system-generators
        ln -sf /dev/null "$gpt_gen"
        log_ok "Masked systemd-gpt-auto-generator (prevents unformatted mmcblk0p2 swap unit failure)"
    else
        log_skip "systemd-gpt-auto-generator already masked"
    fi

    mkdir -p /var/lib/brakerrak
    if [[ ! -f "$TRIM_STAMP" ]] || ! grep -q '^EDITION=brakerbox-p550-ganesha$' "$TRIM_STAMP" 2>/dev/null; then
        printf 'EDITION=brakerbox-p550-ganesha\nCONVERGED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | brak_atomic_write "$TRIM_STAMP" 0644
        log_ok "Recorded race-car trim stamp (${TRIM_STAMP})"
    else
        log_skip "Race-car trim stamp already present (${TRIM_STAMP})"
    fi
}

_apply_racecar_trim

# ------------------------------------------------------------------------------
# 6. Boot-persistent runtime tuning script & cycle-free systemd unit
#    `After=network-online.target local-fs.target` converges 1.80 GHz, pwm1=60%,
#    fusb303b/NPU/DSP/GPU/idle-xfs cure, APST=0/PS0, Btrfs compress=lzo, eMMC
#    commit=60, NVMe ra=128K, 4-hart PLIC IRQ isolation & pure-NFS st_gmac NICs.
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-P550:Ganesha Boot-Persistent 1.80 GHz, Thermal, IRQ, Btrfs LZO & Pure-NFS NIC Tune
set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive P550 OoO harts to unlocked 1.80 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && printf 'performance' > "$gov" 2>/dev/null || true
done

# 2. Set active cooling floor pwm1=60% (~4,185 RPM; <=39.0 C across 60s 4-lane mixed soak)
for h in /sys/class/hwmon/hwmon*; do
    [[ -r "${h}/name" ]] || continue
    if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" && -w "${h}/pwm1" ]]; then
        printf '60' > "${h}/pwm1" 2>/dev/null || true
    fi
done

# 3. Cure initramfs-loaded HF106C fusb303b IRQ storm & unload NPU/DSP/GPU (+ idle xfs)
for drv_dir in /sys/bus/i2c/drivers/typec_fusb303b /sys/bus/i2c/drivers/fusb303b; do
    [[ -d "$drv_dir" ]] || continue
    for dev_link in "${drv_dir}"/[0-9]*-*; do
        [[ -e "$dev_link" ]] || continue
        dev_id="$(basename "$dev_link")"
        [[ -w "${drv_dir}/unbind" ]] && printf '%s' "$dev_id" > "${drv_dir}/unbind" 2>/dev/null || true
    done
done
for mod in fusb303b eic7700_npu eic7700_dsp pvrsrvkm; do
    if awk -v m="$mod" '$1 == m {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        modprobe -r "$mod" 2>/dev/null || rmmod "$mod" 2>/dev/null || true
    fi
done
if awk '$1 == "xfs" && $3 == 0 {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
    rmmod xfs 2>/dev/null || true
fi

# 4. Disable NVMe APST & lock Power State 0 (SN850X ships APST=Enabled -> PS4)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 5. Enforce eMMC ext4 endurance, Btrfs compress=lzo vault & dual-media queue sysfs (add_random before read_ahead_kb)
for mnt in / /boot; do
    mountpoint -q "$mnt" 2>/dev/null || continue
    [[ "$(findmnt -no FSTYPE "$mnt" 2>/dev/null || true)" == "ext4" ]] || continue
    mount -o remount,noatime,nodiratime,commit=60 "$mnt" 2>/dev/null || true
done
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    mount -o remount,compress=lzo,noatime /mnt/nfs_vault 2>/dev/null || true
fi
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]] && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]] && echo 1 > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]] && echo 0 > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 128 > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ "$(basename "$mmc")" == *boot* || "$(basename "$mmc")" == *rpmb* ]] && continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 1 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 128 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 6. 4-Hart SiFive PLIC IRQ Isolation (CPU 0 strictly dedicated to nvme0q0..q4 PCI-MSI):
#    CPU 1 = mmc0 + 51838000.i2c + fan_control + pvt + xhci-hcd:usb3 | CPU 1-3 = ttyS2
#    CPU 2 = end0 (bond0 slave 0) | CPU 3 = end1 (bond0 slave 1) + xhci-hcd:usb1
pin_irq() {
    local pat="$1" cpus="$2" irq
    while IFS= read -r irq; do
        [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] || continue
        printf '%s' "$cpus" > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
    done < <(awk -v p="$pat" '$0 ~ p {sub(/:/,"",$1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)
}
pin_irq 'mmc0' '1'
pin_irq '51838000\.i2c' '1'
pin_irq 'fan_control' '1'
pin_irq 'pvt' '1'
pin_irq 'xhci-hcd:usb3' '1'
pin_irq 'ttyS2' '1-3'
pin_irq 'end0' '2'
pin_irq 'end1' '3'
pin_irq 'xhci-hcd:usb1' '3'

# 7. Tune both st_gmac bond0 slaves for pure NFS-Ganesha: 1024/1024 rings, asymmetric
#    rx-usecs=25 (24us hardware RIWT floor) + tx-usecs=1000 tx-frames=32, GRO on,
#    and RPS=0 / RFS=0 (beats RPS=0xc +7.0% 4K RR & +8.1% 4-lane soak SeqW)
for _ in $(seq 1 15); do
    if [[ -r /sys/class/net/bond0/operstate && "$(cat /sys/class/net/bond0/operstate 2>/dev/null || true)" == "up" ]] || \
       [[ -r /sys/class/net/end0/operstate && "$(cat /sys/class/net/end0/operstate 2>/dev/null || true)" == "up" ]]; then
        break
    fi
    sleep 1
done

for m in bonding tcp_bbr; do
    modprobe "$m" 2>/dev/null || true
done
sysctl -w net.core.rps_sock_flow_entries=0 net.core.busy_poll=0 net.core.busy_read=0 >/dev/null 2>&1 || true

for nic in end0 end1; do
    [[ -d "/sys/class/net/${nic}" ]] || continue
    if command -v ethtool >/dev/null 2>&1; then
        ethtool -G "$nic" rx 1024 tx 1024 >/dev/null 2>&1 || true
        ethtool -C "$nic" rx-usecs 25 tx-usecs 1000 tx-frames 32 >/dev/null 2>&1 || true
        ethtool -K "$nic" gro on >/dev/null 2>&1 || true
    fi
    for rxq in /sys/class/net/"$nic"/queues/rx-*; do
        [[ -d "$rxq" ]] || continue
        [[ -w "${rxq}/rps_cpus" ]] && echo 0 > "${rxq}/rps_cpus" 2>/dev/null || true
        [[ -w "${rxq}/rps_flow_cnt" ]] && echo 0 > "${rxq}/rps_flow_cnt" 2>/dev/null || true
    done
done

# 8. Re-apply Ganesha sysctls last (wins over any lower-numbered drop-in)
[[ -f /etc/sysctl.d/96-brakerbox-p550-ganesha.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-p550-ganesha.conf >/dev/null 2>&1 || true
EOF

WANT_TUNE_UNIT="[Unit]
Description=DREW-V Labs BrakerBox-P550:Ganesha 1.80 GHz, Thermal, PLIC IRQ, Btrfs LZO & Pure-NFS NIC Tune
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${TUNE_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target"

TUNE_CHANGED="false"
if ! printf '%s\n' "$WANT_TUNE_SH" | cmp -s - "$TUNE_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_SH" | brak_atomic_write "$TUNE_SCRIPT" 0755
    TUNE_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_TUNE_UNIT" | cmp -s - "$TUNE_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_UNIT" | brak_atomic_write "$TUNE_SERVICE" 0644
    systemctl daemon-reload
    systemctl enable brakerbox-p550-ganesha-tune.service >/dev/null 2>&1 || true
    TUNE_CHANGED="true"
fi

if [[ "$TUNE_CHANGED" == "true" ]] || ! systemctl is-active --quiet brakerbox-p550-ganesha-tune.service 2>/dev/null; then
    systemctl restart brakerbox-p550-ganesha-tune.service
    log_ok "Applied boot-persistent P550:Ganesha 1.80 GHz, thermal, PLIC IRQ, Btrfs LZO & Pure-NFS NIC tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent P550:Ganesha 1.80 GHz, thermal, PLIC IRQ, Btrfs LZO & Pure-NFS NIC tune already converged"
fi

log_brak "BrakerBox-P550:Ganesha Edition DeepTune Complete!"
