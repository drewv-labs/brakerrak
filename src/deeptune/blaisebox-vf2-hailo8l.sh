#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BlaiseBox-VF2:Hailo8L (Race Car)
# Path: brakerrak/src/deeptune/blaisebox-vf2-hailo8l.sh
#
# Usage:
#   bash src/deeptune/blaisebox-vf2-hailo8l.sh check [--pre-forge]
#   sudo bash src/deeptune/blaisebox-vf2-hailo8l.sh apply
#   bash src/deeptune/blaisebox-vf2-hailo8l.sh status
#
# Preconditions (fail-fast):
#   • StarFive VisionFive 2 (JH7110, 4x SiFive U74 harts, >= 3 GiB RAM)
#   • Discrete Hailo-8L M.2 PCIe NPU seated (vendor 0x1e60, device 0x2864,
#     Device Architecture: HAILO8L — rejects full HAILO8 and HAILO10H)
#   • (post-forge) hailo_pci kernel module, /dev/hailo0, and hailortcli present
#
# Applied "Race Car" Tuning Layers (100% idempotent [OK] / [SKIP]):
#   0. Brownfield sibling-edition cleanup (removes stale blaisebox-vf2-hailo8
#      configs/units cleanly when swapping an M.2 Hailo-8 -> Hailo-8L payload)
#   1. Hailo-8L driver D0 persistence & silent logging (95-blaisebox-vf2-hailo8l.conf)
#   2. Race-car kernel module blacklist (VPU/ISP/GPU/DM/BT/Wi-Fi/audio -> hailo_pci only)
#   3. Global HailoRT SD-wear guard & graphics /etc/environment scrub
#   4. Byte-bounded microSD VM writeback & L2-aware TCP sysctls (96-blaisebox-vf2-hailo8l.conf)
#   5. microSD queue udev rule (none, rq_affinity=2, add_random=0, ra=512K) + ext4 noatime/commit=60
#      + 32M journald + stale NVMe fstab cleanup
#   6. Race-car package & artifact purge (docker, mesa/llvm/opencl, PVR GPU, VPU, ISP, audio,
#      BT/Wi-Fi, exim4, LVM/XFS/SAN, apparmor, compile-only toolchains, docs/man/non-EN locales)
#      + ensure runtime tools (ethtool, pciutils, gdisk, cloud-guest-utils)
#   7. Race-car daemon, socket & timer strip + zombie SysV isp-ctrl cgroup reap
#      (strictly preserving NetworkManager, ssh, serial-getty@ttyS0)
#   8. Boot-persistent PCIe MRRS=4096B, 3-way PLIC IRQ isolation (Hailo=CPU0, SD=CPU2, NIC=CPU3),
#      eth0 1024-ring / 100us-RX / 500us-TX coalescing, and 1.5 GHz performance governor
#      (blaisebox-vf2-hailo8l-tune.service)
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
    brak_log_init "BRAKERRAK:VF2-HAILO8L"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:VF2-HAILO8L]\033[0m %s\n" "$1"; }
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
  blaisebox-vf2-hailo8l.sh check [--pre-forge]
  sudo blaisebox-vf2-hailo8l.sh apply
  blaisebox-vf2-hailo8l.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

MODPROBE_HAILO="/etc/modprobe.d/95-blaisebox-vf2-hailo8l.conf"
MODPROBE_BLACKLIST="/etc/modprobe.d/95-blaisebox-vf2-racecar-blacklist.conf"
PROFILE_HAILO="/etc/profile.d/95-blaisebox-hailo8l.sh"
ENVD_HAILO="/etc/environment.d/95-blaisebox-hailo8l.conf"
SYS_ENV="/etc/environment"
SYSCTL_FILE="/etc/sysctl.d/96-blaisebox-vf2-hailo8l.conf"
SD_UDEV_FILE="/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-blaisebox-vf2-hailo8l.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc"
TUNE_SCRIPT="/usr/local/sbin/blaisebox-vf2-hailo8l-tune.sh"
TUNE_SERVICE="/etc/systemd/system/blaisebox-vf2-hailo8l-tune.service"

_detect_hailo8_family_bdf() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local dev vendor devid
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        vendor="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        devid="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$vendor" == "0x1e60" && "$devid" == "0x2864" ]]; then
            basename "$dev"
            return 0
        fi
    done
    printf ''
}

_detect_other_hailo_devid() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local dev vendor devid
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        vendor="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        devid="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$vendor" == "0x1e60" && "$devid" != "0x2864" ]]; then
            printf '%s\n' "$devid"
            return 0
        fi
    done
    printf ''
}

_find_hailortcli() {
    if command -v hailortcli >/dev/null 2>&1; then
        command -v hailortcli
        return 0
    fi
    if [[ -x /usr/local/bin/hailortcli ]]; then
        printf '/usr/local/bin/hailortcli\n'
        return 0
    fi
    printf ''
}

# Hailo-8 and Hailo-8L share PCI vendor:device 1e60:2864 (and subsystem 1e60:2864).
# Discriminate the seated silicon via `hailortcli fw-control identify` (`HAILO8L` vs `HAILO8`).
_detect_hailo_arch() {
    if [[ -n "${BRAKERRAK_HAILO_ARCH:-}" ]]; then
        tr '[:lower:]' '[:upper:]' <<< "${BRAKERRAK_HAILO_ARCH}" | tr -d '[:space:]'
        return 0
    fi
    local cli dev_root
    cli="$(_find_hailortcli)"
    dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    if [[ -n "$cli" && -c "${dev_root%/}/hailo0" ]]; then
        HAILORT_LOGGER_PATH=NONE HAILO_MONITOR=0 "$cli" fw-control identify 2>/dev/null \
            | awk -F':' '/Device Architecture/ {gsub(/[[:space:]]/, "", $2); print toupper($2); exit}' || true
        return 0
    fi
    printf ''
}

_check_preconditions() {
    local -a missing=()

    # 1. StarFive VisionFive 2 / JH7110 silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BlaiseBox-VF2:Hailo8L requires bare-metal StarFive VisionFive 2 (JH7110)")
    elif ! grep -qiE 'visionfive 2|vf2|jh7110' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BlaiseBox-VF2:Hailo8L requires StarFive VisionFive 2 JH7110)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 4 )); then
        missing+=("CPU harts=${harts} < 4 (StarFive JH7110 requires 4x SiFive U74 harts)")
    fi
    if (( mem_gb < 3 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 3 GiB (VisionFive 2 4GB/8GB LPDDR4 required)")
    fi

    # 2. Hailo-8L PCIe NPU hardware presence (vendor 0x1e60, device 0x2864, arch HAILO8L)
    local hailo_bdf other_hailo hailo_arch=""
    hailo_bdf="$(_detect_hailo8_family_bdf)"
    if [[ -z "$hailo_bdf" ]]; then
        other_hailo="$(_detect_other_hailo_devid)"
        if [[ "$other_hailo" == "0x45c4" || "$other_hailo" == "0x45c5" ]]; then
            missing+=("Hailo-10H PCIe NPU detected (1e60:${other_hailo#0x}) instead of Hailo-8L (1e60:2864 / HAILO8L); use '--tune hailo10h'")
        else
            missing+=("Hailo-8L PCIe NPU missing: no PCIe device 1e60:2864 detected on PCIe bus (verify M.2 seating)")
        fi
    else
        hailo_arch="$(_detect_hailo_arch)"
        if [[ -n "$hailo_arch" && "$hailo_arch" != "HAILO8L" ]]; then
            if [[ "$hailo_arch" == "HAILO8" ]]; then
                missing+=("Full Hailo-8 (Device Architecture: HAILO8) detected at ${hailo_bdf} instead of Hailo-8L (HAILO8L); use '--tune hailo8'")
            elif [[ "$hailo_arch" == HAILO10* ]]; then
                missing+=("Hailo-10H (Device Architecture: ${hailo_arch}) detected instead of Hailo-8L; use '--tune hailo10h'")
            else
                missing+=("Unexpected Hailo Device Architecture '${hailo_arch}' at ${hailo_bdf} (expected HAILO8L)")
            fi
        fi
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 5E runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        if [[ ! -c "${dev_root%/}/hailo0" ]]; then
            missing+=("Hailo device node ${dev_root%/}/hailo0 missing (run 'sudo rvdk mods/hailo' or 'sudo brakerrak --role blaisebox --tune hailo8l')")
        fi
        local cli=""
        cli="$(_find_hailortcli)"
        if [[ -z "$cli" ]]; then
            missing+=("hailortcli runtime missing (run 'sudo rvdk mods/hailo' to install HailoRT)")
        elif [[ -n "$hailo_bdf" && -z "$hailo_arch" ]]; then
            missing+=("Could not confirm Device Architecture: HAILO8L via hailortcli fw-control identify on ${hailo_bdf}")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BlaiseBox-VF2:Hailo8L:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BlaiseBox-VF2:Hailo8L preconditions satisfied (hailo8l=${hailo_bdf:-ok}, arch=${hailo_arch:-pre-forge}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BlaiseBox-VF2:Hailo8L (Race Car)"
    _bdf="$(_detect_hailo8_family_bdf)"
    _arch="$(_detect_hailo_arch)"
    _nopwr="$(cat /sys/module/hailo_pci/parameters/no_power_mode 2>/dev/null || echo n/a)"
    _odbg="$(cat /sys/module/hailo_pci/parameters/o_dbg 2>/dev/null || echo n/a)"
    _mrrs="n/a"
    if [[ -n "$_bdf" ]] && command -v lspci >/dev/null 2>&1; then
        _mrrs="$(lspci -vv -s "$_bdf" 2>/dev/null | awk '/MaxReadReq/ {for(i=1;i<=NF;i++) if($i=="MaxReadReq"){print $(i+1), $(i+2); exit}}' || echo n/a)"
    fi
    _sd_sched="$(cat /sys/block/mmcblk1/queue/scheduler 2>/dev/null || echo n/a)"
    _sd_ra="$(cat /sys/block/mmcblk1/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _kmod_cnt="$(awk 'NF>0 {n++} END {print n+0}' /proc/modules 2>/dev/null || echo n/a)"
    _svc_cnt="$(systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | wc -l | tr -d ' ' || echo n/a)"
    _pkg_cnt="$(dpkg-query -Wf '${Status}\n' 2>/dev/null | grep -c 'install ok installed' || echo n/a)"
    printf "  • Hailo-8L PCIe BDF : %s (arch=%s, MRRS=%s, no_power_mode=%s, o_dbg=%s)\n" "${_bdf:-missing}" "${_arch:-n/a}" "${_mrrs:-n/a}" "$_nopwr" "$_odbg"
    printf "  • Modprobe Config   : %s\n" "$([[ -f "$MODPROBE_HAILO" ]] && echo "converged (${MODPROBE_HAILO})" || echo "missing")"
    printf "  • Race-Car Blacklist: %s (loaded kmods=%s)\n" "$([[ -f "$MODPROBE_BLACKLIST" ]] && echo "converged" || echo "missing")" "$_kmod_cnt"
    printf "  • HailoRT Env Guard : %s\n" "$([[ -f "$PROFILE_HAILO" && -f "$ENVD_HAILO" ]] && echo "converged (HAILORT_LOGGER_PATH=NONE)" || echo "missing")"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • microSD Udev Rule : %s (sched=%s, ra=%s KiB)\n" "$([[ -f "$SD_UDEV_FILE" ]] && echo "converged" || echo "missing")" "$_sd_sched" "$_sd_ra"
    printf "  • Race-Car Footprint: running_svcs=%s | installed_pkgs=%s | nodoc=%s\n" "$_svc_cnt" "$_pkg_cnt" "$([[ -f "$DPKG_NODOC" ]] && echo active || echo absent)"
    printf "  • IRQ/PCIe/NIC Unit : %s\n" "$(systemctl is-enabled blaisebox-vf2-hailo8l-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'blaisebox-vf2-hailo8l.sh apply'."
fi

_check_preconditions

# 0. Clean up legacy sibling blaisebox-vf2-hailo8 artifacts if swapping Hailo-8 -> Hailo-8L on an existing node
_LEGACY_CLEANED="false"
if systemctl list-unit-files blaisebox-vf2-hailo8-tune.service >/dev/null 2>&1 || [[ -f /etc/systemd/system/blaisebox-vf2-hailo8-tune.service ]]; then
    systemctl disable --now blaisebox-vf2-hailo8-tune.service >/dev/null 2>&1 || true
    rm -f /etc/systemd/system/blaisebox-vf2-hailo8-tune.service /usr/local/sbin/blaisebox-vf2-hailo8-tune.sh
    _LEGACY_CLEANED="true"
fi
for _legacy_f in \
    /etc/modprobe.d/95-blaisebox-vf2-hailo8.conf \
    /etc/profile.d/95-blaisebox-hailo8.sh \
    /etc/environment.d/95-blaisebox-hailo8.conf \
    /etc/sysctl.d/96-blaisebox-vf2-hailo8.conf \
    /etc/systemd/journald.conf.d/96-blaisebox-vf2-hailo8.conf; do
    if [[ -e "$_legacy_f" ]]; then
        rm -f "$_legacy_f"
        _LEGACY_CLEANED="true"
    fi
done
if [[ "$_LEGACY_CLEANED" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Cleaned stale sibling blaisebox-vf2-hailo8 configs/unit after Hailo-8 -> Hailo-8L swap"
fi

# 1. Hailo-8L PCIe kernel driver options: hold D0 (7.7x faster VDevice open) & suppress info spam
WANT_MODPROBE="# DREW-V Labs // BlaiseBox-VF2:Hailo8L Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 13.65ms -> 1.76ms)
# - o_dbg=3: errors only (prevents dmesg spam on bursty inference sessions)
# - force_allocation_from_driver=0 & force_desc_page_size=0: native Sv39 4KB userspace vDMA
options hailo_pci no_power_mode=Y o_dbg=3 force_allocation_from_driver=0 force_desc_page_size=0"

MODPROBE_CHANGED="false"
if ! printf '%s\n' "$WANT_MODPROBE" | cmp -s - "$MODPROBE_HAILO" 2>/dev/null; then
    printf '%s\n' "$WANT_MODPROBE" | brak_atomic_write "$MODPROBE_HAILO" 0644
    MODPROBE_CHANGED="true"
fi

_cur_nopwr="$(cat /sys/module/hailo_pci/parameters/no_power_mode 2>/dev/null || true)"
_cur_odbg="$(cat /sys/module/hailo_pci/parameters/o_dbg 2>/dev/null || true)"
_cur_alloc="$(cat /sys/module/hailo_pci/parameters/force_allocation_from_driver 2>/dev/null || true)"
_cur_dpage="$(cat /sys/module/hailo_pci/parameters/force_desc_page_size 2>/dev/null || true)"

if [[ "$MODPROBE_CHANGED" == "true" || "$_cur_nopwr" != "Y" || "$_cur_odbg" != "3" || "$_cur_alloc" != "0" || "$_cur_dpage" != "0" ]]; then
    if [[ -d /sys/module/hailo_pci ]]; then
        _refcnt="$(cat /sys/module/hailo_pci/refcnt 2>/dev/null || echo 1)"
        if [[ "$_refcnt" == "0" ]]; then
            if rmmod hailo_pci 2>/dev/null && modprobe hailo_pci 2>/dev/null; then
                log_ok "Converged hailo_pci D0 persistence & silent logging (${MODPROBE_HAILO}, live reloaded)"
            else
                log_warn "Updated ${MODPROBE_HAILO}; live reload deferred until reboot"
            fi
        else
            log_warn "Updated ${MODPROBE_HAILO}; hailo_pci currently in use (refcnt=${_refcnt}) — active after reboot"
        fi
    else
        modprobe hailo_pci 2>/dev/null || true
        log_ok "Converged hailo_pci modprobe options (${MODPROBE_HAILO})"
    fi
else
    log_skip "Hailo-8L kernel driver parameters already converged (no_power_mode=Y, o_dbg=3)"
fi

# 2. Race-car kernel module blacklist: keep only hailo_pci loaded (drop unused VPU/ISP/GPU/DM/RF/audio)
WANT_BLACKLIST="# DREW-V Labs // BlaiseBox-VF2:Hailo8L Race-Car Module Blacklist
# Trims unused JH7110 multimedia, PowerVR GPU, camera ISP, DM/LVM, wireless, and audio modules.
blacklist vdec
blacklist venc
blacklist jpu
blacklist stf_vin
blacklist stf_isp
blacklist pvrsrvkm
blacklist dm_mod
blacklist bluetooth
blacklist btusb
blacklist cfg80211
blacklist mac80211
blacklist snd
blacklist snd_pcm
blacklist snd_timer
blacklist uvcvideo
install vdec /bin/false
install venc /bin/false
install jpu /bin/false
install stf_vin /bin/false
install stf_isp /bin/false
install pvrsrvkm /bin/false"

_BL_CHANGED="false"
if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$MODPROBE_BLACKLIST" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$MODPROBE_BLACKLIST" 0644
    _BL_CHANGED="true"
fi
for _kmod in vdec venc jpu stf_vin stf_isp pvrsrvkm dm_mod; do
    if [[ -d "/sys/module/${_kmod}" ]]; then
        _kref="$(cat "/sys/module/${_kmod}/refcnt" 2>/dev/null || echo 1)"
        if [[ "$_kref" == "0" ]]; then
            rmmod "$_kmod" 2>/dev/null && _BL_CHANGED="true" || true
        fi
    fi
done
if [[ "$_BL_CHANGED" == "true" ]]; then
    log_ok "Converged race-car kernel module blacklist & unloaded unused modules (${MODPROBE_BLACKLIST})"
else
    log_skip "Race-car kernel module blacklist already converged (no unused modules loaded)"
fi

# 3. HailoRT runtime environment guard & StarFive desktop /etc/environment scrub
WANT_PROFILE="# Managed by BrakerRak (blaisebox-vf2-hailo8l.sh)
export HAILORT_LOGGER_PATH=NONE
export HAILO_MONITOR=0"

WANT_ENVD="# Managed by BrakerRak (blaisebox-vf2-hailo8l.sh)
HAILORT_LOGGER_PATH=NONE
HAILO_MONITOR=0"

WANT_SYS_ENV="# Managed by BrakerRak (blaisebox-vf2-hailo8l.sh)
HAILORT_LOGGER_PATH=NONE
HAILO_MONITOR=0"

ENV_CHANGED="false"
if ! printf '%s\n' "$WANT_PROFILE" | cmp -s - "$PROFILE_HAILO" 2>/dev/null; then
    printf '%s\n' "$WANT_PROFILE" | brak_atomic_write "$PROFILE_HAILO" 0644
    ENV_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_ENVD" | cmp -s - "$ENVD_HAILO" 2>/dev/null; then
    printf '%s\n' "$WANT_ENVD" | brak_atomic_write "$ENVD_HAILO" 0644
    ENV_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_SYS_ENV" | cmp -s - "$SYS_ENV" 2>/dev/null; then
    printf '%s\n' "$WANT_SYS_ENV" | brak_atomic_write "$SYS_ENV" 0644
    ENV_CHANGED="true"
fi
if [[ "$ENV_CHANGED" == "true" ]]; then
    log_ok "Configured global HailoRT SD-wear guard & scrubbed desktop graphics vars from /etc/environment"
else
    log_skip "Global HailoRT SD-wear environment guard already converged"
fi

# 4. Kernel VM (microSD byte-bounded writeback) & L2-cache-aware TCP sysctls
WANT_SYSCTL="# DREW-V Labs // BlaiseBox-VF2:Hailo8L Kernel VM & Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x U74 @ 1.5GHz, 2MB L2, SD + Hailo-8L PCIe Gen2 x1)
# Bounded microSD dirty writeback (prevents 40s-80s 19MB/s flush stalls)
vm.dirty_background_bytes = 8388608
vm.dirty_bytes = 33554432
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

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
    log_ok "Applied BlaiseBox-VF2:Hailo8L microSD VM & L2-aware TCP sysctls (${SYSCTL_FILE})"
else
    log_skip "BlaiseBox-VF2:Hailo8L VM & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# 5. microSD queue tuning udev rule (scheduler=none, rq_affinity=2, add_random=0, ra=512K) + 32M journald + root noatime + fstab scrub
#    NOTE: Linux 6.12 blk-sysfs queue_limits_commit_update() resets read_ahead_kb to 128 KiB whenever
#    queue/add_random is written; read_ahead_kb MUST therefore be applied LAST in both udev and boot scripts.
WANT_SD_UDEV='# DREW-V Labs // BlaiseBox-VF2:Hailo8L microSD Queue Tuning
# Proven on DW MMC 50MHz HS SDXC: faster cold multi-context HEF loads & -42.4% 4K randwrite p99.9
# Order matters on Linux 6.12+: add_random resets read_ahead_kb via queue_limits_commit_update, so read_ahead_kb is last.
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"'

SD_NEEDS_APPLY="false"
if ! printf '%s\n' "$WANT_SD_UDEV" | cmp -s - "$SD_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SD_UDEV" | brak_atomic_write "$SD_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    SD_NEEDS_APPLY="true"
else
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        _cur_sched="$(cat "${_mmc}/queue/scheduler" 2>/dev/null || true)"
        _cur_ra="$(cat "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true)"
        _cur_rqa="$(cat "${_mmc}/queue/rq_affinity" 2>/dev/null || true)"
        if [[ "$_cur_sched" != *"[none]"* || "$_cur_ra" != "512" || "$_cur_rqa" != "2" ]]; then
            SD_NEEDS_APPLY="true"
            break
        fi
    done
fi

if [[ "$SD_NEEDS_APPLY" == "true" ]]; then
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ -w "${_mmc}/queue/scheduler" ]] && echo none > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && echo 2 > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && echo 0 > "${_mmc}/queue/add_random" 2>/dev/null || true
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && echo 512 > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied microSD flash queue udev rule & live sysfs (${SD_UDEV_FILE}, sched=none, ra=512 KiB)"
else
    log_skip "microSD flash queue udev rule & live sysfs already converged (${SD_UDEV_FILE})"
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

# Remount SD-backed ext4 root with noatime,nodiratime,commit=60 to cut flash metadata writes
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

# Scrub any stale data-broker NVMe mount entries from /etc/fstab on SD-only BlaiseBox
if [[ -f /etc/fstab ]] && grep -qE 'PGDATA_NVME|NFS_VAULT|/mnt/nvme_pgdata|/mnt/nfs_vault|vg_braker' /etc/fstab 2>/dev/null; then
    grep -vE 'PGDATA_NVME|NFS_VAULT|/mnt/nvme_pgdata|/mnt/nfs_vault|vg_braker' /etc/fstab | brak_atomic_write /etc/fstab 0644
    log_ok "Scrubbed stale data-broker NVMe entries from /etc/fstab"
else
    log_skip "/etc/fstab already clean of unused NVMe/LVM mount entries"
fi

# 6. Race-car package, doc/locale & artifact trim (keeps HailoRT, Python3, NetworkManager, SSH, RVDK/BrakerRak)
WANT_DPKG_NODOC="# DREW-V Labs // BlaiseBox-VF2:Hailo8L Race-Car dpkg Filter
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/locale.alias"

if ! printf '%s\n' "$WANT_DPKG_NODOC" | cmp -s - "$DPKG_NODOC" 2>/dev/null; then
    printf '%s\n' "$WANT_DPKG_NODOC" | brak_atomic_write "$DPKG_NODOC" 0644
    log_ok "Installed race-car dpkg nodoc/locale filter (${DPKG_NODOC})"
else
    log_skip "Race-car dpkg nodoc/locale filter already converged"
fi

# NOTE: libbluetooth3 is intentionally NOT purged because Debian's network-manager Depends on it.
_RACECAR_PURGE_PKGS=(
    # StarFive PowerVR GPU, VPU, Camera ISP, SDIO Wi-Fi/BT & Audio
    img-pvr-rogue vpu-modules-6.12.5 vpu-modules-config v4l2test v4l-utils
    aic8800d80-sdio-wifi-firmware wireless-regdb bluez-tools bluez-obexd
    pulseaudio alsa-utils alsa-ucm-conf alsa-topology-conf
    # Container engines & registries
    docker.io docker-cli docker-buildx docker-registry containerd runc cgroupfs-mount
    # Mesa OpenCL / LLVM-19 / Clang / GNOME PIM & desktop leftovers
    mesa-opencl-icd ocl-icd-libopencl1 libclc-19 libclc-19-dev libllvm19 libllvmspirvlib19.1
    libclang-cpp19 libclang-rt-19-dev libclang-common-19-dev libosmesa6 libz3-4 libdrm-dev
    evolution-data-server-common libedataserver-1.2-27t64 libedata-book-1.2-27t64
    libcamel-1.2-64t64 libphonenumber8 gsettings-desktop-schemas dconf-gsettings-backend
    libjpeg62-turbo-dev network-manager-l10n libglib2.0-data gnupg-l10n shared-mime-info
    # Mail, Data-Broker LVM/XFS/SAN, AppArmor & sysstat
    exim4-daemon-light exim4-base exim4-config
    lvm2 dmeventd thin-provisioning-tools xfsprogs apparmor sysstat
    # Benchmark & compile-only toolchains (HailoRT/hailo_pci are pre-installed runtime binaries)
    fio iperf3 libiperf0 librados2 librbd1 libglusterfs0 libnfs14
    build-essential dkms dpkg-dev fakeroot libfakeroot sq
    gcc g++ gcc-14 g++-14 cpp-14 gcc-riscv64-linux-gnu g++-riscv64-linux-gnu cpp-riscv64-linux-gnu
    gcc-14-riscv64-linux-gnu g++-14-riscv64-linux-gnu cpp-14-riscv64-linux-gnu
    libgcc-14-dev libstdc++-14-dev libc6-dev linux-libc-dev libssl-dev linux-headers-6.12.5-starfive
    cmake cmake-data bison flex manpages manpages-dev man-db groff-base
    libasan8 libtsan2 liblsan0 libubsan1 binutils-riscv64-linux-gnu binutils-common
    # Debian 12 -> 13 legacy ABI orphans
    libicu71 libicu76 perl-modules-5.36 libperl5.36 libapt-pkg6.0
)

_TO_PURGE=()
if command -v dpkg-query >/dev/null 2>&1; then
    for _pkg in "${_RACECAR_PURGE_PKGS[@]}"; do
        if [[ "$(dpkg-query -W -f='${Status}' "$_pkg" 2>/dev/null || true)" == "install ok installed" ]]; then
            _TO_PURGE+=("$_pkg")
        fi
    done
fi

if (( ${#_TO_PURGE[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
    # Keep git pinned as manually installed if present so `sudo brakerrak update` stays instant
    if [[ "$(dpkg-query -W -f='${Status}' git 2>/dev/null || true)" == "install ok installed" ]] && command -v apt-mark >/dev/null 2>&1; then
        apt-mark manual git >/dev/null 2>&1 || true
    fi
    log_brak "Purging ${#_TO_PURGE[@]} non-AI race-car bloat packages (+ autoremove)..."
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 purge -y --auto-remove "${_TO_PURGE[@]}" >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 autoremove --purge -y >/dev/null 2>&1 || true
    # Clear residual rc (config-only) package metadata for purged bloat
    mapfile -t _RC_PKGS < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files" {print $2}')
    if (( ${#_RC_PKGS[@]} > 0 )); then
        dpkg --purge "${_RC_PKGS[@]}" >/dev/null 2>&1 || true
    fi
    apt-get clean >/dev/null 2>&1 || true
    log_ok "Purged ${#_TO_PURGE[@]} non-AI packages and cleaned APT cache"
else
    log_skip "Race-car package set already trimmed (0 bloat packages installed)"
fi

# Remove leftover StarFive ISP artifacts, manpages, non-copyright docs & non-English locales
_TRIMMED_FS="false"
for _stale_path in /opt/ISP /opt/install_full.sh /etc/init.d/isp-ctrl /etc/init.d/rc.pvr /etc/init.d/vpudev /etc/init.d/S91bluetooth; do
    if [[ -e "$_stale_path" ]]; then
        rm -rf "$_stale_path"
        _TRIMMED_FS="true"
    fi
done
if [[ -d /usr/share/man ]] && [[ -n "$(find /usr/share/man -mindepth 1 -print -quit 2>/dev/null || true)" ]]; then
    find /usr/share/man -mindepth 1 -delete 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ -d /usr/share/doc ]] && [[ -n "$(find /usr/share/doc -type f ! -name 'copyright' -print -quit 2>/dev/null || true)" ]]; then
    find /usr/share/doc -type f ! -name 'copyright' -delete 2>/dev/null || true
    find /usr/share/doc -mindepth 1 -type d -empty -delete 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ -d /usr/share/locale ]]; then
    _LOCALE_EXTRA="$(find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -print -quit 2>/dev/null || true)"
    if [[ -n "$_LOCALE_EXTRA" ]]; then
        find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
        _TRIMMED_FS="true"
    fi
fi
if [[ -d /var/cache/apt/archives ]] && compgen -G "/var/cache/apt/archives/*.deb" >/dev/null 2>&1; then
    rm -f /var/cache/apt/archives/*.deb 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ "$_TRIMMED_FS" == "true" ]]; then
    log_ok "Trimmed leftover ISP/docs/manpages/non-EN locales & APT .deb cache"
else
    log_skip "Race-car filesystem docs/locales/ISP artifacts already trimmed"
fi

# Ensure lightweight runtime & first-boot expansion utilities (ethtool, setpci, sgdisk, growpart)
_MISSING_TOOLS=()
command -v ethtool >/dev/null 2>&1 || _MISSING_TOOLS+=(ethtool)
command -v setpci >/dev/null 2>&1 || _MISSING_TOOLS+=(pciutils)
command -v sgdisk >/dev/null 2>&1 || _MISSING_TOOLS+=(gdisk)
command -v growpart >/dev/null 2>&1 || _MISSING_TOOLS+=(cloud-guest-utils)
if (( ${#_MISSING_TOOLS[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y --no-install-recommends "${_MISSING_TOOLS[@]}" >/dev/null 2>&1; then
        apt-get clean >/dev/null 2>&1 || true
        log_ok "Installed required runtime/firstboot utilities (${_MISSING_TOOLS[*]})"
    else
        log_warn "Could not install runtime utilities (${_MISSING_TOOLS[*]}) — install manually if offline"
    fi
fi

# 7. Strip non-AI bloat daemons, sockets & timers + reap broken StarFive SysV isp-ctrl cgroup
#    (Strictly preserves NetworkManager, ssh, and serial-getty@ttyS0!)
_STRIP_UNITS=(
    isp-ctrl.service
    exim4.service
    docker.service
    docker.socket
    containerd.service
    docker-registry.service
    apparmor.service
    expand-disk.service
    lvm2-monitor.service
    blk-availability.service
    networking.service
    systemd-pstore.service
    getty@tty1.service
    cron.service
    dm-event.socket
    lvm2-lvmpolld.socket
    systemd-rfkill.socket
    uuidd.socket
    exim4-base.timer
    xfs_scrub_all.timer
    dpkg-db-backup.timer
    fstrim.timer
    logrotate.timer
    man-db.timer
    e2scrub_all.timer
)
_STRIPPED_ANY="false"
for _u in "${_STRIP_UNITS[@]}"; do
    _ustate="$(systemctl is-enabled "$_u" 2>/dev/null || true)"
    _uactive="false"
    systemctl is-active --quiet "$_u" 2>/dev/null && _uactive="true"
    if [[ "$_uactive" == "true" ]] || [[ -n "$_ustate" && "$_ustate" != "masked" && "$_ustate" != "masked-runtime" && "$_ustate" != "not-found" ]]; then
        if [[ "$_u" == "isp-ctrl.service" ]]; then
            # StarFive's /etc/init.d/isp-ctrl stop fails to kill the parent while-loop shell
            systemctl kill --signal=SIGKILL isp-ctrl.service 2>/dev/null || true
            update-rc.d isp-ctrl disable >/dev/null 2>&1 || true
            rm -f /etc/rc*.d/S*isp-ctrl 2>/dev/null || true
        elif [[ "$_u" == "expand-disk.service" ]]; then
            # StarFive installs expand-disk.service directly in /etc/systemd/system/, which blocks systemctl mask
            systemctl disable --now expand-disk.service >/dev/null 2>&1 || true
            rm -f /etc/systemd/system/expand-disk.service /etc/expand-disk 2>/dev/null || true
        fi
        systemctl disable --now "$_u" >/dev/null 2>&1 || true
        systemctl mask "$_u" >/dev/null 2>&1 || true
        _STRIPPED_ANY="true"
    fi
done
if [[ "$_STRIPPED_ANY" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Disabled & masked non-AI services, sockets, and timers (race-car profile)"
else
    log_skip "Non-AI services, sockets, and timers already masked & reaped"
fi

# 8. Boot-persistent PCIe MRRS=4096B, 3-Way PLIC IRQ Isolation, eth0 NIC tuning & 1.5 GHz governor
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BlaiseBox-VF2:Hailo8L Boot-Persistent PCIe, IRQ, NIC, SD & CPU Governor Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive U74 harts to 1.5 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Raise Hailo-8L (1e60:2864) PCIe MaxReadReq (MRRS) 512B -> 4096B (preserving MaxPayload=128B)
if command -v setpci >/dev/null 2>&1; then
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/vendor" && -r "${dev}/device" ]] || continue
        v="$(tr -d '[:space:]' < "${dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        d="$(tr -d '[:space:]' < "${dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$v" == "0x1e60" && "$d" == "0x2864" ]]; then
            bdf="$(basename "$dev")"
            orig="$(setpci -s "$bdf" CAP_EXP+0x08.w 2>/dev/null || true)"
            if [[ "$orig" =~ ^[0-9a-fA-F]{4}$ ]]; then
                val="$(printf '%04x' $(( (5 << 12) | (0x${orig} & 0x0FFF) )))"
                [[ "${orig,,}" != "${val,,}" ]] && setpci -s "$bdf" CAP_EXP+0x08.w="$val" 2>/dev/null || true
            fi
        fi
    done
fi

# 3. Apply SD root mount & block queue guard on boot
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 2 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    # Must be written LAST on Linux 6.12+: queue/add_random resets read_ahead_kb to 128 via queue_limits_commit_update
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 512 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. 3-Way SiFive PLIC IRQ Isolation:
#    CPU 0 = Hailo-8L PCIe1 MSI | CPU 1 = Inference Compute | CPU 2 = dw-mci SD | CPU 3 = eth0 GbE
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

# 5. starfive-dwmac 1024-entry rings, U74-optimal coalescing (100us RX / 500us TX) & RPS/XPS=0
if command -v ethtool >/dev/null 2>&1; then
    ethtool -G "$NIC" rx 1024 tx 1024 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 100 tx-usecs 500 tx-frames 25 2>/dev/null || true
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
Description=DREW-V Labs BlaiseBox-VF2:Hailo8L PCIe MRRS, 3-Way PLIC IRQ Isolation & NIC Tuning
After=network-online.target systemd-udevd.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/blaisebox-vf2-hailo8l-tune.sh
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
if [[ "$TUNE_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet blaisebox-vf2-hailo8l-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable blaisebox-vf2-hailo8l-tune.service >/dev/null
    systemctl restart blaisebox-vf2-hailo8l-tune.service
    log_ok "Converged PCIe MRRS=4096B, 3-way PLIC IRQ isolation & NIC service (blaisebox-vf2-hailo8l-tune.service)"
else
    log_skip "PCIe MRRS, 3-way PLIC IRQ isolation & NIC service already converged"
fi

mkdir -p /var/lib/brakerrak
if ! grep -qx 'EDITION=blaisebox-vf2-hailo8l' /var/lib/brakerrak/racecar-trimmed.stamp 2>/dev/null; then
    printf 'EDITION=blaisebox-vf2-hailo8l\nCONVERGED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | brak_atomic_write /var/lib/brakerrak/racecar-trimmed.stamp 0644
fi

log_ok "BlaiseBox-VF2:Hailo8L Race-Car Edition DeepTune converged."
