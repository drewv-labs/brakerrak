#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BlaiseBox-P550:Eswin20T (Race Car)
# Path: brakerrak/src/deeptune/blaisebox-p550-eswin20t.sh
#
# Usage:
#   bash src/deeptune/blaisebox-p550-eswin20t.sh check [--pre-forge]
#   sudo bash src/deeptune/blaisebox-p550-eswin20t.sh apply
#   bash src/deeptune/blaisebox-p550-eswin20t.sh status
#
# Preconditions (fail-fast):
#   • SiFive HiFive Premier P550 / ESWIN EIC7700X (4x SiFive P550 OoO harts,
#     >= 14 GiB usable Linux RAM + 6 GiB reserved MMZ NPU DMA pool)
#   • (post-forge) eic7700_npu / eic7700_dsp kernel modules, /dev/npu0,
#     /dev/es-dsp0..3, /opt/eswin/bin/es_run_model & E31/DSP firmware present
#
# Applied "Race Car" Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. ESWIN 20T NPU + 4x AI DSP kernel module hygiene: scrubs any stale DataBroker
#      eic7700_npu/dsp blacklist from 90-rvdk-eic7700x-deeptune.conf, ensures
#      boot-time loading (95-blaisebox-p550-eswin20t.conf), silences debug/dump
#      overhead (npu_debug_control=0, npu_dump_data_enable=0, loop_buf_enable=0,
#      dsp_log_level=0), and blacklists unused PowerVR GPU (pvrsrvkm), ALSA,
#      BT/wireless, XFS/Btrfs/DM, and fusb303b (curing 862 IRQ/s CPU0 storm)
#   2. Non-OS PCIe NVMe masking & DataBroker scrub: stops/disables PG18/Ganesha/
#      Mosquitto, unmounts DataBroker LVs, deactivates vg_braker, scrubs /etc/fstab
#      & dead Sv48 HugePages sysctl, and unbinds non-OS PCIe NVMe class 0x010802
#      from built-in nvme driver without touching NVMe data
#   3. Non-root ESWIN NPU/DSP/MMZ device access udev rule (62-blaisebox-p550-
#      eswin20t-npu.rules: /dev/npu*, /dev/es-dsp*, /dev/mmz_vb, llc_spram0)
#   4. RockOS 6.6.88-win2030 BBR+pfifo_fast 8 MiB TCP & byte-bounded HS400 eMMC
#      VM writeback sysctls (96-blaisebox-p550-eswin20t.conf; internal BBR pacing
#      outperforms cubic by +144 Mbps bidir without sch_fq)
#   5. HS400 eMMC queue udev rule (none, rq_affinity=1 avoiding single-L3 P550
#      rqa=2 write-tail cliff, add_random=0 before read_ahead_kb=128 for Linux
#      6.12+ forward-compat), ext4 noatime,nodiratime,commit=60, 32M journald cap
#      & 15s NetworkManager-wait-online cap
#   6. Race-car package, service/socket/timer & doc/locale trim (strictly
#      preserving es-sdk-npu/dsp/memory/sys/common/log/numa/hae/hw-watcher,
#      /lib/firmware/eic7700_* & dsp_kernels, locales, NM, SSH, ttyS0)
#   7. Boot-persistent runtime tuning unit (blaisebox-p550-eswin20t-tune.service)
#      ordered strictly AFTER eic7700x-cpufreq-performance, eic7700x-irq-affinity
#      & rvdk-p550-fusb-off: locks 4x P550 CPUs @ 1.80 GHz, NPU @ 1.50 GHz &
#      4x DSP @ 1.04 GHz (performance, polling_interval=0), sets active cooling
#      floor pwm1=80 (~5,270 RPM keeping 31 W continuous soak below 65C passive
#      trip), isolates PLIC IRQs (CPU0=NPU+DSP mbox, CPU1=mmc0+i2c+fan+pvt+usb3,
#      CPU2=end0, CPU3=end1+usb1), tunes st_gmac (1024 rings, rx=100us, tx=128us,
#      tx-frames=16, GRO on, RPS=0x8 CPU3-only, RFS=32768), and unbinds non-OS NVMe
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
    brak_log_init "BRAKERRAK:P550-ESWIN20T"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:P550-ESWIN20T]\033[0m %s\n" "$1"; }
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
  blaisebox-p550-eswin20t.sh check [--pre-forge]
  sudo blaisebox-p550-eswin20t.sh apply
  blaisebox-p550-eswin20t.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

MODPROBE_RVDK="/etc/modprobe.d/90-rvdk-eic7700x-deeptune.conf"
MODPROBE_NPU="/etc/modprobe.d/95-blaisebox-p550-eswin20t.conf"
MODPROBE_BLACKLIST="/etc/modprobe.d/95-blaisebox-p550-racecar-blacklist.conf"
MODLOAD_NPU="/etc/modules-load.d/95-blaisebox-p550-eswin20t.conf"
SYSCTL_FILE="/etc/sysctl.d/96-blaisebox-p550-eswin20t.conf"
EMMC_UDEV_FILE="/etc/udev/rules.d/61-blaisebox-p550-emmc-tune.rules"
NPU_UDEV_FILE="/etc/udev/rules.d/62-blaisebox-p550-eswin20t-npu.rules"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-blaisebox-p550-eswin20t.conf"
NM_WAIT_DROPIN="/etc/systemd/system/NetworkManager-wait-online.service.d/95-blaisebox-p550-eswin20t.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc"
TUNE_SCRIPT="/usr/local/sbin/blaisebox-p550-eswin20t-tune.sh"
TUNE_SERVICE="/etc/systemd/system/blaisebox-p550-eswin20t-tune.service"

_detect_mem_gb() {
    awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0
}

_count_bound_non_os_nvme() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local root_src="" count=0 dev cls
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    [[ "$root_src" == /dev/nvme* ]] && { printf '0\n'; return 0; }
    for dev in "${sysfs}"/bus/pci/devices/*; do
        [[ -r "${dev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && -L "${dev}/driver" ]]; then
            count=$((count + 1))
        fi
    done
    printf '%s\n' "$count"
}

_detect_eswin_npu_present() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    sysfs="${sysfs%/}"
    dev_root="${dev_root%/}"
    if [[ -e "${dev_root}/npu0" || -d "${sysfs}/module/eic7700_npu" || -d "${sysfs}/bus/platform/drivers/eswin_npu" || -d "${sysfs}/class/devfreq/51c00000.eswin-npu" ]]; then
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
        missing+=("Device-Tree model absent (${dt_root%/}/model): BlaiseBox-P550:Eswin20T requires bare-metal SiFive HiFive Premier P550 (ESWIN EIC7700X)")
    elif ! grep -qiE 'premier p550|eic7700|megrez|starpro64' <<< "${dt_model} ${dt_compat}"; then
        missing+=("Board mismatch: detected '${dt_model:-unknown}' (BlaiseBox-P550:Eswin20T requires SiFive HiFive Premier P550 / ESWIN EIC7700X)")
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

    # 2. ESWIN NPU kernel/runtime artifacts (checked post-forge; skipped under --pre-forge)
    if [[ "$PRE_FORGE" != "true" ]]; then
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        dev_root="${dev_root%/}"
        if ! _detect_eswin_npu_present; then
            missing+=("ESWIN 20T NPU driver not active (missing /dev/npu0 or eic7700_npu module; verify RockOS win2030 kernel and remove any eic7700_npu modprobe blacklist)")
        fi
        if [[ ! -e "${dev_root}/es-dsp0" ]]; then
            missing+=("ESWIN AI DSP device missing (${dev_root}/es-dsp0 absent; verify eic7700_dsp module)")
        fi
        if [[ ! -x /opt/eswin/bin/es_run_model ]]; then
            missing+=("ESWIN NPU runtime missing (/opt/eswin/bin/es_run_model not found; install es-sdk-npu)")
        fi
        if [[ ! -f /lib/firmware/eic7700_die0_e31_fw ]]; then
            missing+=("ESWIN E31 NPU firmware missing (/lib/firmware/eic7700_die0_e31_fw not found)")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf '[BRAKERRAK:EDITION-CHECK:FAILED] BlaiseBox-P550:Eswin20T preconditions not met:\n' >&2
        local item
        for item in "${missing[@]}"; do
            printf '  • %s\n' "$item" >&2
        done
        return 1
    fi
    return 0
}

_write_if_changed() {
    local dst="$1" mode="$2" content="$3" label="$4"
    local cur=""
    [[ -f "$dst" ]] && cur="$(cat "$dst" 2>/dev/null || true)"
    if [[ "$cur" == "$content" ]]; then
        log_skip "${label} (${dst} already converged)"
        return 1
    fi
    printf '%s\n' "$content" | brak_atomic_write "$dst" "$mode"
    log_ok "${label} -> ${dst}"
    return 0
}

_mask_non_os_nvme() {
    local root_src=""
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    if [[ "$root_src" == /dev/nvme* ]]; then
        log_skip "Root filesystem resides on NVMe (${root_src}); refusing to mask OS drive"
        return 0
    fi

    local changed="false" svc
    for svc in postgresql@18-main.service postgresql.service nfs-ganesha.service mosquitto.service; do
        if systemctl is-active --quiet "$svc" 2>/dev/null || systemctl is-enabled --quiet "$svc" 2>/dev/null; then
            systemctl disable --now "$svc" 2>/dev/null || true
            changed="true"
        fi
    done

    local mnt
    for mnt in /mnt/nvme_pgdata /mnt/nfs_vault; do
        if mountpoint -q "$mnt" 2>/dev/null; then
            umount "$mnt" 2>/dev/null || umount -l "$mnt" 2>/dev/null || true
            changed="true"
        fi
    done

    if command -v vgs >/dev/null 2>&1 && vgs vg_braker >/dev/null 2>&1; then
        vgchange -an vg_braker >/dev/null 2>&1 || true
        changed="true"
    fi

    if [[ -f /etc/fstab ]] && grep -qE '[[:space:]]/(mnt/nvme_pgdata|mnt/nfs_vault)[[:space:]]' /etc/fstab; then
        local fstab_clean
        fstab_clean="$(grep -vE '[[:space:]]/(mnt/nvme_pgdata|mnt/nfs_vault)[[:space:]]' /etc/fstab)"
        printf '%s\n' "$fstab_clean" | brak_atomic_write /etc/fstab 0644
        changed="true"
    fi

    if [[ -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf ]]; then
        rm -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
        changed="true"
    fi

    # Scrub stale DataBroker PGDG apt repo configs & local PG18 deb cache
    local pgdg_file
    for pgdg_file in /etc/apt/sources.list.d/pgdg* /etc/apt/sources.list.d/rvdk-local-pgdg*; do
        if [[ -e "$pgdg_file" ]]; then
            rm -f "$pgdg_file"
            changed="true"
        fi
    done
    if [[ -d /var/lib/rvdk/pgdg-riscv64 ]]; then
        rm -rf /var/lib/rvdk/pgdg-riscv64
        changed="true"
    fi

    local dev cls bdf
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && -L "${dev}/driver" ]]; then
            bdf="$(basename "$dev")"
            if [[ -w "${dev}/driver/unbind" ]]; then
                printf '%s' "$bdf" > "${dev}/driver/unbind" 2>/dev/null || true
                changed="true"
                log_ok "Unbound non-OS PCIe NVMe ${bdf} (data preserved untouched)"
            fi
        fi
    done

    if [[ "$changed" == "true" ]]; then
        log_ok "Non-OS PCIe NVMe & DataBroker scrub converged"
    else
        log_skip "Non-OS PCIe NVMe already masked and DataBroker services absent"
    fi
}

_apply_emmc_fstab_opts() {
    [[ -f /etc/fstab ]] || return 0
    local changed="false"
    local updated=""
    updated="$(python3 - <<'PY'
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
    local cur=""
    cur="$(cat /etc/fstab)"
    if [[ "$updated" != "$cur" ]]; then
        printf '%s\n' "$updated" | brak_atomic_write /etc/fstab 0644
        changed="true"
    fi
    local mnt cur_opts
    for mnt in / /boot; do
        mountpoint -q "$mnt" 2>/dev/null || continue
        cur_opts="$(findmnt -no OPTIONS "$mnt" 2>/dev/null || true)"
        if [[ "$cur_opts" != *"noatime"* || "$cur_opts" != *"commit=60"* ]]; then
            mount -o remount,noatime,nodiratime,commit=60 "$mnt" 2>/dev/null || true
            changed="true"
        fi
    done
    if [[ "$changed" == "true" ]]; then
        log_ok "HS400 eMMC ext4 mounts converged (noatime,nodiratime,commit=60)"
    else
        log_skip "HS400 eMMC ext4 mounts already converged (noatime,nodiratime,commit=60)"
    fi
}

_apply_racecar_trim() {
    local nodoc_content
    nodoc_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
path-exclude=/usr/share/doc/*
path-include=/usr/share/doc/*/copyright
path-exclude=/usr/share/man/*
path-exclude=/usr/share/info/*
path-exclude=/usr/share/groff/*
path-exclude=/usr/share/lintian/*
path-exclude=/usr/share/locale/*
path-include=/usr/share/locale/en*
path-include=/usr/share/locale/locale.alias
EOF
)"
    _write_if_changed "$DPKG_NODOC" 0644 "$nodoc_content" "dpkg nodoc/en-only filter" || true

    # Pin essential ESWIN NPU/DSP runtime & appliance packages before any purge/autoremove
    if command -v apt-mark >/dev/null 2>&1; then
        local -a pin_pkgs=(
            es-sdk-npu es-sdk-dsp es-sdk-memory es-sdk-sys es-sdk-common es-sdk-log es-sdk-numa
            es-hae es-sdk-video-utils es-hw-watcher
            openssh-server network-manager ethtool pciutils iproute2 git curl python3 zstd rsync
            gdisk cloud-guest-utils zerofree linux-perf sudo systemd-timesyncd e2fsprogs parted
            locales ca-certificates kmod udev procps iputils-ping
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

    # Strictly installed-only bloat purge list (NEVER touches gcc-14-base, locales, or ESWIN NPU/DSP)
    local -a purge_candidates=(
        es-sdk-sample-npu-runtime es-sdk-sample-npu-resnet50 es-sdk-sample-npu-mobilenetv2 es-sdk-sample-npu-rtmpose
        eswin-eic7x-gpu libgl1-mesa-dri libllvm16t64 libz3-4
        qemu-efi-aarch64 qemu-efi-arm qemu-system-misc qemu-system-arm qemu-system-mips qemu-system-x86
        qemu-system-ppc qemu-system-riscv qemu-system-sparc qemu-system-s390x qemu-system-data qemu-system-common
        qemu-utils qemu-block-extra ovmf seabios ipxe-qemu ipxe-qemu-256k-compat-efi-roms
        postgresql-18 postgresql-client-18 postgresql-common postgresql-client-common
        lvm2 dmeventd xfsprogs btrfs-progs nvme-cli rpcbind mosquitto mosquitto-clients
        firmware-amd-graphics firmware-realtek firmware-iwlwifi firmware-atheros firmware-brcm80211 firmware-misc-nonfree
        bluez alsa-utils mpv glmark2 glmark2-data glmark2-es2 glmark2-es2-wayland glmark2-es2-drm
        qttranslations5-l10n fonts-freefont-ttf iso-codes libvtk9.3 libgdal35 proj-data libflite1 librados2 libgdcm3.0t64
        libqt5gui5-gles libqt5widgets5t64 libqt5core5t64 libqt5dbus5t64 libqt5network5t64 libqt5svg5
        xkb-data x11-common libx11-data shared-mime-info
        binutils binutils-common binutils-riscv64-linux-gnu gettext gettext-base gnupg-l10n
        libwayland-client0 libwayland-server0 libdrm2 vulkan-tools
        linux-headers-6.6.88-win2030 linux-headers-generic
        gcc g++ build-essential gcc-14 gcc-14-riscv64-linux-gnu g++-14 g++-14-riscv64-linux-gnu
        cpp cpp-14 cpp-14-riscv64-linux-gnu libgcc-14-dev libstdc++-14-dev libc6-dev
        libopencv-dev libopencv-contrib-dev libopencv-dnn-dev libopencv-core-dev libopencv-imgproc-dev libopencv-calib3d-dev
        libavcodec-dev libavformat-dev libavutil-dev libswscale-dev libzstd-dev
        fio iperf3 sysstat cron man-db manpages
    )
    local -a to_purge=()
    local pkg pst
    for pkg in "${purge_candidates[@]}"; do
        pst="$(dpkg-query -Wf '${Status}' "$pkg" 2>/dev/null || true)"
        [[ "$pst" == "install ok installed" ]] && to_purge+=("$pkg")
    done
    if (( ${#to_purge[@]} > 0 )); then
        DEBIAN_FRONTEND=noninteractive apt-get purge -y "${to_purge[@]}" >/dev/null
        DEBIAN_FRONTEND=noninteractive apt-get autoremove --purge -y >/dev/null
        apt-get clean >/dev/null 2>&1 || true
        rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/*.deb /var/cache/man/* 2>/dev/null || true
        rm -rf /opt/eswin/sample-code /opt/eswin/data 2>/dev/null || true
        log_ok "Race-car purged ${#to_purge[@]} non-AI packages + orphan dependencies"
    else
        log_skip "Race-car package footprint already converged"
    fi

    # Strip non-copyright docs, manpages & non-EN locales (idempotent; preserves /lib/firmware/eic7700_* & dsp_kernels)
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
    if [[ "$stripped" == "true" ]]; then
        log_ok "Stripped docs, manpages & non-EN locales (ESWIN E31/DSP firmware preserved)"
    else
        log_skip "Docs, manpages & non-EN locales already trimmed"
    fi

    # Disable & mask non-AI background services, sockets & timers
    local -a mask_units=(
        bluetooth.service cron.service firstboot.service lvm2-monitor.service blk-availability.service
        dm-event.socket lvm2-lvmpolld.socket uuidd.socket
        dpkg-db-backup.timer sysstat-rotate.timer xfs_scrub_all.timer fstrim.timer
        apt-daily.timer apt-daily-upgrade.timer man-db.timer e2scrub_all.timer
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
        log_ok "Disabled & masked ${masked_cnt} non-AI services/sockets/timers"
    else
        log_skip "All non-AI background services/sockets/timers already masked"
    fi
}

_apply_all() {
    [[ $EUID -eq 0 ]] || log_fatal "apply requires root privileges (run with sudo)."
    _check_preconditions

    log_brak "Converging BlaiseBox-P550:Eswin20T Race-Car DeepTune Profile..."

    # 1. Scrub any stale DataBroker NPU/DSP blacklist in 90-rvdk-eic7700x-deeptune.conf
    if [[ -f "$MODPROBE_RVDK" ]] && grep -qE '^[[:space:]]*blacklist[[:space:]]+eic7700_(npu|dsp)$' "$MODPROBE_RVDK"; then
        local rvdk_clean
        rvdk_clean="$(grep -vE '^[[:space:]]*blacklist[[:space:]]+eic7700_(npu|dsp)$' "$MODPROBE_RVDK")"
        printf '%s\n' "$rvdk_clean" | brak_atomic_write "$MODPROBE_RVDK" 0644
        log_ok "Cleared stale eic7700_npu/eic7700_dsp blacklist from ${MODPROBE_RVDK}"
    else
        log_skip "No stale eic7700_npu/eic7700_dsp blacklist in ${MODPROBE_RVDK}"
    fi

    # 2. ESWIN 20T NPU & 4x AI DSP kernel module options + boot loading + race-car blacklist
    local npu_modprobe_content
    npu_modprobe_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Silence kernel debug/dump paths; keep loop_buf_enable=0 (empirical p99 winner)
options eic7700_npu npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0
options eic7700_dsp dsp_log_level=0
EOF
)"
    _write_if_changed "$MODPROBE_NPU" 0644 "$npu_modprobe_content" "ESWIN NPU/DSP modprobe options" || true

    local npu_modload_content
    npu_modload_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
eic7700_dsp
eic7700_npu
EOF
)"
    _write_if_changed "$MODLOAD_NPU" 0644 "$npu_modload_content" "ESWIN NPU/DSP boot module load" || true

    local blacklist_content
    blacklist_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh | Race Car)
# Suppress unused PowerVR GPU, USB-C fusb303b IRQ storm, ALSA, BT/wireless & unused FS modules
blacklist pvrsrvkm
blacklist fusb303b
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
blacklist mac80211
blacklist xfs
blacklist btrfs
blacklist dm_mod
EOF
)"
    _write_if_changed "$MODPROBE_BLACKLIST" 0644 "$blacklist_content" "Race-car kernel module blacklist" || true

    # 3. Non-OS PCIe NVMe masking & DataBroker scrub (zero writes to NVMe)
    _mask_non_os_nvme

    # 4. Non-root ESWIN NPU/DSP/MMZ udev rule
    local npu_udev_content
    npu_udev_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Allow unprivileged edge-AI processes access to ESWIN 20T NPU, 4x AI DSP, MMZ VB & LLC SPRAM
KERNEL=="npu[0-9]*", MODE="0666"
KERNEL=="es-dsp[0-9]*", MODE="0666"
KERNEL=="mmz_vb", MODE="0666"
SUBSYSTEM=="dma_heap", KERNEL=="llc_spram0", MODE="0666"
SUBSYSTEM=="eswin_heap", KERNEL=="mmz_nid_*", MODE="0666"
EOF
)"
    local udev_changed="false"
    if _write_if_changed "$NPU_UDEV_FILE" 0644 "$npu_udev_content" "Non-root ESWIN NPU/DSP udev rule"; then
        udev_changed="true"
    fi

    # 5. RockOS 6.6.88-win2030 BBR+pfifo_fast 8 MiB TCP & byte-bounded eMMC VM sysctls
    local sysctl_content
    sysctl_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Empirical st_gmac 1GbE winner on 6.6.88-win2030 (no sch_fq; internal BBR pacing beats cubic by +144 Mbps bidir)
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 8388608
net.core.wmem_max = 8388608
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 262144 8388608
net.ipv4.tcp_wmem = 4096 131072 8388608
net.core.netdev_max_backlog = 4096
net.core.rps_sock_flow_entries = 32768
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1

# Byte-bounded HS400 eMMC VM writeback (eliminates 5.1 GiB stock dirty_ratio write stalls)
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 500
vm.dirty_expire_centisecs = 3000
vm.swappiness = 1
vm.vfs_cache_pressure = 50
EOF
)"
    if _write_if_changed "$SYSCTL_FILE" 0644 "$sysctl_content" "BlaiseBox-P550:Eswin20T sysctl profile"; then
        sysctl --system >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    fi

    # 6. HS400 eMMC queue udev rule (add_random BEFORE read_ahead_kb for Linux 6.12+ forward-compat)
    local emmc_udev_content
    emmc_udev_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# HS400 eMMC: none scheduler (-67.3% 4K write p99 vs mq-deadline), rq_affinity=1 (single-L3 P550),
# add_random=0 ordered strictly before read_ahead_kb=128 (Linux 6.12+ blk-sysfs forward-compat)
ACTION=="add|change", KERNEL=="mmcblk[0-9]", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="1", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="128"
EOF
)"
    if _write_if_changed "$EMMC_UDEV_FILE" 0644 "$emmc_udev_content" "HS400 eMMC queue udev rule"; then
        udev_changed="true"
    fi
    if [[ "$udev_changed" == "true" ]] && command -v udevadm >/dev/null 2>&1; then
        udevadm control --reload-rules >/dev/null 2>&1 || true
        udevadm trigger --subsystem-match=block --subsystem-match=misc --subsystem-match=dma_heap >/dev/null 2>&1 || true
    fi

    _apply_emmc_fstab_opts

    # 7. 32M journald cap & 15s NetworkManager-wait-online cap
    local journald_content
    journald_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
[Journal]
SystemMaxUse=32M
RuntimeMaxUse=16M
MaxRetentionSec=7day
EOF
)"
    if _write_if_changed "$JOURNALD_DROPIN" 0644 "$journald_content" "Journald 32M HS400 eMMC cap"; then
        systemctl restart systemd-journald >/dev/null 2>&1 || true
    fi

    local nm_wait_content
    nm_wait_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
[Service]
ExecStart=
ExecStart=/usr/bin/nm-online -q -t 15
EOF
)"
    local daemon_reload="false"
    if _write_if_changed "$NM_WAIT_DROPIN" 0644 "$nm_wait_content" "NetworkManager-wait-online 15s cap"; then
        daemon_reload="true"
    fi

    # 8. Race-car bloat & service trim
    _apply_racecar_trim

    # 9. Boot-persistent runtime tuning script & systemd oneshot service
    local tune_script_content
    tune_script_content="$(cat <<'EOF'
#!/usr/bin/env bash
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
# Boot-persistent SiFive P550 + ESWIN 20T NPU + 4x AI DSP Race-Car runtime tuning
set -Eeuo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock 4x SiFive P550 CPU harts to performance (1.80 GHz)
for gov in /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor; do
    [[ -w "$gov" ]] && printf 'performance' > "$gov" 2>/dev/null || true
done

# 2. Ensure ESWIN DSP + NPU modules are loaded & quiet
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

# 3. Lock ESWIN 20T NPU (1.50 GHz) & 4x AI DSP (1.04 GHz) devfreq to performance (polling=0)
for dfp in /sys/class/devfreq/51c00000.eswin-npu /sys/class/devfreq/52280400.dsp_subsys:es_dsp@*; do
    [[ -d "$dfp" ]] || continue
    [[ -w "${dfp}/governor" ]] && printf 'performance' > "${dfp}/governor" 2>/dev/null || true
    [[ -w "${dfp}/polling_interval" ]] && printf '0' > "${dfp}/polling_interval" 2>/dev/null || true
done

# 4. Non-root device node permissions (NPU, DSP0..3, MMZ VB, LLC SPRAM)
for node in /dev/npu0 /dev/es-dsp0 /dev/es-dsp1 /dev/es-dsp2 /dev/es-dsp3 /dev/mmz_vb /dev/dma_heap/llc_spram0; do
    [[ -e "$node" ]] && chmod 0666 "$node" 2>/dev/null || true
done

# 5. Active edge-AI fan cooling floor (pwm1=80% -> ~5,270 RPM; keeps 31 W continuous soak under 65C passive trip)
for h in /sys/class/hwmon/hwmon*; do
    [[ -r "${h}/name" ]] || continue
    if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" && -w "${h}/pwm1" ]]; then
        printf '80' > "${h}/pwm1" 2>/dev/null || true
    fi
done

# 6. Suppress fusb303b USB-C IRQ storm & unused PowerVR GPU module if loaded
if [[ -d /sys/bus/i2c/drivers/fusb303b ]]; then
    for dev in /sys/bus/i2c/drivers/fusb303b/[0-9]*; do
        [[ -e "$dev" ]] || continue
        printf '%s' "$(basename "$dev")" > /sys/bus/i2c/drivers/fusb303b/unbind 2>/dev/null || true
    done
    rmmod fusb303b 2>/dev/null || true
fi
awk '$1 == "pvrsrvkm" {found=1} END {exit !found}' /proc/modules 2>/dev/null && rmmod pvrsrvkm 2>/dev/null || true

# 7. Unbind any non-OS PCIe NVMe controller (class 0x010802) without touching NVMe data
ROOT_SRC="$(findmnt -no SOURCE / 2>/dev/null || true)"
if [[ "$ROOT_SRC" != /dev/nvme* ]]; then
    for dev in /sys/bus/pci/devices/*; do
        [[ -r "${dev}/class" ]] || continue
        cls="$(tr -d '[:space:]' < "${dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
        if [[ "$cls" == "0x010802" && -L "${dev}/driver" && -w "${dev}/driver/unbind" ]]; then
            printf '%s' "$(basename "$dev")" > "${dev}/driver/unbind" 2>/dev/null || true
        fi
    done
fi

# 8. 4-Hart PLIC IRQ isolation:
#    CPU 0 (mask 1): NPU (50a40000.mbox) + 4x AI DSP (50a8..ae0000.mbox)
#    CPU 1 (mask 2): mmc0 + 51838000.i2c + fan_control + pvt + xhci:usb3
#    CPU 2 (mask 4): end0 primary 1GbE
#    CPU 3 (mask 8): end1 + xhci:usb1
pin_irq() {
    local pat="$1" mask="$2" irq
    while IFS= read -r irq; do
        [[ -n "$irq" && -w "/proc/irq/${irq}/smp_affinity" ]] || continue
        printf '%s' "$mask" > "/proc/irq/${irq}/smp_affinity" 2>/dev/null || true
    done < <(awk -v p="$pat" '$0 ~ p {gsub(/:/, "", $1); if ($1 ~ /^[0-9]+$/) print $1}' /proc/interrupts 2>/dev/null || true)
}
pin_irq '50a40000\.mbox' 1
pin_irq '50a[8ace]0000\.mbox' 1
pin_irq 'mmc0' 2
pin_irq '51838000\.i2c' 2
pin_irq 'fan_control' 2
pin_irq 'pvt' 2
pin_irq 'end0' 4
pin_irq 'end1' 8
pin_irq 'xhci-hcd:usb1' 8
pin_irq 'xhci-hcd:usb3' 2

# 9. st_gmac 1GbE tuning (1024 rings, rx=100us, tx=128us, tx-frames=16, GRO on, RPS=0x8 CPU3-only, RFS=32768)
for nic in end0 end1; do
    [[ -d "/sys/class/net/${nic}" ]] || continue
    if command -v ethtool >/dev/null 2>&1; then
        ethtool -G "$nic" rx 1024 tx 1024 >/dev/null 2>&1 || true
        ethtool -C "$nic" rx-usecs 100 tx-usecs 128 tx-frames 16 >/dev/null 2>&1 || true
        ethtool -K "$nic" gro on >/dev/null 2>&1 || true
    fi
    for q in "/sys/class/net/${nic}/queues"/rx-*; do
        [[ -d "$q" ]] || continue
        [[ -w "${q}/rps_cpus" ]] && printf '8' > "${q}/rps_cpus" 2>/dev/null || true
        [[ -w "${q}/rps_flow_cnt" ]] && printf '4096' > "${q}/rps_flow_cnt" 2>/dev/null || true
    done
done

# 10. HS400 eMMC live queue profile (add_random before read_ahead_kb)
if [[ -d /sys/block/mmcblk0/queue ]]; then
    printf 'none' > /sys/block/mmcblk0/queue/scheduler 2>/dev/null || true
    printf '1'    > /sys/block/mmcblk0/queue/rq_affinity 2>/dev/null || true
    printf '0'    > /sys/block/mmcblk0/queue/add_random 2>/dev/null || true
    printf '128'  > /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || true
fi

# 11. Re-apply BlaiseBox sysctl profile (wins over any lower-numbered drop-in)
[[ -f /etc/sysctl.d/96-blaisebox-p550-eswin20t.conf ]] && sysctl -p /etc/sysctl.d/96-blaisebox-p550-eswin20t.conf >/dev/null 2>&1 || true
EOF
)"
    _write_if_changed "$TUNE_SCRIPT" 0755 "$tune_script_content" "Boot-persistent tuning script" || true

    local tune_service_content
    tune_service_content="$(cat <<'EOF'
# Managed by BrakerRak (blaisebox-p550-eswin20t.sh)
[Unit]
Description=DREW-V Labs BlaiseBox-P550:Eswin20T Race-Car NPU/DSP/PLIC/NIC/eMMC Tuning
After=network-online.target multi-user.target eic7700x-cpufreq-performance.service eic7700x-irq-affinity.service rvdk-p550-fusb-off.service
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/blaisebox-p550-eswin20t-tune.sh

[Install]
WantedBy=multi-user.target
EOF
)"
    if _write_if_changed "$TUNE_SERVICE" 0644 "$tune_service_content" "Boot-persistent tuning systemd unit"; then
        daemon_reload="true"
    fi

    if [[ "$daemon_reload" == "true" ]]; then
        systemctl daemon-reload
    fi
    if ! systemctl is-enabled --quiet blaisebox-p550-eswin20t-tune.service 2>/dev/null; then
        systemctl enable blaisebox-p550-eswin20t-tune.service >/dev/null 2>&1
        log_ok "Enabled blaisebox-p550-eswin20t-tune.service"
    else
        log_skip "blaisebox-p550-eswin20t-tune.service already enabled"
    fi

    systemctl restart blaisebox-p550-eswin20t-tune.service
    log_ok "BlaiseBox-P550:Eswin20T live runtime tuning converged"
}

_print_status() {
    log_brak "BlaiseBox-P550:Eswin20T Edition DeepTune Status:"
    printf "  Board / Kernel : %s | %s\n" \
        "$(tr -cd '[:print:]' < /proc/device-tree/model 2>/dev/null || echo unknown)" \
        "$(uname -r)"
    printf "  CPU Governor   : %s (%s MHz)\n" \
        "$(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo n/a)" \
        "$(( $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq 2>/dev/null || echo 0) / 1000 ))"
    local npu_gov npu_poll
    npu_gov="$(cat /sys/class/devfreq/51c00000.eswin-npu/governor 2>/dev/null || echo n/a)"
    if [[ -r /sys/class/devfreq/51c00000.eswin-npu/polling_interval ]]; then
        npu_poll="$(cat /sys/class/devfreq/51c00000.eswin-npu/polling_interval 2>/dev/null || echo 0)ms"
    elif [[ "$npu_gov" == "performance" ]]; then
        npu_poll="0ms(static)"
    else
        npu_poll="n/a"
    fi
    printf "  ESWIN 20T NPU  : gov=%s freq=%s MHz poll=%s debug=%s dump=%s loop=%s\n" \
        "$npu_gov" \
        "$(( $(cat /sys/class/devfreq/51c00000.eswin-npu/cur_freq 2>/dev/null || echo 0) / 1000000 ))" \
        "$npu_poll" \
        "$(cat /sys/module/eic7700_npu/parameters/npu_debug_control 2>/dev/null || echo n/a)" \
        "$(cat /sys/module/eic7700_npu/parameters/npu_dump_data_enable 2>/dev/null || echo n/a)" \
        "$(cat /sys/module/eic7700_npu/parameters/loop_buf_enable 2>/dev/null || echo n/a)"
    printf "  ESWIN 4x DSP   : dsp0=%s (%s MHz) log_level=%s\n" \
        "$(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/governor 2>/dev/null || echo n/a)" \
        "$(( $(cat /sys/class/devfreq/52280400.dsp_subsys:es_dsp@0/cur_freq 2>/dev/null || echo 0) / 1000000 ))" \
        "$(cat /sys/module/eic7700_dsp/parameters/dsp_log_level 2>/dev/null || echo n/a)"
    printf "  Device Nodes   : /dev/npu0=%s /dev/es-dsp0=%s /dev/mmz_vb=%s\n" \
        "$(stat -c '%a' /dev/npu0 2>/dev/null || echo missing)" \
        "$(stat -c '%a' /dev/es-dsp0 2>/dev/null || echo missing)" \
        "$(stat -c '%a' /dev/mmz_vb 2>/dev/null || echo missing)"
    local fan_pwm="n/a" fan_rpm="n/a"
    for h in /sys/class/hwmon/hwmon*; do
        if [[ "$(cat "${h}/name" 2>/dev/null || true)" == "eswin_fan_control" ]]; then
            fan_pwm="$(cat "${h}/pwm1" 2>/dev/null || echo n/a)"
            fan_rpm="$(cat "${h}/fan1_input" 2>/dev/null || echo n/a)"
        fi
    done
    printf "  Active Cooling : pwm1=%s%% (%s RPM)\n" "$fan_pwm" "$fan_rpm"
    printf "  Non-OS NVMe    : bound_count=%s (0 = masked cleanly)\n" "$(_count_bound_non_os_nvme)"
    printf "  HS400 eMMC     : sched=%s rqa=%s add_random=%s ra=%sKB\n" \
        "$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/block/mmcblk0/queue/scheduler 2>/dev/null || echo n/a)" \
        "$(cat /sys/block/mmcblk0/queue/rq_affinity 2>/dev/null || echo n/a)" \
        "$(cat /sys/block/mmcblk0/queue/add_random 2>/dev/null || echo n/a)" \
        "$(cat /sys/block/mmcblk0/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    printf "  Network (end0) : cc=%s rps=%s rfs=%s rmem=%s\n" \
        "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)" \
        "$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)" \
        "$(sysctl -n net.core.rps_sock_flow_entries 2>/dev/null || echo n/a)" \
        "$(sysctl -n net.core.rmem_max 2>/dev/null || echo n/a)"
    local svc_en svc_act
    svc_en="$(systemctl is-enabled blaisebox-p550-eswin20t-tune.service 2>/dev/null || true)"
    svc_act="$(systemctl is-active blaisebox-p550-eswin20t-tune.service 2>/dev/null || true)"
    printf "  Tune Service   : enabled=%s active=%s\n" "${svc_en:-no}" "${svc_act:-inactive}"
    printf "  Footprint      : packages=%s root_used=%s\n" \
        "$(dpkg-query -f '${binary:Package}\n' -W 2>/dev/null | wc -l | tr -d '[:space:]')" \
        "$(df -h / 2>/dev/null | awk 'NR==2 {print $3}')"
}

case "$ACTION" in
    check)  _check_preconditions && log_ok "BlaiseBox-P550:Eswin20T preconditions satisfied" ;;
    apply)  _apply_all ;;
    status) _print_status ;;
esac
