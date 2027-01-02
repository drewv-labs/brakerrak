#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-Jupiter2:BlackDrive
# Path: brakerrak/src/deeptune/brakerbox-jupiter2-blackdrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-jupiter2-blackdrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-jupiter2-blackdrive.sh apply [--dry-run]
#   bash src/deeptune/brakerbox-jupiter2-blackdrive.sh status
#   bash src/deeptune/brakerbox-jupiter2-blackdrive.sh verify   (or --verify)
#   sudo bash src/deeptune/brakerbox-jupiter2-blackdrive.sh rollback (or --rollback)
#
# Dispatched automatically by:
#   sudo brakerrak --role brakerbox --tune blackdrive
#
# Preconditions (fail-fast):
#   • Milk-V Jupiter 2 / SpacemiT K3 Pico-ITX (16 harts: 8x X100 @ 2.15 GHz +
#     8x A100 @ 1.80 GHz; >= 14 GiB usable LPDDR5 RAM)
#   • Dedicated non-OS PCIe Gen3 x4 M.2 payload NVMe block device (OS boots off
#     onboard 128 GB 4Kn UFS /dev/sda)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nvme_pgdata mounted,
#     PostgreSQL 18 cluster present (and /mnt/nfs_vault when nfs-ganesha active)
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 oscillation):
#   1. Stale AI-edition scrub (re-enables LVM2 units & removes blaisebox A100
#      blacklist), IPv4-first /etc/gai.conf, kernel module autoload/blacklist,
#      GRUB headless drop-in (GRUB_TIMEOUT=1, transparent_hugepage=never), and
#      4 MiB L2-matched BBR+fq TCP + Sv39 2 MiB HugePages (5420 on 32GB / 2200
#      on 16GB) + byte-bounded 64M/256M VM sysctls
#   2. PostgreSQL 18.7 io_uring + 10GB shared_buffers (4GB on 16GB SKU) +
#      strict 2MB Sv39 HugePages + wal_compression=lz4 (+13.1% TPS vs zstd,
#      3.78x WAL reduction preserving DRAM-less pSLC headroom) +
#      io_combine_limit=512kB (leveraging K3 1024 KiB NVMe MDTS) + VIP QoS
#   3. Dual-media storage udev rule (Linux 6.18+ add_random-before-read_ahead_kb
#      ordering: NVMe none/rqa=2/ra=512 [+98.3% 4K QD32x4 IOPS on K3 dual-L2
#      8-queue MSI-X]; 4Kn UFS mq-deadline/rqa=2/ra=1024 [+77.8% mixed 4K]),
#      NVMe APST=0/PS0 (-76.3% idle-wake latency), UFS power/control=on &
#      noatime,nodiratime,commit=60, Btrfs zstd:1 remount & 64M journald cap
#   4. Zero-warning NFS-Ganesha V6.5 (/etc/ganesha/ganesha-blackdrive.conf:
#      Minor_Versions = 0, 1, 2; RPC_Ioq_ThrdMax = 128; NParts = 17; 1 MiB
#      EXPORT I/O) with direct ExecStart= drop-in (bypassing Ubuntu 26.04
#      /etc/default/nfs-ganesha OPTIONS= precedence while keeping stock files
#      intact) + MemoryHigh=4G yield + mask legacy rpcbind/nfs-ganesha-lock
#   5. PigeonCoop tuned batching (batch=4000, flush=50ms, queue=131072,
#      conns=32/6, gpu/npu=false; 24,000 ev/s 100.00% zero-drop, 28,249 ev/s
#      peak) + GOMEMLIMIT=512MiB QoS + redundant pigeoneer.service disable
#   6. Race-Car bloat & image trim (01-brakerbox-nodoc, pins K3 boot/firmware &
#      DataBroker pkgs, purges GCC/binutils/PG19/fio/iperf3/Ceph/docs/locales,
#      masks non-broker timers/services while strictly preserving LVM2 units)
#   7. Cycle-free boot-persistent runtime tune unit
#      (brakerbox-jupiter2-blackdrive-tune.service, DefaultDependencies=no
#      ordered strictly AFTER multi-user.target & RVDK K3 services): locks
#      performance clocks, THP=never, NVMe APST=0/PS0 & queues, UFS queues &
#      power/control=on, Btrfs zstd:1, Cluster-0 IRQ isolation (CPU1=end0,
#      CPU3=ufshcd, RPS=0005 on CPUs 0,2; Cluster-1 CPUs 4-7 clean), and safe
#      2x2-channel end0 tuning (1024/1024 rings, rx-usecs=16, EEE=off, mq+fq)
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
    brak_log_init "BRAKERRAK:JUPITER2-BLACKDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:JUPITER2-BLACKDRIVE]\033[0m %s\n" "$1"; }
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
        --rollback|--restore) ACTION="rollback"; shift ;;
        --pre-forge) PRE_FORGE="true"; shift ;;
        -n|--dry-run) DRY_RUN="true"; shift ;;
        -h|--help)
            cat <<'EOF'
Usage:
  brakerbox-jupiter2-blackdrive.sh check [--pre-forge]
  sudo brakerbox-jupiter2-blackdrive.sh apply [--dry-run]
  brakerbox-jupiter2-blackdrive.sh status
  brakerbox-jupiter2-blackdrive.sh verify   (or --verify)
  sudo brakerbox-jupiter2-blackdrive.sh rollback (or --rollback)
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status | verify | rollback)"
            ;;
    esac
done

GAI_CONF="/etc/gai.conf"
MODULES_LOAD_FILE="/etc/modules-load.d/96-brakerbox-jupiter2-blackdrive.conf"
BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-jupiter2-blackdrive-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-jupiter2-blackdrive.conf"
GRUB_DROPIN="/etc/default/grub.d/95-brakerbox-jupiter2-blackdrive.cfg"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-jupiter2-blackdrive-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-jupiter2-blackdrive.conf"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-jupiter2-blackdrive.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-jupiter2-blackdrive.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-jupiter2-blackdrive-postgres.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-blackdrive.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-jupiter2-blackdrive.conf"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-jupiter2-blackdrive.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-jupiter2-blackdrive-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-jupiter2-blackdrive-tune.service"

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

_detect_coop_conf() {
    local cand
    for cand in /etc/pigeoncoop/pigeoncoop.toml /etc/pigeons/pigeoncoop.toml; do
        if [[ -f "$cand" ]]; then
            printf '%s\n' "$cand"
            return 0
        fi
    done
    printf ''
}

_detect_primary_nic() {
    local nic=""
    nic="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$nic" ]]; then
        for cand in end0 eth0; do
            if [[ -d "/sys/class/net/${cand}" ]]; then
                nic="$cand"
                break
            fi
        done
    fi
    printf '%s\n' "${nic:-end0}"
}

_pkg_installed() {
    [[ "$(dpkg-query -W -f='${Status}' "$1" 2>/dev/null || true)" == "install ok installed" ]]
}

_check_preconditions() {
    local -a missing=()

    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model="" dt_compat=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -cd '[:print:]' < "${dt_root%/}/model" 2>/dev/null || true)"
    [[ -r "${dt_root%/}/compatible" ]] && dt_compat="$(tr '\0' ' ' < "${dt_root%/}/compatible" 2>/dev/null || true)"
    if [[ -z "$dt_model" && -z "$dt_compat" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-Jupiter2:BlackDrive requires bare-metal Milk-V Jupiter 2 (SpacemiT K3)")
    elif ! grep -qiE 'jupiter\s*-?2|k3-pico|k3 pico|spacemit.*k3|aibox-k3' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-Jupiter2:BlackDrive requires Milk-V Jupiter 2 / SpacemiT K3)")
    fi

    local harts mem_gb
    # SpacemiT K3 sets default Cpus_allowed_list=0-7 (8x X100); count all 16 harts via nproc --all.
    harts="$(nproc --all 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 0)"
    mem_gb="$(_detect_mem_gb)"
    if (( harts < 16 )); then
        missing+=("CPU harts=${harts} < 16 (SpacemiT K3 requires 8x X100 + 8x A100 harts)")
    fi
    if (( mem_gb < 14 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 14 GiB (Milk-V Jupiter 2 16GB/32GB LPDDR5 required)")
    fi

    local payload_dev
    payload_dev="$(_detect_payload_nvme)"
    if [[ -z "$payload_dev" ]]; then
        missing+=("Dedicated PCIe payload NVMe missing: no non-OS /dev/nvme*n1 block device detected (verify M.2 seating)")
    fi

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
            missing+=("Tier 0 PostgreSQL mount /mnt/nvme_pgdata is not mounted (vg_braker/lv_pgdata XFS required)")
        fi
        if [[ ! -d /etc/postgresql/18/main ]]; then
            missing+=("PostgreSQL 18 cluster config (/etc/postgresql/18/main) not found")
        fi
        if systemctl is-enabled --quiet nfs-ganesha.service 2>/dev/null && ! mountpoint -q /mnt/nfs_vault 2>/dev/null; then
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted while nfs-ganesha.service is enabled")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-Jupiter2:BlackDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-Jupiter2:BlackDrive preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-Jupiter2:BlackDrive"
    _pdev="$(_detect_payload_nvme)"
    _pbase=""
    [[ -n "$_pdev" ]] && _pbase="$(basename "$_pdev")"
    _nic="$(_detect_primary_nic)"
    _nvme_lba="n/a"; _nvme_sched="n/a"; _nvme_rqa="n/a"; _nvme_ra="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _nvme_lba="$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo n/a)"
        _nvme_sched="$(cat "/sys/block/${_pbase}/queue/scheduler" 2>/dev/null || echo n/a)"
        _nvme_rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _nvme_ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
    fi
    _ufs_sched="$(cat /sys/block/sda/queue/scheduler 2>/dev/null || echo n/a)"
    _ufs_rqa="$(cat /sys/block/sda/queue/rq_affinity 2>/dev/null || echo n/a)"
    _ufs_ra="$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _ufs_pwr="$(cat /sys/devices/platform/soc/c0e00000.ufshc/power/control 2>/dev/null || echo n/a)"
    _hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _hp_rsvd="$(awk '/^HugePages_Rsvd:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _thp="$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo n/a)"
    _cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)"
    _rmem="$(sysctl -n net.core.rmem_max 2>/dev/null || echo n/a)"
    _rps="$(cat "/sys/class/net/${_nic}/queues/rx-0/rps_cpus" 2>/dev/null || echo n/a)"
    _rx_us="$(ethtool -c "$_nic" 2>/dev/null | awk '/^rx-usecs:/ {print $2; exit}' || echo n/a)"
    _rings="$(ethtool -g "$_nic" 2>/dev/null | awk '/Current hardware/{f=1} f && /^RX:/{print $2; exit}' || echo n/a)"
    _eee="$(ethtool --show-eee "$_nic" 2>/dev/null | awk -F': ' '/EEE status:/ {print $2; exit}' || echo n/a)"
    _x100_mhz="$(( $(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_cur_freq 2>/dev/null || echo 0) / 1000 ))"
    _btrfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || echo unmounted)"
    _pkg_cnt="$(dpkg-query -Wf '${Status}\n' 2>/dev/null | grep -c 'install ok installed' || echo n/a)"
    printf "  • X100 Clocks       : %s MHz (policy0=%s)\n" "$_x100_mhz" "$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null || echo n/a)"
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pdev:-none}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra"
    printf "  • 4Kn UFS Root      : /dev/sda (sched=%s, rqa=%s, ra=%s KiB, pwr=%s)\n" "$_ufs_sched" "$_ufs_rqa" "$_ufs_ra" "$_ufs_pwr"
    printf "  • Sv39 HugePages    : total=%s rsvd=%s | THP=%s\n" "$_hp_tot" "$_hp_rsvd" "$_thp"
    printf "  • Primary NIC (%s) : cc=%s rmem=%s rings=%s rx-usecs=%s eee=%s rps=%s\n" "$_nic" "$_cc" "$_rmem" "$_rings" "$_rx_us" "$_eee" "$_rps"
    printf "  • Btrfs NFS Vault   : %s\n" "$_btrfs_opts"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • Ganesha 6.5 Conf  : %s\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s (active=%s)\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged" || echo "absent")" "$(systemctl is-active pigeoncoop.service 2>/dev/null || echo inactive)"
    printf "  • Race-Car Footprint: pkgs=%s | nodoc=%s\n" "$_pkg_cnt" "$([[ -f "$DPKG_NODOC" ]] && echo active || echo absent)"
    printf "  • Boot Tune Unit    : %s\n" "$(systemctl is-enabled brakerbox-jupiter2-blackdrive-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" == "verify" ]]; then
    log_brak "Verifying BrakerBox-Jupiter2:BlackDrive runtime convergence..."
    _check_preconditions
    _vfail=0
    _vassert() {
        local label="$1" got="$2" want="$3"
        if [[ "$got" == "$want" ]]; then
            log_ok "VERIFY ${label}: ${got}"
        else
            log_warn "VERIFY FAIL ${label}: got='${got}' expected='${want}'"
            _vfail=$(( _vfail + 1 ))
        fi
    }
    _pdev="$(_detect_payload_nvme)"
    _pbase="$(basename "$_pdev")"
    _nic="$(_detect_primary_nic)"
    _vassert "tcp_congestion_control" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)" "bbr"
    _vassert "default_qdisc" "$(sysctl -n net.core.default_qdisc 2>/dev/null || true)" "fq"
    _vassert "rmem_max" "$(sysctl -n net.core.rmem_max 2>/dev/null || true)" "4194304"
    _vassert "nvme.rq_affinity" "$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || true)" "2"
    _vassert "nvme.read_ahead_kb" "$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || true)" "512"
    _vassert "ufs.rq_affinity" "$(cat /sys/block/sda/queue/rq_affinity 2>/dev/null || true)" "2"
    _vassert "ufs.read_ahead_kb" "$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null || true)" "1024"
    if [[ "$(cat /sys/block/sda/queue/scheduler 2>/dev/null || true)" == *"[mq-deadline]"* ]]; then
        log_ok "VERIFY ufs.scheduler: mq-deadline"
    else
        log_warn "VERIFY FAIL ufs.scheduler"
        _vfail=$(( _vfail + 1 ))
    fi
    if [[ "$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true)" == *"[never]"* ]]; then
        log_ok "VERIFY thp.enabled: never"
    else
        log_warn "VERIFY FAIL thp.enabled"
        _vfail=$(( _vfail + 1 ))
    fi
    _hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( _hp_tot >= 2000 )); then
        log_ok "VERIFY hugepages_total: ${_hp_tot}"
    else
        log_warn "VERIFY FAIL hugepages_total=${_hp_tot}"
        _vfail=$(( _vfail + 1 ))
    fi
    _vassert "${_nic}.rps_cpus" "$(cat "/sys/class/net/${_nic}/queues/rx-0/rps_cpus" 2>/dev/null || true)" "0005"
    _vassert "postgresql@18-main" "$(systemctl is-active postgresql@18-main 2>/dev/null || true)" "active"
    _vassert "nfs-ganesha" "$(systemctl is-active nfs-ganesha 2>/dev/null || true)" "active"
    _vassert "boot-tune.enabled" "$(systemctl is-enabled brakerbox-jupiter2-blackdrive-tune.service 2>/dev/null || true)" "enabled"
    if (( _vfail > 0 )); then
        log_fatal "BrakerBox-Jupiter2:BlackDrive verification failed (${_vfail} check(s))."
    fi
    log_ok "All BrakerBox-Jupiter2:BlackDrive verification checks passed."
    exit 0
fi

if [[ "$ACTION" == "rollback" ]]; then
    if [[ $EUID -ne 0 ]]; then
        log_fatal "Root privileges required for 'brakerbox-jupiter2-blackdrive.sh rollback'."
    fi
    log_brak "Rolling back BrakerBox-Jupiter2:BlackDrive edition overlays..."
    if [[ "$DRY_RUN" == "true" ]]; then
        log_ok "[DRY-RUN] Would disable brakerbox-jupiter2-blackdrive-tune.service, remove edition drop-ins/sysctls/udev/grub/ganesha confs, unmask rpcbind/nfs-ganesha-lock, and restart services."
        exit 0
    fi
    systemctl disable --now brakerbox-jupiter2-blackdrive-tune.service 2>/dev/null || true
    rm -f "$MODULES_LOAD_FILE" "$BLACKLIST_FILE" "$SYSCTL_FILE" "$GRUB_DROPIN" \
        "$STORAGE_UDEV_FILE" "$JOURNALD_DROPIN" "$PG_DROPIN" "$PG_SVC_DROPIN" \
        "$PG_LIMITS_FILE" "$GANESHA_CONF_ED" "$GANESHA_DROPIN" "$COOP_DROPIN" \
        "$DPKG_NODOC" "$TUNE_SCRIPT" "$TUNE_SERVICE"
    systemctl unmask rpcbind.socket rpcbind.service nfs-ganesha-lock.service 2>/dev/null || true
    systemctl daemon-reload
    udevadm control --reload-rules 2>/dev/null || true
    sysctl --system >/dev/null 2>&1 || true
    command -v update-grub >/dev/null 2>&1 && update-grub >/dev/null 2>&1 || true
    systemctl restart postgresql@18-main nfs-ganesha 2>/dev/null || true
    systemctl is-active --quiet pigeoncoop.service 2>/dev/null && systemctl restart pigeoncoop.service || true
    log_ok "Rolled back BrakerBox-Jupiter2:BlackDrive overlays to stock RVDK defaults."
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status | verify | rollback)"
fi

if [[ "$DRY_RUN" == "true" ]]; then
    _check_preconditions
    log_brak "[DRY-RUN] BrakerBox-Jupiter2:BlackDrive planned convergence targets:"
    for _f in "$GAI_CONF" "$MODULES_LOAD_FILE" "$BLACKLIST_FILE" "$SYSCTL_FILE" "$GRUB_DROPIN" \
              "$STORAGE_UDEV_FILE" "$JOURNALD_DROPIN" "$PG_DROPIN" "$PG_SVC_DROPIN" "$PG_LIMITS_FILE" \
              "$GANESHA_CONF_ED" "$GANESHA_DROPIN" "$COOP_DROPIN" "$DPKG_NODOC" "$TUNE_SCRIPT" \
              "$TUNE_SERVICE"; do
        _st="CREATE/UPDATE"
        [[ -f "$_f" ]] && _st="EXISTS (diff-checked on apply)"
        printf "  • %-64s [%s]\n" "$_f" "$_st"
    done
    log_ok "[DRY-RUN] Zero system files or services modified."
    exit 0
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-jupiter2-blackdrive.sh apply'."
fi

_check_preconditions

MEM_GB="$(_detect_mem_gb)"
PAYLOAD_DEV="$(_detect_payload_nvme)"
PAYLOAD_BASE="$(basename "$PAYLOAD_DEV")"
PRIMARY_NIC="$(_detect_primary_nic)"

# Memory-tiered sizing (32GB SKU primary vs 16GB SKU fallback)
if (( MEM_GB >= 24 )); then
    PG_SHARED_BUFFERS="10GB"
    PG_EFF_CACHE="22GB"
    PG_MAINT_MEM="2GB"
    NR_HUGEPAGES="5420"
    GANESHA_MEM_HIGH="4G"
    COOP_GOMEMLIMIT="512MiB"
    COOP_MEM_HIGH="512M"
else
    PG_SHARED_BUFFERS="4GB"
    PG_EFF_CACHE="10GB"
    PG_MAINT_MEM="1GB"
    NR_HUGEPAGES="2200"
    GANESHA_MEM_HIGH="2G"
    COOP_GOMEMLIMIT="384MiB"
    COOP_MEM_HIGH="384M"
fi

# ------------------------------------------------------------------------------
# 1. Scrub stale BlaiseBox-Jupiter2:A100 overlays & restore LVM2 units
# ------------------------------------------------------------------------------
_STALE_CLEANED="false"
for _stale in \
    /etc/modprobe.d/95-blaisebox-jupiter2-racecar-blacklist.conf \
    /etc/modules-load.d/95-blaisebox-jupiter2-a100.conf \
    /etc/sysctl.d/96-blaisebox-jupiter2-a100.conf \
    /etc/udev/rules.d/61-blaisebox-jupiter2-ufs-tune.rules \
    /etc/default/grub.d/95-blaisebox-jupiter2-a100.cfg \
    /etc/systemd/journald.conf.d/96-blaisebox-jupiter2-a100.conf \
    /etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc \
    /etc/systemd/system/blaisebox-jupiter2-a100-tune.service \
    /usr/local/sbin/blaisebox-jupiter2-a100-tune.sh \
    /etc/postgresql/18/main/conf.d/99-z-bench-test.conf; do
    if [[ -e "$_stale" || -L "$_stale" ]]; then
        [[ "$_stale" == *blaisebox-jupiter2-a100-tune.service ]] && systemctl disable --now blaisebox-jupiter2-a100-tune.service >/dev/null 2>&1 || true
        rm -f "$_stale"
        _STALE_CLEANED="true"
    fi
done
for _lvm_u in lvm2-monitor.service lvm2-lvmpolld.socket dm-event.socket blk-availability.service; do
    if [[ "$(systemctl is-enabled "$_lvm_u" 2>/dev/null || true)" == "masked" ]]; then
        systemctl unmask "$_lvm_u" >/dev/null 2>&1 || true
        _STALE_CLEANED="true"
    fi
done
if [[ "$_STALE_CLEANED" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Scrubbed stale prior-edition overlays & ensured LVM2 units are unmasked"
else
    log_skip "No stale prior-edition overlays detected"
fi

# ------------------------------------------------------------------------------
# 2. IPv4-first /etc/gai.conf, kernel module autoload/blacklist & GRUB drop-in
# ------------------------------------------------------------------------------
WANT_GAI="# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive IPv4-First Resolver Preference
# Prevents stalls when wired NICs receive unrouted ULA IPv6 leases (fd00::/8).
precedence ::ffff:0:0/96  100"

if ! printf '%s\n' "$WANT_GAI" | cmp -s - "$GAI_CONF" 2>/dev/null; then
    printf '%s\n' "$WANT_GAI" | brak_atomic_write "$GAI_CONF" 0644
    log_ok "Converged IPv4-first resolver precedence (${GAI_CONF})"
else
    log_skip "IPv4-first resolver precedence already converged (${GAI_CONF})"
fi

WANT_MODS="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
tcp_bbr
sch_fq
xfs
btrfs
dm_mod"

if ! printf '%s\n' "$WANT_MODS" | cmp -s - "$MODULES_LOAD_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_MODS" | brak_atomic_write "$MODULES_LOAD_FILE" 0644
    log_ok "Converged kernel module autoload policy (${MODULES_LOAD_FILE})"
else
    log_skip "Kernel module autoload policy already converged (${MODULES_LOAD_FILE})"
fi
modprobe tcp_bbr sch_fq xfs btrfs 2>/dev/null || true

WANT_BLACKLIST="# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive Race-Car Module Blacklist
# Suppresses unused PowerVR GPU, ES8326 audio, RTL8852BE Wi-Fi 6 & Bluetooth while
# preserving dwmac-spacemit-ethqos, r8127 10GbE SFP+, fusb301, NVMe, UFS, XFS, Btrfs & LVM.
blacklist pvrsrvkm
install pvrsrvkm /bin/false
blacklist snd_soc_es8326
blacklist rtw89_8852be
blacklist rtw89_8852b
blacklist rtw89_8852b_common
blacklist rtw89_pci
blacklist rtw89_core
blacklist mac80211
blacklist cfg80211
blacklist bluetooth
blacklist btusb
blacklist btrtl
blacklist rfcomm"

if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$BLACKLIST_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$BLACKLIST_FILE" 0644
    log_ok "Converged Race-Car kernel module blacklist (${BLACKLIST_FILE})"
else
    log_skip "Race-Car kernel module blacklist already converged (${BLACKLIST_FILE})"
fi

PG_GID="$(getent group postgres 2>/dev/null | cut -d: -f3 || true)"
WANT_SYSCTL="# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive Kernel VM, HugePages & L2-Matched TCP
# Target: Milk-V Jupiter 2 (SpacemiT K3 8x X100 @ 2.15GHz, 2x 4 MiB L2, 4Kn NVMe + 4Kn UFS)
# Sv39 2 MiB HugePages for PostgreSQL 18.7 shared_buffers (${PG_SHARED_BUFFERS} -> ${NR_HUGEPAGES} pages)
vm.nr_hugepages = ${NR_HUGEPAGES}"
if [[ -n "$PG_GID" ]]; then
    WANT_SYSCTL+=$'\n'"vm.hugetlb_shm_group = ${PG_GID}"
fi
WANT_SYSCTL+="
# Byte-bounded NVMe/UFS writeback preventing dirty-page flush stalls
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

# 4 MiB Cluster-0 L2-matched BBR + fq TCP stack (16 MiB collapsed 4-stream BIDIR ingress -36%)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rps_sock_flow_entries = 32768
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 262144 4194304
net.ipv4.tcp_wmem = 4096 262144 4194304
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0"

SYSCTL_CHANGED="false"
if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    SYSCTL_CHANGED="true"
fi
_CUR_RMEM="$(sysctl -n net.core.rmem_max 2>/dev/null || echo 0)"
_CUR_HP="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
if [[ "$SYSCTL_CHANGED" == "true" || "$_CUR_RMEM" != "4194304" || "$_CUR_HP" -lt $(( NR_HUGEPAGES - 64 )) ]]; then
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Converged VM, Sv39 HugePages (${NR_HUGEPAGES}x2MB) & 4 MiB BBR+fq sysctls (${SYSCTL_FILE})"
else
    log_skip "VM, Sv39 HugePages & 4 MiB BBR+fq sysctls already converged (${SYSCTL_FILE})"
fi

WANT_GRUB='# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
# Headless fast boot (strip Plymouth splash stall) + disable THP for deterministic PG18 HugePages.
GRUB_TIMEOUT=1
GRUB_TIMEOUT_STYLE=menu
GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0,115200n8 transparent_hugepage=never"'

if [[ -d /etc/default/grub.d ]]; then
    if ! printf '%s\n' "$WANT_GRUB" | cmp -s - "$GRUB_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_GRUB" | brak_atomic_write "$GRUB_DROPIN" 0644
        if command -v update-grub >/dev/null 2>&1; then
            update-grub >/dev/null 2>&1 || true
        fi
        log_ok "Converged headless GRUB cmdline drop-in (${GRUB_DROPIN})"
    else
        log_skip "Headless GRUB cmdline drop-in already converged (${GRUB_DROPIN})"
    fi
fi

# ------------------------------------------------------------------------------
# 3. PostgreSQL 18.7 io_uring + 10GB Sv39 HugePages + lz4 + 512kB + VIP QoS
# ------------------------------------------------------------------------------
PG_NEEDS_RESTART="false"
WANT_PG="# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive PostgreSQL 18.7 Drop-In
# Empirically validated on Milk-V Jupiter 2 (SpacemiT K3 8x X100 + PCIe Gen3 x4 4Kn NVMe):
#   • shared_buffers = ${PG_SHARED_BUFFERS} + strict 2MB Sv39 HugePages (+92.0% Scale 1000 RO TPS vs 4K)
#   • wal_compression = lz4 (+13.1% OLTP TPS vs zstd, 3.78x WAL reduction preserving pSLC cache)
#   • io_combine_limit = 512kB (leverages K3 1024 KiB NVMe MDTS without split cliffs)
#   • track_io_timing = on (62.89 ns/loop on X100 @ 2.15 GHz — near-zero overhead)

shared_buffers = '${PG_SHARED_BUFFERS}'
huge_pages = 'on'
huge_page_size = '2MB'
effective_cache_size = '${PG_EFF_CACHE}'
work_mem = '64MB'
maintenance_work_mem = '${PG_MAINT_MEM}'

io_method = 'io_uring'
io_workers = 6
io_max_concurrency = 128
effective_io_concurrency = 200
maintenance_io_concurrency = 200
io_combine_limit = '512kB'
io_max_combine_limit = '512kB'

wal_compression = 'lz4'
wal_buffers = '64MB'
min_wal_size = '2GB'
max_wal_size = '16GB'
checkpoint_completion_target = 0.9
bgwriter_delay = '50ms'
bgwriter_lru_maxpages = 400
bgwriter_lru_multiplier = 4.0

max_connections = 250
max_worker_processes = 12
max_parallel_workers = 8
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4

track_io_timing = on
jit = off"

if [[ -d /etc/postgresql/18/main/conf.d ]]; then
    if ! printf '%s\n' "$WANT_PG" | cmp -s - "$PG_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_PG" | brak_atomic_write "$PG_DROPIN" 0644 "postgres:postgres"
        PG_NEEDS_RESTART="true"
        log_ok "Converged PostgreSQL 18.7 BlackDrive drop-in (${PG_DROPIN})"
    else
        log_skip "PostgreSQL 18.7 BlackDrive drop-in already converged (${PG_DROPIN})"
    fi
fi

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

if ! printf '%s\n' "$WANT_PG_SVC" | cmp -s - "$PG_SVC_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_PG_SVC" | brak_atomic_write "$PG_SVC_DROPIN" 0644
    systemctl daemon-reload
    PG_NEEDS_RESTART="true"
    log_ok "Converged PostgreSQL 18.7 VIP cgroup v2 QoS (${PG_SVC_DROPIN})"
else
    log_skip "PostgreSQL 18.7 VIP cgroup v2 QoS already converged (${PG_SVC_DROPIN})"
fi

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
postgres soft memlock unlimited
postgres hard memlock unlimited
postgres soft nofile 1048576
postgres hard nofile 1048576"

if ! printf '%s\n' "$WANT_PG_LIMITS" | cmp -s - "$PG_LIMITS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_PG_LIMITS" | brak_atomic_write "$PG_LIMITS_FILE" 0644
    log_ok "Converged PostgreSQL memlock/nofile limits (${PG_LIMITS_FILE})"
else
    log_skip "PostgreSQL memlock/nofile limits already converged (${PG_LIMITS_FILE})"
fi

if [[ "$PG_NEEDS_RESTART" == "true" ]] && systemctl is-active --quiet postgresql@18-main 2>/dev/null; then
    systemctl restart postgresql@18-main
    log_ok "Restarted postgresql@18-main to activate BlackDrive GUC & QoS profile"
fi

# ------------------------------------------------------------------------------
# 4. Dual-media storage udev rule (Linux 6.18+ order), NVMe APST=0 & journald
# ------------------------------------------------------------------------------
WANT_UDEV='# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
# CRITICAL (Linux 6.12+/6.18): write add_random BEFORE read_ahead_kb because toggling
# add_random triggers queue_limits_commit_update() and resets read_ahead_kb to optimal_io_size!
# NVMe (PCIe Gen3 x4, 8-queue per-hart MSI-X across 2x 4 MiB L2): none, rq_affinity=2, ra=512 KiB
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"
# Onboard 4Kn UFS (/dev/sda, QD=32): mq-deadline (+77.8% mixed 4K IOPS), rq_affinity=2, ra=1024 KiB
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="1024"'

if ! printf '%s\n' "$WANT_UDEV" | cmp -s - "$STORAGE_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_UDEV" | brak_atomic_write "$STORAGE_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    log_ok "Converged dual-media NVMe + 4Kn UFS udev queue rule (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe + 4Kn UFS udev queue rule already converged (${STORAGE_UDEV_FILE})"
fi

WANT_JOURNALD="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
[Journal]
SystemMaxUse=64M
RuntimeMaxUse=32M
SyncIntervalSec=30s"

if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald >/dev/null 2>&1 || true
    log_ok "Converged 64M journald endurance cap (${JOURNALD_DROPIN})"
else
    log_skip "64M journald endurance cap already converged (${JOURNALD_DROPIN})"
fi

# ------------------------------------------------------------------------------
# 5. Zero-Warning NFS-Ganesha V6.5 (ExecStart= override, thr=128, :111 closed)
# ------------------------------------------------------------------------------
if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1 && [[ -f "$GANESHA_CONF_SRC" ]]; then
    _LAN_CLIENTS="$(awk -F= '/^[[:space:]]*Clients[[:space:]]*=/ {v=$2; gsub(/^[[:space:]]+|;[[:space:]]*$/, "", v); print v; exit}' "$GANESHA_CONF_SRC" 2>/dev/null || true)"
    [[ -z "$_LAN_CLIENTS" ]] && _LAN_CLIENTS="127.0.0.1"
    _EXP_PATH="$(awk -F= '/^[[:space:]]*Path[[:space:]]*=/ {v=$2; gsub(/^[[:space:]]*\"|\"[[:space:]]*;[[:space:]]*$/, "", v); print v; exit}' "$GANESHA_CONF_SRC" 2>/dev/null || true)"
    [[ -z "$_EXP_PATH" ]] && _EXP_PATH="/mnt/nfs_vault"

    WANT_GANESHA="# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive NFS-Ganesha V6.5 Config
# Leaves stock /etc/ganesha/ganesha.conf intact for RVDK Pass-2 [SKIP] harmony.
# Eliminates all Ganesha 6.5 deprecation/unknown-parameter warnings, enables NFSv4.2
# (READ_PLUS verified 0 EIO on Ganesha 6.5-8), and sets RPC_Ioq_ThrdMax = 128.

NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 128;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

DIRECTORY_SERVICES {
    DomainName = \"localdomain\";
    Idmapped_User_Time_Validity = 300;
    Idmapped_Group_Time_Validity = 300;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 65536;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}

EXPORT_DEFAULTS {
    Attr_Expiration_Time = 60;
}

EXPORT {
    Export_Id = 10;
    Path = \"${_EXP_PATH}\";
    Pseudo = \"${_EXP_PATH}\";
    Protocols = 4;
    Transports = TCP;
    Access_Type = None;
    Squash = Root_Squash;
    SecType = sys;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = ${_LAN_CLIENTS};
        Access_Type = RW;
        Squash = Root_Squash;
        Protocols = 4;
    }
}"

    GANESHA_CHANGED="false"
    if ! printf '%s\n' "$WANT_GANESHA" | cmp -s - "$GANESHA_CONF_ED" 2>/dev/null; then
        printf '%s\n' "$WANT_GANESHA" | brak_atomic_write "$GANESHA_CONF_ED" 0644
        GANESHA_CHANGED="true"
        log_ok "Converged zero-warning NFS-Ganesha V6.5 config (${GANESHA_CONF_ED})"
    else
        log_skip "Zero-warning NFS-Ganesha V6.5 config already converged (${GANESHA_CONF_ED})"
    fi

    WANT_GAN_DROPIN="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
# Overrides ExecStart directly so Ubuntu 26.04 /etc/default/nfs-ganesha OPTIONS=
# cannot supersede -f /etc/ganesha/ganesha-blackdrive.conf.
[Service]
ExecStart=
ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f /etc/ganesha/ganesha-blackdrive.conf -N NIV_EVENT
CPUWeight=30
IOWeight=25
Nice=5
MemoryHigh=${GANESHA_MEM_HIGH}"

    if ! printf '%s\n' "$WANT_GAN_DROPIN" | cmp -s - "$GANESHA_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_GAN_DROPIN" | brak_atomic_write "$GANESHA_DROPIN" 0644
        systemctl daemon-reload
        GANESHA_CHANGED="true"
        log_ok "Converged NFS-Ganesha ExecStart & MemoryHigh=${GANESHA_MEM_HIGH} drop-in (${GANESHA_DROPIN})"
    else
        log_skip "NFS-Ganesha ExecStart & MemoryHigh drop-in already converged (${GANESHA_DROPIN})"
    fi

    _NFS_MASKED=()
    for _nu in rpcbind.socket rpcbind.service nfs-ganesha-lock.service; do
        _nst="$(systemctl is-enabled "$_nu" 2>/dev/null || true)"
        if [[ "$_nst" != "masked" && "$_nst" != "masked-runtime" ]]; then
            if systemctl list-unit-files "$_nu" >/dev/null 2>&1 || systemctl cat "$_nu" >/dev/null 2>&1; then
                systemctl disable --now "$_nu" >/dev/null 2>&1 || true
                systemctl mask "$_nu" >/dev/null 2>&1 || true
                _NFS_MASKED+=("$_nu")
            fi
        fi
    done
    if (( ${#_NFS_MASKED[@]} > 0 )); then
        log_ok "Masked legacy NFSv2/v3 units (:111 closed): ${_NFS_MASKED[*]}"
    else
        log_skip "Legacy NFSv2/v3 units (rpcbind, nfs-ganesha-lock) already masked"
    fi

    if [[ "$GANESHA_CHANGED" == "true" ]] && systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
        systemctl restart nfs-ganesha.service
        log_ok "Restarted nfs-ganesha.service on zero-warning BlackDrive config"
    fi
fi

# ------------------------------------------------------------------------------
# 6. PigeonCoop batching (24,000 ev/s zero-drop) + GOMEMLIMIT QoS + guard
# ------------------------------------------------------------------------------
if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    COOP_RESTART="false"
    COOP_CONF="$(_detect_coop_conf)"
    if [[ -n "$COOP_CONF" && -f "$COOP_CONF" ]]; then
        if grep -qE '^[[:space:]]*batch_size[[:space:]]*=[[:space:]]*(250|2000|8000)\b|^[[:space:]]*flush_interval[[:space:]]*=[[:space:]]*"100ms"|^[[:space:]]*queue_size[[:space:]]*=[[:space:]]*(16384|65536)\b|^[[:space:]]*max_conns[[:space:]]*=[[:space:]]*(16|24)\b|^[[:space:]]*min_conns[[:space:]]*=[[:space:]]*2\b|^[[:space:]]*gpu[[:space:]]*=[[:space:]]*true\b|^[[:space:]]*npu[[:space:]]*=[[:space:]]*true\b' "$COOP_CONF" 2>/dev/null; then
            sed -i \
                -e 's|^\([[:space:]]*max_conns[[:space:]]*=[[:space:]]*\)\(16\|24\)\b|\132|' \
                -e 's|^\([[:space:]]*min_conns[[:space:]]*=[[:space:]]*\)2\b|\16|' \
                -e 's|^\([[:space:]]*queue_size[[:space:]]*=[[:space:]]*\)\(16384\|65536\)\b|\1131072|' \
                -e 's|^\([[:space:]]*batch_size[[:space:]]*=[[:space:]]*\)\(250\|2000\|8000\)\b|\14000|' \
                -e 's|^\([[:space:]]*flush_interval[[:space:]]*=[[:space:]]*\)"100ms"|\1"50ms"|' \
                -e 's|^\([[:space:]]*gpu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                -e 's|^\([[:space:]]*npu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                "$COOP_CONF"
            COOP_RESTART="true"
            log_ok "Tuned PigeonCoop batching & headless observers (batch=4000, flush=50ms, queue=131072, conns=32/6)"
        else
            log_skip "PigeonCoop batching & headless observer config already converged (${COOP_CONF})"
        fi
    fi

    WANT_COOP="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
[Service]
Environment=GOMEMLIMIT=${COOP_GOMEMLIMIT}
CPUWeight=100
IOWeight=100
MemoryHigh=${COOP_MEM_HIGH}"

    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        COOP_RESTART="true"
        log_ok "Converged PigeonCoop GOMEMLIMIT=${COOP_GOMEMLIMIT} & QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop QoS drop-in already converged (${COOP_DROPIN})"
    fi

    if [[ "$COOP_RESTART" == "true" ]] && systemctl is-active --quiet pigeoncoop.service 2>/dev/null; then
        systemctl restart pigeoncoop.service || true
    fi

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

# ------------------------------------------------------------------------------
# 7. Race-Car Bloat & Image Trim (strictly preserves K3 boot/firmware & broker)
# ------------------------------------------------------------------------------
WANT_NODOC="# Managed by BrakerRak (brakerbox-jupiter2-blackdrive.sh)
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/C*
path-include=/usr/share/locale/locale.alias"

if ! printf '%s\n' "$WANT_NODOC" | cmp -s - "$DPKG_NODOC" 2>/dev/null; then
    printf '%s\n' "$WANT_NODOC" | brak_atomic_write "$DPKG_NODOC" 0644
    log_ok "Installed Race-Car dpkg nodoc/nolocale filter (${DPKG_NODOC})"
else
    log_skip "Race-Car dpkg nodoc/nolocale filter already converged (${DPKG_NODOC})"
fi

_PURGE_CANDS=(
    postgresql-19 postgresql-client-19
    gcc gcc-15 gcc-15-riscv64-linux-gnu gcc-riscv64-linux-gnu
    g++ g++-15 g++-15-riscv64-linux-gnu g++-riscv64-linux-gnu
    cpp cpp-15 cpp-15-riscv64-linux-gnu cpp-riscv64-linux-gnu
    binutils binutils-riscv64-linux-gnu binutils-common
    libstdc++-15-dev libgcc-15-dev libc6-dev linux-libc-dev
    libasan8 libtsan2 liblsan0 libubsan1
    fio iperf3 libiperf0 librados2 librbd1 libglusterfs0
    man-db manpages manpages-dev groff-base
)
_TO_PURGE=()
for _pkg in "${_PURGE_CANDS[@]}"; do
    _pkg_installed "$_pkg" && _TO_PURGE+=("$_pkg")
done

if (( ${#_TO_PURGE[@]} > 0 )); then
    _PIN_PKGS=(
        linux-image-6.18.3-9-spacemit-generic linux-modules-6.18.3-9-spacemit-generic
        linux-firmware-spacemit linux-firmware-realtek
        opensbi-spacemit u-boot-spl-spacemit esos-spacemit spacemit-ec-firmware spacemit-udev-rules
        grub-efi-riscv64 grub-efi-riscv64-unsigned grub2-common flash-kernel
        openssh-server netplan.io systemd-resolved chrony ethtool iproute2 nftables
        postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
        libpq5 liburing2 liblz4-1 libzstd1
        nfs-ganesha nfs-ganesha-vfs nfs-common
        lvm2 xfsprogs btrfs-progs nvme-cli
        mosquitto mosquitto-clients git gnupg btop locales gdisk cloud-guest-utils
        linux-perf linux-tools-6.18.3-9-spacemit-generic zstd jq rsync curl python3
    )
    for _pin in "${_PIN_PKGS[@]}"; do
        _pkg_installed "$_pin" && apt-mark manual "$_pin" >/dev/null 2>&1 || true
    done
    DEBIAN_FRONTEND=noninteractive apt-get purge -y -o DPkg::Lock::Timeout=120 "${_TO_PURGE[@]}" >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get autoremove -y --purge -o DPkg::Lock::Timeout=120 >/dev/null
    apt-get clean >/dev/null 2>&1 || true
    log_ok "Purged ${#_TO_PURGE[@]} non-broker build/bench/doc packages"
else
    log_skip "Non-broker build/bench/doc packages already purged"
fi

_STRIP_UNITS=(
    spacemit-gmac-led.service
    apparmor.service
    cron.service
    console-setup.service
    keyboard-setup.service
    setvtrgb.service
    systemd-pstore.service
    uuidd.socket
    networkd-dispatcher.service
    getty@tty1.service
    dpkg-db-backup.timer
    fstrim.timer
    logrotate.timer
    e2scrub_all.timer
    xfs_scrub_all.timer
    man-db.timer
)
_STRIPPED_ANY="false"
for _u in "${_STRIP_UNITS[@]}"; do
    _ustate="$(systemctl is-enabled "$_u" 2>/dev/null || true)"
    _uactive="false"
    systemctl is-active --quiet "$_u" 2>/dev/null && _uactive="true"
    if [[ "$_uactive" == "true" ]] || [[ -n "$_ustate" && "$_ustate" != "masked" && "$_ustate" != "masked-runtime" && "$_ustate" != "not-found" ]]; then
        systemctl disable --now "$_u" >/dev/null 2>&1 || true
        systemctl mask "$_u" >/dev/null 2>&1 || true
        _STRIPPED_ANY="true"
    fi
done
if [[ "$_STRIPPED_ANY" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Masked non-broker idle services, sockets, and timers"
else
    log_skip "Non-broker idle services, sockets, and timers already masked"
fi

# ------------------------------------------------------------------------------
# 8. Cycle-Free Boot-Persistent Runtime Tune Service
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-Jupiter2:BlackDrive Boot-Persistent Runtime Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 16 SpacemiT K3 harts (8x X100 @ 2.15 GHz + 8x A100 @ 1.80 GHz) to performance
for gov in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Enforce THP=never for deterministic PostgreSQL 18.7 Sv39 2 MiB HugePages
[[ -w /sys/kernel/mm/transparent_hugepage/enabled ]] && echo never > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
[[ -w /sys/kernel/mm/transparent_hugepage/defrag  ]] && echo never > /sys/kernel/mm/transparent_hugepage/defrag  2>/dev/null || true

# 3. Payload NVMe: APST=0 / PS0 lock (-76.3% idle-wake) + queue order (read_ahead_kb LAST!)
for nv in /sys/block/nvme*n1; do
    [[ -d "${nv}/queue" ]] || continue
    b="$(basename "$nv")"
    ctrl="${b%n*}"
    if command -v nvme >/dev/null 2>&1 && [[ -e "/dev/${ctrl}" ]]; then
        nvme set-feature "/dev/${ctrl}" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "/dev/${ctrl}" -f 0x02 -v 0 >/dev/null 2>&1 || true
    fi
    [[ -w "${nv}/queue/scheduler" ]]     && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]]   && echo 2    > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]]    && echo 0    > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 512  > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. Onboard 4Kn UFS (/dev/sda): power/control=on, mq-deadline, rqa=2, ra=1024 LAST + ext4 commit=60
for ufs_pwr in /sys/devices/platform/soc/*.ufshc/power/control; do
    [[ -w "$ufs_pwr" ]] && echo on > "$ufs_pwr" 2>/dev/null || true
done
if [[ "$(findmnt -no FSTYPE / 2>/dev/null || true)" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
for sd in /sys/block/sd[a-z]; do
    [[ -d "${sd}/queue" && "$(cat "${sd}/queue/rotational" 2>/dev/null || echo 1)" == "0" ]] || continue
    [[ -w "${sd}/queue/scheduler" ]]     && echo mq-deadline > "${sd}/queue/scheduler" 2>/dev/null || true
    [[ -w "${sd}/queue/rq_affinity" ]]   && echo 2           > "${sd}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${sd}/queue/add_random" ]]    && echo 0           > "${sd}/queue/add_random" 2>/dev/null || true
    [[ -w "${sd}/queue/read_ahead_kb" ]] && echo 1024        > "${sd}/queue/read_ahead_kb" 2>/dev/null || true
done

# 5. Remount /mnt/nfs_vault Btrfs to zstd:1 (preserving RVDK /etc/fstab harmony)
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    mount -o remount,compress=zstd:1,noatime /mnt/nfs_vault 2>/dev/null || true
fi

# 6. Re-apply BlackDrive VM/HugePages/4 MiB BBR+fq sysctls
modprobe tcp_bbr sch_fq 2>/dev/null || true
[[ -f /etc/sysctl.d/96-brakerbox-jupiter2-blackdrive.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-jupiter2-blackdrive.conf >/dev/null 2>&1 || true

# 7. Cluster-0 IRQ Isolation (CPU 1 = primary NIC, CPU 3 = ufshcd, CPUs 0,2 = RPS 0005;
#    Cluster-1 CPUs 4-7 100% free of peripheral IRQs; NVMe keeps 1:1 per-hart MSI-X nvme0q1..q8)
while IFS= read -r ufs_irq; do
    [[ -n "$ufs_irq" && -w "/proc/irq/${ufs_irq}/smp_affinity_list" ]] || continue
    echo 3 > "/proc/irq/${ufs_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /ufshcd/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in end0 eth0; do
            [[ -d "/sys/class/net/${cand}" ]] && { NIC="$cand"; break; }
        done
    fi
    if [[ -n "$NIC" && -r "/sys/class/net/${NIC}/operstate" && "$(cat "/sys/class/net/${NIC}/operstate" 2>/dev/null || true)" == "up" ]]; then
        break
    fi
    sleep 1
done
[[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]] || exit 0

while IFS= read -r nic_irq; do
    [[ -n "$nic_irq" && -w "/proc/irq/${nic_irq}/smp_affinity_list" ]] || continue
    echo 1 > "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# Safe 2x2-channel dwmac-spacemit-ethqos tuning (NEVER raise channels to 4x4 or disable GRO!)
if command -v ethtool >/dev/null 2>&1; then
    _cur_rx="$(ethtool -g "$NIC" 2>/dev/null | awk '/Current hardware/{f=1} f && /^RX:/{print $2; exit}' || true)"
    if [[ -n "$_cur_rx" && "$_cur_rx" != "1024" ]]; then
        ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
        sleep 2
    fi
    ethtool --set-eee "$NIC" eee off 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 16 2>/dev/null || true
fi
if command -v tc >/dev/null 2>&1; then
    tc qdisc replace dev "$NIC" root handle 1: mq 2>/dev/null || true
    _tx_cnt="$(find "/sys/class/net/${NIC}/queues" -maxdepth 1 -type d -name 'tx-*' 2>/dev/null | wc -l | tr -d ' ')"
    for _q in $(seq 1 "${_tx_cnt:-2}"); do
        tc qdisc replace dev "$NIC" parent "1:${_q}" fq 2>/dev/null || true
    done
fi
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && echo 0005 > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && echo 16384 > "$rfc" 2>/dev/null || true
done
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BrakerBox-Jupiter2:BlackDrive NVMe/UFS/IRQ & 1GbE Runtime Tuning
DefaultDependencies=no
After=local-fs.target network-online.target multi-user.target spacemit-k3-irq-affinity.service rvdk-jupiter2-net-tune.service rvdk-thp-tune.service
Wants=network-online.target
Conflicts=shutdown.target
Before=shutdown.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-jupiter2-blackdrive-tune.sh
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

# Live runtime drift detection (e.g. Pass-2 rvdk deeptune resetting RPS=0e, rx-usecs=32, or UFS scheduler=none)
_TUNE_DRIFT="false"
if [[ "$(cat "/sys/block/${PAYLOAD_BASE}/queue/read_ahead_kb" 2>/dev/null || true)" != "512" \
    || "$(cat "/sys/block/${PAYLOAD_BASE}/queue/rq_affinity" 2>/dev/null || true)" != "2" ]]; then
    _TUNE_DRIFT="true"
fi
if [[ "$(cat /sys/block/sda/queue/scheduler 2>/dev/null || true)" != *"[mq-deadline]"* \
    || "$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null || true)" != "1024" ]]; then
    _TUNE_DRIFT="true"
fi
if [[ "$(cat "/sys/class/net/${PRIMARY_NIC}/queues/rx-0/rps_cpus" 2>/dev/null || true)" != "0005" ]]; then
    _TUNE_DRIFT="true"
fi
if [[ "$(ethtool -c "$PRIMARY_NIC" 2>/dev/null | awk '/^rx-usecs:/{print $2; exit}' || true)" != "15" \
    && "$(ethtool -c "$PRIMARY_NIC" 2>/dev/null | awk '/^rx-usecs:/{print $2; exit}' || true)" != "16" ]]; then
    _TUNE_DRIFT="true"
fi
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    if ! grep -q 'compress=zstd:1' <<< "$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"; then
        _TUNE_DRIFT="true"
    fi
fi

if [[ "$TUNE_DIRTY" == "true" || "$_TUNE_DRIFT" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-jupiter2-blackdrive-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-jupiter2-blackdrive-tune.service >/dev/null 2>&1 || true
    bash "$TUNE_SCRIPT"
    log_ok "Converged cycle-free boot-persistent runtime tune unit (brakerbox-jupiter2-blackdrive-tune.service)"
else
    log_skip "Boot-persistent runtime tune unit already converged (brakerbox-jupiter2-blackdrive-tune.service)"
fi

log_ok "BrakerBox-Jupiter2:BlackDrive Edition DeepTune converged."
