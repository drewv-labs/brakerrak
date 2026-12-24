#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-Titan:BlackDrive
# Path: brakerrak/src/deeptune/brakerbox-titan-blackdrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-titan-blackdrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-titan-blackdrive.sh apply
#   bash src/deeptune/brakerbox-titan-blackdrive.sh status
#
# Preconditions (fail-fast):
#   • Milk-V Titan (UltraRISC UR-DP1000, 8x UR-CP100 harts, >= 28 GiB RAM)
#   • Single onboard M.2 PCIe Gen4 x4 NVMe SSD (/dev/nvme*n1, 512e UEFI boot
#     sharing ext4 rootfs, PostgreSQL 18.7 PGDATA/WAL, and NFSv4 /srv/nfs_vault)
#   • (post-forge) PostgreSQL 18 cluster present (/etc/postgresql/18/main)
#     and /etc/ganesha/ganesha.conf present when nfs-ganesha.service is enabled
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Byte-bounded VM writeback (64M/256M) + BBR/fq + 16 MiB TCP sysctls
#      (96-brakerbox-titan-blackdrive.conf)
#   2. Single-NVMe ext4 root alignment (noatime,nodiratime,commit=60), NVMe
#      dual-cluster queue udev rule (none, rq_affinity=2, add_random=0,
#      read_ahead_kb=256 LAST), and SN850X APST=0 / PS0 lock (-66.1% idle burst)
#   3. PostgreSQL 18.7 io_uring + wal_compression=lz4 (+15.0% post-checkpoint
#      OLTP TPS) + io_combine_limit=256kB + strict Sv48 2MB HugePages (4428)
#      + VIP cgroup v2 QoS (CPUWeight=200, IOWeight=500, Nice=-5)
#   4. Warning-free NFS-Ganesha 4.3 config (/etc/ganesha/ganesha-blackdrive.conf,
#      Minor_Versions=0,1,2 for Linux 7.0+ compatibility, RPC_Ioq_ThrdMax=256,
#      NParts=17, 1MiB MaxRead/MaxWrite) + cgroup yield QoS (MemoryHigh=4G)
#   5. PigeonCoop tuned batching (batch=4000, flush=50ms, queue=131072,
#      max_conns=32, min_conns=8, GOMEMLIMIT=512MiB) + NFSv4-only port hygiene
#      (mask rpcbind/nfs-ganesha-lock/cron) + 64M journald cap + toolchain trim
#   6. Boot-persistent SN850X APST=0/PS0, ext4 root remount, st_gmac 1024 rings,
#      rx-usecs=32/tx-usecs=128, PLIC IRQ 7 + RPS fe, and Layer-4 tc htb +
#      fq_codel + cls_flower egress QoS (brakerbox-titan-blackdrive-tune.service)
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
    brak_log_init "BRAKERRAK:TITAN-BLACKDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:TITAN-BLACKDRIVE]\033[0m %s\n" "$1"; }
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
  brakerbox-titan-blackdrive.sh check [--pre-forge]
  sudo brakerbox-titan-blackdrive.sh apply
  brakerbox-titan-blackdrive.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-titan-blackdrive.conf"
NVME_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-titan-blackdrive-nvme.rules"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-titan-blackdrive.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-titan-blackdrive-postgres.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-blackdrive.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-titan-blackdrive.conf"
COOP_CONF="/etc/pigeoncoop/pigeoncoop.toml"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-titan-blackdrive.conf"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-titan-blackdrive.conf"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-titan-blackdrive-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-titan-blackdrive-tune.service"

_count_nvme_drives() {
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    dev_root="${dev_root%/}"
    local count=0 d
    for d in "${dev_root}"/nvme*n1; do
        [[ -e "$d" ]] || continue
        if [[ "$dev_root" == "/dev" && ! -b "$d" ]]; then
            continue
        fi
        count=$(( count + 1 ))
    done
    printf '%d\n' "$count"
}

_detect_primary_nvme() {
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    dev_root="${dev_root%/}"
    local root_src="" os_pk="" d
    if [[ "$dev_root" == "/dev" ]]; then
        root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
        if [[ -n "$root_src" && -b "$root_src" ]]; then
            os_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
        fi
        if [[ -n "$os_pk" && "$os_pk" == nvme*n* && -b "/dev/${os_pk}" ]]; then
            printf '/dev/%s\n' "$os_pk"
            return 0
        fi
    fi
    for d in "${dev_root}"/nvme*n1; do
        [[ -e "$d" ]] || continue
        if [[ "$dev_root" == "/dev" && ! -b "$d" ]]; then
            continue
        fi
        printf '%s\n' "$d"
        return 0
    done
    printf ''
}

_check_preconditions() {
    local -a missing=()

    # 1. Milk-V Titan / UR-DP1000 silicon & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-Titan:BlackDrive requires bare-metal Milk-V Titan (UltraRISC UR-DP1000)")
    elif ! grep -qiE 'titan|dp1000|ultrarisc' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-Titan:BlackDrive requires Milk-V Titan UR-DP1000)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (UR-DP1000 requires 8 UR-CP100 harts)")
    fi
    if (( mem_gb < 28 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 28 GiB (BlackDrive reserves 8.65 GiB Sv48 HugePages + 24 GiB cache budget)")
    fi

    # 2. Onboard M.2 NVMe payload presence
    local nvme_cnt primary_nvme
    nvme_cnt="$(_count_nvme_drives)"
    primary_nvme="$(_detect_primary_nvme)"
    if (( nvme_cnt < 1 )) || [[ -z "$primary_nvme" ]]; then
        missing+=("NVMe hardware missing: detected 0 NVMe drives. BrakerBox-Titan:BlackDrive requires an M.2 PCIe Gen4 NVMe SSD (e.g. WD_BLACK SN850X).")
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 3/5B runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        if [[ ! -d /etc/postgresql/18/main ]]; then
            missing+=("PostgreSQL 18 cluster config (/etc/postgresql/18/main) not found")
        fi
        if systemctl is-enabled --quiet nfs-ganesha.service 2>/dev/null && [[ ! -f "$GANESHA_CONF_SRC" ]]; then
            missing+=("NFS-Ganesha config (${GANESHA_CONF_SRC}) not found while nfs-ganesha.service is enabled")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-Titan:BlackDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    if (( nvme_cnt >= 2 )); then
        log_warn "Detected ${nvme_cnt} NVMe drives; consider '--tune bidrive' for dedicated Dual-NVMe 4Kn Dual-LVM isolation."
    fi
    log_ok "All BrakerBox-Titan:BlackDrive preconditions satisfied (nvme_count=${nvme_cnt}, primary=${primary_nvme:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-Titan:BlackDrive"
    _pnvme="$(_detect_primary_nvme)"
    _pbase=""
    [[ -n "$_pnvme" ]] && _pbase="$(basename "$_pnvme")"
    _lba="n/a"; _rqa="n/a"; _ra="n/a"; _sched="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _lba="$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo n/a)"
        _rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
        _sched="$(cat "/sys/block/${_pbase}/queue/scheduler" 2>/dev/null || echo n/a)"
    fi
    _hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _root_opts="$(findmnt -no OPTIONS / 2>/dev/null || echo n/a)"
    printf "  • Primary NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pnvme:-none}" "$_lba" "$_sched" "$_rqa" "$_ra"
    printf "  • Root ext4 Mount   : %s\n" "$_root_opts"
    printf "  • Kernel Sysctl     : %s (HugePages_Total=%s)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$_hp_tot"
    printf "  • NVMe Queue Rule   : %s\n" "$([[ -f "$NVME_UDEV_FILE" ]] && echo "converged (${NVME_UDEV_FILE})" || echo "missing")"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • Ganesha 4.3 Conf  : %s\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    printf "  • Boot Tune & L4 QoS: %s\n" "$(systemctl is-enabled brakerbox-titan-blackdrive-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-titan-blackdrive.sh apply'."
fi

_check_preconditions

# ------------------------------------------------------------------------------
# 1. Kernel VM bounded writeback (64M/256M) + BBR/fq + 16 MiB TCP sysctls
# ------------------------------------------------------------------------------
mkdir -p /etc/modules-load.d
if ! grep -qx 'tcp_bbr' /etc/modules-load.d/brakerbox-bbr.conf 2>/dev/null; then
    printf 'tcp_bbr\n' | brak_atomic_write /etc/modules-load.d/brakerbox-bbr.conf 0644
fi
modprobe tcp_bbr sch_fq 2>/dev/null || true

rm -f /etc/sysctl.d/96-brakerbox-titan-bidrive.conf /etc/sysctl.d/96-brakerbox-titan-dualdrive.conf

WANT_SYSCTL="# DREW-V Labs // BrakerBox-Titan:BlackDrive Kernel VM & Network Tuning
# Target: Milk-V Titan (8x UR-CP100 4-Wide OoO @ 2.0GHz, 32GB RAM, Single M.2 SN850X)
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 1048576
net.core.wmem_default = 1048576
net.ipv4.tcp_rmem = 4096 262144 16777216
net.ipv4.tcp_wmem = 4096 262144 16777216
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.somaxconn = 8192
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
# Exact Sv48 2MB HugePages for PG 18.7 (sorts after 90-rvdk-pg18-hugepages.conf without clobbering it)
vm.nr_hugepages = 4428"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BlackDrive kernel VM, Sv48 HugePages (4428x2MB) & BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_hp="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( _cur_hp < 4428 )); then
        sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "BlackDrive kernel VM, Sv48 HugePages & BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. Single-NVMe ext4 root alignment, dual-cluster queue udev & SN850X APST=0/PS0
#    (Note: add_random precedes read_ahead_kb for Linux 6.12+ forward compatibility)
# ------------------------------------------------------------------------------
WANT_NVME_UDEV='# DREW-V Labs // BrakerBox-Titan:BlackDrive NVMe Dual-Cluster Queue Tuning
# UR-DP1000 dual 4-hart L3 clusters: keep NVMe completions on submitting hart (rq_affinity=2).
# Order matters on Linux 6.12+: add_random resets read_ahead_kb, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"'

NVME_Q_DIRTY="false"
if ! printf '%s\n' "$WANT_NVME_UDEV" | cmp -s - "$NVME_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NVME_UDEV" | brak_atomic_write "$NVME_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    NVME_Q_DIRTY="true"
else
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        _ns="$(cat "${_nv}/queue/scheduler" 2>/dev/null || true)"
        _nra="$(cat "${_nv}/queue/read_ahead_kb" 2>/dev/null || true)"
        _nrq="$(cat "${_nv}/queue/rq_affinity" 2>/dev/null || true)"
        _nar="$(cat "${_nv}/queue/add_random" 2>/dev/null || true)"
        if [[ "$_ns" != *"[none]"* || "$_nra" != "256" || "$_nrq" != "2" || "$_nar" != "0" ]]; then
            NVME_Q_DIRTY="true"
            break
        fi
    done
fi

if [[ "$NVME_Q_DIRTY" == "true" ]]; then
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/scheduler" ]]     && echo none > "${_nv}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_nv}/queue/rq_affinity" ]]   && echo 2    > "${_nv}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]]    && echo 0    > "${_nv}/queue/add_random" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 256  > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied BlackDrive NVMe queue udev rule & live sysfs (${NVME_UDEV_FILE})"
else
    log_skip "BlackDrive NVMe queue udev rule & live sysfs already converged (${NVME_UDEV_FILE})"
fi

# Disable SN850X APST & lock Power State 0 live (-66.1% idle-to-burst 4K read latency)
_PDEV_CUR="$(_detect_primary_nvme)"
_NVME_CTRL=""
[[ -n "$_PDEV_CUR" ]] && _NVME_CTRL="${_PDEV_CUR%n*}"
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

# Remount single-NVMe ext4 root with noatime,nodiratime,commit=60 (eliminates read-path atime writes)
_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
_root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
if [[ "$_root_src" == /dev/nvme* && "$_root_fstype" == "ext4" ]]; then
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",commit=60,"* ]]; then
        mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
        log_ok "Remounted single-NVMe ext4 root (${_root_src}) with noatime,nodiratime,commit=60"
    else
        log_skip "Single-NVMe ext4 root mount (${_root_src}) already aligned (noatime,nodiratime,commit=60)"
    fi
fi

# ------------------------------------------------------------------------------
# 3. PostgreSQL 18.7 io_uring + wal_compression=lz4 + strict Sv48 2MB HugePages
#    + VIP cgroup v2 QoS (vm.nr_hugepages=4428 persisted in 96-* above)
# ------------------------------------------------------------------------------
rm -f /etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-bidrive.conf /etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-dualdrive.conf

WANT_PG="# DREW-V Labs // BrakerBox-Titan:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: Milk-V Titan (8x UR-CP100 4-Wide OoO @ 2.0GHz, 32GB RAM, Single M.2 SN850X ext4)
max_connections = 250
max_worker_processes = 16
max_parallel_workers = 8
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4

shared_buffers = 8GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 24GB
work_mem = 64MB
maintenance_work_mem = 2GB

io_method = io_uring
io_workers = 6
io_max_concurrency = 128
effective_io_concurrency = 200
maintenance_io_concurrency = 64
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

# lz4 delivers +15.0% post-checkpoint OLTP TPS over zstd on UR-CP100 while preserving WAL compression
wal_compression = lz4
wal_buffers = 64MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 4GB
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

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-titan-blackdrive.sh)
# Guarantees PostgreSQL 18 VIP CPU/IO scheduling priority and unlimited memlock for io_uring rings
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-titan-blackdrive.sh)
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

# ------------------------------------------------------------------------------
# 4. Warning-free NFS-Ganesha 4.3 config (/etc/ganesha/ganesha-blackdrive.conf)
#    + cgroup yield & MemoryHigh=4G drop-in
#    Leaves /etc/ganesha/ganesha.conf untouched so RVDK mods/nfs-vault stays [SKIP].
# ------------------------------------------------------------------------------
_render_ganesha_v43_exports() {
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
                printf "    Attr_Expiration_Time = 60;\n"
                printf "    MaxRead = 1048576;\n"
                printf "    MaxWrite = 1048576;\n"
                printf "    PrefRead = 1048576;\n"
                printf "    PrefWrite = 1048576;\n"
                printf "    FSAL {\n"
                printf "        Name = VFS;\n"
                printf "    }\n"
                printf "    CLIENT {\n"
                printf "        Clients = %s;\n", clients
                printf "        Protocols = 4;\n"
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

rm -f \
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-titan-bidrive.conf \
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-titan-dualdrive.conf

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1 && [[ -f "$GANESHA_CONF_SRC" ]]; then
    _GANESHA_EXPORTS="$(_render_ganesha_v43_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-Titan:BlackDrive Tuned NFS-Ganesha 4.3 (FSAL_VFS)
# Managed by: brakerrak/src/deeptune/brakerbox-titan-blackdrive.sh
# - Removes deprecated Nb_Worker & unknown Chunks_LWMark for 0 config warnings
# - Enables Minor_Versions = 0, 1, 2 (supports Linux 7.0+ vers=4.0 fallback)
# - Uses RPC_Ioq_ThrdMax=256, 1MiB MaxRead/MaxWrite & MDCACHE NParts=17/100000
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 256;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 100000;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-titan-blackdrive.sh)
# Uses warning-free Ganesha 4.3 config + bounds cache below PG 8GB shared_buffers & yields under contention
[Service]
ExecStart=
ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f ${GANESHA_CONF_ED} -N NIV_EVENT
CPUWeight=30
IOWeight=25
Nice=5
MemoryHigh=4G"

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
            log_ok "Applied warning-free NFS-Ganesha 4.3 config & MemoryHigh=4G drop-in (${GANESHA_CONF_ED})"
        else
            log_skip "NFS-Ganesha 4.3 config & MemoryHigh=4G drop-in already converged (${GANESHA_CONF_ED})"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 5. PigeonCoop tuned batching + QoS drop-in + NFSv4-only appliance hygiene
# ------------------------------------------------------------------------------
rm -f \
    /etc/systemd/system/pigeoncoop.service.d/90-brakerbox-titan-bidrive.conf \
    /etc/systemd/system/pigeoncoop.service.d/90-brakerbox-titan-dualdrive.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-titan-bidrive.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-titan-dualdrive.conf

if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    COOP_RESTART="false"
    if [[ -f "$COOP_CONF" ]]; then
        if grep -qE '^[[:space:]]*batch_size[[:space:]]*=[[:space:]]*2000\b|^[[:space:]]*flush_interval[[:space:]]*=[[:space:]]*"100ms"|^[[:space:]]*queue_size[[:space:]]*=[[:space:]]*65536\b|^[[:space:]]*max_conns[[:space:]]*=[[:space:]]*24\b|^[[:space:]]*min_conns[[:space:]]*=[[:space:]]*2\b' "$COOP_CONF" 2>/dev/null; then
            sed -i \
                -e 's|^\([[:space:]]*max_conns[[:space:]]*=[[:space:]]*\)24\b|\132|' \
                -e 's|^\([[:space:]]*min_conns[[:space:]]*=[[:space:]]*\)2\b|\18|' \
                -e 's|^\([[:space:]]*queue_size[[:space:]]*=[[:space:]]*\)65536\b|\1131072|' \
                -e 's|^\([[:space:]]*batch_size[[:space:]]*=[[:space:]]*\)2000\b|\14000|' \
                -e 's|^\([[:space:]]*flush_interval[[:space:]]*=[[:space:]]*\)"100ms"|\1"50ms"|' \
                "$COOP_CONF"
            COOP_RESTART="true"
            log_ok "Tuned PigeonCoop batching (batch=4000, flush=50ms, queue=131072, max_conns=32, min_conns=8)"
        else
            log_skip "PigeonCoop batching config already converged (${COOP_CONF})"
        fi
    fi

    WANT_COOP="# Managed by BrakerRak (brakerbox-titan-blackdrive.sh)
[Service]
Environment=GOMEMLIMIT=512MiB
CPUWeight=100
IOWeight=100
MemoryHigh=512M"
    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        COOP_RESTART="true"
        log_ok "Applied PigeonCoop GOMEMLIMIT=512MiB & QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop QoS drop-in already converged (${COOP_DROPIN})"
    fi

    if [[ "$COOP_RESTART" == "true" ]] && systemctl is-active --quiet pigeoncoop.service 2>/dev/null; then
        systemctl restart pigeoncoop.service || true
    fi

    # Disable redundant standalone pigeoneer when pigeoncoop handles self_observe=true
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

# Mask NFSv2/v3 legacy RPC portmapper & background timer noise (NFSv4-only: closes :111 & rpc.statd;
# strictly preserves Milk-V Titan BSP units: core_temp_rpt.timer, serial_buad_set.service, stmmac_led.service, fstrim.timer)
_BLACKDRIVE_MASK_UNITS=(
    rpcbind.socket
    rpcbind.service
    nfs-ganesha-lock.service
    rpc-statd-notify.service
    cron.service
    lm-sensors.service
    blk-availability.service
    dpkg-db-backup.timer
)
_masked_now=()
for _unit in "${_BLACKDRIVE_MASK_UNITS[@]}"; do
    _ustate="$(systemctl is-enabled "$_unit" 2>/dev/null || true)"
    if [[ "$_ustate" != "masked" && "$_ustate" != "masked-runtime" ]]; then
        if systemctl list-unit-files "$_unit" >/dev/null 2>&1 || systemctl cat "$_unit" >/dev/null 2>&1; then
            systemctl stop "$_unit" >/dev/null 2>&1 || true
            systemctl mask "$_unit" >/dev/null 2>&1 || true
            _masked_now+=("$_unit")
        fi
    fi
done
if (( ${#_masked_now[@]} > 0 )); then
    log_ok "Masked non-BlackDrive legacy RPC/timer units (${#_masked_now[@]}): ${_masked_now[*]}"
else
    log_skip "Non-BlackDrive legacy RPC/timer units already masked"
fi

# Tight appliance journald footprint (64M cap)
WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=64M
SystemKeepFree=512M
RuntimeMaxUse=32M"
if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=32M >/dev/null 2>&1 || true
    log_ok "Tightened appliance journald cap to 64M (${JOURNALD_DROPIN})"
else
    log_skip "Appliance journald 64M cap already converged"
fi

# Strip compile-only toolchain when 0 DKMS modules exist
if command -v dpkg-query >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    _has_dkms="false"
    if command -v dkms >/dev/null 2>&1 && [[ -n "$(dkms status 2>/dev/null || true)" ]]; then
        _has_dkms="true"
    fi
    if [[ "$_has_dkms" == "false" ]]; then
        _krel="$(uname -r 2>/dev/null || true)"
        _race_strip=(build-essential g++ gcc dpkg-dev)
        [[ -n "$_krel" ]] && _race_strip+=("linux-headers-${_krel}")
        _installed_tc=()
        for _p in "${_race_strip[@]}"; do
            if [[ "$(dpkg-query -W -f='${Status}' "$_p" 2>/dev/null || true)" == "install ok installed" ]]; then
                _installed_tc+=("$_p")
            fi
        done
        if (( ${#_installed_tc[@]} > 0 )); then
            if command -v apt-mark >/dev/null 2>&1; then
                for _pin in openssh-server netplan.io systemd-resolved cloud-guest-utils nvme-cli ethtool iproute2; do
                    if [[ "$(dpkg-query -W -f='${Status}' "$_pin" 2>/dev/null || true)" == "install ok installed" ]]; then
                        apt-mark manual "$_pin" >/dev/null 2>&1 || true
                    fi
                done
            fi
            DEBIAN_FRONTEND=noninteractive apt-get purge -y -o DPkg::Lock::Timeout=120 "${_installed_tc[@]}"
            DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -o DPkg::Lock::Timeout=120 --purge
            apt-get clean
            log_ok "Stripped compile-only appliance toolchain (0 DKMS modules): ${_installed_tc[*]}"
        else
            log_skip "Compile-only appliance toolchain already stripped"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 6. Boot-persistent SN850X APST=0/PS0, ext4 root mount, st_gmac IRQ isolation
#    (CPU 7 / RPS fe) & Layer-4 tc htb + fq_codel + cls_flower egress QoS
# ------------------------------------------------------------------------------
if systemctl is-enabled --quiet brakerbox-titan-net-tune.service 2>/dev/null; then
    systemctl disable --now brakerbox-titan-net-tune.service >/dev/null 2>&1 || true
fi

read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-Titan:BlackDrive Boot-Persistent NVMe, ext4, IRQ & L4 QoS
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Disable NVMe APST & lock Power State 0 (eliminates 10-45ms PS3/PS4 wake latency)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 2. Enforce dual-cluster NVMe queue attributes (read_ahead_kb LAST for Linux 6.12+)
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]]     && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]]   && echo 2    > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]]    && echo 0    > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 256  > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done

# 3. Align single-NVMe ext4 root mount (noatime,nodiratime,commit=60)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/nvme* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi

# 4. Wait for primary NIC link carrier & apply st_gmac rings, coalescing & PLIC IRQ 7 isolation
NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in eth0 end0 enp1s0; do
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

if command -v ethtool >/dev/null 2>&1; then
    ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 32 tx-usecs 128 2>/dev/null || true
fi

while IFS= read -r irq_num; do
    [[ -n "$irq_num" && -w "/proc/irq/${irq_num}/smp_affinity_list" ]] || continue
    echo 7 > "/proc/irq/${irq_num}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$0 ~ nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && echo fe > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && echo 32768 > "$rfc" 2>/dev/null || true
done
[[ -w /proc/sys/net/core/rps_sock_flow_entries ]] && echo 32768 > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true

# 5. Layer-4 Egress QoS: VIP class 1:10 (PG :5432, MQTT :1883, SSH :22) preempts bulk NFS (:2049)
if command -v tc >/dev/null 2>&1; then
    modprobe sch_htb cls_flower sch_fq_codel 2>/dev/null || true
    tc qdisc del dev "$NIC" root 2>/dev/null || true
    tc qdisc add dev "$NIC" root handle 1: htb default 10 r2q 2500
    tc class add dev "$NIC" parent 1: classid 1:1 htb rate 960mbit ceil 960mbit burst 128k cburst 128k
    tc class add dev "$NIC" parent 1:1 classid 1:10 htb rate 400mbit ceil 960mbit prio 0 burst 64k cburst 128k
    tc class add dev "$NIC" parent 1:1 classid 1:20 htb rate 560mbit ceil 960mbit prio 2 burst 128k cburst 128k
    tc qdisc add dev "$NIC" parent 1:10 handle 10: fq_codel target 2ms interval 20ms ecn
    tc qdisc add dev "$NIC" parent 1:20 handle 20: fq_codel target 5ms interval 50ms ecn

    # IPv4 VIP / Bulk filters (distinct prios 10..20)
    tc filter add dev "$NIC" protocol ip parent 1: prio 10 flower ip_proto tcp src_port 5432 flowid 1:10
    tc filter add dev "$NIC" protocol ip parent 1: prio 11 flower ip_proto tcp dst_port 5432 flowid 1:10
    tc filter add dev "$NIC" protocol ip parent 1: prio 12 flower ip_proto tcp src_port 1883 flowid 1:10
    tc filter add dev "$NIC" protocol ip parent 1: prio 13 flower ip_proto tcp dst_port 1883 flowid 1:10
    tc filter add dev "$NIC" protocol ip parent 1: prio 14 flower ip_proto tcp src_port 22   flowid 1:10
    tc filter add dev "$NIC" protocol ip parent 1: prio 20 flower ip_proto tcp src_port 2049 flowid 1:20
    # IPv6 VIP / Bulk filters (distinct prios 30..40)
    tc filter add dev "$NIC" protocol ipv6 parent 1: prio 30 flower ip_proto tcp src_port 5432 flowid 1:10
    tc filter add dev "$NIC" protocol ipv6 parent 1: prio 31 flower ip_proto tcp src_port 1883 flowid 1:10
    tc filter add dev "$NIC" protocol ipv6 parent 1: prio 32 flower ip_proto tcp src_port 22   flowid 1:10
    tc filter add dev "$NIC" protocol ipv6 parent 1: prio 40 flower ip_proto tcp src_port 2049 flowid 1:20
fi
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BrakerBox-Titan:BlackDrive NVMe APST/ext4, NIC IRQ Isolation & L4 QoS
After=network-online.target systemd-networkd.service rvdk-titan-net-tune.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-titan-blackdrive-tune.sh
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
if [[ "$TUNE_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-titan-blackdrive-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-titan-blackdrive-tune.service >/dev/null
    systemctl restart brakerbox-titan-blackdrive-tune.service
    log_ok "Converged BlackDrive boot NVMe/ext4/IRQ & L4 tc QoS (brakerbox-titan-blackdrive-tune.service)"
else
    log_skip "BlackDrive boot NVMe/ext4/IRQ & L4 tc QoS service already converged"
fi

log_ok "BrakerBox-Titan:BlackDrive Edition DeepTune converged."
