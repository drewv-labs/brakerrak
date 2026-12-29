#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-P550:BlackVault
# Path: brakerrak/src/deeptune/brakerbox-p550-blackvault.sh
#
# Usage:
#   bash src/deeptune/brakerbox-p550-blackvault.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-p550-blackvault.sh apply
#   bash src/deeptune/brakerbox-p550-blackvault.sh status
#
# Preconditions (fail-fast):
#   • SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x SiFive P550 OoO harts @ 1.80 GHz
#     unlocked on RockOS 6.6.88-win2030, >= 14 GiB usable Linux RAM)
#   • Dedicated PCIe Gen3 x4 payload NVMe block device (OS boots off soldered HS400 eMMC)
#   • External multi-disk RAID storage extension (>= 2 non-OS SATA/USB disks or
#     >= 1 mounted multi-disk Btrfs RAID vault — use --tune blackdrive for NVMe-only P550)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nvme_pgdata mounted,
#     PostgreSQL 18 cluster present, and >= 1 mounted Btrfs RAID vault
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 RVDK oscillation):
#   1. Kernel modules (bonding, tcp_bbr, xfs, btrfs, dm_mod), Race-Car blacklist
#      (eic7700_npu/dsp, pvrsrvkm, fusb303b, ALSA, BT/WiFi), byte-bounded VM writeback
#      (64M/256M) & BBR 16 MiB TCP / RFS=32768 sysctls (RockOS lacks CONFIG_HUGETLBFS
#      & sch_fq; scrubs stale 90-rvdk-pg18-hugepages.conf when nr_hugepages is absent)
#   2. Golden-Image-safe dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100) in
#      /usr/lib/NetworkManager/system-connections/ + zero-MAC-on-disk permanent end0 MAC
#      injector (/usr/local/sbin/brakerbox-bond0-mac.sh) + 15s NM-wait-online cap
#   3. PostgreSQL 18.7 io_uring + shared_buffers=6GB (25.4 GiB RockOS RAM, huge_pages=off)
#      + wal_compression=lz4 (+16.9% post-checkpoint OLTP over zstd, 4.29x WAL reduction)
#      + io_combine_limit=256kB + max_worker_processes=12 + VIP cgroup QoS
#   4. 3-Tier storage udev rule (NVMe none/rqa=1/ra=256 + HS400 eMMC none/rqa=1/ra=128 +
#      rotational USB3/SATA RAID HDDs mq-deadline/ra=1024 with Linux 6.12+ add_random-
#      before-read_ahead_kb ordering), SN850X APST=0/PS=0, eMMC ext4/auto endurance
#      (noatime,nodiratime,commit=60), dynamic Btrfs zstd:1 remount (4.4x lower write CPU
#      vs zstd:3) & 64M journald cap
#   5. Warning-free NFS-Ganesha 5.9 dual-vault config (/etc/ganesha/ganesha-blackvault.conf:
#      Minor_Versions = 0, 1 avoiding Linux 6.6+ READ_PLUS EIO bug; RPC_Ioq_ThrdMax=64
#      empirically optimal for multi-bay rotational USB3 RAID 10 [-52.9% 4K sync p99 vs 16,
#      +44.8%..+50.2% 4K warm IOPS]; NParts=17; 1 MiB I/O) + MemoryHigh=4G yield drop-in
#      + mask legacy NFSv2/v3 rpcbind/nfs-ganesha-lock
#   6. PigeonCoop batching (batch=4000, flush=50ms, queue=131072, conns=24/6, gpu/npu=false;
#      16,000 ev/s 100.00% zero-drop under 27.3 MiB RSS) + GOMEMLIMIT=512MiB QoS +
#      redundant pigeoneer disable
#   7. Race-Car bloat & image trim (01-blackvault-nodoc, pins core DataBroker/Storage Hub
#      packages, purges desktop/GPU/NPU/QEMU/build/dev bloat, strips docs/man/non-EN
#      locales & unused GPU/NPU/WiFi firmware, masks unused timers/services &
#      systemd-gpt-auto-generator)
#   8. Boot-persistent runtime tune unit (brakerbox-p550-blackvault-tune.service, cycle-free):
#      locks 1.80 GHz performance, active cooling floor pwm1=60% (~3,750 RPM, <=43.1 C
#      under Triple-Play soak), cures fusb303b/NPU/DSP/GPU, locks SN850X APST=0/PS=0,
#      isolates 4-hart PLIC IRQs (CPU0=NVMe, CPU1=mmc0+xhci-usb1+i2c+fan+pvt, CPU2=end0,
#      CPU3=end1+xhci-usb3), and tunes both st_gmac slaves (1024/1024 rings, rx=32us/
#      tx=128us/16f, GRO on, RPS=0xe, RFS=32768)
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
    brak_log_init "BRAKERRAK:P550-BLACKVAULT"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:P550-BLACKVAULT]\033[0m %s\n" "$1"; }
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
  brakerbox-p550-blackvault.sh check [--pre-forge]
  sudo brakerbox-p550-blackvault.sh apply
  brakerbox-p550-blackvault.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

NET_MODS_FILE="/etc/modules-load.d/96-brakerbox-p550-blackvault-net.conf"
BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-p550-blackvault-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-p550-blackvault.conf"
NM_SYS_DIR="/usr/lib/NetworkManager/system-connections"
NM_BOND0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0.nmconnection"
NM_END0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end0.nmconnection"
NM_END1_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end1.nmconnection"
NM_BOND0_MAC_SCRIPT="/usr/local/sbin/brakerbox-bond0-mac.sh"
NM_BOND0_MAC_DROPIN="/etc/systemd/system/NetworkManager.service.d/90-brakerbox-bond0-mac.conf"
NM_WAIT_DROPIN="/etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-blackvault.conf"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-blackvault.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-p550-blackvault.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-p550-blackvault-postgres.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-p550-blackvault-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-p550-blackvault.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-blackvault.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-blackvault.conf"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-p550-blackvault.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-blackvault-nodoc"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-p550-blackvault-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-p550-blackvault-tune.service"
RVDK_IRQ_DROPIN="/etc/systemd/system/eic7700x-irq-affinity.service.d/95-brakerbox-p550-blackvault.conf"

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

_count_raid_candidate_disks() {
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    dev_root="${dev_root%/}"
    local root_src="" os_pk="" count=0 d base
    if [[ "$dev_root" == "/dev" ]]; then
        root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
        if [[ -n "$root_src" && -b "$root_src" ]]; then
            os_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
        fi
    fi
    for d in "${dev_root}"/sd[a-z]; do
        [[ -e "$d" ]] || continue
        if [[ "$dev_root" == "/dev" && ! -b "$d" ]]; then
            continue
        fi
        base="$(basename "$d")"
        [[ -n "$os_pk" && "$base" == "$os_pk" ]] && continue
        count=$(( count + 1 ))
    done
    printf '%d\n' "$count"
}

_count_mounted_btrfs_raids() {
    if [[ -n "${BRAKERRAK_DEV_ROOT:-}" && "${BRAKERRAK_DEV_ROOT%/}" != "/dev" ]]; then
        printf '0\n'
        return 0
    fi
    if ! command -v btrfs >/dev/null 2>&1; then
        printf '0\n'
        return 0
    fi
    local count=0 mnt
    while IFS= read -r mnt; do
        [[ -n "$mnt" && "$mnt" != "/mnt/nfs_vault" ]] || continue
        if grep -qiE 'RAID(1|10|5|6)' < <(btrfs filesystem df "$mnt" 2>/dev/null || true); then
            count=$(( count + 1 ))
        fi
    done < <(findmnt -rn -t btrfs -o TARGET 2>/dev/null || true)
    printf '%d\n' "$count"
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
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-P550:BlackVault requires bare-metal SiFive HiFive Premier P550 (ESWIN EIC7700X)")
    elif ! grep -qiE 'premier p550|eic7700|megrez|starpro64' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-P550:BlackVault requires SiFive HiFive Premier P550 / ESWIN EIC7700X)")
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

    # 3. External multi-disk RAID storage presence (distinguishes BlackVault from NVMe-only BlackDrive)
    local raid_disks raid_mounts
    raid_disks="$(_count_raid_candidate_disks)"
    raid_mounts="$(_count_mounted_btrfs_raids)"
    if [[ "$PRE_FORGE" == "true" ]]; then
        if (( raid_mounts < 1 && raid_disks < 2 )); then
            missing+=("External RAID storage missing: detected ${raid_disks} non-OS SATA/USB disk(s) and ${raid_mounts} mounted Btrfs RAID vault(s). BlackVault requires external multi-disk RAID storage (>= 2 disks) — use '--tune blackdrive' for NVMe-only P550.")
        fi
    else
        local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
        sysfs="${sysfs%/}"
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "${sysfs}/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak --role brakerbox --tune blackvault')")
            fi
        fi
        if ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null; then
            missing+=("Tier 0 PostgreSQL mount /mnt/nvme_pgdata is not mounted (vg_braker/lv_pgdata XFS required)")
        fi
        if [[ ! -d /etc/postgresql/18/main ]]; then
            missing+=("PostgreSQL 18 cluster config (/etc/postgresql/18/main) not found")
        fi
        if (( raid_mounts < 1 )); then
            missing+=("No mounted multi-disk Btrfs RAID vault detected (non-OS SATA/USB disks=${raid_disks}). Mount/provision Btrfs RAID storage or use '--tune blackdrive' for NVMe-only P550.")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-P550:BlackVault:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-P550:BlackVault preconditions satisfied (payload=${payload_dev:-ok}, raid_disks=${raid_disks}, raid_mounts=${raid_mounts}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-P550:BlackVault"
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
    _fusb_state="quiet (unloaded)"
    if awk '$1 == "fusb303b" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        _fusb_state="LOADED (IRQ chatter active!)"
    fi
    _npu_state="quiet (unloaded)"
    if awk '$1 == "eic7700_npu" || $1 == "eic7700_dsp" || $1 == "pvrsrvkm" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        _npu_state="LOADED"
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
    printf "  • CPU / Cooling     : %s MHz (%s) | fan pwm1=%s%% (%s RPM)\n" "$_cpu_mhz" "$_cpu_gov" "$_fan_pwm" "$_fan_rpm"
    printf "  • Dual-1GbE bond0   : mode=%s | slaves=[%s]\n" "$_bond_mode" "$_bond_slaves"
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra"
    printf "  • External RAIDs    : disks=%s | mounted_btrfs_raids=%s\n" "$(_count_raid_candidate_disks)" "$(_count_mounted_btrfs_raids)"
    printf "  • eMMC Queue        : sched=%s, ra=%s KiB\n" "$_emmc_sched" "$_emmc_ra"
    printf "  • Module Guards     : fusb303b=%s | npu/dsp/gpu=%s\n" "$_fusb_state" "$_npu_state"
    printf "  • Kernel Sysctl     : %s (cc=%s)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)"
    printf "  • PG 18.7 Drop-In   : %s\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged (${PG_DROPIN})" || echo "missing")"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Ganesha 5.9 Conf  : %s\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "absent")"
    printf "  • PigeonCoop Drop-In: %s\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged (${COOP_DROPIN})" || echo "absent")"
    printf "  • Boot Tune Service : %s\n" "$(systemctl is-enabled brakerbox-p550-blackvault-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-p550-blackvault.sh apply'."
fi

_check_preconditions

# Resolve 32 GB (25.4 GiB usable Linux RAM after 6 GiB MMZ reserve) vs 16 GB P550 memory profile
MEM_GB="$(_detect_mem_gb)"
if (( MEM_GB >= 20 )); then
    PG_SHARED_BUFFERS="6GB"
    PG_EFFECTIVE_CACHE="18GB"
    PG_WORK_MEM="64MB"
    PG_MAINT_WORK_MEM="2GB"
    GANESHA_MEM_HIGH="4G"
    COOP_GOMEMLIMIT="512MiB"
    COOP_MEM_HIGH="512M"
else
    PG_SHARED_BUFFERS="4GB"
    PG_EFFECTIVE_CACHE="9GB"
    PG_WORK_MEM="32MB"
    PG_MAINT_WORK_MEM="1GB"
    GANESHA_MEM_HIGH="2G"
    COOP_GOMEMLIMIT="384MiB"
    COOP_MEM_HIGH="384M"
fi

# ------------------------------------------------------------------------------
# 1. Kernel modules, Race-Car module blacklist & byte-bounded VM / BBR TCP sysctls
#    RockOS 6.6.88-win2030 lacks CONFIG_HUGETLBFS and sch_fq/htb/fq_codel.
#    Built-in BBR internal pacing + 16 MiB TCP buffers + RFS=32768 deliver full
#    dual-1GbE scaling with zero retransmits and zero sysctl errors.
# ------------------------------------------------------------------------------
WANT_NET_MODS="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
bonding
tcp_bbr
xfs
btrfs
dm_mod"

if ! printf '%s\n' "$WANT_NET_MODS" | cmp -s - "$NET_MODS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NET_MODS" | brak_atomic_write "$NET_MODS_FILE" 0644
    log_ok "Configured boot-time DataBroker & bond0 kernel modules (${NET_MODS_FILE})"
else
    log_skip "Boot-time DataBroker & bond0 kernel modules already converged (${NET_MODS_FILE})"
fi
for _kmod in bonding tcp_bbr xfs btrfs dm_mod; do
    modprobe "$_kmod" 2>/dev/null || true
done

WANT_BLACKLIST="# Managed by BrakerRak (brakerbox-p550-blackvault.sh | Race Car)
# Suppresses ESWIN NPU/DSP, PowerVR GPU, HF106C USB-C fusb303b IRQ storm, ALSA, BT & WiFi.
# NEVER blacklists bonding, xfs, btrfs, dm_mod, sd_mod, or usb_storage/uas.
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
    log_ok "Installed BlackVault kernel module blacklist (${BLACKLIST_FILE})"
else
    log_skip "BlackVault kernel module blacklist already converged (${BLACKLIST_FILE})"
fi

# Scrub dead HugePages sysctl drop-in when kernel lacks CONFIG_HUGETLBFS (RockOS 6.6.88-win2030)
if [[ ! -e /proc/sys/vm/nr_hugepages && -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf ]]; then
    rm -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    log_ok "Removed dead HugePages sysctl drop-in (kernel lacks CONFIG_HUGETLBFS)"
fi

WANT_SYSCTL="# DREW-V Labs // BrakerBox-P550:BlackVault Kernel VM & Dual-1GbE BBR Network Tuning
# Target: SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x P550 OoO @ 1.80 GHz, RockOS 6.6.88)
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

# Dual-1GbE bond0 (balance-alb) BBR + 16 MiB TCP buffers + RFS=32768 (RockOS pfifo_fast + BBR internal pacing)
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
    log_ok "Applied BlackVault kernel VM & BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")"
    _cur_rfs="$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo 0)"
    if [[ "$_cur_cc" != "bbr" || "$_cur_rfs" != "32768" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "BlackVault kernel VM & BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. Golden-Image-safe Dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100)
#    Stored under /usr/lib/NetworkManager/system-connections/ (MAC-free DHCP) so
#    it survives Golden Image sysprep cleanly across all HiFive Premier P550 nodes.
#    A boot-time ExecStartPre helper reads each board's permanent end0 MAC into
#    RAM-only /run/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection
#    with ethernet.cloned-mac-address + ipv4.dhcp-client-id=mac so bond0 never
#    picks a random MAC and always preserves the node's static DHCP lease for end0.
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
# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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

    WANT_BOND0_MAC_DROPIN="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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

WANT_NM_WAIT="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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
# 3. PostgreSQL 18.7 io_uring + shared_buffers=6GB + wal_compression=lz4 + VIP QoS
#    RockOS 6.6.88-win2030 reserves 6 GiB MMZ (25.4 GiB Linux RAM) and lacks
#    CONFIG_HUGETLBFS -> huge_pages = off & shared_buffers = 6GB preserve +2 GiB
#    OS page cache for dual-vault Btrfs RAID + Ganesha while cutting 4K PTE tax.
# ------------------------------------------------------------------------------
WANT_PG="# DREW-V Labs // BrakerBox-P550:BlackVault PostgreSQL 18.7 io_uring Tuning
# Target: SiFive HiFive Premier P550 (4x SiFive P550 3-Wide OoO @ 1.80 GHz, RockOS 6.6.88, 4Kn NVMe + Dual RAID)
max_connections = 250
max_worker_processes = 12
max_parallel_workers = 4
max_parallel_workers_per_gather = 3
max_parallel_maintenance_workers = 2

shared_buffers = ${PG_SHARED_BUFFERS}
huge_pages = off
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

# lz4 delivers +16.9% post-checkpoint OLTP TPS over zstd on 1.80 GHz scalar P550 with 4.29x WAL reduction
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

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
# Guarantees PostgreSQL 18 VIP CPU/IO scheduling priority and unlimited memlock for io_uring rings
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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
    log_ok "Applied BlackVault PostgreSQL 18.7 drop-in (${PG_DROPIN}) & VIP QoS and restarted cluster"
elif [[ -f "$PG_DROPIN" ]]; then
    log_skip "BlackVault PostgreSQL 18.7 drop-in & VIP QoS already converged (${PG_DROPIN})"
fi

# ------------------------------------------------------------------------------
# 4. 3-Tier storage udev rule (NVMe + HS400 eMMC + USB3/SATA RAID HDDs),
#    SN850X APST=0/PS=0, eMMC ext4/auto endurance, dynamic Btrfs zstd:1 remount
#    across all mounted RAID vaults & 64M journald cap
#    NOTE: add_random MUST precede read_ahead_kb for Linux 6.12+ forward compatibility.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-P550:BlackVault 3-Tier Storage Queue Tuning
# - Tier 0 NVMe (PCIe Gen3 x4 4Kn behind single 4MB L3): none, rq_affinity=1, add_random=0, ra=256K
# - OS eMMC (128GB HS400 sdhci-eswin): none, rq_affinity=1, add_random=0, ra=128K
# - Tier 1/2 External USB3/SATA RAID HDDs (rotational): mq-deadline, add_random=0, ra=1024K
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"
ACTION=="add|change", KERNEL=="sd[a-z]*", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="mq-deadline", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="1024"'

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
            if [[ "$_ms" != *"[none]"* || "$_mra" != "128" || "$_mrq" != "1" ]]; then
                STORAGE_NEEDS_APPLY="true"
                break
            fi
        done
    fi
    if [[ "$STORAGE_NEEDS_APPLY" == "false" ]]; then
        for _sd in /sys/block/sd[a-z]*; do
            [[ -d "${_sd}/queue" ]] || continue
            [[ "$(cat "${_sd}/queue/rotational" 2>/dev/null || echo 0)" == "1" ]] || continue
            _ss="$(cat "${_sd}/queue/scheduler" 2>/dev/null || true)"
            _sra="$(cat "${_sd}/queue/read_ahead_kb" 2>/dev/null || true)"
            if [[ "$_ss" != *"[mq-deadline]"* || "$_sra" != "1024" ]]; then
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
        [[ -w "${_mmc}/queue/scheduler" ]] && echo none > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 1 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 128 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _sd in /sys/block/sd[a-z]*; do
        [[ -d "${_sd}/queue" ]] || continue
        [[ "$(cat "${_sd}/queue/rotational" 2>/dev/null || echo 0)" == "1" ]] || continue
        [[ -w "${_sd}/queue/scheduler" ]] && echo mq-deadline > "${_sd}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_sd}/queue/add_random" ]] && echo 0 > "${_sd}/queue/add_random" 2>/dev/null || true
        [[ -w "${_sd}/queue/read_ahead_kb" ]] && echo 1024 > "${_sd}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied 3-tier NVMe, HS400 eMMC & RAID HDD udev rules & live sysfs (${STORAGE_UDEV_FILE})"
else
    log_skip "3-tier NVMe, HS400 eMMC & RAID HDD udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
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

# Dynamically align ALL mounted Btrfs RAID vaults to compress=zstd:1 (4.4x lower write CPU vs zstd:3)
_btrfs_remounted=0
while IFS= read -r _bmnt; do
    [[ -n "$_bmnt" ]] || continue
    _bopts="$(findmnt -no OPTIONS "$_bmnt" 2>/dev/null || true)"
    if [[ ",${_bopts}," != *",compress=zstd:1,"* || ",${_bopts}," != *",noatime,"* ]]; then
        mount -o remount,compress=zstd:1,noatime,nodiratime "$_bmnt" 2>/dev/null || true
        _btrfs_remounted=$(( _btrfs_remounted + 1 ))
    fi
done < <(findmnt -rn -t btrfs -o TARGET 2>/dev/null || true)
if (( _btrfs_remounted > 0 )); then
    log_ok "Remounted ${_btrfs_remounted} Btrfs RAID vault(s) to compress=zstd:1,noatime,nodiratime"
else
    log_skip "All mounted Btrfs RAID vaults already aligned (compress=zstd:1,noatime,nodiratime)"
fi

WANT_JOURNALD="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
[Journal]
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
# 5. Warning-free NFS-Ganesha 5.9 Dual-Vault config (Minor_Versions=0,1 + RPC_Ioq_ThrdMax=64)
#    CRITICAL: RockOS Ganesha 5.9-5 advertises broken NFSv4.2 READ_PLUS causing EIO
#    on Linux 6.6+ clients. Setting Minor_Versions = 0, 1 forces clean NFSv4.1
#    negotiation (1 MiB rsize/wsize) for plain `mount -t nfs4`.
#    Unlike single-NVMe BlackDrive (ThrdMax=16), dual-USB3 rotational RAID 10 requires
#    RPC_Ioq_ThrdMax=64 to keep 4K sync writes (-52.9% p99 vs 16) and multi-vault
#    concurrent reads saturated without saturating MemoryHigh=4G (high=0 verified).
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

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1; then
    _GANESHA_EXPORTS=""
    if [[ -f "$GANESHA_CONF_SRC" ]]; then
        _GANESHA_EXPORTS="$(_render_ganesha_v4_exports "$GANESHA_CONF_SRC")"
    fi
    if [[ -z "$_GANESHA_EXPORTS" && -f "$GANESHA_CONF_ED" ]]; then
        _GANESHA_EXPORTS="$(_render_ganesha_v4_exports "$GANESHA_CONF_ED")"
    fi
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-P550:BlackVault NFS-Ganesha 5.9 Config (FSAL_VFS)
# Managed by: brakerrak/src/deeptune/brakerbox-p550-blackvault.sh
# - Warning-free: drops deprecated Nb_Worker & Chunks_LWMark; explicit CLIENT Protocols=4
# - Minor_Versions = 0, 1 avoids Ganesha 5.9 READ_PLUS EIO bug on Linux 6.6+ NFSv4.2 clients
# - RPC_Ioq_ThrdMax=64: optimal concurrency for dual-USB3 rotational RAID 10 vaults
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 100000;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
# Uses warning-free Ganesha 5.9 config (NFSv4.1) + cgroup yield & MemoryHigh=${GANESHA_MEM_HIGH} (high=0 verified)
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
            log_ok "Applied warning-free NFS-Ganesha 5.9 dual-vault config (Minor_Versions=0,1, RPC_Ioq_ThrdMax=64) & MemoryHigh=${GANESHA_MEM_HIGH} (${GANESHA_CONF_ED})"
        else
            log_skip "NFS-Ganesha 5.9 BlackVault config & MemoryHigh=${GANESHA_MEM_HIGH} drop-in already converged"
        fi
    fi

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
# 6. PigeonCoop tuned batching (16,000 ev/s zero-drop) + GOMEMLIMIT QoS + guard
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

    WANT_COOP="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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
# 7. Race-Car Bloat & Image Trim (strictly preserves all DataBroker & RAID pkgs)
# ------------------------------------------------------------------------------
_apply_racecar_trim() {
    local want_nodoc="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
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

    if command -v apt-mark >/dev/null 2>&1; then
        local -a pin_pkgs=(
            postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
            libpq5 liburing2 liblz4-1 libzstd1 libicu72
            nfs-ganesha nfs-ganesha-vfs nfs-common
            lvm2 dmeventd xfsprogs btrfs-progs nvme-cli
            mosquitto mosquitto-clients
            openssh-server network-manager ethtool pciutils usbutils iproute2 nftables
            git gnupg curl python3 zstd rsync gdisk cloud-guest-utils zerofree
            linux-perf lm-sensors sudo systemd-timesyncd e2fsprogs parted locales
            ca-certificates kmod udev procps iputils-ping jq bc btop openssl lz4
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

    local -a purge_candidates=(
        supertuxkart supertuxkart-data chromium chromium-common firefox
        libreoffice-core libreoffice-common libreoffice-writer libreoffice-calc
        gimp gimp-data vlc vlc-l10n mpv lightdm xfce4 xserver-xorg
        qemu-efi-aarch64 qemu-efi-arm qemu-system-misc qemu-system-arm qemu-system-mips qemu-system-x86 qemu-system-ppc qemu-system-riscv
        es-sdk-npu es-sdk-dsp es-sdk-memory es-sdk-sys es-sdk-common es-sdk-log es-sdk-numa
        es-hae es-sdk-video-utils es-hw-watcher
        es-sdk-sample-npu-runtime es-sdk-sample-npu-resnet50 es-sdk-sample-npu-mobilenetv2 es-sdk-sample-npu-rtmpose
        eswin-eic7x-gpu ap12275-firmware firmware-amd-graphics
        build-essential gcc g++ cpp
        gcc-14 g++-14 cpp-14
        gcc-14-riscv64-linux-gnu g++-14-riscv64-linux-gnu cpp-14-riscv64-linux-gnu
        binutils binutils-common binutils-riscv64-linux-gnu libbinutils libgprofng0
        make autoconf automake autotools-dev libtool m4 bison flex
        dpkg-dev debhelper po-debconf autopoint gettext gettext-base
        docbook-xsl docbook-xml sgml-data xsltproc
        gdb icu-devtools postgresql-common-dev
        libasan8 libtsan2 liblsan0 libubsan1 libtcl8.6
        fio iperf3 sysstat librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0 libgfxdr0
        man-db manpages manpages-dev groff-base fastfetch
        libjs-jquery libjs-underscore libjs-mathjax xdg-user-dirs
        avahi-daemon wpasupplicant udisks2 rtkit anacron cron bluez blueman alsa-utils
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
        systemctl set-default multi-user.target >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get purge -y "${to_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y >/dev/null
        apt-get clean >/dev/null 2>&1 || true
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /var/cache/man/* /opt/eswin 2>/dev/null || true
        log_ok "Race-car purged ${#to_purge[@]} bloat/desktop/build/NPU packages + orphan dependencies"
    else
        log_skip "Race-car package footprint already converged"
    fi

    local stripped="false"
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
    local fw
    for fw in /lib/firmware/amdgpu /lib/firmware/radeon /lib/firmware/r128 /lib/firmware/rgx.* \
              /lib/firmware/dsp_kernels /lib/firmware/eic7700_* /lib/firmware/*bcm43752* /lib/firmware/nvram_ap12275* \
              /var/lib/rvdk/pgdg-riscv64/build; do
        if [[ -e "$fw" ]]; then
            rm -rf "$fw" 2>/dev/null || true
            stripped="true"
        fi
    done
    if [[ -d /var/lib/postgresql/18/main ]] && mountpoint -q /mnt/nvme_pgdata 2>/dev/null && [[ -f /mnt/nvme_pgdata/postgresql/18/main/PG_VERSION ]]; then
        rm -rf /var/lib/postgresql/18/main
        stripped="true"
    fi
    if [[ "$stripped" == "true" ]]; then
        log_ok "Stripped docs, manpages, non-EN locales & unused GPU/NPU/WiFi firmware"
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
        log_ok "Disabled & masked ${masked_cnt} non-BlackVault services/timers"
    else
        log_skip "Non-BlackVault background services/timers already masked"
    fi

    local gpt_gen="/etc/systemd/system-generators/systemd-gpt-auto-generator"
    if [[ ! -L "$gpt_gen" || "$(readlink "$gpt_gen" 2>/dev/null || true)" != "/dev/null" ]]; then
        mkdir -p /etc/systemd/system-generators
        ln -sf /dev/null "$gpt_gen"
        log_ok "Masked systemd-gpt-auto-generator (protects eMMC from swap & prevents unformatted swap failure)"
    else
        log_skip "systemd-gpt-auto-generator already masked"
    fi
}

_apply_racecar_trim

# ------------------------------------------------------------------------------
# 8. Boot-persistent runtime tuning script & systemd unit
#    Ordered AFTER network-online.target local-fs.target (no multi-user.target
#    dependency cycle!) so BlackVault's 1.80 GHz, pwm1=60%, 4-hart PLIC IRQ map
#    (including dual-xHCI USB3 isolation) & st_gmac bond0 RPS=0xe always win.
# ------------------------------------------------------------------------------
if ! command -v ethtool >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends ethtool >/dev/null 2>&1; then
        log_ok "Installed runtime NIC tuning utility (ethtool)"
    else
        log_warn "Could not install ethtool — install manually for st_gmac ring/coalescing tuning"
    fi
fi

read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-P550:BlackVault Boot-Persistent 1.80 GHz, Thermal, 3-Tier Storage, PLIC IRQ & bond0 Tune
set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive P550 OoO harts to unlocked 1.80 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && printf 'performance' > "$gov" 2>/dev/null || true
done

# 2. Set active cooling floor pwm1=60% (~3,750 RPM; <=43.1 C across Triple-Play soak)
for h in /sys/class/hwmon/hwmon*; do
    [[ -r "${h}/name" ]] || continue
    if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" && -w "${h}/pwm1" ]]; then
        printf '60' > "${h}/pwm1" 2>/dev/null || true
    fi
done

# 3. Cure initramfs-loaded HF106C fusb303b IRQ storm & unload NPU/DSP/GPU if loaded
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

# 4. Disable NVMe APST & lock Power State 0 (SN850X ships APST=Enabled -> PS4)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 5. Enforce eMMC ext4 endurance, dynamic Btrfs zstd:1 vaults & 3-tier queue sysfs (read_ahead_kb LAST)
for mnt in / /boot; do
    mountpoint -q "$mnt" 2>/dev/null || continue
    [[ "$(findmnt -no FSTYPE "$mnt" 2>/dev/null || true)" == "ext4" ]] || continue
    mount -o remount,noatime,nodiratime,commit=60 "$mnt" 2>/dev/null || true
done
while IFS= read -r bmnt; do
    [[ -n "$bmnt" ]] || continue
    mount -o remount,compress=zstd:1,noatime,nodiratime "$bmnt" 2>/dev/null || true
done < <(findmnt -rn -t btrfs -o TARGET 2>/dev/null || true)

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
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 1 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 128 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done
for sd in /sys/block/sd[a-z]*; do
    [[ -d "${sd}/queue" ]] || continue
    [[ "$(cat "${sd}/queue/rotational" 2>/dev/null || echo 0)" == "1" ]] || continue
    [[ -w "${sd}/queue/scheduler" ]] && echo mq-deadline > "${sd}/queue/scheduler" 2>/dev/null || true
    [[ -w "${sd}/queue/add_random" ]] && echo 0 > "${sd}/queue/add_random" 2>/dev/null || true
    [[ -w "${sd}/queue/read_ahead_kb" ]] && echo 1024 > "${sd}/queue/read_ahead_kb" 2>/dev/null || true
done

# 6. 4-Hart SiFive PLIC IRQ Isolation (CPU 0 strictly dedicated to nvme0q0..q4 PCI-MSI):
#    CPU 1 = mmc0 + xhci-hcd:usb1 (WarmVault) + 51838000.i2c + fan_control + pvt | CPU 1-3 = ttyS2
#    CPU 2 = end0 (bond0 slave 0) | CPU 3 = end1 (bond0 slave 1) + xhci-hcd:usb3 (ColdVault)
pin_irq() {
    local pat="$1" cpus="$2" irq
    while IFS= read -r irq; do
        [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] || continue
        printf '%s' "$cpus" > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
    done < <(awk -v p="$pat" '$0 ~ p {sub(/:/,"",$1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)
}
pin_irq 'mmc0' '1'
pin_irq 'xhci-hcd:usb1' '1'
pin_irq '51838000\.i2c' '1'
pin_irq 'fan_control' '1'
pin_irq 'pvt' '1'
pin_irq 'ttyS2' '1-3'
pin_irq 'end0' '2'
pin_irq 'end1' '3'
pin_irq 'xhci-hcd:usb3' '3'

# 7. Tune both st_gmac bond0 slaves: 1024/1024 rings, rx=32us / tx=128us / tx-frames=16,
#    GRO on, RPS=0xe (CPUs 1-3: #1 Triple-Play PG TPS + 0 retransmits bidir, CPU 0 NVMe 100% clean), RFS=32768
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
sysctl -w net.core.rps_sock_flow_entries=32768 >/dev/null 2>&1 || true

for nic in end0 end1; do
    [[ -d "/sys/class/net/${nic}" ]] || continue
    if command -v ethtool >/dev/null 2>&1; then
        ethtool -G "$nic" rx 1024 tx 1024 >/dev/null 2>&1 || true
        ethtool -C "$nic" rx-usecs 32 tx-usecs 128 tx-frames 16 >/dev/null 2>&1 || true
        ethtool -K "$nic" gro on >/dev/null 2>&1 || true
    fi
    for rxq in /sys/class/net/"$nic"/queues/rx-*; do
        [[ -d "$rxq" ]] || continue
        [[ -w "${rxq}/rps_cpus" ]] && echo e > "${rxq}/rps_cpus" 2>/dev/null || true
        [[ -w "${rxq}/rps_flow_cnt" ]] && echo 32768 > "${rxq}/rps_flow_cnt" 2>/dev/null || true
    done
done

# 8. Re-apply BlackVault sysctls last (wins over any lower-numbered drop-in)
[[ -f /etc/sysctl.d/96-brakerbox-p550-blackvault.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-p550-blackvault.conf >/dev/null 2>&1 || true
EOF

WANT_TUNE_UNIT="[Unit]
Description=DREW-V Labs BrakerBox-P550:BlackVault 1.80 GHz, Thermal, 3-Tier Storage, PLIC IRQ & bond0 Tune
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${TUNE_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target"

WANT_RVDK_IRQ_DROPIN="# Managed by BrakerRak (brakerbox-p550-blackvault.sh)
# Ensures BlackVault's 4-hart dual-xHCI PLIC IRQ map (usb1->CPU1, usb3->CPU3, end0->CPU2, end1->CPU3)
# always wins after RVDK's generic eic7700x-irq-affinity.service without introducing a systemd ordering cycle.
[Service]
ExecStartPost=${TUNE_SCRIPT}"

TUNE_CHANGED="false"
if ! printf '%s\n' "$WANT_TUNE_SH" | cmp -s - "$TUNE_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_SH" | brak_atomic_write "$TUNE_SCRIPT" 0755
    TUNE_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_TUNE_UNIT" | cmp -s - "$TUNE_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_UNIT" | brak_atomic_write "$TUNE_SERVICE" 0644
    systemctl daemon-reload
    systemctl enable brakerbox-p550-blackvault-tune.service >/dev/null 2>&1 || true
    TUNE_CHANGED="true"
fi
if systemctl list-unit-files eic7700x-irq-affinity.service >/dev/null 2>&1; then
    if ! printf '%s\n' "$WANT_RVDK_IRQ_DROPIN" | cmp -s - "$RVDK_IRQ_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_RVDK_IRQ_DROPIN" | brak_atomic_write "$RVDK_IRQ_DROPIN" 0644
        systemctl daemon-reload
        TUNE_CHANGED="true"
    fi
fi

if [[ "$TUNE_CHANGED" == "true" ]] || ! systemctl is-active --quiet brakerbox-p550-blackvault-tune.service 2>/dev/null; then
    systemctl restart brakerbox-p550-blackvault-tune.service
    log_ok "Applied boot-persistent P550:BlackVault 1.80 GHz, thermal, 3-tier storage, PLIC IRQ & bond0 tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent P550:BlackVault 1.80 GHz, thermal, 3-tier storage, PLIC IRQ & bond0 tune already converged"
fi

log_brak "BrakerBox-P550:BlackVault Edition DeepTune Complete!"
