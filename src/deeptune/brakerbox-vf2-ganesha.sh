#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-VF2:Ganesha
# Path: brakerrak/src/deeptune/brakerbox-vf2-ganesha.sh
#
# Usage:
#   bash src/deeptune/brakerbox-vf2-ganesha.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-vf2-ganesha.sh apply
#   bash src/deeptune/brakerbox-vf2-ganesha.sh status
#
# Preconditions (fail-fast):
#   • StarFive VisionFive 2 (StarFive JH7110, 4x SiFive U74 harts, >= 3 GiB RAM)
#   • Dedicated M.2 PCIe payload NVMe block device (OS boots off microSD/eMMC)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nfs_vault mounted,
#     nfs-ganesha.service & /etc/ganesha/ganesha.conf present
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 RVDK drift):
#   1. Clean transition guard (strips stale BlackDrive/Slonik drop-ins & unblocks
#      btrfs), Race-Car module blacklist (venc/vdec/jpu/pvrsrvkm/WiFi/BT), Sv39
#      HugePages reclamation (vm.nr_hugepages=0 unlocking ~7.5 GiB VFS page cache),
#      byte-bounded VM writeback (128M/384M @ 500/3000cs + vfs_cache_pressure=50)
#      & L2-aware 2 MiB CUBIC TCP (tsq=256KiB, netdev_budget=1200, busy_poll=0)
#   2. Warning-free Pure-TCP NFS-Ganesha 6.5 config (/etc/ganesha/ganesha-vf2-ganesha.conf:
#      Enable_UDP=false, Enable_NFS_Stats=false [+16.3% stat / +15.3% unlink],
#      Only_Numeric_Owners=true, Minor_Versions=0,1,2, Delegations=None,
#      RPC_Ioq_ThrdMax=64, MDCACHE NParts=17/131072/2048/512/128, 1 MiB I/O)
#      + VIP cgroup QoS (CPUWeight=200, IOWeight=500, Nice=-5, LimitNOFILE=1048576,
#      MemoryHigh=6144M [3072M on 4GB], overriding RVDK yield drop-in cleanly)
#   3. Dual-media storage udev rule (NVMe none/rqa=1/io_timeout=3000/ra=512 +
#      microSD none/rqa=2/ra=512 with Linux 6.12 add_random-before-ra ordering),
#      SN770 APST=0/PS=0 hardening (stock MRRS=512B preserved), Btrfs compress=lzo
#      (+107.4% compressible write vs zstd:3, +42.7% vs zstd:1, 1.78x ratio),
#      SD root noatime/commit=60 & 32M journald
#   4. Pure-Ganesha service enforcement (disables/masks PostgreSQL, Mosquitto,
#      PigeonCoop, nfs-kernel-server, rpcbind, nfs-ganesha-lock & rpc-statd;
#      cleanly disables pigeoneer; purges PG18/PigeonCoop files & PGDG repo)
#   5. Race-Car bloat & image trim (01-brakerbox-nodoc, pins Ganesha/Btrfs/LVM2/
#      NVMe/RVDK Pass-2 pkgs incl. rpcbind/xfsprogs/gdisk/cloud-guest-utils/
#      zerofree, purges PG18/MQTT/GPU/VPU/Docker/LLVM/GCC/MTA [incl. bsd-mailx &
#      gpg-wks-server to avoid courier-mta replacement], strips docs/manpages/
#      non-EN locales/ISP/RVDK bundles, masks unused units & writes trim stamp)
#   6. Boot-persistent 3-way PLIC IRQ isolation (CPU0=NVMe MSI-X exclusive,
#      CPU1=zero-IRQ Ganesha compute, CPU2=dw-mci+power-controller+ttyS0,
#      CPU3=eth0 GbE), starfive-dwmac 1024/1024 rings / 50us RX (hw 49) / 250us
#      TX / 16 frames / RPS=0 / XPS=0, NVMe APST=0, Btrfs lzo remount & 1.5 GHz
#      performance governor (brakerbox-vf2-ganesha-tune.service)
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
    brak_log_init "BRAKERRAK:VF2-GANESHA"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:VF2-GANESHA]\033[0m %s\n" "$1"; }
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
  brakerbox-vf2-ganesha.sh check [--pre-forge]
  sudo brakerbox-vf2-ganesha.sh apply
  brakerbox-vf2-ganesha.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-vf2-ganesha-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-vf2-ganesha.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-vf2-ganesha-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-vf2-ganesha.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-vf2-ganesha.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-vf2-ganesha.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
TRIM_STAMP="/var/lib/brakerrak/racecar-trimmed.stamp"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-vf2-ganesha-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-vf2-ganesha-tune.service"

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

_detect_hailo_pci() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local dev vendor
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" ]] || continue
        vendor="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$vendor" == "0x1e60" ]]; then
            basename "$dev"
            return 0
        fi
    done
    printf ''
}

_detect_mem_gb() {
    awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0
}

_check_preconditions() {
    local -a missing=()

    # 1. StarFive VisionFive 2 / JH7110 silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-VF2:Ganesha requires bare-metal StarFive VisionFive 2 (JH7110)")
    elif ! grep -qiE 'visionfive 2|vf2|jh7110' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-VF2:Ganesha requires StarFive VisionFive 2 JH7110)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(_detect_mem_gb)"
    if (( harts < 4 )); then
        missing+=("CPU harts=${harts} < 4 (StarFive JH7110 requires 4x SiFive U74 harts)")
    fi
    if (( mem_gb < 3 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 3 GiB (VisionFive 2 4GB/8GB LPDDR4 required)")
    fi

    # 2. Dedicated M.2 PCIe payload NVMe hardware presence
    local payload_dev hailo_bdf
    payload_dev="$(_detect_payload_nvme)"
    if [[ -z "$payload_dev" ]]; then
        hailo_bdf="$(_detect_hailo_pci)"
        if [[ -n "$hailo_bdf" ]]; then
            missing+=("No dedicated payload NVMe found; Hailo PCIe NPU detected at ${hailo_bdf} (use '--role blaisebox --tune hailo8' for M.2 NPU builds)")
        else
            missing+=("Dedicated M.2 payload NVMe missing: no non-OS /dev/nvme*n1 block device detected (verify M.2 NVMe seating)")
        fi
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
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted (vg_braker/lv_nfsvault required)")
        fi
        if [[ ! -f "$GANESHA_CONF_SRC" ]]; then
            missing+=("NFS-Ganesha base config (${GANESHA_CONF_SRC}) not found")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-VF2:Ganesha:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-VF2:Ganesha preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-VF2:Ganesha"
    _pdev="$(_detect_payload_nvme)"
    _pbase=""
    [[ -n "$_pdev" ]] && _pbase="$(basename "$_pdev")"
    _nvme_lba="n/a"
    _nvme_ra="n/a"
    _nvme_rqa="n/a"
    _nvme_tmo="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _nvme_lba="$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo n/a)"
        _nvme_ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
        _nvme_rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _nvme_tmo="$(cat "/sys/block/${_pbase}/queue/io_timeout" 2>/dev/null || echo n/a)"
    fi
    _sd_sched="$(cat /sys/block/mmcblk1/queue/scheduler 2>/dev/null || echo n/a)"
    _sd_ra="$(cat /sys/block/mmcblk1/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _mem_av="$(awk '/^MemAvailable:/ {printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _vault_fs="$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || echo unmounted)"
    _vault_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || echo n/a)"
    _gan_state="$(systemctl is-active nfs-ganesha.service 2>/dev/null || echo inactive)"
    printf "  • Payload NVMe      : %s (lbs=%sB, rqa=%s, io_timeout=%sms, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_rqa" "$_nvme_tmo" "$_nvme_ra"
    printf "  • NFS Vault Mount   : /mnt/nfs_vault (%s | %s)\n" "$_vault_fs" "$_vault_opts"
    printf "  • microSD Queue     : sched=%s, ra=%s KiB\n" "$_sd_sched" "$_sd_ra"
    printf "  • Kernel Sysctl     : %s (HugePages=%s, MemAvailable=%s MiB)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$_hp_tot" "$_mem_av"
    printf "  • Module Blacklist  : %s\n" "$([[ -f "$BLACKLIST_FILE" ]] && echo "converged (${BLACKLIST_FILE})" || echo "missing")"
    printf "  • Ganesha 6.5 Conf  : %s (service=%s)\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "missing")" "$_gan_state"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Race-Car Stamp    : %s\n" "$([[ -f "$TRIM_STAMP" ]] && echo "converged (${TRIM_STAMP})" || echo "absent")"
    printf "  • IRQ/NIC/NVMe Unit : %s\n" "$(systemctl is-enabled brakerbox-vf2-ganesha-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-vf2-ganesha.sh apply'."
fi

_check_preconditions

# Resolve 8 GiB vs 4 GiB VisionFive 2 pure-Ganesha memory profile.
# Stripping PostgreSQL & reclaiming Sv39 HugePages unlocks ~7.5 GiB LPDDR4 for
# Linux VFS page cache, dentry/inode caches, and NFS-Ganesha MDCACHE.
MEM_GB="$(_detect_mem_gb)"
if (( MEM_GB >= 6 )); then
    VM_DIRTY_BG_BYTES="134217728"   # 128 MiB
    VM_DIRTY_BYTES="402653184"      # 384 MiB
    GANESHA_MEM_HIGH="6144M"
    MDCACHE_ENTRIES="131072"
    MDCACHE_CHUNKS_HW="2048"
    MDCACHE_CHUNKS_LW="512"
else
    VM_DIRTY_BG_BYTES="67108864"    # 64 MiB
    VM_DIRTY_BYTES="201326592"      # 192 MiB
    GANESHA_MEM_HIGH="3072M"
    MDCACHE_ENTRIES="65536"
    MDCACHE_CHUNKS_HW="1024"
    MDCACHE_CHUNKS_LW="256"
fi

# ------------------------------------------------------------------------------
# 1. Clean transition guard (BlackDrive/Slonik -> Ganesha), Race-Car module
#    blacklist, Sv39 HugePages reclamation, VM writeback & L2-aware TCP
# ------------------------------------------------------------------------------
_STALE_ED=(
    /etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf
    /etc/sysctl.d/96-brakerbox-vf2-slonik.conf
    /etc/sysctl.d/96-brakerbox-vf2-slonik18.conf
    /etc/sysctl.d/96-brakerbox-vf2-slonik19.conf
    /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    /etc/modprobe.d/95-brakerbox-vf2-slonik-blacklist.conf
    /etc/modprobe.d/95-brakerbox-vf2-slonik18-blacklist.conf
    /etc/modprobe.d/95-brakerbox-vf2-slonik19-blacklist.conf
    /etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf
    /etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik.conf
    /etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik18.conf
    /etc/postgresql/19/main/conf.d/99-z-brakerbox-vf2-slonik19.conf
    /etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-vf2-blackdrive.conf
    /etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-vf2-slonik.conf
    /etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-vf2-slonik18.conf
    /etc/systemd/system/postgresql@19-main.service.d/95-brakerbox-vf2-slonik19.conf
    /etc/security/limits.d/95-brakerbox-vf2-blackdrive-postgres.conf
    /etc/security/limits.d/95-brakerbox-vf2-slonik-postgres.conf
    /etc/security/limits.d/95-brakerbox-vf2-slonik18-postgres.conf
    /etc/security/limits.d/95-brakerbox-vf2-slonik19-postgres.conf
    /etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules
    /etc/udev/rules.d/61-brakerbox-vf2-slonik-storage.rules
    /etc/udev/rules.d/61-brakerbox-vf2-slonik18-storage.rules
    /etc/udev/rules.d/61-brakerbox-vf2-slonik19-storage.rules
    /etc/systemd/system/brakerbox-vf2-blackdrive-tune.service
    /usr/local/sbin/brakerbox-vf2-blackdrive-tune.sh
    /etc/systemd/system/brakerbox-vf2-slonik-tune.service
    /usr/local/sbin/brakerbox-vf2-slonik-tune.sh
    /etc/systemd/system/brakerbox-vf2-slonik18-tune.service
    /usr/local/sbin/brakerbox-vf2-slonik18-tune.sh
    /etc/systemd/system/brakerbox-vf2-slonik19-tune.service
    /usr/local/sbin/brakerbox-vf2-slonik19-tune.sh
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-vf2-blackdrive.conf
    /etc/ganesha/ganesha-blackdrive.conf
    /etc/systemd/system/pigeoncoop.service.d/90-brakerbox-vf2-blackdrive.conf
    /etc/systemd/journald.conf.d/96-brakerbox-vf2-blackdrive.conf
    /etc/systemd/journald.conf.d/96-brakerbox-vf2-slonik.conf
    /etc/systemd/journald.conf.d/96-brakerbox-vf2-slonik18.conf
    /etc/systemd/journald.conf.d/96-brakerbox-vf2-slonik19.conf
)
_CLEANED_STALE="false"
for _f in "${_STALE_ED[@]}"; do
    if [[ -e "$_f" ]]; then
        case "$_f" in
            *brakerbox-vf2-*-tune.service)
                systemctl disable --now "$(basename "$_f")" >/dev/null 2>&1 || true ;;
        esac
        rm -f "$_f"
        _CLEANED_STALE="true"
    fi
done
if [[ "$_CLEANED_STALE" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Removed legacy VF2 BlackDrive/Slonik drop-ins during transition to Ganesha"
fi

WANT_BLACKLIST="# DREW-V Labs // BrakerBox-VF2:Ganesha Race-Car Kernel Module Blacklist (Pure NFS-Ganesha)
blacklist venc
blacklist vdec
blacklist jpu
blacklist pvrsrvkm
blacklist aic8800_bsp
blacklist aic8800_fdrv
blacklist aic8800_btlpm
blacklist bluetooth
blacklist btusb"

if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$BLACKLIST_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$BLACKLIST_FILE" 0644
    log_ok "Installed pure-Ganesha kernel module blacklist (${BLACKLIST_FILE})"
else
    log_skip "Pure-Ganesha kernel module blacklist already converged (${BLACKLIST_FILE})"
fi

_UNLOADED_MODS=()
for _m in venc vdec jpu pvrsrvkm; do
    if awk -v mod="$_m" '$1 == mod {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        if rmmod "$_m" 2>/dev/null; then
            _UNLOADED_MODS+=("$_m")
        fi
    fi
done
if (( ${#_UNLOADED_MODS[@]} > 0 )); then
    log_ok "Unloaded non-Ganesha kernel modules: ${_UNLOADED_MODS[*]}"
fi

# Note: Linux 6.12.5-starfive omits tcp_bbr, sch_htb, sch_fq_codel & cls_flower (cubic + pfifo_fast);
# 2 MiB socket caps (4 MiB regressed 4K randread -7.4% & inflated soak GMAC overflows +17.4%),
# tcp_limit_output_bytes=256 KiB + netdev_budget=1200 cut mixed-soak GMAC RX overflows -29.0%,
# and 128M/384M @ 500/3000cs beats 32M/128M (+21.7% soak write) while bounding flush tail p99 (-24.7%).
WANT_SYSCTL="# DREW-V Labs // BrakerBox-VF2:Ganesha Kernel VM, Page-Cache & Pure-NFS Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x SiFive U74 @ 1.5GHz, 2MB L2, SD + 4Kn Btrfs NVMe PCIe Gen2 x1)
# Reclaim 100% of Sv39 HugePages into Linux VFS page cache & Ganesha MDCACHE (~7.5 GiB usable on 8GB VF2)
vm.nr_hugepages = 0

# Bounded NVMe/Btrfs lzo writeback: 128M/384M @ 500/3000cs avoids premature balance_dirty_pages stalls
vm.dirty_background_bytes = ${VM_DIRTY_BG_BYTES}
vm.dirty_bytes = ${VM_DIRTY_BYTES}
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# L2-cache-aware 1GbE TCP buffers & TX pacing for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 262144
net.ipv4.tcp_slow_start_after_idle = 0
net.core.busy_read = 0
net.core.busy_poll = 0
net.core.netdev_budget = 1200
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied Ganesha VM (128M/384M, nr_hugepages=0) & L2-aware TCP sysctls (${SYSCTL_FILE})"
else
    _cur_hp="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _cur_nb="$(sysctl -n net.core.netdev_budget 2>/dev/null || echo 0)"
    if (( _cur_hp > 0 )) || [[ "$_cur_nb" != "1200" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
        log_ok "Re-converged Ganesha sysctls (nr_hugepages=0, netdev_budget=1200)"
    else
        log_skip "Ganesha kernel VM, page-cache & L2-aware TCP sysctls already converged (${SYSCTL_FILE})"
    fi
fi

# ------------------------------------------------------------------------------
# 2. Warning-free Pure-TCP NFS-Ganesha 6.5 config + VIP cgroup QoS drop-in
#    Leaves /etc/ganesha/ganesha.conf & 90-rvdk-qos.conf untouched so upstream
#    RVDK mods/nfs-vault stays [SKIP] on Pass 2, dynamically inheriting every
#    EXPORT block (zero hardcoded LAN CIDRs).
# ------------------------------------------------------------------------------
_render_ganesha_v6_exports() {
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
    _GANESHA_EXPORTS="$(_render_ganesha_v6_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:Ganesha Pure NFSv4.2 Server Config (Ganesha 6.5)
# Managed by: brakerrak/src/deeptune/brakerbox-vf2-ganesha.sh
# - Pure TCP :2049 only (Enable_UDP=false, Enable_NLM/RQUOTA/NFSACL=false)
# - Empirical U74 wins: Enable_NFS_Stats=false (+16.3% stat / +15.3% unlink),
#   Only_Numeric_Owners=true, RPC_Ioq_ThrdMax=64, Delegations=None, 1 MiB I/O
# - Unlocked MDCACHE (${MDCACHE_ENTRIES} entries, NParts=17, Dir_Chunk=128)
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    Enable_NFSACL = false;
    Enable_TCP_keepalive = true;
    Mount_Path_Pseudo = true;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Enable_NFS_Stats = false;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
    Only_Numeric_Owners = true;
    Delegations = false;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = ${MDCACHE_ENTRIES};
    Chunks_HWMark = ${MDCACHE_CHUNKS_HW};
    Chunks_LWMark = ${MDCACHE_CHUNKS_LW};
    Dir_Chunk = 128;
    FD_Limit_Percent = 95;
    FD_HWMark_Percent = 90;
    FD_LWMark_Percent = 50;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-vf2-ganesha.sh)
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
            log_ok "Applied warning-free Pure-TCP NFS-Ganesha 6.5 config & VIP QoS (${GANESHA_CONF_ED})"
        elif ! systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
            systemctl enable --now nfs-ganesha.service
            log_ok "Started Pure-TCP NFS-Ganesha 6.5 service (${GANESHA_CONF_ED})"
        else
            log_skip "Pure-TCP NFS-Ganesha 6.5 config & VIP QoS already converged (${GANESHA_CONF_ED})"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 3. Dual-media storage queue udev rule, SN770 APST=0/PS=0, Btrfs lzo remount,
#    SD endurance & 32M journald
#    NOTE: Linux 6.12 blk-sysfs queue_limits_commit_update() resets read_ahead_kb to 128 KiB
#    whenever queue/add_random is written; read_ahead_kb MUST therefore appear strictly LAST.
#    NOTE: NVMe read_ahead_kb=512 is the empirical pure-NFS optimum (-20.1% cold read p99 vs 256;
#    1024 KiB regressed -18.4% with 17.1s p99 cliff). Preserve stock MRRS=512B on SN770.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-VF2:Ganesha Dual-Media Storage Queue Tuning
# - NVMe (PCIe Gen2 x1 4Kn): none, rq_affinity=1 (single 2MB L2 LLC), io_timeout=3000ms (10x faster PLDA lost-MSI poll), ra=512K
# - microSD (DW MMC HS 4-bit): none, rq_affinity=2 (pinned to CPU 2 dw-mci IRQ), ra=512K
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"'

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
        _ntm="$(cat "${_nv}/queue/io_timeout" 2>/dev/null || true)"
        if [[ "$_ns" != *"[none]"* || "$_nra" != "512" || "$_nrq" != "1" || "$_ntm" != "3000" ]]; then
            STORAGE_NEEDS_APPLY="true"
            break
        fi
    done
    if [[ "$STORAGE_NEEDS_APPLY" == "false" ]]; then
        for _mmc in /sys/block/mmcblk[0-9]*; do
            [[ -d "${_mmc}/queue" ]] || continue
            _ms="$(cat "${_mmc}/queue/scheduler" 2>/dev/null || true)"
            _mra="$(cat "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true)"
            _mrq="$(cat "${_mmc}/queue/rq_affinity" 2>/dev/null || true)"
            if [[ "$_ms" != *"[none]"* || "$_mra" != "512" || "$_mrq" != "2" ]]; then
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
        [[ -w "${_nv}/queue/io_timeout" ]] && echo 3000 > "${_nv}/queue/io_timeout" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]] && echo 0 > "${_nv}/queue/add_random" 2>/dev/null || true
        # Must be written LAST on Linux 6.12+: add_random resets read_ahead_kb to 128
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 512 > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ -w "${_mmc}/queue/scheduler" ]] && echo none > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 2 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        # Must be written LAST on Linux 6.12+: add_random resets read_ahead_kb to 128
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 512 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied dual-media NVMe (ra=512K) & microSD (ra=512K) udev rules & live sysfs (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe & microSD udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
fi

# Disable NVMe APST & lock Power State 0 live (mitigates JH7110 PLDA PCIe1 lost-MSI timeouts)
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
        [[ -w /sys/module/nvme_core/parameters/io_timeout ]] && echo 5 > /sys/module/nvme_core/parameters/io_timeout 2>/dev/null || true
        log_ok "Disabled NVMe APST & locked Power State 0 on ${_NVME_CTRL} (io_timeout=3000ms)"
    else
        log_skip "NVMe APST=0 & Power State 0 already converged on ${_NVME_CTRL}"
    fi
fi

# Align /mnt/nfs_vault Btrfs compression to lzo live (boot-persisted via tune service so RVDK's fstab stays [SKIP])
# Empirical 2-wide U74 winner: lzo saturates full 1GbE (112.9 MiB/s, +107.4% vs zstd:3, +42.7% vs zstd:1) at 1.78x ratio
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

# Remount SD-backed ext4 root with noatime,nodiratime,commit=60 to cut flash wear
_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
_root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
if [[ "$_root_src" == /dev/mmcblk* && "$_root_fstype" == "ext4" ]]; then
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",commit=60,"* ]]; then
        mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
        log_ok "Remounted SD root (${_root_src}) with noatime,nodiratime,commit=60"
    else
        log_skip "SD root mount (${_root_src}) already aligned (noatime,nodiratime,commit=60)"
    fi
fi

WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=32M
SystemKeepFree=256M
RuntimeMaxUse=16M
SyncIntervalSec=30s"

if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=32M >/dev/null 2>&1 || true
    log_ok "Tightened SD-friendly journald cap to 32M (${JOURNALD_DROPIN})"
else
    log_skip "SD-friendly journald 32M cap already converged"
fi

# ------------------------------------------------------------------------------
# 4. Pure-Ganesha service enforcement (disable/mask PG18, MQTT, PigeonCoop &
#    legacy NFSv2/v3 rpcbind/rpc-statd/nfs-ganesha-lock daemons)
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
    /var/lib/rvdk/pgdg-riscv64 /etc/apt/sources.list.d/pgdg.list /etc/apt/sources.list.d/rvdk-local-pgdg.list \
    /etc/pigeoncoop /usr/local/bin/pigeoncoop \
    /etc/systemd/system/pigeoncoop.service /etc/systemd/system/pigeoncoop.service.d \
    /etc/systemd/system/postgresql@18-main.service.d; do
    if [[ -e "$_ap" ]]; then
        rm -rf "$_ap"
        _CLEANED_AUX_PATHS="true"
    fi
done
if [[ "$_CLEANED_AUX_PATHS" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Removed auxiliary PostgreSQL, PGDG cache & PigeonCoop files"
fi

# ------------------------------------------------------------------------------
# 5. Race-Car Bloat & Image Trim (strictly preserves Ganesha 6.5, Btrfs, LVM2,
#    NVMe & RVDK Pass-2; keeps rpcbind pkg installed as Debian dep while masked)
# ------------------------------------------------------------------------------
_apply_racecar_trim() {
    local want_nodoc="# DREW-V Labs // BrakerBox-VF2:Ganesha Race-Car dpkg Filter
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/locale.alias"

    if ! printf '%s\n' "$want_nodoc" | cmp -s - "$DPKG_NODOC" 2>/dev/null; then
        printf '%s\n' "$want_nodoc" | brak_atomic_write "$DPKG_NODOC" 0644
        log_ok "Installed race-car dpkg nodoc/en-only filter (${DPKG_NODOC})"
    else
        log_skip "Race-car dpkg nodoc/en-only filter already converged (${DPKG_NODOC})"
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

    # Pin essential Pure-Ganesha runtime & RVDK Pass-2 packages
    # (rpcbind is a Debian Depends of nfs-ganesha & stays masked; xfsprogs keeps rvdk mods/nvme-4kn [SKIP])
    if command -v apt-mark >/dev/null 2>&1; then
        local -a pin_pkgs=(
            nfs-ganesha nfs-ganesha-vfs nfs-common rpcbind libntirpc6.3 libnfsidmap1
            btrfs-progs lvm2 dmeventd xfsprogs e2fsprogs parted nvme-cli util-linux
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

    # Surgical installed-only purge list:
    # - Purges bsd-mailx & gpg-wks-server alongside exim4 so APT never auto-installs courier-mta
    # - NEVER touches rpcbind, nfs-ganesha*, btrfs-progs, xfsprogs, libicu78, gcc-16-base,
    #   libgcc-s1, libperl5.44, libapt-pkg7.0, libc-l10n, git-man, gnupg-l10n, or libbluetooth3
    local -a purge_candidates=(
        postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
        libpq5 liburing2 ssl-cert
        mosquitto mosquitto-clients libmosquitto1
        img-pvr-rogue vpu-modules-6.12.5 vpu-modules-config v4l2test v4l-utils
        aic8800d80-sdio-wifi-firmware aic8800-firmware wireless-regdb bluez-tools bluez-obexd
        pulseaudio alsa-utils alsa-ucm-conf alsa-topology-conf
        docker.io docker-cli docker-buildx docker-registry containerd runc cgroupfs-mount
        mesa-opencl-icd ocl-icd-libopencl1 libclc-22 libclc-22-dev libllvm22 libllvm19
        libllvmspirvlib22.1 libclang-cpp22 libclang-rt-22-dev libclang-common-22-dev
        libosmesa6 libz3-4
        evolution-data-server-common libcamel-1.2-68 gsettings-desktop-schemas
        dconf-gsettings-backend dconf-service network-manager-l10n libglib2.0-data shared-mime-info
        exim4-daemon-light exim4-base exim4-config bsd-mailx gpg-wks-server
        courier-mta courier-base courier-authdaemon courier-authlib courier-authlib-userdb
        expect tcl-expect tcl8.6 libtcl8.6 libperl5.40 perl-modules-5.40
        libcourier-unicode8 libnet-cidr-perl gnutls-bin
        apparmor sysstat cron rocm-smi librocm-smi64-1
        iperf3 iperf3-client libiperf0 libsctp1 fio librados2 librbd1 libglusterfs0 libnfs14
        man-db manpages manpages-dev groff-base
        build-essential dkms dpkg-dev fakeroot libfakeroot
        gcc g++ cpp gcc-16 g++-16 cpp-16
        gcc-riscv64-linux-gnu g++-riscv64-linux-gnu cpp-riscv64-linux-gnu
        gcc-16-riscv64-linux-gnu g++-16-riscv64-linux-gnu cpp-16-riscv64-linux-gnu
        binutils binutils-common binutils-riscv64-linux-gnu libbinutils
        libgcc-16-dev libstdc++-16-dev libc6-dev linux-libc-dev linux-headers-6.12.5-starfive
        libasan8 libtsan2 liblsan0 libubsan1 gettext gettext-base
        libicu71 libicu76 libperl5.36 perl-modules-5.36 libapt-pkg6.0 gcc-12-base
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
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 purge -y --auto-remove "${to_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 autoremove --purge -y >/dev/null 2>&1 || true
        local -a rc_pkgs=()
        mapfile -t rc_pkgs < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files" {print $2}')
        if (( ${#rc_pkgs[@]} > 0 )); then
            dpkg --purge "${rc_pkgs[@]}" >/dev/null 2>&1 || true
        fi
        apt-get clean >/dev/null 2>&1 || true
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /var/cache/man/* 2>/dev/null || true
        log_ok "Race-car purged ${#to_purge[@]} non-Ganesha/bloat/toolchain packages + orphan dependencies"
    else
        log_skip "Race-car package footprint already converged (0 bloat packages installed)"
    fi

    # Strip docs, manpages, non-EN locales & stale ISP/RVDK bundles
    local stripped="false"
    local stale_path
    for stale_path in /opt/ISP /opt/install_full.sh /etc/init.d/isp-ctrl /etc/init.d/rc.pvr /etc/init.d/vpudev /etc/init.d/S91bluetooth /var/lib/rvdk/bundles /etc/courier /var/lib/courier; do
        if [[ -e "$stale_path" ]]; then
            rm -rf "$stale_path"
            stripped="true"
        fi
    done
    if [[ -d /usr/share/man ]] && [[ -n "$(find /usr/share/man -mindepth 1 -print -quit 2>/dev/null || true)" ]]; then
        find /usr/share/man -mindepth 1 -delete 2>/dev/null || true
        stripped="true"
    fi
    if [[ -d /usr/share/info ]] && [[ -n "$(find /usr/share/info -mindepth 1 -print -quit 2>/dev/null || true)" ]]; then
        find /usr/share/info -mindepth 1 -delete 2>/dev/null || true
        stripped="true"
    fi
    if [[ -d /usr/share/doc ]] && [[ -n "$(find /usr/share/doc -type f ! -name 'copyright' -print -quit 2>/dev/null || true)" ]]; then
        find /usr/share/doc -type f ! -name 'copyright' -delete 2>/dev/null || true
        find /usr/share/doc -mindepth 1 -type d -empty -delete 2>/dev/null || true
        stripped="true"
    fi
    if [[ -d /usr/share/locale ]] && [[ -n "$(find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -print -quit 2>/dev/null || true)" ]]; then
        find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
        stripped="true"
    fi
    if [[ "$stripped" == "true" ]]; then
        log_ok "Trimmed docs, manpages, non-EN locales & stale ISP/RVDK artifacts"
    else
        log_skip "Race-car filesystem docs, locales & stale artifacts already trimmed"
    fi

    # Mask non-Ganesha background services, sockets & timers (strictly preserves LVM2, NM, SSH, ttyS0 & Ganesha!)
    local -a strip_units=(
        isp-ctrl.service exim4.service docker.service docker.socket containerd.service docker-registry.service
        apparmor.service expand-disk.service networking.service systemd-pstore.service getty@tty1.service
        cron.service systemd-rfkill.socket uuidd.socket
        xfs_healer@.service xfs_healer_start.service
        xfs_scrub_all.timer exim4-base.timer dpkg-db-backup.timer fstrim.timer logrotate.timer
        man-db.timer e2scrub_all.timer apt-daily.timer apt-daily-upgrade.timer
    )
    local stripped_u="false" u ust uact
    for u in "${strip_units[@]}"; do
        ust="$(systemctl is-enabled "$u" 2>/dev/null || true)"
        uact="false"
        systemctl is-active --quiet "$u" 2>/dev/null && uact="true"
        if [[ "$uact" == "true" ]] || [[ -n "$ust" && "$ust" != "masked" && "$ust" != "masked-runtime" && "$ust" != "not-found" ]]; then
            if [[ "$u" == "isp-ctrl.service" ]]; then
                systemctl kill --signal=SIGKILL isp-ctrl.service 2>/dev/null || true
                update-rc.d isp-ctrl disable >/dev/null 2>&1 || true
                rm -f /etc/rc*.d/S*isp-ctrl 2>/dev/null || true
            elif [[ "$u" == "expand-disk.service" ]]; then
                systemctl disable --now expand-disk.service >/dev/null 2>&1 || true
                rm -f /etc/systemd/system/expand-disk.service /etc/expand-disk 2>/dev/null || true
            fi
            systemctl disable --now "$u" >/dev/null 2>&1 || true
            systemctl mask "$u" >/dev/null 2>&1 || true
            stripped_u="true"
        fi
    done
    if [[ "$stripped_u" == "true" ]]; then
        systemctl daemon-reload >/dev/null 2>&1 || true
        log_ok "Disabled & masked non-Ganesha services, sockets, and timers (race-car profile)"
    else
        log_skip "Non-Ganesha background services, sockets, and timers already masked"
    fi

    mkdir -p /var/lib/brakerrak
    if [[ ! -f "$TRIM_STAMP" ]] || ! grep -q '^EDITION=brakerbox-vf2-ganesha$' "$TRIM_STAMP" 2>/dev/null; then
        printf 'EDITION=brakerbox-vf2-ganesha\nCONVERGED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | brak_atomic_write "$TRIM_STAMP" 0644
        log_ok "Recorded race-car trim stamp (${TRIM_STAMP})"
    else
        log_skip "Race-car trim stamp already present (${TRIM_STAMP})"
    fi
}

_apply_racecar_trim

# ------------------------------------------------------------------------------
# 6. Boot-persistent 3-way PLIC IRQ isolation, Pure-NFS starfive-dwmac NIC,
#    NVMe APST=0/queues, Btrfs lzo remount & 1.5 GHz governor
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-VF2:Ganesha Boot-Persistent IRQ, Pure-NFS NIC, NVMe, Btrfs lzo & CPU Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive U74 harts to 1.5 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Disable NVMe APST & lock Power State 0 (prevents JH7110 PLDA PCIe1 lost-MSI stalls)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
[[ -w /sys/module/nvme_core/parameters/io_timeout ]] && echo 5 > /sys/module/nvme_core/parameters/io_timeout 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 3. Enforce SD root endurance, Btrfs compress=lzo vault & dual-media block queues (read_ahead_kb LAST for Linux 6.12+)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    mount -o remount,compress=lzo,noatime /mnt/nfs_vault 2>/dev/null || true
fi
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]] && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]] && echo 1 > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/io_timeout" ]] && echo 3000 > "${nv}/queue/io_timeout" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]] && echo 0 > "${nv}/queue/add_random" 2>/dev/null || true
    # Must be written LAST on Linux 6.12+: queue/add_random resets read_ahead_kb to 128
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 512 > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 2 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    # Must be written LAST on Linux 6.12+: queue/add_random resets read_ahead_kb to 128
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 512 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. 3-Way SiFive PLIC IRQ Isolation (Pure NFS-Ganesha):
#    CPU 0 = NVMe PCIe1 MSI-X exclusive | CPU 1 = Zero-IRQ Ganesha Compute
#    CPU 2 = dw-mci SD + 17030000.power-controller + ttyS0 | CPU 3 = eth0 GbE
while IFS= read -r aux_irq; do
    [[ -n "$aux_irq" && -w "/proc/irq/${aux_irq}/smp_affinity_list" ]] || continue
    echo 2 > "/proc/irq/${aux_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /dw-mci|power-controller|ttyS0/ {gsub(/:/,"",$1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in eth0 end0; do
            if [[ -d "/sys/class/net/${cand}" ]]; then
                NIC="$cand"
                break
            fi
        done
    fi
    if [[ -n "$NIC" && -r "/sys/class/net/${NIC}/operstate" ]] && [[ "$(cat "/sys/class/net/${NIC}/operstate" 2>/dev/null || true)" == "up" ]]; then
        break
    fi
    sleep 1
done
[[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]] || exit 0

while IFS= read -r nic_irq; do
    [[ -n "$nic_irq" && -w "/proc/irq/${nic_irq}/smp_affinity_list" ]] || continue
    echo 3 > "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)

# 5. starfive-dwmac 1024/1024 rings, Pure-NFS Pareto coalescing (50us RX [hw 49] / 250us TX / 16 frames) & RPS/XPS=0
if command -v ethtool >/dev/null 2>&1; then
    ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 50 tx-usecs 250 tx-frames 16 2>/dev/null || true
fi
ip link set dev "$NIC" txqueuelen 1000 2>/dev/null || true
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && echo 0 > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && echo 0 > "$rfc" 2>/dev/null || true
done
for xps in /sys/class/net/"$NIC"/queues/tx-*/xps_cpus; do
    [[ -w "$xps" ]] && echo 0 > "$xps" 2>/dev/null || true
done

# 6. Re-apply Ganesha sysctls last (ensures nr_hugepages=0, 128M/384M VM, 2 MiB TCP & netdev_budget=1200 win)
[[ -f /etc/sysctl.d/96-brakerbox-vf2-ganesha.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-vf2-ganesha.conf >/dev/null 2>&1 || true
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BrakerBox-VF2:Ganesha 3-Way PLIC IRQ Isolation, NVMe APST, Btrfs LZO & Pure-NFS NIC Tuning
After=local-fs.target network-online.target systemd-udevd.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-vf2-ganesha-tune.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target'

TUNE_DIRTY="false"
if ! printf '%s\n' "$WANT_TUNE_SH" | cmp -s - "$TUNE_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_SH" | brak_atomic_write "$TUNE_SCRIPT" 0755
    TUNE_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_TUNE_UNIT" | cmp -s - "$TUNE_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_UNIT" | brak_atomic_write "$TUNE_SERVICE" 0644
    TUNE_DIRTY="true"
fi
if [[ "$TUNE_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-vf2-ganesha-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-vf2-ganesha-tune.service >/dev/null
    systemctl restart brakerbox-vf2-ganesha-tune.service
    log_ok "Converged 3-way PLIC IRQ isolation, NVMe APST/queues, Btrfs lzo & Pure-NFS NIC service (brakerbox-vf2-ganesha-tune.service)"
else
    log_skip "3-way PLIC IRQ isolation, NVMe APST/queues, Btrfs lzo & Pure-NFS NIC service already converged"
fi

log_ok "BrakerBox-VF2:Ganesha Race-Car Edition DeepTune converged."
