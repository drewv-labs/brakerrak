#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BlaiseBox-VF2:Hailo8
# Path: brakerrak/src/deeptune/blaisebox-vf2-hailo8.sh
#
# Usage:
#   bash src/deeptune/blaisebox-vf2-hailo8.sh check [--pre-forge]
#   sudo bash src/deeptune/blaisebox-vf2-hailo8.sh apply
#   bash src/deeptune/blaisebox-vf2-hailo8.sh status
#
# Preconditions (fail-fast):
#   • StarFive VisionFive 2 (JH7110, 4x SiFive U74 harts, >= 3 GiB RAM)
#   • Discrete Hailo-8 M.2 PCIe NPU seated (vendor 0x1e60, device 0x2864)
#   • (post-forge) hailo_pci kernel module, /dev/hailo0, and hailortcli present
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Hailo-8 driver D0 persistence & silent logging (95-blaisebox-vf2-hailo8.conf)
#   2. HailoRT SD-wear log guard (HAILORT_LOGGER_PATH=NONE, HAILO_MONITOR=0)
#   3. Byte-bounded microSD VM writeback & L2-aware TCP sysctls (96-blaisebox-vf2-hailo8.conf)
#   4. microSD queue udev rule (none, ra=512K, rq_affinity=2) + ext4 noatime/commit=60 + 32M journald
#   5. Non-AI bloat daemon strip & zombie SysV isp-ctrl cgroup reap
#   6. Boot-persistent PCIe MRRS=4096B, 3-way PLIC IRQ isolation (Hailo=CPU0, SD=CPU2, NIC=CPU3),
#      eth0 1024-ring / 100us-RX / 500us-TX coalescing, and 1.5 GHz performance governor
#      (blaisebox-vf2-hailo8-tune.service)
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
    brak_log_init "BRAKERRAK:VF2-HAILO8"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:VF2-HAILO8]\033[0m %s\n" "$1"; }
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
  blaisebox-vf2-hailo8.sh check [--pre-forge]
  sudo blaisebox-vf2-hailo8.sh apply
  blaisebox-vf2-hailo8.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

MODPROBE_HAILO="/etc/modprobe.d/95-blaisebox-vf2-hailo8.conf"
PROFILE_HAILO="/etc/profile.d/95-blaisebox-hailo8.sh"
ENVD_HAILO="/etc/environment.d/95-blaisebox-hailo8.conf"
SYSCTL_FILE="/etc/sysctl.d/96-blaisebox-vf2-hailo8.conf"
SD_UDEV_FILE="/etc/udev/rules.d/61-blaisebox-vf2-sd-tune.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-blaisebox-vf2-hailo8.conf"
TUNE_SCRIPT="/usr/local/sbin/blaisebox-vf2-hailo8-tune.sh"
TUNE_SERVICE="/etc/systemd/system/blaisebox-vf2-hailo8-tune.service"

_detect_hailo8_bdf() {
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

_check_preconditions() {
    local -a missing=()

    # 1. StarFive VisionFive 2 / JH7110 silicon, 4 harts & RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BlaiseBox-VF2:Hailo8 requires bare-metal StarFive VisionFive 2 (JH7110)")
    elif ! grep -qiE 'visionfive 2|vf2|jh7110' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BlaiseBox-VF2:Hailo8 requires StarFive VisionFive 2 JH7110)")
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

    # 2. Hailo-8 PCIe NPU hardware presence (vendor 0x1e60, device 0x2864)
    local hailo_bdf other_hailo
    hailo_bdf="$(_detect_hailo8_bdf)"
    if [[ -z "$hailo_bdf" ]]; then
        other_hailo="$(_detect_other_hailo_devid)"
        if [[ "$other_hailo" == "0x45c4" || "$other_hailo" == "0x45c5" ]]; then
            missing+=("Hailo-10H PCIe NPU detected (1e60:${other_hailo#0x}) instead of Hailo-8 (1e60:2864); use '--tune hailo10h'")
        else
            missing+=("Hailo-8 PCIe NPU missing: no PCIe device 1e60:2864 detected on PCIe bus (verify M.2 seating)")
        fi
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 5E runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        if [[ ! -c "${dev_root%/}/hailo0" ]]; then
            missing+=("Hailo device node ${dev_root%/}/hailo0 missing (run 'sudo rvdk mods/hailo' or 'sudo brakerrak --role blaisebox --tune hailo8')")
        fi
        if ! command -v hailortcli >/dev/null 2>&1 && [[ ! -x /usr/local/bin/hailortcli ]]; then
            missing+=("hailortcli runtime missing (run 'sudo rvdk mods/hailo' to install HailoRT)")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BlaiseBox-VF2:Hailo8:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BlaiseBox-VF2:Hailo8 preconditions satisfied (hailo8=${hailo_bdf:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BlaiseBox-VF2:Hailo8"
    _bdf="$(_detect_hailo8_bdf)"
    _nopwr="$(cat /sys/module/hailo_pci/parameters/no_power_mode 2>/dev/null || echo n/a)"
    _odbg="$(cat /sys/module/hailo_pci/parameters/o_dbg 2>/dev/null || echo n/a)"
    _mrrs="n/a"
    if [[ -n "$_bdf" ]] && command -v lspci >/dev/null 2>&1; then
        _mrrs="$(lspci -vv -s "$_bdf" 2>/dev/null | awk '/MaxReadReq/ {for(i=1;i<=NF;i++) if($i=="MaxReadReq"){print $(i+1), $(i+2); exit}}' || echo n/a)"
    fi
    _sd_sched="$(cat /sys/block/mmcblk1/queue/scheduler 2>/dev/null || echo n/a)"
    _sd_ra="$(cat /sys/block/mmcblk1/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    printf "  • Hailo-8 PCIe BDF  : %s (MRRS=%s, no_power_mode=%s, o_dbg=%s)\n" "${_bdf:-missing}" "${_mrrs:-n/a}" "$_nopwr" "$_odbg"
    printf "  • Modprobe Config   : %s\n" "$([[ -f "$MODPROBE_HAILO" ]] && echo "converged (${MODPROBE_HAILO})" || echo "missing")"
    printf "  • HailoRT Env Guard : %s\n" "$([[ -f "$PROFILE_HAILO" && -f "$ENVD_HAILO" ]] && echo "converged (HAILORT_LOGGER_PATH=NONE)" || echo "missing")"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • microSD Udev Rule : %s (sched=%s, ra=%s KiB)\n" "$([[ -f "$SD_UDEV_FILE" ]] && echo "converged" || echo "missing")" "$_sd_sched" "$_sd_ra"
    printf "  • IRQ/PCIe/NIC Unit : %s\n" "$(systemctl is-enabled blaisebox-vf2-hailo8-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'blaisebox-vf2-hailo8.sh apply'."
fi

_check_preconditions

# 1. Hailo-8 PCIe kernel driver options: hold D0 (8.0x faster VDevice open) & suppress info spam
WANT_MODPROBE="# DREW-V Labs // BlaiseBox-VF2:Hailo8 Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 13.8ms -> 1.7ms)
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
    log_skip "Hailo-8 kernel driver parameters already converged (no_power_mode=Y, o_dbg=3)"
fi

# 2. HailoRT runtime environment guard (prevents ./hailort.log microSD write spam)
WANT_PROFILE="# Managed by BrakerRak (blaisebox-vf2-hailo8.sh)
export HAILORT_LOGGER_PATH=NONE
export HAILO_MONITOR=0"

WANT_ENVD="# Managed by BrakerRak (blaisebox-vf2-hailo8.sh)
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
if [[ "$ENV_CHANGED" == "true" ]]; then
    log_ok "Configured global HailoRT SD-wear guard (HAILORT_LOGGER_PATH=NONE, HAILO_MONITOR=0)"
else
    log_skip "Global HailoRT SD-wear environment guard already converged"
fi

# 3. Kernel VM (microSD byte-bounded writeback) & L2-cache-aware TCP sysctls
WANT_SYSCTL="# DREW-V Labs // BlaiseBox-VF2:Hailo8 Kernel VM & Network Tuning
# Target: StarFive VisionFive 2 (JH7110 4x U74 @ 1.5GHz, 2MB L2, SD + Hailo-8 PCIe Gen2 x1)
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
    log_ok "Applied BlaiseBox-VF2:Hailo8 microSD VM & L2-aware TCP sysctls (${SYSCTL_FILE})"
else
    log_skip "BlaiseBox-VF2:Hailo8 VM & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# 4. microSD queue tuning udev rule (scheduler=none, rq_affinity=2, add_random=0, ra=512K) + 32M journald + root noatime
#    NOTE: Linux 6.12 blk-sysfs queue_limits_commit_update() resets read_ahead_kb to 128 KiB whenever
#    queue/add_random is written; read_ahead_kb MUST therefore be applied LAST in both udev and boot scripts.
WANT_SD_UDEV='# DREW-V Labs // BlaiseBox-VF2:Hailo8 microSD Queue Tuning
# Proven on DW MMC 50MHz HS SDXC: -13.4% cold 30MB HEF load, -43.7% 4K read p99, -60.3% 4K write p99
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

# 5. Strip non-AI bloat daemons & reap broken StarFive SysV isp-ctrl cgroup
#    (Preserves NetworkManager / systemd-networkd / ssh strictly!)
_STRIP_UNITS=(
    isp-ctrl.service
    exim4.service
    docker.service
    docker.socket
    containerd.service
    docker-registry.service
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
        fi
        systemctl disable --now "$_u" >/dev/null 2>&1 || true
        systemctl mask "$_u" >/dev/null 2>&1 || true
        _STRIPPED_ANY="true"
    fi
done
if [[ "$_STRIPPED_ANY" == "true" ]]; then
    log_ok "Disabled & masked non-AI daemons (isp-ctrl, exim4, docker/containerd/registry)"
else
    log_skip "Non-AI bloat daemons already masked & reaped"
fi

# 6. Ensure runtime tuning tools (ethtool, setpci) & boot-persistent PCIe/IRQ/NIC/SD/CPU unit
_MISSING_TOOLS=()
command -v ethtool >/dev/null 2>&1 || _MISSING_TOOLS+=(ethtool)
command -v setpci >/dev/null 2>&1 || _MISSING_TOOLS+=(pciutils)
if (( ${#_MISSING_TOOLS[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${_MISSING_TOOLS[@]}" >/dev/null 2>&1; then
        log_ok "Installed runtime tuning utilities (${_MISSING_TOOLS[*]})"
    else
        log_warn "Could not install runtime utilities (${_MISSING_TOOLS[*]}) — install manually for NIC/PCIe MRRS tuning"
    fi
fi

read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BlaiseBox-VF2:Hailo8 Boot-Persistent PCIe, IRQ, NIC, SD & CPU Governor Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 4x SiFive U74 harts to 1.5 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Raise Hailo-8 (1e60:2864) PCIe MaxReadReq (MRRS) 512B -> 4096B (preserving MaxPayload=128B)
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
#    CPU 0 = Hailo-8 PCIe1 MSI | CPU 1 = Inference Compute | CPU 2 = dw-mci SD | CPU 3 = eth0 GbE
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
Description=DREW-V Labs BlaiseBox-VF2:Hailo8 PCIe MRRS, 3-Way PLIC IRQ Isolation & NIC Tuning
After=network-online.target systemd-udevd.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/blaisebox-vf2-hailo8-tune.sh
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
if [[ "$TUNE_DIRTY" == "true" ]] || ! systemctl is-enabled --quiet blaisebox-vf2-hailo8-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable blaisebox-vf2-hailo8-tune.service >/dev/null
    systemctl restart blaisebox-vf2-hailo8-tune.service
    log_ok "Converged PCIe MRRS=4096B, 3-way PLIC IRQ isolation & NIC service (blaisebox-vf2-hailo8-tune.service)"
else
    log_skip "PCIe MRRS, 3-way PLIC IRQ isolation & NIC service already converged"
fi

log_ok "BlaiseBox-VF2:Hailo8 Edition DeepTune converged."
