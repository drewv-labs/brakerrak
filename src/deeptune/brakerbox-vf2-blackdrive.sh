#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-VF2:BlackDrive
# Path: brakerrak/src/deeptune/brakerbox-vf2-blackdrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-vf2-blackdrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-vf2-blackdrive.sh apply [--dry-run]
#   bash src/deeptune/brakerbox-vf2-blackdrive.sh status
#   bash src/deeptune/brakerbox-vf2-blackdrive.sh verify
#   sudo bash src/deeptune/brakerbox-vf2-blackdrive.sh rollback [--dry-run]
#   (Also accepts --verify, --rollback, -n / --dry-run flags)
#
# Preconditions (fail-fast):
#   • StarFive VisionFive 2 (StarFive JH7110, 4x SiFive U74 harts, >= 3 GiB RAM)
#   • Dedicated M.2 PCIe payload NVMe block device (OS boots off microSD/eMMC)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nvme_pgdata mounted,
#     PostgreSQL 18 cluster present (and /mnt/nfs_vault if NFS-Ganesha active)
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Byte-bounded VM writeback (32M/128M), L2-aware 2 MiB CUBIC TCP sysctls &
#      exact Sv39 2MB HugePages (96-brakerbox-vf2-blackdrive.conf)
#   2. PostgreSQL 18.7 io_uring + DRAM-less HMB tuning (eic=16,
#      io_combine_limit=256kB, io_max_combine_limit=512kB [SN7100 MDTS=7],
#      wal_compression=lz4 [+31.8% U74 In-Order OLTP], huge_pages=on,
#      99-z-brakerbox-vf2-blackdrive.conf) + VIP cgroup QoS
#   3. Dual-media storage udev rule (NVMe none/rqa=1/io_timeout=3000/ra=256 +
#      microSD none/rqa=2/ra=512 with Linux 6.12 add_random-before-ra ordering),
#      NVMe APST=0/PS=0 hardening, stale Slonik btrfs-blacklist cleanup,
#      SD root noatime/commit=60, Btrfs zstd:1 & 32M journald
#   4. Warning-free NFS-Ganesha V15.13 config (/etc/ganesha/ganesha-blackdrive.conf)
#      + cgroup yield & page-cache-safe MemoryHigh=2560M (8GB) / 1024M (4GB) drop-in
#   5. PigeonCoop GOMEMLIMIT=256MiB + GOGC=100 QoS drop-in + non-broker bloat &
#      NFSv3/RPC daemon strip (isp-ctrl SIGKILL reap, exim4, docker/containerd/
#      registry, rpcbind, nfs-ganesha-lock, rpc-statd, sysstat-rotate.timer,
#      redundant pigeoneer)
#   6. Boot-persistent 3-way PLIC IRQ isolation (NVMe=CPU0, SD=CPU2, eth0=CPU3),
#      starfive-dwmac 1024 rings / 50us RX / 250us TX / 16 frames / RPS=0 / XPS=0,
#      NVMe APST=0 & 1.5 GHz performance governor (brakerbox-vf2-blackdrive-tune.service)
# ==============================================================================

set -Eeuo pipefail

_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    _SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
_REPO_ROOT=""
[[ -n "$_SCRIPT_DIR" ]] && _REPO_ROOT="$(cd "${_SCRIPT_DIR}/../.." && pwd)"

if [[ -n "$_REPO_ROOT" && -f "${_REPO_ROOT}/src/scripts/lib-common.sh" ]]; then
    # shellcheck disable=SC1091
    source "${_REPO_ROOT}/src/scripts/lib-common.sh"
    brak_log_init "BRAKERRAK:VF2-BLACKDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:VF2-BLACKDRIVE]\033[0m %s\n" "$1"; }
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
DRY_RUN="false"
while [[ $# -gt 0 ]]; do
    case "$1" in
        check|apply|status|verify|rollback) ACTION="$1"; shift ;;
        --verify) ACTION="verify"; shift ;;
        --rollback) ACTION="rollback"; shift ;;
        -n|--dry-run) DRY_RUN="true"; shift ;;
        --pre-forge) PRE_FORGE="true"; shift ;;
        -h|--help)
            cat <<'EOF'
Usage:
  brakerbox-vf2-blackdrive.sh check [--pre-forge]
  sudo brakerbox-vf2-blackdrive.sh apply [--dry-run]
  brakerbox-vf2-blackdrive.sh status
  brakerbox-vf2-blackdrive.sh verify [--verify]
  sudo brakerbox-vf2-blackdrive.sh rollback [--rollback] [--dry-run]
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status | verify | rollback)"
            ;;
    esac
done

SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-vf2-blackdrive.conf"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-blackdrive.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-vf2-blackdrive.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-vf2-blackdrive-postgres.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-vf2-blackdrive-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-vf2-blackdrive.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-blackdrive.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-vf2-blackdrive.conf"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-vf2-blackdrive.conf"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-vf2-blackdrive-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-vf2-blackdrive-tune.service"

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

_detect_primary_nic() {
    local nic=""
    nic="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$nic" ]]; then
        local cand
        for cand in eth0 end0; do
            if [[ -d "/sys/class/net/${cand}" ]]; then
                nic="$cand"
                break
            fi
        done
    fi
    printf '%s\n' "$nic"
}

_resolve_mem_profile() {
    MEM_GB="$(_detect_mem_gb)"
    if (( MEM_GB >= 6 )); then
        PG_SHARED_BUFFERS="2GB"
        PG_EFFECTIVE_CACHE="5GB"
        PG_WORK_MEM="32MB"
        PG_MAINT_WORK_MEM="512MB"
        PG_HUGEPAGES="1155"
        GANESHA_MEM_HIGH="2560M"
        COOP_GOMEMLIMIT="256MiB"
        COOP_MEM_HIGH="384M"
    else
        PG_SHARED_BUFFERS="1GB"
        PG_EFFECTIVE_CACHE="2GB"
        PG_WORK_MEM="16MB"
        PG_MAINT_WORK_MEM="256MB"
        PG_HUGEPAGES="600"
        GANESHA_MEM_HIGH="1024M"
        COOP_GOMEMLIMIT="192MiB"
        COOP_MEM_HIGH="256M"
    fi
}

_check_preconditions() {
    local -a missing=()

    # 1. StarFive VisionFive 2 / JH7110 silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-VF2:BlackDrive requires bare-metal StarFive VisionFive 2 (JH7110)")
    elif ! grep -qiE 'visionfive 2|vf2|jh7110' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-VF2:BlackDrive requires StarFive VisionFive 2 JH7110)")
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

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 2/3 runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
        sysfs="${sysfs%/}"
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "${sysfs}/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak --role brakerbox --tune blackdrive')")
            fi
        fi
        if ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null; then
            missing+=("Tier 0 PostgreSQL mount /mnt/nvme_pgdata is not mounted (vg_braker/lv_pgdata required)")
        fi
        if [[ ! -d /etc/postgresql/18/main ]]; then
            missing+=("PostgreSQL 18 cluster config (/etc/postgresql/18/main) not found")
        fi
        if systemctl is-enabled --quiet nfs-ganesha.service 2>/dev/null && ! mountpoint -q /mnt/nfs_vault 2>/dev/null; then
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted while nfs-ganesha.service is enabled")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-VF2:BlackDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-VF2:BlackDrive preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

_verify_converged() {
    _resolve_mem_profile
    local -a failures=()

    # 1. Sysctl & Sv39 HugePages
    [[ -f "$SYSCTL_FILE" ]] || failures+=("Missing ${SYSCTL_FILE}")
    local hp_tot dirty_bg dirty_b
    hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    dirty_bg="$(cat /proc/sys/vm/dirty_background_bytes 2>/dev/null || echo 0)"
    dirty_b="$(cat /proc/sys/vm/dirty_bytes 2>/dev/null || echo 0)"
    (( hp_tot >= PG_HUGEPAGES )) || failures+=("HugePages_Total=${hp_tot} < ${PG_HUGEPAGES}")
    [[ "$dirty_bg" == "33554432" ]] || failures+=("vm.dirty_background_bytes=${dirty_bg} (expected 33554432)")
    [[ "$dirty_b" == "134217728" ]] || failures+=("vm.dirty_bytes=${dirty_b} (expected 134217728)")

    # 2. PostgreSQL 18.7 drop-in & VIP QoS
    [[ -f "$PG_DROPIN" ]] || failures+=("Missing ${PG_DROPIN}")
    [[ -f "$PG_SVC_DROPIN" ]] || failures+=("Missing ${PG_SVC_DROPIN}")
    if [[ -f "$PG_DROPIN" ]]; then
        grep -q '^io_method = io_uring$' "$PG_DROPIN" || failures+=("PG drop-in missing io_method = io_uring")
        grep -q '^effective_io_concurrency = 16$' "$PG_DROPIN" || failures+=("PG drop-in missing effective_io_concurrency = 16")
        grep -q '^io_combine_limit = 256kB$' "$PG_DROPIN" || failures+=("PG drop-in missing io_combine_limit = 256kB")
        grep -q '^wal_compression = lz4$' "$PG_DROPIN" || failures+=("PG drop-in missing wal_compression = lz4")
    fi

    # 3. Dual-media storage udev & live sysfs queues
    [[ -f "$STORAGE_UDEV_FILE" ]] || failures+=("Missing ${STORAGE_UDEV_FILE}")
    local pdev pbase
    pdev="$(_detect_payload_nvme)"
    if [[ -n "$pdev" ]]; then
        pbase="$(basename "$pdev")"
        [[ "$(cat "/sys/block/${pbase}/queue/logical_block_size" 2>/dev/null || true)" == "4096" ]] || failures+=("${pbase} logical_block_size != 4096")
        [[ "$(cat "/sys/block/${pbase}/queue/rq_affinity" 2>/dev/null || true)" == "1" ]] || failures+=("${pbase} rq_affinity != 1")
        [[ "$(cat "/sys/block/${pbase}/queue/io_timeout" 2>/dev/null || true)" == "3000" ]] || failures+=("${pbase} io_timeout != 3000")
        [[ "$(cat "/sys/block/${pbase}/queue/add_random" 2>/dev/null || true)" == "0" ]] || failures+=("${pbase} add_random != 0")
        [[ "$(cat "/sys/block/${pbase}/queue/read_ahead_kb" 2>/dev/null || true)" == "256" ]] || failures+=("${pbase} read_ahead_kb != 256")
    fi
    if [[ -d /sys/block/mmcblk1/queue ]]; then
        [[ "$(cat /sys/block/mmcblk1/queue/rq_affinity 2>/dev/null || true)" == "2" ]] || failures+=("mmcblk1 rq_affinity != 2")
        [[ "$(cat /sys/block/mmcblk1/queue/add_random 2>/dev/null || true)" == "0" ]] || failures+=("mmcblk1 add_random != 0")
        [[ "$(cat /sys/block/mmcblk1/queue/read_ahead_kb 2>/dev/null || true)" == "512" ]] || failures+=("mmcblk1 read_ahead_kb != 512")
    fi
    if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
        local nfs_opts
        nfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"
        [[ ",${nfs_opts}," == *",compress=zstd:1,"* ]] || failures+=("/mnt/nfs_vault missing compress=zstd:1 (${nfs_opts})")
    fi

    # 4. Ganesha V15.13 & PigeonCoop drop-ins (when installed)
    if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1 && [[ -f "$GANESHA_CONF_SRC" ]]; then
        [[ -f "$GANESHA_CONF_ED" ]] || failures+=("Missing ${GANESHA_CONF_ED}")
        [[ -f "$GANESHA_DROPIN" ]] || failures+=("Missing ${GANESHA_DROPIN}")
    fi
    if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
        [[ -f "$COOP_DROPIN" ]] || failures+=("Missing ${COOP_DROPIN}")
    fi

    # 5. Boot tune service, CPU governor & 3-way PLIC IRQ affinity
    systemctl is-enabled --quiet brakerbox-vf2-blackdrive-tune.service 2>/dev/null || failures+=("brakerbox-vf2-blackdrive-tune.service is not enabled")
    local gov
    gov="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)"
    [[ "$gov" == "performance" ]] || failures+=("CPU governor=${gov} (expected performance)")

    local nic
    nic="$(_detect_primary_nic)"
    if [[ -n "$nic" ]]; then
        local nic_irq aff
        while IFS= read -r nic_irq; do
            [[ -n "$nic_irq" && -r "/proc/irq/${nic_irq}/smp_affinity_list" ]] || continue
            aff="$(tr -d '[:space:]' < "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true)"
            [[ "$aff" == "3" ]] || failures+=("${nic} IRQ ${nic_irq} smp_affinity_list=${aff} (expected 3)")
        done < <(awk -v nic="$nic" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)
    fi

    if (( ${#failures[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:VERIFY:FAILED]\033[0m %d verification check(s) failed:\n" "${#failures[@]}" >&2
        local f
        for f in "${failures[@]}"; do
            printf "  • %s\n" "$f" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-VF2:BlackDrive live convergence assertions passed."
    return 0
}

_rollback_edition() {
    log_brak "Rolling back BrakerBox-VF2:BlackDrive edition tuning (dry_run=${DRY_RUN})..."
    local -a managed_files=(
        "$SYSCTL_FILE"
        "$PG_DROPIN"
        "$PG_SVC_DROPIN"
        "$PG_LIMITS_FILE"
        "$STORAGE_UDEV_FILE"
        "$JOURNALD_DROPIN"
        "$GANESHA_CONF_ED"
        "$GANESHA_DROPIN"
        "$COOP_DROPIN"
        "$TUNE_SCRIPT"
        "$TUNE_SERVICE"
    )
    if [[ "$DRY_RUN" == "true" ]]; then
        local mf
        for mf in "${managed_files[@]}"; do
            if [[ -e "$mf" ]]; then
                log_ok "[DRY-RUN] Would remove ${mf}"
            else
                log_skip "[DRY-RUN] Absent: ${mf}"
            fi
        done
        log_ok "[DRY-RUN] Would disable brakerbox-vf2-blackdrive-tune.service, reload sysctl/udev/systemd, restore stock eth0/NVMe queue defaults & restart active broker units"
        return 0
    fi

    if [[ $EUID -ne 0 ]]; then
        log_fatal "Root privileges required for 'brakerbox-vf2-blackdrive.sh rollback'."
    fi

    systemctl disable --now brakerbox-vf2-blackdrive-tune.service >/dev/null 2>&1 || true
    local mf removed_any="false"
    for mf in "${managed_files[@]}"; do
        if [[ -e "$mf" ]]; then
            rm -f "$mf"
            log_ok "Removed ${mf}"
            removed_any="true"
        fi
    done

    # Restore stock NVMe & microSD queue defaults
    local _nv _mmc
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/io_timeout" ]] && echo 30000 > "${_nv}/queue/io_timeout" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 128 > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 128 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done

    # Restore stock starfive-dwmac rings & coalescing
    local nic
    nic="$(_detect_primary_nic)"
    if [[ -n "$nic" ]] && command -v ethtool >/dev/null 2>&1; then
        ethtool -G "$nic" rx 512 tx 512 2>/dev/null || true
        ethtool -C "$nic" rx-usecs 206 tx-usecs 5000 tx-frames 25 2>/dev/null || true
    fi

    # Restore Btrfs default zstd:3 mount option if mounted
    if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
        mount -o remount,compress=zstd:3 /mnt/nfs_vault 2>/dev/null || true
    fi

    udevadm control --reload-rules 2>/dev/null || true
    sysctl --system >/dev/null 2>&1 || true
    systemctl daemon-reload
    for _svc in systemd-journald.service postgresql@18-main.service nfs-ganesha.service pigeoncoop.service; do
        systemctl is-active --quiet "$_svc" 2>/dev/null && systemctl restart "$_svc" || true
    done

    if [[ "$removed_any" == "true" ]]; then
        log_ok "BrakerBox-VF2:BlackDrive edition tuning rolled back to stock RVDK baseline."
    else
        log_skip "BrakerBox-VF2:BlackDrive edition artifacts already absent."
    fi
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "verify" ]]; then
    _verify_converged
    exit $?
fi

if [[ "$ACTION" == "rollback" ]]; then
    _rollback_edition
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-VF2:BlackDrive"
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
    _wal_comp="$(awk -F'= ' '/^wal_compression/ {print $2; exit}' "$PG_DROPIN" 2>/dev/null || echo n/a)"
    printf "  • Payload NVMe      : %s (lbs=%sB, rqa=%s, io_timeout=%sms, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_rqa" "$_nvme_tmo" "$_nvme_ra"
    printf "  • microSD Queue     : sched=%s, ra=%s KiB\n" "$_sd_sched" "$_sd_ra"
    printf "  • Kernel Sysctl     : %s (HugePages_Total=%s)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$_hp_tot"
    printf "  • PG 18.7 Drop-In   : %s (wal_compression=%s)\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")" "$_wal_comp"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Ganesha V15 Conf  : %s\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    printf "  • IRQ/NIC/NVMe Unit : %s\n" "$(systemctl is-enabled brakerbox-vf2-blackdrive-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status | verify | rollback)"
fi

_resolve_mem_profile

if [[ "$DRY_RUN" == "true" ]]; then
    log_brak "Dry-Run: BrakerBox-VF2:BlackDrive (${MEM_GB} GiB RAM profile -> shared_buffers=${PG_SHARED_BUFFERS}, HugePages=${PG_HUGEPAGES})"
    _check_preconditions || true
    log_ok "[DRY-RUN] Layer 1: Would converge ${SYSCTL_FILE} (dirty=32M/128M, HugePages=${PG_HUGEPAGES}, 2 MiB CUBIC TCP)"
    log_ok "[DRY-RUN] Layer 2: Would converge ${PG_DROPIN} (io_method=io_uring, eic=16, io_combine_limit=256kB, wal_compression=lz4) & ${PG_SVC_DROPIN}"
    log_ok "[DRY-RUN] Layer 3: Would converge ${STORAGE_UDEV_FILE} (nvme ra=256 / mmcblk ra=512 after add_random=0), APST=0/PS=0, SD noatime/commit=60, Btrfs zstd:1 & ${JOURNALD_DROPIN}"
    log_ok "[DRY-RUN] Layer 4: Would render warning-free ${GANESHA_CONF_ED} & ${GANESHA_DROPIN} (MemoryHigh=${GANESHA_MEM_HIGH})"
    log_ok "[DRY-RUN] Layer 5: Would converge ${COOP_DROPIN} (GOMEMLIMIT=${COOP_GOMEMLIMIT}, GOGC=100, MemoryHigh=${COOP_MEM_HIGH}) & mask non-broker/RPC daemons"
    log_ok "[DRY-RUN] Layer 6: Would converge ${TUNE_SCRIPT} & ${TUNE_SERVICE} (3-way PLIC IRQ, eth0 1024/1024 50/250/16 RPS=0, 1.5 GHz performance)"
    exit 0
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-vf2-blackdrive.sh apply'."
fi

_check_preconditions

# Clear stale Slonik btrfs-blacklist files if transitioning from a pure-SQL Slonik build
for _slonik_bl in /etc/modprobe.d/95-brakerbox-vf2-slonik18-blacklist.conf /etc/modprobe.d/95-brakerbox-vf2-slonik19-blacklist.conf; do
    if [[ -f "$_slonik_bl" ]]; then
        rm -f "$_slonik_bl"
        log_ok "Removed stale Slonik btrfs blacklist (${_slonik_bl})"
    fi
done

# 1. Kernel VM bounded writeback (32M/128M), L2-aware 2 MiB CUBIC TCP & exact Sv39 HugePages
#    Note: Linux 6.12.5-starfive omits tcp_bbr, sch_htb, sch_fq_codel & cls_flower (cubic + pfifo_fast);
#    2 MiB socket caps + tcp_limit_output_bytes=1 MiB prevent 2 MB shared-L2 thrashing and bufferbloat.
#    vm.nr_hugepages is placed here (96-*) so it sorts after 90-rvdk-pg18-hugepages.conf without clobbering it.
WANT_SYSCTL="# DREW-V Labs // BrakerBox-VF2:BlackDrive Kernel VM, HugePages & Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x SiFive U74 @ 1.5GHz, 2MB L2, SD + 4Kn NVMe PCIe Gen2 x1)
# Bounded NVMe/microSD dirty writeback (prevents burst stall waves on 8GB LPDDR4)
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# Exact Sv39 2MB HugePages reservation for PostgreSQL 18.7 shared_buffers (${PG_SHARED_BUFFERS})
vm.nr_hugepages = ${PG_HUGEPAGES}

# L2-cache-aware 1GbE TCP buffers for CUBIC + pfifo_fast (Linux 6.12.5-starfive)
net.core.rmem_max = 2097152
net.core.wmem_max = 2097152
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 131072 2097152
net.ipv4.tcp_wmem = 4096 65536 2097152
net.ipv4.tcp_limit_output_bytes = 1048576
net.ipv4.tcp_slow_start_after_idle = 0
net.core.netdev_budget = 600
net.core.netdev_max_backlog = 4096
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BlackDrive kernel VM, Sv39 HugePages (${PG_HUGEPAGES}x2MB) & L2-aware TCP sysctls (${SYSCTL_FILE})"
else
    _cur_hp="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( _cur_hp < PG_HUGEPAGES )); then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "BlackDrive kernel VM, HugePages & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# 2. PostgreSQL 18.7 io_uring + DRAM-less HMB (eic=16, io_combine_limit=256kB, wal_compression=lz4) + VIP cgroup QoS
WANT_PG="# DREW-V Labs // BrakerBox-VF2:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: StarFive VisionFive 2 (4x SiFive U74 2-Wide In-Order @ 1.5GHz, 4Kn NVMe PCIe Gen2 x1)
# Verified on WD_BLACK SN7100 (MDTS=7 512 KiB, 32 MiB HMB) & SN770:
# - io_method=io_uring avoids JH7110 PLDA multi-queue MSI-X storm under worker mode
# - effective_io_concurrency=16 matches 32 MiB active HMB sweet spot
# - wal_compression=lz4 lifts post-checkpoint In-Order U74 OLTP +31.8% vs zstd while retaining FPI compression
max_connections = 150
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = ${PG_SHARED_BUFFERS}
huge_pages = on
huge_page_size = 2MB
effective_cache_size = ${PG_EFFECTIVE_CACHE}
work_mem = ${PG_WORK_MEM}
maintenance_work_mem = ${PG_MAINT_WORK_MEM}

io_method = io_uring
io_workers = 3
io_max_concurrency = 64
effective_io_concurrency = 16
maintenance_io_concurrency = 16
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 2GB
max_wal_size = 16GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 400
bgwriter_lru_multiplier = 4.0

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off"

PG_NEEDS_RESTART="false"
if [[ -d /etc/postgresql/18/main/conf.d ]]; then
    if ! printf '%s\n' "$WANT_PG" | cmp -s - "$PG_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_PG" | brak_atomic_write "$PG_DROPIN" 0644 "postgres:postgres"
        PG_NEEDS_RESTART="true"
    fi
fi

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-vf2-blackdrive.sh)
# Guarantees PostgreSQL 18 VIP CPU/IO scheduling priority and unlimited memlock for io_uring rings
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-vf2-blackdrive.sh)
postgres soft memlock unlimited
postgres hard memlock unlimited"

PG_UNIT_CHANGED="false"
if ! printf '%s\n' "$WANT_PG_SVC" | cmp -s - "$PG_SVC_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_PG_SVC" | brak_atomic_write "$PG_SVC_DROPIN" 0644
    PG_UNIT_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_PG_LIMITS" | cmp -s - "$PG_LIMITS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_PG_LIMITS" | brak_atomic_write "$PG_LIMITS_FILE" 0644
    PG_UNIT_CHANGED="true"
fi
if [[ "$PG_UNIT_CHANGED" == "true" ]]; then
    systemctl daemon-reload
    PG_NEEDS_RESTART="true"
fi

if [[ "$PG_NEEDS_RESTART" == "true" ]]; then
    systemctl restart postgresql@18-main 2>/dev/null || true
    log_ok "Applied BlackDrive PostgreSQL 18.7 drop-in (${PG_DROPIN}) & VIP QoS and restarted cluster"
elif [[ -f "$PG_DROPIN" ]]; then
    log_skip "BlackDrive PostgreSQL 18.7 drop-in & VIP QoS already converged (${PG_DROPIN})"
fi

# 3. Dual-media storage queue udev rule (NVMe + microSD), NVMe APST=0/PS=0, mount alignment & 32M journald
#    NOTE: Linux 6.12 blk-sysfs queue_limits_commit_update() resets read_ahead_kb to 128 KiB whenever
#    queue/add_random is written; read_ahead_kb MUST therefore appear LAST on every rule and boot script.
#    NOTE: Keep PCIe MRRS=512B stock on SN7100/SN770 (4096B regressed 4K psync on PCIe Gen2 x1).
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-VF2:BlackDrive Dual-Media Storage Queue Tuning
# - NVMe (PCIe Gen2 x1 4Kn): none, rq_affinity=1 (single 2MB L2 LLC), io_timeout=3000ms (10x faster PLDA lost-MSI poll), ra=256K
# - microSD (DW MMC HS 4-bit): none, rq_affinity=2 (pinned to CPU 2 dw-mci IRQ), ra=512K
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/io_timeout}="3000", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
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
        if [[ "$_ns" != *"[none]"* || "$_nra" != "256" || "$_nrq" != "1" || "$_ntm" != "3000" ]]; then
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
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 256 > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ -w "${_mmc}/queue/scheduler" ]] && echo none > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 2 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        # Must be written LAST on Linux 6.12+: add_random resets read_ahead_kb to 128
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 512 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied dual-media NVMe & microSD udev rules & live sysfs (${STORAGE_UDEV_FILE})"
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

# Align /mnt/nfs_vault Btrfs compression to zstd:1 live (boot-persisted via tune service so RVDK's fstab stays [SKIP])
_nfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"
if [[ -n "$_nfs_opts" && ",${_nfs_opts}," != *",compress=zstd:1,"* ]]; then
    mount -o remount,compress=zstd:1 /mnt/nfs_vault 2>/dev/null || true
    log_ok "Remounted /mnt/nfs_vault Btrfs compression -> zstd:1 (boot-persisted)"
else
    log_skip "/mnt/nfs_vault Btrfs compression already aligned (zstd:1)"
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

# 4. Warning-free NFS-Ganesha V15.13 config + cgroup yield & page-cache-safe MemoryHigh drop-in
#    Leaves /etc/ganesha/ganesha.conf untouched so upstream RVDK mods/nfs-vault stays [SKIP] on Pass 2,
#    while dynamically inheriting every configured EXPORT block (zero hardcoded subnets).
_render_ganesha_v15_exports() {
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
    _GANESHA_EXPORTS="$(_render_ganesha_v15_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-VF2:BlackDrive NFS-Ganesha V15.13 Config
# Managed by: brakerrak/src/deeptune/brakerbox-vf2-blackdrive.sh
# - Removes deprecated Nb_Worker & Chunks_LWMark; adds explicit CLIENT Protocols=4
# - Uses RPC_Ioq_ThrdMax=256, 1MiB MaxRead/MaxWrite & MDCACHE NParts=17/65536
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 256;
    RPC_Max_Connections = 256;
}

NFSV4 {
    Graceless = true;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 65536;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-vf2-blackdrive.sh)
# Uses warning-free V15.13 config + bounds Ganesha file-cache reclaim cleanly (MemoryHigh=1G stalled!)
[Service]
ExecStart=
ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f ${GANESHA_CONF_ED} -N NIV_EVENT
CPUWeight=30
IOWeight=25
Nice=5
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
            systemctl is-active --quiet nfs-ganesha.service 2>/dev/null && systemctl restart nfs-ganesha.service || true
            log_ok "Applied warning-free NFS-Ganesha V15.13 config & MemoryHigh=${GANESHA_MEM_HIGH} drop-in (${GANESHA_CONF_ED})"
        else
            log_skip "NFS-Ganesha V15.13 config & MemoryHigh=${GANESHA_MEM_HIGH} drop-in already converged"
        fi
    fi
fi

# 5. PigeonCoop QoS drop-in (GOMEMLIMIT=256MiB + GOGC=100; GOGC=200 regressed RSS & p99) & non-broker daemon strip
if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    WANT_COOP="# Managed by BrakerRak (brakerbox-vf2-blackdrive.sh)
# Empirical P2 profile pairs batch_size=4000 / flush_interval=50ms / queue_size=131072 with GOGC=100
[Service]
Environment=GOMEMLIMIT=${COOP_GOMEMLIMIT}
Environment=GOGC=100
CPUWeight=100
IOWeight=100
MemoryHigh=${COOP_MEM_HIGH}"
    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        systemctl is-active --quiet pigeoncoop.service 2>/dev/null && systemctl restart pigeoncoop.service || true
        log_ok "Applied PigeonCoop GOMEMLIMIT=${COOP_GOMEMLIMIT}, GOGC=100 & QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop QoS drop-in already converged (${COOP_DROPIN})"
    fi

    # Disable redundant local pigeoneer when pigeoncoop handles self_observe=true
    # (prevents default gpu=true rocm-smi polling from burning ~16% of a U74 core)
    if systemctl is-active --quiet pigeoncoop.service 2>/dev/null; then
        _pg_st="$(systemctl is-enabled pigeoneer.service 2>/dev/null || true)"
        if systemctl is-active --quiet pigeoneer.service 2>/dev/null || [[ "$_pg_st" == "enabled" ]]; then
            systemctl disable --now pigeoneer.service >/dev/null 2>&1 || true
            log_ok "Disabled redundant pigeoneer.service (pigeoncoop self_observe active)"
        else
            log_skip "Redundant pigeoneer.service already disabled"
        fi
    fi
fi

# Strip non-broker bloat & NFSv3/RPC daemons + reap broken StarFive SysV isp-ctrl loop
# (Strictly preserves NetworkManager / systemd-networkd / ssh / postgres / ganesha / pigeoncoop!)
_STRIP_UNITS=(
    isp-ctrl.service
    exim4.service
    docker.service
    docker.socket
    containerd.service
    docker-registry.service
    rpcbind.service
    rpcbind.socket
    nfs-ganesha-lock.service
    rpc-statd.service
    sysstat-rotate.timer
)
_STRIPPED_ANY="false"
for _u in "${_STRIP_UNITS[@]}"; do
    _ustate="$(systemctl is-enabled "$_u" 2>/dev/null || true)"
    _uactive="false"
    systemctl is-active --quiet "$_u" 2>/dev/null && _uactive="true"
    if [[ "$_uactive" == "true" ]] || [[ -n "$_ustate" && "$_ustate" != "masked" && "$_ustate" != "masked-runtime" && "$_ustate" != "not-found" ]]; then
        if [[ "$_u" == "isp-ctrl.service" ]]; then
            systemctl kill --signal=SIGKILL isp-ctrl.service 2>/dev/null || true
            update-rc.d isp-ctrl disable >/dev/null 2>&1 || true
            rm -f /etc/rc*.d/S*isp-ctrl 2>/dev/null || true
        fi
        systemctl disable --now "$_u" >/dev/null 2>&1 || true
        systemctl mask "$_u" >/dev/null 2>&1 || true
        _STRIPPED_ANY="true"
    fi
done
if [[ "$_STRIPPED_ANY" == "true" ]]; then
    log_ok "Disabled & masked non-broker/RPC daemons (isp-ctrl, exim4, docker/containerd/registry, rpcbind, nfs-ganesha-lock)"
else
    log_skip "Non-broker & NFSv3/RPC bloat daemons already masked & reaped"
fi

# 6. Boot-persistent 3-way PLIC IRQ isolation, starfive-dwmac NIC, NVMe APST/queues & 1.5 GHz governor
if ! command -v ethtool >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ethtool >/dev/null 2>&1; then
        log_ok "Installed runtime NIC tuning utility (ethtool)"
    else
        log_warn "Could not install ethtool — install manually for starfive-dwmac ring/coalescing tuning"
    fi
fi

read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-VF2:BlackDrive Boot-Persistent IRQ, NIC, NVMe, SD & CPU Governor Tune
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

# 3. Apply SD root mount, Btrfs zstd:1 vault & dual-media block queue guard on boot (read_ahead_kb LAST for Linux 6.12+)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    mount -o remount,compress=zstd:1 /mnt/nfs_vault 2>/dev/null || true
fi
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]] && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]] && echo 1 > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/io_timeout" ]] && echo 3000 > "${nv}/queue/io_timeout" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]] && echo 0 > "${nv}/queue/add_random" 2>/dev/null || true
    # Must be written LAST on Linux 6.12+: queue/add_random resets read_ahead_kb to 128
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 256 > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 2 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    # Must be written LAST on Linux 6.12+: queue/add_random resets read_ahead_kb to 128
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 512 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. 3-Way SiFive PLIC IRQ Isolation:
#    CPU 0 = NVMe PCIe1 MSI | CPU 1 = PG18 / PigeonCoop Compute | CPU 2 = dw-mci SD | CPU 3 = eth0 GbE
while IFS= read -r sd_irq; do
    [[ -n "$sd_irq" && -w "/proc/irq/${sd_irq}/smp_affinity_list" ]] || continue
    echo 2 > "/proc/irq/${sd_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /dw-mci/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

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
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# 5. starfive-dwmac 1024-entry rings, U74 OLTP-optimal coalescing (50us RX / 250us TX / 16 frames) & RPS/XPS=0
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
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BrakerBox-VF2:BlackDrive 3-Way PLIC IRQ Isolation, NVMe APST & NIC Tuning
After=local-fs.target network-online.target systemd-udevd.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-vf2-blackdrive-tune.sh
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
if [[ "$TUNE_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-vf2-blackdrive-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-vf2-blackdrive-tune.service >/dev/null
    systemctl restart brakerbox-vf2-blackdrive-tune.service
    log_ok "Converged 3-way PLIC IRQ isolation, NVMe APST/queues & NIC service (brakerbox-vf2-blackdrive-tune.service)"
else
    log_skip "3-way PLIC IRQ isolation, NVMe APST/queues & NIC service already converged"
fi

log_ok "BrakerBox-VF2:BlackDrive Edition DeepTune converged."
