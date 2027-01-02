#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Offline Appliance Image Capture, Sysprep & Audit Tool
# Path: brakerrak/src/tools/build-image.sh
#
# Builds a scrubbed, shrunk, hygiene-audited, zstd-compressed BrakerRak golden
# appliance image and stages it locally in ~/brakerrak-releases/ (never pushes
# or uploads to GitHub).
#
# Supported Modes (via `brakerrak build-image ...` or direct execution):
#   1. Capture from an UNMOUNTED OS block device (e.g. Titan booted from USB-A):
#        sudo brakerrak build-image --source-dev /dev/nvme1n1
#   2. Capture cleanly from the active live root filesystem (e.g. RV2 microSD):
#        sudo brakerrak build-image --live-root --work-dir /mnt/nfs_vault/img_work
#   3. Sysprep & shrink an existing raw .img file (copies first; source untouched):
#        sudo brakerrak build-image --source-img ./raw-os.img
#   4. Standalone read-only hygiene audit of a rootfs directory or .img file:
#        brakerrak build-image --audit-only /path/to/rootfs_or_img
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
    brak_log_init "BRAKERRAK:IMG"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:IMG]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_resolve_user() {
        REAL_USER="${SUDO_USER:-$(id -un 2>/dev/null || echo root)}"
        REAL_GRP="$(id -gn "$REAL_USER" 2>/dev/null || echo "$REAL_USER")"
        REAL_HOME="${HOME:-/root}"
        export REAL_USER REAL_GRP REAL_HOME
    }
fi

brak_resolve_user

usage() {
    cat <<'EOF'
Usage:
  sudo brakerrak build-image --source-dev <unmounted_dev> [options]
  sudo brakerrak build-image --live-root [options]
  sudo brakerrak build-image --source-img <raw_image.img> [options]
  brakerrak build-image --audit-only <rootfs_dir_or_img> [--extra-forbidden <regex>]
  brakerrak build-image --sysprep-dir <rootfs_dir> [options]

Description:
  Captures, syspreps (scrubs personal state, machine-id, SSH host keys, lab
  CIDRs, secrets, and replaces human users with a generic UID 1000 account),
  shrinks (supports both GPT and DOS/MBR partition tables), audits read-only,
  and compresses a BrakerRak golden appliance image staged locally in
  ~/brakerrak-releases/ (never uploads to GitHub).

Options:
      --source-dev <dev>          Unmounted source OS block device (compact sparse capture)
      --live-root                 Clean file-level capture from active rootfs (copies static boot
                                  sectors + fresh mkfs.ext4 + rsync -aHAXx; ideal for microSD SBCs)
      --source-img <path>         Source raw .img file (copied before mutation; original untouched)
      --sysprep-dir <dir>         Run sysprep + audit directly against a staged rootfs directory
      --audit-only <dir_or_img>   Run fail-closed read-only hygiene audit and exit
      --out-dir <dir>             Local release staging directory (default: ~/brakerrak-releases)
      --work-dir <dir>            Scratch working directory for raw .img assembly
                                  (default: auto tmpfs RAM disk when >=6 GiB RAM spare, else --out-dir)
      --image-name <file.img>     Output raw image filename
                                  (default: drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img)
      --user <name>               Default appliance POSIX user at UID/GID 1000 (default: braker)
      --password <pass>           Default password for --user (default: raktime!)
      --password-file <path>      Read default password from first line of file
      --hostname <name>           Default appliance hostname (default: brakerbox-titan)
      --headroom-mib <MiB>        Free ext4 headroom after resize2fs -M (default: 1536)
      --zstd-level <1..19>        zstd compression level (default: 19)
      --split-threshold-mib <MiB> Warn / split threshold for GitHub 2 GiB cap (default: 1950)
      --auto-split-7z             If .img.zst exceeds threshold, also build multi-part .img.7z.001..
      --extra-forbidden <regex>   Additional forbidden regex asserted absent during audit (repeatable)
      --keep-raw                  Retain trimmed uncompressed .img in --out-dir
  -n, --dry-run                   Validate inputs and safety interlocks without modifying files/disks
  -h, --help                      Show this help message and exit
EOF
}

SOURCE_DEV=""
LIVE_ROOT="false"
SOURCE_IMG=""
SYSPREP_DIR=""
AUDIT_ONLY=""
OUT_DIR="${BRAKERRAK_STAGING_DIR:-${REAL_HOME}/brakerrak-releases}"
WORK_DIR=""
IMAGE_NAME="drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img"
TARGET_USER="braker"
TARGET_PASS="raktime!"
PASSWORD_FILE=""
TARGET_HOSTNAME="brakerbox-titan"
HEADROOM_MIB="1536"
ZSTD_LEVEL="19"
SPLIT_THRESHOLD_MIB="1950"
AUTO_SPLIT_7Z="false"
KEEP_RAW="false"
DRY_RUN="false"
EXTRA_FORBIDDEN=()

if [[ $# -eq 0 ]]; then
    usage
    exit 0
fi

while [[ $# -gt 0 ]]; do
    case "$1" in
        --source-dev)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--source-dev' requires a block device path."
            SOURCE_DEV="$2"
            shift 2
            ;;
        --source-dev=*)
            SOURCE_DEV="${1#*=}"
            shift
            ;;
        --live-root)
            LIVE_ROOT="true"
            shift
            ;;
        --source-img)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--source-img' requires a file path."
            SOURCE_IMG="$2"
            shift 2
            ;;
        --source-img=*)
            SOURCE_IMG="${1#*=}"
            shift
            ;;
        --sysprep-dir)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--sysprep-dir' requires a directory path."
            SYSPREP_DIR="$2"
            shift 2
            ;;
        --sysprep-dir=*)
            SYSPREP_DIR="${1#*=}"
            shift
            ;;
        --audit-only)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--audit-only' requires a directory or .img path."
            AUDIT_ONLY="$2"
            shift 2
            ;;
        --audit-only=*)
            AUDIT_ONLY="${1#*=}"
            shift
            ;;
        --out-dir)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--out-dir' requires a directory path."
            OUT_DIR="$2"
            shift 2
            ;;
        --out-dir=*)
            OUT_DIR="${1#*=}"
            shift
            ;;
        --work-dir)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--work-dir' requires a directory path."
            WORK_DIR="$2"
            shift 2
            ;;
        --work-dir=*)
            WORK_DIR="${1#*=}"
            shift
            ;;
        --image-name)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--image-name' requires a filename."
            IMAGE_NAME="$2"
            shift 2
            ;;
        --image-name=*)
            IMAGE_NAME="${1#*=}"
            shift
            ;;
        --user)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--user' requires a username."
            TARGET_USER="$2"
            shift 2
            ;;
        --user=*)
            TARGET_USER="${1#*=}"
            shift
            ;;
        --password)
            [[ -z "${2:-}" ]] && log_fatal "Option '--password' requires a value."
            TARGET_PASS="$2"
            shift 2
            ;;
        --password=*)
            TARGET_PASS="${1#*=}"
            shift
            ;;
        --password-file)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--password-file' requires a file path."
            PASSWORD_FILE="$2"
            shift 2
            ;;
        --password-file=*)
            PASSWORD_FILE="${1#*=}"
            shift
            ;;
        --hostname)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--hostname' requires a hostname."
            TARGET_HOSTNAME="$2"
            shift 2
            ;;
        --hostname=*)
            TARGET_HOSTNAME="${1#*=}"
            shift
            ;;
        --headroom-mib)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--headroom-mib' requires an integer."
            HEADROOM_MIB="$2"
            shift 2
            ;;
        --headroom-mib=*)
            HEADROOM_MIB="${1#*=}"
            shift
            ;;
        --zstd-level)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--zstd-level' requires 1..19."
            ZSTD_LEVEL="$2"
            shift 2
            ;;
        --zstd-level=*)
            ZSTD_LEVEL="${1#*=}"
            shift
            ;;
        --split-threshold-mib)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--split-threshold-mib' requires an integer."
            SPLIT_THRESHOLD_MIB="$2"
            shift 2
            ;;
        --split-threshold-mib=*)
            SPLIT_THRESHOLD_MIB="${1#*=}"
            shift
            ;;
        --extra-forbidden)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--extra-forbidden' requires a regex."
            EXTRA_FORBIDDEN+=("$2")
            shift 2
            ;;
        --extra-forbidden=*)
            EXTRA_FORBIDDEN+=("${1#*=}")
            shift
            ;;
        --auto-split-7z)
            AUTO_SPLIT_7Z="true"
            shift
            ;;
        --keep-raw)
            KEEP_RAW="true"
            shift
            ;;
        -n|--dry-run)
            DRY_RUN="true"
            shift
            ;;
        -h|--help|help)
            usage
            exit 0
            ;;
        *)
            log_fatal "Unknown argument: $1 (try --help)"
            ;;
    esac
done

OUT_DIR="${OUT_DIR/#\~/$REAL_HOME}"
if [[ -n "$PASSWORD_FILE" ]]; then
    [[ -r "$PASSWORD_FILE" ]] || log_fatal "Password file not readable: ${PASSWORD_FILE}"
    TARGET_PASS="$(head -n 1 "$PASSWORD_FILE" | tr -d '\r\n')"
fi

[[ "$TARGET_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || log_fatal "Invalid POSIX username: '${TARGET_USER}'"
[[ "$TARGET_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]] || log_fatal "Invalid RFC-1123 hostname: '${TARGET_HOSTNAME}'"
[[ "$HEADROOM_MIB" =~ ^[0-9]+$ ]] || log_fatal "Invalid --headroom-mib: '${HEADROOM_MIB}'"
if [[ ! "$ZSTD_LEVEL" =~ ^[0-9]+$ ]] || (( ZSTD_LEVEL < 1 || ZSTD_LEVEL > 19 )); then
    log_fatal "Invalid --zstd-level: '${ZSTD_LEVEL}' (expected 1..19)"
fi
[[ "$SPLIT_THRESHOLD_MIB" =~ ^[0-9]+$ ]] || log_fatal "Invalid --split-threshold-mib: '${SPLIT_THRESHOLD_MIB}'"
[[ "$IMAGE_NAME" == *.img && "$IMAGE_NAME" != */* ]] || log_fatal "--image-name must be a bare *.img filename: '${IMAGE_NAME}'"

MODE_COUNT=0
[[ -n "$SOURCE_DEV" ]] && MODE_COUNT=$(( MODE_COUNT + 1 ))
[[ "$LIVE_ROOT" == "true" ]] && MODE_COUNT=$(( MODE_COUNT + 1 ))
[[ -n "$SOURCE_IMG" ]] && MODE_COUNT=$(( MODE_COUNT + 1 ))
[[ -n "$SYSPREP_DIR" ]] && MODE_COUNT=$(( MODE_COUNT + 1 ))
[[ -n "$AUDIT_ONLY" ]] && MODE_COUNT=$(( MODE_COUNT + 1 ))
if (( MODE_COUNT != 1 )); then
    log_fatal "Specify exactly one mode: --source-dev, --live-root, --source-img, --sysprep-dir, or --audit-only (try --help)."
fi

FIRSTBOOT_SH="${_REPO_ROOT}/src/images/common/brakerbox-firstboot.sh"
FIRSTBOOT_SVC="${_REPO_ROOT}/src/images/common/brakerbox-firstboot.service"
MIRROR_PROBE_SVC="${_REPO_ROOT}/src/images/common/brakerbox-mirror-probe.service"

# Track temporary mounts/loops/work-tmpfs for deterministic EXIT/INT/TERM cleanup
_IMG_TMPDIRS=()
_IMG_MOUNTS=()
_IMG_LOOPS=()
_IMG_WORK_TMPFS=""
_IMG_WORK_FILE=""

_img_cleanup() {
    local i
    for (( i=${#_IMG_MOUNTS[@]}-1; i>=0; i-- )); do
        local mnt="${_IMG_MOUNTS[$i]}"
        if [[ -n "$mnt" ]] && mountpoint -q "$mnt" 2>/dev/null; then
            umount "$mnt" 2>/dev/null || umount -l "$mnt" 2>/dev/null || true
        fi
    done
    _IMG_MOUNTS=()

    for (( i=${#_IMG_LOOPS[@]}-1; i>=0; i-- )); do
        local lp="${_IMG_LOOPS[$i]}"
        if [[ -n "$lp" ]]; then
            losetup -d "$lp" 2>/dev/null || true
        fi
    done
    _IMG_LOOPS=()

    if [[ -n "${_IMG_WORK_FILE:-}" && -f "${_IMG_WORK_FILE}" ]]; then
        rm -f "${_IMG_WORK_FILE}" 2>/dev/null || true
        _IMG_WORK_FILE=""
    fi

    if [[ -n "${_IMG_WORK_TMPFS:-}" ]]; then
        if mountpoint -q "${_IMG_WORK_TMPFS}" 2>/dev/null; then
            umount "${_IMG_WORK_TMPFS}" 2>/dev/null || umount -l "${_IMG_WORK_TMPFS}" 2>/dev/null || true
        fi
        rmdir "${_IMG_WORK_TMPFS}" 2>/dev/null || true
        _IMG_WORK_TMPFS=""
    fi

    for (( i=${#_IMG_TMPDIRS[@]}-1; i>=0; i-- )); do
        local td="${_IMG_TMPDIRS[$i]}"
        if [[ -n "$td" && -d "$td" ]]; then
            rm -rf "$td" 2>/dev/null || true
        fi
    done
    _IMG_TMPDIRS=()
}
trap '_img_cleanup' EXIT
trap '_img_cleanup; trap - EXIT INT; kill -INT $$' INT
trap '_img_cleanup; trap - EXIT TERM; kill -TERM $$' TERM

_hash_password_sha512() {
    local plain="$1"
    if command -v openssl >/dev/null 2>&1; then
        printf '%s\n' "$plain" | openssl passwd -6 -stdin
        return 0
    fi
    if command -v mkpasswd >/dev/null 2>&1; then
        printf '%s\n' "$plain" | mkpasswd --method=sha-512 --stdin
        return 0
    fi
    python3 - "$plain" <<'PY'
import crypt, sys
print(crypt.crypt(sys.argv[1], crypt.mksalt(crypt.METHOD_SHA512)))
PY
}

# ==============================================================================
# Core Sysprep Engine (Operates cleanly on any mounted or staged rootfs dir)
# ==============================================================================
_sysprep_rootfs() {
    local root_dir="$1"
    local pw_hash=""
    pw_hash="$(_hash_password_sha512 "$TARGET_PASS")"
    [[ -n "$pw_hash" ]] || log_fatal "Failed to compute SHA-512 shadow hash for ${TARGET_USER}."

    log_brak "Sysprepping rootfs at ${root_dir} (user=${TARGET_USER}, hostname=${TARGET_HOSTNAME}, sudo=passworded)..."

    # 1. Replace all human accounts (1000 <= UID < 65534) with TARGET_USER (UID/GID 1000, passworded sudo)
    python3 - "$root_dir" "$TARGET_USER" "$pw_hash" <<'PY'
import os, pathlib, shutil, sys, time

root = pathlib.Path(sys.argv[1])
target_user = sys.argv[2]
pw_hash = sys.argv[3]
today_days = int(time.time() // 86400)

etc = root / "etc"
passwd_p = etc / "passwd"
shadow_p = etc / "shadow"
group_p = etc / "group"
gshadow_p = etc / "gshadow"

for req in (passwd_p, shadow_p, group_p):
    if not req.is_file():
        raise SystemExit(f"Missing required system file: {req}")

removed_users: set[str] = set()
removed_gids: set[int] = set()
new_passwd: list[str] = []

for line in passwd_p.read_text(encoding="utf-8").splitlines():
    if not line.strip():
        continue
    parts = line.split(":")
    if len(parts) < 7:
        new_passwd.append(line)
        continue
    uname = parts[0]
    try:
        uid = int(parts[2])
        gid = int(parts[3])
    except ValueError:
        new_passwd.append(line)
        continue
    if (1000 <= uid < 65534) or uname == target_user:
        removed_users.add(uname)
        if 1000 <= gid < 65534:
            removed_gids.add(gid)
        continue
    new_passwd.append(line)

new_passwd.append(f"{target_user}:x:1000:1000:BrakerBox Admin:/home/{target_user}:/bin/bash")
passwd_p.write_text("\n".join(new_passwd) + "\n", encoding="utf-8")

new_shadow: list[str] = []
for line in shadow_p.read_text(encoding="utf-8").splitlines():
    if not line.strip():
        continue
    uname = line.split(":", 1)[0]
    if uname in removed_users or uname == target_user:
        continue
    new_shadow.append(line)
new_shadow.append(f"{target_user}:{pw_hash}:{today_days}:0:99999:7:::")
shadow_p.write_text("\n".join(new_shadow) + "\n", encoding="utf-8")
os.chmod(shadow_p, 0o640)

supp_groups = {
    "adm", "dialout", "cdrom", "floppy", "sudo", "audio",
    "dip", "video", "plugdev", "render", "netdev", "docker",
}
new_group: list[str] = []
for line in group_p.read_text(encoding="utf-8").splitlines():
    if not line.strip():
        continue
    parts = line.split(":")
    if len(parts) < 4:
        new_group.append(line)
        continue
    gname = parts[0]
    try:
        gid = int(parts[2])
    except ValueError:
        new_group.append(line)
        continue
    if gname in removed_users or gname == target_user or gid in removed_gids or gid == 1000:
        continue
    members = [m for m in parts[3].split(",") if m and m not in removed_users and m != target_user]
    if gname in supp_groups:
        members.append(target_user)
    parts[3] = ",".join(members)
    new_group.append(":".join(parts))
new_group.append(f"{target_user}:x:1000:")
group_p.write_text("\n".join(new_group) + "\n", encoding="utf-8")

if gshadow_p.is_file():
    new_gshadow: list[str] = []
    for line in gshadow_p.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        parts = line.split(":")
        if len(parts) < 4:
            new_gshadow.append(line)
            continue
        gname = parts[0]
        if gname in removed_users or gname == target_user:
            continue
        members = [m for m in parts[3].split(",") if m and m not in removed_users and m != target_user]
        if gname in supp_groups:
            members.append(target_user)
        parts[3] = ",".join(members)
        new_gshadow.append(":".join(parts))
    new_gshadow.append(f"{target_user}:*::")
    gshadow_p.write_text("\n".join(new_gshadow) + "\n", encoding="utf-8")
    os.chmod(gshadow_p, 0o640)

# Purge all old home directories and recreate clean /home/<target_user>
home_root = root / "home"
home_root.mkdir(parents=True, exist_ok=True)
for child in list(home_root.iterdir()):
    if child.name == "lost+found":
        continue
    if child.is_dir() and not child.is_symlink():
        shutil.rmtree(child)
    else:
        child.unlink(missing_ok=True)

user_home = home_root / target_user
user_home.mkdir(parents=True, exist_ok=True)
skel = etc / "skel"
if skel.is_dir():
    for item in skel.iterdir():
        dest = user_home / item.name
        if item.is_dir():
            shutil.copytree(item, dest, symlinks=True, dirs_exist_ok=True)
        else:
            shutil.copy2(item, dest)
os.chmod(user_home, 0o750)
if os.geteuid() == 0:
    for cur_root, dirs, files in os.walk(user_home):
        os.chown(cur_root, 1000, 1000)
        for f in files:
            os.lchown(os.path.join(cur_root, f), 1000, 1000)

# Scrub personal / NOPASSWD sudoers drop-ins (standard public image uses passworded sudo)
sudoers_d = etc / "sudoers.d"
if sudoers_d.is_dir():
    for sf in list(sudoers_d.iterdir()):
        if sf.name == "README" or not sf.is_file():
            continue
        txt = sf.read_text(encoding="utf-8", errors="ignore")
        if "NOPASSWD" in txt or any(u in txt for u in removed_users):
            sf.unlink(missing_ok=True)
PY

    # Remove shadow/passwd/group/gshadow/subuid/subgid backup files & scrub subuid/subgid
    rm -f \
        "${root_dir}/etc/passwd-" \
        "${root_dir}/etc/shadow-" \
        "${root_dir}/etc/group-" \
        "${root_dir}/etc/gshadow-" \
        "${root_dir}/etc/subuid-" \
        "${root_dir}/etc/subgid-"
    if [[ -f "${root_dir}/etc/subuid" ]]; then
        printf '%s:100000:65536\n' "$TARGET_USER" > "${root_dir}/etc/subuid"
    fi
    if [[ -f "${root_dir}/etc/subgid" ]]; then
        printf '%s:100000:65536\n' "$TARGET_USER" > "${root_dir}/etc/subgid"
    fi

    # 2. Hostname, /etc/hosts & /etc/resolv.conf normalization
    printf '%s\n' "$TARGET_HOSTNAME" > "${root_dir}/etc/hostname"
    if [[ -f "${root_dir}/etc/hosts" ]]; then
        cat > "${root_dir}/etc/hosts" <<EOF
127.0.0.1	localhost
127.0.1.1	${TARGET_HOSTNAME}

# The following lines are desirable for IPv6 capable hosts
::1	localhost ip6-localhost ip6-loopback
fe00::0	ip6-localnet
ff00::0	ip6-mcastprefix
ff02::1	ip6-allnodes
ff02::2	ip6-allrouters
EOF
    fi
    if [[ -f "${root_dir}/etc/resolv.conf" && ! -L "${root_dir}/etc/resolv.conf" ]]; then
        printf '# Populated at boot by NetworkManager / DHCP\n' > "${root_dir}/etc/resolv.conf"
    fi

    # 3. Scrub /etc/brakerrak/node.env (keep role/tune, clear lab-specific values & fix group ownership)
    if [[ -f "${root_dir}/etc/brakerrak/node.env" ]]; then
        python3 - "${root_dir}/etc/brakerrak/node.env" "$TARGET_HOSTNAME" "$TARGET_USER" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
updates = {
    "TARGET_HOSTNAME": sys.argv[2],
    "ADMIN_USER": sys.argv[3],
    "LAB_SUBNET": "",
    "NVME_DEV": "",
}
scrub_if_present = {"RAID_ARRAYS_JSON": ""}
lines = p.read_text(encoding="utf-8").splitlines()
seen = set()
out = []
for line in lines:
    matched = False
    for k, v in {**updates, **scrub_if_present}.items():
        if re.match(rf"^\s*{re.escape(k)}\s*=", line):
            out.append(f'{k}="{v}"')
            seen.add(k)
            matched = True
            break
    if not matched:
        out.append(line)
for k, v in updates.items():
    if k not in seen:
        out.append(f'{k}="{v}"')
p.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
        if [[ $EUID -eq 0 ]]; then
            chown 0:1000 "${root_dir}/etc/brakerrak/node.env" 2>/dev/null || true
        fi
        chmod 0640 "${root_dir}/etc/brakerrak/node.env" 2>/dev/null || true
    fi

    # 3b. Normalize BiDrive drop-in filenames (preserving exact numeric uid/gid/mode) & sync latest brakerrak engine
    if [[ "$IMAGE_NAME" == *bidrive* ]]; then
        python3 - "$root_dir" <<'PY'
import os, pathlib, sys

root = pathlib.Path(sys.argv[1])
renames = [
    (
        root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf",
        root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-bidrive.conf",
    ),
    (
        root / "etc/sysctl.d/96-brakerbox-titan-blackdrive.conf",
        root / "etc/sysctl.d/96-brakerbox-titan-bidrive.conf",
    ),
]
for src, dst in renames:
    if src.is_file():
        st = src.stat()
        txt = src.read_text(encoding="utf-8").replace(
            "BrakerBox-Titan:BlackDrive", "BrakerBox-Titan:BiDrive"
        )
        dst.write_text(txt, encoding="utf-8")
        os.chmod(dst, st.st_mode & 0o7777)
        if os.geteuid() == 0:
            os.chown(dst, st.st_uid, st.st_gid)
        src.unlink(missing_ok=True)

ganesha = root / "etc/ganesha/ganesha.conf"
if ganesha.is_file():
    st = ganesha.stat()
    txt = ganesha.read_text(encoding="utf-8").replace(
        "BrakerBox-Titan:BlackDrive", "BrakerBox-Titan:BiDrive"
    )
    ganesha.write_text(txt, encoding="utf-8")
    os.chmod(ganesha, st.st_mode & 0o7777)
    if os.geteuid() == 0:
        os.chown(ganesha, st.st_uid, st.st_gid)
PY
    fi

    if [[ -n "$_REPO_ROOT" && -d "${root_dir}/usr/local/share/brakerrak/engine" && -f "${_REPO_ROOT}/forge.sh" ]]; then
        if command -v rsync >/dev/null 2>&1; then
            rsync -a --delete \
                --exclude='.git' --exclude='.venv' --exclude='__pycache__' \
                --exclude='.pytest_cache' --exclude='.mypy_cache' --exclude='.ruff_cache' \
                --exclude='doc' --exclude='tests' --exclude='.DS_Store' \
                "${_REPO_ROOT}/" "${root_dir}/usr/local/share/brakerrak/engine/"
            chmod +x \
                "${root_dir}/usr/local/share/brakerrak/engine/forge.sh" \
                "${root_dir}/usr/local/share/brakerrak/engine/install-cli.sh" \
                "${root_dir}/usr/local/share/brakerrak/engine"/src/deeptune/*.sh \
                "${root_dir}/usr/local/share/brakerrak/engine"/src/scripts/*.sh \
                "${root_dir}/usr/local/share/brakerrak/engine"/src/benchmarks/*.sh \
                "${root_dir}/usr/local/share/brakerrak/engine"/src/images/common/*.sh \
                "${root_dir}/usr/local/share/brakerrak/engine"/src/tools/*.sh 2>/dev/null || true
            if [[ $EUID -eq 0 ]]; then
                chown -R 0:0 "${root_dir}/usr/local/share/brakerrak/engine" 2>/dev/null || true
            fi
        fi
    fi

    # 4. Scrub LAN CIDRs from PostgreSQL pg_hba.conf (PG 18 & PG 19) and NFS-Ganesha ganesha.conf
    local _pg_hba=""
    for _pg_hba in "${root_dir}"/etc/postgresql/*/main/pg_hba.conf; do
        [[ -f "$_pg_hba" ]] || continue
        python3 - "$_pg_hba" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
rfclike = re.compile(
    r"^\s*host(?:ssl|nossl)?\s+\S+\s+\S+\s+"
    r"(?:10\.|172\.(?:1[6-9]|2[0-9]|3[01])\.|192\.168\.)"
)
out = []
for line in p.read_text(encoding="utf-8").splitlines():
    if "RVDK-MANAGED-CIDR" in line or "BRAKERRAK-MANAGED-CIDR" in line:
        continue
    if rfclike.match(line):
        continue
    out.append(line)
p.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
    done

    local _gconf=""
    for _gconf in "${root_dir}"/etc/ganesha/ganesha*.conf; do
        [[ -f "$_gconf" ]] || continue
        python3 - "$_gconf" "$IMAGE_NAME" <<'PY'
import pathlib, re, sys
p = pathlib.Path(sys.argv[1])
img_name = sys.argv[2]
raw = p.read_text(encoding="utf-8")
if "blackvault" in img_name:
    generic_targets = ["/mnt/warm_vault", "/mnt/cold_vault"]
    seen_map: dict[str, str] = {}
    def _norm_mnt(m: re.Match[str]) -> str:
        prefix, path_val, suffix = m.group(1), m.group(2), m.group(3)
        if path_val in ("/mnt/nfs_vault", "/mnt/warm_vault", "/mnt/cold_vault"):
            return m.group(0)
        if path_val not in seen_map:
            idx = len(seen_map)
            seen_map[path_val] = (
                generic_targets[idx]
                if idx < len(generic_targets)
                else f"/mnt/raid_vault_{idx + 1}"
            )
        return f"{prefix}{seen_map[path_val]}{suffix}"
    raw = re.sub(r'(\b(?:Path|Pseudo)\s*=\s*")(/mnt/[^"]+)(";)', _norm_mnt, raw)
tmpl = re.sub(r"(Clients\s*=\s*)[^;]+;", r"\g<1>__BRAKERRAK_LAN_CIDR__;", raw)
safe = re.sub(r"(Clients\s*=\s*)[^;]+;", r"\g<1>127.0.0.1;", raw)
p.with_suffix(".conf.tmpl").write_text(tmpl, encoding="utf-8")
p.write_text(safe, encoding="utf-8")
PY
    done

    # 5. Scrub PigeonCoop live secrets, leave tuned template
    if [[ -d "${root_dir}/etc/pigeoncoop" ]]; then
        rm -f "${root_dir}/etc/pigeoncoop/pigeoncoop.toml" "${root_dir}/etc/pigeoncoop/.bench_secrets"
        local _coop_tags='["coop", "databroker", "riscv64", "bidrive"]'
        local _coop_max_conns="32"
        local _coop_min_conns="4"
        if [[ "$IMAGE_NAME" == *rv2* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "spacemit-k1"]'
            _coop_max_conns="24"
        elif [[ "$IMAGE_NAME" == *titan*blackdrive* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "ultrarisc-dp1000"]'
            _coop_max_conns="32"
            _coop_min_conns="8"
        elif [[ "$IMAGE_NAME" == *p550*blackvault* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackvault", "riscv64", "eswin-eic7700x"]'
            _coop_max_conns="24"
            _coop_min_conns="6"
        elif [[ "$IMAGE_NAME" == *p550*inferbase* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "inferbase", "riscv64", "eswin-eic7700x", "eswin20t"]'
            _coop_max_conns="24"
            _coop_min_conns="6"
        elif [[ "$IMAGE_NAME" == *jupiter2*blackdrive* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "spacemit-k3"]'
            _coop_max_conns="32"
            _coop_min_conns="6"
        elif [[ "$IMAGE_NAME" == *p550*blackdrive* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackdrive", "riscv64", "eswin-eic7700x"]'
            _coop_max_conns="24"
            _coop_min_conns="6"
        elif [[ "$IMAGE_NAME" == *blackdrive* ]]; then
            _coop_tags='["coop", "databroker", "brakerbox", "blackdrive", "riscv64"]'
        fi
        cat > "${root_dir}/etc/pigeoncoop/pigeoncoop.toml.tmpl" <<EOF
mesh_name      = "__MESH_NAME__"
node_id        = "__NODE_ID__"
tags           = ${_coop_tags}
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[mqtt]
mode          = "embedded"
listen        = "0.0.0.0:1883"
url           = "tcp://127.0.0.1:1883"
username      = "coop_admin"
password      = "__MQTT_ADMIN_PASSWORD__"
edge_username = "edge_pigeoneer"
edge_password = "__MQTT_EDGE_PASSWORD__"

[database]
url       = "postgres://ctd_ingestor:__INGEST_PASSWORD__@127.0.0.1:5432/pigeons_ctd"
max_conns = ${_coop_max_conns}
min_conns = ${_coop_min_conns}

[ingest]
queue_size     = 131072
batch_size     = 4000
flush_interval = "50ms"

[ntfy]
enabled = false
url     = "http://127.0.0.1:2586/carrier-pigeons"

[observers]
os  = true
net = true
gpu = false
npu = false

[runners]
enabled              = true
allow_ephemeral      = false
allowed_interpreters = ["sh", "bash", "python3"]
max_timeout_sec      = 300
EOF
        chmod 0644 "${root_dir}/etc/pigeoncoop/pigeoncoop.toml.tmpl"
    fi

    # 5b. Scrub live CarrierPigeons Pigeoneer & PigeonCoop lab broker credentials/unit & MAC-locked cloud-init netplan
    rm -f \
        "${root_dir}/etc/pigeons/pigeoneer.toml" \
        "${root_dir}/etc/pigeons/pigeoneer.env" \
        "${root_dir}/etc/pigeons/pigeoncoop.toml" \
        "${root_dir}/etc/pigeons/.secrets.env" \
        "${root_dir}/etc/pigeons/.bench_secrets" \
        "${root_dir}/etc/systemd/system/pigeoneer.service"
    if [[ -f "${root_dir}/etc/netplan/50-cloud-init.yaml" ]] && grep -q 'macaddress:' "${root_dir}/etc/netplan/50-cloud-init.yaml" 2>/dev/null; then
        cat > "${root_dir}/etc/netplan/50-cloud-init.yaml" <<'NP'
# Normalized by BrakerRak Golden Image Sysprep (hardware MAC lock removed)
network:
  version: 2
  renderer: networkd
  ethernets:
    wired-dhcp:
      match:
        name: "end* eth* en*"
      dhcp4: true
      dhcp6: true
      optional: true
NP
        chmod 0600 "${root_dir}/etc/netplan/50-cloud-init.yaml"
    fi

    # 6. Strip secondary payload NVMe & external RAID /mnt/* entries from /etc/fstab so clean single-drive boots succeed
    if [[ -f "${root_dir}/etc/fstab" ]]; then
        python3 - "${root_dir}/etc/fstab" <<'PY'
import pathlib, sys
p = pathlib.Path(sys.argv[1])
drop_tokens = ("PGDATA_NVME", "NFS_VAULT", "/mnt/nvme_pgdata", "/mnt/nfs_vault", "vg_braker")
out = []
for line in p.read_text(encoding="utf-8").splitlines():
    s = line.strip()
    if any(tok in line for tok in drop_tokens):
        continue
    if s and not s.startswith("#"):
        parts = s.split()
        if len(parts) >= 2 and parts[1].startswith("/mnt/"):
            continue
    out.append(line)
p.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
    fi

    # 7. Disable payload & lab-bound telemetry services until operator configures node
    rm -f \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/postgresql.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/postgresql@18-main.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/postgresql@19-main.service" \
        "${root_dir}/etc/systemd/system/postgresql.service.wants/postgresql@18-main.service" \
        "${root_dir}/etc/systemd/system/postgresql.service.wants/postgresql@19-main.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/nfs-ganesha.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/pigeoncoop.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/pigeoneer.service" \
        "${root_dir}/etc/systemd/system/multi-user.target.wants/mosquitto.service"

    # 7b. Scrub live local PostgreSQL cluster state & NFS vault payload data (single-NVMe BlackDrive)
    # Forces `sudo brakerrak init-payload` to mint a fresh cluster with unique system_identifier & role hashes
    local _pg_main=""
    for _pg_main in "${root_dir}"/var/lib/postgresql/*/main; do
        [[ -d "$_pg_main" ]] || continue
        rm -rf "${_pg_main:?}"/* "${_pg_main:?}"/.[!.]* "${_pg_main:?}"/..?* 2>/dev/null || true
    done
    if [[ -d "${root_dir}/srv/nfs_vault" ]]; then
        rm -rf "${root_dir}/srv/nfs_vault"/* "${root_dir}/srv/nfs_vault"/.[!.]* "${root_dir}/srv/nfs_vault"/..?* 2>/dev/null || true
        if [[ $EUID -eq 0 ]]; then
            chown 0:0 "${root_dir}/srv/nfs_vault" 2>/dev/null || true
        fi
        chmod 0775 "${root_dir}/srv/nfs_vault" 2>/dev/null || true
    fi

    # 8. Install & enable brakerbox-firstboot.service (re-runs once on first boot)
    #    and brakerbox-mirror-probe.service (probes fastest mirrors once network is up)
    if [[ -f "$FIRSTBOOT_SH" && -f "$FIRSTBOOT_SVC" ]]; then
        mkdir -p "${root_dir}/usr/local/sbin" "${root_dir}/etc/systemd/system/multi-user.target.wants"
        cp "$FIRSTBOOT_SH" "${root_dir}/usr/local/sbin/brakerbox-firstboot.sh"
        chmod 0755 "${root_dir}/usr/local/sbin/brakerbox-firstboot.sh"
        cp "$FIRSTBOOT_SVC" "${root_dir}/etc/systemd/system/brakerbox-firstboot.service"
        chmod 0644 "${root_dir}/etc/systemd/system/brakerbox-firstboot.service"
        ln -sf "/etc/systemd/system/brakerbox-firstboot.service" \
            "${root_dir}/etc/systemd/system/multi-user.target.wants/brakerbox-firstboot.service"
    fi
    if [[ -f "$MIRROR_PROBE_SVC" ]]; then
        mkdir -p "${root_dir}/etc/systemd/system/multi-user.target.wants"
        cp "$MIRROR_PROBE_SVC" "${root_dir}/etc/systemd/system/brakerbox-mirror-probe.service"
        chmod 0644 "${root_dir}/etc/systemd/system/brakerbox-mirror-probe.service"
        ln -sf "/etc/systemd/system/brakerbox-mirror-probe.service" \
            "${root_dir}/etc/systemd/system/multi-user.target.wants/brakerbox-mirror-probe.service"
    fi
    rm -f "${root_dir}/var/lib/brakerrak/.firstboot-done"
    rm -rf "${root_dir}/var/lib/brakerrak/backups"
    rm -f "${root_dir}/etc/rvdk/mirrors.env"

    # 9. Reset machine identity, SSH host keys, RVDK flash SSH drop-ins, cloud-init, LVM archives, logs & caches
    : > "${root_dir}/etc/machine-id"
    chmod 0444 "${root_dir}/etc/machine-id" 2>/dev/null || chmod 0644 "${root_dir}/etc/machine-id"
    rm -f "${root_dir}/var/lib/dbus/machine-id"
    rm -f "${root_dir}/etc/ssh"/ssh_host_*
    rm -f "${root_dir}/etc/ssh/sshd_config.d/00-rvdk-flash-keyonly.conf"
    rm -f "${root_dir}/etc/cloud/cloud.cfg.d/99-rvdk-ssh.cfg"
    if [[ -d "${root_dir}/etc/cloud" ]]; then
        : > "${root_dir}/etc/cloud/cloud-init.disabled"
    fi
    rm -rf "${root_dir}/etc/lvm/archive"/* "${root_dir}/etc/lvm/backup"/*
    rm -f "${root_dir}/root/.ssh/authorized_keys" "${root_dir}/root/.bash_history"
    rm -rf "${root_dir}/root/.config/pigeons" "${root_dir}/root/.brakerrak" "${root_dir}/root/.debug"
    rm -rf "${root_dir}/var/lib/systemd/random-seed"
    rm -rf "${root_dir}/var/lib/dhcp"/* "${root_dir}/etc/NetworkManager/system-connections"/*
    rm -rf "${root_dir}/var/log/journal"/* "${root_dir}/var/log/ganesha"/* "${root_dir}/var/log/postgresql"/*
    rm -rf "${root_dir}/tmp"/* "${root_dir}/var/tmp"/*
    rm -f "${root_dir}/var/cache/apt/archives"/*.deb "${root_dir}/var/cache/apt/pkgcache.bin" "${root_dir}/var/cache/apt/srcpkgcache.bin"
    rm -rf "${root_dir}/var/lib/apt/lists"/* "${root_dir}/var/backups"/*

    log_ok "Completed rootfs sysprep for ${root_dir}"
}

# ==============================================================================
# Fail-Closed Read-Only Hygiene Audit
# ==============================================================================
_audit_rootfs() {
    local root_dir="$1"
    log_brak "Running fail-closed hygiene audit against ${root_dir}..."

    python3 - "$root_dir" "$TARGET_USER" "$TARGET_HOSTNAME" "${EXTRA_FORBIDDEN[@]}" <<'PY'
import pathlib, re, sys

root = pathlib.Path(sys.argv[1])
target_user = sys.argv[2]
target_hostname = sys.argv[3]
extra_patterns = [re.compile(pat, re.IGNORECASE) for pat in sys.argv[4:]]

errors: list[str] = []

# 1. /etc/machine-id must exist and be 0 bytes
mid = root / "etc" / "machine-id"
if not mid.is_file():
    errors.append("/etc/machine-id missing (must be empty 0-byte file)")
elif mid.stat().st_size != 0:
    errors.append(f"/etc/machine-id is {mid.stat().st_size} bytes (expected 0)")

if (root / "var" / "lib" / "dbus" / "machine-id").exists():
    errors.append("/var/lib/dbus/machine-id must be removed")

# 2. No SSH host keys or stale RVDK flash SSH/cloud-init drop-ins
ssh_dir = root / "etc" / "ssh"
if ssh_dir.is_dir():
    for hk in sorted(ssh_dir.glob("ssh_host_*")):
        errors.append(f"SSH host key left in image: /etc/ssh/{hk.name}")
    if (ssh_dir / "sshd_config.d" / "00-rvdk-flash-keyonly.conf").exists():
        errors.append("Stale /etc/ssh/sshd_config.d/00-rvdk-flash-keyonly.conf blocks default password login")

cloud_cfg_d = root / "etc" / "cloud" / "cloud.cfg.d"
if cloud_cfg_d.is_dir():
    if (cloud_cfg_d / "99-rvdk-ssh.cfg").exists():
        errors.append("Stale /etc/cloud/cloud.cfg.d/99-rvdk-ssh.cfg leaks pre-seeded SSH key")
    for cf in sorted(cloud_cfg_d.glob("*.cfg")):
        if cf.is_file() and re.search(r"ssh-(?:ed25519|rsa)|ecdsa-sha2-", cf.read_text(encoding="utf-8", errors="ignore")):
            errors.append(f"SSH public key found in /etc/cloud/cloud.cfg.d/{cf.name}")

for bak_name in ("passwd-", "shadow-", "group-", "gshadow-", "subuid-", "subgid-"):
    if (root / "etc" / bak_name).exists():
        errors.append(f"Stale account backup file present: /etc/{bak_name}")

for lvm_sub in ("archive", "backup"):
    lvm_dir = root / "etc" / "lvm" / lvm_sub
    if lvm_dir.is_dir() and any(lvm_dir.iterdir()):
        errors.append(f"Stale LVM metadata files present in /etc/lvm/{lvm_sub}")

# 3. No authorized_keys or personal credential files
for ak in (root / "root" / ".ssh" / "authorized_keys",):
    if ak.exists():
        errors.append("Root authorized_keys present")
home_dir = root / "home"
if home_dir.is_dir():
    for child in sorted(home_dir.iterdir()):
        if child.name == "lost+found":
            continue
        if child.name != target_user:
            errors.append(f"Unexpected home directory: /home/{child.name}")
        if (child / ".ssh" / "authorized_keys").exists():
            errors.append(f"authorized_keys present in /home/{child.name}/.ssh")
        if (child / ".brakerrak" / "bench-creds.env").exists():
            errors.append(f"bench-creds.env present in /home/{child.name}")

# 4. Account & passworded sudo checks
passwd_p = root / "etc" / "passwd"
shadow_p = root / "etc" / "shadow"
group_p = root / "etc" / "group"

found_target = False
if passwd_p.is_file():
    for line in passwd_p.read_text(encoding="utf-8").splitlines():
        parts = line.split(":")
        if len(parts) < 7:
            continue
        uname, _, uid_s, gid_s, _, uhome = parts[:6]
        if not uid_s.isdigit():
            continue
        uid = int(uid_s)
        if 1000 <= uid < 65534:
            if uname == target_user:
                found_target = True
                if uid != 1000 or gid_s != "1000" or uhome != f"/home/{target_user}":
                    errors.append(f"Target user {target_user} has wrong UID/GID/home: {uid_s}:{gid_s}:{uhome}")
            else:
                errors.append(f"Unexpected human account UID {uid}: {uname}")
if not found_target:
    errors.append(f"Target user '{target_user}' (UID 1000) missing from /etc/passwd")

if shadow_p.is_file():
    sh_map = {}
    for line in shadow_p.read_text(encoding="utf-8").splitlines():
        parts = line.split(":")
        if len(parts) >= 2:
            sh_map[parts[0]] = parts[1]
    h = sh_map.get(target_user, "")
    if not (h.startswith("$6$") or h.startswith("$y$") or h.startswith("$5$")):
        errors.append(f"Target user '{target_user}' missing salted crypt hash in /etc/shadow")

if group_p.is_file():
    sudo_members: list[str] = []
    for line in group_p.read_text(encoding="utf-8").splitlines():
        parts = line.split(":")
        if len(parts) >= 4 and parts[0] == "sudo":
            sudo_members = [m for m in parts[3].split(",") if m]
    if target_user not in sudo_members:
        errors.append(f"Target user '{target_user}' is not a member of 'sudo' group")

sudoers_d = root / "etc" / "sudoers.d"
if sudoers_d.is_dir():
    for sf in sorted(sudoers_d.iterdir()):
        if sf.name == "README" or not sf.is_file():
            continue
        if "NOPASSWD" in sf.read_text(encoding="utf-8", errors="ignore"):
            errors.append(f"NOPASSWD sudoers drop-in present (expected passworded sudo): /etc/sudoers.d/{sf.name}")

# 5. Hostname & node.env
hn_p = root / "etc" / "hostname"
if hn_p.is_file() and hn_p.read_text(encoding="utf-8").strip() != target_hostname:
    errors.append(f"/etc/hostname mismatch: got {hn_p.read_text(encoding='utf-8').strip()!r}, expected {target_hostname!r}")

nenv_p = root / "etc" / "brakerrak" / "node.env"
if nenv_p.is_file():
    nenv_txt = nenv_p.read_text(encoding="utf-8")
    if f'ADMIN_USER="{target_user}"' not in nenv_txt:
        errors.append(f'/etc/brakerrak/node.env missing ADMIN_USER="{target_user}"')
    if 'LAB_SUBNET=""' not in nenv_txt:
        errors.append('/etc/brakerrak/node.env LAB_SUBNET must be empty ("")')

# 6. No live PigeonCoop/Pigeoneer secrets, MAC-locked netplan, or secondary NVMe fstab entries
if (root / "etc" / "pigeoncoop" / "pigeoncoop.toml").exists():
    errors.append("Live /etc/pigeoncoop/pigeoncoop.toml must be removed (use .tmpl)")
if (root / "etc" / "pigeoncoop" / ".bench_secrets").exists():
    errors.append("Live /etc/pigeoncoop/.bench_secrets must be removed")
if (root / "etc" / "pigeons" / "pigeoneer.toml").exists():
    errors.append("Live /etc/pigeons/pigeoneer.toml must be removed from golden image")
if (root / "etc" / "pigeons" / "pigeoneer.env").exists():
    errors.append("Live /etc/pigeons/pigeoneer.env must be removed from golden image")
if (root / "etc" / "pigeons" / "pigeoncoop.toml").exists():
    errors.append("Live /etc/pigeons/pigeoncoop.toml must be removed from golden image")
if (root / "etc" / "pigeons" / ".secrets.env").exists():
    errors.append("Live /etc/pigeons/.secrets.env must be removed from golden image")
if (root / "root" / ".config" / "pigeons").exists():
    errors.append("/root/.config/pigeons must be removed")
netplan_dir = root / "etc" / "netplan"
if netplan_dir.is_dir():
    for npf in sorted(netplan_dir.glob("*.yaml")):
        if npf.is_file() and re.search(r"^\s*macaddress\s*:", npf.read_text(encoding="utf-8", errors="ignore"), re.MULTILINE):
            errors.append(f"Hardware MAC lock left in /etc/netplan/{npf.name}")

fstab_p = root / "etc" / "fstab"
if fstab_p.is_file():
    ft = fstab_p.read_text(encoding="utf-8")
    for tok in ("PGDATA_NVME", "NFS_VAULT", "/mnt/nvme_pgdata", "/mnt/nfs_vault", "vg_braker"):
        if tok in ft:
            errors.append(f"/etc/fstab still references payload storage token: {tok}")

# 7. No RFC1918 LAN CIDRs left in pg_hba.conf (PG 18 & PG 19) or ganesha.conf
pg_etc_dir = root / "etc" / "postgresql"
if pg_etc_dir.is_dir():
    rfc_re = re.compile(r"^\s*host(?:ssl|nossl)?\s+\S+\s+\S+\s+(?:10\.|172\.(?:1[6-9]|2[0-9]|3[01])\.|192\.168\.)")
    for pg_hba in sorted(pg_etc_dir.glob("*/main/pg_hba.conf")):
        if not pg_hba.is_file():
            continue
        for ln in pg_hba.read_text(encoding="utf-8").splitlines():
            if rfc_re.match(ln):
                errors.append(f"LAN CIDR left in /{pg_hba.relative_to(root).as_posix()}: {ln.strip()}")

ganesha_dir = root / "etc" / "ganesha"
if ganesha_dir.is_dir():
    for ganesha in sorted(ganesha_dir.glob("ganesha*.conf")):
        if not ganesha.is_file():
            continue
        if re.search(r"Clients\s*=\s*[^;]*(?:10\.|172\.(?:1[6-9]|2[0-9]|3[01])\.|192\.168\.)", ganesha.read_text(encoding="utf-8")):
            errors.append(f"LAN CIDR left in /etc/ganesha/{ganesha.name}")

pg_var_dir = root / "var" / "lib" / "postgresql"
if pg_var_dir.is_dir():
    for pg_ver in sorted(pg_var_dir.glob("*/main/PG_VERSION")):
        if pg_ver.is_file():
            rel_pg = pg_ver.relative_to(root).as_posix()
            errors.append(f"Live PostgreSQL cluster data left in golden image: /{rel_pg}")

resolv = root / "etc" / "resolv.conf"
if resolv.is_file() and not resolv.is_symlink():
    rtxt = resolv.read_text(encoding="utf-8", errors="ignore")
    if re.search(r"^\s*nameserver\s+(?:10\.|172\.(?:1[6-9]|2[0-9]|3[01])\.|192\.168\.|fd[0-9a-f]{2}:)", rtxt, re.MULTILINE | re.IGNORECASE):
        errors.append("Private LAN/ULA nameserver left in /etc/resolv.conf")

# 8. Firstboot & fastest-mirror probe units installed; build-host mirror cache scrubbed; payload services disabled
if not (root / "usr" / "local" / "sbin" / "brakerbox-firstboot.sh").is_file():
    errors.append("Missing /usr/local/sbin/brakerbox-firstboot.sh")
if not (root / "etc" / "systemd" / "system" / "multi-user.target.wants" / "brakerbox-firstboot.service").is_symlink():
    errors.append("brakerbox-firstboot.service not enabled in multi-user.target.wants")
if not (root / "etc" / "systemd" / "system" / "brakerbox-mirror-probe.service").is_file():
    errors.append("Missing /etc/systemd/system/brakerbox-mirror-probe.service")
if not (root / "etc" / "systemd" / "system" / "multi-user.target.wants" / "brakerbox-mirror-probe.service").is_symlink():
    errors.append("brakerbox-mirror-probe.service not enabled in multi-user.target.wants")
if (root / "etc" / "rvdk" / "mirrors.env").exists():
    errors.append("Build-host mirror probe cache left in golden image: /etc/rvdk/mirrors.env")
for svc in ("postgresql@18-main.service", "postgresql@19-main.service", "nfs-ganesha.service", "pigeoncoop.service", "pigeoneer.service", "mosquitto.service"):
    if (root / "etc" / "systemd" / "system" / "multi-user.target.wants" / svc).exists():
        errors.append(f"Payload service should be disabled in golden image: {svc}")

# 9. Caller-supplied extra forbidden patterns across /etc, /home, /root (skipping public CA bundles)
if extra_patterns:
    for scan_sub in ("etc", "home", "root"):
        base = root / scan_sub
        if not base.is_dir():
            continue
        for fp in base.rglob("*"):
            if not fp.is_file() or fp.is_symlink():
                continue
            rel_s = fp.relative_to(root).as_posix()
            if rel_s.startswith("etc/ssl/certs/") or rel_s.startswith("etc/ca-certificates"):
                continue
            try:
                raw = fp.read_bytes()
            except OSError:
                continue
            if b"\x00" in raw or len(raw) > 2 * 1024 * 1024:
                continue
            txt = raw.decode("utf-8", errors="ignore")
            for pat in extra_patterns:
                if pat.search(txt):
                    errors.append(f"Forbidden pattern '{pat.pattern}' matched in /{rel_s}")

if errors:
    print("[BRAKERRAK:AUDIT:FAILED]", file=sys.stderr)
    for err in errors:
        print(f"  - {err}", file=sys.stderr)
    sys.exit(1)

print("[BRAKERRAK:AUDIT:OK] All golden image hygiene assertions passed.")
PY
}

# ==============================================================================
# Helpers: Portable Partition Introspection & Safe e2fsck (util-linux 2.39+ safe)
# ==============================================================================
_find_ext4_root_part() {
    local dev="$1"
    local part="" fstype="" found=""
    if command -v udevadm >/dev/null 2>&1; then
        udevadm settle 2>/dev/null || true
    fi
    while IFS=' ' read -r part fstype; do
        [[ -n "$part" ]] || continue
        if [[ -z "$fstype" && -b "$part" ]] && command -v blkid >/dev/null 2>&1; then
            fstype="$(blkid -s TYPE -o value "$part" 2>/dev/null || true)"
        fi
        if [[ "$fstype" == "ext4" ]]; then
            found="$part"
        fi
    done < <(lsblk -nrpo NAME,FSTYPE "$dev" 2>/dev/null | tail -n +2)
    printf '%s\n' "$found"
}

_block_partnum() {
    local part_dev="$1"
    local base="" pnum=""
    base="$(basename "$part_dev")"
    if [[ -r "/sys/class/block/${base}/partition" ]]; then
        pnum="$(tr -dc '0-9' < "/sys/class/block/${base}/partition" 2>/dev/null || true)"
    fi
    if [[ -z "$pnum" ]]; then
        if [[ "$part_dev" =~ p([0-9]+)$ ]]; then
            pnum="${BASH_REMATCH[1]}"
        elif [[ "$part_dev" =~ ([0-9]+)$ ]]; then
            pnum="${BASH_REMATCH[1]}"
        fi
    fi
    [[ "$pnum" =~ ^[0-9]+$ ]] || log_fatal "Could not determine partition number for ${part_dev}."
    printf '%s\n' "$pnum"
}

_block_start_sector() {
    local part_dev="$1"
    local base="" start=""
    base="$(basename "$part_dev")"
    if [[ -r "/sys/class/block/${base}/start" ]]; then
        start="$(tr -dc '0-9' < "/sys/class/block/${base}/start" 2>/dev/null || true)"
    fi
    [[ "$start" =~ ^[0-9]+$ ]] || log_fatal "Could not determine start sector for ${part_dev}."
    printf '%s\n' "$start"
}

_block_logical_sector_size() {
    local disk_dev="$1"
    local base="" lsec=""
    base="$(basename "$disk_dev")"
    if [[ -r "/sys/block/${base}/queue/logical_block_size" ]]; then
        lsec="$(tr -dc '0-9' < "/sys/block/${base}/queue/logical_block_size" 2>/dev/null || true)"
    fi
    if [[ "$lsec" == "4096" ]]; then
        printf '4096\n'
    else
        printf '512\n'
    fi
}

_img_detect_sector_size() {
    local img_path="$1"
    python3 - "$img_path" <<'PY'
import sys
with open(sys.argv[1], "rb") as fh:
    hdr = fh.read(8192)
if len(hdr) >= 4104 and hdr[4096:4104] == b"EFI PART" and hdr[512:520] != b"EFI PART":
    print(4096)
else:
    print(512)
PY
}

_wait_for_block_node() {
    local dev="$1"
    local attempt=0
    if command -v udevadm >/dev/null 2>&1; then
        udevadm settle 2>/dev/null || true
    fi
    while [[ ! -b "$dev" && $attempt -lt 25 ]]; do
        sleep 0.2
        attempt=$(( attempt + 1 ))
    done
    [[ -b "$dev" ]] || log_fatal "Expected partition block device did not materialize: ${dev}"
}

_safe_e2fsck() {
    local dev="$1"
    local rc=0
    e2fsck -fy "$dev" || rc=$?
    # e2fsck exit 0 (clean) or 1 (errors corrected) are both success
    if (( rc > 1 )); then
        log_fatal "e2fsck failed with exit code ${rc} on ${dev}."
    fi
}

_detect_pttype() {
    local target="$1"
    local pt=""
    pt="$(blkid -s PTTYPE -o value "$target" 2>/dev/null || true)"
    if [[ -z "$pt" ]] && command -v sfdisk >/dev/null 2>&1; then
        pt="$(sfdisk -d "$target" 2>/dev/null | awk '/^label:/ {print $2; exit}' || true)"
    fi
    printf '%s\n' "${pt:-gpt}"
}

_rewrite_dos_part() {
    local img_file="$1" partnum="$2" start_sec="$3" size_sectors="$4"
    local dump="" boot_flag="" part_type="83" label_id=""
    dump="$(sfdisk -d "$img_file" 2>/dev/null || true)"
    label_id="$(awk '/^label-id:/ {print $2; exit}' <<< "$dump")"
    local existing_line=""
    existing_line="$(awk -v n="$partnum" '$1 ~ ("[^0-9]" n "$") {print; exit}' <<< "$dump")"
    if [[ "$existing_line" == *"bootable"* ]]; then
        boot_flag=", bootable"
    fi
    if [[ "$existing_line" =~ type=([0-9a-fA-F]+) ]]; then
        part_type="${BASH_REMATCH[1]}"
    fi

    # Rewrite target partition while preserving any earlier partitions verbatim
    python3 - "$dump" "$partnum" "$start_sec" "$size_sectors" "$part_type" "$boot_flag" "$label_id" <<'PY' | sfdisk --no-reread --force "$img_file" >/dev/null
import re, sys

dump, partnum_s, start_s, size_s, ptype, boot_flag, label_id = sys.argv[1:8]
partnum = int(partnum_s)
start_i = int(start_s)
size_i = int(size_s)

header = ["label: dos", "unit: sectors"]
if label_id:
    header.insert(1, f"label-id: {label_id}")

part_lines = []
replaced = False
pat = re.compile(rf"^(\S+?)p?{partnum}\s*:")
for line in dump.splitlines():
    s = line.strip()
    if not s or ":" not in s:
        continue
    if s.startswith(("label:", "label-id:", "device:", "unit:", "sector-size:")):
        continue
    if pat.match(s):
        dev = s.split(":", 1)[0].strip()
        sz_clause = f"size={size_i}, " if size_i > 0 else ""
        part_lines.append(f"{dev} : start={start_i}, {sz_clause}type={ptype}{boot_flag}")
        replaced = True
    else:
        part_lines.append(s)

if not replaced:
    sz_clause = f"size={size_i}, " if size_i > 0 else ""
    part_lines.append(f"start={start_i}, {sz_clause}type={ptype}{boot_flag}")

print("\n".join(header))
print()
print("\n".join(part_lines))
PY
}

_require_linux_root_tools() {
    if [[ "$(uname -s)" != "Linux" ]]; then
        log_fatal "Disk/image capture and loopback shrinking require Linux (use --audit-only or --sysprep-dir on macOS)."
    fi
    if [[ $EUID -ne 0 ]]; then
        log_fatal "Loopback image capture and shrinking require root privileges (run with sudo)."
    fi
    local tool
    for tool in losetup lsblk blkid e2fsck resize2fs zstd sha256sum python3; do
        command -v "$tool" >/dev/null 2>&1 || log_fatal "Missing required Linux tool: '${tool}'"
    done
    if ! command -v sgdisk >/dev/null 2>&1 && ! command -v sfdisk >/dev/null 2>&1; then
        log_fatal "Missing partition table tool: install 'gdisk' (sgdisk) or 'fdisk' (sfdisk)."
    fi
}

# ==============================================================================
# Mode 1: Standalone Read-Only Audit (--audit-only)
# ==============================================================================
if [[ -n "$AUDIT_ONLY" ]]; then
    if [[ -d "$AUDIT_ONLY" ]]; then
        _audit_rootfs "$AUDIT_ONLY"
        exit 0
    elif [[ -f "$AUDIT_ONLY" ]]; then
        _require_linux_root_tools
        _audit_sec="$(_img_detect_sector_size "$AUDIT_ONLY")"
        _audit_loop_args=(--find --show -rP)
        [[ "$_audit_sec" == "4096" ]] && _audit_loop_args+=(-b 4096)
        _loop="$(losetup "${_audit_loop_args[@]}" "$AUDIT_ONLY")"
        _IMG_LOOPS+=("$_loop")
        if command -v udevadm >/dev/null 2>&1; then
            udevadm settle 2>/dev/null || true
        fi
        _rpart="$(_find_ext4_root_part "$_loop")"
        [[ -n "$_rpart" && -b "$_rpart" ]] || log_fatal "No ext4 root partition found in ${AUDIT_ONLY}"
        _mnt="$(mktemp -d /tmp/brak-audit.XXXXXX)"
        _IMG_TMPDIRS+=("$_mnt")
        mount -o ro,noload "$_rpart" "$_mnt"
        _IMG_MOUNTS+=("$_mnt")
        _audit_rootfs "$_mnt"
        exit 0
    else
        log_fatal "--audit-only target does not exist: ${AUDIT_ONLY}"
    fi
fi

# ==============================================================================
# Mode 2: Directory Sysprep + Audit (--sysprep-dir)
# ==============================================================================
if [[ -n "$SYSPREP_DIR" ]]; then
    [[ -d "$SYSPREP_DIR" ]] || log_fatal "--sysprep-dir not found: ${SYSPREP_DIR}"
    if [[ "$DRY_RUN" == "true" ]]; then
        log_ok "[DRY-RUN] Would sysprep & audit rootfs directory '${SYSPREP_DIR}' (user=${TARGET_USER}, hostname=${TARGET_HOSTNAME}, sudo=passworded)."
        exit 0
    fi
    _sysprep_rootfs "$SYSPREP_DIR"
    _audit_rootfs "$SYSPREP_DIR"
    exit 0
fi

# ==============================================================================
# Mode 3 & 4: Full Disk/Image Capture -> Sysprep -> Shrink -> Audit -> Stage
# ==============================================================================
if [[ -n "$SOURCE_DEV" ]]; then
    [[ -b "$SOURCE_DEV" ]] || log_fatal "--source-dev is not a block device: ${SOURCE_DEV}"
    if [[ "$(uname -s)" == "Linux" ]]; then
        while IFS= read -r mnt_line; do
            [[ -n "$mnt_line" ]] || continue
            log_fatal "Safety Interlock: ${SOURCE_DEV} has active mount '${mnt_line}'. Boot from USB-A so the OS NVMe is 100% unmounted before capture!"
        done < <(lsblk -nrpo MOUNTPOINTS "$SOURCE_DEV" 2>/dev/null || lsblk -nrpo MOUNTPOINT "$SOURCE_DEV" 2>/dev/null || true)
    fi
elif [[ "$LIVE_ROOT" == "true" ]]; then
    if [[ "$(uname -s)" == "Linux" ]]; then
        LIVE_ROOT_PART="$(findmnt -no SOURCE / 2>/dev/null || true)"
        [[ -n "$LIVE_ROOT_PART" && -b "$LIVE_ROOT_PART" ]] || log_fatal "--live-root requires a block-backed root filesystem (got '${LIVE_ROOT_PART:-none}')."
    fi
elif [[ -n "$SOURCE_IMG" ]]; then
    [[ -f "$SOURCE_IMG" ]] || log_fatal "--source-img not found: ${SOURCE_IMG}"
fi

log_brak "BrakerRak Golden Image Build Plan:"
log_brak "  Source       : ${SOURCE_DEV:-${SOURCE_IMG:-live-root (${LIVE_ROOT_PART:-/})}}"
log_brak "  Staging Dir  : ${OUT_DIR} (local only; never uploaded to GitHub)"
log_brak "  Output Image : ${IMAGE_NAME}.zst"
log_brak "  Default User : ${TARGET_USER} (UID 1000, passworded sudo)"
log_brak "  Hostname     : ${TARGET_HOSTNAME}"
log_brak "  Headroom/Zst : +${HEADROOM_MIB} MiB ext4 headroom, zstd -${ZSTD_LEVEL}"

if [[ "$DRY_RUN" == "true" ]]; then
    log_ok "[DRY-RUN] All build-image interlocks passed; zero disks or files modified."
    exit 0
fi

_setup_work_img() {
    local need_mib="$1"
    local work_root=""
    if [[ -n "$WORK_DIR" ]]; then
        work_root="${WORK_DIR/#\~/$REAL_HOME}"
        install -d -m 0755 "$work_root"
    else
        local mem_avail_mib=0
        if [[ -r /proc/meminfo ]]; then
            mem_avail_mib="$(awk '/^MemAvailable:/ {printf "%d", $2/1024; exit}' /proc/meminfo 2>/dev/null || echo 0)"
        fi
        # Use a private RAM tmpfs when >= 6 GiB headroom stays free (avoids slow USB-flash random I/O)
        if (( mem_avail_mib >= need_mib + 6144 )); then
            _IMG_WORK_TMPFS="$(mktemp -d /tmp/brak-workfs.XXXXXX)"
            mount -t tmpfs -o "size=$(( need_mib + 512 ))M,mode=0700" tmpfs "$_IMG_WORK_TMPFS"
            work_root="$_IMG_WORK_TMPFS"
            log_brak "Allocated RAM tmpfs scratch (${need_mib} MiB needed, ${mem_avail_mib} MiB RAM available) -> ${work_root}"
        else
            work_root="$OUT_DIR"
        fi
    fi
    WORK_IMG="${work_root}/.${IMAGE_NAME}.work"
    _IMG_WORK_FILE="$WORK_IMG"
    rm -f "$WORK_IMG"
}

_require_linux_root_tools
install -d -m 0755 "$OUT_DIR"
FINAL_RAW="${OUT_DIR}/${IMAGE_NAME}"
FINAL_ZST="${FINAL_RAW}.zst"
WORK_IMG=""
IMG_LOG_SEC="512"

if [[ -n "$SOURCE_DEV" || "$LIVE_ROOT" == "true" ]]; then
    command -v rsync >/dev/null 2>&1 || log_fatal "Missing 'rsync' (required for compact sparse capture)."
    command -v mkfs.ext4 >/dev/null 2>&1 || log_fatal "Missing 'mkfs.ext4' (required for compact sparse capture)."

    CAP_DISK=""
    SRC_ROOT_PART=""
    SRC_TREE=""
    if [[ "$LIVE_ROOT" == "true" ]]; then
        SRC_ROOT_PART="$(findmnt -no SOURCE / 2>/dev/null || true)"
        [[ -n "$SRC_ROOT_PART" && -b "$SRC_ROOT_PART" ]] || log_fatal "Could not resolve live root block device."
        _pk="$(lsblk -no PKNAME "$SRC_ROOT_PART" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
        [[ -n "$_pk" && -b "/dev/${_pk}" ]] || log_fatal "Could not resolve parent disk for ${SRC_ROOT_PART}."
        CAP_DISK="/dev/${_pk}"
        SRC_TREE="/"
    else
        CAP_DISK="$SOURCE_DEV"
        SRC_ROOT_PART="$(_find_ext4_root_part "$SOURCE_DEV")"
        [[ -n "$SRC_ROOT_PART" && -b "$SRC_ROOT_PART" ]] || log_fatal "No ext4 root partition found on ${SOURCE_DEV}"
        SRC_MNT="$(mktemp -d /tmp/brak-srcmnt.XXXXXX)"
        _IMG_TMPDIRS+=("$SRC_MNT")
        mount -o ro "$SRC_ROOT_PART" "$SRC_MNT"
        _IMG_MOUNTS+=("$SRC_MNT")
        SRC_TREE="$SRC_MNT"
    fi

    IMG_LOG_SEC="$(_block_logical_sector_size "$CAP_DISK")"
    SRC_PTTYPE="$(_detect_pttype "$CAP_DISK")"
    USED_MIB="$(df -Pm "$SRC_TREE" | awk 'NR==2 {print $3}')"
    if [[ "$LIVE_ROOT" == "true" ]]; then
        # Live PostgreSQL cluster data (e.g. 8-12 GiB pg_wal on single-NVMe BlackDrive) is excluded during rsync
        _pg_excl_mib=0
        for _pg_dir in /var/lib/postgresql/*/main; do
            [[ -d "$_pg_dir" ]] || continue
            _d_mib="$(du -sm "$_pg_dir" 2>/dev/null | awk '{print $1}' || echo 0)"
            _pg_excl_mib=$(( _pg_excl_mib + ${_d_mib:-0} ))
        done
        if (( _pg_excl_mib > 0 && USED_MIB > _pg_excl_mib + 512 )); then
            USED_MIB=$(( USED_MIB - _pg_excl_mib ))
        fi
    fi
    ROOT_UUID="$(blkid -s UUID -o value "$SRC_ROOT_PART")"
    ROOT_LABEL="$(blkid -s LABEL -o value "$SRC_ROOT_PART" || true)"
    ROOT_PARTNUM="$(_block_partnum "$SRC_ROOT_PART")"
    ROOT_PARTUUID=""
    ROOT_PARTNAME=""
    if [[ "$SRC_PTTYPE" == "gpt" ]]; then
        command -v sgdisk >/dev/null 2>&1 || log_fatal "Missing 'sgdisk' (required for GPT capture)."
        ROOT_PARTUUID="$(blkid -s PARTUUID -o value "$SRC_ROOT_PART" || true)"
        ROOT_PARTNAME="$(sgdisk -i "$ROOT_PARTNUM" "$CAP_DISK" 2>/dev/null | sed -n "s/^Partition name: '\\(.*\\)'\$/\\1/p" | head -n 1 || true)"
    else
        command -v sfdisk >/dev/null 2>&1 || log_fatal "Missing 'sfdisk' (required for DOS/MBR capture)."
    fi

    # Inspect start sector of root partition (/sys/class/block/*/start is always 512B kernel units)
    ROOT_START_SEC="$(_block_start_sector "$SRC_ROOT_PART")"
    ROOT_START_LBA=$(( (ROOT_START_SEC * 512) / IMG_LOG_SEC ))
    PREFIX_MIB=$(( (ROOT_START_SEC * 512 / 1048576) + 16 ))
    TARGET_IMG_MIB=$(( PREFIX_MIB + USED_MIB + HEADROOM_MIB + 2048 ))

    _setup_work_img "$TARGET_IMG_MIB"

    log_brak "Compact sparse capture (${SRC_PTTYPE}, ${IMG_LOG_SEC}B LBA): ${USED_MIB} MiB used on ${SRC_ROOT_PART} -> ${TARGET_IMG_MIB} MiB working image..."
    truncate -s "${TARGET_IMG_MIB}M" "$WORK_IMG"

    # Copy partition table + all pre-root sectors (EFI ESP, CIDATA, U-Boot SPL/OpenSBI) verbatim
    dd if="$CAP_DISK" of="$WORK_IMG" bs=512 count="$ROOT_START_SEC" conv=notrunc status=none
    if [[ "$SRC_PTTYPE" == "gpt" ]]; then
        # Relocate backup GPT header to compact image tail AND replace oversized root partition in one sgdisk call.
        # On 4Kn disks (4096B LBA), sgdisk MUST operate on a `-b 4096` loop device (raw file assumes 512B).
        SGDISK_CAP_ARGS=(-e -d "$ROOT_PARTNUM" -n "${ROOT_PARTNUM}:${ROOT_START_LBA}:0" -t "${ROOT_PARTNUM}:8300")
        [[ -n "$ROOT_PARTUUID" ]] && SGDISK_CAP_ARGS+=(-u "${ROOT_PARTNUM}:${ROOT_PARTUUID}")
        [[ -n "$ROOT_PARTNAME" ]] && SGDISK_CAP_ARGS+=(-c "${ROOT_PARTNUM}:${ROOT_PARTNAME}")
        if [[ "$IMG_LOG_SEC" == "4096" ]]; then
            _CAP_GPT_LOOP="$(losetup --find --show -b 4096 "$WORK_IMG")"
            _IMG_LOOPS+=("$_CAP_GPT_LOOP")
            sgdisk "${SGDISK_CAP_ARGS[@]}" "$_CAP_GPT_LOOP" >/dev/null 2>&1
            sgdisk -v "$_CAP_GPT_LOOP" >/dev/null
            losetup -d "$_CAP_GPT_LOOP"
            _IMG_LOOPS=()
        else
            sgdisk "${SGDISK_CAP_ARGS[@]}" "$WORK_IMG" >/dev/null 2>&1
            sgdisk -v "$WORK_IMG" >/dev/null
        fi
    else
        _rewrite_dos_part "$WORK_IMG" "$ROOT_PARTNUM" "$ROOT_START_LBA" 0
    fi

    _DST_LOOP_ARGS=(--find --show -P)
    [[ "$IMG_LOG_SEC" == "4096" ]] && _DST_LOOP_ARGS+=(-b 4096)
    DST_LOOP="$(losetup "${_DST_LOOP_ARGS[@]}" "$WORK_IMG")"
    _IMG_LOOPS+=("$DST_LOOP")
    DST_ROOT_PART="${DST_LOOP}p${ROOT_PARTNUM}"
    _wait_for_block_node "$DST_ROOT_PART"

    MKFS_ARGS=(-F -U "$ROOT_UUID")
    [[ -n "$ROOT_LABEL" ]] && MKFS_ARGS+=(-L "$ROOT_LABEL")
    mkfs.ext4 "${MKFS_ARGS[@]}" "$DST_ROOT_PART" >/dev/null

    DST_MNT="$(mktemp -d /tmp/brak-dstmnt.XXXXXX)"
    _IMG_TMPDIRS+=("$DST_MNT")
    mount "$DST_ROOT_PART" "$DST_MNT"
    _IMG_MOUNTS+=("$DST_MNT")

    log_brak "Syncing rootfs files from ${SRC_ROOT_PART} -> ${DST_ROOT_PART}..."
    if [[ "$LIVE_ROOT" == "true" ]]; then
        sync
        LIVE_EXCLUDES=(
            --exclude='/lost+found'
            --exclude='/dev/*'
            --exclude='/proc/*'
            --exclude='/sys/*'
            --exclude='/run/*'
            --exclude='/tmp/*'
            --exclude='/var/tmp/*'
            --exclude='/mnt/*'
            --exclude='/media/*'
            --exclude='/boot/efi/*'
            --exclude='/var/log/journal/*'
            --exclude='/var/lib/postgresql/*/main/*'
            --exclude='/srv/nfs_vault/*'
            --exclude="${WORK_IMG}"
            --exclude="${OUT_DIR}/*"
        )
        # Only exclude /boot/* when /boot is a separate mounted partition; on UEFI/GPT
        # layouts (e.g. Milk-V Titan), /boot lives on / and only /boot/efi is mounted.
        if mountpoint -q /boot 2>/dev/null; then
            LIVE_EXCLUDES+=(--exclude='/boot/*')
        fi
        rsync -aHAXx --numeric-ids "${LIVE_EXCLUDES[@]}" / "${DST_MNT}/"
        mkdir -p "${DST_MNT}"/{dev,proc,sys,run,tmp,var/tmp,mnt,media,boot,boot/efi}
        chmod 1777 "${DST_MNT}/tmp" "${DST_MNT}/var/tmp"
    else
        rsync -aHAX --numeric-ids --exclude='/lost+found' "${SRC_MNT}/" "${DST_MNT}/"
        umount "$SRC_MNT"
    fi

    _sysprep_rootfs "$DST_MNT"
    if command -v fstrim >/dev/null 2>&1; then
        fstrim "$DST_MNT" 2>/dev/null || true
    fi
    sync
    umount "$DST_MNT"
    losetup -d "$DST_LOOP"
    _IMG_LOOPS=()
else
    IMG_LOG_SEC="$(_img_detect_sector_size "$SOURCE_IMG")"
    SRC_IMG_MIB=$(( ($(wc -c < "$SOURCE_IMG" | tr -dc '0-9') / 1048576) + 512 ))
    _setup_work_img "$SRC_IMG_MIB"
    log_brak "Cloning ${SOURCE_IMG} (${IMG_LOG_SEC}B LBA) -> ${WORK_IMG} (source untouched)..."
    cp --sparse=auto "$SOURCE_IMG" "$WORK_IMG"
    _SRC_LOOP_ARGS=(--find --show -P)
    [[ "$IMG_LOG_SEC" == "4096" ]] && _SRC_LOOP_ARGS+=(-b 4096)
    DST_LOOP="$(losetup "${_SRC_LOOP_ARGS[@]}" "$WORK_IMG")"
    _IMG_LOOPS+=("$DST_LOOP")
    DST_ROOT_PART="$(_find_ext4_root_part "$DST_LOOP")"
    [[ -n "$DST_ROOT_PART" && -b "$DST_ROOT_PART" ]] || log_fatal "No ext4 root partition found in ${WORK_IMG}"
    DST_MNT="$(mktemp -d /tmp/brak-dstmnt.XXXXXX)"
    _IMG_TMPDIRS+=("$DST_MNT")
    mount "$DST_ROOT_PART" "$DST_MNT"
    _IMG_MOUNTS+=("$DST_MNT")
    _sysprep_rootfs "$DST_MNT"
    sync
    umount "$DST_MNT"
    losetup -d "$DST_LOOP"
    _IMG_LOOPS=()
fi

# Shrink ext4 + GPT partition to minimal footprint + headroom + zerofree
_SHRINK_LOOP_ARGS=(--find --show -P)
[[ "$IMG_LOG_SEC" == "4096" ]] && _SHRINK_LOOP_ARGS+=(-b 4096)
SHRINK_LOOP="$(losetup "${_SHRINK_LOOP_ARGS[@]}" "$WORK_IMG")"
_IMG_LOOPS+=("$SHRINK_LOOP")
if command -v udevadm >/dev/null 2>&1; then
    udevadm settle 2>/dev/null || true
fi
SHRINK_PART="$(_find_ext4_root_part "$SHRINK_LOOP")"
[[ -n "$SHRINK_PART" && -b "$SHRINK_PART" ]] || log_fatal "No ext4 root partition found on ${SHRINK_LOOP}"
SHRINK_PARTNUM="$(_block_partnum "$SHRINK_PART")"
SHRINK_START_SEC="$(_block_start_sector "$SHRINK_PART")"
SHRINK_START_LBA=$(( (SHRINK_START_SEC * 512) / IMG_LOG_SEC ))

log_brak "Compacting ext4 filesystem on ${SHRINK_PART}..."
_safe_e2fsck "$SHRINK_PART"
resize2fs -M "$SHRINK_PART"
MIN_BLOCKS="$(dumpe2fs -h "$SHRINK_PART" 2>/dev/null | awk -F: '/^Block count:/ {gsub(/ /,"",$2); print $2}')"
BLK_SIZE="$(dumpe2fs -h "$SHRINK_PART" 2>/dev/null | awk -F: '/^Block size:/ {gsub(/ /,"",$2); print $2}')"
TARGET_EXT4_MIB=$(( (MIN_BLOCKS * BLK_SIZE / 1048576) + HEADROOM_MIB ))
resize2fs "$SHRINK_PART" "${TARGET_EXT4_MIB}M"
_safe_e2fsck "$SHRINK_PART"

if command -v zerofree >/dev/null 2>&1; then
    log_brak "Zeroing free ext4 blocks (zerofree)..."
    zerofree "$SHRINK_PART"
elif command -v fstrim >/dev/null 2>&1; then
    log_brak "Punching free ext4 blocks to zero (fstrim)..."
    _TRIM_MNT="$(mktemp -d /tmp/brak-trim.XXXXXX)"
    _IMG_TMPDIRS+=("$_TRIM_MNT")
    mount "$SHRINK_PART" "$_TRIM_MNT"
    _IMG_MOUNTS+=("$_TRIM_MNT")
    fstrim "$_TRIM_MNT" 2>/dev/null || true
    sync
    umount "$_TRIM_MNT"
fi

# Fail-closed read-only hygiene audit BEFORE compressing
AUDIT_MNT="$(mktemp -d /tmp/brak-roaudit.XXXXXX)"
_IMG_TMPDIRS+=("$AUDIT_MNT")
mount -o ro,noload "$SHRINK_PART" "$AUDIT_MNT"
_IMG_MOUNTS+=("$AUDIT_MNT")
_audit_rootfs "$AUDIT_MNT"
umount "$AUDIT_MNT"

IMG_PTTYPE="$(_detect_pttype "$SHRINK_LOOP")"
PART_TYPE=""
PART_GUID=""
PART_NAME=""
if [[ "$IMG_PTTYPE" == "gpt" ]]; then
    PART_TYPE="$(sgdisk -i "$SHRINK_PARTNUM" "$SHRINK_LOOP" | awk '/Partition GUID code:/ {print $4}')"
    PART_GUID="$(sgdisk -i "$SHRINK_PARTNUM" "$SHRINK_LOOP" | awk '/Partition unique GUID:/ {print $4}')"
    PART_NAME="$(sgdisk -i "$SHRINK_PARTNUM" "$SHRINK_LOOP" 2>/dev/null | sed -n "s/^Partition name: '\\(.*\\)'\$/\\1/p" | head -n 1 || true)"
fi
losetup -d "$SHRINK_LOOP"
_IMG_LOOPS=()

NEW_PART_LBAS=$(( (TARGET_EXT4_MIB + 8) * 1048576 / IMG_LOG_SEC ))
NEW_END_LBA=$(( SHRINK_START_LBA + NEW_PART_LBAS - 1 ))
NEW_TOTAL_BYTES=$(( (NEW_END_LBA + 64) * IMG_LOG_SEC ))

if [[ "$IMG_PTTYPE" == "gpt" ]]; then
    SGDISK_SHRINK_ARGS=(-d "$SHRINK_PARTNUM" -n "${SHRINK_PARTNUM}:${SHRINK_START_LBA}:${NEW_END_LBA}")
    [[ -n "$PART_TYPE" ]] && SGDISK_SHRINK_ARGS+=(-t "${SHRINK_PARTNUM}:${PART_TYPE}")
    [[ -n "$PART_GUID" ]] && SGDISK_SHRINK_ARGS+=(-u "${SHRINK_PARTNUM}:${PART_GUID}")
    [[ -n "$PART_NAME" ]] && SGDISK_SHRINK_ARGS+=(-c "${SHRINK_PARTNUM}:${PART_NAME}")
    if [[ "$IMG_LOG_SEC" == "4096" ]]; then
        _FIX_LOOP="$(losetup --find --show -b 4096 "$WORK_IMG")"
        _IMG_LOOPS+=("$_FIX_LOOP")
        sgdisk "${SGDISK_SHRINK_ARGS[@]}" "$_FIX_LOOP" >/dev/null
        losetup -d "$_FIX_LOOP"
        _IMG_LOOPS=()
        truncate -s "$NEW_TOTAL_BYTES" "$WORK_IMG"
        _FIX_LOOP="$(losetup --find --show -b 4096 "$WORK_IMG")"
        _IMG_LOOPS+=("$_FIX_LOOP")
        sgdisk -e "$_FIX_LOOP" >/dev/null 2>&1
        sgdisk -v "$_FIX_LOOP" >/dev/null
        losetup -d "$_FIX_LOOP"
        _IMG_LOOPS=()
    else
        sgdisk "${SGDISK_SHRINK_ARGS[@]}" "$WORK_IMG" >/dev/null
        truncate -s "$NEW_TOTAL_BYTES" "$WORK_IMG"
        sgdisk -e "$WORK_IMG" >/dev/null 2>&1
        sgdisk -v "$WORK_IMG" >/dev/null
    fi
else
    _rewrite_dos_part "$WORK_IMG" "$SHRINK_PARTNUM" "$SHRINK_START_LBA" "$NEW_PART_LBAS"
    truncate -s "$NEW_TOTAL_BYTES" "$WORK_IMG"
    sfdisk -d "$WORK_IMG" >/dev/null
fi

log_ok "Prepared audited raw image: ${WORK_IMG} ($(( NEW_TOTAL_BYTES / 1048576 )) MiB)"

log_brak "Compressing directly to ${FINAL_ZST} with zstd -${ZSTD_LEVEL} -T0..."
zstd "-${ZSTD_LEVEL}" -T0 -f -o "$FINAL_ZST" "$WORK_IMG"
ZST_SHA="$(sha256sum "$FINAL_ZST" | awk '{print $1}')"
printf '%s  %s\n' "$ZST_SHA" "$(basename "$FINAL_ZST")" > "${FINAL_ZST}.sha256"
ZST_BYTES="$(wc -c < "$FINAL_ZST" | tr -dc '0-9')"
ZST_MIB=$(( ZST_BYTES / 1048576 ))

if (( ZST_MIB > SPLIT_THRESHOLD_MIB )); then
    log_warn "${FINAL_ZST} is ${ZST_MIB} MiB (> ${SPLIT_THRESHOLD_MIB} MiB threshold for GitHub's 2.0 GiB release asset cap)."
    if [[ "$AUTO_SPLIT_7Z" == "true" ]] && command -v 7z >/dev/null 2>&1; then
        log_brak "Building multi-part 1800 MiB 7z archive for GitHub Releases..."
        7z a -t7z -mx=7 -v1800m "${FINAL_RAW}.7z" "$WORK_IMG"
        for part in "${FINAL_RAW}.7z."*; do
            sha256sum "$part" > "${part}.sha256"
        done
    fi
fi

if [[ "$KEEP_RAW" == "true" ]]; then
    log_brak "Retaining raw image at ${FINAL_RAW} (--keep-raw)..."
    cp --sparse=auto "$WORK_IMG" "$FINAL_RAW"
fi
rm -f "$WORK_IMG"
_IMG_WORK_FILE=""

if [[ -n "${REAL_USER:-}" && "$REAL_USER" != "root" ]]; then
    chown "${REAL_USER}:${REAL_GRP:-$REAL_USER}" "$OUT_DIR" "$FINAL_ZST" "${FINAL_ZST}.sha256" 2>/dev/null || true
    [[ -f "$FINAL_RAW" ]] && chown "${REAL_USER}:${REAL_GRP:-$REAL_USER}" "$FINAL_RAW" 2>/dev/null || true
    for part in "${FINAL_RAW}.7z."*; do
        [[ -f "$part" ]] && chown "${REAL_USER}:${REAL_GRP:-$REAL_USER}" "$part" 2>/dev/null || true
    done
fi

log_ok "Staged locally (NOT pushed to GitHub):"
printf "  Image   : %s (%s MiB)\n" "$FINAL_ZST" "$ZST_MIB"
printf "  SHA-256 : %s\n" "$ZST_SHA"
printf "  Sidecar : %s.sha256\n" "$FINAL_ZST"
if [[ "$IMAGE_NAME" == *rv2-blackdrive* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-blackdrive sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/rv2-blackdrive/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *rv2-slonik18* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-slonik18 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/rv2-slonik18/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *rv2-slonik19* || "$IMAGE_NAME" == *rv2-slonik* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-slonik19 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/rv2-slonik19/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *rv2-ganesha* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-ganesha sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/rv2-ganesha/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-eswin20t* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-eswin20t usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/blaisebox/p550-eswin20t/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *jupiter2-blackdrive* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash jupiter2-blackdrive nvme <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/jupiter2-blackdrive/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *jupiter2-a100* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash jupiter2-a100 nvme <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/blaisebox/jupiter2-a100/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-blackvault* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-blackvault usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/p550-blackvault/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-slonik18* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-slonik18 usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/p550-slonik18/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-slonik19* || "$IMAGE_NAME" == *p550-slonik* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-slonik19 usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/p550-slonik19/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-ganesha* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-ganesha usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/p550-ganesha/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *p550-blackdrive* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash p550-blackdrive usb <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/p550-blackdrive/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *titan-blackhole* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash titan-blackhole nvme <disk> --from-staging --ssh-key auto\n"
    printf "  brakerrak flash titan-blackhole usb  <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/babbagebox/titan-blackhole/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *titan-blackdrive* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash titan-blackdrive nvme <disk> --from-staging --ssh-key auto\n"
    printf "  brakerrak flash titan-blackdrive usb  <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/titan-blackdrive/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *vf2-slonik18* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash vf2-slonik18 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/vf2-slonik18/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *vf2-slonik19* || "$IMAGE_NAME" == *vf2-slonik* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash vf2-slonik19 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/vf2-slonik19/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *vf2-ganesha* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash vf2-ganesha sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/brakerbox/vf2-ganesha/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *rv2-hailo8l* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-hailo8l sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/blaisebox/rv2-hailo8l/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *rv2-hailo8* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash rv2-hailo8 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/blaisebox/rv2-hailo8/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *vf2-hailo8l* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash vf2-hailo8l sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/blaisebox/vf2-hailo8l/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
elif [[ "$IMAGE_NAME" == *vf2-hailo8* ]]; then
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash vf2-hailo8 sd <disk> --from-staging --ssh-key auto\n"
    printf "\nOnce validated, pin in src/images/blaisebox/vf2-hailo8/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
else
    printf "\nLocal test-flash command:\n"
    printf "  brakerrak flash titan-bidrive nvme <disk> --from-staging --ssh-key auto\n"
    printf "  brakerrak flash titan-bidrive usb  <disk> --from-staging\n"
    printf "\nOnce validated, pin in src/images/brakerbox/titan-bidrive/media.json:\n"
    printf '  "sha256": "%s"\n' "$ZST_SHA"
fi
