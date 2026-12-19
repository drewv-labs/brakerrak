#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Edition DeepTune: BrakerBox-Titan:BlackVault
# Path: brakerrak/src/deeptune/brakerbox-titan-blackvault.sh
#
# Usage:
#   bash src/deeptune/brakerbox-titan-blackvault.sh check [--pre-forge]
#   sudo bash src/deeptune/brakerbox-titan-blackvault.sh apply
#   bash src/deeptune/brakerbox-titan-blackvault.sh status
#
# Preconditions (fail-fast):
#   • Milk-V Titan (UltraRISC UR-DP1000, 8 harts, >= 28 GiB RAM)
#   • External or PCIe-attached multi-disk RAID storage extension present
#     (mounted Btrfs RAID array, active mdraid, or >= 2 non-OS SATA/USB disks
#      for RAID 10 provisioning) — fails fast highlighting missing RAID criteria!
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
    brak_log_init "BRAKERRAK:TITAN-BLACKVAULT"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:TITAN-BLACKVAULT]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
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
  brakerbox-titan-blackvault.sh check [--pre-forge]
  sudo brakerbox-titan-blackvault.sh apply
  brakerbox-titan-blackvault.sh status
EOF
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (expected: check | apply | status)"
            ;;
    esac
done

_count_raid_candidate_disks() {
    local root_src="" os_pk="" count=0 d
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    if [[ -n "$root_src" && -b "$root_src" ]]; then
        os_pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
    fi
    for d in /dev/sd[a-z]; do
        [[ -b "$d" ]] || continue
        [[ -n "$os_pk" && "$d" == "/dev/${os_pk}" ]] && continue
        count=$(( count + 1 ))
    done
    printf '%d\n' "$count"
}

_has_mounted_btrfs_raid() {
    if ! command -v btrfs >/dev/null 2>&1; then
        return 1
    fi
    local mnt
    while IFS= read -r mnt; do
        [[ -n "$mnt" && "$mnt" != "/mnt/nfs_vault" ]] || continue
        if grep -qiE 'RAID(1|10|5|6)' < <(btrfs filesystem df "$mnt" 2>/dev/null || true); then
            return 0
        fi
    done < <(findmnt -rn -t btrfs -o TARGET 2>/dev/null || true)
    return 1
}

_check_preconditions() {
    local -a missing=()

    local dt_model=""
    [[ -r /proc/device-tree/model ]] && dt_model="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || true)"
    if [[ -n "$dt_model" ]] && ! grep -qiE 'titan|dp1000|ultrarisc' <<< "$dt_model"; then
        missing+=("Board mismatch: detected '${dt_model}' (BrakerBox-Titan:BlackVault requires Milk-V Titan UR-DP1000)")
    fi

    local raid_disks
    raid_disks="$(_count_raid_candidate_disks)"
    if [[ "$PRE_FORGE" == "true" ]]; then
        if ! _has_mounted_btrfs_raid && (( raid_disks < 2 )); then
            missing+=("RAID storage extension missing: detected ${raid_disks} non-OS SATA/USB disk(s) and no mounted Btrfs RAID array. BlackVault requires a multi-bay SATA/USB RAID extension (>= 2 disks) — use '--tune dualdrive' or '--tune blackdrive' for NVMe-only Titan.")
        fi
    else
        if ! _has_mounted_btrfs_raid; then
            missing+=("No mounted multi-disk Btrfs RAID array detected (non-OS SATA/USB disks=${raid_disks}). Provision RAID storage via 'sudo brakerrak forge --role brakerbox --with-raid' first, or use '--tune dualdrive' / '--tune blackdrive' for NVMe-only Titan.")
        fi
    fi

    if (( ${#missing[@]} > 0 )); then
        printf "\033[1;31m[BRAKERRAK:EDITION-CHECK:FAILED]\033[0m Missing criteria for BrakerBox-Titan:BlackVault:\n" >&2
        local m
        for m in "${missing[@]}"; do
            printf "  • %s\n" "$m" >&2
        done
        return 1
    fi
    log_ok "All BrakerBox-Titan:BlackVault preconditions satisfied (raid_disks=${raid_disks})"
    return 0
}

if [[ "$ACTION" == "check" ]]; then
    _check_preconditions
    exit $?
fi

if [[ "$ACTION" == "status" ]]; then
    log_brak "Edition DeepTune Status: BrakerBox-Titan:BlackVault"
    printf "  • SATA/USB Disks    : %s\n" "$(_count_raid_candidate_disks)"
    printf "  • Btrfs RAID Active : %s\n" "$(_has_mounted_btrfs_raid && echo yes || echo no)"
    exit 0
fi

if [[ "$ACTION" != "apply" ]]; then
    log_fatal "Unknown action '${ACTION}' (expected: check | apply | status)"
fi

if [[ $EUID -ne 0 ]]; then
    log_fatal "Root privileges required for 'brakerbox-titan-blackvault.sh apply'."
fi

_check_preconditions

# Apply HDD RAID queue tuning (mq-deadline + 1024 KiB sequential read-ahead)
HDD_UDEV="/etc/udev/rules.d/61-brakerbox-titan-blackvault-raid.rules"
WANT_HDD_UDEV='# DREW-V Labs // BrakerBox-Titan:BlackVault Multi-Bay RAID HDD Queue Tuning
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="mq-deadline", ATTR{queue/read_ahead_kb}="1024", ATTR{queue/add_random}="0"'
if ! printf '%s\n' "$WANT_HDD_UDEV" | cmp -s - "$HDD_UDEV" 2>/dev/null; then
    printf '%s\n' "$WANT_HDD_UDEV" | brak_atomic_write "$HDD_UDEV" 0644
    udevadm control --reload-rules 2>/dev/null || true
    log_ok "Applied BlackVault HDD RAID queue udev rule (${HDD_UDEV})"
else
    log_skip "BlackVault HDD RAID queue udev rule already converged (${HDD_UDEV})"
fi

log_ok "BrakerBox-Titan:BlackVault Edition DeepTune converged."
