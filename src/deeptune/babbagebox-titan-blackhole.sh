#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BabbageBox-Titan:Blackhole
# Path: brakerrak/src/deeptune/babbagebox-titan-blackhole.sh
#
# Usage:
#   bash src/deeptune/babbagebox-titan-blackhole.sh check [--pre-forge]
#   sudo bash src/deeptune/babbagebox-titan-blackhole.sh apply
#   bash src/deeptune/babbagebox-titan-blackhole.sh status
#
# Preconditions (fail-fast):
#   • Milk-V Titan (UltraRISC UR-DP1000, 8x UR-CP100 harts, >= 28 GiB RAM;
#     64 GiB ECC UDIMM recommended for Blackhole + PyTorch + QEMU .hef builds)
#   • Tenstorrent Blackhole PCIe accelerator seated (vendor 0x1e52, dev 0xb140)
#   • Onboard M.2 PCIe Gen4 x4 NVMe SSD (/dev/nvme*n1)
#   • (post-forge) /dev/tenstorrent/0, tenstorrent kmod, and tt-smi available
#
# Applied ML Workstation Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Stale DataBroker service/sysctl/udev cleanup (reclaims 2 MiB PG18
#      HugePages and retires postgresql/nfs-ganesha/pigeoncoop if switching role)
#   2. Tenstorrent Blackhole kmod options (power_policy=Y, 30s grace, fw_log=2),
#      UltraRISC UR-DP1000 corepvt-ultrarisc DKMS thermal driver restoration
#      (for RVCK PPA kernels missing CONFIG_SENSORS_COREPVT_ULTRARISC),
#      + boot-persistent 4 x 1 GiB coherent DMA HugePages per Blackhole card
#      mounted at /dev/hugepages-1G (mandatory on UR-DP1000 lacking Svpbmt WC)
#   3. ML Workstation kernel VM (vm.nr_hugepages=0, max_map_count=1048576,
#      128M/512M bounded dirty writeback, inotify=524288, THP=madvise) +
#      BBR/fq + 16 MiB TCP sysctls (96-babbagebox-titan-blackhole.conf)
#   4. SN850X NVMe dual-cluster queue udev rule (none, rq_affinity=2,
#      add_random=0, read_ahead_kb=512 LAST for Linux 6.12+) + APST=0/PS0 lock
#      (-62.2% idle-to-burst 4K read latency) + ext4 noatime,nodiratime,commit=60
#   5. ML engineering runtime env (GOMP_SPINCOUNT=0 for -35.5% ORT p99; never
#      exports OMP_PROC_BIND which causes 31.9x PyTorch->ORT affinity collapse),
#      opt-in jemalloc/4-zone helpers, unlimited memlock limits & IPv4-first
#      /etc/gai.conf (eliminates ULA IPv6 stalls on uv/cargo/docker/HF Hub)
#   6. Docker + QEMU x86_64 .hef container tuning (default-shm-size=4G,
#      overlay2, bounded logs, CPUWeight=50/IOWeight=50 yield drop-in) +
#      128M journald cap (preserves full DKMS/C++/Rust build toolchain)
#   7. Boot-persistent hardware tune unit (babbagebox-titan-blackhole-tune.service:
#      SN850X APST=0/PS0, queue attrs, ext4 alignment, st_gmac 1024 rings /
#      rx-usecs=32 / PLIC IRQ 7 / RPS fe, THP=madvise, Blackhole MRRS=4096B)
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
    brak_log_init "BRAKERRAK:TITAN-BLACKHOLE"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:TITAN-BLACKHOLE]\033[0m %s\n" "$1"; }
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
  babbagebox-titan-blackhole.sh check [--pre-forge]
  sudo babbagebox-titan-blackhole.sh apply
  babbagebox-titan-blackhole.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

MODPROBE_TT="/etc/modprobe.d/95-babbagebox-titan-blackhole.conf"
MODULES_LOAD_FILE="/etc/modules-load.d/babbagebox-blackhole.conf"
COREPVT_DKMS_VER="1.0"
COREPVT_SRC_DIR="/usr/src/corepvt-ultrarisc-${COREPVT_DKMS_VER}"
HP_SCRIPT="/usr/local/sbin/babbagebox-titan-hugepages.sh"
HP_SERVICE="/etc/systemd/system/babbagebox-titan-hugepages.service"
HP_MOUNT_UNIT='/etc/systemd/system/dev-hugepages\x2d1G.mount'
HP_MOUNT_POINT="/dev/hugepages-1G"
SYSCTL_FILE="/etc/sysctl.d/96-babbagebox-titan-blackhole.conf"
NVME_UDEV_FILE="/etc/udev/rules.d/61-babbagebox-titan-blackhole-nvme.rules"
PROFILE_ML="/etc/profile.d/95-babbagebox-blackhole.sh"
ENVD_ML="/etc/environment.d/95-babbagebox-blackhole.conf"
LIMITS_FILE="/etc/security/limits.d/95-babbagebox-titan-blackhole.conf"
GAI_CONF="/etc/gai.conf"
DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
DOCKER_DROPIN="/etc/systemd/system/docker.service.d/95-babbagebox-titan-blackhole.conf"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-babbagebox-titan-blackhole.conf"
TUNE_SCRIPT="/usr/local/sbin/babbagebox-titan-blackhole-tune.sh"
TUNE_SERVICE="/etc/systemd/system/babbagebox-titan-blackhole-tune.service"

_list_blackhole_bdfs() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local dev vendor devid
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        vendor="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        devid="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$vendor" == "0x1e52" && "$devid" == "0xb140" ]]; then
            basename "$dev"
        fi
    done
}

_detect_other_tt_devid() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local dev vendor devid
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        vendor="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        devid="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$vendor" == "0x1e52" && "$devid" != "0xb140" ]]; then
            printf '%s\n' "$devid"
            return 0
        fi
    done
    printf ''
}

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

_hp1g_sysfs_dir() {
    if [[ -d /sys/devices/system/node/node0/hugepages/hugepages-1048576kB ]]; then
        printf '/sys/devices/system/node/node0/hugepages/hugepages-1048576kB\n'
    elif [[ -d /sys/kernel/mm/hugepages/hugepages-1048576kB ]]; then
        printf '/sys/kernel/mm/hugepages/hugepages-1048576kB\n'
    else
        printf ''
    fi
}

_check_preconditions() {
    local -a missing=()

    # 1. Milk-V Titan / UR-DP1000 silicon & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BabbageBox-Titan:Blackhole requires bare-metal Milk-V Titan (UltraRISC UR-DP1000)")
    elif ! grep -qiE 'titan|dp1000|ultrarisc' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BabbageBox-Titan:Blackhole requires Milk-V Titan UR-DP1000)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (UR-DP1000 requires 8 UR-CP100 harts)")
    fi
    if (( mem_gb < 28 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 28 GiB (BabbageBox-Titan:Blackhole pins 4 GiB 1G DMA HugePages + ML/QEMU working sets)")
    fi

    # 2. Tenstorrent Blackhole PCIe accelerator presence (vendor 0x1e52, device 0xb140)
    local -a bh_bdfs=()
    local _b other_tt=""
    while IFS= read -r _b; do
        [[ -n "$_b" ]] && bh_bdfs+=("$_b")
    done < <(_list_blackhole_bdfs)

    if (( ${#bh_bdfs[@]} == 0 )); then
        other_tt="$(_detect_other_tt_devid)"
        if [[ "$other_tt" == "0x401e" ]]; then
            missing+=("Tenstorrent Wormhole detected (1e52:401e) instead of Blackhole (1e52:b140); BabbageBox-Titan:Blackhole targets Blackhole p100a/p150a/p150b/p150c")
        elif [[ "$other_tt" == "0xfaca" ]]; then
            missing+=("Legacy Tenstorrent Grayskull detected (1e52:faca) instead of Blackhole (1e52:b140)")
        elif [[ -n "$other_tt" ]]; then
            missing+=("Unrecognized Tenstorrent PCIe device (1e52:${other_tt#0x}) detected instead of Blackhole (1e52:b140)")
        else
            missing+=("Tenstorrent Blackhole PCIe accelerator missing: no PCIe device 1e52:b140 detected on PCIe Gen4 x16 bus")
        fi
    fi

    # 3. Onboard M.2 NVMe payload presence
    local nvme_cnt primary_nvme
    nvme_cnt="$(_count_nvme_drives)"
    primary_nvme="$(_detect_primary_nvme)"
    if (( nvme_cnt < 1 )) || [[ -z "$primary_nvme" ]]; then
        missing+=("NVMe storage missing: detected 0 NVMe drives. BabbageBox-Titan:Blackhole requires an onboard M.2 PCIe Gen4 NVMe SSD.")
    fi

    # 4. Post-forge runtime criteria (skipped under --pre-forge before Stage 5E runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        dev_root="${dev_root%/}"
        if [[ ! -c "${dev_root}/tenstorrent/0" ]]; then
            missing+=("Tenstorrent device node ${dev_root}/tenstorrent/0 missing (install tenstorrent-dkms >= 2.13.0 and load 'tenstorrent' kernel module)")
        fi
        if ! command -v tt-smi >/dev/null 2>&1 && [[ ! -x /usr/local/bin/tt-smi ]]; then
            missing+=("tt-smi CLI missing (install tt-smi with native riscv64 pyluwen/tt-umd into /usr/local/bin/tt-smi)")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BabbageBox-Titan:Blackhole:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi

    if (( mem_gb < 56 )); then
        log_warn "Detected ${mem_gb} GiB RAM; 64 GiB DDR4 ECC UDIMM is recommended for concurrent Blackhole + PyTorch + QEMU .hef builds."
    fi
    log_ok "All BabbageBox-Titan:Blackhole preconditions satisfied (blackhole=${bh_bdfs[*]:-ok}, nvme=${primary_nvme:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BabbageBox-Titan:Blackhole"
    _bh_bdfs="$(_list_blackhole_bdfs | tr '\n' ',' | sed 's/,$//')"
    _first_bdf="$(_list_blackhole_bdfs | head -n 1 || true)"
    _mrrs="n/a"; _lnk="n/a"
    if [[ -n "$_first_bdf" ]] && command -v lspci >/dev/null 2>&1; then
        _mrrs="$(lspci -vv -s "$_first_bdf" 2>/dev/null | awk '/MaxReadReq/ {for(i=1;i<=NF;i++) if($i=="MaxReadReq"){print $(i+1), $(i+2); exit}}' || echo n/a)"
        _lnk="$(lspci -vv -s "$_first_bdf" 2>/dev/null | awk -F'LnkSta:' '/LnkSta:/ {gsub(/^[[:space:]]+/,"",$2); print $2; exit}' || echo n/a)"
    fi
    _tt_pp="$(cat /sys/module/tenstorrent/parameters/power_policy 2>/dev/null || echo n/a)"
    _tt_gr="$(cat /sys/module/tenstorrent/parameters/idle_power_down_grace_ms 2>/dev/null || echo n/a)"
    _hp_dir="$(_hp1g_sysfs_dir)"
    _hp1g_tot="0"; _hp1g_free="0"
    if [[ -n "$_hp_dir" ]]; then
        _hp1g_tot="$(cat "${_hp_dir}/nr_hugepages" 2>/dev/null || echo 0)"
        _hp1g_free="$(cat "${_hp_dir}/free_hugepages" 2>/dev/null || echo 0)"
    fi
    _hp2m_tot="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _hp1g_mnt="$(findmnt -no FSTYPE,OPTIONS "$HP_MOUNT_POINT" 2>/dev/null || echo unmounted)"
    _thp="$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo n/a)"
    _pnvme="$(_detect_primary_nvme)"
    _pbase=""
    [[ -n "$_pnvme" ]] && _pbase="$(basename "$_pnvme")"
    _sched="n/a"; _rqa="n/a"; _ra="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _sched="$(cat "/sys/block/${_pbase}/queue/scheduler" 2>/dev/null || echo n/a)"
        _rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
    fi
    _ps_lat="$(cat /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || echo n/a)"
    _root_opts="$(findmnt -no OPTIONS / 2>/dev/null || echo n/a)"
    _qflags="$(awk '/^flags:/ {print $2; exit}' /proc/sys/fs/binfmt_misc/qemu-x86_64 2>/dev/null || echo absent)"
    _cc="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || echo n/a)"
    _qdisc="$(cat /proc/sys/net/core/default_qdisc 2>/dev/null || echo n/a)"
    _pvt_kmod="$([[ -d /sys/module/corepvt_ultrarisc ]] && echo loaded || echo absent)"
    _pvt_peak="n/a"
    for _hw in /sys/class/hwmon/hwmon*; do
        [[ -r "${_hw}/name" ]] || continue
        if [[ "$(tr -d '[:space:]' < "${_hw}/name" 2>/dev/null || true)" == "corepvt_ultrarisc" ]]; then
            _pvt_peak="$(awk 'BEGIN{m=-999999} $1+0>m{m=$1+0} END{if(m>-999999) printf "%.1fC", m/1000.0; else print "n/a"}' "${_hw}"/temp*_input 2>/dev/null || echo n/a)"
            break
        fi
    done
    printf "  • Blackhole PCIe    : %s (LnkSta=%s | MRRS=%s | power_policy=%s | grace_ms=%s)\n" "${_bh_bdfs:-missing}" "${_lnk:-n/a}" "${_mrrs:-n/a}" "$_tt_pp" "$_tt_gr"
    printf "  • UR-DP1000 PVT     : kmod=%s | peak_die=%s\n" "$_pvt_kmod" "$_pvt_peak"
    printf "  • 1GiB DMA HugePages: total=%s free=%s (2MiB=%s | %s=%s)\n" "$_hp1g_tot" "$_hp1g_free" "$_hp2m_tot" "$HP_MOUNT_POINT" "$_hp1g_mnt"
    printf "  • Kernel VM / THP   : %s | THP=%s | TCP=%s+%s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged" || echo "missing")" "$_thp" "$_cc" "$_qdisc"
    printf "  • Primary NVMe      : %s (sched=%s, rqa=%s, ra=%s KiB, ps_max_lat=%s us)\n" "${_pnvme:-none}" "$_sched" "$_rqa" "$_ra" "$_ps_lat"
    printf "  • Root ext4 Mount   : %s\n" "$_root_opts"
    printf "  • ML Runtime Env    : %s | QEMU x86_64 binfmt=%s | jemalloc=%s\n" \
        "$([[ -f "$PROFILE_ML" && -f "$ENVD_ML" ]] && echo "converged (GOMP_SPINCOUNT=0)" || echo "missing")" \
        "$_qflags" \
        "$([[ -e /usr/lib/riscv64-linux-gnu/libjemalloc.so.2 ]] && echo present || echo absent)"
    printf "  • Docker .hef Tune  : daemon=%s | cgroup=%s\n" \
        "$([[ -f "$DOCKER_DAEMON_JSON" ]] && echo converged || echo absent)" \
        "$([[ -f "$DOCKER_DROPIN" ]] && echo converged || echo absent)"
    printf "  • Boot Services     : hugepages=%s | mount=%s | hw-tune=%s\n" \
        "$(systemctl is-enabled babbagebox-titan-hugepages.service 2>/dev/null || echo disabled)" \
        "$(systemctl is-enabled 'dev-hugepages\x2d1G.mount' 2>/dev/null || echo disabled)" \
        "$(systemctl is-enabled babbagebox-titan-blackhole-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'babbagebox-titan-blackhole.sh apply'."
fi

# Attempt to load tenstorrent kmod before post-forge check if module is installed
if [[ ! -c /dev/tenstorrent/0 ]] && modinfo tenstorrent >/dev/null 2>&1; then
    modprobe tenstorrent 2>/dev/null || true
    sleep 1
fi

_check_preconditions

# ------------------------------------------------------------------------------
# 1. Stale DataBroker service & config cleanup (idempotent role transition)
# ------------------------------------------------------------------------------
_STALE_DB_UNITS=(
    postgresql@18-main.service
    postgresql.service
    nfs-ganesha.service
    pigeoncoop.service
    brakerbox-titan-blackdrive-tune.service
    brakerbox-titan-bidrive-tune.service
    brakerbox-titan-blackvault-tune.service
)
_retired_units=()
for _u in "${_STALE_DB_UNITS[@]}"; do
    _ust="$(systemctl is-enabled "$_u" 2>/dev/null || true)"
    if systemctl is-active --quiet "$_u" 2>/dev/null || [[ "$_ust" == "enabled" ]]; then
        systemctl disable --now "$_u" >/dev/null 2>&1 || true
        _retired_units+=("$_u")
    fi
done

_STALE_FILES=(
    /etc/sysctl.d/96-brakerbox-titan-blackdrive.conf
    /etc/sysctl.d/96-brakerbox-titan-bidrive.conf
    /etc/sysctl.d/96-brakerbox-titan-blackvault.conf
    /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    /etc/udev/rules.d/61-brakerbox-titan-blackdrive-nvme.rules
    /etc/udev/rules.d/61-brakerbox-titan-bidrive-nvme.rules
    /etc/modprobe.d/90-rvdk-titan-deeptune.conf
)
_removed_stale=()
for _sf in "${_STALE_FILES[@]}"; do
    if [[ -f "$_sf" ]]; then
        rm -f "$_sf"
        _removed_stale+=("$(basename "$_sf")")
    fi
done

if (( ${#_retired_units[@]} > 0 || ${#_removed_stale[@]} > 0 )); then
    log_ok "Cleaned stale DataBroker remnants (units=${#_retired_units[@]}, configs=${#_removed_stale[@]})"
else
    log_skip "No stale DataBroker services or configs present"
fi

# Reclaim any stranded 2 MiB HugePages immediately before 1 GiB DMA HugePage allocation
_cur_2m="$(awk '/^HugePages_Total:/ {print $2; exit}' /proc/meminfo 2>/dev/null || echo 0)"
if (( _cur_2m > 0 )) && [[ -w /proc/sys/vm/nr_hugepages ]]; then
    echo 0 > /proc/sys/vm/nr_hugepages 2>/dev/null || true
    log_ok "Reclaimed ${_cur_2m} stranded 2 MiB HugePages back to general ML memory pool"
fi

# ------------------------------------------------------------------------------
# 2. Tenstorrent Blackhole driver persistence & 4 x 1 GiB coherent DMA HugePages
#    (UR-DP1000 lacks Svpbmt write-combining: host MMIO caps at 32 MB/s while
#     PCIe DMA is hardware cache-coherent -> 1 GiB HugePages are mandatory)
# ------------------------------------------------------------------------------
WANT_MODPROBE_TT="# DREW-V Labs // BabbageBox-Titan:Blackhole Tenstorrent KMD Tuning
# - power_policy=Y: drops ASIC to 16 W / 800 MHz when idle (1.51 ms warm wake)
# - idle_power_down_grace_ms=30000: avoids ARC power-state thrash across back-to-back ML runs
# - fw_log_level=2: concise warning/error telemetry without dmesg spam
options tenstorrent power_policy=Y idle_power_down_grace_ms=30000 fw_log_level=2"

TT_MOD_DIRTY="false"
if ! printf '%s\n' "$WANT_MODPROBE_TT" | cmp -s - "$MODPROBE_TT" 2>/dev/null; then
    printf '%s\n' "$WANT_MODPROBE_TT" | brak_atomic_write "$MODPROBE_TT" 0644
    TT_MOD_DIRTY="true"
fi

WANT_MODULES_LOAD="# DREW-V Labs // BabbageBox-Titan:Blackhole Boot Modules
tenstorrent
corepvt-ultrarisc
tcp_bbr
sch_fq"

if ! printf '%s\n' "$WANT_MODULES_LOAD" | cmp -s - "$MODULES_LOAD_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_MODULES_LOAD" | brak_atomic_write "$MODULES_LOAD_FILE" 0644
    TT_MOD_DIRTY="true"
fi
modprobe tcp_bbr sch_fq 2>/dev/null || true

# Apply writable runtime parameters live without disrupting active device handles
_cur_pp="$(cat /sys/module/tenstorrent/parameters/power_policy 2>/dev/null || true)"
_cur_gr="$(cat /sys/module/tenstorrent/parameters/idle_power_down_grace_ms 2>/dev/null || true)"
_cur_fwl="$(cat /sys/module/tenstorrent/parameters/fw_log_level 2>/dev/null || true)"
if [[ "$_cur_pp" != "Y" && -w /sys/module/tenstorrent/parameters/power_policy ]]; then
    echo Y > /sys/module/tenstorrent/parameters/power_policy 2>/dev/null || true
    TT_MOD_DIRTY="true"
fi
if [[ "$_cur_gr" != "30000" && -w /sys/module/tenstorrent/parameters/idle_power_down_grace_ms ]]; then
    echo 30000 > /sys/module/tenstorrent/parameters/idle_power_down_grace_ms 2>/dev/null || true
    TT_MOD_DIRTY="true"
fi
if [[ "$_cur_fwl" != "2" && -w /sys/module/tenstorrent/parameters/fw_log_level ]]; then
    echo 2 > /sys/module/tenstorrent/parameters/fw_log_level 2>/dev/null || true
    TT_MOD_DIRTY="true"
fi

if [[ "$TT_MOD_DIRTY" == "true" ]]; then
    log_ok "Converged Tenstorrent Blackhole driver options & boot modules (${MODPROBE_TT})"
else
    log_skip "Tenstorrent Blackhole driver options & boot modules already converged"
fi

# 2B. UltraRISC UR-DP1000 on-die PVT thermal/voltage driver (corepvt-ultrarisc)
#     The ultrarisc-tech/rvck 6.6.141 PPA kernel leaves CONFIG_SENSORS_COREPVT_ULTRARISC unset,
#     leaving /soc/pvt@110D0000 (ultrarisc,dp1000-pvt) unbound and breaking both host-os
#     CPU/SoC thermal telemetry and cpu-ec-reporter (core_temp_rpt.service). Build and install
#     the upstream GPL-2.0 driver out-of-tree via DKMS when absent from the running kernel.
_HAS_DP1000_PVT="false"
if [[ -d /sys/devices/platform/soc/110d0000.pvt ]] \
    || grep -rql 'ultrarisc,dp1000-pvt' /sys/bus/platform/devices/*/of_node/compatible 2>/dev/null; then
    _HAS_DP1000_PVT="true"
fi

if [[ "$_HAS_DP1000_PVT" == "true" ]]; then
    _KVER="$(uname -r)"
    if modinfo -k "$_KVER" corepvt-ultrarisc >/dev/null 2>&1; then
        if [[ -d /sys/module/corepvt_ultrarisc ]]; then
            log_skip "UltraRISC UR-DP1000 PVT thermal driver already converged (corepvt_ultrarisc)"
        else
            modprobe corepvt-ultrarisc 2>/dev/null || true
            log_ok "Loaded UltraRISC UR-DP1000 PVT thermal driver (corepvt_ultrarisc)"
        fi
    elif [[ ! -d "/lib/modules/${_KVER}/build" ]] || ! command -v dkms >/dev/null 2>&1; then
        log_warn "corepvt-ultrarisc absent for ${_KVER} and dkms/kernel-headers unavailable; skipping DKMS build"
    else
        read -r -d '' WANT_COREPVT_C <<'EOF' || true
// SPDX-License-Identifier: GPL-2.0
/* Driver for UltraRISC Core PVT
 *
 * Copyright(C) 2025 UltraRISC Technology (Shanghai) Co., Ltd.
 *
 * Author:  wangjia <wangjia@ultrarisc.com>
 */

#include <linux/device.h>
#include <linux/module.h>
#include <linux/hwmon-sysfs.h>
#include <linux/hwmon.h>
#include <linux/of.h>
#include <linux/platform_device.h>
#include <linux/types.h>
#include <linux/io.h>

#define COREPVT_CHL_OFFSET	0x1000
#define COREPVT_REG_CIR		0x0
#define COREPVT_REG_PSCR	0x04
#define COREPVT_REG_CFDR	0x08
#define COREPVT_REG_DOR		0x0C
#define COREPVT_REG_ICR		0x10
#define COREPVT_REG_IER		0x14
#define COREPVT_REG_IMSR	0x18
#define COREPVT_REG_IRSR	0x1C

#define PVT_MAX_CHANNEL		64
#define PVT_TRIM_DEFAULT	0x7

struct corepvt_channel_config {
	const char *label;
	u32 trim;
};

struct corepvt_cal_data {
	u32 val_offset;
	u32 val_lsb;
};

struct corepvt_data {
	const struct hwmon_chip_info *chip_info;
	u64 temp_chl_mask;
	u64 vol_chl_mask;
};

struct corepvt_hwmon {
	struct device *dev;
	struct device *hwmon;

	void __iomem *regs;
	int irq;
	int clk_freq;
	int channels;
	const struct hwmon_chip_info *chip_info;
	struct corepvt_channel_config config[PVT_MAX_CHANNEL];
	const struct corepvt_data *pvt_data;
	raw_spinlock_t lock;
};

#define COREPVT_VOLTAGE_DATA_BASE	2065100	/* 2065.1 */
#define COREPVT_VOLTAGE_LSB		1682	/* 1.682 mV */
#define COREPVT_TEMP_DATA_BASE		27049000 /* 2704.9 */
#define COREPVT_TEMP_LSB		22632	/* 2.2632 Celsius */

static int corepvt_read_vol(struct corepvt_hwmon *pvt,
			    int channel, long *val)
{
	void __iomem *chl_base;
	unsigned long flag;
	u32 dout;
	u32 chl_offset = 0;

	// Assume that the voltage channel is continuous
	chl_offset = __ffs64(pvt->pvt_data->vol_chl_mask);
	chl_base = pvt->regs + COREPVT_CHL_OFFSET * (channel + chl_offset);

	raw_spin_lock_irqsave(&pvt->lock, flag);
	dout = readl_relaxed(chl_base + COREPVT_REG_DOR);
	raw_spin_unlock_irqrestore(&pvt->lock, flag);

	*val = ((long)dout * 1000 - COREPVT_VOLTAGE_DATA_BASE) / COREPVT_VOLTAGE_LSB;

	return 0;
}

static int corepvt_read_temp(struct corepvt_hwmon *pvt,
			     int channel, long *val)
{
	void __iomem *chl_base;
	unsigned long flag;
	u32 dout;
	u32 chl_offset = 0;

	// Assume that the temperature channel is continuous
	chl_offset = __ffs64(pvt->pvt_data->temp_chl_mask);
	chl_base = pvt->regs + COREPVT_CHL_OFFSET * (channel + chl_offset);

	raw_spin_lock_irqsave(&pvt->lock, flag);
	dout = readl_relaxed(chl_base + COREPVT_REG_DOR);
	raw_spin_unlock_irqrestore(&pvt->lock, flag);

	*val = ((long)dout * 10000 - COREPVT_TEMP_DATA_BASE) * 1000 / COREPVT_TEMP_LSB;

	return 0;
}

static umode_t corepvt_is_visible(const void *drvdata, enum hwmon_sensor_types type,
				  u32 attr, int channel)
{
	const struct corepvt_hwmon *pvt = drvdata;

	if (channel >= pvt->channels)
		return 0;

	switch (type) {
	case hwmon_in:
		switch (attr) {
		case hwmon_in_input:
		case hwmon_in_label:
			return 0444;
		}
	break;
	case hwmon_temp:
		switch (attr) {
		case hwmon_temp_input:
		case hwmon_temp_type:
		case hwmon_temp_label:
			return 0444;
		}
	break;
	default:
		return 0;
	}

	return 0;
}

static int corepvt_read(struct device *dev, enum hwmon_sensor_types type,
			u32 attr, int channel, long *val)
{
	struct corepvt_hwmon *pvt = dev_get_drvdata(dev);

	switch (type) {
	case hwmon_in:
		switch (attr) {
		case hwmon_in_input:
			return corepvt_read_vol(pvt, channel, val);
		}
	break;
	case hwmon_temp:
		switch (attr) {
		case hwmon_temp_type:
			*val = 1;
			return 0;
		case hwmon_temp_input:
			return corepvt_read_temp(pvt, channel, val);
		}
	break;
	default:
		return -EOPNOTSUPP;
	}

	return -ENODATA;
}

static int corepvt_read_string(struct device *dev, enum hwmon_sensor_types type,
			       u32 attr, int channel, const char **str)
{
	struct corepvt_hwmon *pvt = dev_get_drvdata(dev);
	u32 chl_offset = 0;

	switch (type) {
	case hwmon_in:
		chl_offset = __ffs64(pvt->pvt_data->vol_chl_mask);
	break;
	case hwmon_temp:
		chl_offset = __ffs64(pvt->pvt_data->temp_chl_mask);
	break;
	default:
		return -ENODATA;
	break;
	}

	*str = pvt->config[channel + chl_offset].label;

	return 0;
}

/*
 * corepvt init process:
 *	1. config SETUP time, should be 10us, set PSCR register
 *	2. config CLKIN, should be 4MHz, set CFDR register
 *	3. (TODO)config interrupt, set ICR/IER/IMSR/IRSR
 *	4. config TRIM and enable PVT, set CIR
 */
static int corepvt_init(struct corepvt_hwmon *pvt)
{
	void __iomem *chl_base;
	unsigned long flag;
	/*
	 * SETUP time 10us = 100KHz
	 * PSCR = CLK_FREQ / 100KHz
	 */
	u32 pscr_val = pvt->clk_freq / 100000;
	/*
	 * CFDR = CLK_FREQ / 4MHz / 2
	 */
	u32 cfdr_val = pvt->clk_freq / 8000000;
	/*
	 * CIR:
	 *	bit[0]: PU_VTDC, set 1 to enable pvt
	 *	bit[5:2]: TRIM
	 */
	u32 cir_val;

	raw_spin_lock_irqsave(&pvt->lock, flag);
	for (int i = 0; i < pvt->channels; i++) {
		chl_base = pvt->regs + COREPVT_CHL_OFFSET * i;
		cir_val = (pvt->config[i].trim << 2) | 0x01;
		writel_relaxed(pscr_val, chl_base + COREPVT_REG_PSCR);
		writel_relaxed(cfdr_val, chl_base + COREPVT_REG_CFDR);
		writel_relaxed(cir_val, chl_base + COREPVT_REG_CIR);
	}
	raw_spin_unlock_irqrestore(&pvt->lock, flag);

	return 0;
}

static const struct hwmon_ops corepvt_hwmon_ops = {
	.is_visible = corepvt_is_visible,
	.read = corepvt_read,
	.read_string = corepvt_read_string,
};

static int corepvt_probe_channel_from_dt(struct platform_device *pdev, struct corepvt_hwmon *pvt)
{
	struct device_node *child;
	int ret;
	u32 channel;
	const char *label;
	u32 trim;

	for_each_child_of_node(pdev->dev.of_node, child) {
		if (!of_node_name_eq(child, "channel"))
			continue;

		ret = of_property_read_u32(child, "reg", &channel);
		if (ret)
			goto node_put;

		ret = of_property_read_string(child, "label", &label);
		if (ret)
			goto node_put;

		if (of_property_present(child, "trim"))
			of_property_read_u32(child, "trim", &trim);
		else
			trim = PVT_TRIM_DEFAULT;

		pvt->config[channel].label = label;
		pvt->config[channel].trim = trim;
	}

	return 0;

node_put:
	of_node_put(child);
	return ret;
}

static int corepvt_probe(struct platform_device *pdev)
{
	struct corepvt_hwmon *pvt;
	const struct corepvt_data *pvt_data;
	int ret;

	pvt = devm_kzalloc(&pdev->dev, sizeof(*pvt), GFP_KERNEL);
	if (!pvt)
		return -ENOMEM;

	pvt->regs = devm_platform_ioremap_resource(pdev, 0);
	if (IS_ERR(pvt->regs)) {
		dev_err(&pdev->dev, "get ioremap resource failed\n");
		ret = -EINVAL;
		goto free_pvt;
	}

	if (device_property_present(&pdev->dev, "interrupts"))
		pvt->irq = platform_get_irq(pdev, 0);

	ret = device_property_read_u32(&pdev->dev, "clock-frequency", &pvt->clk_freq);
	if (ret) {
		dev_err(&pdev->dev, "get clock-frequency failed\n");
		goto free_pvt;
	}

	ret = device_property_read_u32(&pdev->dev, "channels", &pvt->channels);
	if (ret) {
		dev_err(&pdev->dev, "get channels failed\n");
		goto free_pvt;
	}

	pvt_data = device_get_match_data(&pdev->dev);
	if (!pvt_data) {
		dev_err(&pdev->dev, "No chip info found\n");
		ret = -ENODATA;
		goto free_pvt;
	}

	pvt->dev = &pdev->dev;
	pvt->chip_info = pvt_data->chip_info;
	pvt->pvt_data = pvt_data;

	if (pdev->dev.of_node) {
		ret = corepvt_probe_channel_from_dt(pdev, pvt);
		if (ret)
			dev_warn(&pdev->dev, "WARN: probe channel failed\n");
	}

	pvt->hwmon = devm_hwmon_device_register_with_info(&pdev->dev, "corepvt_ultrarisc",
							  pvt, pvt->chip_info,
							  NULL);
	if (IS_ERR(pvt->hwmon)) {
		dev_err(&pdev->dev, "register hwmon failed(%ld)\n", PTR_ERR(pvt->hwmon));
		ret = -EINVAL;
		goto free_pvt;
	}

	pvt->dev = &pdev->dev;
	raw_spin_lock_init(&pvt->lock);

	// Config and enable corepvt
	corepvt_init(pvt);

	return 0;

free_pvt:
	devm_kfree(&pdev->dev, pvt);
	return ret;
}

static const struct hwmon_channel_info * const ur_dp1000_channel_info[] = {
	HWMON_CHANNEL_INFO(temp,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL,
			   HWMON_T_INPUT | HWMON_T_LABEL),
	HWMON_CHANNEL_INFO(in,
			   HWMON_I_INPUT | HWMON_I_LABEL,
			   HWMON_I_INPUT | HWMON_I_LABEL),
	NULL
};

static const struct hwmon_chip_info ur_dp1000_chip_info = {
	.ops = &corepvt_hwmon_ops,
	.info = ur_dp1000_channel_info,
};

static struct corepvt_data ur_dp1000_pvt_data = {
	.chip_info = &ur_dp1000_chip_info,
	.temp_chl_mask = GENMASK_ULL(10, 0),
	.vol_chl_mask = GENMASK_ULL(12, 11)
};

static const struct of_device_id corepvt_of_match[] = {
	{ .compatible = "ultrarisc,dp1000-pvt", .data = &ur_dp1000_pvt_data },
	{ }
};
MODULE_DEVICE_TABLE(of, corepvt_of_match);

static struct platform_driver corepvt_driver = {
	.probe = corepvt_probe,
	.driver = {
		.name = "corepvt-ultrarisc",
		.of_match_table = corepvt_of_match
	}
};
module_platform_driver(corepvt_driver);

MODULE_AUTHOR("Jia Wang <wangjia@ultrarisc.com>");
MODULE_DESCRIPTION("corepvt-ultrarisc driver");
MODULE_LICENSE("GPL");
EOF

        read -r -d '' WANT_COREPVT_MAKE <<'EOF' || true
obj-m += corepvt-ultrarisc.o
KDIR ?= /lib/modules/$(shell uname -r)/build

all:
	$(MAKE) -C $(KDIR) M=$(PWD) modules

clean:
	$(MAKE) -C $(KDIR) M=$(PWD) clean
EOF

        WANT_COREPVT_DKMS="PACKAGE_NAME=\"corepvt-ultrarisc\"
PACKAGE_VERSION=\"${COREPVT_DKMS_VER}\"
BUILT_MODULE_NAME[0]=\"corepvt-ultrarisc\"
DEST_MODULE_LOCATION[0]=\"/updates/dkms\"
AUTOINSTALL=\"yes\""

        if ! printf '%s\n' "$WANT_COREPVT_C" | cmp -s - "${COREPVT_SRC_DIR}/corepvt-ultrarisc.c" 2>/dev/null; then
            printf '%s\n' "$WANT_COREPVT_C" | brak_atomic_write "${COREPVT_SRC_DIR}/corepvt-ultrarisc.c" 0644
        fi
        if ! printf '%s\n' "$WANT_COREPVT_MAKE" | cmp -s - "${COREPVT_SRC_DIR}/Makefile" 2>/dev/null; then
            printf '%s\n' "$WANT_COREPVT_MAKE" | brak_atomic_write "${COREPVT_SRC_DIR}/Makefile" 0644
        fi
        if ! printf '%s\n' "$WANT_COREPVT_DKMS" | cmp -s - "${COREPVT_SRC_DIR}/dkms.conf" 2>/dev/null; then
            printf '%s\n' "$WANT_COREPVT_DKMS" | brak_atomic_write "${COREPVT_SRC_DIR}/dkms.conf" 0644
        fi

        if ! grep -q "corepvt-ultrarisc" < <(dkms status "corepvt-ultrarisc/${COREPVT_DKMS_VER}" 2>/dev/null); then
            dkms add -m corepvt-ultrarisc -v "${COREPVT_DKMS_VER}" >/dev/null
        fi
        dkms build -m corepvt-ultrarisc -v "${COREPVT_DKMS_VER}" -k "${_KVER}" >/dev/null
        dkms install -m corepvt-ultrarisc -v "${COREPVT_DKMS_VER}" -k "${_KVER}" >/dev/null
        modprobe corepvt-ultrarisc 2>/dev/null || true
        log_ok "Built and loaded UltraRISC UR-DP1000 corepvt-ultrarisc DKMS thermal driver (kver=${_KVER})"
    fi
fi

read -r -d '' WANT_HP_SCRIPT <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BabbageBox-Titan:Blackhole 1 GiB Coherent DMA HugePage Allocator
# Allocates 4 x 1 GiB contiguous HugePages per seated Tenstorrent Blackhole (1e52:b140).
set -euo pipefail

bh_count=0
for dev in /sys/bus/pci/devices/*; do
    [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
    v="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
    d="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
    if [[ "$v" == "0x1e52" && "$d" == "0xb140" ]]; then
        bh_count=$(( bh_count + 1 ))
    fi
done
(( bh_count < 1 )) && bh_count=1

# Cap at 4 GiB per card (never exceed 25% of system RAM)
mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 32)"
max_1g=$(( mem_gb / 4 ))
target_1g=$(( bh_count * 4 ))
(( target_1g > max_1g )) && target_1g="$max_1g"
(( target_1g < 1 )) && target_1g=1

hp_file="/sys/devices/system/node/node0/hugepages/hugepages-1048576kB/nr_hugepages"
if [[ ! -w "$hp_file" ]]; then
    hp_file="/sys/kernel/mm/hugepages/hugepages-1048576kB/nr_hugepages"
fi
[[ -w "$hp_file" ]] || exit 0

cur_1g="$(cat "$hp_file" 2>/dev/null || echo 0)"
if (( cur_1g < target_1g )); then
    [[ -w /proc/sys/vm/compact_memory ]] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null || true
    echo "$target_1g" > "$hp_file" 2>/dev/null || true
    cur_1g="$(cat "$hp_file" 2>/dev/null || echo 0)"
    if (( cur_1g < target_1g )); then
        sync
        echo 3 > /proc/sys/vm/drop_caches 2>/dev/null || true
        [[ -w /proc/sys/vm/compact_memory ]] && echo 1 > /proc/sys/vm/compact_memory 2>/dev/null || true
        echo "$target_1g" > "$hp_file" 2>/dev/null || true
    fi
fi

mkdir -p /dev/hugepages-1G
chmod 0777 /dev/hugepages-1G 2>/dev/null || true
EOF

WANT_HP_SERVICE="[Unit]
Description=DREW-V Labs BabbageBox-Titan:Blackhole 1 GiB DMA HugePages Allocator
After=local-fs.target
Before=dev-hugepages\\x2d1G.mount multi-user.target

[Service]
Type=oneshot
ExecStart=${HP_SCRIPT}
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target"

WANT_HP_MOUNT="[Unit]
Description=Tenstorrent Blackhole 1 GiB Coherent DMA HugePages (hugetlbfs)
After=babbagebox-titan-hugepages.service local-fs.target
Wants=babbagebox-titan-hugepages.service
Before=multi-user.target

[Mount]
What=hugetlbfs
Where=${HP_MOUNT_POINT}
Type=hugetlbfs
Options=pagesize=1G,mode=0777,nosuid,nodev

[Install]
WantedBy=multi-user.target"

HP_DIRTY="false"
if ! printf '%s\n' "$WANT_HP_SCRIPT" | cmp -s - "$HP_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_HP_SCRIPT" | brak_atomic_write "$HP_SCRIPT" 0755
    HP_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_HP_SERVICE" | cmp -s - "$HP_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_HP_SERVICE" | brak_atomic_write "$HP_SERVICE" 0644
    HP_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_HP_MOUNT" | cmp -s - "$HP_MOUNT_UNIT" 2>/dev/null; then
    printf '%s\n' "$WANT_HP_MOUNT" | brak_atomic_write "$HP_MOUNT_UNIT" 0644
    HP_DIRTY="true"
fi

_hp_dir="$(_hp1g_sysfs_dir)"
_cur_1g="0"
[[ -n "$_hp_dir" ]] && _cur_1g="$(cat "${_hp_dir}/nr_hugepages" 2>/dev/null || echo 0)"
_bh_cnt="$(_list_blackhole_bdfs | wc -l | tr -d ' ')"
(( _bh_cnt < 1 )) && _bh_cnt=1
_want_1g=$(( _bh_cnt * 4 ))
_hp_mounted="false"
if [[ "$(findmnt -no FSTYPE "$HP_MOUNT_POINT" 2>/dev/null || true)" == "hugetlbfs" ]]; then
    _hp_mounted="true"
fi

if [[ "$HP_DIRTY" == "true" ]] \
    || ! systemctl is-enabled --quiet babbagebox-titan-hugepages.service 2>/dev/null \
    || ! systemctl is-enabled --quiet 'dev-hugepages\x2d1G.mount' 2>/dev/null \
    || (( _cur_1g < _want_1g )) \
    || [[ "$_hp_mounted" != "true" ]]; then
    mkdir -p "$HP_MOUNT_POINT"
    systemctl daemon-reload
    systemctl enable babbagebox-titan-hugepages.service >/dev/null
    systemctl enable 'dev-hugepages\x2d1G.mount' >/dev/null
    systemctl restart babbagebox-titan-hugepages.service
    systemctl start 'dev-hugepages\x2d1G.mount'
    _cur_1g="$(cat "${_hp_dir}/nr_hugepages" 2>/dev/null || echo 0)"
    log_ok "Converged Blackhole 1 GiB coherent DMA HugePages (allocated=${_cur_1g}x1G, mounted=${HP_MOUNT_POINT})"
else
    log_skip "Blackhole 1 GiB coherent DMA HugePages already converged (${_cur_1g}x1G @ ${HP_MOUNT_POINT})"
fi

# ------------------------------------------------------------------------------
# 3. ML Workstation kernel VM, map-count, inotify & BBR+fq 16 MiB TCP sysctls
# ------------------------------------------------------------------------------
WANT_SYSCTL="# DREW-V Labs // BabbageBox-Titan:Blackhole Kernel VM & Network Tuning
# Target: Milk-V Titan (8x UR-CP100 @ 2.0GHz, 64GB ECC, Blackhole p150a, SN850X)
# 1. Network: BBR + fq + 16 MiB TCP buffers for multi-GB model/dataset/Docker transfers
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

# 2. ML Workstation VM: keep 2 MiB pool at 0 (1 GiB DMA pool owns Blackhole pinning),
#    high mmap ceiling for PyTorch/ONNX/QEMU TCG, byte-bounded 128M/512M writeback
vm.nr_hugepages = 0
vm.max_map_count = 1048576
vm.dirty_background_bytes = 134217728
vm.dirty_bytes = 536870912
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 262144
vm.swappiness = 1

# 3. Developer & ML dataset watcher headroom
fs.inotify.max_user_watches = 524288
fs.inotify.max_user_instances = 1024
fs.file-max = 2097152"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied Blackhole ML workstation VM & BBR TCP sysctls (${SYSCTL_FILE})"
else
    _cur_cc="$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || true)"
    _cur_mc="$(cat /proc/sys/vm/max_map_count 2>/dev/null || echo 0)"
    if [[ "$_cur_cc" != "bbr" ]] || (( _cur_mc < 1048576 )); then
        sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi
    log_skip "Blackhole ML workstation VM & BBR TCP sysctls already converged (${SYSCTL_FILE})"
fi

# Ensure THP=madvise (proven winner for mixed PyTorch CNN +14%, ORT -20% p99, QEMU +9%)
_thp_en="$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true)"
if [[ -w /sys/kernel/mm/transparent_hugepage/enabled && "$_thp_en" != *"[madvise]"* ]]; then
    echo madvise > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
    [[ -w /sys/kernel/mm/transparent_hugepage/defrag ]] && echo madvise > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true
    log_ok "Aligned live Transparent HugePages policy to madvise"
else
    log_skip "Transparent HugePages policy already aligned (madvise)"
fi

# ------------------------------------------------------------------------------
# 4. SN850X NVMe dual-cluster queue udev (read_ahead_kb=512 LAST for Linux 6.12+),
#    APST=0 / PS0 lock (-62.2% idle-to-burst 4K read) & ext4 root alignment
# ------------------------------------------------------------------------------
WANT_NVME_UDEV='# DREW-V Labs // BabbageBox-Titan:Blackhole NVMe Dual-Cluster Queue Tuning
# UR-DP1000 dual 4-hart L3 clusters: keep NVMe completions on submitting hart (rq_affinity=2).
# Align read_ahead_kb=512 with SN850X MDTS=7 (512 KiB) for multi-GB model checkpoint loads.
# Order matters on Linux 6.12+: add_random resets read_ahead_kb, so read_ahead_kb is strictly LAST.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"'

if ! printf '%s\n' "$WANT_NVME_UDEV" | cmp -s - "$NVME_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_NVME_UDEV" | brak_atomic_write "$NVME_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/scheduler" ]]     && echo none > "${_nv}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_nv}/queue/rq_affinity" ]]   && echo 2    > "${_nv}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]]    && echo 0    > "${_nv}/queue/add_random" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 512  > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied Blackhole NVMe queue udev rule & live sysfs (ra=512K, ${NVME_UDEV_FILE})"
else
    # Quietly re-assert 512 KiB if upstream RVDK Layer 3 temporarily wrote 256 KiB before Stage 5F
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/scheduler" ]]     && echo none > "${_nv}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_nv}/queue/rq_affinity" ]]   && echo 2    > "${_nv}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]]    && echo 0    > "${_nv}/queue/add_random" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && echo 512  > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_skip "Blackhole NVMe queue udev rule already converged (${NVME_UDEV_FILE})"
fi

# Disable SN850X APST & lock Power State 0 live (-62.2% idle-to-burst 4K read latency)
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

# Remount NVMe ext4 root with noatime,nodiratime,commit=60
_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
_root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
if [[ "$_root_src" == /dev/nvme* && "$_root_fstype" == "ext4" ]]; then
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",commit=60,"* ]]; then
        mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
        log_ok "Remounted NVMe ext4 root (${_root_src}) with noatime,nodiratime,commit=60"
    else
        log_skip "NVMe ext4 root mount (${_root_src}) already aligned (noatime,nodiratime,commit=60)"
    fi
fi

# ------------------------------------------------------------------------------
# 5. ML engineering runtime env, limits, IPv4-first gai.conf & runtime helpers
#    (NEVER globally export OMP_PROC_BIND: PyTorch locks main thread affinity
#     to CPU 0, collapsing downstream ONNX Runtime by 31.9x!)
# ------------------------------------------------------------------------------
read -r -d '' WANT_PROFILE_ML <<'EOF' || true
# DREW-V Labs // BabbageBox-Titan:Blackhole ML Engineering Runtime Environment
# - GOMP_SPINCOUNT=0 eliminates OpenMP busy-wait spin contention across mixed
#   PyTorch + ONNX Runtime + QEMU workloads (-35.5% ORT p99; p99/p50 = 1.006x).
# - NEVER set OMP_PROC_BIND globally: `import torch` with OMP_PROC_BIND=close/spread
#   pins the main thread's affinity mask to CPU 0, collapsing downstream ONNX Runtime
#   Eigen thread pools by 31.9x.
export GOMP_SPINCOUNT=0
export OPENBLAS_VERBOSE=0
export TT_HUGEPAGES_DIR=/dev/hugepages-1G

# Opt-in jemalloc launcher (+47.2% FP32 GEMM throughput & -49.6% ORT p99 under THP)
babbage-jemalloc() {
    if [ -r /usr/lib/riscv64-linux-gnu/libjemalloc.so.2 ]; then
        LD_PRELOAD="/usr/lib/riscv64-linux-gnu/libjemalloc.so.2${LD_PRELOAD:+:${LD_PRELOAD}}" "$@"
    else
        "$@"
    fi
}

# 4-Zone Zero-Convoy serving helper: isolates interactive PyTorch/ORT serving onto
# Cluster-0 zero-IRQ harts 1-3 (leaving CPU 0 for NVMe+Blackhole, CPUs 4-6 for
# background QEMU .hef builds, and CPU 7 for eth0 PLIC IRQ 44 + checkpoint ingest).
babbage-serve() {
    if command -v taskset >/dev/null 2>&1; then
        babbage-jemalloc taskset -c 1-3 "$@"
    else
        babbage-jemalloc "$@"
    fi
}
EOF

WANT_ENVD_ML="# Managed by BrakerRak (babbagebox-titan-blackhole.sh)
GOMP_SPINCOUNT=0
OPENBLAS_VERBOSE=0
TT_HUGEPAGES_DIR=/dev/hugepages-1G"

WANT_LIMITS="# Managed by BrakerRak (babbagebox-titan-blackhole.sh)
# Unlimited memlock for Tenstorrent Blackhole DMA HugePages & PyTorch/Docker IPC
* soft memlock unlimited
* hard memlock unlimited
* soft nofile 1048576
* hard nofile 1048576
* soft nproc 65536
* hard nproc 65536"

ENV_DIRTY="false"
if ! printf '%s\n' "$WANT_PROFILE_ML" | cmp -s - "$PROFILE_ML" 2>/dev/null; then
    printf '%s\n' "$WANT_PROFILE_ML" | brak_atomic_write "$PROFILE_ML" 0644
    ENV_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_ENVD_ML" | cmp -s - "$ENVD_ML" 2>/dev/null; then
    printf '%s\n' "$WANT_ENVD_ML" | brak_atomic_write "$ENVD_ML" 0644
    ENV_DIRTY="true"
fi
if ! printf '%s\n' "$WANT_LIMITS" | cmp -s - "$LIMITS_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_LIMITS" | brak_atomic_write "$LIMITS_FILE" 0644
    ENV_DIRTY="true"
fi
if [[ "$ENV_DIRTY" == "true" ]]; then
    log_ok "Converged ML runtime environment (GOMP_SPINCOUNT=0, helpers) & memlock limits"
else
    log_skip "ML runtime environment & memlock limits already converged"
fi

# Prefer IPv4 over ULA-only IPv6 in glibc getaddrinfo (prevents uv/cargo/docker/HF Hub hangs)
if ! grep -qE '^[[:space:]]*precedence[[:space:]]+::ffff:0:0/96[[:space:]]+100\b' "$GAI_CONF" 2>/dev/null; then
    if [[ -f "$GAI_CONF" ]]; then
        {
            cat "$GAI_CONF"
            printf '\n# Managed by BrakerRak (babbagebox-titan-blackhole.sh): prefer IPv4 over ULA-only IPv6\nprecedence ::ffff:0:0/96  100\n'
        } | brak_atomic_write "$GAI_CONF" 0644
    else
        printf '# Managed by BrakerRak (babbagebox-titan-blackhole.sh): prefer IPv4 over ULA-only IPv6\nprecedence ::ffff:0:0/96  100\n' \
            | brak_atomic_write "$GAI_CONF" 0644
    fi
    log_ok "Configured IPv4-first getaddrinfo precedence (${GAI_CONF})"
else
    log_skip "IPv4-first getaddrinfo precedence already converged (${GAI_CONF})"
fi

# Ensure lightweight ML runtime support packages (preserve full C/C++/Rust/DKMS toolchain!)
if command -v dpkg-query >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
    _WANT_PKGS=(libjemalloc2 nvme-cli ethtool pciutils)
    _MISS_PKGS=()
    for _pkg in "${_WANT_PKGS[@]}"; do
        if [[ "$(dpkg-query -W -f='${Status}' "$_pkg" 2>/dev/null || true)" != "install ok installed" ]]; then
            _MISS_PKGS+=("$_pkg")
        fi
    done
    if (( ${#_MISS_PKGS[@]} > 0 )); then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y -o DPkg::Lock::Timeout=120 "${_MISS_PKGS[@]}" >/dev/null
        log_ok "Installed ML workstation runtime packages: ${_MISS_PKGS[*]}"
    else
        log_skip "ML workstation runtime packages already installed (${_WANT_PKGS[*]})"
    fi
fi

# ------------------------------------------------------------------------------
# 6. Docker + QEMU x86_64 .hef container tuning & 128M journald cap
# ------------------------------------------------------------------------------
if command -v dockerd >/dev/null 2>&1 || systemctl list-unit-files docker.service >/dev/null 2>&1; then
    WANT_DOCKER_JSON='{
  "default-shm-size": "4G",
  "storage-driver": "overlay2",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "10m",
    "max-file": "3"
  },
  "default-ulimits": {
    "memlock": {
      "Name": "memlock",
      "Hard": -1,
      "Soft": -1
    },
    "nofile": {
      "Name": "nofile",
      "Hard": 1048576,
      "Soft": 1048576
    }
  }
}'
    WANT_DOCKER_DROPIN="# Managed by BrakerRak (babbagebox-titan-blackhole.sh)
# Allows background QEMU x86_64 .hef containers to burst across all 8 harts when idle
# while yielding CPU/IO cleanly to interactive PyTorch/ONNX/Blackhole workloads.
[Service]
CPUWeight=50
IOWeight=50
LimitMEMLOCK=infinity"

    DOCKER_DIRTY="false"
    if ! printf '%s\n' "$WANT_DOCKER_JSON" | cmp -s - "$DOCKER_DAEMON_JSON" 2>/dev/null; then
        printf '%s\n' "$WANT_DOCKER_JSON" | brak_atomic_write "$DOCKER_DAEMON_JSON" 0644
        DOCKER_DIRTY="true"
    fi
    if ! printf '%s\n' "$WANT_DOCKER_DROPIN" | cmp -s - "$DOCKER_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_DOCKER_DROPIN" | brak_atomic_write "$DOCKER_DROPIN" 0644
        DOCKER_DIRTY="true"
    fi
    if [[ "$DOCKER_DIRTY" == "true" ]]; then
        systemctl daemon-reload
        systemctl is-active --quiet docker.service 2>/dev/null && systemctl restart docker.service || true
        log_ok "Converged Docker 4G shm & QEMU .hef cgroup yield drop-in (${DOCKER_DAEMON_JSON})"
    else
        log_skip "Docker 4G shm & QEMU .hef cgroup yield drop-in already converged"
    fi
fi

WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=128M
SystemKeepFree=1G
RuntimeMaxUse=64M"
if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=64M >/dev/null 2>&1 || true
    log_ok "Converged ML workstation journald 128M cap (${JOURNALD_DROPIN})"
else
    log_skip "ML workstation journald 128M cap already converged"
fi

# ------------------------------------------------------------------------------
# 7. Boot-persistent hardware tune unit (SN850X APST=0/PS0, ra=512K, ext4 root,
#    st_gmac 1024 rings / rx-usecs=32 / PLIC IRQ 7 / RPS fe, THP=madvise,
#    Blackhole PCIe MRRS=4096B)
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BabbageBox-Titan:Blackhole Boot-Persistent Hardware Tune
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Disable NVMe APST & lock Power State 0 (-62.2% idle-to-burst 4K read latency)
[[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && echo 0 > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi

# 2. Enforce dual-cluster NVMe queue attributes (read_ahead_kb=512 LAST for Linux 6.12+)
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]]     && echo none > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]]   && echo 2    > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]]    && echo 0    > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && echo 512  > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done

# 3. Align NVMe ext4 root mount (noatime,nodiratime,commit=60)
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/nvme* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi

# 4. Enforce THP=madvise for PyTorch/ONNX/QEMU workloads
if [[ -w /sys/kernel/mm/transparent_hugepage/enabled ]]; then
    echo madvise > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
fi
if [[ -w /sys/kernel/mm/transparent_hugepage/defrag ]]; then
    echo madvise > /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true
fi

# 5. Ensure Blackhole PCIe MaxReadReq=4096B (PCIe Gen4 x16 DMA ceiling)
if command -v setpci >/dev/null 2>&1; then
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        v="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        d="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$v" == "0x1e52" && "$d" == "0xb140" ]]; then
            setpci -s "$(basename "$dev")" CAP_EXP+0x08.w=5000:7000 2>/dev/null || true
        fi
    done
fi

# 6. Wait for primary NIC carrier & enforce st_gmac rings, coalescing & PLIC IRQ 7 isolation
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
EOF

WANT_TUNE_UNIT="[Unit]
Description=DREW-V Labs BabbageBox-Titan:Blackhole NVMe APST/Queue, THP, PCIe & NIC IRQ Tune
After=network-online.target local-fs.target rvdk-titan-net-tune.service babbagebox-titan-hugepages.service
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
    TUNE_CHANGED="true"
fi

if [[ "$TUNE_CHANGED" == "true" ]] || ! systemctl is-enabled --quiet babbagebox-titan-blackhole-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable babbagebox-titan-blackhole-tune.service >/dev/null
    systemctl restart babbagebox-titan-blackhole-tune.service
    log_ok "Converged boot-persistent BabbageBox-Titan:Blackhole hardware tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent BabbageBox-Titan:Blackhole hardware tune already converged"
fi

log_ok "BabbageBox-Titan:Blackhole Edition DeepTune converged."
