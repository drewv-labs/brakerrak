#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-RV2:Ganesha (Pure NFSv4)
# Path: brakerrak/src/deeptune/brakerbox-rv2-ganesha.sh
#
# Usage:
#   bash src/deeptune/brakerbox-rv2-ganesha.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-rv2-ganesha.sh apply
#   bash src/deeptune/brakerbox-rv2-ganesha.sh status
#
# Preconditions (fail-fast):
#   • Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 harts @ 1.6 GHz, >= 6 GiB RAM)
#   • Dedicated non-OS M.2 payload NVMe (/dev/nvme*n1; OS on microSD/eMMC)
#   • Secondary Hailo-8/8L M.2 NPU (if present) is strictly masked/unbound
#   • (post-forge) Native 4Kn (4096B) Single-LV payload at /mnt/nfs_vault
#     (vg_braker/lv_nfsvault, 85%VG 4Kn XFS + 15%VG reserve) and NFS-Ganesha 6.5
#
# Applied Tuning Layers (100% idempotent [OK] / [SKIP], zero Pass-2 drift):
#   1. Cross-edition hygiene (strips BlaiseBox/BlackDrive/Slonik drop-ins &
#      reclaims vm.nr_hugepages=0 unlocking ~7.2 GiB LPDDR4X for Linux VFS page
#      cache & MDCACHE), Race-Car kernel module blacklist (Hailo-8/8L & IMG GPU
#      pvrsrvkm /bin/false + unused btrfs /bin/false on XFS vaults + WiFi/BT/
#      ALSA/camera), and pure-NFS VM writeback (64 MiB / 256 MiB,
#      vfs_cache_pressure=25) + 8 MiB cubic/fq_codel TCP sysctls
#   2. Dual-media storage udev rule (4Kn NVMe: none, rq_affinity=2, add_random=0,
#      ra=256K; SDR104 microSD: none, rq_affinity=2, add_random=0, ra=512K with
#      Linux 6.12+ add_random-before-read_ahead_kb order), WD_BLACK SN7100
#      APST=0/PS0 lock, microSD ext4 noatime,nodiratime (preserving RVDK
#      data=ordered + commit=5 durability), LVM QSPI mtdblock global_filter
#      guard & 64M microSD-safe journald cap
#   3. Warning-free Pure-TCP NFS-Ganesha 6.5 config
#      (/etc/ganesha/ganesha-rv2-ganesha.conf): Protocols=4, Enable_UDP=false,
#      Enable_NLM/RQUOTA=false, NFS_KRB5 Active_krb5=false (zero CRIT logs),
#      DIRECTORY_SERVICES idmapper, Minor_Versions=0,1,2 (Linux 7.0+ vers=4.0
#      compat), RPC_Ioq_ThrdMax=64, MDCACHE M3 (NParts=31, Entries_HWMark=200000,
#      Chunks 4096/1024, Dir_Chunk=256, FD 90/70/40), Disable_ACL=true (+6.7%
#      hot noac stat), Delegations=None, 1 MiB Max/PrefRead/Write + VIP cgroup
#      QoS drop-in (CPUWeight=200, IOWeight=500, Nice=-5, MemoryHigh=6G,
#      LimitNOFILE=1048576; leaves /etc/ganesha/ganesha.conf untouched for RVDK)
#   4. Race-Car appliance trim: purge PostgreSQL 18 + PGDG cache, PigeonCoop,
#      HailoRT, Mosquitto, btrfs-progs (on XFS vaults), fio, iperf3, Ceph/
#      Gluster/NBD/libnfs, binutils/build toolchain, docs, manpages, non-EN
#      locales, factory junk & non-RV2 firmware (strictly preserving esos.elf);
#      install 01-brakerbox-nodoc; pin Ganesha/XFS/LVM/RVDK packages (keeping
#      rpcbind installed as Debian dep while masked); mask legacy NFSv2/v3 &
#      unused units (keeping lvm2-monitor, fstrim.timer, logrotate.timer)
#   5. Boot-persistent 3-way Dual-Cluster isolation (CPU0=NVMe MSI, CPU4=mmc0,
#      CPU7=end0 GRO=off + intra-Cluster-1 RPS=60 [CPUs 5-6] + RFS=32768 +
#      pure fq_codel target=2ms interval=20ms ecn), SN7100 APST=0/PS0, Hailo
#      PCI unbind, and 1.6 GHz performance governor ordered strictly AFTER
#      spacemit-k1-irq-affinity.service (brakerbox-rv2-ganesha-tune.service)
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
    brak_log_init "BRAKERRAK:RV2-GANESHA"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:RV2-GANESHA]\033[0m %s\n" "$1"; }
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
  brakerbox-rv2-ganesha.sh check [--pre-forge]
  sudo brakerbox-rv2-ganesha.sh apply
  brakerbox-rv2-ganesha.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

BLACKLIST_FILE="/etc/modprobe.d/95-brakerbox-rv2-ganesha-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-brakerbox-rv2-ganesha.conf"
STORAGE_UDEV_FILE="/etc/udev/rules.d/60-brakerbox-rv2-ganesha-storage.rules"
GANESHA_CONF_SRC="/etc/ganesha/ganesha.conf"
GANESHA_CONF_ED="/etc/ganesha/ganesha-rv2-ganesha.conf"
GANESHA_DROPIN="/etc/systemd/system/nfs-ganesha.service.d/95-brakerbox-rv2-ganesha.conf"
NODOC_DPKG="/etc/dpkg/dpkg.cfg.d/01-brakerbox-nodoc"
TRIM_STAMP="/var/lib/brakerrak/racecar-trimmed.stamp"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-brakerbox-rv2-ganesha.conf"
TUNE_SCRIPT="/usr/local/sbin/brakerbox-rv2-ganesha-tune.sh"
TUNE_SERVICE="/etc/systemd/system/brakerbox-rv2-ganesha-tune.service"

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

_detect_unbound_nvme_pci() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local pdev cls
    for pdev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${pdev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${pdev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && ! -L "${pdev}/driver" ]]; then
            basename "$pdev"
            return 0
        fi
    done
    printf ''
}

_check_preconditions() {
    local -a missing=()

    # 1. Orange Pi RV2 / SpacemiT K1 (Ky X1) silicon & 8GB RAM floor
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model="" dt_compat=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -cd '[:print:]' < "${dt_root%/}/model" 2>/dev/null || true)"
    [[ -r "${dt_root%/}/compatible" ]] && dt_compat="$(tr '\0' ' ' < "${dt_root%/}/compatible" 2>/dev/null || true)"
    if [[ -z "$dt_model" && -z "$dt_compat" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BrakerBox-RV2:Ganesha requires bare-metal Orange Pi RV2 (SpacemiT K1 / Ky X1)")
    elif ! grep -qiE 'orangepi.*rv2|ky.*x1.*rv2|spacemit.*k1|rv2' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BrakerBox-RV2:Ganesha requires Orange Pi RV2 / SpacemiT K1)")
    fi

    local harts mem_gb
    harts="$(nproc 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 8 )); then
        missing+=("CPU harts=${harts} < 8 (SpacemiT K1 / Ky X1 requires 8x X60 harts)")
    fi
    if (( mem_gb < 6 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 6 GiB (BrakerBox-RV2:Ganesha requires the 8GB Orange Pi RV2 for VFS page cache + 200k MDCACHE headroom)")
    fi

    # 2. Dedicated M.2 payload NVMe presence (not backing root OS)
    local payload_dev unbound_bdf
    payload_dev="$(_detect_payload_nvme)"
    if [[ -z "$payload_dev" ]]; then
        unbound_bdf="$(_detect_unbound_nvme_pci)"
        if [[ -n "$unbound_bdf" ]]; then
            missing+=("Dedicated payload NVMe PCIe controller ${unbound_bdf} is present but unbound from 'nvme' (transitioning off BlaiseBox? Re-bind via: echo ${unbound_bdf} | sudo tee /sys/bus/pci/drivers/nvme/bind)")
        else
            missing+=("Dedicated payload NVMe missing: no non-OS /dev/nvme*n1 drive detected (BrakerBox-RV2:Ganesha requires an M.2 NVMe payload drive alongside microSD/eMMC OS)")
        fi
    fi

    # 3. Post-forge runtime criteria (skipped under --pre-forge before Stage 2/5B runs)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
        sysfs="${sysfs%/}"
        if [[ -n "$payload_dev" ]]; then
            local pbase lba_sz
            pbase="$(basename "$payload_dev")"
            lba_sz="$(cat "${sysfs}/block/${pbase}/queue/logical_block_size" 2>/dev/null || echo 0)"
            if [[ "$lba_sz" != "4096" ]]; then
                missing+=("Payload NVMe ${payload_dev} logical_block_size=${lba_sz} (expected native 4Kn 4096B; run 'sudo brakerrak init-payload' or 'sudo brakerrak --role brakerbox --tune ganesha')")
            fi
        fi
        if ! mountpoint -q /mnt/nfs_vault 2>/dev/null; then
            missing+=("NFS vault mount /mnt/nfs_vault is not mounted (vg_braker/lv_nfsvault 4Kn XFS required)")
        fi
        if [[ ! -f "$GANESHA_CONF_SRC" ]]; then
            missing+=("NFS-Ganesha base config (${GANESHA_CONF_SRC}) not found")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-RV2:Ganesha:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-RV2:Ganesha preconditions satisfied (payload=${payload_dev:-ok}, harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-RV2:Ganesha (Pure NFS-Ganesha 6.5)"
    _pdev="$(_detect_payload_nvme)"
    _pbase=""
    _nvme_ctrl=""
    [[ -n "$_pdev" ]] && _pbase="$(basename "$_pdev")"
    [[ -n "$_pdev" ]] && _nvme_ctrl="${_pdev%n*}"
    _nvme_lba="n/a"; _nvme_sched="n/a"; _nvme_rqa="n/a"; _nvme_ra="n/a"; _apst="n/a"; _ps="n/a"
    if [[ -n "$_pbase" && -d "/sys/block/${_pbase}/queue" ]]; then
        _nvme_lba="$(cat "/sys/block/${_pbase}/queue/logical_block_size" 2>/dev/null || echo n/a)"
        _nvme_sched="$(cat "/sys/block/${_pbase}/queue/scheduler" 2>/dev/null || echo n/a)"
        _nvme_rqa="$(cat "/sys/block/${_pbase}/queue/rq_affinity" 2>/dev/null || echo n/a)"
        _nvme_ra="$(cat "/sys/block/${_pbase}/queue/read_ahead_kb" 2>/dev/null || echo n/a)"
    fi
    if [[ -n "$_nvme_ctrl" && -c "$_nvme_ctrl" ]] && command -v nvme >/dev/null 2>&1; then
        _apst="$(nvme get-feature "$_nvme_ctrl" -f 0x0c </dev/null 2>/dev/null | head -n 1 | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2}' || echo n/a)"
        _ps="$(nvme get-feature "$_nvme_ctrl" -f 0x02 </dev/null 2>/dev/null | head -n 1 | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2}' || echo n/a)"
    fi
    _vault_fs="$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || echo unmounted)"
    _vault_opts="$(findmnt -no OPTIONS /mnt/nfs_vault 2>/dev/null || echo n/a)"
    _sd_sched="$(cat /sys/block/mmcblk0/queue/scheduler 2>/dev/null || echo n/a)"
    _sd_ra="$(cat /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _cpu_mhz="$(( $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 0) / 1000 ))"
    _cpu_gov="$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo n/a)"
    _gro="$(ethtool -k end0 2>/dev/null | awk '/generic-receive-offload:/ {print $2; exit}' || echo n/a)"
    _rps="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)"
    _hp="$(cat /proc/sys/vm/nr_hugepages 2>/dev/null || echo 0)"
    _mem_av="$(awk '/^MemAvailable:/ {printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    _gan_state="$(systemctl is-active nfs-ganesha.service 2>/dev/null || echo inactive)"
    _hailo_st="inactive"
    if grep -qE '^hailo(_|1x_)pci ' /proc/modules 2>/dev/null || [[ -c /dev/hailo0 ]]; then
        _hailo_st="ACTIVE (violation!)"
    fi
    _kmod_cnt="$(awk 'NF>0 {n++} END {print n+0}' /proc/modules 2>/dev/null || echo n/a)"
    _svc_cnt="$(systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | wc -l | tr -d ' ' || echo n/a)"
    _pkg_cnt="$(dpkg-query -Wf '${Status}\n' 2>/dev/null | grep -c 'install ok installed' || echo n/a)"
    printf "  • CPU Clock         : %s MHz (%s)\n" "$_cpu_mhz" "$_cpu_gov"
    printf "  • Payload NVMe      : %s (lbs=%sB, sched=%s, rqa=%s, ra=%s KiB, APST=%s, PS=%s)\n" "${_pdev:-missing}" "$_nvme_lba" "$_nvme_sched" "$_nvme_rqa" "$_nvme_ra" "${_apst:-n/a}" "${_ps:-n/a}"
    printf "  • NFS Vault Mount   : /mnt/nfs_vault (%s | %s)\n" "$_vault_fs" "$_vault_opts"
    printf "  • microSD Queue     : sched=%s, ra=%s KiB\n" "$_sd_sched" "$_sd_ra"
    printf "  • Hailo-8/8L Guard  : %s (%s)\n" "$_hailo_st" "$([[ -f "$BLACKLIST_FILE" ]] && echo converged || echo missing)"
    printf "  • Page Cache / HP   : HugePages=%s | MemAvailable=%s MiB\n" "$_hp" "$_mem_av"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • Storage Udev Rule : %s\n" "$([[ -f "$STORAGE_UDEV_FILE" ]] && echo "converged (${STORAGE_UDEV_FILE})" || echo "missing")"
    printf "  • Ganesha 6.5 Conf  : %s (service=%s)\n" "$([[ -f "$GANESHA_CONF_ED" && -f "$GANESHA_DROPIN" ]] && echo "converged (${GANESHA_CONF_ED})" || echo "missing")" "$_gan_state"
    printf "  • x1_emac / Cluster : gro=%s | rps_cpus=%s (CPUs 5-6) | qdisc=%s\n" "$_gro" "$_rps" "$(tc qdisc show dev end0 2>/dev/null | awk 'NR==1{print $2}' || echo n/a)"
    printf "  • Race-Car Footprint: running_svcs=%s | loaded_kmods=%s | installed_pkgs=%s | nodoc=%s\n" "$_svc_cnt" "$_kmod_cnt" "$_pkg_cnt" "$([[ -f "$NODOC_DPKG" ]] && echo active || echo absent)"
    printf "  • Boot Tune Service : %s\n" "$(systemctl is-enabled brakerbox-rv2-ganesha-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-rv2-ganesha.sh apply'."
fi

_check_preconditions

VAULT_FSTYPE="$(findmnt -no FSTYPE /mnt/nfs_vault 2>/dev/null || echo unknown)"
VAULT_IS_BTRFS="false"
if [[ "$VAULT_FSTYPE" == "btrfs" ]]; then
    VAULT_IS_BTRFS="true"
    log_warn "/mnt/nfs_vault is mounted as Btrfs (brownfield flip); native 4Kn XFS delivers 3.66x 4K sync IOPS & 2.14x 8K 70/30 on SpacemiT X60. Re-run with '--force-wipe-nvme' to convert."
fi

# ------------------------------------------------------------------------------
# 0. Scrub stale cross-edition artifacts (BlaiseBox / BlackDrive / Slonik) &
#    reclaim Sv39 HugePages into Linux VFS page cache
# ------------------------------------------------------------------------------
_STALE_CLEANED="false"
for _old_unit in \
    blaisebox-rv2-hailo8-tune.service \
    brakerbox-rv2-slonik-tune.service \
    brakerbox-rv2-slonik18-tune.service \
    brakerbox-rv2-slonik19-tune.service \
    brakerbox-rv2-net-tune.service \
    pigeoncoop.service \
    mosquitto.service \
    postgresql.service \
    postgresql@18-main.service \
    postgresql@19-main.service \
    nfs-server.service \
    nfs-kernel-server.service; do
    if systemctl is-active --quiet "$_old_unit" 2>/dev/null || systemctl is-enabled --quiet "$_old_unit" 2>/dev/null; then
        systemctl disable --now "$_old_unit" >/dev/null 2>&1 || true
        _STALE_CLEANED="true"
    fi
done
for _old_file in \
    /etc/systemd/system/blaisebox-rv2-hailo8-tune.service \
    /usr/local/sbin/blaisebox-rv2-hailo8-tune.sh \
    /etc/systemd/system/brakerbox-rv2-slonik-tune.service \
    /usr/local/sbin/brakerbox-rv2-slonik-tune.sh \
    /etc/systemd/system/brakerbox-rv2-slonik18-tune.service \
    /usr/local/sbin/brakerbox-rv2-slonik18-tune.sh \
    /etc/systemd/system/brakerbox-rv2-slonik19-tune.service \
    /usr/local/sbin/brakerbox-rv2-slonik19-tune.sh \
    /etc/systemd/system/brakerbox-rv2-net-tune.service \
    /usr/local/sbin/brakerbox-rv2-net-tune.sh \
    /etc/systemd/system/pigeoncoop.service \
    /etc/modprobe.d/95-blaisebox-rv2-hailo8.conf \
    /etc/modprobe.d/95-blaisebox-rv2-racecar-blacklist.conf \
    /etc/modprobe.d/95-brakerbox-rv2-hailo-disable.conf \
    /etc/modprobe.d/95-brakerbox-rv2-hailo-mask.conf \
    /etc/modprobe.d/95-brakerbox-rv2-slonik-blacklist.conf \
    /etc/modprobe.d/95-brakerbox-rv2-slonik18-blacklist.conf \
    /etc/modprobe.d/95-brakerbox-rv2-slonik19-blacklist.conf \
    /etc/sysctl.d/90-rvdk-pg18-hugepages.conf \
    /etc/sysctl.d/96-blaisebox-rv2-hailo8.conf \
    /etc/sysctl.d/96-brakerbox-rv2-blackdrive.conf \
    /etc/sysctl.d/96-brakerbox-rv2-slonik.conf \
    /etc/sysctl.d/96-brakerbox-rv2-slonik18.conf \
    /etc/sysctl.d/96-brakerbox-rv2-slonik19.conf \
    /etc/udev/rules.d/61-blaisebox-rv2-sd-tune.rules \
    /etc/udev/rules.d/60-brakerbox-nvme-tune.rules \
    /etc/udev/rules.d/60-brakerbox-rv2-slonik-storage.rules \
    /etc/udev/rules.d/60-brakerbox-rv2-slonik18-storage.rules \
    /etc/udev/rules.d/60-brakerbox-rv2-slonik19-storage.rules \
    /etc/udev/rules.d/51-hailo-udev.rules \
    /etc/modules-load.d/rvdk-hailo.conf \
    /etc/profile.d/95-blaisebox-hailo8.sh \
    /etc/environment.d/95-blaisebox-hailo8.conf \
    /etc/systemd/journald.conf.d/96-blaisebox-rv2-hailo8.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-rv2-blackdrive.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-rv2-slonik.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-rv2-slonik18.conf \
    /etc/systemd/journald.conf.d/96-brakerbox-rv2-slonik19.conf \
    /etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc \
    /etc/security/limits.d/95-brakerbox-rv2-slonik-postgres.conf \
    /etc/security/limits.d/95-brakerbox-rv2-slonik18-postgres.conf \
    /etc/security/limits.d/95-brakerbox-rv2-slonik19-postgres.conf \
    /etc/apt/sources.list.d/pgdg.list \
    /etc/apt/sources.list.d/rvdk-local-pgdg.list \
    /etc/apt/sources.list.d/rvdk-local-pgdg-19.list \
    /etc/ganesha/ganesha-blackdrive.conf; do
    if [[ -e "$_old_file" || -L "$_old_file" ]]; then
        rm -f "$_old_file"
        _STALE_CLEANED="true"
    fi
done
for _old_dir in \
    /etc/systemd/system/pigeoncoop.service.d \
    /etc/systemd/system/postgresql@18-main.service.d \
    /etc/systemd/system/postgresql@19-main.service.d \
    /etc/pigeoncoop \
    /etc/postgresql \
    /var/lib/postgresql \
    /var/log/postgresql \
    /var/lib/rvdk/pgdg-riscv64; do
    if [[ -d "$_old_dir" ]]; then
        rm -rf "$_old_dir"
        _STALE_CLEANED="true"
    fi
done
if [[ "$_STALE_CLEANED" == "true" ]]; then
    systemctl daemon-reload >/dev/null 2>&1 || true
    log_ok "Cleaned stale cross-edition (BlaiseBox / BlackDrive / Slonik / PG18) artifacts"
else
    log_skip "Cross-edition artifact hygiene already clean"
fi

# ------------------------------------------------------------------------------
# 1. Race-Car Kernel Module Blacklist (Hailo-8/8L strict inactivity + IMG GPU +
#    Btrfs on XFS vaults + wireless/BT/ALSA/camera) & Pure-NFS VM / TCP Sysctls
# ------------------------------------------------------------------------------
BTRFS_BLACKLIST_LINES=""
if [[ "$VAULT_IS_BTRFS" != "true" ]]; then
    BTRFS_BLACKLIST_LINES="blacklist btrfs
install btrfs /bin/false"
fi

WANT_BLACKLIST="# Managed by BrakerRak (brakerbox-rv2-ganesha.sh | Race Car)
# Keeps secondary Hailo-8/8L M.2 NPU strictly inactive and drops unused IMG GPU,
# Btrfs (~14 MiB kernel RAM on 4Kn XFS vaults), wireless/BT, audio, and camera modules.
blacklist hailo_pci
blacklist hailo1x_pci
install hailo_pci /bin/false
install hailo1x_pci /bin/false
blacklist pvrsrvkm
install pvrsrvkm /bin/false${BTRFS_BLACKLIST_LINES:+
${BTRFS_BLACKLIST_LINES}}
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
blacklist uvcvideo"

BL_CHANGED="false"
if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$BLACKLIST_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$BLACKLIST_FILE" 0644
    BL_CHANGED="true"
fi

# Unbind any enumerated Hailo PCI device (vendor 0x1e60) and unload blocked modules live
for _pdev in /sys/bus/pci/devices/*; do
    [[ -r "${_pdev}/vendor" ]] || continue
    if [[ "$(tr -d '[:space:]' < "${_pdev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)" == "0x1e60" ]]; then
        if [[ -w "${_pdev}/driver/unbind" ]]; then
            basename "$_pdev" > "${_pdev}/driver/unbind" 2>/dev/null && BL_CHANGED="true" || true
        fi
    fi
done
_UNLOAD_MODS=(hailo_pci hailo1x_pci pvrsrvkm cls_flower sch_htb)
[[ "$VAULT_IS_BTRFS" != "true" ]] && _UNLOAD_MODS+=(btrfs blake2b_generic)
for _kmod in "${_UNLOAD_MODS[@]}"; do
    if [[ -d "/sys/module/${_kmod}" ]]; then
        _kref="$(cat "/sys/module/${_kmod}/refcnt" 2>/dev/null || echo 1)"
        if [[ "$_kref" == "0" ]]; then
            rmmod "$_kmod" 2>/dev/null && BL_CHANGED="true" || true
        fi
    fi
done
if [[ "$BL_CHANGED" == "true" ]]; then
    log_ok "Converged Ganesha kernel blacklist & enforced Hailo-8/8L inactivity (${BLACKLIST_FILE})"
else
    log_skip "Ganesha kernel blacklist & Hailo-8/8L inactivity already converged (${BLACKLIST_FILE})"
fi

WANT_SYSCTL="# DREW-V Labs // BrakerBox-RV2:Ganesha Pure-NFS Kernel VM, Page-Cache & Network Tuning
# Target: Orange Pi RV2 (SpacemiT K1 / Ky X1, 8x X60 @ 1.6GHz, 8GB LPDDR4X, SD + 4Kn XFS SN7100)
# Reclaim 100% of Sv39 HugePages into Linux VFS page cache, dentry/inode caches & Ganesha MDCACHE.
vm.nr_hugepages = 0

# Pure-NFS 4Kn XFS writeback: 64 MiB / 256 MiB won #1 1M write, lowest read/write p99 & #1 noac stat
# while vfs_cache_pressure=25 preserves dentry/inode residency across 200k-entry MDCACHE workloads.
vm.dirty_background_bytes = 67108864
vm.dirty_bytes = 268435456
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 25
vm.min_free_kbytes = 65536
vm.swappiness = 1

# Kernel 6.6.63-ky omits CONFIG_TCP_CONG_BBR; 8 MiB CUBIC + pure fq_codel + GRO=off + RPS=60 (CPUs 5-6)
# delivers 939.3 Mbps RX (99.8% wire), 869.8 Mbps 4s bidir (+19.0%, 5.8x fewer retrans) & 0 outbound retrans.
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
net.core.rps_sock_flow_entries = 32768"

if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied RV2:Ganesha VM (nr_hugepages=0, 64M/256M, vfs_cache_pressure=25) & TCP sysctls (${SYSCTL_FILE})"
else
    _cur_hp="$(cat /proc/sys/vm/nr_hugepages 2>/dev/null || echo 0)"
    _cur_rfs="$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo 0)"
    _cur_db="$(sysctl -n vm.dirty_bytes 2>/dev/null || echo 0)"
    if (( _cur_hp > 0 )) || [[ "$_cur_rfs" != "32768" || "$_cur_db" != "268435456" ]]; then
        sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
        log_ok "Re-converged RV2:Ganesha sysctls (nr_hugepages=0, dirty_bytes=256M, rfs=32768)"
    else
        log_skip "RV2:Ganesha kernel VM, page-cache & TCP sysctls already converged (${SYSCTL_FILE})"
    fi
fi

# ------------------------------------------------------------------------------
# 2. Dual-Media Storage Udev Rule (NVMe + SDR104 microSD), SN7100 APST=0 / PS0,
#    microSD ext4 Endurance, LVM QSPI mtdblock Guard & 64M Journald Cap
#    NOTE: add_random precedes read_ahead_kb for Linux 6.12+ forward compatibility.
# ------------------------------------------------------------------------------
WANT_STORAGE_UDEV='# DREW-V Labs // BrakerBox-RV2:Ganesha Dual-Media Storage Queue Tuning
# - NVMe (4Kn WD_BLACK SN7100): none, rq_affinity=2 (cluster L2 locality), add_random=0, ra=256K
# - microSD (SDR104 OS): none, rq_affinity=2, add_random=0, ra=512K
# Order matters on Linux 6.12+: add_random precedes read_ahead_kb.
ACTION=="add|change", KERNEL=="nvme[0-9]*n[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="256"
ACTION=="add|change", KERNEL=="mmcblk[0-9]*", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"'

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
        if [[ "$_ns" != *"[none]"* || "$_nra" != "256" || "$_nrq" != "2" ]]; then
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
            if [[ "$_ms" != *"[none]"* || "$_mra" != "512" || "$_mrq" != "2" ]]; then
                STORAGE_NEEDS_APPLY="true"
                break
            fi
        done
    fi
fi

if [[ "$STORAGE_NEEDS_APPLY" == "true" ]]; then
    for _nv in /sys/block/nvme[0-9]*n[0-9]*; do
        [[ -d "${_nv}/queue" ]] || continue
        [[ -w "${_nv}/queue/scheduler" ]] && printf 'none' > "${_nv}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_nv}/queue/rq_affinity" ]] && printf '2' > "${_nv}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_nv}/queue/add_random" ]] && printf '0' > "${_nv}/queue/add_random" 2>/dev/null || true
        [[ -w "${_nv}/queue/read_ahead_kb" ]] && printf '256' > "${_nv}/queue/read_ahead_kb" 2>/dev/null || true
    done
    for _mmc in /sys/block/mmcblk[0-9]*; do
        [[ -d "${_mmc}/queue" ]] || continue
        [[ "$(basename "$_mmc")" == *boot* || "$(basename "$_mmc")" == *rpmb* ]] && continue
        [[ -w "${_mmc}/queue/scheduler" ]] && printf 'none' > "${_mmc}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_mmc}/queue/rq_affinity" ]] && printf '2' > "${_mmc}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_mmc}/queue/add_random" ]] && printf '0' > "${_mmc}/queue/add_random" 2>/dev/null || true
        [[ -w "${_mmc}/queue/read_ahead_kb" ]] && printf '512' > "${_mmc}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied dual-media NVMe & SDR104 microSD udev rules & live sysfs (${STORAGE_UDEV_FILE})"
else
    log_skip "Dual-media NVMe & SDR104 microSD udev rules & live sysfs already converged (${STORAGE_UDEV_FILE})"
fi

# Disable SN7100 APST & lock Power State 0 live (eliminates PS3/PS4 3-12ms wake spikes)
_PDEV_CUR="$(_detect_payload_nvme)"
_NVME_CTRL=""
[[ -n "$_PDEV_CUR" ]] && _NVME_CTRL="${_PDEV_CUR%n*}"
if [[ -n "$_NVME_CTRL" && -c "$_NVME_CTRL" ]] && command -v nvme >/dev/null 2>&1; then
    _apst_val="$(nvme get-feature "$_NVME_CTRL" -f 0x0c </dev/null 2>/dev/null | head -n 1 | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2}' || true)"
    _ps_val="$(nvme get-feature "$_NVME_CTRL" -f 0x02 </dev/null 2>/dev/null | head -n 1 | awk -F'value:' 'NF>1 {gsub(/[[:space:]]/,"",$2); print $2}' || true)"
    _cur_ps_lat="$(cat /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || echo "")"
    if [[ "$_apst_val" != "0x00000000" && "$_apst_val" != "00000000" ]] || [[ "$_ps_val" != "0x00000000" && "$_ps_val" != "00000000" ]] || [[ "$_cur_ps_lat" != "0" ]]; then
        nvme set-feature "$_NVME_CTRL" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$_NVME_CTRL" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
        [[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]] && printf '0' > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
        log_ok "Disabled NVMe APST & locked Power State 0 on ${_NVME_CTRL}"
    else
        log_skip "NVMe APST=0 & Power State 0 already converged on ${_NVME_CTRL}"
    fi
fi

# Persist & live-remount microSD root ext4 with noatime,nodiratime (preserves RVDK data=ordered & commit=5 durability)
_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$_root_src" == /dev/mmcblk* && "$_root_fstype" == "ext4" && -f /etc/fstab ]]; then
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
    if len(parts) >= 4 and parts[1] == "/" and parts[2] in ("ext4", "auto"):
        opts = [
            o for o in parts[3].split(",")
            if o not in ("relatime", "atime", "strictatime") and not o.startswith("commit=")
        ]
        for req in ("noatime", "nodiratime"):
            if req not in opts:
                opts.append(req)
        parts[3] = ",".join(opts)
        out.append("\t".join(parts))
    else:
        out.append(line)
print("\n".join(out))
PY
)"
    _sd_ext4_changed="false"
    if [[ "$_fstab_updated" != "$(cat /etc/fstab)" ]]; then
        printf '%s\n' "$_fstab_updated" | brak_atomic_write /etc/fstab 0644
        _sd_ext4_changed="true"
    fi
    _root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",nodiratime,"* || ",${_root_opts}," == *",commit=60"* ]]; then
        mount -o remount,noatime,nodiratime,commit=5 / 2>/dev/null || true
        _sd_ext4_changed="true"
    fi
    if [[ "$_sd_ext4_changed" == "true" ]]; then
        log_ok "Hardened microSD root ext4 with noatime,nodiratime (data=ordered, commit=5 durability)"
    else
        log_skip "microSD root ext4 endurance options already converged (noatime,nodiratime)"
    fi
fi

# Guard LVM from scanning /dev/mtdblock* (eliminates x1_qspi >16MiB map-size I/O errors)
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

# MicroSD-safe persistent journald cap (64M max)
WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=64M
SystemKeepFree=512M
RuntimeMaxUse=32M
SyncIntervalSec=30s"
if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=32M >/dev/null 2>&1 || true
    log_ok "Tightened microSD-safe journald cap to 64M (${JOURNALD_DROPIN})"
else
    log_skip "MicroSD-safe journald 64M cap already converged"
fi

# ------------------------------------------------------------------------------
# 3. Warning-Free Pure-TCP NFS-Ganesha 6.5 Config & VIP Cgroup QoS Drop-In
#    Leaves /etc/ganesha/ganesha.conf & 90-rvdk-qos.conf untouched so upstream
#    RVDK mods/nfs-vault stays [SKIP] on Pass 2, dynamically inheriting every
#    EXPORT block (zero hardcoded LAN CIDRs).
# ------------------------------------------------------------------------------
_render_ganesha_v6_exports() {
    local src="$1"
    awk '
        function flush_export() {
            if (eid != "" && path != "") {
                if (pseudo == "") pseudo = path
                if (squash == "") squash = "Root_Squash"
                if (clients == "") clients = "127.0.0.1"
                if (index(clients, "127.0.0.1") == 0) {
                    clients = clients ", 127.0.0.1"
                }
                printf "\nEXPORT {\n"
                printf "    Export_Id = %s;\n", eid
                printf "    Path = \"%s\";\n", path
                printf "    Pseudo = \"%s\";\n", pseudo
                printf "    Protocols = 4;\n"
                printf "    Transports = TCP;\n"
                printf "    Access_Type = None;\n"
                printf "    Squash = %s;\n", squash
                printf "    SecType = sys;\n"
                printf "    Disable_ACL = true;\n"
                printf "    Delegations = None;\n"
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

if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1 && [[ -f "$GANESHA_CONF_SRC" ]]; then
    _GANESHA_EXPORTS="$(_render_ganesha_v6_exports "$GANESHA_CONF_SRC")"
    if [[ -n "$_GANESHA_EXPORTS" ]]; then
        WANT_GANESHA_CONF="# ==============================================================================
# DREW-V Labs // BrakerBox-RV2:Ganesha Pure NFS-Ganesha 6.5 (FSAL_VFS, 4Kn XFS)
# Managed by: brakerrak/src/deeptune/brakerbox-rv2-ganesha.sh
# - Pure TCP :2049 only (Enable_UDP/NLM/RQUOTA=false; NFS_KRB5 Active_krb5=false)
# - Empirical X60 + 4Kn XFS winners: RPC_Ioq_ThrdMax=64, Disable_ACL=true (+6.7%
#   hot noac stat), Delegations=None, Minor_Versions=0,1,2, 1 MiB I/O
# - Unlocked MDCACHE M3 (NParts=31, 200k entries, 4096/1024 chunks, Dir_Chunk=256)
# ==============================================================================
NFS_CORE_PARAM {
    Protocols = 4;
    Enable_UDP = false;
    Enable_NLM = false;
    Enable_RQUOTA = false;
    RPC_Ioq_ThrdMax = 64;
    RPC_Max_Connections = 256;
    Mount_Path_Pseudo = true;
}

NFS_KRB5 {
    Active_krb5 = false;
}

DIRECTORY_SERVICES {
    DomainName = \"localdomain\";
    Idmapped_User_Time_Validity = 600;
    Idmapped_Group_Time_Validity = 600;
}

NFSV4 {
    Graceless = true;
    Minor_Versions = 0, 1, 2;
}

MDCACHE {
    NParts = 31;
    Entries_HWMark = 200000;
    Chunks_HWMark = 4096;
    Chunks_LWMark = 1024;
    Dir_Chunk = 256;
    FD_Limit_Percent = 90;
    FD_HWMark_Percent = 70;
    FD_LWMark_Percent = 40;
}
${_GANESHA_EXPORTS}"

        WANT_GANESHA_DROPIN="# Managed by BrakerRak (brakerbox-rv2-ganesha.sh)
# Pure NFS-Ganesha appliance: VIP CPU/IO scheduling priority (overrides RVDK
# 90-rvdk-qos.conf yield without mutating it), unlimited FD budget, and 6G cgroup
# safety ceiling (leaves ~1.7 GiB guaranteed OS/kernel headroom on 8GB RV2).
[Unit]
After=network-online.target local-fs.target
Wants=network-online.target

[Service]
ExecStart=
ExecStart=/usr/bin/ganesha.nfsd -C -L /var/log/ganesha/ganesha.log -f ${GANESHA_CONF_ED} -N NIV_EVENT
CPUWeight=200
IOWeight=500
Nice=-5
IOSchedulingClass=best-effort
IOSchedulingPriority=0
MemoryHigh=6G
LimitNOFILE=1048576"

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
            systemctl enable nfs-ganesha.service >/dev/null 2>&1 || true
            systemctl restart nfs-ganesha.service
            log_ok "Applied warning-free Pure-TCP NFS-Ganesha 6.5 config & VIP QoS (${GANESHA_CONF_ED})"
        elif ! systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
            systemctl enable --now nfs-ganesha.service
            log_ok "Started Pure-TCP NFS-Ganesha 6.5 service (${GANESHA_CONF_ED})"
        else
            log_skip "Pure-TCP NFS-Ganesha 6.5 config & VIP QoS already converged (${GANESHA_CONF_ED})"
        fi
    fi
fi

# ------------------------------------------------------------------------------
# 4. Race-Car Appliance Trim: HailoRT & Non-Ganesha Broker Purge + Service/Timer
#    Hygiene + Package/Doc/Locale/Firmware Strip (Strictly Preserving esos.elf)
# ------------------------------------------------------------------------------
HAILO_PURGED="false"
HAILO_LIBS_REMOVED="false"
for _stale_hailo in \
    /usr/bin/hailortcli \
    /usr/local/bin/hailortcli \
    /usr/local/lib/libhailort.so* \
    /usr/local/include/hailo \
    /usr/local/lib/cmake/HailoRT* \
    /usr/lib/firmware/hailo \
    /var/lib/rvdk/hailo-riscv64 \
    /usr/local/bin/pigeoncoop; do
    if [[ -e "$_stale_hailo" || -L "$_stale_hailo" ]]; then
        [[ "$_stale_hailo" == /usr/local/lib/* ]] && HAILO_LIBS_REMOVED="true"
        rm -rf "$_stale_hailo"
        HAILO_PURGED="true"
    fi
done
[[ "$HAILO_LIBS_REMOVED" == "true" ]] && ldconfig 2>/dev/null || true
if [[ "$HAILO_PURGED" == "true" ]]; then
    log_ok "Purged HailoRT artifacts & non-Ganesha PigeonCoop binary"
else
    log_skip "HailoRT & non-Ganesha broker binaries already purged"
fi

# Ensure LVM & maintenance timers/sockets are unmasked and active (recovering from BlaiseBox flips)
_ensure_unmasked=(lvm2-monitor.service dm-event.socket lvm2-lvmpolld.socket fstrim.timer logrotate.timer)
_unmasked_now=()
for _eu in "${_ensure_unmasked[@]}"; do
    _eu_st="$(systemctl is-enabled "$_eu" 2>/dev/null || true)"
    if [[ "$_eu_st" == "masked" || "$_eu_st" == "masked-runtime" ]]; then
        systemctl unmask "$_eu" >/dev/null 2>&1 || true
        systemctl enable "$_eu" >/dev/null 2>&1 || true
        _unmasked_now+=("$_eu")
    fi
done
if (( ${#_unmasked_now[@]} > 0 )); then
    log_ok "Unmasked & enabled required storage/maintenance units: ${_unmasked_now[*]}"
fi

# Mask legacy NFSv2/v3 & unused daemons/sockets/timers (strictly preserves NetworkManager, ssh, serial-getty@ttyS0, dbus, nfs-ganesha)
_race_mask_units=(
    dnsmasq.service
    hostapd.service
    rpcbind.socket
    rpcbind.service
    nfs-ganesha-lock.service
    nfs-blkmap.service
    rpc-statd.service
    rpc-statd-notify.service
    nfs-idmapd.service
    nfs-client.target
    nfs-server.service
    nfs-kernel-server.service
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
    log_ok "Masked legacy NFSv2/v3 & non-Ganesha units (${#_masked_now[@]}): ${_masked_now[*]}"
else
    log_skip "Legacy NFSv2/v3 & non-Ganesha services/timers already masked"
fi

# Dpkg nodoc policy + required firstboot tools + bloat package purge
WANT_NODOC='# Managed by BrakerRak (brakerbox-rv2-ganesha.sh)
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
    _missing_rt=()
    command -v growpart >/dev/null 2>&1 || _missing_rt+=(cloud-guest-utils)
    command -v sgdisk >/dev/null 2>&1 || _missing_rt+=(gdisk)
    command -v zerofree >/dev/null 2>&1 || _missing_rt+=(zerofree)
    if (( ${#_missing_rt[@]} > 0 )); then
        DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
        DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends -o DPkg::Lock::Timeout=120 "${_missing_rt[@]}" >/dev/null 2>&1 || true
        log_ok "Installed required appliance/firstboot tools (${_missing_rt[*]})"
    else
        log_skip "Required appliance/firstboot tools (growpart, sgdisk, zerofree) already installed"
    fi

    _race_purge=(
        postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
        libpq5 liburing2 ssl-cert
        mosquitto mosquitto-clients
        v4l-utils hostapd dnsmasq wireless-tools isc-dhcp-client
        python3-pip man-db groff-base gettext
        console-setup console-setup-linux keyboard-configuration xkb-data
        lm-sensors apparmor sysstat
        fio iperf3 libiperf0
        librados2 librbd1 libglusterfs0 libgfapi0 libgfrpc0 libgfxdr0 libnfs14 libnbd0
        binutils binutils-common binutils-riscv64-linux-gnu
    )
    [[ "$VAULT_IS_BTRFS" != "true" ]] && _race_purge+=(btrfs-progs)

    _has_dkms="false"
    if command -v dkms >/dev/null 2>&1 && [[ -n "$(dkms status 2>/dev/null || true)" ]]; then
        _has_dkms="true"
    fi
    if [[ "$_has_dkms" == "false" ]]; then
        _krel="$(uname -r 2>/dev/null || true)"
        _race_purge+=(build-essential g++ gcc dpkg-dev fakeroot cmake cmake-data ninja-build)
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
            # rpcbind & dbus stay pinned as Debian Depends of nfs-ganesha (rpcbind masked at systemd level)
            _to_pin=(
                openssh-server network-manager systemd-resolved nftables
                nfs-ganesha nfs-ganesha-vfs nfs-common rpcbind dbus
                lvm2 xfsprogs e2fsprogs parted util-linux nvme-cli
                ethtool iproute2 pciutils
                git curl python3 zstd rsync gdisk cloud-guest-utils zerofree
                linux-perf smartmontools btop gnupg locales bc jq
            )
            [[ "$VAULT_IS_BTRFS" == "true" ]] && _to_pin+=(btrfs-progs)
            _pinned_now=()
            for _pin in "${_to_pin[@]}"; do
                if [[ "$(dpkg-query -W -f='${Status}' "$_pin" 2>/dev/null || true)" == "install ok installed" ]]; then
                    _pinned_now+=("$_pin")
                fi
            done
            (( ${#_pinned_now[@]} > 0 )) && apt-mark manual "${_pinned_now[@]}" >/dev/null 2>&1 || true
        fi
        DEBIAN_FRONTEND=noninteractive apt-get purge -y -o DPkg::Lock::Timeout=120 "${_installed_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get autoremove -y -o DPkg::Lock::Timeout=120 --purge >/dev/null
        mapfile -t _rc_pkgs < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files"{print $2}')
        if (( ${#_rc_pkgs[@]} > 0 )); then
            dpkg --purge "${_rc_pkgs[@]}" >/dev/null 2>&1 || true
        fi
        apt-get clean >/dev/null 2>&1 || true
        log_ok "Purged non-Ganesha race-car bloat packages (${#_installed_purge[@]}): ${_installed_purge[*]}"
    else
        log_skip "Non-Ganesha race-car bloat packages & toolchain already purged"
    fi
fi

# Strip non-English locales, docs/manpages, factory junk & non-RV2 firmware (strictly preserving esos.elf)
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
if [[ -d /usr/share/info ]] && [[ -n "$(find /usr/share/info -mindepth 1 -maxdepth 2 -type f 2>/dev/null | head -n 1)" ]]; then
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
    /usr/src/wiringOP \
    /usr/src/wiringOP-Python \
    /usr/src/hello \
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
    if [[ -e "$_junk" ]]; then
        rm -rf "$_junk"
        _trim_changed="true"
    fi
done

# Prune non-RV2 wireless/BT/VPU/x86/other-SoC firmware; strictly preserve esos.elf, rtl_nic, regulatory.db*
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
if [[ -d /var/cache/apt/archives ]] && compgen -G "/var/cache/apt/archives/*.deb" >/dev/null 2>&1; then
    rm -f /var/cache/apt/archives/*.deb 2>/dev/null || true
    _trim_changed="true"
fi

if [[ "$_trim_changed" == "true" ]]; then
    log_ok "Completed race-car disk trim (locales, docs, manpages, factory junk, non-RV2 firmware; esos.elf preserved)"
else
    log_skip "Race-car disk trim (locales, docs, factory junk, non-RV2 firmware) already converged"
fi

mkdir -p /var/lib/brakerrak
if [[ ! -f "$TRIM_STAMP" ]] || ! grep -q '^EDITION=brakerbox-rv2-ganesha$' "$TRIM_STAMP" 2>/dev/null; then
    printf 'EDITION=brakerbox-rv2-ganesha\nCONVERGED_AT=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" | brak_atomic_write "$TRIM_STAMP" 0644
    log_ok "Recorded race-car trim stamp (${TRIM_STAMP})"
else
    log_skip "Race-car trim stamp already present (${TRIM_STAMP})"
fi

# ------------------------------------------------------------------------------
# 5. Boot-Persistent 3-Way Dual-Cluster Isolation, SN7100 APST=0/PS0, Hailo
#    PCI Unbind, x1_emac GRO=off + Intra-Cluster-1 RPS=60 + Pure fq_codel
#    Ordered strictly AFTER spacemit-k1-irq-affinity.service so our 3-way layout
#    survives every cold reboot cleanly!
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BrakerBox-RV2:Ganesha Boot-Persistent CPU, NVMe APST, Hailo Mask, 3-Way IRQ & x1_emac Tune
set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 8x SpacemiT X60 harts to 1.6 GHz performance governor
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && printf 'performance' > "$gov" 2>/dev/null || true
done

# 2. Enforce secondary Hailo-8/8L PCIe (0x1e60) strict inactivity
for pdev in /sys/bus/pci/devices/*; do
    [[ -r "${pdev}/vendor" ]] || continue
    if [[ "$(tr -d '[:space:]' < "${pdev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)" == "0x1e60" ]]; then
        [[ -w "${pdev}/driver/unbind" ]] && basename "$pdev" > "${pdev}/driver/unbind" 2>/dev/null || true
    fi
done

# 3. Disable NVMe APST & lock Power State 0 + dual-media block queue tuning
if [[ -w /sys/module/nvme_core/parameters/default_ps_max_latency_us ]]; then
    printf '0' > /sys/module/nvme_core/parameters/default_ps_max_latency_us 2>/dev/null || true
fi
if command -v nvme >/dev/null 2>&1; then
    for ctrl in /dev/nvme[0-9]*; do
        [[ -c "$ctrl" ]] || continue
        nvme set-feature "$ctrl" -f 0x0c -v 0 -l 256 -d /dev/zero </dev/null >/dev/null 2>&1 || true
        nvme set-feature "$ctrl" -f 0x02 -v 0 </dev/null >/dev/null 2>&1 || true
    done
fi
for nv in /sys/block/nvme[0-9]*n[0-9]*; do
    [[ -d "${nv}/queue" ]] || continue
    [[ -w "${nv}/queue/scheduler" ]] && printf 'none' > "${nv}/queue/scheduler" 2>/dev/null || true
    [[ -w "${nv}/queue/rq_affinity" ]] && printf '2' > "${nv}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${nv}/queue/add_random" ]] && printf '0' > "${nv}/queue/add_random" 2>/dev/null || true
    [[ -w "${nv}/queue/read_ahead_kb" ]] && printf '256' > "${nv}/queue/read_ahead_kb" 2>/dev/null || true
done
for mmc in /sys/block/mmcblk[0-9]*; do
    [[ -d "${mmc}/queue" ]] || continue
    [[ "$(basename "$mmc")" == *boot* || "$(basename "$mmc")" == *rpmb* ]] && continue
    [[ -w "${mmc}/queue/scheduler" ]] && printf 'none' > "${mmc}/queue/scheduler" 2>/dev/null || true
    [[ -w "${mmc}/queue/rq_affinity" ]] && printf '2' > "${mmc}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${mmc}/queue/add_random" ]] && printf '0' > "${mmc}/queue/add_random" 2>/dev/null || true
    [[ -w "${mmc}/queue/read_ahead_kb" ]] && printf '512' > "${mmc}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. 3-Way Dual-Cluster IRQ Isolation:
#    - Cluster 0 CPU 0: NVMe PCI-MSI (nvme0q0..q8)
#    - Cluster 1 CPU 4: SDR104 microSD (mmc0) & xhci-hcd
#    - Cluster 1 CPU 7: 1GbE x1_emac (end0) + RPS 0x60 (CPUs 5-6) + RFS 32768
while IFS= read -r irq; do
    [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] && printf '0' > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '/nvme0q/ {gsub(/:/, "", $1); print $1}' /proc/interrupts 2>/dev/null || true)

while IFS= read -r irq; do
    [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity_list" ]] && printf '4' > "/proc/irq/${irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '/mmc0|xhci-hcd/ {gsub(/:/, "", $1); print $1}' /proc/interrupts 2>/dev/null || true)

NIC=""
for _ in $(seq 1 15); do
    NIC="$(ip -4 route show default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}' || true)"
    [[ -n "$NIC" ]] && break
    sleep 1
done
[[ -z "$NIC" && -d /sys/class/net/end0 ]] && NIC="end0"
[[ -z "$NIC" && -d /sys/class/net/eth0 ]] && NIC="eth0"

if [[ -n "$NIC" && -d "/sys/class/net/${NIC}" ]]; then
    # Disable GRO so x1_emac software TCP checksums (do_csum) & swiotlb bounces fan out across Cluster-1 RPS cores
    command -v ethtool >/dev/null 2>&1 && ethtool -K "$NIC" gro off >/dev/null 2>&1 || true

    NIC_IRQ="$(awk -v nic="$NIC" '$0 ~ nic {gsub(/:/, "", $1); print $1; exit}' /proc/interrupts 2>/dev/null || true)"
    if [[ -n "$NIC_IRQ" && -w "/proc/irq/${NIC_IRQ}/smp_affinity_list" ]]; then
        printf '7' > "/proc/irq/${NIC_IRQ}/smp_affinity_list" 2>/dev/null || true
    fi

    # Intra-Cluster-1 RPS (0x60 = CPUs 5,6) sharing 512KB L2_1 with CPU 7 while isolating mmc0 on CPU 4
    for q in /sys/class/net/"$NIC"/queues/rx-*; do
        [[ -w "${q}/rps_cpus" ]] && printf '60' > "${q}/rps_cpus" 2>/dev/null || true
        [[ -w "${q}/rps_flow_cnt" ]] && printf '32768' > "${q}/rps_flow_cnt" 2>/dev/null || true
    done

    # Pure fq_codel (no HTB shaping overhead on pure-NFS node: 939.3 Mbps RX, 869.8 Mbps 4s bidir, 0 outbound retrans)
    modprobe sch_fq_codel 2>/dev/null || true
    tc qdisc replace dev "$NIC" root fq_codel target 2ms interval 20ms ecn 2>/dev/null || true
fi

# 5. Re-apply Ganesha sysctls cleanly (ensures nr_hugepages=0, 64M/256M VM & 8 MiB TCP win)
[[ -f /etc/sysctl.d/96-brakerbox-rv2-ganesha.conf ]] && sysctl -e -p /etc/sysctl.d/96-brakerbox-rv2-ganesha.conf >/dev/null 2>&1 || true
EOF

read -r -d '' WANT_TUNE_UNIT <<'EOF' || true
[Unit]
Description=DREW-V Labs BrakerBox-RV2:Ganesha Pure-NFS 3-Way IRQ, NVMe APST, Hailo Mask & x1_emac Tuning
After=network-online.target multi-user.target spacemit-k1-irq-affinity.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/brakerbox-rv2-ganesha-tune.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

TUNE_CHANGED="false"
if ! printf '%s\n' "$WANT_TUNE_SH" | cmp -s - "$TUNE_SCRIPT" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_SH" | brak_atomic_write "$TUNE_SCRIPT" 0755
    TUNE_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_TUNE_UNIT" | cmp -s - "$TUNE_SERVICE" 2>/dev/null; then
    printf '%s\n' "$WANT_TUNE_UNIT" | brak_atomic_write "$TUNE_SERVICE" 0644
    systemctl daemon-reload
    TUNE_CHANGED="true"
fi
if ! systemctl is-enabled --quiet brakerbox-rv2-ganesha-tune.service 2>/dev/null; then
    systemctl enable brakerbox-rv2-ganesha-tune.service >/dev/null 2>&1 || true
    TUNE_CHANGED="true"
fi

_cur_gro="$(ethtool -k end0 2>/dev/null | awk '/generic-receive-offload:/{print $2; exit}' || true)"
_cur_rps="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || true)"
_cur_qdisc="$(tc qdisc show dev end0 2>/dev/null | awk 'NR==1{print $2}' || true)"
if [[ "$TUNE_CHANGED" == "true" || "$_cur_gro" != "off" || "$_cur_rps" != "60" || "$_cur_qdisc" != "fq_codel" ]]; then
    systemctl restart brakerbox-rv2-ganesha-tune.service 2>/dev/null || bash "$TUNE_SCRIPT"
    log_ok "Applied boot-persistent 3-way Dual-Cluster IRQ, SN7100 APST=0, Hailo mask & x1_emac pure fq_codel tune (${TUNE_SERVICE})"
else
    log_skip "Boot-persistent 3-way Dual-Cluster IRQ, SN7100 APST=0 & x1_emac pure fq_codel tune already converged"
fi

log_ok "BrakerBox-RV2:Ganesha Edition DeepTune convergence complete."
