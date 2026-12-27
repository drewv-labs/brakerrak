#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BlaiseBox-Jupiter2:A100 (Race Car)
# Path: brakerrak/src/deeptune/blaisebox-jupiter2-a100.sh
#
# Usage:
#   bash src/deeptune/blaisebox-jupiter2-a100.sh check [--pre-forge]
#   sudo bash src/deeptune/blaisebox-jupiter2-a100.sh apply
#   bash src/deeptune/blaisebox-jupiter2-a100.sh status
#
# Preconditions (fail-fast):
#   • Milk-V Jupiter 2 / SpacemiT K3 Pico-ITX (16 harts: 8x X100 + 8x A100, >= 14 GiB RAM)
#   • (post-forge) /dev/tcm (3 MiB on-die SRAM, 8x 384 KiB blocks) & spacemit-tcm-smi present
#
# Applied "Race Car" Tuning Layers (100% idempotent [OK] / [SKIP]):
#   1. IPv4-first /etc/gai.conf guard (prevents ULA IPv6 stalls on model/package fetches)
#   2. SpacemiT A100 runtime wiring (/opt/spacemit-a100, ld.so.conf.d, blaisebox-tcm-reaper,
#      blaisebox-nothp-exec PR_SET_THP_DISABLE+POSIX LLM launcher, GOMP_SPINCOUNT=0 env)
#   3. Race-car kernel module blacklist (ES8326 audio, rtw89 Wi-Fi 6, BT, XFS/Btrfs/DM)
#      + boot-autoload for tcp_bbr & sch_fq (preserving r8127 10GbE SFP+ & fusb301)
#   4. Kernel VM, multi-UID TCM /dev/shm guard (fs.protected_regular=0 — fixes silent 2.9x
#      cross-UID A100 degradation on Ubuntu 26.04) & 8 MiB BBR+fq TCP sysctls
#   5. 4Kn UFS queue udev rule (scheduler=none, rq_affinity=2, add_random=0, read_ahead_kb=512
#      STRICTLY LAST for Linux 6.18+) + ext4 noatime,nodiratime,commit=60 + 64M journald cap
#   6. Race-car GRUB cmdline drop-in (strips Plymouth/splash stall, sets GRUB_TIMEOUT=1 and
#      transparent_hugepage=always while LLM wrappers opt out via PR_SET_THP_DISABLE=1)
#   7. Race-car package, non-K3 firmware (~700 MB), doc/locale & idle unit/timer trim
#      (strictly preserving K3 boot/firmware/TCM/Realtek/SSH/networkd/perf/firstboot tools)
#   8. Boot-persistent Quad-Cluster isolation (Cluster 0 CPU1=end0 IRQ + CPU3=ufshcd IRQ +
#      CPU0,2=end0 RPS 0x0005; Cluster 1 CPU4-7=zero-IRQ host/IO; Clusters 2-3 CPU8-15=pure
#      A100/TCM compute), safe 2x2 end0 mq+fq+BBR+rx-usecs=16+EEE=off (avoids stmmac 4x4 TX
#      wedge), UFS power/control=on, THP=always+defrag=never, and TCM lock reaping ordered
#      strictly AFTER RVDK K3 services (blaisebox-jupiter2-a100-tune.service)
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
    brak_log_init "BRAKERRAK:JUPITER2-A100"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:JUPITER2-A100]\033[0m %s\n" "$1"; }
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
  blaisebox-jupiter2-a100.sh check [--pre-forge]
  sudo blaisebox-jupiter2-a100.sh apply
  blaisebox-jupiter2-a100.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

GAI_CONF="/etc/gai.conf"
LD_A100_CONF="/etc/ld.so.conf.d/95-blaisebox-a100.conf"
PROFILE_A100="/etc/profile.d/95-blaisebox-a100.sh"
ENVD_A100="/etc/environment.d/95-blaisebox-a100.conf"
MODULES_LOAD_FILE="/etc/modules-load.d/95-blaisebox-jupiter2-a100.conf"
MODPROBE_BLACKLIST="/etc/modprobe.d/95-blaisebox-jupiter2-racecar-blacklist.conf"
SYSCTL_FILE="/etc/sysctl.d/96-blaisebox-jupiter2-a100.conf"
UFS_UDEV_FILE="/etc/udev/rules.d/61-blaisebox-jupiter2-ufs-tune.rules"
GRUB_DROPIN="/etc/default/grub.d/95-blaisebox-jupiter2-a100.cfg"
JOURNALD_DROPIN="/etc/systemd/journald.conf.d/96-blaisebox-jupiter2-a100.conf"
DPKG_NODOC="/etc/dpkg/dpkg.cfg.d/01-blaisebox-nodoc"
REAPER_BIN="/usr/local/bin/blaisebox-tcm-reaper"
TUNE_SCRIPT="/usr/local/sbin/blaisebox-jupiter2-a100-tune.sh"
TUNE_SERVICE="/etc/systemd/system/blaisebox-jupiter2-a100-tune.service"
A100_OPT_DIR="/opt/spacemit-a100"

_check_preconditions() {
    local -a missing=()

    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    local dt_model=""
    [[ -r "${dt_root%/}/model" ]] && dt_model="$(tr -d '\0' < "${dt_root%/}/model" 2>/dev/null || true)"
    if [[ -z "$dt_model" ]]; then
        missing+=("Device-Tree model absent (${dt_root%/}/model): BlaiseBox-Jupiter2:A100 requires bare-metal Milk-V Jupiter 2 (SpacemiT K3)")
    elif ! grep -qiE 'jupiter\s*-?2|k3-pico|k3 pico|spacemit.*k3|aibox-k3' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BlaiseBox-Jupiter2:A100 requires Milk-V Jupiter 2 / SpacemiT K3)")
    fi

    local harts mem_gb
    # Note: on SpacemiT K3, default Cpus_allowed_list=0-7 restricts bare `nproc` to 8;
    # use `nproc --all` / /proc/cpuinfo to count all 16 harts (8x X100 + 8x A100).
    harts="$(nproc --all 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo 0)"
    mem_gb="$(awk '/^MemTotal:/ {printf "%d", $2/1048576; exit}' /proc/meminfo 2>/dev/null || echo 0)"
    if (( harts < 16 )); then
        missing+=("CPU harts=${harts} < 16 (SpacemiT K3 requires 8x X100 + 8x A100 harts)")
    fi
    if (( mem_gb < 14 )); then
        missing+=("Usable RAM=${mem_gb} GiB < 14 GiB (Milk-V Jupiter 2 16GB/32GB LPDDR5 required)")
    fi

    if [[ "$PRE_FORGE" != "true" ]]; then
        local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
        if [[ ! -c "${dev_root%/}/tcm" ]]; then
            missing+=("SpacemiT K3 TCM device node ${dev_root%/}/tcm missing (verify spacemit-tcm package & K3 kernel)")
        fi
        if ! command -v spacemit-tcm-smi >/dev/null 2>&1 && [[ ! -x /usr/bin/spacemit-tcm-smi ]]; then
            missing+=("spacemit-tcm-smi missing (install 'spacemit-tcm' from SpacemiT K3 PPA)")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BlaiseBox-Jupiter2:A100:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BlaiseBox-Jupiter2:A100 preconditions satisfied (model='${dt_model}', harts=${harts}, ram=${mem_gb} GiB)"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BlaiseBox-Jupiter2:A100 (Race Car)"
    _tcm_line="$(spacemit-tcm-smi 2>/dev/null | awk '/available_blocks=/ {print $0; exit}' || echo n/a)"
    _thp_en="$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || echo n/a)"
    _thp_df="$(cat /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || echo n/a)"
    _prot_reg="$(sysctl -n fs.protected_regular 2>/dev/null || echo n/a)"
    _ufs_sched="$(cat /sys/block/sda/queue/scheduler 2>/dev/null || echo n/a)"
    _ufs_ra="$(cat /sys/block/sda/queue/read_ahead_kb 2>/dev/null || echo n/a)"
    _ufs_pwr="$(cat /sys/devices/platform/soc/c0e00000.ufshc/power/control 2>/dev/null || echo n/a)"
    _cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo n/a)"
    _rps="$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || echo n/a)"
    _rx_us="$(/usr/sbin/ethtool -c end0 2>/dev/null | awk '/^rx-usecs:/ {print $2; exit}' || echo n/a)"
    _eee="$(/usr/sbin/ethtool --show-eee end0 2>/dev/null | awk -F': ' '/EEE status:/ {print $2; exit}' || echo n/a)"
    _x100_gov="$(cat /sys/devices/system/cpu/cpufreq/policy0/scaling_governor 2>/dev/null || echo n/a)"
    _a100_gov="$(cat /sys/devices/system/cpu/cpufreq/policy8/scaling_governor 2>/dev/null || echo n/a)"
    _kmod_cnt="$(awk 'NF>0 {n++} END {print n+0}' /proc/modules 2>/dev/null || echo n/a)"
    _svc_cnt="$(systemctl list-units --type=service --state=running --no-pager --no-legend 2>/dev/null | wc -l | tr -d ' ' || echo n/a)"
    _pkg_cnt="$(dpkg-query -Wf '${Status}\n' 2>/dev/null | grep -c 'install ok installed' || echo n/a)"
    printf "  • A100 TCM SRAM     : %s\n" "$_tcm_line"
    printf "  • A100 Runtime Kit  : %s (nothp-exec=%s, reaper=%s)\n" \
        "$([[ -d "$A100_OPT_DIR" ]] && echo "present (${A100_OPT_DIR})" || echo "absent")" \
        "$([[ -x /usr/local/bin/blaisebox-nothp-exec ]] && echo active || echo missing)" \
        "$([[ -x "$REAPER_BIN" ]] && echo active || echo missing)"
    printf "  • CPU Governors     : X100=%s | A100=%s\n" "$_x100_gov" "$_a100_gov"
    printf "  • THP & Multi-UID   : enabled=%s | defrag=%s | fs.protected_regular=%s\n" "$_thp_en" "$_thp_df" "$_prot_reg"
    printf "  • 4Kn UFS Queue     : sched=%s | ra=%s KiB | power/control=%s\n" "$_ufs_sched" "$_ufs_ra" "$_ufs_pwr"
    printf "  • 1GbE end0 (2x2)   : cc=%s | rx-usecs=%s | eee=%s | rps_cpus=%s\n" "$_cc" "$_rx_us" "$_eee" "$_rps"
    printf "  • Kernel Sysctl     : %s\n" "$([[ -f "$SYSCTL_FILE" ]] && echo "converged (${SYSCTL_FILE})" || echo "missing")"
    printf "  • GRUB Cmdline      : %s\n" "$([[ -f "$GRUB_DROPIN" ]] && echo "converged (${GRUB_DROPIN})" || echo "missing")"
    printf "  • Race-Car Footprint: running_svcs=%s | loaded_kmods=%s | installed_pkgs=%s | nodoc=%s\n" \
        "$_svc_cnt" "$_kmod_cnt" "$_pkg_cnt" "$([[ -f "$DPKG_NODOC" ]] && echo active || echo absent)"
    printf "  • Boot Tune Unit    : %s\n" "$(systemctl is-enabled blaisebox-jupiter2-a100-tune.service 2>/dev/null || echo disabled)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'blaisebox-jupiter2-a100.sh apply'."
fi

_check_preconditions

# ------------------------------------------------------------------------------
# 1. IPv4-first /etc/gai.conf guard (eliminates ULA IPv6 stalls on curl/APT/HF)
# ------------------------------------------------------------------------------
WANT_GAI="# DREW-V Labs // BlaiseBox-Jupiter2:A100 IPv4-First Resolver Preference
# Prevents indefinite stalls when end0 receives unrouted ULA IPv6 leases (fd00::/8).
precedence ::ffff:0:0/96  100"

if ! printf '%s\n' "$WANT_GAI" | cmp -s - "$GAI_CONF" 2>/dev/null; then
    printf '%s\n' "$WANT_GAI" | brak_atomic_write "$GAI_CONF" 0644
    log_ok "Converged IPv4-first resolver precedence (${GAI_CONF})"
else
    log_skip "IPv4-first resolver precedence already converged (${GAI_CONF})"
fi

# ------------------------------------------------------------------------------
# 2. SpacemiT A100 runtime ldconfig, global env, TCM reaper & LLM nothp wrappers
# ------------------------------------------------------------------------------
if [[ -d "${A100_OPT_DIR}/lib" ]]; then
    WANT_LD="${A100_OPT_DIR}/lib"
    if ! printf '%s\n' "$WANT_LD" | cmp -s - "$LD_A100_CONF" 2>/dev/null; then
        printf '%s\n' "$WANT_LD" | brak_atomic_write "$LD_A100_CONF" 0644
        ldconfig >/dev/null 2>&1 || true
        log_ok "Registered ${A100_OPT_DIR}/lib in dynamic linker cache (${LD_A100_CONF})"
    else
        log_skip "SpacemiT A100 linker path already registered (${LD_A100_CONF})"
    fi
else
    log_warn "${A100_OPT_DIR}/lib not found — install the SpacemiT A100 runtime bundle (spine-runtime 0.7.6 + spacemit-ort 2.1.0-a4 + spacemit-llama.cpp 0.2.8) into ${A100_OPT_DIR}"
fi

WANT_REAPER='#!/usr/bin/env bash
# DREW-V Labs // Reap orphaned SpacemiT K3 TCM locks & stale /dev/shm arbiter PID files
set -euo pipefail
python3 - "$@" <<'\''PY'\''
import ctypes, os, pathlib, re, subprocess, sys

force = "--force" in sys.argv[1:]
try:
    lib = ctypes.CDLL("libspine_tcm.so")
    lib.spine_tcm_runtime_mem_force_release.argtypes = [ctypes.c_int]
    lib.spine_tcm_runtime_mem_force_release.restype = ctypes.c_int
except OSError:
    lib = None

if force and lib is not None:
    for blk in range(8):
        lib.spine_tcm_runtime_mem_force_release(blk)
elif lib is not None:
    out = subprocess.run(["spacemit-tcm-smi"], capture_output=True, text=True).stdout
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 6 and parts[0].isdigit() and parts[1] == "busy":
            blk = int(parts[0])
            pid_s = parts[5]
            if pid_s.isdigit() and not os.path.exists(f"/proc/{pid_s}"):
                lib.spine_tcm_runtime_mem_force_release(blk)

shm = pathlib.Path("/dev/shm")
if shm.is_dir():
    for fp in shm.iterdir():
        m = re.match(r"^spert-arbiter-.*\.own\.(\d+)$", fp.name)
        if m and not os.path.exists(f"/proc/{m.group(1)}"):
            try:
                fp.unlink()
            except OSError:
                pass
        elif fp.name == "tcm_sync_standalone" or fp.name.endswith((".v5", ".v5.global.lock")):
            try:
                os.chmod(fp, 0o666)
            except OSError:
                pass
PY'

if ! printf '%s\n' "$WANT_REAPER" | cmp -s - "$REAPER_BIN" 2>/dev/null; then
    printf '%s\n' "$WANT_REAPER" | brak_atomic_write "$REAPER_BIN" 0755
    [[ -d "${A100_OPT_DIR}/bin" ]] && cp -f "$REAPER_BIN" "${A100_OPT_DIR}/bin/blaisebox-tcm-reaper" 2>/dev/null || true
    log_ok "Installed SpacemiT K3 TCM lock & /dev/shm reaper (${REAPER_BIN})"
else
    log_skip "SpacemiT K3 TCM lock & /dev/shm reaper already converged (${REAPER_BIN})"
fi

WANT_PROFILE="# Managed by BrakerRak (blaisebox-jupiter2-a100.sh)
export SPACEMIT_A100_ROOT=${A100_OPT_DIR}
export SPACEMIT_EP_LIB=${A100_OPT_DIR}/lib/libonnxruntime_ep_spacemit.so
export GOMP_SPINCOUNT=0"

WANT_ENVD="# Managed by BrakerRak (blaisebox-jupiter2-a100.sh)
SPACEMIT_A100_ROOT=${A100_OPT_DIR}
SPACEMIT_EP_LIB=${A100_OPT_DIR}/lib/libonnxruntime_ep_spacemit.so
GOMP_SPINCOUNT=0"

ENV_CHANGED="false"
if ! printf '%s\n' "$WANT_PROFILE" | cmp -s - "$PROFILE_A100" 2>/dev/null; then
    printf '%s\n' "$WANT_PROFILE" | brak_atomic_write "$PROFILE_A100" 0644
    ENV_CHANGED="true"
fi
if ! printf '%s\n' "$WANT_ENVD" | cmp -s - "$ENVD_A100" 2>/dev/null; then
    printf '%s\n' "$WANT_ENVD" | brak_atomic_write "$ENVD_A100" 0644
    ENV_CHANGED="true"
fi
if [[ "$ENV_CHANGED" == "true" ]]; then
    log_ok "Configured global SpacemiT A100 runtime environment (${PROFILE_A100}, ${ENVD_A100})"
else
    log_skip "Global SpacemiT A100 runtime environment already converged"
fi

# Ensure LLM wrappers use blaisebox-nothp-exec (PR_SET_THP_DISABLE=1 + SPACEMIT_MEM_BACKEND=POSIX)
if [[ -x "${A100_OPT_DIR}/bin/blaisebox-nothp-exec" ]]; then
    WRAP_CHANGED="false"
    if [[ "$(readlink -f /usr/local/bin/blaisebox-nothp-exec 2>/dev/null || true)" != "${A100_OPT_DIR}/bin/blaisebox-nothp-exec" ]]; then
        ln -sf "${A100_OPT_DIR}/bin/blaisebox-nothp-exec" /usr/local/bin/blaisebox-nothp-exec
        WRAP_CHANGED="true"
    fi
    for _lb in llama-cli llama-server llama-bench llama-completion llama-quantize llama-perplexity; do
        if [[ -x "${A100_OPT_DIR}/bin/${_lb}" ]]; then
            _want_wrap="$(printf '#!/usr/bin/env bash\nexec /opt/spacemit-a100/bin/blaisebox-nothp-exec /opt/spacemit-a100/bin/%s "$@"\n' "$_lb")"
            if ! printf '%s\n' "$_want_wrap" | cmp -s - "/usr/local/bin/spacemit-${_lb}" 2>/dev/null; then
                printf '%s\n' "$_want_wrap" | brak_atomic_write "/usr/local/bin/spacemit-${_lb}" 0755
                WRAP_CHANGED="true"
            fi
        fi
    done
    if [[ "$WRAP_CHANGED" == "true" ]]; then
        log_ok "Converged PR_SET_THP_DISABLE+POSIX wrappers (/usr/local/bin/spacemit-llama-*)"
    else
        log_skip "PR_SET_THP_DISABLE+POSIX LLM wrappers already converged"
    fi
fi

# ------------------------------------------------------------------------------
# 3. Race-car kernel module blacklist & BBR/fq autoload
# ------------------------------------------------------------------------------
WANT_MODLOAD="# DREW-V Labs // BlaiseBox-Jupiter2:A100 Network Modules
tcp_bbr
sch_fq"

if ! printf '%s\n' "$WANT_MODLOAD" | cmp -s - "$MODULES_LOAD_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_MODLOAD" | brak_atomic_write "$MODULES_LOAD_FILE" 0644
    modprobe tcp_bbr 2>/dev/null || true
    modprobe sch_fq 2>/dev/null || true
    log_ok "Configured boot-time tcp_bbr & sch_fq autoload (${MODULES_LOAD_FILE})"
else
    modprobe tcp_bbr 2>/dev/null || true
    modprobe sch_fq 2>/dev/null || true
    log_skip "Boot-time tcp_bbr & sch_fq autoload already converged"
fi

WANT_BLACKLIST="# DREW-V Labs // BlaiseBox-Jupiter2:A100 Race-Car Module Blacklist
# Trims unused PowerVR IMG GPU, ES8326 audio codec, RTL8852BE Wi-Fi 6, Bluetooth, and unused filesystem modules.
# Preserves SpacemiT K3 A100/TCM, dwmac-spacemit-ethqos, r8127 10GbE SFP+, fusb301, tcp_bbr, sch_fq.
blacklist pvrsrvkm
install pvrsrvkm /bin/false
blacklist snd_soc_es8326
blacklist rtw89_8852be
blacklist rtw89_8852b
blacklist rtw89_8852b_common
blacklist rtw89_pci
blacklist rtw89_core
blacklist mac80211
blacklist cfg80211
blacklist bluetooth
blacklist btusb
blacklist btrtl
blacklist rfcomm
blacklist xfs
blacklist btrfs
blacklist dm_mod"

_BL_CHANGED="false"
if ! printf '%s\n' "$WANT_BLACKLIST" | cmp -s - "$MODPROBE_BLACKLIST" 2>/dev/null; then
    printf '%s\n' "$WANT_BLACKLIST" | brak_atomic_write "$MODPROBE_BLACKLIST" 0644
    _BL_CHANGED="true"
fi
for _kmod in pvrsrvkm rtw89_8852be rtw89_8852b rtw89_8852b_common rtw89_pci rtw89_core mac80211 cfg80211 bluetooth btusb btrtl rfcomm xfs btrfs dm_mod; do
    if [[ -d "/sys/module/${_kmod}" ]]; then
        _kref="$(cat "/sys/module/${_kmod}/refcnt" 2>/dev/null || echo 1)"
        if [[ "$_kref" == "0" ]]; then
            rmmod "$_kmod" 2>/dev/null && _BL_CHANGED="true" || true
        fi
    fi
done
if [[ "$_BL_CHANGED" == "true" ]]; then
    log_ok "Converged race-car kernel module blacklist (${MODPROBE_BLACKLIST})"
else
    log_skip "Race-car kernel module blacklist already converged"
fi

# ------------------------------------------------------------------------------
# 4. Kernel VM, multi-UID TCM /dev/shm guard & 8 MiB BBR+fq TCP sysctls
# ------------------------------------------------------------------------------
WANT_SYSCTL="# DREW-V Labs // BlaiseBox-Jupiter2:A100 Kernel VM, Multi-UID TCM & Network Tuning
# Target: Milk-V Jupiter 2 (SpacemiT K3, 8x X100 @ 2.15GHz + 8x A100 @ 1.80GHz, 3 MiB TCM, 4Kn UFS)
# CRITICAL: Ubuntu 26.04 defaults fs.protected_regular=2, blocking cross-UID O_CREAT on
# /dev/shm/tcm_sync_standalone (0600) and silently degrading A100 inference by up to 2.9x!
fs.protected_regular = 0

# Byte-bounded 4Kn UFS writeback & release unused static hugetlbfs pages (A100 uses THP/POSIX)
vm.nr_hugepages = 0
vm.dirty_background_bytes = 33554432
vm.dirty_bytes = 134217728
vm.dirty_writeback_centisecs = 100
vm.dirty_expire_centisecs = 500
vm.vfs_cache_pressure = 50
vm.min_free_kbytes = 131072
vm.swappiness = 1

# 8 MiB BBR + fq 1GbE/10GbE TCP buffers with Cluster-0 RFS isolation
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
net.core.rps_sock_flow_entries = 32768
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
net.ipv4.tcp_slow_start_after_idle = 0"

_SYSCTL_DRIFT="false"
if ! printf '%s\n' "$WANT_SYSCTL" | cmp -s - "$SYSCTL_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_SYSCTL" | brak_atomic_write "$SYSCTL_FILE" 0644
    _SYSCTL_DRIFT="true"
elif [[ "$(sysctl -n fs.protected_regular 2>/dev/null || true)" != "0" \
    || "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || true)" != "bbr" \
    || "$(sysctl -n net.core.default_qdisc 2>/dev/null || true)" != "fq" \
    || "$(sysctl -n net.core.rmem_max 2>/dev/null || true)" != "8388608" ]]; then
    _SYSCTL_DRIFT="true"
fi
if [[ "$_SYSCTL_DRIFT" == "true" ]]; then
    sysctl -e -p "$SYSCTL_FILE" >/dev/null 2>&1 || sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1 || true
    log_ok "Applied BlaiseBox-Jupiter2:A100 VM, multi-UID TCM & BBR+fq sysctls (${SYSCTL_FILE})"
else
    log_skip "BlaiseBox-Jupiter2:A100 VM, multi-UID TCM & BBR+fq sysctls already converged (${SYSCTL_FILE})"
fi

# ------------------------------------------------------------------------------
# 5. 4Kn UFS queue udev rule (read_ahead_kb=512 LAST for Linux 6.18+) +
#    ext4 noatime,nodiratime,commit=60 + 64M journald cap
# ------------------------------------------------------------------------------
WANT_UFS_UDEV='# DREW-V Labs // BlaiseBox-Jupiter2:A100 4Kn UFS Queue Tuning
# Proven on SpacemiT K3 HS-GEAR3 2-lane 4Kn UFS: none beats mq-deadline by +13.4% 4K randread
# (72K IOPS) & +14.2% randwrite (45K IOPS) with 1,092 MB/s cold GGUF model load.
# CRITICAL on Linux 6.18+: add_random triggers queue_limits_commit_update and resets read_ahead_kb
# to optimal_io_size/512 (1024 KiB); read_ahead_kb MUST appear strictly AFTER add_random!
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="none", ATTR{queue/rq_affinity}="2", ATTR{queue/add_random}="0", ATTR{queue/read_ahead_kb}="512"'

UFS_NEEDS_APPLY="false"
if ! printf '%s\n' "$WANT_UFS_UDEV" | cmp -s - "$UFS_UDEV_FILE" 2>/dev/null; then
    printf '%s\n' "$WANT_UFS_UDEV" | brak_atomic_write "$UFS_UDEV_FILE" 0644
    udevadm control --reload-rules 2>/dev/null || true
    UFS_NEEDS_APPLY="true"
else
    for _sd in /sys/block/sd[a-z]; do
        [[ -d "${_sd}/queue" && "$(cat "${_sd}/queue/rotational" 2>/dev/null || echo 1)" == "0" ]] || continue
        _cur_sched="$(cat "${_sd}/queue/scheduler" 2>/dev/null || true)"
        _cur_ra="$(cat "${_sd}/queue/read_ahead_kb" 2>/dev/null || true)"
        _cur_rqa="$(cat "${_sd}/queue/rq_affinity" 2>/dev/null || true)"
        if [[ "$_cur_sched" != *"[none]"* || "$_cur_ra" != "512" || "$_cur_rqa" != "2" ]]; then
            UFS_NEEDS_APPLY="true"
            break
        fi
    done
fi

if [[ "$UFS_NEEDS_APPLY" == "true" ]]; then
    for _sd in /sys/block/sd[a-z]; do
        [[ -d "${_sd}/queue" && "$(cat "${_sd}/queue/rotational" 2>/dev/null || echo 1)" == "0" ]] || continue
        [[ -w "${_sd}/queue/scheduler" ]] && echo none > "${_sd}/queue/scheduler" 2>/dev/null || true
        [[ -w "${_sd}/queue/rq_affinity" ]] && echo 2 > "${_sd}/queue/rq_affinity" 2>/dev/null || true
        [[ -w "${_sd}/queue/add_random" ]] && echo 0 > "${_sd}/queue/add_random" 2>/dev/null || true
        [[ -w "${_sd}/queue/read_ahead_kb" ]] && echo 512 > "${_sd}/queue/read_ahead_kb" 2>/dev/null || true
    done
    log_ok "Applied 4Kn UFS queue udev rule & live sysfs (${UFS_UDEV_FILE}, sched=none, ra=512 KiB)"
else
    log_skip "4Kn UFS queue udev rule & live sysfs already converged (${UFS_UDEV_FILE})"
fi

WANT_JOURNALD="[Journal]
Storage=persistent
SystemMaxUse=64M
SystemKeepFree=512M
RuntimeMaxUse=32M
SyncIntervalSec=30s"

if ! printf '%s\n' "$WANT_JOURNALD" | cmp -s - "$JOURNALD_DROPIN" 2>/dev/null; then
    printf '%s\n' "$WANT_JOURNALD" | brak_atomic_write "$JOURNALD_DROPIN" 0644
    systemctl restart systemd-journald.service 2>/dev/null || true
    journalctl --vacuum-size=64M >/dev/null 2>&1 || true
    log_ok "Tightened UFS-friendly journald cap to 64M (${JOURNALD_DROPIN})"
else
    log_skip "UFS-friendly journald 64M cap already converged"
fi

_root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
_root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
_root_opts="$(findmnt -no OPTIONS / 2>/dev/null || true)"
if [[ "$_root_fstype" == "ext4" ]]; then
    if [[ ",${_root_opts}," != *",noatime,"* || ",${_root_opts}," != *",commit=60,"* ]]; then
        mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
        log_ok "Remounted root (${_root_src}) with noatime,nodiratime,commit=60"
    else
        log_skip "Root mount (${_root_src}) already aligned (noatime,nodiratime,commit=60)"
    fi
fi

# ------------------------------------------------------------------------------
# 6. Race-car GRUB cmdline drop-in (strips Plymouth stall, sets THP=always)
# ------------------------------------------------------------------------------
WANT_GRUB='# DREW-V Labs // BlaiseBox-Jupiter2:A100 Race-Car Kernel Command Line
# Strips Plymouth splash/fbcon boot stalls; preserves serial console & fast unaligned access;
# sets transparent_hugepage=always (+ defrag=never in tune unit) for ONNX A100 peak throughput
# while LLM wrappers opt out cleanly per-process via PR_SET_THP_DISABLE=1.
GRUB_TIMEOUT=1
GRUB_CMDLINE_LINUX_DEFAULT="console=ttyS0,115200n8 transparent_hugepage=always"
GRUB_CMDLINE_LINUX=""'

if [[ -d /etc/default/grub.d ]]; then
    if ! printf '%s\n' "$WANT_GRUB" | cmp -s - "$GRUB_DROPIN" 2>/dev/null; then
        printf '%s\n' "$WANT_GRUB" | brak_atomic_write "$GRUB_DROPIN" 0644
        if command -v update-grub >/dev/null 2>&1; then
            update-grub >/dev/null 2>&1 || true
        fi
        log_ok "Converged race-car GRUB cmdline & regenerated grub.cfg (${GRUB_DROPIN})"
    else
        log_skip "Race-car GRUB cmdline already converged (${GRUB_DROPIN})"
    fi
fi

# ------------------------------------------------------------------------------
# 7. Race-car package, non-K3 firmware, doc/locale & idle unit/timer trim
#    (Preserves K3 boot/firmware/TCM, Realtek 10GbE, SSH, networkd, chrony, perf)
# ------------------------------------------------------------------------------
WANT_DPKG_NODOC="# DREW-V Labs // BlaiseBox-Jupiter2:A100 Race-Car dpkg Filter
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
    # Non-K3 vendor firmware packs (~700 MB)
    linux-firmware
    linux-firmware-amd-graphics linux-firmware-amd-misc
    linux-firmware-broadcom-wireless
    linux-firmware-intel-graphics linux-firmware-intel-misc linux-firmware-intel-wireless
    linux-firmware-marvell-prestera linux-firmware-marvell-wireless
    linux-firmware-mediatek linux-firmware-mellanox-spectrum linux-firmware-misc
    linux-firmware-netronome linux-firmware-nvidia-graphics linux-firmware-qlogic
    linux-firmware-qualcomm-graphics linux-firmware-qualcomm-misc linux-firmware-qualcomm-wireless
    firmware-sof-signed
    # Obsolete/broken PPA AI packages superseded by /opt/spacemit-a100
    llama.cpp-tools-spacemit python3-spacemit-ort spacemit-onnxruntime
    # Headless GPU/desktop/cloud/editor bloat
    img-gpu-powervr spacemit-hardware-support
    python3-botocore python3-boto3 python3-s3transfer
    python-babel-localedata python3-babel iso-codes
    glycin-loaders glycin-thumbnailers
    vim vim-runtime
    plymouth plymouth-theme-ubuntu-text
    apparmor networkd-dispatcher cron
    console-setup console-setup-linux keyboard-configuration xkb-data
    man-db groff-base unattended-upgrades
    xfsprogs btrfs-progs nvme-cli
    # Compile/bench-only toolchains
    fio librados2 librbd1 iperf3 strace
    cmake cmake-data make
    g++ gcc g++-15 gcc-15 cpp-15
    g++-15-riscv64-linux-gnu gcc-15-riscv64-linux-gnu cpp-15-riscv64-linux-gnu
    g++-riscv64-linux-gnu gcc-riscv64-linux-gnu cpp-riscv64-linux-gnu
    libstdc++-15-dev libgcc-15-dev libc6-dev linux-libc-dev
    libasan8 libtsan2 liblsan0 libubsan1 binutils-riscv64-linux-gnu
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
            linux-firmware-spacemit linux-firmware-realtek \
            opensbi-spacemit u-boot-spl-spacemit esos-spacemit spacemit-ec-firmware \
            spacemit-tcm spacemit-udev-rules \
            grub-efi-riscv64 grub-efi-riscv64-unsigned grub2-common \
            openssh-server netplan.io systemd-resolved chrony \
            ethtool pciutils iproute2 git curl python3 zstd rsync gdisk \
            cloud-guest-utils libgomp1 libatomic1 linux-perf; do
            if [[ "$(dpkg-query -W -f='${Status}' "$_pin" 2>/dev/null || true)" == "install ok installed" ]]; then
                _to_pin+=("$_pin")
            fi
        done
        (( ${#_to_pin[@]} > 0 )) && apt-mark manual "${_to_pin[@]}" >/dev/null 2>&1 || true
    fi
    log_brak "Purging ${#_TO_PURGE[@]} non-AI/non-K3 race-car bloat packages (+ autoremove)..."
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 purge -y --auto-remove "${_TO_PURGE[@]}" >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -o DPkg::Lock::Timeout=120 autoremove --purge -y >/dev/null 2>&1 || true
    mapfile -t _RC_PKGS < <(dpkg-query -W -f='${Status}\t${Package}\n' 2>/dev/null | awk -F'\t' '$1=="deinstall ok config-files" {print $2}')
    if (( ${#_RC_PKGS[@]} > 0 )); then
        dpkg --purge "${_RC_PKGS[@]}" >/dev/null 2>&1 || true
    fi
    apt-get clean >/dev/null 2>&1 || true
    log_ok "Purged ${#_TO_PURGE[@]} bloat packages and cleaned APT cache"
else
    log_skip "Race-car package set already trimmed (0 bloat packages installed)"
fi

_TRIMMED_FS="false"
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
if [[ -e /var/cache/man || -e /root/.debug ]]; then
    rm -rf /var/cache/man /root/.debug
    _TRIMMED_FS="true"
fi
if [[ -d /var/cache/apt/archives ]] && compgen -G "/var/cache/apt/archives/*.deb" >/dev/null 2>&1; then
    rm -f /var/cache/apt/archives/*.deb 2>/dev/null || true
    _TRIMMED_FS="true"
fi
if [[ "$_TRIMMED_FS" == "true" ]]; then
    log_ok "Trimmed docs, manpages, non-EN locales & APT cache"
else
    log_skip "Race-car docs/locales/cache artifacts already trimmed"
fi

_STRIP_UNITS=(
    spacemit-gmac-led.service
    apparmor.service
    cron.service
    console-setup.service
    keyboard-setup.service
    setvtrgb.service
    blk-availability.service
    lvm2-monitor.service
    lvm2-lvmpolld.socket
    dm-event.socket
    systemd-pstore.service
    uuidd.socket
    networkd-dispatcher.service
    getty@tty1.service
    dpkg-db-backup.timer
    fstrim.timer
    logrotate.timer
    e2scrub_all.timer
    xfs_scrub_all.timer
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
    log_ok "Disabled & masked non-AI services, sockets, and timers (incl. 4.1s spacemit-gmac-led stall)"
else
    log_skip "Non-AI services, sockets, and timers already masked"
fi

# ------------------------------------------------------------------------------
# 8. Boot-persistent Quad-Cluster IRQ isolation, THP=always+defrag=never,
#    safe 2x2 end0 mq+fq+BBR+rx-usecs=16+EEE=off, 4Kn UFS power/control=on &
#    TCM lock reaper. Ordered strictly AFTER RVDK K3 tune services!
# ------------------------------------------------------------------------------
read -r -d '' WANT_TUNE_SH <<'EOF' || true
#!/usr/bin/env bash
# DREW-V Labs // BlaiseBox-Jupiter2:A100 Boot-Persistent Quad-Cluster IRQ, THP, UFS & 1GbE Tune
set -euo pipefail

export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# 1. Lock all 16 harts (policy0: 8x X100 @ 2.15 GHz, policy8: 8x A100 @ 1.80 GHz) to performance
for gov in /sys/devices/system/cpu/cpufreq/policy*/scaling_governor; do
    [[ -w "$gov" ]] && echo performance > "$gov" 2>/dev/null || true
done

# 2. Dual-Optimum THP policy: kernel-wide always + defrag=never (+2.5%..+5.7% ONNX CV/ViT),
#    while LLM launchers opt out per-process via PR_SET_THP_DISABLE=1 + SPACEMIT_MEM_BACKEND=POSIX
[[ -w /sys/kernel/mm/transparent_hugepage/enabled ]] && echo always > /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
[[ -w /sys/kernel/mm/transparent_hugepage/defrag  ]] && echo never  > /sys/kernel/mm/transparent_hugepage/defrag  2>/dev/null || true

# 3. 4Kn UFS runtime PM disable (eliminates wake jitter) + queue tuning (read_ahead_kb LAST!)
for ufs_pwr in /sys/devices/platform/soc/*.ufshc/power/control; do
    [[ -w "$ufs_pwr" ]] && echo on > "$ufs_pwr" 2>/dev/null || true
done
root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"
if [[ "$root_fstype" == "ext4" ]]; then
    mount -o remount,noatime,nodiratime,commit=60 / 2>/dev/null || true
fi
for sd in /sys/block/sd[a-z]; do
    [[ -d "${sd}/queue" && "$(cat "${sd}/queue/rotational" 2>/dev/null || echo 1)" == "0" ]] || continue
    [[ -w "${sd}/queue/scheduler" ]] && echo none > "${sd}/queue/scheduler" 2>/dev/null || true
    [[ -w "${sd}/queue/rq_affinity" ]] && echo 2 > "${sd}/queue/rq_affinity" 2>/dev/null || true
    [[ -w "${sd}/queue/add_random" ]] && echo 0 > "${sd}/queue/add_random" 2>/dev/null || true
    [[ -w "${sd}/queue/read_ahead_kb" ]] && echo 512 > "${sd}/queue/read_ahead_kb" 2>/dev/null || true
done

# 4. Enforce multi-UID TCM /dev/shm & BBR+fq sysctls + reap any stale TCM locks
modprobe tcp_bbr 2>/dev/null || true
modprobe sch_fq 2>/dev/null || true
[[ -f /etc/sysctl.d/96-blaisebox-jupiter2-a100.conf ]] && sysctl -e -p /etc/sysctl.d/96-blaisebox-jupiter2-a100.conf >/dev/null 2>&1 || true
[[ -x /usr/local/bin/blaisebox-tcm-reaper ]] && /usr/local/bin/blaisebox-tcm-reaper >/dev/null 2>&1 || true

# 5. Quad-Cluster SpacemiT K3 APLIC-MSI IRQ Isolation:
#    Cluster 0 (X100 0-3): CPU 1 = end0 IRQ | CPU 3 = ufshcd IRQ | CPUs 0,2 = end0 RPS (0x0005)
#    Cluster 1 (X100 4-7): 0 NIC/UFS IRQs — dedicated host frame preprocess & X100 offload
#    Cluster 2 (A100 8-11): 0 NIC/UFS IRQs — TCM blocks 0-3 (1.5 MiB) Vision/ViT compute
#    Cluster 3 (A100 12-15): 0 NIC/UFS IRQs — TCM blocks 4-7 (1.5 MiB) LLM / Vision compute
while IFS= read -r ufs_irq; do
    [[ -n "$ufs_irq" && -w "/proc/irq/${ufs_irq}/smp_affinity_list" ]] || continue
    echo 3 > "/proc/irq/${ufs_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk '$0 ~ /ufshcd/ {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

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
    echo 1 > "/proc/irq/${nic_irq}/smp_affinity_list" 2>/dev/null || true
done < <(awk -v nic="$NIC" '$NF == nic {gsub(/:/,"",$1); print $1}' /proc/interrupts 2>/dev/null || true)

# 6. Safe 2x2-channel dwmac-spacemit-ethqos tuning (NEVER raise channels to 4x4 or set GRO=off —
#    stmmac 4x4 resets tx-usecs=5000 & collapses BIDIR TX -98%; GRO=off under 4x4 wedges TX ring!)
if command -v ethtool >/dev/null 2>&1; then
    ethtool --set-eee "$NIC" eee off 2>/dev/null || true
    ethtool -C "$NIC" rx-usecs 16 2>/dev/null || true
fi
if command -v tc >/dev/null 2>&1; then
    tc qdisc replace dev "$NIC" root handle 1: mq 2>/dev/null || true
    _tx_cnt="$(find "/sys/class/net/${NIC}/queues" -maxdepth 1 -type d -name 'tx-*' 2>/dev/null | wc -l | tr -d ' ')"
    for _q in $(seq 1 "${_tx_cnt:-2}"); do
        tc qdisc replace dev "$NIC" parent "1:${_q}" fq 2>/dev/null || true
    done
fi
for rps in /sys/class/net/"$NIC"/queues/rx-*/rps_cpus; do
    [[ -w "$rps" ]] && echo 0005 > "$rps" 2>/dev/null || true
done
for rfc in /sys/class/net/"$NIC"/queues/rx-*/rps_flow_cnt; do
    [[ -w "$rfc" ]] && echo 16384 > "$rfc" 2>/dev/null || true
done
EOF

WANT_TUNE_UNIT='[Unit]
Description=DREW-V Labs BlaiseBox-Jupiter2:A100 Quad-Cluster IRQ, THP, 4Kn UFS & 1GbE Tuning
After=network-online.target multi-user.target spacemit-k3-irq-affinity.service rvdk-jupiter2-net-tune.service rvdk-thp-tune.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/blaisebox-jupiter2-a100-tune.sh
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

# Live runtime drift detection (e.g. Pass-2 rvdk deeptune resetting THP=madvise or RPS=000e)
_TUNE_DRIFT="false"
if [[ "$(cat /sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true)" != *"[always]"* \
    || "$(cat /sys/kernel/mm/transparent_hugepage/defrag 2>/dev/null || true)" != *"[never]"* ]]; then
    _TUNE_DRIFT="true"
fi
if [[ -r /sys/devices/platform/soc/c0e00000.ufshc/power/control \
    && "$(cat /sys/devices/platform/soc/c0e00000.ufshc/power/control 2>/dev/null || true)" != "on" ]]; then
    _TUNE_DRIFT="true"
fi
if [[ -r /sys/class/net/end0/queues/rx-0/rps_cpus \
    && "$(cat /sys/class/net/end0/queues/rx-0/rps_cpus 2>/dev/null || true)" != "0005" ]]; then
    _TUNE_DRIFT="true"
fi
if command -v tc >/dev/null 2>&1 && [[ -d /sys/class/net/end0 ]]; then
    if ! grep -q 'qdisc fq ' <<< "$(tc qdisc show dev end0 2>/dev/null || true)"; then
        _TUNE_DRIFT="true"
    fi
fi

if [[ "$TUNE_DIRTY" == "true" || "$_TUNE_DRIFT" == "true" ]] || ! systemctl is-enabled --quiet blaisebox-jupiter2-a100-tune.service 2>/dev/null; then
    systemctl daemon-reload
    systemctl enable blaisebox-jupiter2-a100-tune.service >/dev/null 2>&1 || true
    bash "$TUNE_SCRIPT"
    log_ok "Converged boot-persistent Quad-Cluster IRQ, THP, 4Kn UFS & end0 tune unit (blaisebox-jupiter2-a100-tune.service)"
else
    log_skip "Boot-persistent Quad-Cluster IRQ, THP, 4Kn UFS & end0 tune unit already converged"
fi

log_ok "BlaiseBox-Jupiter2:A100 Edition DeepTune converged."
