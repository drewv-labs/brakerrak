#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-P550:InferBase
# Path: brakerrak/src/deeptune/brakerbox-p550-inferbase.sh
#
# Usage:
#   bash src/deeptune/brakerbox-p550-inferbase.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-p550-inferbase.sh apply [--dry-run]
#   sudo bash src/deeptune/brakerbox-p550-inferbase.sh --dry-run
#   bash src/deeptune/brakerbox-p550-inferbase.sh --verify | verify
#   sudo bash src/deeptune/brakerbox-p550-inferbase.sh rollback | restore
#   bash src/deeptune/brakerbox-p550-inferbase.sh status
#
# Preconditions (fail-fast):
#   • SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x SiFive P550 OoO harts @ 1.80 GHz
#     unlocked on RockOS 6.6.88-win2030, >= 14 GiB usable Linux RAM + 6 GiB MMZ pool)
#   • Dedicated PCIe Gen3 x4 payload NVMe block device (OS boots off soldered HS400 eMMC)
#   • (post-forge) Native 4Kn (4096B) payload NVMe, /mnt/nvme_pgdata mounted,
#     PostgreSQL 18 cluster present, /mnt/nfs_vault (if NFS-Ganesha enabled),
#     and ESWIN 20T NPU + 4x AI DSP runtime (/dev/npu0, /dev/es-dsp0,
#     /opt/eswin/bin/es_run_model, /lib/firmware/eic7700_die0_e31_fw)
#
# Applied Hybrid Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Hybrid kernel modules (bonding, tcp_bbr, xfs, btrfs, dm_mod, eic7700_dsp,
#      eic7700_npu), scrub stale DataBroker NPU/DSP blacklist from RVDK drop-in,
#      quiet NPU/DSP debug params (npu_debug_control=0, npu_dump_data_enable=0,
#      loop_buf_enable=0, dsp_log_level=0), blacklist only GPU/fusb303b/ALSA/BT/WiFi,
#      byte-bounded VM writeback (64M/256M) & BBR 16 MiB TCP / RFS=32768 sysctls
#   2. Golden-Image-safe dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100) in
#      /usr/lib/NetworkManager/system-connections/ + RAM-only permanent end0 MAC
#      injector + 15s NetworkManager-wait-online cap
#   3. Non-root ESWIN 20T NPU / 4x AI DSP / MMZ / LLC SPRAM udev rule (0666)
#   4. PostgreSQL 18.7 io_uring + shared_buffers=6GB (25.4 GiB Linux RAM, huge_pages=off)
#      + wal_compression=lz4 + io_combine_limit=256kB + max_worker_processes=12 +
#      VIP QoS (CPUWeight=200, IOWeight=500, Nice=-5; empirically critical under hybrid load)
#   5. Dual-media storage udev rule (NVMe none/rqa=1/add_random=0/ra=256 + HS400 eMMC
#      none/rqa=1/add_random=0/ra=128 with add_random strictly before read_ahead_kb),
#      SN850X APST=0/PS0, eMMC noatime,nodiratime,commit=60, Btrfs zstd:1 & 64M journald
#   6. Warning-free NFS-Ganesha 5.9 config (/etc/ganesha/ganesha-inferbase.conf:
#      Minor_Versions=0,1 avoiding Linux 6.6+ READ_PLUS EIO; RPC_Ioq_ThrdMax=16;
#      NParts=17; 1 MiB I/O) + yield QoS (MemoryHigh=4G) + legacy RPC unit mask
#   7. PigeonCoop hybrid batching (batch=4000, flush=50ms, queue=131072, conns=24/6;
#      zero-drop 16,000 ev/s ceiling & 0.00% drop under sustained hybrid + checkpoints)
#      + elevated hybrid QoS (GOMEMLIMIT=512MiB, CPUWeight=150, IOWeight=200)
#   8. Hybrid Race-Car trim (01-brakerbox-nodoc, pins BOTH DataBroker AND ESWIN NPU/DSP
#      runtime packages + linux-libc-dev for es-sdk-memory, purges sample/OpenCV/VTK/Qt/
#      GCC/fio/iperf3 bloat, preserves /lib/firmware/eic7700_* & 344 dsp_kernels)
#   9. Boot-persistent runtime tune unit (brakerbox-p550-inferbase-tune.service, ordered
#      cycle-free After=network-online.target local-fs.target): locks 1.80 GHz CPU,
#      1.50 GHz NPU & 1.04 GHz 4x DSP performance (polling=0), active cooling floor
#      pwm1=90% (~5,707 RPM, <=62.86 C on 120s 28-33W soak, 0 throttles), 4-hart PLIC
#      split (CPU0=NVMe, CPU1=NPU+4xDSP+mmc0+i2c+fan+pvt+usb3, CPU2=end0, CPU3=end1+usb1),
#      and hybrid st_gmac coalescing (1024/1024 rings, rx=64us/tx=128us/16f, GRO on, RPS=0xc)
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
    brak_log_init "BRAKERRAK:P550-INFERBASE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:P550-INFERBASE]\033[0m %s\n" "$1"; }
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
        check|apply|status|verify|rollback|restore)
            ACTION="$1"
            shift
            ;;
        --verify)
            ACTION="verify"
            shift
            ;;
        --rollback|--restore)
            ACTION="rollback"
            shift
            ;;
        --dry-run|-n)
            DRY_RUN="true"
            shift
            ;;
        --pre-forge)
            PRE_FORGE="true"
            shift
            ;;
        -h|--help)
            cat <<'EOF'
Usage:
  brakerbox-p550-inferbase.sh check [--pre-forge]
  sudo brakerbox-p550-inferbase.sh apply [--dry-run]
  sudo brakerbox-p550-inferbase.sh --dry-run
  brakerbox-p550-inferbase.sh verify | --verify
  sudo brakerbox-p550-inferbase.sh rollback | restore
  brakerbox-p550-inferbase.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply [--dry-run] | verify | rollback | status)"
            ;;
    esac
done

BACKUP_DIR="/var/lib/brakerrak/backups/inferbase"
MODPROBE_RVDK="/etc/modprobe.d/90-rvdk-eic7700x-deeptune.conf"
MODLOAD_FILE="/etc/modules-load.d/95-brakerbox-p550-inferbase.conf"
MODPROBE_NPU="/etc/modprobe.d/95-brakerbox-p550-inferbase-npu.conf"
BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-p550-inferbase-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-p550-inferbase.conf"
NM_SYS_DIR="/usr/lib/NetworkManager/system-connections"
NM_BOND0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0.nmconnection"
NM_END0_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end0.nmconnection"
NM_END1_FILE="${NM_SYS_DIR}/90-brakerbox-bond0-end1.nmconnection"
NM_BOND0_MAC_SCRIPT="/usr/local/sbin/brakerbox-bond0-mac.sh"
NM_BOND0_MAC_DROPIN="/etc/systemd/system/NetworkManager.service.d/90-brakerbox-bond0-mac.conf"
NM_WAIT_DROPIN="/etc/systemd/system/NetworkManager-wait-online.service.d/95-brakerbox-p550-inferbase.conf"
NPU_UDEV_FILE="/etc/udev/rules.d/62-brakerbox-p550-inferbase-npu.rules"
PG_DROPIN="/etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-inferbase.conf"
PG_SVC_DROPIN="/etc/systemd/system/postgresql@18-main.service.d/95-brakerbox-p550-inferbase.conf"
PG_LIMITS_FILE="/etc/security/limits.d/95-brakerbox-p550-inferbase-postgres.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/61-brakerbox-p550-inferbase-storage.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-p550-inferbase.conf"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-inferbase.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-p550-inferbase.conf"
COOP_DROPIN="/etc/systemd/system/pigeoncoop.service.d/90-brakerbox-p550-inferbase.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-p550-inferbase-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-p550-inferbase-tune.service"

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

_detect_eswin_npu_present() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    sysfs="${sysfs%/}"
    dev_root="${dev_root%/}"
    if [[ -e "${dev_root}/npu0" || -d "${sysfs}/module/eic7700_npu" || -d "${sysfs}/bus/platform/drivers/eswin_npu" || -d "${sysfs}/class/devfreq/51c00000.eswin-npu" ]]; then
        return 0
    fi
    # Stage 5D (rvdk --tune data) may have temporarily unloaded eic7700_npu right before apply
    if [[ "$dev_root" == "/dev" ]] && command -v modinfo >/dev/null 2>&1 && modinfo eic7700_npu >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

_detect_eswin_dsp_present() {
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    dev_root="${dev_root%/}"
    if [[ -e "${dev_root}/es-dsp0" ]]; then
        return 0
    fi
    if [[ "$dev_root" == "/dev" ]] && command -v modinfo >/dev/null 2>&1 && modinfo eic7700_dsp >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

_check_preconditions() {
    local -a missing=()

    # 1. SiFive HiFive Premier P550 / ESWIN EIC7700X silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model="" dt_compat=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -cd '[:print:]' < "${dt_root%/}/model" 2>/dev/null || true)"
    [[ -r "${dt_root%/}/compatible" ]] && dt_compat="$(tr '\0' ' ' < "${dt_root%/}/compatible" 2>/dev/null || true)"
    if [[ -z "$dt_model" && -z "$dt_compat" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-P550:InferBase requires bare-metal SiFive HiFive Premier P550 (ESWIN EIC7700X)")
    elif ! grep -qiE 'premier p550|eic7700|megrez|starpro64' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-P550:InferBase requires SiFive HiFive Premier P550 / ESWIN EIC7700X)")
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
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        sysfs="${sysfs%/}"
        dev_root="${dev_root%/}"
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "${sysfs}/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak --role brakerbox --tune inferbase')")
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
        if ! _detect_eswin_npu_present; then
            missing+=("ESWIN 20T NPU driver not active (missing ${dev_root}/npu0 or eic7700_npu module; verify RockOS win2030 kernel and remove any eic7700_npu modprobe blacklist)")
        fi
        if ! _detect_eswin_dsp_present; then
            missing+=("ESWIN AI DSP device/module missing (${dev_root}/es-dsp0 and eic7700_dsp absent)")
        fi
        if [[ ! -x /opt/eswin/bin/es_run_model ]]; then
            missing+=("ESWIN NPU runtime missing (/opt/eswin/bin/es_run_model not found; install es-sdk-npu)")
        fi
        if [[ ! -f /lib/firmware/eic7700_die0_e31_fw ]]; then
            missing+=("ESWIN E31 NPU firmware missing (/lib/firmware/eic7700_die0_e31_fw not found)")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-P550:InferBase:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-P550:InferBase preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

_print_status() {
    log_brak "Edition DeepTune Status: BrakerBox-P550:InferBase (SN850X/Eswin20T)"
    local _pdev _pbase _nvme_lba _nvme_ra _nvme_rqa _nvme_sched _emmc_sched _emmc_ra
    local _cpu_mhz _cpu_gov _npu_gov _npu_mhz _dsp_gov _dsp_mhz _bond_mode _bond_slaves
    local _fusb_state _npu_mod _fan_pwm _fan_rpm _end0_rx _end0_rps _h
    _pdev="$(_detect_payload_nvme)"
    _pbase=""
    [[ -n "$_pdev" ]] && _pbase="$(basename "$_pdev")"
    _nvme_lba="n/a"; _nvme_ra="n/a"; _nvme_rqa="n/a"; _nvme_sched="n/a"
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
    _npu_gov="$(cat /sys/class/devfreq/51c00000.eswin-npu/governor 2>/dev/null || echo n/a)"
    _npu_mhz="$(( $(cat /sys/class/devfreq/51c00000.eswin-npu/cur_freq 2>/dev/null || echo 0) / 1000000 ))"
    _dsp_gov="$(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/governor 2>/dev/null || echo n/a)"
    _dsp_mhz="$(( $(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/cur_freq 2>/dev/null || echo 0) / 1000000 ))"
    _bond_mode="$(cat /sys/class/net/bond0/bonding/mode 2>/dev/null || echo absent)"
    _bond_slaves="$(cat /sys/class/net/bond0/bonding/slaves 2>/dev/null || echo none)"
    _end0_rx="$(ethtool -c end0 2>/dev/null | awk '/^rx-usecs:/ {print $2; exit}' || echo n/a)"
    _end0_rps="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)"
    _fusb_state="quiet (unloaded)"
    awk '$1 == "fusb303b" {found=1} END {exit !found}' /proc/modules 2>/dev/null && _fusb_state="LOADED (IRQ chatter!)"
    _npu_mod="MISSING"
    if awk '$1 == "eic7700_npu" {n=1} $1 == "eic7700_dsp" {d=1} END {exit !(n && d)}' /proc/modules 2>/dev/null; then
        _npu_mod="LOADED (eic7700_npu + eic7700_dsp)"
    fi
    _fan_pwm="n/a"; _fan_rpm="n/a"
    for _h in /sys/class/hwmon/hwmon*; do
        [[ -r "${_h}/name" ]] || continue
        if [[ "$(cat "${_h}/name" 2>/dev/null || true)" == "eswin_fan_control" ]]; then
            _fan_pwm="$(cat "${_h}/pwm1" 2>/dev/null || echo n/a)"
            _fan_rpm="$(cat "${_h}/fan1_input" 2>/dev/null || echo n/a)"
            break
        fi
    done
    printf "  • CPU / Cooling     : %s MHz (%s) | fan pwm1=%s%% (%s RPM)\n" "$_cpu_mhz" "$_cpu_gov" "$_fan_pwm" "$_fan_rpm"
    printf "  • ESWIN 20T NPU/DSP : NPU=%s MHz (%s) | DSP0=%s MHz (%s) | kmods=%s\n" "$_npu_mhz" "$_npu_gov" "$_dsp_mhz" "$_dsp_gov" "$_npu_mod"
    printf "  • Dual-1GbE bond0   : mode=%s | slaves=[%s] | end0 rx-usecs=%s rps=%s\n" "$_bond_mode" "$_bond_slaves" "$_end0_rx" "$_end0_rps"
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra"
    printf "  • eMMC Queue        : sched=%s, ra=%s KiB\n" "$_emmc_sched" "$_emmc_ra"
    printf "  • Module Guards     : fusb303b=%s | npu/dsp udev=%s\n" "$_fusb_state" "$([[ -f "$NPU_UDEV_FILE" ]] && echo converged || echo missing)"
    printf "  • Kernel Sysctl     : %s (cc=%s, rfs=%s)\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)" "$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo n/a)"
    printf "  • PG 18.7 Drop-In   : %s (svc=%s)\n" "$([[ -f "$PG_DROPIN" ]] && echo "converged" || echo "missing")" "$(systemctl is-active postgresql@18-main 2>/dev/null || echo inactive)"
    printf "  • Ganesha 5.9 Conf  : %s (svc=%s)\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged" || echo "absent")" "$(systemctl is-active nfs-ganesha 2>/dev/null || echo inactive)"
    printf "  • PigeonCoop Drop-In: %s (svc=%s)\n" "$([[ -f "$COOP_DROPIN" ]] && echo "converged" || echo "absent")" "$(systemctl is-active pigeoncoop 2>/dev/null || echo inactive)"
    printf "  • Boot Tune Service : %s (active=%s)\n" "$(systemctl is-enabled brakerbox-p550-inferbase-tune.service 2>/dev/null || echo disabled)" "$(systemctl is-active brakerbox-p550-inferbase-tune.service 2>/dev/null || echo inactive)"
}

_verify_live_state() {
    log_brak "Verifying live BrakerBox-P550:InferBase invariants..."
    local -a failures=()
    local _check_pass=0

    _assert_eq() {
        local label="$1" actual="$2" expected="$3"
        if [[ "$actual" == "$expected" ]]; then
            _check_pass=$((_check_pass + 1))
        else
            failures+=("${label}: expected '${expected}', got '${actual}'")
        fi
    }

    _assert_eq "CPU0 governor" "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo missing)" "performance"
    _assert_eq "CPU0 freq (kHz)" "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 0)" "1800000"
    _assert_eq "ESWIN NPU governor" "$(cat /sys/class/devfreq/51c00000.eswin-npu/governor 2>/dev/null || echo missing)" "performance"
    _assert_eq "ESWIN NPU freq (Hz)" "$(cat /sys/class/devfreq/51c00000.eswin-npu/cur_freq 2>/dev/null || echo 0)" "1500000000"
    _assert_eq "ESWIN DSP0 governor" "$(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/governor 2>/dev/null || echo missing)" "performance"
    _assert_eq "ESWIN DSP0 freq (Hz)" "$(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/cur_freq 2>/dev/null || echo 0)" "1040000000"

    if awk '$1 == "eic7700_npu" {n=1} $1 == "eic7700_dsp" {d=1} END {exit !(n && d)}' /proc/modules 2>/dev/null; then
        _check_pass=$((_check_pass + 1))
    else
        failures+=("ESWIN kmods: eic7700_npu and/or eic7700_dsp not loaded")
    fi

    if awk '$1 == "fusb303b" || $1 == "pvrsrvkm" {bad=1} END {exit !bad}' /proc/modules 2>/dev/null; then
        failures+=("Blocked kmods loaded: fusb303b or pvrsrvkm present in /proc/modules")
    else
        _check_pass=$((_check_pass + 1))
    fi

    _assert_eq "/dev/npu0 permissions" "$(stat -c '%a' /dev/npu0 2>/dev/null || echo missing)" "666"

    local _fan_pwm="missing" _h
    for _h in /sys/class/hwmon/hwmon*; do
        [[ -r "${_h}/name" ]] || continue
        if [[ "$(cat "${_h}/name" 2>/dev/null || true)" == "eswin_fan_control" ]]; then
            _fan_pwm="$(cat "${_h}/pwm1" 2>/dev/null || echo missing)"
            break
        fi
    done
    _assert_eq "Fan cooling floor pwm1" "$_fan_pwm" "90"

    _assert_eq "TCP congestion control" "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo missing)" "bbr"
    _assert_eq "RFS flow entries" "$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo 0)" "32768"
    _assert_eq "VM dirty_background_bytes" "$(sysctl -n vm.dirty_background_bytes 2>/dev/null || echo 0)" "67108864"
    _assert_eq "VM dirty_bytes" "$(sysctl -n vm.dirty_bytes 2>/dev/null || echo 0)" "268435456"

    if [[ -d /sys/class/net/end0 ]]; then
        _assert_eq "end0 rx-usecs" "$(ethtool -c end0 2>/dev/null | awk '/^rx-usecs:/ {print $2; exit}' || echo missing)" "64"
        _assert_eq "end0 rps_cpus" "$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo missing)" "c"
    fi

    # Verify 4-Hart PLIC IRQ isolation (end0->CPU2, end1->CPU3, NPU mbox->CPU1)
    local _irq_e0 _irq_e1 _irq_npu
    _irq_e0="$(awk '/end0$/ {sub(/:/,"",$1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
    _irq_e1="$(awk '/end1$/ {sub(/:/,"",$1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
    _irq_npu="$(awk '/50a40000\.mbox/ {sub(/:/,"",$1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
    [[ -n "$_irq_e0" ]] && _assert_eq "PLIC end0 IRQ(${_irq_e0}) eff CPU" "$(cat "/proc/irq/${_irq_e0}/effective_affinity_list" 2>/dev/null || echo missing)" "2"
    [[ -n "$_irq_e1" ]] && _assert_eq "PLIC end1 IRQ(${_irq_e1}) eff CPU" "$(cat "/proc/irq/${_irq_e1}/effective_affinity_list" 2>/dev/null || echo missing)" "3"
    [[ -n "$_irq_npu" ]] && _assert_eq "PLIC NPU IRQ(${_irq_npu}) eff CPU" "$(cat "/proc/irq/${_irq_npu}/effective_affinity_list" 2>/dev/null || echo missing)" "1"

    local _pdev _pbase
    _pdev="$(_detect_payload_nvme)"
    if [[ -n "$_pdev" ]]; then
        _pbase="$(basename "$_pdev")"
        _assert_eq "NVMe 4Kn logical_block_size" "$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo 0)" "4096"
        _assert_eq "NVMe rq_affinity" "$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo 0)" "1"
        _assert_eq "NVMe read_ahead_kb" "$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo 0)" "256"
    fi
    if [[ -d /sys/block/mmcblk0/queue ]]; then
        _assert_eq "eMMC rq_affinity" "$(cat /sys/block/mmcblk0/queue/rq_affinity 2>/dev/null || echo 0)" "1"
        _assert_eq "eMMC read_ahead_kb" "$(cat /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || echo 0)" "128"
    fi

    _assert_eq "PG18 drop-in present" "$([[ -f "$PG_DROPIN" ]] && echo yes || echo no)" "yes"
    _assert_eq "Ganesha InferBase config present" "$([[ -f "$GANESHA_CONF_ED" ]] && echo yes || echo no)" "yes"
    _assert_eq "Boot tune unit active" "$(systemctl is-active brakerbox-p550-inferbase-tune.service 2>/dev/null || echo inactive)" "active"
    _assert_eq "postgresql@18-main active" "$(systemctl is-active postgresql@18-main 2>/dev/null || echo inactive)" "active"
    if systemctl is-enabled --quiet nfs-ganesha.service 2>/dev/null; then
        _assert_eq "nfs-ganesha active" "$(systemctl is-active nfs-ganesha.service 2>/dev/null || echo inactive)" "active"
    fi
    if systemctl is-enabled --quiet pigeoncoop.service 2>/dev/null; then
        _assert_eq "pigeoncoop active" "$(systemctl is-active pigeoncoop.service 2>/dev/null || echo inactive)" "active"
    fi

    if (( ${#failures[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:VERIFY:FAILED]\033[0m %d passed, %d failed:\n" "$_check_pass" "${#failures[@]}" >&2
        local f
        for f in "${failures[@]}"; do
            printf "  • %s\n" "$f" >&2
        done
        return 1
    fi
    log_ok "All ${_check_pass}/${_check_pass} BrakerBox-P550:InferBase live invariants PASSED"
    return 0
}

_snapshot_for_rollback() {
    [[ -d "${BACKUP_DIR}/manifest" ]] && return 0
    mkdir -p "${BACKUP_DIR}/files" "${BACKUP_DIR}/manifest"
    local f
    for f in "$MODPROBE_RVDK" /etc/fstab /etc/pigeoncoop/pigeoncoop.toml /etc/pigeons/pigeoncoop.toml; do
        if [[ -f "$f" ]]; then
            local dst="${BACKUP_DIR}/files${f}"
            mkdir -p "$(dirname "$dst")"
            cp -a "$f" "$dst"
            printf '%s\n' "$f" >> "${BACKUP_DIR}/manifest/backed_up.list"
        fi
    done
    date -u +"%Y-%m-%dT%H:%M:%SZ" > "${BACKUP_DIR}/manifest/timestamp.txt"
    log_ok "Captured pre-InferBase rollback snapshot (${BACKUP_DIR})"
}

_rollback_all() {
    [[ $EUID -eq 0 ]] || log_fatal "Root privileges required for 'brakerbox-p550-inferbase.sh rollback'."
    log_brak "Rolling back BrakerBox-P550:InferBase Edition DeepTune..."

    systemctl disable --now brakerbox-p550-inferbase-tune.service >/dev/null 2>&1 || true

    local f
    for f in \
        "$MODLOAD_FILE" "$MODPROBE_NPU" "$BLACKLIST_FILE" "$SYSCTL_FILE" \
        "$NM_WAIT_DROPIN" "$NPU_UDEV_FILE" "$PG_DROPIN" "$PG_SVC_DROPIN" "$PG_LIMITS_FILE" \
        "$STORAGE_UDEV_FILE" "$JOURNALD_DROPIN" "$GANESHA_CONF_ED" "$GANESHA_DROPIN" \
        "$COOP_DROPIN" "$TUNE_SCRIPT" "$TUNE_SERVICE"; do
        if [[ -f "$f" ]]; then
            rm -f "$f"
            log_ok "Removed ${f}"
        fi
    done

    if [[ -f "${BACKUP_DIR}/manifest/backed_up.list" ]]; then
        while IFS= read -r orig; do
            [[ -n "$orig" && -f "${BACKUP_DIR}/files${orig}" ]] || continue
            cp -a "${BACKUP_DIR}/files${orig}" "$orig"
            log_ok "Restored ${orig} from rollback snapshot"
        done < "${BACKUP_DIR}/manifest/backed_up.list"
    fi

    # Reset live runtime knobs to RockOS stock baselines
    for h in /sys/class/hwmon/hwmon*; do
        [[ -r "${h}/name" ]] || continue
        if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" && -w "${h}/pwm1" ]]; then
            printf '50' > "${h}/pwm1" 2>/dev/null || true
        fi
    done
    for dfp in /sys/class/devfreq/51c00000.eswin-npu /sys/class/devfreq/52280400.dsp_subsys:es_dsp@*; do
        [[ -w "${dfp}/governor" ]] && printf 'simple_ondemand' > "${dfp}/governor" 2>/dev/null || true
    done
    for nic in end0 end1; do
        [[ -d "/sys/class/net/${nic}" ]] || continue
        if command -v ethtool >/dev/null 2>&1; then
            ethtool -G "$nic" rx 512 tx 512 >/dev/null 2>&1 || true
            ethtool -C "$nic" rx-usecs 203 tx-usecs 1000 tx-frames 25 >/dev/null 2>&1 || true
        fi
        for rxq in "/sys/class/net/${nic}/queues"/rx-*; do
            [[ -w "${rxq}/rps_cpus" ]] && printf '0' > "${rxq}/rps_cpus" 2>/dev/null || true
            [[ -w "${rxq}/rps_flow_cnt" ]] && printf '0' > "${rxq}/rps_flow_cnt" 2>/dev/null || true
        done
    done
    sysctl -w \
        net.ipv4.tcp_congestion_control=cubic \
        net.core.rps_sock_flow_entries=0 \
        vm.swappiness=60 \
        vm.dirty_background_bytes=0 \
        vm.dirty_bytes=0 \
        vm.dirty_background_ratio=10 \
        vm.dirty_ratio=20 >/dev/null 2>&1 || true

    udevadm control --reload-rules >/dev/null 2>&1 || true
    systemctl daemon-reload
    for svc in postgresql@18-main nfs-ganesha pigeoncoop systemd-journald; do
        systemctl is-active --quiet "$svc" 2>/dev/null && systemctl restart "$svc" || true
    done
    rm -rf "$BACKUP_DIR"
    log_ok "BrakerBox-P550:InferBase rollback complete."
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    _print_status
    exit 0
fi

if [[ "$ACTION" == "verify" ]]; then
    _verify_live_state
    exit $?
fi

if [[ "$ACTION" == "rollback" || "$ACTION" == "restore" ]]; then
    _rollback_all
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | verify | rollback | status)"
fi

if [[ "$DRY_RUN" == "true" ]]; then
    _check_preconditions
    MEM_GB="$(_detect_mem_gb)"
    log_brak "[DRY-RUN] Planned BrakerBox-P550:InferBase convergence (RAM=${MEM_GB} GiB; zero mutations):"
    printf "  1. Scrub eic7700_npu/dsp from %s; write %s, %s, %s, %s\n" "$MODPROBE_RVDK" "$MODLOAD_FILE" "$MODPROBE_NPU" "$BLACKLIST_FILE" "$SYSCTL_FILE"
    printf "  2. Converge Golden-Image-safe bond0 (%s) + permanent end0 MAC helper + 15s wait-online\n" "$NM_SYS_DIR"
    printf "  3. Converge non-root ESWIN NPU/DSP/MMZ udev rule (%s)\n" "$NPU_UDEV_FILE"
    printf "  4. Converge PG 18.7 io_uring + shared_buffers=%s + lz4 + VIP QoS (%s, %s)\n" "$( (( MEM_GB >= 20 )) && echo 6GB || echo 4GB )" "$PG_DROPIN" "$PG_SVC_DROPIN"
    printf "  5. Converge dual-media NVMe/eMMC udev (%s), SN850X APST=0/PS0, eMMC commit=60, Btrfs zstd:1, 64M journald\n" "$STORAGE_UDEV_FILE"
    printf "  6. Converge warning-free Ganesha 5.9 (%s: Minor_Versions=0,1, RPC_Ioq_ThrdMax=16) + yield QoS\n" "$GANESHA_CONF_ED"
    printf "  7. Converge PigeonCoop hybrid batching (4000/50ms/131072/24-6) + elevated QoS (%s)\n" "$COOP_DROPIN"
    printf "  8. Converge Hybrid Race-Car trim (%s; preserves DataBroker + ESWIN NPU/DSP + linux-libc-dev)\n" "$DPKG_NODOC"
    printf "  9. Converge boot-persistent runtime unit (%s: 1.80 GHz CPU, 1.50 GHz NPU, 1.04 GHz DSP, pwm1=90%%, 4-hart PLIC, rx-usecs=64, RPS=0xc)\n" "$TUNE_SERVICE"
    log_ok "[DRY-RUN] Complete — zero files, packages, or sysfs knobs modified."
    exit 0
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-p550-inferbase.sh apply'."
fi

_check_preconditions
_snapshot_for_rollback

# Stage 5D (rvdk --tune data) may have just blacklisted & unloaded eic7700_npu/dsp;
# scrub those lines and reload the modules immediately so Layer 1..9 operate on live hardware.
RVDK_NPU_SCRUBBED="false"
if [[ -f "$MODPROBE_RVDK" ]] && grep -qE '^[[:space:]]*blacklist[[:space:]]+eic7700_(npu|dsp)$' "$MODPROBE_RVDK"; then
    _rvdk_clean="$(grep -vE '^[[:space:]]*blacklist[[:space:]]+eic7700_(npu|dsp)$' "$MODPROBE_RVDK")"
    printf '%s\n' "$_rvdk_clean" | brak_atomic_write "$MODPROBE_RVDK" 0644
    RVDK_NPU_SCRUBBED="true"
fi
if ! awk '$1 == "eic7700_dsp" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
    modprobe eic7700_dsp 2>/dev/null || true
fi
if ! awk '$1 == "eic7700_npu" {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
    modprobe eic7700_npu 2>/dev/null || true
fi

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
# 1. Hybrid Kernel Modules, NPU/DSP Hygiene, Blacklist & VM / BBR TCP Sysctls
#    Scrubs any eic7700_npu/dsp blacklist written by Stage 5D (rvdk --tune data),
#    loads both broker + NPU/DSP modules, and applies RockOS 6.6.88 BBR+16M sysctls.
# ------------------------------------------------------------------------------
if [[ "$RVDK_NPU_SCRUBBED" == "true" ]]; then
    log_ok "Cleared DataBroker eic7700_npu/eic7700_dsp blacklist from ${MODPROBE_RVDK} & reloaded modules"
else
    log_skip "No conflicting eic7700_npu/eic7700_dsp blacklist in ${MODPROBE_RVDK}"
fi

WANT_MODLOAD="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
bonding
tcp_bbr
xfs
btrfs
dm_mod
eic7700_dsp
eic7700_npu"

if ! printf '%s\n' "$WANT_MODLOAD" | cmp -s - "$MODLOAD_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_MODLOAD" | brak_atomic_write "$MODLOAD_FILE" 0644
    log_ok "Configured boot-time Hybrid DataBroker + ESWIN NPU/DSP modules (${MODLOAD_FILE})"
else
    log_skip "Boot-time Hybrid DataBroker + ESWIN NPU/DSP modules already converged (${MODLOAD_FILE})"
fi
for _kmod in bonding tcp_bbr xfs btrfs dm_mod eic7700_dsp eic7700_npu; do
    modprobe "$_kmod" 2>/dev/null || true
done

WANT_MODPROBE_NPU="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
# Silence kernel debug/dump paths; keep loop_buf_enable=0 (empirical p99 winner)
options eic7700_npu npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0
options eic7700_dsp dsp_log_level=0"

if ! printf '%s\n' "$WANT_MODPROBE_NPU" | cmp -s - "$MODPROBE_NPU" 2>/dev/null; then
    printf '%s\n' "$WANT_MODPROBE_NPU" | brak_atomic_write "$MODPROBE_NPU" 0644
    log_ok "Configured quiet ESWIN 20T NPU & 4x AI DSP modprobe options (${MODPROBE_NPU})"
else
    log_skip "ESWIN 20T NPU & 4x AI DSP modprobe options already converged (${MODPROBE_NPU})"
fi

WANT_BLACKLIST="# Managed by BrakerRak (brakerbox-p550-inferbase.sh | Hybrid Race Car)
# Suppresses PowerVR GPU, HF106C USB-C fusb303b IRQ storm, ALSA, BT & WiFi.
# NEVER blacklists eic7700_npu, eic7700_dsp, bonding, xfs, btrfs, or dm_mod.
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
    log_ok "Installed InferBase hybrid kernel module blacklist (${BLACKLIST_FILE})"
else
    log_skip "InferBase hybrid kernel module blacklist already converged (${BLACKLIST_FILE})"
fi

if [[ ! -e /proc/sys/vm/nr_hugepages && -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf ]]; then
    rm -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    log_ok "Removed dead HugePages sysctl drop-in (kernel lacks CONFIG_HUGETLBFS)"
fi

WANT_SYSCTL="# DREW-V Labs // BrakerBox-P550:InferBase Hybrid VM & Dual-1GbE BBR Network Tuning
# Target: SiFive HiFive Premier P550 (ESWIN EIC7700X, 4x P550 OoO @ 1.80 GHz + 20T NPU, RockOS 6.6.88)
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1
vm.overcommit_memory = 0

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
net.core.netdev_budget_usecs = 8000
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_tw_reuse = 2
net.core.rps_sock_flow_entries = 32768"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied InferBase hybrid VM & BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "")"
    _cur_rfs="$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo 0)"
    if [[ "$_cur_cc" != "bbr" || "$_cur_rfs" != "32768" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "InferBase hybrid VM & BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 2. Golden-Image-safe Dual-1GbE bond0 (end0 + end1, balance-alb, miimon=100)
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
# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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

    WANT_BOND0_MAC_DROPIN="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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

WANT_NM_WAIT="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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
# 3. Non-Root ESWIN 20T NPU / 4x AI DSP / MMZ Udev Rule
# ------------------------------------------------------------------------------
WANT_NPU_UDEV='# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
# Allow unprivileged edge-AI processes access to ESWIN 20T NPU, 4x AI DSP, MMZ VB & LLC SPRAM
KERNEL=="npu[0-9]*", MODE="0666"
KERNEL=="es-dsp[0-9]*", MODE="0666"
KERNEL=="mmz_vb", MODE="0666"
KERNEL=="es_vb*", MODE="0666"
KERNEL=="es_sys*", MODE="0666"
KERNEL=="es_mem*", MODE="0666"
SUBSYSTEM=="dma_heap", KERNEL=="llc_spram0", MODE="0666"
SUBSYSTEM=="eswin_heap", KERNEL=="mmz_nid_*", MODE="0666"'

if ! printf '%s\n' "$WANT_NPU_UDEV" | cmp -s - "$NPU_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NPU_UDEV" | brak_atomic_write "$NPU_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    udevadm trigger --subsystem-match=misc --subsystem-match=dma_heap 2>/dev/null || true
    log_ok "Installed non-root ESWIN 20T NPU/DSP/MMZ udev rule (${NPU_UDEV_FILE})"
else
    log_skip "Non-root ESWIN 20T NPU/DSP/MMZ udev rule already converged (${NPU_UDEV_FILE})"
fi

# ------------------------------------------------------------------------------
# 4. PostgreSQL 18.7 io_uring + shared_buffers=6GB + lz4 + VIP QoS
#    Empirically verified under hybrid NPU+broker load (t04b/t04c/t04d): lowering
#    shared_buffers to 4GB collapsed PG TPS -48.0%, and lowering VIP QoS (200/500/-5)
#    regressed PG TPS -12.7%..-50.4% and worsened NPU RTT p99 +31.6%.
# ------------------------------------------------------------------------------
WANT_PG="# DREW-V Labs // BrakerBox-P550:InferBase PostgreSQL 18.7 io_uring Tuning
# Target: SiFive HiFive Premier P550 (4x P550 @ 1.80 GHz + ESWIN 20T NPU, RockOS 6.6.88, 4Kn NVMe)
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

WANT_PG_SVC="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
# Guarantees PostgreSQL 18 VIP CPU/IO scheduling priority and unlimited memlock for io_uring rings
[Service]
CPUWeight=200
IOWeight=500
Nice=-5
LimitMEMLOCK=infinity
LimitNOFILE=1048576"

WANT_PG_LIMITS="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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
    log_ok "Applied InferBase PostgreSQL 18.7 drop-in (${PG_DROPIN}) & VIP QoS and restarted cluster"
elif [[ -f "$PG_DROPIN" ]]; then
    log_skip "InferBase PostgreSQL 18.7 drop-in & VIP QoS already converged (${PG_DROPIN})"
fi

# ------------------------------------------------------------------------------
# 5. Dual-Media Storage Udev Rule (NVMe + HS400 eMMC), SN850X APST=0/PS0,
#    eMMC ext4 endurance, Btrfs zstd:1 persistence & 64M journald cap
#    NOTE: add_random MUST precede read_ahead_kb for Linux 6.12+ forward compatibility.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-P550:InferBase Dual-Media Storage Queue Tuning
# - NVMe (PCIe Gen3 x4 4Kn behind single 4MB L3): none, rq_affinity=1, add_random=0, ra=256K
# - eMMC (128GB HS400 sdhci-eswin): none, rq_affinity=1, add_random=0, ra=128K
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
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
    log_ok "Applied dual-media NVMe & HS400 eMMC udev rules & live sysfs (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe & HS400 eMMC udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
fi

_NVME_CTRL=""
_PDEV_CUR="$(_detect_payload_nvme)"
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

# Persist eMMC ext4 endurance (noatime,nodiratime,commit=60) in /etc/fstab (leave NFS_VAULT fstab untouched for Pass-2 RVDK [SKIP]; zstd:1 remounted live & at boot)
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
    _mnt_changed="false"
    if [[ "$_fstab_updated" != "$(cat /etc/fstab)" ]]; then
        printf '%s\n' "$_fstab_updated" | brak_atomic_write /etc/fstab 0644
        _mnt_changed="true"
    fi
    for _mnt in / /boot; do
        mountpoint -q "$_mnt" 2>/dev/null || continue
        _mopts="$(findmnt -no OPTIONS "$_mnt" 2>/dev/null || true)"
        if [[ ",${_mopts}," != *",noatime,"* || ",${_mopts}," != *",commit=60,"* ]]; then
            mount -o remount,noatime,nodiratime,commit=60 "$_mnt" 2>/dev/null || true
            _mnt_changed="true"
        fi
    done
    _nfs_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || true)"
    if [[ -n "$_nfs_opts" && ",${_nfs_opts}," != *",compress=zstd:1,"* ]]; then
        mount -o remount,compress=zstd:1,noatime,nodiratime /mnt/nfs_vault 2>/dev/null || true
        _mnt_changed="true"
    fi
    if [[ "$_mnt_changed" == "true" ]]; then
        log_ok "Converged HS400 eMMC (commit=60) & Btrfs /mnt/nfs_vault (zstd:1) mounts"
    else
        log_skip "HS400 eMMC (commit=60) & Btrfs /mnt/nfs_vault (zstd:1) mounts already aligned"
    fi
fi

WANT_JOURNALD="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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
# 6. Warning-Free NFS-Ganesha 5.9 Config (Minor_Versions=0,1 + RPC_Ioq_ThrdMax=16)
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
    _GANESHA_SRC_USE=""
    if [[ -f "$GANESHA_CONF_ED" ]] && grep -q 'EXPORT[[:space:]]*{' "$GANESHA_CONF_ED" 2>/dev/null; then
        _GANESHA_SRC_USE="$GANESHA_CONF_ED"
    elif [[ -f "$GANESHA_CONF_SRC" ]]; then
        _GANESHA_SRC_USE="$GANESHA_CONF_SRC"
    fi

    if [[ -n "$_GANESHA_SRC_USE" ]]; then
        _GANESHA_EXPORTS="$(_render_ganesha_v4_exports "$_GANESHA_SRC_USE")"
        if [[ -n "$_GANESHA_EXPORTS" ]]; then
            WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-P550:InferBase NFS-Ganesha 5.9 Config (FSAL_VFS)
# Managed by: brakerrak/src/deeptune/brakerbox-p550-inferbase.sh
# - Warning-free: drops deprecated Nb_Worker & Chunks_LWMark; explicit CLIENT Protocols=4
# - Minor_Versions = 0, 1 avoids Ganesha 5.9 READ_PLUS EIO bug on Linux 6.6+ NFSv4.2 clients
# - RPC_Ioq_ThrdMax=16 (4 threads/hart): +45.8% sustained hybrid duplex & -22.6% write p99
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
    Minor_Versions = 0, 1;
}

MDCACHE {
    NParts = 17;
    Entries_HWMark = 100000;
    Chunks_HWMark = 1024;
    Dir_Chunk = 128;
}
${_GANESHA_EXPORTS}"

            WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
# Uses warning-free Ganesha 5.9 config (NFSv4.1) + cgroup yield & MemoryHigh=${GANESHA_MEM_HIGH}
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
                log_ok "Applied warning-free NFS-Ganesha 5.9 InferBase config & MemoryHigh=${GANESHA_MEM_HIGH} (${GANESHA_CONF_ED})"
            else
                log_skip "NFS-Ganesha 5.9 InferBase config & MemoryHigh=${GANESHA_MEM_HIGH} drop-in already converged"
            fi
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
# 7. PigeonCoop Hybrid Batching (0.00% drop @ 16k ceiling) + Elevated Hybrid QoS
# ------------------------------------------------------------------------------
if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
    COOP_RESTART="false"
    COOP_CONF="$(_detect_coop_conf)"
    if [[ -n "$COOP_CONF" && -f "$COOP_CONF" ]]; then
        if grep -qE '^[[:space:]]*batch_size[[:space:]]*=[[:space:]]*(250|2000)\b|^[[:space:]]*flush_interval[[:space:]]*=[[:space:]]*"(25|100)ms"|^[[:space:]]*queue_size[[:space:]]*=[[:space:]]*(16384|65536)\b|^[[:space:]]*max_conns[[:space:]]*=[[:space:]]*16\b|^[[:space:]]*min_conns[[:space:]]*=[[:space:]]*2\b|^[[:space:]]*gpu[[:space:]]*=[[:space:]]*true\b|^[[:space:]]*npu[[:space:]]*=[[:space:]]*true\b' "$COOP_CONF" 2>/dev/null; then
            sed -i \
                -e 's|^\([[:space:]]*max_conns[[:space:]]*=[[:space:]]*\)16\b|\124|' \
                -e 's|^\([[:space:]]*min_conns[[:space:]]*=[[:space:]]*\)2\b|\16|' \
                -e 's|^\([[:space:]]*queue_size[[:space:]]*=[[:space:]]*\)\(16384\|65536\)\b|\1131072|' \
                -e 's|^\([[:space:]]*batch_size[[:space:]]*=[[:space:]]*\)\(250\|2000\)\b|\14000|' \
                -e 's|^\([[:space:]]*flush_interval[[:space:]]*=[[:space:]]*\)"\(25\|100\)ms"|\1"50ms"|' \
                -e 's|^\([[:space:]]*gpu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                -e 's|^\([[:space:]]*npu[[:space:]]*=[[:space:]]*\)true\b|\1false|' \
                "$COOP_CONF"
            COOP_RESTART="true"
            log_ok "Tuned PigeonCoop hybrid batching (batch=4000, flush=50ms, queue=131072, conns=24/6)"
        else
            log_skip "PigeonCoop hybrid batching config already converged (${COOP_CONF})"
        fi
    fi

    WANT_COOP="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
# Elevated CPUWeight=150 / IOWeight=200 (t04f_coop_qos winner) protects zero-drop CTD under NPU+OLTP load
[Service]
Environment=GOMEMLIMIT=${COOP_GOMEMLIMIT}
CPUWeight=150
IOWeight=200
MemoryHigh=${COOP_MEM_HIGH}"

    if ! printf '%s\n' "$WANT_COOP" | cmp -s - "$COOP_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_COOP" | brak_atomic_write "$COOP_DROPIN" 0644
        systemctl daemon-reload
        COOP_RESTART="true"
        log_ok "Applied PigeonCoop GOMEMLIMIT=${COOP_GOMEMLIMIT} & hybrid QoS drop-in (${COOP_DROPIN})"
    else
        log_skip "PigeonCoop hybrid QoS drop-in already converged (${COOP_DROPIN})"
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
# 8. Hybrid Race-Car Trim (strictly preserves BOTH DataBroker AND ESWIN NPU/DSP)
# ------------------------------------------------------------------------------
_apply_racecar_trim() {
    local want_nodoc="# Managed by BrakerRak (brakerbox-p550-inferbase.sh)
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

    # Pin BOTH DataBroker AND ESWIN 20T NPU/DSP runtime packages before any purge/autoremove
    if command -v apt-mark >/dev/null 2>&1; then
        local -a pin_pkgs=(
            postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
            libpq5 liburing2 liblz4-1 libzstd1 libicu72
            nfs-ganesha nfs-ganesha-vfs nfs-common
            lvm2 dmeventd xfsprogs btrfs-progs nvme-cli
            mosquitto mosquitto-clients
            es-sdk-npu es-sdk-dsp es-sdk-video-utils es-hw-watcher
            es-hae es-sdk-sys es-sdk-memory es-sdk-log es-sdk-numa
            openssh-server network-manager ethtool pciutils iproute2 nftables
            git gnupg curl python3 zstd rsync gdisk cloud-guest-utils zerofree
            linux-perf sudo systemd-timesyncd e2fsprogs parted locales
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

    # Surgical installed-only purge list:
    # NEVER purges es-sdk-npu/dsp/video-utils/memory/sys/log/numa/hae/hw-watcher or linux-libc-dev!
    local -a purge_candidates=(
        es-sdk-sample-npu-runtime es-sdk-sample-npu-resnet50 es-sdk-sample-npu-mobilenetv2 es-sdk-sample-npu-rtmpose
        eswin-eic7x-gpu ap12275-firmware
        build-essential gcc g++ cpp
        gcc-14 g++-14 cpp-14
        gcc-14-riscv64-linux-gnu g++-14-riscv64-linux-gnu cpp-14-riscv64-linux-gnu
        binutils binutils-common binutils-riscv64-linux-gnu libbinutils libgprofng0
        make autoconf automake autotools-dev libtool m4 bison flex
        dpkg-dev debhelper po-debconf autopoint gettext gettext-base pkgconf
        docbook-xsl docbook-xml sgml-data xsltproc
        gdb icu-devtools postgresql-common-dev python3-pip arch-install-scripts
        libasan8 libtsan2 liblsan0 libubsan1 libtcl8.6
        fio iperf3 sysstat librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0 libgfxdr0
        libvtk9.3 libgdal35 libllvm16t64 libgl1-mesa-dri
        man-db manpages manpages-dev groff-base fastfetch
        libjs-jquery libjs-underscore xdg-user-dirs
        cron cron-daemon-common bluez alsa-utils
        linux-headers-6.6.88-win2030 linux-headers-generic
    )
    local devpkg
    while IFS= read -r devpkg; do
        [[ -n "$devpkg" && "$devpkg" != "linux-libc-dev" ]] && purge_candidates+=("$devpkg")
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
        DEBIAN_FRONTEND=noninteractive apt-get purge -y "${to_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y >/dev/null
        apt-get clean >/dev/null 2>&1 || true
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /var/cache/man/* /opt/eswin/sample-code /opt/eswin/data 2>/dev/null || true
        log_ok "Race-car purged ${#to_purge[@]} non-InferBase bloat/sample/build packages + orphans"
    else
        log_skip "Hybrid Race-Car package footprint already converged"
    fi

    # Strip non-copyright docs, manpages, non-EN locales & WiFi firmware
    # STRICTLY PRESERVES /lib/firmware/eic7700_* & /lib/firmware/dsp_kernels & /opt/eswin/bin/*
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
    for fw in /lib/firmware/*bcm43752* /lib/firmware/nvram_ap12275* /lib/firmware/regulatory.db* /var/lib/rvdk/pgdg-riscv64/build /etc/systemd/system/lightdm.service.d; do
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
        log_ok "Stripped docs, manpages, non-EN locales & unused WiFi firmware (ESWIN NPU/DSP firmware preserved)"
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
        log_ok "Disabled & masked ${masked_cnt} non-InferBase services/timers"
    else
        log_skip "Non-InferBase background services/timers already masked"
    fi

    local gpt_gen="/etc/systemd/system-generators/systemd-gpt-auto-generator"
    if [[ ! -L "$gpt_gen" || "$(readlink "$gpt_gen" 2>/dev/null || true)" != "/dev/null" ]]; then
        mkdir -p /etc/systemd/system-generators
        ln -sf /dev/null "$gpt_gen"
        log_ok "Masked systemd-gpt-auto-generator (prevents unformatted mmcblk0p2 swap unit failure)"
    else
        log_skip "systemd-gpt-auto-generator already masked"
    fi
}

_apply_racecar_trim

# ------------------------------------------------------------------------------
# 9. Boot-Persistent Hybrid Runtime Tune Script & Cycle-Free Systemd Unit
#    Ordered After=network-online.target local-fs.target (no multi-user cycle).
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-P550:InferBase Boot-Persistent Hybrid 1.80 GHz + NPU + Thermal + PLIC + bond0 Tune
set -Eeuo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive P550 OoO harts to unlocked 1.80 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && printf 'performance' > "$gov" 2>/dev/null || true
done

# 2. Ensure ESWIN 20T NPU + 4x AI DSP modules are loaded, quiet & locked at peak devfreq
modprobe eic7700_dsp 2>/dev/null || true
modprobe eic7700_npu 2>/dev/null || true
for kv in \
    "/sys/module/eic7700_npu/parameters/npu_debug_control=0" \
    "/sys/module/eic7700_npu/parameters/npu_dump_data_enable=0" \
    "/sys/module/eic7700_npu/parameters/loop_buf_enable=0" \
    "/sys/module/eic7700_dsp/parameters/dsp_log_level=0"; do
    p="${kv%%=*}"; v="${kv#*=}"
    [[ -w "$p" ]] && printf '%s' "$v" > "$p" 2>/dev/null || true
done
for dfp in /sys/class/devfreq/51c00000.eswin-npu /sys/class/devfreq/52280400.dsp_subsys:es_dsp@*; do
    [[ -d "$dfp" ]] || continue
    [[ -w "${dfp}/governor" ]] && printf 'performance' > "${dfp}/governor" 2>/dev/null || true
    [[ -w "${dfp}/polling_interval" ]] && printf '0' > "${dfp}/polling_interval" 2>/dev/null || true
done
for node in /dev/npu0 /dev/es-dsp0 /dev/es-dsp1 /dev/es-dsp2 /dev/es-dsp3 /dev/mmz_vb /dev/dma_heap/llc_spram0; do
    [[ -e "$node" ]] && chmod 0666 "$node" 2>/dev/null || true
done

# 3. Set active hybrid cooling floor pwm1=90% (~5,707 RPM; holds 120s 28-33W soak <=62.86 C, 0 throttles)
for h in /sys/class/hwmon/hwmon*; do
    [[ -r "${h}/name" ]] || continue
    if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" && -w "${h}/pwm1" ]]; then
        printf '90' > "${h}/pwm1" 2>/dev/null || true
    fi
done

# 4. Cure initramfs-loaded HF106C fusb303b IRQ storm & unload PowerVR GPU (KEEP eic7700_npu/dsp!)
for drv_dir in /sys/bus/i2c/drivers/typec_fusb303b /sys/bus/i2c/drivers/fusb303b; do
    [[ -d "$drv_dir" ]] || continue
    for dev_link in "${drv_dir}"/[0-9]*-*; do
        [[ -e "$dev_link" ]] || continue
        dev_id="$(basename "$dev_link")"
        [[ -w "${drv_dir}/unbind" ]] && printf '%s' "$dev_id" > "${drv_dir}/unbind" 2>/dev/null || true
    done
done
for mod in fusb303b pvrsrvkm; do
    if awk -v m="$mod" '$1 == m {found=1} END {exit !found}' /proc/modules 2>/dev/null; then
        modprobe -r "$mod" 2>/dev/null || rmmod "$mod" 2>/dev/null || true
    fi
done

# 5. Disable NVMe APST & lock Power State 0 (SN850X ships APST=Enabled -> PS4)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 6. Enforce eMMC ext4 endurance, Btrfs zstd:1 vault & dual-media queue sysfs (read_ahead_kb LAST)
for mnt in / /boot; do
    mountpoint -q "$mnt" 2>/dev/null || continue
    [[ "$(findmnt -no FSTYPE "$mnt" 2>/dev/null || true)" == "ext4" ]] || continue
    mount -o remount,noatime,nodiratime,commit=60 "$mnt" 2>/dev/null || true
done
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
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 1 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 128 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 7. InferBase 4-Hart SiFive PLIC IRQ Isolation:
#    CPU 0: nvme0q0..q4 PCI-MSI ONLY (DWC PCI-MSI hardware-fixed to CPU 0)
#    CPU 1: 50a40000.mbox (ESWIN 20T NPU) + 50a8..ae0000.mbox (4x AI DSP) + mmc0 + i2c + fan + pvt + usb3
#    CPU 2: end0 (bond0 slave 0)
#    CPU 3: end1 (bond0 slave 1) + xhci-hcd:usb1
pin_irq() {
    local pat="$1" cpus="$2" irq
    while IFS= read -r irq; do
        [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] || continue
        printf '%s' "$cpus" > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
    done < <(awk -v p="$pat" '$0 ~ p {sub(/:/,"",$1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)
}
pin_irq '50a40000\.mbox' '1'
pin_irq '50a[8ace]0000\.mbox' '1'
pin_irq 'mmc0' '1'
pin_irq '51838000\.i2c' '1'
pin_irq 'fan_control' '1'
pin_irq 'pvt' '1'
pin_irq 'xhci-hcd:usb3' '1'
pin_irq 'ttyS2' '1-3'
pin_irq 'end0' '2'
pin_irq 'end1' '3'
pin_irq 'xhci-hcd:usb1' '3'

# 8. Tune both st_gmac bond0 slaves for Hybrid load:
#    1024/1024 rings, rx-usecs=64 / tx-usecs=128 / tx-frames=16 (t02b_db_rx64 hybrid sweet spot),
#    GRO on, RPS=0xc (CPUs 2-3 ONLY: keeps CPU0 NVMe & CPU1 NPU/DSP clean), RFS=32768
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
        ethtool -C "$nic" rx-usecs 64 tx-usecs 128 tx-frames 16 >/dev/null 2>&1 || true
        ethtool -K "$nic" gro on >/dev/null 2>&1 || true
    fi
    for rxq in /sys/class/net/"$nic"/queues/rx-*; do
        [[ -d "$rxq" ]] || continue
        [[ -w "${rxq}/rps_cpus" ]] && echo c > "${rxq}/rps_cpus" 2>/dev/null || true
        [[ -w "${rxq}/rps_flow_cnt" ]] && echo 32768 > "${rxq}/rps_flow_cnt" 2>/dev/null || true
    done
done

# 9. Re-apply InferBase sysctls last (wins over any lower-numbered drop-in)
[[ -f /etc/sysctl.d/96-brakerbox-p550-inferbase.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-p550-inferbase.conf >/dev/null 2>&1 || true
EOF

WANT_TUNE_UNIT="[Unit]
Description=DREW-V Labs BrakerBox-P550:InferBase Hybrid 1.80 GHz, ESWIN 20T NPU, Thermal, PLIC IRQ & bond0 Tune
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
    systemctl enable brakerbox-p550-inferbase-tune.service >/dev/null 2>&1 || true
    TUNE_CHANGED="true"
fi

_RUNTIME_DRIFT="false"
[[ "$(cat /sys/class/devfreq/51c00000.eswin-npu/governor 2>/dev/null || echo "")" != "performance" ]] && _RUNTIME_DRIFT="true"
[[ "$(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/governor 2>/dev/null || echo "")" != "performance" ]] && _RUNTIME_DRIFT="true"
if [[ -d /sys/class/net/end0 ]] && command -v ethtool >/dev/null 2>&1; then
    [[ "$(ethtool -c end0 2>/dev/null | awk '/^rx-usecs:/ {print $2; exit}' || echo "")" != "64" ]] && _RUNTIME_DRIFT="true"
fi

if [[ "$TUNE_CHANGED" == "true" || "$RVDK_NPU_SCRUBBED" == "true" || "$_RUNTIME_DRIFT" == "true" ]] || ! systemctl is-active --quiet brakerbox-p550-inferbase-tune.service 2>/dev/null; then
    systemctl restart brakerbox-p550-inferbase-tune.service
    log_ok "Applied boot-persistent P550:InferBase hybrid runtime tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent P550:InferBase hybrid runtime tune already converged"
fi

log_brak "BrakerBox-P550:InferBase Edition DeepTune Complete!"
