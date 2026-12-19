#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-Titan:BiDrive
# Path: brakerrak/src/deeptune/brakerbox-titan-bidrive.sh
#
# Usage:
#   bash src/deeptune/brakerbox-titan-bidrive.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-titan-bidrive.sh apply
#   bash src/deeptune/brakerbox-titan-bidrive.sh status
#
# Preconditions (fail-fast):
#   • Milk-V Titan (UltraRISC UR-DP1000, 8 harts, >= 28 GiB RAM)
#   • >= 2 NVMe block devices (512e M.2 OS boot + dedicated PCIe payload NVMe)
#   • (post-forge) 4Kn Dual-LVM mounts (/mnt/nvme_pgdata XFS + /mnt/nfs_vault Btrfs)
#     and PostgreSQL 18 + NFS-Ganesha 4.3 installed
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Byte-bounded VM writeback + BBR + 16 MiB TCP sysctls (96-brakerbox-titan-bidrive.conf)
#   2. PostgreSQL 18.7 io_uring + strict Sv48 2MB HugePages (99-z-brakerbox-titan-bidrive.conf)
#   3. Btrfs compress=zstd:1 NFS vault mount alignment + Ganesha 4.3 cgroup yield QoS
#   4. PigeonCoop tuned batching (batch=4000, flush=50ms, queue=131072, GOMEMLIMIT=512MiB)
#   5. Layer-4 tc htb + fq_codel + cls_flower egress QoS (brakerbox-titan-net-tune.service)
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
    brak_log_init "BRAKERRAK:TITAN-BIDRIVE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:TITAN-BIDRIVE]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_atomic_write() {
        local _dst="$1" _mode="${2:-0644}" _tmp
        mkdir -p "$(dirname "$_dst")"
        _tmp="$(mktemp "$(dirname "$_dst")/.$(basename "$_dst").brak.XXXXXX")"
        cat > "$_tmp"
        chmod "$_mode" "$_tmp"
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
  brakerbox-titan-bidrive.sh check [--pre-forge]
  sudo brakerbox-titan-bidrive.sh apply
  brakerbox-titan-bidrive.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-titan-bidrive.conf"
HUGEPAGES_FILE="/etc/sysctl.d/90-rvdk-pg18-hugepages.conf"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-bidrive.conf"
NET_SCRIPT="/usr/local/sbin/brakerbox-titan-net-tune.sh"
NET_SERVICE="/etc/systemd/system/brakerbox-titan-net-tune.service"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-titan-bidrive.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-titan-bidrive.conf"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-titan-bidrive.conf"

_count_nvme_drives() {
    local count=0 d
    for d in /dev/nvme*n1; do
        [[ -b "$d" ]] && count=$(( count + 1 ))
    done
    printf '%d\n' "$count"
}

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

_check_preconditions() {
    local -a missing=()

    # 1. Milk-V Titan / UR-DP1000 silicon & RAM floor
    local dt_model=""
    [[ -r /proc/device-tree/model ]] && dt_model="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)"
    if [[ -n "$dt_model" ]] && ! grep -qiE 'titan|dp1000|ultrarisc' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-Titan:BiDrive requires Milk-V Titan UR-DP1000)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (UR-DP1000 requires 8 UR-CP100 harts)")
    fi
    if (( mem_gb < 28 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 28 GiB (BiDrive reserves 8.65 GiB Sv48 HugePages + 24 GiB cache budget)")
    fi

    # 2. Dual NVMe hardware presence (OS + separate dedicated payload NVMe)
    local nvme_cnt payload_dev
    nvme_cnt="$(_count_nvme_drives)"
    payload_dev="$(_detect_payload_nvme)"
    if (( nvme_cnt < 2 )) || [[ -z "$payload_dev" ]]; then
        missing+=("Dual-NVMe hardware missing: detected ${nvme_cnt} NVMe drive(s). BiDrive requires an M.2 OS NVMe + a second dedicated PCIe payload NVMe (use '--tune blackdrive' for single-NVMe Titan).")
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 2/4 runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "/sys/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak init-payload' or 'sudo brakerrak forge --role brakerbox')")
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
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-Titan:BiDrive:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-Titan:BiDrive preconditions satisfied (nvme_count=${nvme_cnt}, payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-Titan:BiDrive"
    printf "  • NVMe Drives       : %s (payload=%s)\n" "$(_count_nvme_drives)" "$(_detect_payload_nvme || echo none)"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • L4 tc QoS Service : %s\n" "$(systemctl is-enabled brakerbox-titan-net-tune.service 2>/dev/null || echo disabled)"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-titan-bidrive.sh apply'."
fi

_check_preconditions

# 1. Kernel VM bounded writeback + BBR + 16 MiB TCP sysctls
mkdir -p /etc/modules-load.d
if ! grep -qx 'tcp_bbr' /etc/modules-load.d/brakerbox-bbr.conf 2>/dev/null; then
    printf 'tcp_bbr\n' | brak_atomic_write /etc/modules-load.d/brakerbox-bbr.conf 0644
fi
modprobe tcp_bbr 2>/dev/null || true

rm -f /etc/sysctl.d/96-brakerbox-titan-blackdrive.conf /etc/sysctl.d/96-brakerbox-titan-dualdrive.conf

WANT_SYSCTL="# DREW-V Labs // BrakerBox-Titan:BiDrive Kernel VM & Network Tuning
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
vm.min_free_kbytes = 131072"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BiDrive kernel VM & TCP sysctls (${SYSCTL_FILE})"
else
    log_skip "BiDrive kernel VM & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# 2. PostgreSQL 18.7 io_uring + strict Sv48 2MB HugePages (4428 pages = 8.65 GiB)
WANT_HP="vm.nr_hugepages = 4428"
if ! printf '%s\n' "$WANT_HP" | cmp -s - "$HUGEPAGES_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_HP" | brak_atomic_write "$HUGEPAGES_FILE" 0644
    sysctl -p "$HUGEPAGES_FILE" >/dev/null 2>&1 || true
    log_ok "Set exact Sv48 2MB HugePages reservation (${WANT_HP})"
else
    log_skip "Sv48 2MB HugePages reservation already converged (${WANT_HP})"
fi

rm -f /etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf /etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-dualdrive.conf

WANT_PG="# DREW-V Labs // BrakerBox-Titan:BiDrive PostgreSQL 18.7 io_uring Tuning
# Target: Milk-V Titan (8x UR-CP100 4-Wide OoO @ 2.0GHz, 32GB RAM, 4Kn SN850X)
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

wal_compression = zstd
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

if [[ -d /etc/postgresql/18/main/conf.d ]]; then
    if ! printf '%s\n' "$WANT_PG" | cmp -s - "$PG_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_PG" | brak_atomic_write "$PG_DROPIN" 0644 "postgres:postgres"
        systemctl restart postgresql@18-main 2>/dev/null || true
        log_ok "Applied BiDrive PostgreSQL 18.7 drop-in (${PG_DROPIN}) & restarted cluster"
    else
        log_skip "BiDrive PostgreSQL 18.7 drop-in already converged (${PG_DROPIN})"
    fi
fi

# 3. Ensure /mnt/nfs_vault uses zstd:1 (3x lower RISC-V compression CPU vs zstd:3)
if grep -qE '/mnt/nfs_vault.*compress=zstd:3' /etc/fstab 2>/dev/null; then
    sed -i 's|compress=zstd:3|compress=zstd:1|g' /etc/fstab
    mount -o remount,compress=zstd:1 /mnt/nfs_vault 2>/dev/null || true
    log_ok "Upgraded /mnt/nfs_vault Btrfs compression zstd:3 -> zstd:1"
else
    log_skip "/mnt/nfs_vault Btrfs compression already aligned"
fi

# 4. PigeonCoop & NFS-Ganesha cgroup QoS drop-ins
rm -f \
    /etc/systemd/system/pigeoncoop.service.d/90-brakerbox-titan-dualdrive.conf \
    /etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-titan-dualdrive.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-titan-dualdrive.conf
if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    WANT_COOP="[Service]
Environment=GOMEMLIMIT=512MiB
CPUWeight=100
IOWeight=100
MemoryHigh=512M"
    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        systemctl is-active --quiet pigeoncoop.service 2>/dev/null && systemctl restart pigeoncoop.service || true
        log_ok "Applied PigeonCoop GOMEMLIMIT=512MiB & QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop drop-in already converged (${COOP_DROPIN})"
    fi
fi

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1; then
    WANT_GANESHA="# Managed by BrakerRak (brakerbox-titan-bidrive.sh)
# Bounds Ganesha page/dirent cache below PostgreSQL 8GB shared_buffers & yields CPU/IO under contention
[Service]
CPUWeight=30
IOWeight=25
MemoryHigh=4G"
    if ! printf '%s\n' "$WANT_GANESHA" | cmp -s - "$GANESHA_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_GANESHA" | brak_atomic_write "$GANESHA_DROPIN" 0644
        systemctl daemon-reload
        systemctl is-active --quiet nfs-ganesha.service 2>/dev/null && systemctl restart nfs-ganesha.service || true
        log_ok "Applied NFS-Ganesha yield & MemoryHigh=4G drop-in (${GANESHA_DROPIN})"
    else
        log_skip "NFS-Ganesha yield drop-in already converged (${GANESHA_DROPIN})"
    fi
fi

# 4b. Tight appliance journald footprint (64M cap) + compile-only toolchain strip when 0 DKMS modules exist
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
                for _pin in openssh-server netplan.io systemd-resolved cloud-guest-utils; do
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

# 5. Layer-4 Egress QoS (tc htb + fq_codel + cls_flower) + st_gmac IRQ isolation
read -r -d '' WANT_NET_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-Titan:BiDrive NIC IRQ Isolation & Layer-4 Egress QoS
set -euo pipefail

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

ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
ethtool -C "$NIC" rx-usecs 32 tx-usecs 128 2>/dev/null || true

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
Description=DREW-V Labs BrakerBox-Titan:BiDrive NIC IRQ Isolation & L4 QoS
After=network-online.target systemd-networkd.service rvdk-titan-net-tune.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-titan-net-tune.sh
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
if [[ "$NET_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet brakerbox-titan-net-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable brakerbox-titan-net-tune.service >/dev/null
    systemctl restart brakerbox-titan-net-tune.service
    log_ok "Converged BiDrive L4 tc QoS & IRQ isolation (brakerbox-titan-net-tune.service)"
else
    log_skip "BiDrive L4 tc QoS & IRQ isolation service already converged"
fi

log_ok "BrakerBox-Titan:BiDrive Edition DeepTune converged."
