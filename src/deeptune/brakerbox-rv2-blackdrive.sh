#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-RV2:BlackDrive
# Path: brakerrak/src/deeptune/brakerbox-rv2-blackdrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-rv2-blackdrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-rv2-blackdrive.sh apply
#   bash src/deeptune/brakerbox-rv2-blackdrive.sh status
#
# Preconditions (fail-fast):
#   • Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 harts, >= 6 GiB usable RAM)
#   • Dedicated non-OS M.2 payload NVMe (/dev/nvme*n1; OS on microSD/eMMC)
#   • (post-forge) Native 4Kn Dual-LVM mounts (/mnt/nvme_pgdata XFS +
#     /mnt/nfs_vault Btrfs) and PostgreSQL 18 cluster installed
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Byte-bounded VM writeback + cubic/fq_codel + 8 MiB TCP sysctls
#      (96-brakerbox-rv2-blackdrive.conf)
#   2. NVMe 4Kn block queue udev rule (none, rq_affinity=2, add_random=0,
#      ra=256K) + LVM QSPI mtdblock global_filter guard
#   3. PostgreSQL 18.7 io_uring + wal_compression=lz4 + io_combine_limit=256kB
#      + exact Sv39 2MB HugePages (1,167 pages = 2.28 GiB)
#   4. Btrfs compress=zstd:1 + warning-free NFS-Ganesha 6.5 V2 config
#      (RPC_Ioq_ThrdMax=64, NParts=17, MemoryHigh=2G) + PigeonCoop batching
#      (batch=4000, flush=50ms, queue=131072, GOMEMLIMIT=256MiB)
#   5. Race-car appliance trim: Hailo-8L strict inactivity + HailoRT purge,
#      mask non-RV2 services/timers (rpcbind, nfs-ganesha-lock, orangepi-*,
#      bootsplash, cron, getty@tty1, AP daemons), purge non-RV2 packages
#      (wireless/v4l/console/man/pip/fio+Ceph/binutils/toolchain), nodoc +
#      non-English locale & non-RV2 firmware strip (preserving esos.elf),
#      stale microSD PG cluster cleanup, and 64M microSD-safe journald cap
#   6. Boot-persistent x1_emac GRO=off, Cluster-1 IRQ/RPS isolation
#      (IRQ=7, rps_cpus=70, RFS=32768), and Layer-4 tc htb + fq_codel QoS
#      (brakerbox-rv2-net-tune.service)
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
    brak_log_init "BRAKERRAK:RV2-BLACKDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:RV2-BLACKDRIVE]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_atomic_write() {
        local _dst="$1" _mode="${2:-0644}" _owner="${3:-}" _tmp
        mkdir -p "$(dirname "$_dst")"
        _tmp="$(mktemp "$(dirname "$_dst")/.$(basename "$_dst").brak.XXXXXX")"
        cat > "$_tmp"
        chmod "$_mode" "$_tmp"
        [[ -n "$_owner" ]] && chown "$_owner" "$_tmp"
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
  brakerbox-rv2-blackdrive.sh check [--pre-forge]
  sudo brakerbox-rv2-blackdrive.sh apply
  brakerbox-rv2-blackdrive.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-rv2-blackdrive.conf"
HUGEPAGES_FILE="/etc/sysctl.d/90-rvdk-pg18-hugepages.conf"
NVME_UDEV_FILE="/etc/udev/rules.d/60-brakerbox-nvme-tune.rules"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-rv2-blackdrive.conf"
GANESHA_CONF="/etc/ganesha/ganesha.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-rv2-blackdrive.conf"
COOP_CONF="/etc/pigeoncoop/pigeoncoop.toml"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-rv2-blackdrive.conf"
HAILO_MODPROBE="/etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf"
NODOC_DPKG="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-rv2-blackdrive.conf"
NET_SCRIPT="/usr/local/sbin/brakerbox-rv2-net-tune.sh"
NET_SERVICE="/etc/systemd/system/brakerbox-rv2-net-tune.service"

_detect_payload_nvme() {
    local root_src="" os_pk="" d
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    if [[ -n "$root_src" && -b "$root_src" ]]; then
        os_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
    fi
    for d in /dev/nvme*n1; do
        [[ -b "$d" ]] || continue
        [[ -n "$os_pk" && "$d" == "/dev/${os_pk}" ]] && continue
        printf '%s\n' "$d"
        return 0
    done
    printf ''
}

_detect_ganesha_clients() {
    local clients=""
    if [[ -r /etc/brakerrak/node.env ]]; then
        local subnet=""
        subnet="$(awk -F= '/^LAB_SUBNET=/{gsub(/["'\''[:space:]]/,"",$2); print $2; exit}' /etc/brakerrak/node.env 2>/dev/null || true)"
        if [[ -n "$subnet" ]]; then
            clients="${subnet}, 127.0.0.1"
        fi
    fi
    if [[ -z "$clients" && -r "$GANESHA_CONF" ]]; then
        clients="$(awk '/Clients[[:space:]]*=/{sub(/^.*Clients[[:space:]]*=[[:space:]]*/,""); sub(/;.*$/,""); gsub(/^[[:space:]]+|[[:space:]]+$/,""); print; exit}' "$GANESHA_CONF" 2>/dev/null || true)"
    fi
    if [[ -z "$clients" ]]; then
        clients="127.0.0.1"
    fi
    printf '%s\n' "$clients"
}

_check_preconditions() {
    local -a missing=()

    # 1. Orange Pi RV2 / SpacemiT K1 (Ky X1) silicon & 8GB RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-RV2:BlackDrive requires bare-metal Orange Pi RV2 (SpacemiT K1 / Ky X1)")
    elif ! grep -qiE 'orangepi.*rv2|ky.*x1.*rv2|spacemit.*k1|rv2' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-RV2:BlackDrive requires Orange Pi RV2 / SpacemiT K1)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (SpacemiT K1 / Ky X1 requires 8 X60 harts)")
    fi
    if (( mem_gb < 6 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 6 GiB (BlackDrive requires the 8GB Orange Pi RV2 to reserve 2.28 GiB Sv39 HugePages + NFS/Coop cache)")
    fi

    # 2. Dedicated M.2 payload NVMe presence (not backing root OS)
    local payload_dev
    payload_dev="$(_detect_payload_nvme)"
    if [[ -z "$payload_dev" ]]; then
        missing+=("Dedicated payload NVMe missing: no non-OS /dev/nvme*n1 drive detected (BrakerBox-RV2:BlackDrive requires an M.2 NVMe payload drive alongside microSD/eMMC OS)")
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 2/4 runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "/sys/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak init-payload' or 'sudo brakerrak forge --role brakerbox --tune blackdrive')")
            fi
        fi
        if ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null; then
            missing+=("Tier 0 PostgreSQL mount /mnt/nvme_pgdata is not mounted (vg_braker/lv_pgdata XFS required)")
        fi
        if ! mountpoint -q /mnt/nfs_vault 2>/dev/null; then
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted (vg_braker/lv_nfsvault Btrfs required)")
        fi
        if [[ ! -d /etc/postgresql/18/main ]]; then
            missing+=("PostgreSQL 18 cluster config (/etc/postgresql/18/main) not found")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-RV2:BlackDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-RV2:BlackDrive preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-RV2:BlackDrive"
    printf "  • Payload NVMe      : %s\n" "$(_detect_payload_nvme || echo none)"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • NVMe Queue Rule   : %s\n" "$([[ -f "$NVME_UDEV_FILE" ]] && echo "converged (${NVME_UDEV_FILE})" || echo "missing")"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • Ganesha Drop-In   : %s\n" "$([[ -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_DROPIN})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    printf "  • Hailo-8L Guard    : %s\n" "$([[ -f "$HAILO_MODPROBE" ]] && echo "disabled (${HAILO_MODPROBE})" || echo "absent")"
    printf "  • Race-Car NoDoc    : %s\n" "$([[ -f "$NODOC_DPKG" ]] && echo "converged (${NODOC_DPKG})" || echo "absent")"
    printf "  • L4 tc QoS Service : %s\n" "$(systemctl is-enabled brakerbox-rv2-net-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-rv2-blackdrive.sh apply'."
fi

_check_preconditions

# ------------------------------------------------------------------------------
# 1. Kernel VM bounded writeback + cubic/fq_codel + 8 MiB TCP sysctls
#    (Kernel 6.6.63-ky does not enable CONFIG_TCP_CONG_BBR; cubic+fq_codel is canonical)
# ------------------------------------------------------------------------------
WANT_SYSCTL="# DREW-V Labs // BrakerBox-RV2:BlackDrive Kernel VM & Network Tuning
# Target: Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60, 8GB LPDDR4X, microSD + 4Kn SN7100)
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 8388608
net.ipv4.tcp_wmem = 4096 262144 8388608
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.core.rps_sock_flow_entries = 32768
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied RV2:BlackDrive kernel VM & TCP sysctls (${SYSCTL_FILE})"
else
    log_skip "RV2:BlackDrive kernel VM & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. NVMe 4Kn block queue udev rule + LVM QSPI mtdblock scan guard
#    (Note: add_random precedes read_ahead_kb for Linux 6.12+ forward compatibility)
# ------------------------------------------------------------------------------
WANT_NVME_UDEV='# DREW-V Labs // BrakerBox-RV2:BlackDrive NVMe 4Kn Queue Tuning
# rq_affinity=2 keeps NVMe completions within the submitting X60 cluster L2 cache.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"'

if ! printf '%s\n' "$WANT_NVME_UDEV" | cmp -s - "$NVME_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NVME_UDEV" | brak_atomic_write "$NVME_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    log_ok "Installed NVMe 4Kn queue tuning udev rule (${NVME_UDEV_FILE})"
else
    log_skip "NVMe 4Kn queue tuning udev rule already converged (${NVME_UDEV_FILE})"
fi

# Apply NVMe queue tuning immediately to live namespaces
for _nq in /sys/block/nvme*n*/queue; do
    [[ -d "$_nq" ]] || continue
    [[ -w "${_nq}/scheduler" ]] && printf 'none' > "${_nq}/scheduler" 2>/dev/null || true
    [[ -w "${_nq}/rq_affinity" ]] && printf '2' > "${_nq}/rq_affinity" 2>/dev/null || true
    [[ -w "${_nq}/add_random" ]] && printf '0' > "${_nq}/add_random" 2>/dev/null || true
    [[ -w "${_nq}/read_ahead_kb" ]] && printf '256' > "${_nq}/read_ahead_kb" 2>/dev/null || true
done

# Guard LVM from scanning /dev/mtdblock* (prevents x1_qspi >16MiB map-size I/O errors)
if [[ -f /etc/lvm/lvm.conf ]]; then
    if ! grep -qE '^[[:space:]]*global_filter[[:space:]]*=.*mtdblock' /etc/lvm/lvm.conf 2>/dev/null; then
        if grep -qE '^[[:space:]]*#[[:space:]]*global_filter[[:space:]]*=' /etc/lvm/lvm.conf 2>/dev/null; then
            sed -i '0,/^[[:space:]]*#[[:space:]]*global_filter[[:space:]]*=.*/s@@\tglobal_filter = [ "r|^/dev/mtdblock.*|", "a|.*|" ]@' /etc/lvm/lvm.conf
            log_ok "Configured LVM global_filter to exclude /dev/mtdblock* QSPI probes"
        fi
    else
        log_skip "LVM mtdblock QSPI global_filter already converged (/etc/lvm/lvm.conf)"
    fi
fi

# ------------------------------------------------------------------------------
# 3. PostgreSQL 18.7 io_uring + wal_compression=lz4 + exact Sv39 2MB HugePages
#    (1,117 exact pages via postgres -C shared_memory_size_in_huge_pages + 50 buffer = 1,167)
# ------------------------------------------------------------------------------
PG_GID="$(id -g postgres 2>/dev/null || echo "")"
if [[ -n "$PG_GID" ]]; then
    WANT_HP="vm.nr_hugepages = 1167
vm.hugetlb_shm_group = ${PG_GID}"
else
    WANT_HP="vm.nr_hugepages = 1167"
fi

if ! printf '%s\n' "$WANT_HP" | cmp -s - "$HUGEPAGES_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_HP" | brak_atomic_write "$HUGEPAGES_FILE" 0644
    sysctl -p "$HUGEPAGES_FILE" >/dev/null 2>&1 || true
    log_ok "Set exact Sv39 2MB HugePages reservation (vm.nr_hugepages=1167, 2.28 GiB)"
else
    log_skip "Sv39 2MB HugePages reservation already converged (1167 pages)"
fi

WANT_PG="# DREW-V Labs // BrakerBox-RV2:BlackDrive PostgreSQL 18.7 io_uring Tuning
# Target: Orange Pi RV2 (8x SpacemiT X60 2-Wide In-Order @ 1.6GHz, 8GB LPDDR4X, 4Kn SN7100)
max_connections = 150
max_worker_processes = 16
max_parallel_workers = 8
max_parallel_workers_per_gather = 4
max_parallel_maintenance_workers = 4

shared_buffers = 2GB
huge_pages = on
huge_page_size = 2MB
effective_cache_size = 4GB
work_mem = 16MB
maintenance_work_mem = 512MB

io_method = io_uring
io_workers = 6
io_max_concurrency = 64
effective_io_concurrency = 64
maintenance_io_concurrency = 32
io_combine_limit = 256kB
io_max_combine_limit = 512kB
track_io_timing = on

# lz4 delivers +12.6% post-checkpoint OLTP TPS over zstd on in-order SpacemiT X60
wal_compression = lz4
wal_buffers = 16MB
wal_writer_delay = 20ms
wal_writer_flush_after = 1MB
min_wal_size = 1GB
max_wal_size = 4GB
checkpoint_timeout = 15min
checkpoint_completion_target = 0.9
bgwriter_delay = 50ms
bgwriter_lru_maxpages = 250
bgwriter_lru_multiplier = 3.0

random_page_cost = 1.1
seq_page_cost = 1.0
default_statistics_target = 200
jit = off"

if [[ -d /etc/postgresql/18/main/conf.d ]]; then
    if ! printf '%s\n' "$WANT_PG" | cmp -s - "$PG_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_PG" | brak_atomic_write "$PG_DROPIN" 0644 "postgres:postgres"
        systemctl restart postgresql@18-main 2>/dev/null || true
        log_ok "Applied RV2:BlackDrive PostgreSQL 18.7 drop-in (${PG_DROPIN}) & restarted cluster"
    else
        log_skip "RV2:BlackDrive PostgreSQL 18.7 drop-in already converged (${PG_DROPIN})"
    fi
fi

# ------------------------------------------------------------------------------
# 4. Btrfs compress=zstd:1 + Warning-Free Ganesha 6.5 V2 + PigeonCoop Tuning
# ------------------------------------------------------------------------------
if grep -qE '/mnt/nfs_vault.*compress=zstd:3' /etc/fstab 2>/dev/null; then
    sed -i 's|compress=zstd:3|compress=zstd:1|g' /etc/fstab
    mount -o remount,compress=zstd:1 /mnt/nfs_vault 2>/dev/null || true
    log_ok "Upgraded /mnt/nfs_vault Btrfs compression zstd:3 -> zstd:1 (2.85x compressible write speedup)"
else
    log_skip "/mnt/nfs_vault Btrfs compression already aligned (zstd:1)"
fi

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1; then
    GANESHA_CLIENTS="$(_detect_ganesha_clients)"
    WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:BlackDrive Tuned NFS-Ganesha 6.5 (FSAL_VFS)
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 32768;
    Chunks_HWMark = 1024;
    Chunks_LWMark = 256;
    Dir_Chunk = 128;
}

EXPORT {
    Export_Id = 10;
    Path = \"/mnt/nfs_vault\";
    Pseudo = \"/mnt/nfs_vault\";
    Protocols = 4;
    Transports = TCP;
    Access_Type = None;
    Squash = Root_Squash;
    SecType = sys;
    Attr_Expiration_Time = 60;
    MaxRead = 1048576;
    MaxWrite = 1048576;
    PrefRead = 1048576;
    PrefWrite = 1048576;
    FSAL {
        Name = VFS;
    }
    CLIENT {
        Clients = ${GANESHA_CLIENTS};
        Protocols = 4;
        Access_Type = RW;
        Squash = Root_Squash;
    }
}"

    GANESHA_RESTART="false"
    if [[ -d /etc/ganesha ]]; then
        if ! printf '%s\n' "$WANT_GANESHA_CONF" | cmp -s - "$GANESHA_CONF" 2>/dev/null; then
            printf '%s\n' "$WANT_GANESHA_CONF" | brak_atomic_write "$GANESHA_CONF" 0644
            GANESHA_RESTART="true"
            log_ok "Converged warning-free Ganesha 6.5 V2 config (${GANESHA_CONF})"
        else
            log_skip "Ganesha 6.5 V2 config already converged (${GANESHA_CONF})"
        fi
    fi

    WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-rv2-blackdrive.sh)
# Bounds Ganesha cache below PostgreSQL 2GB shared_buffers on 8GB RV2 & yields CPU/IO under contention
[Service]
CPUWeight=30
IOWeight=25
MemoryHigh=2G"
    if ! printf '%s\n' "$WANT_GANESHA_DROPIN" | cmp -s - "$GANESHA_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_GANESHA_DROPIN" | brak_atomic_write "$GANESHA_DROPIN" 0644
        systemctl daemon-reload
        GANESHA_RESTART="true"
        log_ok "Applied NFS-Ganesha yield & MemoryHigh=2G drop-in (${GANESHA_DROPIN})"
    else
        log_skip "NFS-Ganesha yield & MemoryHigh=2G drop-in already converged (${GANESHA_DROPIN})"
    fi

    if [[ "$GANESHA_RESTART" == "true" ]] && systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
        systemctl restart nfs-ganesha.service || true
    fi
fi

if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    COOP_RESTART="false"
    if [[ -f "$COOP_CONF" ]]; then
        if grep -qE '^[[:space:]]*batch_size[[:space:]]*=[[:space:]]*2000\b|^[[:space:]]*flush_interval[[:space:]]*=[[:space:]]*"100ms"|^[[:space:]]*queue_size[[:space:]]*=[[:space:]]*65536\b|^[[:space:]]*min_conns[[:space:]]*=[[:space:]]*2\b' "$COOP_CONF" 2>/dev/null; then
            sed -i \
                -e 's|^\([[:space:]]*min_conns[[:space:]]*=[[:space:]]*\)2\b|\14|' \
                -e 's|^\([[:space:]]*queue_size[[:space:]]*=[[:space:]]*\)65536\b|\1131072|' \
                -e 's|^\([[:space:]]*batch_size[[:space:]]*=[[:space:]]*\)2000\b|\14000|' \
                -e 's|^\([[:space:]]*flush_interval[[:space:]]*=[[:space:]]*\)"100ms"|\1"50ms"|' \
                "$COOP_CONF"
            COOP_RESTART="true"
            log_ok "Tuned PigeonCoop batching (batch=4000, flush=50ms, queue=131072, min_conns=4)"
        else
            log_skip "PigeonCoop batching config already converged (${COOP_CONF})"
        fi
    fi

    WANT_COOP="[Service]
Environment=GOMEMLIMIT=256MiB
CPUWeight=100
IOWeight=100
MemoryHigh=256M"
    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        COOP_RESTART="true"
        log_ok "Applied PigeonCoop GOMEMLIMIT=256MiB & QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop drop-in already converged (${COOP_DROPIN})"
    fi

    if [[ "$COOP_RESTART" == "true" ]] && systemctl is-active --quiet pigeoncoop.service 2>/dev/null; then
        systemctl restart pigeoncoop.service || true
    fi
fi

# ------------------------------------------------------------------------------
# 5. Race-Car Appliance Trim: Hailo-8L Strict Inactivity + Non-RV2 Service/Timer
#    Masking + Package/Doc/Locale/Firmware Strip + 64M MicroSD-Safe Journald
# ------------------------------------------------------------------------------
HAILO_CHANGED="false"
HAILO_LIBS_REMOVED="false"
for _stale_hailo in \
    /etc/modules-load.d/rvdk-hailo.conf \
    /etc/udev/rules.d/51-hailo-udev.rules \
    /usr/bin/hailortcli \
    /usr/local/bin/hailortcli \
    /usr/local/lib/libhailort.so* \
    /usr/local/include/hailo* \
    /usr/local/lib/cmake/HailoRT* \
    /usr/lib/firmware/hailo; do
    if [[ -e "$_stale_hailo" || -L "$_stale_hailo" ]]; then
        [[ "$_stale_hailo" == /usr/local/lib/* ]] && HAILO_LIBS_REMOVED="true"
        rm -rf "$_stale_hailo"
        HAILO_CHANGED="true"
    fi
done
[[ "$HAILO_LIBS_REMOVED" == "true" ]] && ldconfig 2>/dev/null || true

WANT_HAILO_MODPROBE="# Managed by BrakerRak (brakerbox-rv2-blackdrive.sh)
# BrakerBox-RV2:BlackDrive keeps the secondary Hailo-8L M.2 slot strictly inactive.
blacklist hailo_pci
blacklist hailo1x_pci
install hailo_pci /bin/false
install hailo1x_pci /bin/false"

if ! printf '%s\n' "$WANT_HAILO_MODPROBE" | cmp -s - "$HAILO_MODPROBE" 2>/dev/null; then
    printf '%s\n' "$WANT_HAILO_MODPROBE" | brak_atomic_write "$HAILO_MODPROBE" 0644
    HAILO_CHANGED="true"
fi

# Unbind any enumerated Hailo PCI device (vendor 0x1e60) and unload modules if active
for _pdev in /sys/bus/pci/devices/*; do
    [[ -r "${_pdev}/vendor" ]] || continue
    if [[ "$(tr -d '[:space:]' < "${_pdev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)" == "0x1e60" ]]; then
        if [[ -w "${_pdev}/driver/unbind" ]]; then
            basename "$_pdev" > "${_pdev}/driver/unbind" 2>/dev/null || true
            HAILO_CHANGED="true"
        fi
    fi
done
for _hmod in hailo_pci hailo1x_pci; do
    if grep -q "^${_hmod} " /proc/modules 2>/dev/null; then
        modprobe -r "$_hmod" 2>/dev/null || rmmod "$_hmod" 2>/dev/null || true
        HAILO_CHANGED="true"
    fi
done

if [[ "$HAILO_CHANGED" == "true" ]]; then
    udevadm control --reload-rules 2>/dev/null || true
    log_ok "Enforced strict Hailo-8L M.2 inactivity & purged leftover HailoRT artifacts"
else
    log_skip "Hailo-8L M.2 inactivity guard & runtime purge already converged"
fi

# 5a. Mask non-RV2-BlackDrive daemons & timers (NFSv4-only: no rpcbind/port 111;
#     no OrangePi boot-stall hooks, HDMI bootsplash/tty1, console keymaps, AP, or cron)
_race_mask_units=(
    dnsmasq.service
    hostapd.service
    rpcbind.socket
    rpcbind.service
    nfs-ganesha-lock.service
    orangepi-hardware-optimize.service
    orangepi-hardware-monitor.service
    orangepi-firstrun-config.service
    bootsplash-hide-when-booted.service
    bootsplash-show-on-shutdown.service
    bootsplash-ask-password-console.path
    console-setup.service
    keyboard-setup.service
    lm-sensors.service
    systemd-pstore.service
    blk-availability.service
    getty@tty1.service
    cron.service
    dpkg-db-backup.timer
    sysstat-rotate.timer
    xfs_scrub_all.timer
)
_masked_now=()
for _unit in "${_race_mask_units[@]}"; do
    _unit_state="$(systemctl is-enabled "$_unit" 2>/dev/null || true)"
    if [[ "$_unit_state" != "masked" && "$_unit_state" != "masked-runtime" ]]; then
        if systemctl list-unit-files "$_unit" >/dev/null 2>&1 || systemctl cat "$_unit" >/dev/null 2>&1; then
            systemctl stop "$_unit" >/dev/null 2>&1 || true
            systemctl mask "$_unit" >/dev/null 2>&1 || true
            _masked_now+=("$_unit")
        fi
    fi
done
if (( ${#_masked_now[@]} > 0 )); then
    log_ok "Masked non-RV2-BlackDrive units (${#_masked_now[@]}): ${_masked_now[*]}"
else
    log_skip "Non-RV2-BlackDrive services & timers already masked"
fi

_stale_cron_removed="false"
for _cf in /etc/cron.d/orangepi-updates /etc/cron.d/orangepi-truncate-logs /etc/cron.daily/orangepi-ram-logging; do
    if [[ -e "$_cf" ]]; then
        rm -f "$_cf"
        _stale_cron_removed="true"
    fi
done
if [[ "$_stale_cron_removed" == "true" ]]; then
    log_ok "Removed stale OrangePi cron hooks"
fi

# 5b. MicroSD-safe persistent journald cap (64M max)
WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=64M
SystemKeepFree=512M
RuntimeMaxUse=32M"
if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=32M >/dev/null 2>&1 || true
    log_ok "Tightened microSD-safe journald cap to 64M (${JOURNALD_DROPIN})"
else
    log_skip "MicroSD-safe journald 64M cap already converged"
fi

# 5c. Dpkg nodoc policy + non-RV2 package trim + firstboot growpart guarantee
WANT_NODOC='# Managed by BrakerRak (brakerbox-rv2-blackdrive.sh)
# Race-car appliance policy: omit docs, manpages, info, and non-English locales on microSD
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/linda/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/C*
path-include=/usr/share/locale/locale.alias'

if ! printf '%s\n' "$WANT_NODOC" | cmp -s - "$NODOC_DPKG" 2>/dev/null; then
    printf '%s\n' "$WANT_NODOC" | brak_atomic_write "$NODOC_DPKG" 0644
    log_ok "Installed dpkg race-car nodoc/locale policy (${NODOC_DPKG})"
else
    log_skip "Dpkg race-car nodoc/locale policy already converged (${NODOC_DPKG})"
fi

if command -v dpkg-query >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    # Ensure growpart (cloud-guest-utils) is present for golden-image first-boot SD expansion
    if ! command -v growpart >/dev/null 2>&1; then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends -o DPkg::Lock::Timeout=120 cloud-guest-utils
        log_ok "Installed cloud-guest-utils (growpart) for first-boot microSD expansion"
    else
        log_skip "First-boot partition expander (growpart) already installed"
    fi

    _race_purge=(
        v4l-utils hostapd dnsmasq wireless-tools isc-dhcp-client
        python3-pip man-db groff-base
        console-setup console-setup-linux keyboard-configuration xkb-data
        lm-sensors fio librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0
        binutils binutils-common binutils-riscv64-linux-gnu
    )
    _has_dkms="false"
    if command -v dkms >/dev/null 2>&1 && [[ -n "$(dkms status 2>/dev/null || true)" ]]; then
        _has_dkms="true"
    fi
    if [[ "$_has_dkms" == "false" ]]; then
        _krel="$(uname -r 2>/dev/null || true)"
        _race_purge+=(build-essential g++ gcc dpkg-dev)
        [[ -n "$_krel" ]] && _race_purge+=("linux-headers-${_krel}")
    fi

    _installed_purge=()
    for _p in "${_race_purge[@]}"; do
        if [[ "$(dpkg-query -W -f='${Status}' "$_p" 2>/dev/null || true)" == "install ok installed" ]]; then
            _installed_purge+=("$_p")
        fi
    done
    if (( ${#_installed_purge[@]} > 0 )); then
        if command -v apt-mark >/dev/null 2>&1; then
            _to_pin=()
            for _pin in \
                openssh-server network-manager netplan.io systemd-resolved \
                postgresql-18 postgresql-client-18 nfs-ganesha nfs-ganesha-vfs \
                lvm2 xfsprogs btrfs-progs nvme-cli ethtool iproute2 git curl \
                python3 zstd rsync gdisk linux-perf iperf3 smartmontools cloud-guest-utils; do
                if [[ "$(dpkg-query -W -f='${Status}' "$_pin" 2>/dev/null || true)" == "install ok installed" ]]; then
                    _to_pin+=("$_pin")
                fi
            done
            (( ${#_to_pin[@]} > 0 )) && apt-mark manual "${_to_pin[@]}" >/dev/null 2>&1 || true
        fi
        DEBIAN_FRONTEND=noninteractive apt-get purge -y -o DPkg::Lock::Timeout=120 "${_installed_purge[@]}"
        DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -o DPkg::Lock::Timeout=120 --purge
        apt-get clean
        log_ok "Purged non-RV2-BlackDrive race-car bloat packages (${#_installed_purge[@]}): ${_installed_purge[*]}"
    else
        log_skip "Non-RV2-BlackDrive bloat packages & toolchain already purged"
    fi
fi

# 5d. Strip non-English locales, docs/manpages, OrangePi factory junk, stale microSD PG
#     cluster, and non-RV2 wireless/BT/VPU/x86 firmware (strictly preserving esos.elf!)
_trim_changed="false"
if [[ -d /usr/share/locale ]]; then
    while IFS= read -r _loc; do
        [[ -n "$_loc" ]] || continue
        rm -rf "$_loc"
        _trim_changed="true"
    done < <(find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en' ! -name 'en_*' ! -name 'C' ! -name 'C.*' ! -name 'locale.alias' 2>/dev/null || true)
fi
if [[ -d /usr/share/man ]] && [[ -n "$(find /usr/share/man -mindepth 1 -maxdepth 2 -type f 2>/dev/null | head -n 1)" ]]; then
    find /usr/share/man -type f -delete 2>/dev/null || true
    _trim_changed="true"
fi
if [[ -d /usr/share/info ]] && [[ -n "$(find /usr/share/info -mindepth 1 -type f 2>/dev/null | head -n 1)" ]]; then
    find /usr/share/info -type f -delete 2>/dev/null || true
    _trim_changed="true"
fi
if [[ -d /usr/share/doc ]] && [[ -n "$(find /usr/share/doc -type f ! -name 'copyright' 2>/dev/null | head -n 1)" ]]; then
    find /usr/share/doc -type f ! -name 'copyright' -delete 2>/dev/null || true
    _trim_changed="true"
fi

for _junk in \
    /usr/local/test.mp4 \
    /opt/linux-headers-current-ky_*.deb \
    /opt/openwebui_*.deb \
    /boot/boot.bmp \
    /boot/logo.bmp \
    /usr/local/bin/create_ap \
    /usr/local/bin/blink_all_gpio \
    /usr/local/bin/test_pwm.sh \
    /usr/local/bin/spidev_test \
    /usr/local/bin/w25q64_test \
    /usr/local/bin/watchdog_test \
    /usr/local/bin/stressapptest \
    /usr/local/bin/memtester \
    /usr/local/bin/auto_login_cli.sh \
    /usr/local/bin/reset_ssh.sh \
    /root/.debug \
    /var/cache/man; do
    if [[ -e "$_junk" ]]; then
        rm -rf "$_junk"
        _trim_changed="true"
    fi
done

# Remove stale unused default PG18 cluster on microSD ONLY if live PGDATA is on /mnt/nvme_pgdata
if [[ -d /var/lib/postgresql/18/main ]]; then
    _live_pgdata="$(su - postgres -c "psql -At -c 'SHOW data_directory;'" 2>/dev/null || true)"
    if [[ "$_live_pgdata" == /mnt/nvme_pgdata/* ]]; then
        rm -rf /var/lib/postgresql/18/main
        _trim_changed="true"
    fi
fi

# Prune non-RV2-BlackDrive wireless/BT/VPU/x86/other-SoC firmware; preserve esos.elf, rtl_nic, regulatory.db*
if [[ -d /usr/lib/firmware ]]; then
    for _fw in \
        aic8800d80 ap6210 ap6212 ap6275p arm aw87xxx_acf.bin \
        BCM4345C0.hcd BCM4345C5.hcd bootsplash.orangepi brcm \
        bt_configure_pskey.ini bt_configure_rf.ini clm_syn43711a0.blob \
        dvb-* edid ene-ub6250 fw_bcm* fw_syn* hailo imx intel iwlwifi-* \
        mediatek meson mt76* nvram_ap* rkwifi rockchip rt2870.bin \
        RTL8192SU rtl_bt rtlbt rtlwifi rtw88 rtw89 s5p-mfc-v8.fw sdma \
        SYN43711A0.hcd ti-connectivity uwe5621ds v4l-coda960-* vpu \
        wcnmodem.bin wifi_* xr819; do
        for _fw_path in /usr/lib/firmware/${_fw}; do
            if [[ -e "$_fw_path" || -L "$_fw_path" ]]; then
                rm -rf "$_fw_path"
                _trim_changed="true"
            fi
        done
    done
fi

if [[ "$_trim_changed" == "true" ]]; then
    log_ok "Completed race-car disk trim (locales, docs, manpages, factory media, non-RV2 firmware; esos.elf preserved)"
else
    log_skip "Race-car disk trim (locales, docs, factory junk, non-RV2 firmware) already converged"
fi

# ------------------------------------------------------------------------------
# 6. x1_emac GRO=off + Cluster-1 IRQ/RPS Isolation (IRQ=7, RPS=70) + L4 tc QoS
#    Ordered AFTER spacemit-k1-irq-affinity.service so Cluster-1 isolation persists.
# ------------------------------------------------------------------------------
read -r -d '' WANT_NET_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-RV2:BlackDrive x1_emac GRO=off, Cluster-1 IRQ/RPS & L4 QoS
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in end0 eth0 enp1s0; do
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

# Disable GRO on x1_emac: prevents software do_csum from saturating the single NAPI hart
# before RPS can fan RX packets across Cluster 1 (+31.5% TX / +101% bidir RX vs GRO=on).
if command -v ethtool >/dev/null 2>&1; then
    ethtool -K "$NIC" gro off 2>/dev/null || true
fi

# Steer end0 PLIC IRQ to CPU 7 (Cluster 1) away from CPU 0 (Cluster 0 NVMe MSI)
while IFS= read -r irq_num; do
    [[ -n "$irq_num" && -w "/proc/irq/${irq_num}/smp_affinity_list" ]] || continue
    printf '7' > "/proc/irq/${irq_num}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$0 ~ nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# Intra-Cluster-1 RPS (0x70 = CPUs 4,5,6 sharing 512 KB L2_1 with CPU 7; 84x fewer
# retransmits than cross-cluster 0x7e while keeping Cluster 0 L2_0 clean for NVMe)
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && printf '70' > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && printf '32768' > "$rfc" 2>/dev/null || true
done
[[ -w /proc/sys/net/core/rps_sock_flow_entries ]] && printf '32768' > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true

# Layer-4 Egress QoS: VIP class 1:10 (PG :5432, MQTT :1883, SSH :22) preempts bulk NFS (:2049)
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

WANT_NET_UNIT='[Unit]
Description=DREW-V Labs BrakerBox-RV2:BlackDrive x1_emac GRO=off, Cluster-1 IRQ/RPS & L4 QoS
After=network-online.target multi-user.target spacemit-k1-irq-affinity.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-rv2-net-tune.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target'

NET_DIRTY="false"
if ! printf '%s\n' "$WANT_NET_SH" | cmp -s - "$NET_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_NET_SH" | brak_atomic_write "$NET_SCRIPT" 0755
    NET_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_NET_UNIT" | cmp -s - "$NET_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_NET_UNIT" | brak_atomic_write "$NET_SERVICE" 0644
    NET_DIRTY="true"
fi
if [[ "$NET_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-rv2-net-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-rv2-net-tune.service >/dev/null
    systemctl restart brakerbox-rv2-net-tune.service
    log_ok "Converged RV2:BlackDrive x1_emac GRO=off, Cluster-1 IRQ/RPS & L4 tc QoS (brakerbox-rv2-net-tune.service)"
else
    log_skip "RV2:BlackDrive L4 tc QoS & Cluster-1 IRQ/RPS service already converged"
fi

log_ok "BrakerBox-RV2:BlackDrive Edition DeepTune converged."
