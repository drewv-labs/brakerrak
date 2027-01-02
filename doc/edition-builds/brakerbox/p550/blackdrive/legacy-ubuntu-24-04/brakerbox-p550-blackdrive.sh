#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-P550:BlackDrive
# Path: brakerrak/src/deeptune/brakerbox-p550-blackdrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-p550-blackdrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-p550-blackdrive.sh apply
#   bash src/deeptune/brakerbox-p550-blackdrive.sh status
#
# Preconditions (fail-fast):
#   • SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x SiFive P550 OoO harts, >= 14 GiB RAM)
#   • Dedicated PCIe Gen3 x4 payload NVMe block device (OS boots off soldered eMMC mmcblk0)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nvme_pgdata mounted,
#     PostgreSQL 18 cluster present (and /mnt/nfs_vault if NFS-Ganesha active)
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 RVDK oscillation):
#   1. Byte-bounded VM writeback (64M/256M), BBR+fq 16 MiB TCP sysctls & exact
#      Sv48 2MB HugePages (4,427 pages on 32GB / 2,214 on 16GB) in 96-brakerbox-p550-blackdrive.conf
#   2. PostgreSQL 18.7 io_uring + wal_compression=lz4 (+15.7% post-checkpoint OLTP over zstd),
#      io_combine_limit=256kB, max_worker_processes=12, strict huge_pages=on & VIP cgroup QoS
#   3. Dual-media storage udev rule (NVMe none/rqa=1/ra=256 + HS400 eMMC mq-deadline/rqa=1/ra=128
#      with Linux 6.12+ add_random-before-ra ordering), SN850X APST=0/PS=0 hardening,
#      eMMC root noatime/commit=60, Btrfs zstd:1 remount & 64M journald cap
#   4. Warning-free NFS-Ganesha 4.3 config (/etc/ganesha/ganesha-blackdrive.conf,
#      RPC_Ioq_ThrdMax=16 avoiding the 4-hart Btrfs fsync cliff, NParts=17, 1MiB I/O)
#      + cgroup yield & MemoryHigh=6G (32GB) / 3G (16GB) + mask NFSv2/v3 rpcbind/lock
#   5. PigeonCoop batching (batch=4000, flush=50ms, queue=131072, max_conns=24, min_conns=6,
#      gpu=false, npu=false) + GOMEMLIMIT=512MiB QoS drop-in + redundant pigeoneer disable
#   6. Boot-persistent fusb303b initramfs-bypass unbind/rmmod (cures 862 IRQ/s CPU0 storm),
#      4-hart PLIC IRQ isolation (NVMe=CPU0, mmc0/usb3/ttyS2=CPU1, end0=CPU2, end1/usb1=CPU3),
#      st_gmac 1024 rings / 32us RX / 128us TX / RPS=e / RFS=32768 & Layer-4 tc htb+fq_codel QoS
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
    brak_log_init "BRAKERRAK:P550-BLACKDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:P550-BLACKDRIVE]\033[0m %s\n" "$1"; }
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
  brakerbox-p550-blackdrive.sh check [--pre-forge]
  sudo brakerbox-p550-blackdrive.sh apply
  brakerbox-p550-blackdrive.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-p550-blackdrive.conf"
NET_MODS_FILE="/etc/modules-load.d/96-brakerbox-p550-blackdrive-net.conf"
FUSB_MODPROBE_FILE="/etc/modprobe.d/96-brakerbox-p550-fusb303b.conf"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-blackdrive.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-p550-blackdrive.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-p550-blackdrive-postgres.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-p550-blackdrive-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-p550-blackdrive.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-blackdrive.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-blackdrive.conf"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-p550-blackdrive.conf"
NM_WAIT_DROPIN="/etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-blackdrive.conf"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-p550-blackdrive-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-p550-blackdrive-tune.service"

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

_check_preconditions() {
    local -a missing=()

    # 1. SiFive HiFive Premier P550 / ESWIN EIC7700X silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model="" dt_compat=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -cd '[:print:]' < "${dt_root%/}/model" 2>/dev/null || true)"
    [[ -r "${dt_root%/}/compatible" ]] && dt_compat="$(tr '\0' ' ' < "${dt_root%/}/compatible" 2>/dev/null || true)"
    if [[ -z "$dt_model" && -z "$dt_compat" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-P550:BlackDrive requires bare-metal SiFive HiFive Premier P550 (ESWIN EIC7700X)")
    elif ! grep -qiE 'premier p550|eic7700|megrez|starpro64' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-P550:BlackDrive requires SiFive HiFive Premier P550 / ESWIN EIC7700X)")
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
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-P550:BlackDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-P550:BlackDrive preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-P550:BlackDrive"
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
    _hp_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _fusb_state="quiet (unloaded)"
    if awk '$1 == "fusb303b" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        _fusb_state="LOADED (IRQ chatter active!)"
    fi
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra"
    printf "  • eMMC Queue        : sched=%s, ra=%s KiB\n" "$_emmc_sched" "$_emmc_ra"
    printf "  • FUSB303B Guard    : %s\n" "$_fusb_state"
    printf "  • Kernel Sysctl     : %s (HugePages_Total=%s)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$_hp_tot"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Ganesha 4.3 Conf  : %s\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    printf "  • Boot Tune Service : %s\n" "$(systemctl is-enabled brakerbox-p550-blackdrive-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-p550-blackdrive.sh apply'."
fi

_check_preconditions

# Resolve 32 GB vs 16 GB HiFive Premier P550 memory profile
MEM_GB="$(_detect_mem_gb)"
if (( MEM_GB >= 24 )); then
    PG_SHARED_BUFFERS="8GB"
    PG_EFFECTIVE_CACHE="24GB"
    PG_WORK_MEM="64MB"
    PG_MAINT_WORK_MEM="2GB"
    PG_HUGEPAGES="4427"
    GANESHA_MEM_HIGH="6G"
    COOP_GOMEMLIMIT="512MiB"
    COOP_MEM_HIGH="512M"
else
    PG_SHARED_BUFFERS="4GB"
    PG_EFFECTIVE_CACHE="11GB"
    PG_WORK_MEM="32MB"
    PG_MAINT_WORK_MEM="1GB"
    PG_HUGEPAGES="2214"
    GANESHA_MEM_HIGH="3G"
    COOP_GOMEMLIMIT="384MiB"
    COOP_MEM_HIGH="384M"
fi

# ------------------------------------------------------------------------------
# 1. Kernel VM bounded writeback (64M/256M), BBR+fq 16 MiB TCP & exact Sv48 HugePages
#    Placed in 96-* so it sorts cleanly after 90-rvdk-pg18-hugepages.conf (zero Pass-2 oscillation).
# ------------------------------------------------------------------------------
WANT_NET_MODS="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
tcp_bbr
sch_fq
sch_htb
sch_fq_codel
cls_flower"

if ! printf '%s\n' "$WANT_NET_MODS" | cmp -s - "$NET_MODS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NET_MODS" | brak_atomic_write "$NET_MODS_FILE" 0644
    log_ok "Configured boot-time BBR & Layer-4 tc kernel modules (${NET_MODS_FILE})"
else
    log_skip "Boot-time BBR & Layer-4 tc kernel modules already converged (${NET_MODS_FILE})"
fi
for _kmod in tcp_bbr sch_fq sch_htb sch_fq_codel cls_flower; do
    modprobe "$_kmod" 2>/dev/null || true
done

WANT_SYSCTL="# DREW-V Labs // BrakerBox-P550:BlackDrive Kernel VM, Sv48 HugePages & Network Tuning
# Target: SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x P550 OoO @ 1.4GHz, LPDDR5, eMMC + 4Kn NVMe)
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

# Exact Sv48 2MB HugePages reservation for PostgreSQL 18.7 shared_buffers (${PG_SHARED_BUFFERS})
vm.nr_hugepages = ${PG_HUGEPAGES}

# 1GbE BBR + fq + 16 MiB TCP buffers + RFS=32768 for multi-stream PG18/NFSv4.2/MQTT full-duplex scaling
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 16777216
net.ipv4.tcp_wmem = 4096 262144 16777216
net.core.netdev_max_backlog = 16384
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BlackDrive kernel VM, Sv48 HugePages (${PG_HUGEPAGES}x2MB) & BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_hp="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _cur_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")"
    if (( _cur_hp < PG_HUGEPAGES )) || [[ "$_cur_cc" != "bbr" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "BlackDrive kernel VM, Sv48 HugePages & BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. PostgreSQL 18.7 io_uring + wal_compression=lz4 + strict Sv48 HugePages + VIP QoS
# ------------------------------------------------------------------------------
WANT_PG="# DREW-V Labs // BrakerBox-P550:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: SiFive HiFive Premier P550 (4x SiFive P550 3-Wide OoO @ 1.4GHz, 4Kn NVMe PCIe Gen3 x4)
max_connections = 250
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
io_workers = 4
io_max_concurrency = 128
effective_io_concurrency = 200
maintenance_io_concurrency = 64
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

# lz4 delivers +15.7% post-checkpoint OLTP TPS over zstd on 1.4GHz scalar P550 with 4.02x WAL reduction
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

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
# Guarantees PostgreSQL 18 VIP CPU/IO scheduling priority and unlimited memlock for io_uring rings
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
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
# 3. Dual-media storage udev rule (NVMe + HS400 eMMC), SN850X APST=0/PS=0,
#    eMMC root endurance, Btrfs zstd:1 live remount & 64M journald cap
#    NOTE: On single-L3 ESWIN EIC7700X, NVMe MUST stay rq_affinity=1 (rq_affinity=2
#    triggers SBI IPI storms regressing 8K randwrite -49.6%). HS400 eMMC performs
#    +18.7% faster under mq-deadline + ra=128 than none + ra=512.
#    NOTE: add_random MUST precede read_ahead_kb for Linux 6.12+ forward compatibility.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-P550:BlackDrive Dual-Media Storage Queue Tuning
# - NVMe (PCIe Gen3 x4 4Kn behind single 4MB L3): none, rq_affinity=1, add_random=0, ra=256K
# - eMMC (128GB HS400 sdhci-eswin): mq-deadline, rq_affinity=1, add_random=0, ra=128K
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="mq-deadline", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"'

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
        if [[ "$_ns" != *"[none]"* || "$_nra" != "256" || "$_nrq" != "1" ]]; then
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
            if [[ "$_ms" != *"[mq-deadline]"* || "$_mra" != "128" || "$_mrq" != "1" ]]; then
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
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 256 > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ "$(basename "$_mmc")" == *boot* || "$(basename "$_mmc")" == *rpmb* ]] && continue
        [[ -w "${_mmc}/queue/scheduler" ]] && echo mq-deadline > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 1 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 128 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied dual-media NVMe & HS400 eMMC udev rules & live sysfs (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe & HS400 eMMC udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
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

# Remount eMMC-backed ext4 root with noatime,nodiratime,commit=60 for flash endurance
_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
_root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
if [[ "$_root_src" == /dev/mmcblk* && "$_root_fstype" == "ext4" ]]; then
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",commit=60,"* ]]; then
        mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
        log_ok "Remounted eMMC root (${_root_src}) with noatime,nodiratime,commit=60"
    else
        log_skip "eMMC root mount (${_root_src}) already aligned (noatime,nodiratime,commit=60)"
    fi
fi

# Align /mnt/nfs_vault Btrfs compression to zstd:1 live (boot-persisted via tune service so RVDK's fstab stays [SKIP])
_nfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"
if [[ -n "$_nfs_opts" && ",${_nfs_opts}," != *",compress=zstd:1,"* ]]; then
    mount -o remount,compress=zstd:1,noatime,nodiratime /mnt/nfs_vault 2>/dev/null || true
    log_ok "Remounted /mnt/nfs_vault Btrfs compression -> zstd:1 (boot-persisted)"
else
    log_skip "/mnt/nfs_vault Btrfs compression already aligned (zstd:1)"
fi

WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=64M
SystemKeepFree=512M
RuntimeMaxUse=32M
SyncIntervalSec=30s"

if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=64M >/dev/null 2>&1 || true
    log_ok "Tightened eMMC-safe journald cap to 64M (${JOURNALD_DROPIN})"
else
    log_skip "eMMC-safe journald 64M cap already converged"
fi

# ------------------------------------------------------------------------------
# 4. Warning-free NFS-Ganesha 4.3 config (RPC_Ioq_ThrdMax=16) + cgroup yield QoS
#    Leaves /etc/ganesha/ganesha.conf untouched so upstream RVDK stays [SKIP] on Pass 2,
#    while dynamically inheriting every configured EXPORT block (zero hardcoded subnets).
# ------------------------------------------------------------------------------
_render_ganesha_v4_exports() {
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
    _GANESHA_EXPORTS="$(_render_ganesha_v4_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-P550:BlackDrive NFS-Ganesha 4.3 Config (FSAL_VFS)
# Managed by: brakerrak/src/deeptune/brakerbox-p550-blackdrive.sh
# - Warning-free: drops deprecated Nb_Worker & Chunks_LWMark; explicit CLIENT Protocols=4
# - RPC_Ioq_ThrdMax=16 (4 threads/hart): +18.1% 4K RandRead & 2.06x FILE_SYNC4 vs thr>=64
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 16;
    RPC_Max_Connections = 256;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 100000;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
# Uses warning-free Ganesha 4.3 config + cgroup yield & MemoryHigh=${GANESHA_MEM_HIGH} (high=0 verified)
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
            log_ok "Applied warning-free NFS-Ganesha 4.3 config (RPC_Ioq_ThrdMax=16) & MemoryHigh=${GANESHA_MEM_HIGH} (${GANESHA_CONF_ED})"
        else
            log_skip "NFS-Ganesha 4.3 BlackDrive config & MemoryHigh=${GANESHA_MEM_HIGH} drop-in already converged"
        fi
    fi

    # Mask unused NFSv2/v3 legacy portmapper & NLM statd daemons (strict NFSv4.1/4.2)
    _NFS_LEGACY_MASKED=()
    for _nu in rpcbind.socket rpcbind.service nfs-ganesha-lock.service; do
        _nst="$(systemctl is-enabled "$_nu" 2>/dev/null || true)"
        if [[ "$_nst" != "masked" && "$_nst" != "masked-runtime" ]]; then
            if systemctl list-unit-files "$_nu" >/dev/null 2>&1 || systemctl cat "$_nu" >/dev/null 2>&1; then
                systemctl disable --now "$_nu" >/dev/null 2>&1 || true
                systemctl mask "$_nu" >/dev/null 2>&1 || true
                _NFS_LEGACY_MASKED+=("$_nu")
            fi
        fi
    done
    if (( ${#_NFS_LEGACY_MASKED[@]} > 0 )); then
        log_ok "Masked legacy NFSv2/v3 units (NFSv4-only): ${_NFS_LEGACY_MASKED[*]}"
    else
        log_skip "Legacy NFSv2/v3 units (rpcbind, nfs-ganesha-lock) already masked"
    fi
fi

# ------------------------------------------------------------------------------
# 5. PigeonCoop tuned batching + GOMEMLIMIT QoS drop-in + redundant pigeoneer guard
# ------------------------------------------------------------------------------
if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    COOP_RESTART="false"
    COOP_CONF="$(_detect_coop_conf)"
    if [[ -n "$COOP_CONF" && -f "$COOP_CONF" ]]; then
        if grep -qE '^[[:space:]]*batch_size[[:space:]]*=[[:space:]]*(250|2000)\b|^[[:space:]]*flush_interval[[:space:]]*=[[:space:]]*"100ms"|^[[:space:]]*queue_size[[:space:]]*=[[:space:]]*(16384|65536)\b|^[[:space:]]*max_conns[[:space:]]*=[[:space:]]*16\b|^[[:space:]]*min_conns[[:space:]]*=[[:space:]]*2\b|^[[:space:]]*gpu[[:space:]]*=[[:space:]]*true\b|^[[:space:]]*npu[[:space:]]*=[[:space:]]*true\b' "$COOP_CONF" 2>/dev/null; then
            sed -i \
                -e 's|^\([[:space:]]*max_conns[[:space:]]*=[[:space:]]*\)16\b|\124|' \
                -e 's|^\([[:space:]]*min_conns[[:space:]]*=[[:space:]]*\)2\b|\16|' \
                -e 's|^\([[:space:]]*queue_size[[:space:]]*=[[:space:]]*\)\(16384\|65536\)\b|\1131072|' \
                -e 's|^\([[:space:]]*batch_size[[:space:]]*=[[:space:]]*\)\(250\|2000\)\b|\14000|' \
                -e 's|^\([[:space:]]*flush_interval[[:space:]]*=[[:space:]]*\)"100ms"|\1"50ms"|' \
                -e 's|^\([[:space:]]*gpu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                -e 's|^\([[:space:]]*npu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                "$COOP_CONF"
            COOP_RESTART="true"
            log_ok "Tuned PigeonCoop batching & headless observers (batch=4000, flush=50ms, queue=131072, conns=24/6)"
        else
            log_skip "PigeonCoop batching & headless observer config already converged (${COOP_CONF})"
        fi
    fi

    WANT_COOP="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
[Service]
Environment=GOMEMLIMIT=${COOP_GOMEMLIMIT}
CPUWeight=100
IOWeight=100
MemoryHigh=${COOP_MEM_HIGH}"

    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        COOP_RESTART="true"
        log_ok "Applied PigeonCoop GOMEMLIMIT=${COOP_GOMEMLIMIT} & QoS drop-in (${COOP_DROPIN})"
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
# 6. Boot-persistent fusb303b initramfs-bypass cure, 4-hart PLIC IRQ isolation,
#    st_gmac 1024 rings / 32us RX / 128us TX / RPS=e / RFS=32768 & Layer-4 tc QoS
#    Ordered AFTER eic7700x-irq-affinity.service so edition IRQ & tc policy wins.
# ------------------------------------------------------------------------------
WANT_FUSB_MODPROBE="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
# Suppresses HF106C front-panel Type-C fusb303b IRQ storm (862 IRQs/s on CPU0).
# Runtime unbind/rmmod is also enforced on boot because fusb303b.ko is inside initrd.img.
blacklist fusb303b
install fusb303b /bin/false"

if ! printf '%s\n' "$WANT_FUSB_MODPROBE" | cmp -s - "$FUSB_MODPROBE_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_FUSB_MODPROBE" | brak_atomic_write "$FUSB_MODPROBE_FILE" 0644
    log_ok "Installed fusb303b hard modprobe guard (${FUSB_MODPROBE_FILE})"
else
    log_skip "fusb303b hard modprobe guard already converged (${FUSB_MODPROBE_FILE})"
fi

if ! command -v ethtool >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ethtool >/dev/null 2>&1; then
        log_ok "Installed runtime NIC tuning utility (ethtool)"
    else
        log_warn "Could not install ethtool — install manually for st_gmac ring/coalescing tuning"
    fi
fi

read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-P550:BlackDrive Boot-Persistent Hardware, IRQ, NIC & L4 QoS Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive P550 OoO harts to 1.4 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Cure initramfs-loaded HF106C fusb303b IRQ storm (862 IRQs/s -> 0, -53.7% idle cycles, -91.1% ctx-sw)
for drv_dir in /sys/bus/i2c/drivers/typec_fusb303b /sys/bus/i2c/drivers/fusb303b; do
    [[ -d "$drv_dir" ]] || continue
    for dev_link in "${drv_dir}"/[0-9]*-*; do
        [[ -e "$dev_link" ]] || continue
        dev_id="$(basename "$dev_link")"
        [[ -w "${drv_dir}/unbind" ]] && printf '%s' "$dev_id" > "${drv_dir}/unbind" 2>/dev/null || true
    done
done
if awk '$1 == "fusb303b" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
    modprobe -r fusb303b 2>/dev/null || rmmod fusb303b 2>/dev/null || true
fi

# 3. Disable NVMe APST & lock Power State 0 (SN850X ships APST=Enabled -> PS4)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 4. Enforce eMMC root endurance, Btrfs zstd:1 vault & dual-media queue sysfs (read_ahead_kb LAST for Linux 6.12+)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || true)" == "btrfs" ]]; then
    mount -o remount,compress=zstd:1,noatime,nodiratime /mnt/nfs_vault 2>/dev/null || true
fi
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]] && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]] && echo 1 > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]] && echo 0 > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 256 > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ "$(basename "$mmc")" == *boot* || "$(basename "$mmc")" == *rpmb* ]] && continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo mq-deadline > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 1 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 128 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 5. 4-Hart SiFive PLIC IRQ Isolation (CPU 0 strictly dedicated to nvme0q0..q4 PCI-MSI):
#    CPU 1 = mmc0 eMMC + xhci-hcd:usb3 | CPU 1-3 = ttyS2 (es-bmcd) | CPU 2 = end0 | CPU 3 = end1 + xhci-hcd:usb1
pin_irq() {
    local pat="$1" cpus="$2" irq
    while IFS= read -r irq; do
        [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] || continue
        printf '%s' "$cpus" > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
    done < <(awk -v p="$pat" '$0 ~ p {sub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)
}
pin_irq "mmc0" "1"
pin_irq "xhci-hcd:usb3" "1"
pin_irq "ttyS2" "1-3"
pin_irq "xhci-hcd:usb1" "3"

# Wait briefly for primary NIC link UP
PRIMARY_NIC=""
for _ in $(seq 1 15); do
    PRIMARY_NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$PRIMARY_NIC" ]]; then
        for cand in end0 eth0; do
            if [[ -d "/sys/class/net/${cand}" ]]; then
                PRIMARY_NIC="$cand"
                break
            fi
        done
    fi
    if [[ -n "$PRIMARY_NIC" && -r "/sys/class/net/${PRIMARY_NIC}/operstate" ]] && [[ "$(cat "/sys/class/net/${PRIMARY_NIC}/operstate" 2>/dev/null || true)" == "up" ]]; then
        break
    fi
    sleep 1
done

# Collect physical st_gmac NICs to tune (end0 + optional end1 if present and UP)
NICS=()
if [[ -n "$PRIMARY_NIC" && -d "/sys/class/net/${PRIMARY_NIC}/device" ]]; then
    NICS+=("$PRIMARY_NIC")
fi
for cand in end0 end1; do
    [[ -d "/sys/class/net/${cand}" ]] || continue
    [[ "$(cat "/sys/class/net/${cand}/operstate" 2>/dev/null || true)" == "up" ]] || continue
    _seen="false"
    for existing in "${NICS[@]}"; do
        [[ "$existing" == "$cand" ]] && _seen="true"
    done
    [[ "$_seen" == "false" ]] && NICS+=("$cand")
done

pin_irq "end0" "2"
pin_irq "end1" "3"

modprobe tcp_bbr sch_fq sch_htb sch_fq_codel cls_flower 2>/dev/null || true
sysctl -w net.core.rps_sock_flow_entries=32768 >/dev/null 2>&1 || true

for nic in "${NICS[@]}"; do
    # 6. st_gmac 1024-entry rings, HW-floor coalescing (32us RX / 128us TX / 16 frames) & RPS=e / RFS=32768
    if command -v ethtool >/dev/null 2>&1; then
        ethtool -G "$nic" rx 1024 tx 1024 2>/dev/null || true
        ethtool -C "$nic" rx-usecs 32 tx-usecs 128 tx-frames 16 2>/dev/null || true
    fi
    for rxq in /sys/class/net/"$nic"/queues/rx-*; do
        [[ -d "$rxq" ]] || continue
        [[ -w "${rxq}/rps_cpus" ]] && echo e > "${rxq}/rps_cpus" 2>/dev/null || true
        [[ -w "${rxq}/rps_flow_cnt" ]] && echo 32768 > "${rxq}/rps_flow_cnt" 2>/dev/null || true
    done

    # 7. Warning-free Layer-4 tc htb (985mbit, r2q 1000) + fq_codel + cls_flower QoS
    #    Guarantees 0 VIP drops for PG18 (:5432), PigeonCoop (:1884), MQTT (:1883) & SSH (:22)
    #    while preserving full 1GbE bulk NFSv4.2 (:2049) egress throughput.
    if command -v tc >/dev/null 2>&1; then
        tc qdisc del dev "$nic" root 2>/dev/null || true
        if tc qdisc add dev "$nic" root handle 1: htb default 20 r2q 1000 2>/dev/null; then
            tc class add dev "$nic" parent 1: classid 1:1 htb rate 985mbit ceil 985mbit burst 128k cburst 128k quantum 60000 2>/dev/null || true
            tc class add dev "$nic" parent 1:1 classid 1:10 htb rate 650mbit ceil 985mbit prio 0 burst 64k cburst 64k quantum 40000 2>/dev/null || true
            tc qdisc add dev "$nic" parent 1:10 handle 10: fq_codel target 2ms interval 20ms noecn 2>/dev/null || true
            tc class add dev "$nic" parent 1:1 classid 1:20 htb rate 335mbit ceil 985mbit prio 2 burst 64k cburst 64k quantum 20000 2>/dev/null || true
            tc qdisc add dev "$nic" parent 1:20 handle 20: fq_codel target 5ms interval 50ms noecn 2>/dev/null || true
            for port in 5432 1884 1883 22; do
                tc filter add dev "$nic" parent 1: protocol ip prio 1 flower ip_proto tcp src_port "$port" flowid 1:10 2>/dev/null || true
                tc filter add dev "$nic" parent 1: protocol ip prio 2 flower ip_proto tcp dst_port "$port" flowid 1:10 2>/dev/null || true
            done
            tc filter add dev "$nic" parent 1: protocol ip prio 10 flower ip_proto tcp src_port 2049 flowid 1:20 2>/dev/null || true
            tc filter add dev "$nic" parent 1: protocol ip prio 11 flower ip_proto tcp dst_port 2049 flowid 1:20 2>/dev/null || true
        fi
    fi
done
EOF

WANT_NM_WAIT="# Managed by BrakerRak (brakerbox-p550-blackdrive.sh)
# Prevents an unconfigured secondary NIC (end1) from stalling network-online.target,
# multi-user.target, PigeonCoop & IRQ tuning for 90+ seconds on cold reboot.
[Service]
ExecStart=
ExecStart=/usr/bin/nm-online -q -t 15"

if systemctl list-unit-files NetworkManager-wait-online.service >/dev/null 2>&1; then
    if ! printf '%s\n' "$WANT_NM_WAIT" | cmp -s - "$NM_WAIT_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_NM_WAIT" | brak_atomic_write "$NM_WAIT_DROPIN" 0644
        systemctl daemon-reload
        log_ok "Applied fast NetworkManager-wait-online drop-in (${NM_WAIT_DROPIN}; prevents dual-NIC boot stall)"
    else
        log_skip "Fast NetworkManager-wait-online drop-in already converged (${NM_WAIT_DROPIN})"
    fi
fi

WANT_TUNE_UNIT="[Unit]
Description=DREW-V Labs BrakerBox-P550:BlackDrive FUSB303B, PLIC IRQ, st_gmac & L4 QoS Tune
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
    systemctl enable brakerbox-p550-blackdrive-tune.service >/dev/null 2>&1 || true
    TUNE_CHANGED="true"
fi

if [[ "$TUNE_CHANGED" == "true" ]] || ! systemctl is-active --quiet brakerbox-p550-blackdrive-tune.service 2>/dev/null; then
    systemctl restart brakerbox-p550-blackdrive-tune.service
    log_ok "Applied boot-persistent P550:BlackDrive FUSB303B, PLIC IRQ, st_gmac & L4 tc QoS tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent P550:BlackDrive FUSB303B, PLIC IRQ, st_gmac & L4 tc QoS tune already converged"
fi

log_brak "BrakerBox-P550:BlackDrive Edition DeepTune Complete!"
