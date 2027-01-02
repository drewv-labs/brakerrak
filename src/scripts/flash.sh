#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Appliance Image Flasher (RVDK Wrapper)
# Path: brakerrak/src/scripts/flash.sh
# Dispatched by: brakerrak flash <subcommand|build> [medium] [disk] [options]
#
# Thin appliance wrapper around `rvdk flash` (zero duplicated flashing logic):
#   • Points RVDK_BOARDS_DIR at brakerrak/src/images/*/*/media.json
#   • Points RVDK_MIRROR_URL at BrakerRak GitHub Releases (brakerrak-v1)
#   • Isolates download cache in RVDK_CACHE_DIR (/var/cache/brakerrak or user cache)
#   • Supports --from-staging [<dir>] (default ~/brakerrak-releases) for local
#     pre-release testing with automatic sidecar .sha256 verification
#   • Inherits all RVDK safety interlocks (macOS DiskArbitration retry, 512e
#     sector guard, backup GPT fixup, fail-closed SHA-256, offline --ssh-key)
# ==============================================================================

set -Eeuo pipefail

_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    _SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
_REPO_ROOT=""
[[ -n "$_SCRIPT_DIR" ]] && _REPO_ROOT="$(cd "${_SCRIPT_DIR}/../.." && pwd)"

if [[ -n "$_SCRIPT_DIR" && -f "${_SCRIPT_DIR}/lib-common.sh" ]]; then
    # shellcheck disable=SC1091
    source "${_SCRIPT_DIR}/lib-common.sh"
    brak_log_init "BRAKERRAK:FLASH"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:FLASH]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_resolve_user() {
        REAL_USER="${SUDO_USER:-$(id -un 2>/dev/null || echo root)}"
        REAL_HOME="${HOME:-/root}"
        export REAL_USER REAL_HOME
    }
fi

brak_resolve_user

ENGINE_ROOT="${BRAKERRAK_ENGINE_DIR:-${_REPO_ROOT:-/usr/local/share/brakerrak/engine}}"
IMAGES_DIR="${BRAKERRAK_IMAGES_DIR:-${ENGINE_ROOT}/src/images}"
MIRROR_URL="${BRAKERRAK_IMAGE_MIRROR_URL:-https://github.com/drewv-labs/brakerrak/releases/download/brakerrak-v1}"
DEFAULT_STAGING_DIR="${BRAKERRAK_STAGING_DIR:-${REAL_HOME}/brakerrak-releases}"

_resolve_cache_dir() {
    if [[ -n "${BRAKERRAK_CACHE_DIR:-}" ]]; then
        printf '%s\n' "$BRAKERRAK_CACHE_DIR"
        return 0
    fi
    if [[ -n "${RVDK_CACHE_DIR:-}" ]]; then
        printf '%s\n' "$RVDK_CACHE_DIR"
        return 0
    fi
    if [[ "${EUID:-$(id -u)}" -eq 0 ]] || [[ -d /var/cache/brakerrak && -w /var/cache/brakerrak ]]; then
        printf '/var/cache/brakerrak\n'
    elif [[ "$(uname -s)" == "Darwin" ]]; then
        printf '%s/Library/Caches/brakerrak\n' "$REAL_HOME"
    else
        printf '%s/brakerrak\n' "${XDG_CACHE_HOME:-${REAL_HOME}/.cache}"
    fi
}

_resolve_rvdk_bin() {
    local cand
    for cand in "${RVDK_BIN:-}" /usr/local/bin/rvdk /usr/bin/rvdk "${RVDK_ENGINE_DIR:-/usr/local/share/rvdk/engine}/bootstrap.sh"; do
        if [[ -n "$cand" && -x "$cand" ]]; then
            printf '%s\n' "$cand"
            return 0
        fi
    done
    command -v rvdk 2>/dev/null || true
}

_normalize_build_slug() {
    local raw="${1:-}"
    local lc=""
    lc="$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]')"
    case "$lc" in
        titan-bidrive|brakerbox-titan-bidrive|titan:bidrive|brakerbox-titan:bidrive|bidrive-titan|brakerbox/titan-bidrive)
            printf 'brakerbox/titan-bidrive\n'
            ;;
        titan-blackdrive|brakerbox-titan-blackdrive|titan:blackdrive|brakerbox-titan:blackdrive|blackdrive-titan|brakerbox/titan-blackdrive)
            printf 'brakerbox/titan-blackdrive\n'
            ;;
        p550-blackdrive|brakerbox-p550-blackdrive|p550:blackdrive|brakerbox-p550:blackdrive|blackdrive-p550|brakerbox/p550-blackdrive)
            printf 'brakerbox/p550-blackdrive\n'
            ;;
        p550-inferbase|brakerbox-p550-inferbase|p550:inferbase|brakerbox-p550:inferbase|inferbase-p550|brakerbox/p550-inferbase)
            printf 'brakerbox/p550-inferbase\n'
            ;;
        p550-blackvault|brakerbox-p550-blackvault|p550:blackvault|brakerbox-p550:blackvault|blackvault-p550|brakerbox/p550-blackvault)
            printf 'brakerbox/p550-blackvault\n'
            ;;
        p550-slonik18|brakerbox-p550-slonik18|p550:slonik18|brakerbox-p550:slonik18|slonik18-p550|brakerbox/p550-slonik18)
            printf 'brakerbox/p550-slonik18\n'
            ;;
        p550-slonik19|brakerbox-p550-slonik19|p550:slonik19|brakerbox-p550:slonik19|slonik19-p550|brakerbox/p550-slonik19|p550-slonik|brakerbox-p550-slonik|p550:slonik|brakerbox-p550:slonik|slonik-p550|brakerbox/p550-slonik)
            printf 'brakerbox/p550-slonik19\n'
            ;;
        p550-ganesha|brakerbox-p550-ganesha|p550:ganesha|brakerbox-p550:ganesha|ganesha-p550|brakerbox/p550-ganesha)
            printf 'brakerbox/p550-ganesha\n'
            ;;
        rv2-blackdrive|brakerbox-rv2-blackdrive|rv2:blackdrive|brakerbox-rv2:blackdrive|blackdrive-rv2|brakerbox/rv2-blackdrive)
            printf 'brakerbox/rv2-blackdrive\n'
            ;;
        rv2-slonik18|brakerbox-rv2-slonik18|rv2:slonik18|brakerbox-rv2:slonik18|slonik18-rv2|brakerbox/rv2-slonik18)
            printf 'brakerbox/rv2-slonik18\n'
            ;;
        rv2-slonik19|brakerbox-rv2-slonik19|rv2:slonik19|brakerbox-rv2:slonik19|slonik19-rv2|brakerbox/rv2-slonik19|rv2-slonik|brakerbox-rv2-slonik|rv2:slonik|brakerbox-rv2:slonik|slonik-rv2|brakerbox/rv2-slonik)
            printf 'brakerbox/rv2-slonik19\n'
            ;;
        rv2-ganesha|brakerbox-rv2-ganesha|rv2:ganesha|brakerbox-rv2:ganesha|ganesha-rv2|brakerbox/rv2-ganesha)
            printf 'brakerbox/rv2-ganesha\n'
            ;;
        vf2-slonik18|brakerbox-vf2-slonik18|vf2:slonik18|brakerbox-vf2:slonik18|slonik18-vf2|brakerbox/vf2-slonik18)
            printf 'brakerbox/vf2-slonik18\n'
            ;;
        vf2-slonik19|brakerbox-vf2-slonik19|vf2:slonik19|brakerbox-vf2:slonik19|slonik19-vf2|brakerbox/vf2-slonik19|vf2-slonik|brakerbox-vf2-slonik|vf2:slonik|brakerbox-vf2:slonik|slonik-vf2|brakerbox/vf2-slonik)
            printf 'brakerbox/vf2-slonik19\n'
            ;;
        vf2-ganesha|brakerbox-vf2-ganesha|vf2:ganesha|brakerbox-vf2:ganesha|ganesha-vf2|brakerbox/vf2-ganesha)
            printf 'brakerbox/vf2-ganesha\n'
            ;;
        vf2-hailo8|blaisebox-vf2-hailo8|vf2:hailo8|blaisebox-vf2:hailo8|hailo8-vf2|blaisebox/vf2-hailo8)
            printf 'blaisebox/vf2-hailo8\n'
            ;;
        vf2-hailo8l|blaisebox-vf2-hailo8l|vf2:hailo8l|blaisebox-vf2:hailo8l|hailo8l-vf2|blaisebox/vf2-hailo8l)
            printf 'blaisebox/vf2-hailo8l\n'
            ;;
        rv2-hailo8|blaisebox-rv2-hailo8|rv2:hailo8|blaisebox-rv2:hailo8|hailo8-rv2|blaisebox/rv2-hailo8)
            printf 'blaisebox/rv2-hailo8\n'
            ;;
        rv2-hailo8l|blaisebox-rv2-hailo8l|rv2:hailo8l|blaisebox-rv2:hailo8l|hailo8l-rv2|blaisebox/rv2-hailo8l)
            printf 'blaisebox/rv2-hailo8l\n'
            ;;
        p550-eswin20t|blaisebox-p550-eswin20t|p550:eswin20t|blaisebox-p550:eswin20t|eswin20t-p550|p550-native|blaisebox/p550-eswin20t)
            printf 'blaisebox/p550-eswin20t\n'
            ;;
        jupiter2-a100|blaisebox-jupiter2-a100|jupiter2:a100|blaisebox-jupiter2:a100|a100-jupiter2|jupiter2-native|blaisebox/jupiter2-a100)
            printf 'blaisebox/jupiter2-a100\n'
            ;;
        titan-blackhole|babbagebox-titan-blackhole|titan:blackhole|babbagebox-titan:blackhole|blackhole-titan|titan-p150a|babbagebox/titan-blackhole)
            printf 'babbagebox/titan-blackhole\n'
            ;;
        *)
            printf '%s\n' "$raw"
            ;;
    esac
}

usage() {
    cat <<'EOF'
Usage:
  brakerrak flash list
  brakerrak flash purge-cached-images [<build> | --target <build>] [--dry-run]
  brakerrak flash <build> <medium> <disk_number_or_path> [options]

Description:
  Flash BrakerRak golden appliance images (e.g. BrakerBox-Titan:BiDrive) to
  NVMe or bootable USB media by wrapping RVDK's verified host flasher engine.

BrakerRak Options:
      --from-staging [<dir>]   Flash staged local image from ~/brakerrak-releases
                               (or <dir>) with automatic .sha256 sidecar verification

RVDK Pass-Through Options:
  -i, --image <path>           Flash an explicit local image (.img/.zst/.xz/.gz/.bz2/.7z)
      --sha256 <hex64>         Expected SHA-256 digest for custom or remote image
      --ssh-key <path|auto>    Pre-seed OpenSSH pubkey offline into UID 1000 (braker)
      --ssh-user <name>        Target account for --ssh-key pre-seeding (default: auto/UID 1000)
      --allow-non-removable    Allow external fixed enclosures (macOS) or PCIe NVMe (Linux)
      --allow-remote-sha256    Trust same-origin .sha256 sidecar when unpinned
      --insecure-skip-sha256   Bypass mandatory SHA-256 verification (NOT recommended)
  -n, --dry-run                Run hardware safety interlocks & print flash plan only
      --force                  Override large-drive safety ceiling
  -y, --yes                    Skip interactive confirmation prompt
  -h, --help                   Show this help message

Examples:
  brakerrak flash list
  brakerrak flash titan-bidrive nvme /dev/disk4 --from-staging --ssh-key auto
  brakerrak flash titan-bidrive usb /dev/disk4 --image ~/brakerrak-releases/drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img.zst
  brakerrak flash titan-bidrive nvme /dev/nvme1n1 --allow-non-removable --dry-run
EOF
}

_list_catalog() {
    if ! command -v python3 >/dev/null 2>&1; then
        log_fatal "python3 is required to inspect BrakerRak image manifests."
    fi
    python3 - "$IMAGES_DIR" "$DEFAULT_STAGING_DIR" <<'PY'
import glob, json, os, sys

images_dir, staging_dir = sys.argv[1], sys.argv[2]
paths = sorted(glob.glob(os.path.join(images_dir, "*", "*", "media.json")))
print(f"BrakerRak Appliance Image Catalog ({images_dir}/*/*/media.json):")
print("  {:<28} {:<18} {:<8} {:<8} {:<12} {}".format(
    "BUILD", "TAG", "MEDIUM", "USER", "STATUS", "DESCRIPTION"
))
print("  " + "-" * 108)
if not paths:
    print("  (no appliance manifests found)")
    sys.exit(0)
for p in paths:
    with open(p, "r", encoding="utf-8") as fh:
        data = json.load(fh)
    board = data.get("board", "-")
    tag = data.get("tag", "-")
    user = data.get("default_user", "braker")
    media = data.get("media") or {}
    for m_name, spec in sorted(media.items()):
        img = spec.get("image", "")
        sha = (spec.get("sha256") or "").strip()
        parts = spec.get("parts") or []
        staged_path = os.path.join(staging_dir, img) if img else ""
        if sha or (parts and all(pt.get("sha256") for pt in parts if isinstance(pt, dict))):
            status = "pinned"
        elif staged_path and os.path.isfile(staged_path):
            status = "staged-local"
        else:
            status = "unreleased"
        desc = spec.get("description", "")
        print("  {:<28} {:<18} {:<8} {:<8} {:<12} {}".format(
            board, tag, m_name, user, status, desc
        ))
PY
}

_resolve_staging_image() {
    local build_id="$1"
    local medium="$2"
    local staging_dir="$3"
    local manifest_path="${IMAGES_DIR}/${build_id}/media.json"

    if [[ ! -f "$manifest_path" ]]; then
        log_fatal "No BrakerRak image manifest found for '${build_id}' under ${IMAGES_DIR}."
    fi

    local img_name=""
    img_name="$(python3 - "$manifest_path" "$medium" <<'PY'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    doc = json.load(fh)
m = (doc.get("media") or {}).get(sys.argv[2])
if not isinstance(m, dict):
    sys.exit(2)
print(m.get("image", ""))
PY
)" || log_fatal "Medium '${medium}' not defined in ${manifest_path}."

    [[ -n "$img_name" ]] || log_fatal "Manifest ${manifest_path} (${medium}) has no 'image' filename."

    local candidate="${staging_dir}/${img_name}"
    if [[ ! -f "$candidate" ]]; then
        # Support multi-part 7z fallback (<base>.img.7z.001) when image exceeded GitHub 2 GiB cap
        local base_img="${img_name%.zst}"
        if [[ -f "${staging_dir}/${base_img}.7z.001" ]]; then
            candidate="${staging_dir}/${base_img}.7z.001"
        else
            log_fatal "Staged image not found: ${candidate} (build it first with 'sudo brakerrak build-image')."
        fi
    fi

    local sha_hex=""
    if [[ -f "${candidate}.sha256" ]]; then
        sha_hex="$(awk 'NF>=1 {print tolower($1); exit}' "${candidate}.sha256" 2>/dev/null || true)"
        if [[ -n "$sha_hex" && ! "$sha_hex" =~ ^[0-9a-f]{64}$ ]]; then
            log_fatal "Malformed SHA-256 sidecar: ${candidate}.sha256"
        fi
    fi

    printf '%s|%s\n' "$candidate" "$sha_hex"
}

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi

case "$1" in
    -h|--help|help)
        usage
        exit 0
        ;;
    list|--list)
        _list_catalog
        exit 0
        ;;
esac

RVDK_CMD="$(_resolve_rvdk_bin)"
if [[ -z "$RVDK_CMD" || ! -x "$RVDK_CMD" ]]; then
    log_fatal "RVDK CLI not found; install RVDK first ('curl -fsSL https://rvdk.drewv-labs.dev/install-cli.sh | sudo bash') or set RVDK_BIN."
fi

CACHE_DIR="$(_resolve_cache_dir)"

if [[ "$1" == "purge-cached-images" ]]; then
    RVDK_BOARDS_DIR="$IMAGES_DIR" \
    RVDK_MIRROR_URL="$MIRROR_URL" \
    RVDK_CACHE_DIR="$CACHE_DIR" \
    exec "$RVDK_CMD" flash "$@"
fi

# Parse args to normalize build alias and handle --from-staging without clobbering RVDK flags
FROM_STAGING="false"
STAGING_DIR="$DEFAULT_STAGING_DIR"
HAS_EXPLICIT_IMAGE="false"
HAS_EXPLICIT_SHA="false"
POS_INDEX=0
BUILD_ARG=""
MEDIUM_ARG=""
FWD_ARGS=()

while [[ $# -gt 0 ]]; do
    case "$1" in
        -h|--help)
            usage
            exit 0
            ;;
        --from-staging)
            FROM_STAGING="true"
            if [[ -n "${2:-}" && "${2:-}" != -* && -d "${2/#\~/$REAL_HOME}" ]]; then
                STAGING_DIR="${2/#\~/$REAL_HOME}"
                shift 2
            else
                shift
            fi
            ;;
        --from-staging=*)
            FROM_STAGING="true"
            STAGING_DIR="${1#*=}"
            STAGING_DIR="${STAGING_DIR/#\~/$REAL_HOME}"
            [[ -n "$STAGING_DIR" ]] || log_fatal "Option '--from-staging=' requires a directory path."
            shift
            ;;
        -i|--image)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '$1' requires an argument."
            HAS_EXPLICIT_IMAGE="true"
            FWD_ARGS+=("$1" "$2")
            shift 2
            ;;
        --sha256)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '$1' requires an argument."
            HAS_EXPLICIT_SHA="true"
            FWD_ARGS+=("$1" "$2")
            shift 2
            ;;
        -d|--device|--root-label|--ssh-key|--ssh-user|-t|--tune|--hostname|--stage-dir)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '$1' requires an argument."
            FWD_ARGS+=("$1" "$2")
            shift 2
            ;;
        --*)
            FWD_ARGS+=("$1")
            shift
            ;;
        -*)
            FWD_ARGS+=("$1")
            shift
            ;;
        *)
            if (( POS_INDEX == 0 )); then
                BUILD_ARG="$(_normalize_build_slug "$1")"
                FWD_ARGS+=("$BUILD_ARG")
            elif (( POS_INDEX == 1 )); then
                MEDIUM_ARG="$1"
                FWD_ARGS+=("$MEDIUM_ARG")
            else
                FWD_ARGS+=("$1")
            fi
            POS_INDEX=$(( POS_INDEX + 1 ))
            shift
            ;;
    esac
done

if [[ "$FROM_STAGING" == "true" ]]; then
    if [[ "$HAS_EXPLICIT_IMAGE" == "true" ]]; then
        log_fatal "Cannot combine --from-staging with --image."
    fi
    [[ -n "$BUILD_ARG" && -n "$MEDIUM_ARG" ]] || log_fatal "--from-staging requires <build> <medium> positional arguments."
    _resolved="$(_resolve_staging_image "$BUILD_ARG" "$MEDIUM_ARG" "$STAGING_DIR")"
    _staged_img="${_resolved%%|*}"
    _staged_sha="${_resolved#*|}"
    log_brak "Resolved staged image: ${_staged_img}"
    FWD_ARGS+=("--image" "$_staged_img")
    if [[ "$HAS_EXPLICIT_SHA" != "true" && -n "$_staged_sha" ]]; then
        FWD_ARGS+=("--sha256" "$_staged_sha")
    fi
fi

RVDK_BOARDS_DIR="$IMAGES_DIR" \
RVDK_MIRROR_URL="$MIRROR_URL" \
RVDK_CACHE_DIR="$CACHE_DIR" \
exec "$RVDK_CMD" flash "${FWD_ARGS[@]}"
