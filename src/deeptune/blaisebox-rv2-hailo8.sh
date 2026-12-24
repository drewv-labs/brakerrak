#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BlaiseBox-RV2:Hailo8 (Race Car)
# Path: brakerrak/src/deeptune/blaisebox-rv2-hailo8.sh
#
# Usage:
#   bash src/deeptune/blaisebox-rv2-hailo8.sh check [--pre-forge]
#   sudo bash src/deeptune/blaisebox-rv2-hailo8.sh apply
#   bash src/deeptune/blaisebox-rv2-hailo8.sh status
#
# Preconditions (fail-fast):
#   • Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 harts, >= 6 GiB usable RAM)
#   • Discrete Hailo-8 M.2 PCIe NPU seated (vendor 0x1e60, device 0x2864)
#   • (post-forge) hailo_pci kernel module, /dev/hailo0, and hailortcli present
#
# Applied "Race Car" Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. Hailo-8 driver D0 persistence & silent logging (95-blaisebox-rv2-hailo8.conf)
#      + removal of any stale DataBroker hailo-disable modprobe guard
#   2. Race-car kernel module blacklist (IMG GPU pvrsrvkm, wireless/BT, ALSA audio,
#      camera, unused XFS/Btrfs/DM -> keeping hailo_pci, motorcomm, fq_codel)
#   3. Non-OS M.2 NVMe payload masking (unmounts DataBroker LVs, deactivates
#      vg_braker, scrubs /etc/fstab, unbinds non-OS PCIe NVMe class 0x010802
#      from built-in nvme driver without wiping NVMe data; releases 64 MiB HMB
#      + 9 MSI IRQs + 2.28 GiB PG18 HugePages)
#   4. Global HailoRT SD-wear guard (HAILORT_LOGGER_PATH=NONE, HAILO_MONITOR=0)
#   5. Byte-bounded SDR104 microSD VM writeback & L2-aware 4 MiB cubic+fq_codel
#      TCP sysctls (96-blaisebox-rv2-hailo8.conf)
#   6. SDR104 microSD queue udev rule (none, rq_affinity=2, add_random=0,
#      ra=512K ordered for Linux 6.12+ forward-compat) + ext4 noatime,commit=60
#      + 32M journald cap
#   7. Race-car package, service/socket/timer, doc/locale & non-RV2 firmware
#      trim (strictly preserving hailo8_fw.bin, esos.elf, rtl_nic, NM, SSH, ttyS0)
#   8. Boot-persistent Dual-Cluster isolation (Cluster 0 CPU0=Hailo MSI +
#      CPU1-3=Inference; Cluster 1 CPU4=mmc0 + CPU7=end0 GRO=off + RPS=70 +
#      RFS=32768 + fq_codel), Hailo-8 PCIe MRRS=4096B, non-OS NVMe unbind, and
#      1.6 GHz performance governor ordered strictly AFTER
#      spacemit-k1-irq-affinity.service (blaisebox-rv2-hailo8-tune.service)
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
    brak_log_init "BRAKERRAK:RV2-HAILO8"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:RV2-HAILO8]\033[0m %s\n" "$1"; }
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
  blaisebox-rv2-hailo8.sh check [--pre-forge]
  sudo blaisebox-rv2-hailo8.sh apply
  blaisebox-rv2-hailo8.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

MODPROBE_HAILO="/etc/modprobe.d/95-blaisebox-rv2-hailo8.conf"
MODPROBE_BLACKLIST="/etc/modprobe.d/95-blaisebox-rv2-racecar-blacklist.conf"
PROFILE_HAILO="/etc/profile.d/95-blaisebox-hailo8.sh"
ENVD_HAILO="/etc/environment.d/95-blaisebox-hailo8.conf"
SYS_ENV="/etc/environment"
SYSCTL_FILE="/etc/sysctl.d/96-blaisebox-rv2-hailo8.conf"
SD_UDEV_FILE="/etc/udev/rules.d/61-blaisebox-rv2-sd-tune.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-blaisebox-rv2-hailo8.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc"
TUNE_SCRIPT="/usr/local/sbin/blaisebox-rv2-hailo8-tune.sh"
TUNE_SERVICE="/etc/systemd/system/blaisebox-rv2-hailo8-tune.service"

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

_count_bound_non_os_nvme() {
    local root_src="" count=0 dev cls
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    [[ "$root_src" == /dev/nvme* ]] && { printf '0\n'; return 0; }
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && -L "${dev}/driver" ]]; then
            count=$((count + 1))
        fi
    done
    printf '%s\n' "$count"
}

_check_preconditions() {
    local -a missing=()

    # 1. Orange Pi RV2 / SpacemiT K1 (Ky X1) silicon, 8 harts & 8GB RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BlaiseBox-RV2:Hailo8 requires bare-metal Orange Pi RV2 (SpacemiT K1 / Ky X1)")
    elif ! grep -qiE 'orangepi.*rv2|ky.*x1.*rv2|spacemit.*k1|rv2' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BlaiseBox-RV2:Hailo8 requires Orange Pi RV2 / SpacemiT K1)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (SpacemiT K1 / Ky X1 requires 8x X60 harts)")
    fi
    if (( mem_gb < 6 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 6 GiB (Orange Pi RV2 8GB LPDDR4X required)")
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
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BlaiseBox-RV2:Hailo8:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BlaiseBox-RV2:Hailo8 preconditions satisfied (hailo8=${hailo_bdf:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BlaiseBox-RV2:Hailo8 (Race Car)"
    _bdf="$(_detect_hailo8_bdf)"
    _nopwr="$(cat /sys/module/hailo_pci/parameters/no_power_mode 2>/dev/null || echo n/a)"
    _odbg="$(cat /sys/module/hailo_pci/parameters/o_dbg 2>/dev/null || echo n/a)"
    _mrrs="n/a"
    if [[ -n "$_bdf" ]] && command -v lspci >/dev/null 2>&1; then
        _mrrs="$(lspci -vv -s "$_bdf" 2>/dev/null | awk '/MaxReadReq/ {for(i=1;i<=NF;i++) if($i=="MaxReadReq"){print $(i+1), $(i+2); exit}}' || echo n/a)"
    fi
    _nvme_bound="$(_count_bound_non_os_nvme)"
    _sd_sched="$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null || echo n/a)"
    _sd_ra="$(cat /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _gro="$(/usr/sbin/ethtool -k end0 2>/dev/null | awk '/generic-receive-offload:/ {print $2; exit}' || echo n/a)"
    _rps="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)"
    _kmod_cnt="$(awk 'NF>0 {n++} END {print n+0}' /proc/modules 2>/dev/null || echo n/a)"
    _svc_cnt="$(systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | wc -l | tr -d ' ' || echo n/a)"
    _pkg_cnt="$(dpkg-query -Wf '${Status}\n' 2>/dev/null | grep -c 'install ok installed' || echo n/a)"
    printf "  • Hailo-8 PCIe BDF  : %s (MRRS=%s, no_power_mode=%s, o_dbg=%s)\n" "${_bdf:-missing}" "${_mrrs:-n/a}" "$_nopwr" "$_odbg"
    printf "  • Non-OS NVMe Guard : %s (bound_non_os_nvme=%s)\n" "$([[ "$_nvme_bound" == "0" ]] && echo "masked/unbound" || echo "ACTIVE")" "$_nvme_bound"
    printf "  • Modprobe Config   : %s\n" "$([[ -f "$MODPROBE_HAILO" ]] && echo "converged (${MODPROBE_HAILO})" || echo "missing")"
    printf "  • Race-Car Blacklist: %s (loaded kmods=%s)\n" "$([[ -f "$MODPROBE_BLACKLIST" ]] && echo "converged" || echo "missing")" "$_kmod_cnt"
    printf "  • HailoRT Env Guard : %s\n" "$([[ -f "$PROFILE_HAILO" && -f "$ENVD_HAILO" ]] && echo "converged (HAILORT_LOGGER_PATH=NONE)" || echo "missing")"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • microSD Udev Rule : %s (sched=%s, ra=%s KiB)\n" "$([[ -f "$SD_UDEV_FILE" ]] && echo "converged" || echo "missing")" "$_sd_sched" "$_sd_ra"
    printf "  • Dual-Cluster NIC  : gro=%s | rps_cpus=%s\n" "$_gro" "$_rps"
    printf "  • Race-Car Footprint: running_svcs=%s | installed_pkgs=%s | nodoc=%s\n" "$_svc_cnt" "$_pkg_cnt" "$([[ -f "$DPKG_NODOC" ]] && echo active || echo absent)"
    printf "  • IRQ/PCIe/NIC Unit : %s\n" "$(systemctl is-enabled blaisebox-rv2-hailo8-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'blaisebox-rv2-hailo8.sh apply'."
fi

_check_preconditions

# ------------------------------------------------------------------------------
# 1. Hailo-8 PCIe kernel driver options: hold D0 (6.0x faster VDevice open) &
#    suppress info spam (o_dbg=3); remove any stale DataBroker hailo disable guard
# ------------------------------------------------------------------------------
if [[ -f /etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf ]]; then
    rm -f /etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf
    log_ok "Removed stale DataBroker Hailo disable guard (95-brakerbox-rv2-hailo-disable.conf)"
fi

WANT_MODPROBE="# DREW-V Labs // BlaiseBox-RV2:Hailo8 Kernel Driver Tuning
# - no_power_mode=Y: disables PCIe D0->D3 sleep (cuts VDevice open 12.95ms -> 2.15ms)
# - o_dbg=3: errors only (prevents dmesg spam on bursty inference sessions; stock=5)
# - force_allocation_from_driver=0 & force_desc_page_size=0: native Sv39 4KB userspace vDMA
#   (preserves 384 MiB CMA pool; desc_page_size > 4096 fails probe with -EINVAL on Sv39)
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

# ------------------------------------------------------------------------------
# 2. Race-car kernel module blacklist: drop unused IMG GPU, wireless/BT, ALSA,
#    camera, and DataBroker XFS/Btrfs/DM modules (keep hailo_pci, motorcomm, fq_codel)
# ------------------------------------------------------------------------------
WANT_BLACKLIST="# DREW-V Labs // BlaiseBox-RV2:Hailo8 Race-Car Module Blacklist
# Trims unused SpacemiT K1 IMG GPU, wireless/BT, audio, camera, and DataBroker storage modules.
blacklist pvrsrvkm
blacklist bcmdhd
blacklist dhd_static_buf
blacklist bluetooth
blacklist btusb
blacklist btbcm
blacklist btrtl
blacklist btintel
blacklist hci_uart
blacklist cfg80211
blacklist mac80211
blacklist snd
blacklist snd_pcm
blacklist snd_timer
blacklist snd_soc_hdmi_codec
blacklist snd_soc_simple_card
blacklist snd_soc_simple_card_utils
blacklist snd_soc_audio_graph_card
blacklist uvcvideo
blacklist xfs
blacklist btrfs
blacklist dm_mod
install pvrsrvkm /bin/false"

_BL_CHANGED="false"
if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$MODPROBE_BLACKLIST" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$MODPROBE_BLACKLIST" 0644
    _BL_CHANGED="true"
fi
for _kmod in pvrsrvkm xfs btrfs blake2b_generic dm_mod cls_flower sch_htb; do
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

# ------------------------------------------------------------------------------
# 3. Non-OS M.2 NVMe payload masking & DataBroker artifact scrub (ZERO NVMe WIPE)
#    On Linux 6.6.63-ky CONFIG_BLK_DEV_NVME=y (built-in), so masking requires
#    unmounting/deactivating non-OS LVM and unbinding PCIe class 0x010802.
# ------------------------------------------------------------------------------
_NVME_MASK_CHANGED="false"
for _db_unit in postgresql@18-main.service postgresql.service nfs-ganesha.service pigeoncoop.service mosquitto.service brakerbox-rv2-net-tune.service; do
    if systemctl is-active --quiet "$_db_unit" 2>/dev/null || systemctl is-enabled --quiet "$_db_unit" 2>/dev/null; then
        systemctl disable --now "$_db_unit" >/dev/null 2>&1 || true
        _NVME_MASK_CHANGED="true"
    fi
done
for _db_stale in \
    /etc/sysctl.d/96-brakerbox-rv2-blackdrive.conf \
    /etc/sysctl.d/90-rvdk-pg18-hugepages.conf \
    /etc/udev/rules.d/60-brakerbox-nvme-tune.rules \
    /etc/systemd/system/brakerbox-rv2-net-tune.service \
    /usr/local/sbin/brakerbox-rv2-net-tune.sh; do
    if [[ -e "$_db_stale" ]]; then
        rm -f "$_db_stale"
        _NVME_MASK_CHANGED="true"
    fi
done
for _mp in /mnt/nvme_pgdata /mnt/nfs_vault; do
    if mountpoint -q "$_mp" 2>/dev/null; then
        umount "$_mp" 2>/dev/null || true
        _NVME_MASK_CHANGED="true"
    fi
done
if command -v vgchange >/dev/null 2>&1 && [[ -d /dev/vg_braker ]]; then
    vgchange -an vg_braker >/dev/null 2>&1 || true
    _NVME_MASK_CHANGED="true"
fi
if [[ -f /etc/fstab ]] && grep -qE 'PGDATA_NVME|NFS_VAULT|/mnt/nvme_pgdata|/mnt/nfs_vault|vg_braker' /etc/fstab 2>/dev/null; then
    grep -vE 'PGDATA_NVME|NFS_VAULT|/mnt/nvme_pgdata|/mnt/nfs_vault|vg_braker' /etc/fstab | brak_atomic_write /etc/fstab 0644
    _NVME_MASK_CHANGED="true"
fi

_root_src_now="$(findmnt -no SOURCE / 2>/dev/null || true)"
if [[ "$_root_src_now" == /dev/mmcblk* ]]; then
    for _pdev in /sys/bus/pci/devices/*; do
        [[ -r "${_pdev}/class" ]] || continue
        _pcls="$(tr -d '[:space:]' < "${_pdev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$_pcls" == "0x010802" && -w "${_pdev}/driver/unbind" ]]; then
            basename "$_pdev" > "${_pdev}/driver/unbind" 2>/dev/null && _NVME_MASK_CHANGED="true" || true
        fi
    done
fi

if [[ "$_NVME_MASK_CHANGED" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Masked non-OS M.2 NVMe payload (unbound PCIe NVMe without wiping) & scrubbed DataBroker state"
else
    log_skip "Non-OS M.2 NVMe payload already masked/unbound & DataBroker state clean"
fi

# ------------------------------------------------------------------------------
# 4. HailoRT runtime SD-wear log guard (/etc/profile.d, /etc/environment.d, /etc/environment)
# ------------------------------------------------------------------------------
WANT_PROFILE="# Managed by BrakerRak (blaisebox-rv2-hailo8.sh)
export HAILORT_LOGGER_PATH=NONE
export HAILO_MONITOR=0"

WANT_ENVD="# Managed by BrakerRak (blaisebox-rv2-hailo8.sh)
HAILORT_LOGGER_PATH=NONE
HAILO_MONITOR=0"

WANT_SYS_ENV="# Managed by BrakerRak (blaisebox-rv2-hailo8.sh)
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
    log_ok "Configured global HailoRT SD-wear environment guard (HAILORT_LOGGER_PATH=NONE, HAILO_MONITOR=0)"
else
    log_skip "Global HailoRT SD-wear environment guard already converged"
fi

# ------------------------------------------------------------------------------
# 5. Kernel VM (SDR104 microSD byte-bounded writeback, zero HugePages) &
#    L2-aware 4 MiB cubic + fq_codel + RFS=32768 TCP sysctls
# ------------------------------------------------------------------------------
WANT_SYSCTL="# DREW-V Labs // BlaiseBox-RV2:Hailo8 Kernel VM & Network Tuning
# Target: Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 @ 1.6GHz, 2x512KB L2, SDR104 SD + Hailo-8 Gen2 x2)
# Bounded SDR104 microSD dirty writeback & release unused DB HugePages
vm.nr_hugepages = 0
vm.dirty_background_bytes = 16777216
vm.dirty_bytes = 67108864
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 65536
vm.swappiness = 1

# L2-aware 4 MiB 1GbE TCP buffers for CUBIC + fq_codel + intra-Cluster-1 RPS/RFS (Linux 6.6.63-ky)
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
net.core.rps_sock_flow_entries = 32768
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 524288
net.core.wmem_default = 524288
net.ipv4.tcp_rmem = 4096 262144 4194304
net.ipv4.tcp_wmem = 4096 262144 4194304
net.core.netdev_max_backlog = 8192
net.core.netdev_budget = 600
net.core.somaxconn = 4096
net.ipv4.tcp_max_syn_backlog = 4096
net.ipv4.tcp_slow_start_after_idle = 0"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BlaiseBox-RV2:Hailo8 microSD VM & L2-aware 4 MiB TCP sysctls (${SYSCTL_FILE})"
else
    log_skip "BlaiseBox-RV2:Hailo8 VM & TCP sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 6. SDR104 microSD queue tuning udev rule (scheduler=none, rq_affinity=2,
#    add_random=0, read_ahead_kb=512 LAST) + ext4 noatime,commit=60 + 32M journald
# ------------------------------------------------------------------------------
WANT_SD_UDEV='# DREW-V Labs // BlaiseBox-RV2:Hailo8 SDR104 microSD Queue Tuning
# Proven on SpacemiT K1 204.8MHz SDR104 SDXC: +8.0% 4K randwrite, -14.8% write p99, 87.4 MB/s HEF load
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
    log_ok "Applied SDR104 microSD queue udev rule & live sysfs (${SD_UDEV_FILE}, sched=none, ra=512 KiB)"
else
    log_skip "SDR104 microSD queue udev rule & live sysfs already converged (${SD_UDEV_FILE})"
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

# ------------------------------------------------------------------------------
# 7. Race-car package, doc/locale, non-RV2 firmware & service/socket/timer trim
#    (Preserves HailoRT, hailo8_fw.bin, esos.elf, rtl_nic, NM, SSH, ttyS0, git, perf)
# ------------------------------------------------------------------------------
WANT_DPKG_NODOC="# DREW-V Labs // BlaiseBox-RV2:Hailo8 Race-Car dpkg Filter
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
path-include=/usr/share/locale/locale.alias"

if ! printf '%s\n' "$WANT_DPKG_NODOC" | cmp -s - "$DPKG_NODOC" 2>/dev/null; then
    printf '%s\n' "$WANT_DPKG_NODOC" | brak_atomic_write "$DPKG_NODOC" 0644
    log_ok "Installed race-car dpkg nodoc/locale filter (${DPKG_NODOC})"
else
    log_skip "Race-car dpkg nodoc/locale filter already converged"
fi

_RACECAR_PURGE_PKGS=(
    # Unused DataBroker services & NVMe/LVM/XFS/Btrfs/SAN stack
    postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
    nfs-ganesha nfs-ganesha-vfs
    lvm2 dmeventd thin-provisioning-tools xfsprogs btrfs-progs nvme-cli
    # Wireless/BT, V4L, Console/Keymap, Mail, AppArmor & sysstat
    v4l-utils hostapd dnsmasq wireless-tools isc-dhcp-client
    console-setup console-setup-linux keyboard-configuration xkb-data
    lm-sensors apparmor sysstat
    # Benchmark & compile-only toolchains (HailoRT/hailo_pci are pre-installed runtime binaries)
    fio librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0 libnfs14
    cmake cmake-data ninja-build python3-pip man-db groff-base
    build-essential dpkg-dev fakeroot libfakeroot
    gcc g++ gcc-14 g++-14 cpp-14 gcc-riscv64-linux-gnu g++-riscv64-linux-gnu cpp-riscv64-linux-gnu
    gcc-14-riscv64-linux-gnu g++-14-riscv64-linux-gnu cpp-14-riscv64-linux-gnu
    libgcc-14-dev libstdc++-14-dev libc6-dev linux-libc-dev
    libasan8 libtsan2 liblsan0 libubsan1
    binutils binutils-common binutils-riscv64-linux-gnu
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
    if command -v apt-mark >/dev/null 2>&1; then
        _to_pin=()
        for _pin in \
            openssh-server network-manager netplan.io systemd-resolved \
            ethtool pciutils iproute2 git curl python3 zstd rsync gdisk \
            linux-perf cloud-guest-utils; do
            if [[ "$(dpkg-query -W -f='${Status}' "$_pin" 2>/dev/null || true)" == "install ok installed" ]]; then
                _to_pin+=("$_pin")
            fi
        done
        (( ${#_to_pin[@]} > 0 )) && apt-mark manual "${_to_pin[@]}" >/dev/null 2>&1 || true
    fi
    log_brak "Purging ${#_TO_PURGE[@]} non-AI race-car bloat packages (+ autoremove)..."
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 purge -y --auto-remove "${_TO_PURGE[@]}" >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 autoremove --purge -y >/dev/null 2>&1 || true
    mapfile -t _RC_PKGS < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files" {print $2}')
    if (( ${#_RC_PKGS[@]} > 0 )); then
        dpkg --purge "${_RC_PKGS[@]}" >/dev/null 2>&1 || true
    fi
    apt-get clean >/dev/null 2>&1 || true
    log_ok "Purged ${#_TO_PURGE[@]} non-AI packages and cleaned APT cache"
else
    log_skip "Race-car package set already trimmed (0 bloat packages installed)"
fi

# Trim docs, manpages, non-English locales, OrangePi factory junk & non-RV2 firmware
# (strictly preserving /usr/lib/firmware/hailo, esos.elf, rtl_nic, regulatory.db*)
_TRIMMED_FS="false"
for _stale_path in \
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
    /etc/cron.d/orangepi-updates \
    /etc/cron.d/orangepi-truncate-logs \
    /etc/cron.daily/orangepi-ram-logging \
    /root/.debug \
    /var/cache/man; do
    if [[ -e "$_stale_path" ]]; then
        rm -rf "$_stale_path"
        _TRIMMED_FS="true"
    fi
done
if [[ -d /usr/share/man ]] && [[ -n "$(find /usr/share/man -mindepth 1 -print -quit 2>/dev/null || true)" ]]; then
    find /usr/share/man -mindepth 1 -delete 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ -d /usr/share/info ]] && [[ -n "$(find /usr/share/info -type f -print -quit 2>/dev/null || true)" ]]; then
    find /usr/share/info -type f -delete 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ -d /usr/share/doc ]] && [[ -n "$(find /usr/share/doc -type f ! -name 'copyright' -print -quit 2>/dev/null || true)" ]]; then
    find /usr/share/doc -type f ! -name 'copyright' -delete 2>/dev/null || true
    find /usr/share/doc -mindepth 1 -type d -empty -delete 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ -d /usr/share/locale ]]; then
    _LOCALE_EXTRA="$(find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en' ! -name 'en_*' ! -name 'C' ! -name 'C.*' ! -name 'locale.alias' -print -quit 2>/dev/null || true)"
    if [[ -n "$_LOCALE_EXTRA" ]]; then
        find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'en' ! -name 'en_*' ! -name 'C' ! -name 'C.*' ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true
        _TRIMMED_FS="true"
    fi
fi
if [[ -d /usr/lib/firmware ]]; then
    for _fw in \
        aic8800d80 ap6210 ap6212 ap6275p arm aw87xxx_acf.bin \
        BCM4345C0.hcd BCM4345C5.hcd bootsplash.orangepi brcm \
        bt_configure_pskey.ini bt_configure_rf.ini clm_syn43711a0.blob \
        dvb-* edid ene-ub6250 fw_bcm* fw_syn* imx intel iwlwifi-* \
        mediatek meson mt76* nvram_ap* rkwifi rockchip rt2870.bin \
        RTL8192SU rtl_bt rtlbt rtlwifi rtw88 rtw89 s5p-mfc-v8.fw sdma \
        SYN43711A0.hcd ti-connectivity uwe5621ds v4l-coda960-* vpu \
        wcnmodem.bin wifi_* xr819; do
        for _fw_path in /usr/lib/firmware/${_fw}; do
            if [[ -e "$_fw_path" || -L "$_fw_path" ]]; then
                rm -rf "$_fw_path"
                _TRIMMED_FS="true"
            fi
        done
    done
fi
if [[ -d /var/cache/apt/archives ]] && compgen -G "/var/cache/apt/archives/*.deb" >/dev/null 2>&1; then
    rm -f /var/cache/apt/archives/*.deb 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ "$_TRIMMED_FS" == "true" ]]; then
    log_ok "Trimmed docs, manpages, non-EN locales, factory junk & non-RV2 firmware (hailo8_fw.bin & esos.elf preserved)"
else
    log_skip "Race-car filesystem docs/locales/firmware artifacts already trimmed"
fi

# Ensure lightweight runtime & first-boot expansion utilities (ethtool, setpci, sgdisk, growpart)
_MISSING_TOOLS=()
command -v ethtool >/dev/null 2>&1 || [[ -x /usr/sbin/ethtool ]] || _MISSING_TOOLS+=(ethtool)
command -v setpci >/dev/null 2>&1 || [[ -x /usr/bin/setpci ]] || _MISSING_TOOLS+=(pciutils)
command -v sgdisk >/dev/null 2>&1 || [[ -x /usr/sbin/sgdisk ]] || _MISSING_TOOLS+=(gdisk)
command -v growpart >/dev/null 2>&1 || _MISSING_TOOLS+=(cloud-guest-utils)
if (( ${#_MISSING_TOOLS[@]} > 0 )) && command -v apt-get >/dev/null 2>&1; then
    if DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 install -y --no-install-recommends "${_MISSING_TOOLS[@]}" >/dev/null 2>&1; then
        apt-get clean >/dev/null 2>&1 || true
        log_ok "Installed required runtime/firstboot utilities (${_MISSING_TOOLS[*]})"
    else
        log_warn "Could not install runtime utilities (${_MISSING_TOOLS[*]}) — install manually if offline"
    fi
fi

# Strip non-AI bloat daemons, sockets & timers (strictly preserves NetworkManager, ssh, serial-getty@ttyS0!)
_STRIP_UNITS=(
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
    lvm2-monitor.service
    getty@tty1.service
    cron.service
    dm-event.socket
    lvm2-lvmpolld.socket
    systemd-rfkill.socket
    uuidd.socket
    dpkg-db-backup.timer
    fstrim.timer
    logrotate.timer
    e2scrub_all.timer
    xfs_scrub_all.timer
    sysstat-rotate.timer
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
    log_ok "Disabled & masked non-AI services, sockets, and timers (race-car profile)"
else
    log_skip "Non-AI services, sockets, and timers already masked"
fi

# ------------------------------------------------------------------------------
# 8. Boot-persistent Dual-Cluster IRQ Isolation, Non-OS NVMe Unbind, Hailo-8
#    PCIe MRRS=4096B, x1_emac GRO=off + Intra-Cluster-1 RPS=70 + RFS=32768 +
#    fq_codel, SDR104 SD queue & 1.6 GHz performance governor.
#    Ordered strictly AFTER spacemit-k1-irq-affinity.service so Cluster-0/1
#    isolation survives every cold reboot!
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BlaiseBox-RV2:Hailo8 Boot-Persistent PCIe, Dual-Cluster IRQ, NIC, NVMe-Mask & SD Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 8x SpacemiT X60 harts to 1.6 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Mask/unbind any non-OS M.2 NVMe PCIe payload (class 0x010802) when OS root is microSD
#    Zero writes to NVMe; frees 64 MiB HMB + 9 PCIe MSI IRQs on Cluster 0.
root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_src" == /dev/mmcblk* ]]; then
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && -w "${dev}/driver/unbind" ]]; then
            basename "$dev" > "${dev}/driver/unbind" 2>/dev/null || true
        fi
    done
fi

# 3. Raise Hailo-8 (1e60:2864) PCIe MaxReadReq (MRRS) 512B -> 4096B (preserving MaxPayload=128B)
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

# 4. Enforce SDR104 SD root mount & block queue parameters (read_ahead_kb LAST for Linux 6.12+)
if [[ "$root_src" == /dev/mmcblk* && "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ -w "${mmc}/queue/scheduler" ]] && echo none > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && echo 2 > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && echo 0 > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && echo 512 > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 5. Dual-Cluster SpacemiT K1 PLIC IRQ Isolation:
#    Cluster 0 (512 KB L2_0): CPU 0 = Hailo-8 PCIe2 MSI | CPUs 1-3 = Inference & Host NMS
#    Cluster 1 (512 KB L2_1): CPU 4 = mmc0 SDR104 SD    | CPU 7 = end0 x1_emac | CPUs 4-6 = RPS (0x70)
while IFS= read -r sd_irq; do
    [[ -n "$sd_irq" && -w "/proc/irq/${sd_irq}/smp_affinity_list" ]] || continue
    echo 4 > "/proc/irq/${sd_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /mmc0|sdhci/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    if [[ -z "$NIC" ]]; then
        for cand in end0 eth0; do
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
    echo 7 > "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# 6. x1_emac GRO=off (prevents single-core do_csum+swiotlb pegging), Intra-Cluster-1 RPS (0x70),
#    RFS=32768 & fq_codel qdisc
if command -v ethtool >/dev/null 2>&1; then
    ethtool -K "$NIC" gro off 2>/dev/null || true
fi
if command -v tc >/dev/null 2>&1; then
    tc qdisc replace dev "$NIC" root fq_codel 2>/dev/null || true
fi
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && echo 70 > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && echo 32768 > "$rfc" 2>/dev/null || true
done
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BlaiseBox-RV2:Hailo8 Dual-Cluster IRQ, PCIe MRRS, NVMe Mask & x1_emac Tuning
After=network-online.target multi-user.target spacemit-k1-irq-affinity.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/blaisebox-rv2-hailo8-tune.sh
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
# Detect live runtime drift (e.g., Stage 5D rvdk deeptune resetting rps_cpus=0e / IRQ=1)
_TUNE_DRIFT="false"
if [[ "$(_count_bound_non_os_nvme)" != "0" ]]; then
    _TUNE_DRIFT="true"
fi
_live_nic="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
[[ -z "$_live_nic" && -d /sys/class/net/end0 ]] && _live_nic="end0"
if [[ -n "$_live_nic" && -r "/sys/class/net/${_live_nic}/queues/rx-0/rps_cpus" ]]; then
    _live_rps="$(tr -d '[:space:]' < "/sys/class/net/${_live_nic}/queues/rx-0/rps_cpus" 2>/dev/null || true)"
    [[ ! "$_live_rps" =~ ^0*70$ ]] && _TUNE_DRIFT="true"
    _live_gro="$(/usr/sbin/ethtool -k "$_live_nic" 2>/dev/null | awk '/generic-receive-offload:/ {print $2; exit}' || true)"
    [[ -n "$_live_gro" && "$_live_gro" != "off" ]] && _TUNE_DRIFT="true"
    _live_nic_irq="$(awk -v nic="$_live_nic" '$NF == nic {gsub(/:/,"",$1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
    if [[ -n "$_live_nic_irq" && -r "/proc/irq/${_live_nic_irq}/smp_affinity_list" ]]; then
        [[ "$(tr -d '[:space:]' < "/proc/irq/${_live_nic_irq}/smp_affinity_list" 2>/dev/null || true)" != "7" ]] && _TUNE_DRIFT="true"
    fi
fi
_live_sd_irq="$(awk '$0 ~ /mmc0|sdhci/ {gsub(/:/,"",$1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
if [[ -n "$_live_sd_irq" && -r "/proc/irq/${_live_sd_irq}/smp_affinity_list" ]]; then
    [[ "$(tr -d '[:space:]' < "/proc/irq/${_live_sd_irq}/smp_affinity_list" 2>/dev/null || true)" != "4" ]] && _TUNE_DRIFT="true"
fi
if [[ "$TUNE_DIRTY" == "true" || "$_TUNE_DRIFT" == "true" ]] || ! systemctl is-enabled --quiet blaisebox-rv2-hailo8-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable blaisebox-rv2-hailo8-tune.service >/dev/null
    systemctl restart blaisebox-rv2-hailo8-tune.service
    log_ok "Converged Dual-Cluster IRQ, PCIe MRRS=4096B, NVMe mask & x1_emac service (blaisebox-rv2-hailo8-tune.service)"
else
    log_skip "Dual-Cluster IRQ, PCIe MRRS, NVMe mask & x1_emac service already converged"
fi

mkdir -p /var/lib/brakerrak
if [[ ! -f /var/lib/brakerrak/racecar-trimmed.stamp ]]; then
    printf 'EDITION=blaisebox-rv2-hailo8\nCONVERGED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | brak_atomic_write /var/lib/brakerrak/racecar-trimmed.stamp 0644
fi

log_ok "BlaiseBox-RV2:Hailo8 Race-Car Edition DeepTune converged."
