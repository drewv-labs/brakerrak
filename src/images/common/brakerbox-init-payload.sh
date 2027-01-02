#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerBox Post-Flash Payload Storage & Secret Initializer
# Path: brakerrak/src/images/common/brakerbox-init-payload.sh
# Dispatched by: sudo brakerrak init-payload [options]
#
# Opt-in Day-1 activation for freshly flashed BrakerBox appliance images:
#   1. Discovers spare non-OS NVMe drives (never silently wipes a drive without
#      confirmation or explicit --yes, and hard-blocks any OS/swap/mounted disk).
#   2. Formats the dedicated payload NVMe to native 4Kn Dual-LVM via RVDK
#      (vg_braker: 45% XFS /mnt/nvme_pgdata + 30% Btrfs /mnt/nfs_vault + 25% reserve).
#   3. Creates a fresh PostgreSQL 18 cluster (globally unique system_identifier)
#      with pre-baked BiDrive tuning drop-ins and local LAN CIDR pg_hba.conf.
#   4. Updates NFS-Ganesha client CIDR and starts nfs-ganesha.service.
#   5. Generates unique cryptographic DB/MQTT secrets for PigeonCoop, provisions
#      pigeons_ctd RBAC roles + schema, renders /etc/pigeoncoop/pigeoncoop.toml
#      (0600), and enables pigeoncoop.service.
# ==============================================================================

set -Eeuo pipefail

_SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
    _SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi
_REPO_ROOT=""
[[ -n "$_SCRIPT_DIR" ]] && _REPO_ROOT="$(cd "${_SCRIPT_DIR}/../../.." && pwd)"

if [[ -n "$_REPO_ROOT" && -f "${_REPO_ROOT}/src/scripts/lib-common.sh" ]]; then
    # shellcheck disable=SC1091
    source "${_REPO_ROOT}/src/scripts/lib-common.sh"
    brak_log_init "BRAKERRAK:PAYLOAD"
else
    log_brak()  { printf "\033[1;35m[BRAKERRAK:PAYLOAD]\033[0m %s\n" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
fi

usage() {
    cat <<'EOF'
Usage:
  sudo brakerrak init-payload [options]

Description:
  Opt-in post-flash payload initializer for BrakerBox appliance images.
  Formats a dedicated non-OS NVMe as 4Kn Dual-LVM (vg_braker), initializes a
  fresh PostgreSQL 18 cluster, configures NFS-Ganesha LAN access, mints unique
  PigeonCoop DB/MQTT secrets, and starts all appliance services.

Options:
      --nvme-dev <device>     Dedicated payload NVMe block device (e.g. /dev/nvme0n1)
      --single-drive          Initialize single-NVMe BlackDrive layout on rootfs
                              (/var/lib/postgresql/18/main + /srv/nfs_vault; auto-detected
                              on Titan:BlackDrive when no spare non-OS NVMe is installed)
      --subnet <CIDR>         Authorized LAN IPv4 CIDR (default: auto-detected from default NIC)
      --hostname <name>       Optional RFC-1123 hostname update
      --mesh-name <name>      PigeonCoop mesh_name (default: braker-mesh)
      --force-wipe            Permit wiping pre-existing filesystems on --nvme-dev
      --rotate-secrets        Regenerate PigeonCoop DB/MQTT secrets even if config exists
  -n, --dry-run               Validate hardware/network checks and print plan without mutating disk
  -y, --yes                   Skip interactive confirmation prompt
  -h, --help                  Show this help message and exit
EOF
}

NVME_DEV=""
SINGLE_DRIVE="false"
LAB_SUBNET=""
NEW_HOSTNAME=""
MESH_NAME="braker-mesh"
FORCE_WIPE="false"
ROTATE_SECRETS="false"
DRY_RUN="false"
SKIP_CONFIRM="false"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --nvme-dev|--device)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '$1' requires a block device path."
            NVME_DEV="$2"
            shift 2
            ;;
        --nvme-dev=*|--device=*)
            NVME_DEV="${1#*=}"
            [[ -n "$NVME_DEV" ]] || log_fatal "Option '${1%%=*}=' requires a block device path."
            shift
            ;;
        --subnet)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--subnet' requires an IPv4 CIDR."
            LAB_SUBNET="$2"
            shift 2
            ;;
        --subnet=*)
            LAB_SUBNET="${1#*=}"
            [[ -n "$LAB_SUBNET" ]] || log_fatal "Option '--subnet=' requires an IPv4 CIDR."
            shift
            ;;
        --hostname)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--hostname' requires a hostname."
            NEW_HOSTNAME="$2"
            shift 2
            ;;
        --hostname=*)
            NEW_HOSTNAME="${1#*=}"
            [[ -n "$NEW_HOSTNAME" ]] || log_fatal "Option '--hostname=' requires a hostname."
            shift
            ;;
        --mesh-name)
            [[ -z "${2:-}" || "${2:-}" == -* ]] && log_fatal "Option '--mesh-name' requires a value."
            MESH_NAME="$2"
            shift 2
            ;;
        --mesh-name=*)
            MESH_NAME="${1#*=}"
            [[ -n "$MESH_NAME" ]] || log_fatal "Option '--mesh-name=' requires a value."
            shift
            ;;
        --single-drive)
            SINGLE_DRIVE="true"
            shift
            ;;
        --force-wipe)
            FORCE_WIPE="true"
            shift
            ;;
        --rotate-secrets)
            ROTATE_SECRETS="true"
            shift
            ;;
        -n|--dry-run)
            DRY_RUN="true"
            shift
            ;;
        -y|--yes)
            SKIP_CONFIRM="true"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            log_fatal "Unknown argument for 'init-payload': $1 (try --help)"
            ;;
    esac
done

if [[ "$(uname -s)" != "Linux" ]]; then
    log_fatal "'brakerrak init-payload' must be run on the target Linux appliance."
fi

if [[ $EUID -ne 0 && "$DRY_RUN" != "true" ]]; then
    log_fatal "'brakerrak init-payload' requires root privileges (run with sudo)."
fi

if [[ -n "$NEW_HOSTNAME" && ! "$NEW_HOSTNAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
    log_fatal "Invalid RFC-1123 hostname '${NEW_HOSTNAME}' (lowercase alphanumeric + hyphens)."
fi

if [[ ! "$MESH_NAME" =~ ^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$ ]]; then
    log_fatal "Invalid --mesh-name '${MESH_NAME}' (lowercase kebab-case required)."
fi

_detect_os_disk() {
    local root_src="" pk=""
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    if [[ -n "$root_src" && -b "$root_src" ]]; then
        pk="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
        if [[ -n "$pk" ]]; then
            printf '/dev/%s\n' "$pk"
            return 0
        fi
    fi
    printf ''
}

_detect_lan_cidr() {
    local nic="" addr_cidr=""
    nic="$(ip -4 route show default 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}' || true)"
    [[ -z "$nic" ]] && return 0
    addr_cidr="$(ip -4 -o addr show dev "$nic" scope global 2>/dev/null | awk '{print $4; exit}' || true)"
    [[ -z "$addr_cidr" ]] && return 0
    python3 - "$addr_cidr" <<'PY'
import ipaddress, sys
try:
    net = ipaddress.ip_interface(sys.argv[1]).network
    print(str(net))
except ValueError:
    pass
PY
}

_resolve_rvdk() {
    local cand
    for cand in "${RVDK_BIN:-}" /usr/local/bin/rvdk /usr/bin/rvdk "${RVDK_ENGINE_DIR:-/usr/local/share/rvdk/engine}/bootstrap.sh"; do
        if [[ -n "$cand" && -x "$cand" ]]; then
            printf '%s\n' "$cand"
            return 0
        fi
    done
    command -v rvdk 2>/dev/null || true
}

OS_DISK="$(_detect_os_disk)"

if [[ "$SINGLE_DRIVE" != "true" && -z "$NVME_DEV" ]]; then
    CANDIDATES=()
    for dev in /dev/nvme*n1; do
        [[ -b "$dev" ]] || continue
        [[ -n "$OS_DISK" && "$dev" == "$OS_DISK" ]] && continue
        CANDIDATES+=("$dev")
    done
    if (( ${#CANDIDATES[@]} == 0 )); then
        if grep -q '/srv/nfs_vault' /etc/ganesha/ganesha-blackdrive.conf.tmpl /etc/ganesha/ganesha-blackdrive.conf 2>/dev/null; then
            SINGLE_DRIVE="true"
        else
            log_fatal "No spare non-OS NVMe drive detected (OS disk: ${OS_DISK:-unknown}). Install a dedicated payload NVMe or pass --nvme-dev <device>."
        fi
    elif (( ${#CANDIDATES[@]} == 1 )); then
        NVME_DEV="${CANDIDATES[0]}"
    else
        log_fatal "Multiple candidate NVMe drives detected (${CANDIDATES[*]}). Pass --nvme-dev <device> explicitly."
    fi
fi

if [[ "$SINGLE_DRIVE" == "true" ]]; then
    [[ -z "$NVME_DEV" ]] || log_fatal "Cannot combine --single-drive with --nvme-dev."
    NVME_DEV="${OS_DISK:-/dev/nvme0n1}"
else
    if [[ ! -b "$NVME_DEV" ]]; then
        log_fatal "Target payload device not found or not a block device: ${NVME_DEV}"
    fi

    if [[ -n "$OS_DISK" && "$NVME_DEV" == "$OS_DISK" ]]; then
        log_fatal "Safety Interlock: refusing to format active OS boot drive (${NVME_DEV})."
    fi

    # Hard-block any device backing active root/boot/swap mounts (unless already mounted at /mnt/nvme_pgdata or /mnt/nfs_vault)
    while IFS= read -r mnt_line; do
        [[ -n "$mnt_line" ]] || continue
        case "$mnt_line" in
            /|/boot|/boot/efi|"[SWAP]")
                log_fatal "Safety Interlock: ${NVME_DEV} backs critical system mount '${mnt_line}'. Aborting!"
                ;;
        esac
    done < <(lsblk -nrpo MOUNTPOINTS "$NVME_DEV" 2>/dev/null || lsblk -nrpo MOUNTPOINT "$NVME_DEV" 2>/dev/null || true)
fi

if [[ -z "$LAB_SUBNET" ]]; then
    LAB_SUBNET="$(_detect_lan_cidr || true)"
    [[ -z "$LAB_SUBNET" ]] && LAB_SUBNET="127.0.0.1/32"
fi

if ! python3 - "$LAB_SUBNET" <<'PY' >/dev/null 2>&1
import ipaddress, sys
ipaddress.ip_network(sys.argv[1], strict=False)
PY
then
    log_fatal "Invalid IPv4 CIDR for --subnet: '${LAB_SUBNET}'"
fi

RVDK_CMD="$(_resolve_rvdk)"
if [[ "$SINGLE_DRIVE" != "true" && -z "$RVDK_CMD" ]]; then
    log_fatal "RVDK CLI not found; install RVDK first before running init-payload."
fi

ACTIVE_HOSTNAME="${NEW_HOSTNAME:-$(hostname -s 2>/dev/null || echo brakerbox-titan)}"

# Detect pure-PostgreSQL Slonik or pure-NFS Ganesha editions from node.env
NODE_ENV_PRE="${BRAKERRAK_NODE_ENV:-/etc/brakerrak/node.env}"
APPLIANCE_EDITION=""
APPLIANCE_ENABLE_PG="true"
APPLIANCE_ENABLE_NFS="true"
if [[ -r "$NODE_ENV_PRE" ]]; then
    APPLIANCE_EDITION="$(awk -F= '/^BRAKERRAK_EDITION=/ {gsub(/["'\''[:space:]]/, "", $2); print tolower($2); exit}' "$NODE_ENV_PRE" 2>/dev/null || true)"
    _raw_pg="$(awk -F= '/^ENABLE_POSTGRES=/ {gsub(/["'\''[:space:]]/, "", $2); print tolower($2); exit}' "$NODE_ENV_PRE" 2>/dev/null || true)"
    [[ -n "$_raw_pg" ]] && APPLIANCE_ENABLE_PG="$_raw_pg"
    _raw_nfs="$(awk -F= '/^ENABLE_NFS_SERVER=/ {gsub(/["'\''[:space:]]/, "", $2); print tolower($2); exit}' "$NODE_ENV_PRE" 2>/dev/null || true)"
    [[ -n "$_raw_nfs" ]] && APPLIANCE_ENABLE_NFS="$_raw_nfs"
fi
PURE_POSTGRES_MODE="false"
PURE_NFS_MODE="false"
if [[ "$APPLIANCE_EDITION" == "slonik18" || "$APPLIANCE_EDITION" == "slonik19" || "$APPLIANCE_EDITION" == "slonik" || ( "$APPLIANCE_ENABLE_PG" == "true" && "$APPLIANCE_ENABLE_NFS" == "false" ) ]]; then
    PURE_POSTGRES_MODE="true"
elif [[ "$APPLIANCE_EDITION" == "ganesha" || ( "$APPLIANCE_ENABLE_PG" == "false" && "$APPLIANCE_ENABLE_NFS" == "true" ) ]]; then
    PURE_NFS_MODE="true"
fi

PG_MAJOR="18"
if [[ "$APPLIANCE_EDITION" == "slonik19" || "$APPLIANCE_EDITION" == "slonik" ]]; then
    PG_MAJOR="19"
elif [[ "$APPLIANCE_EDITION" == "slonik18" ]]; then
    PG_MAJOR="18"
elif [[ -d /etc/postgresql/19 || -d /usr/lib/postgresql/19 ]] && [[ ! -d /usr/lib/postgresql/18 ]]; then
    PG_MAJOR="19"
fi
PG_VER_LABEL="PostgreSQL 18.7 io_uring"
[[ "$PG_MAJOR" == "19" ]] && PG_VER_LABEL="PostgreSQL 19.0"
SLONIK_TUNE_HINT="slonik18"
[[ "$PG_MAJOR" == "19" ]] && SLONIK_TUNE_HINT="slonik"

PURE_NFS_FS="btrfs"
PURE_NFS_FS_LABEL="Btrfs"
if [[ "$PURE_NFS_MODE" == "true" ]]; then
    if [[ -f /etc/ganesha/ganesha-rv2-ganesha.conf.tmpl || -f /etc/ganesha/ganesha-rv2-ganesha.conf ]]; then
        PURE_NFS_FS="xfs"
        PURE_NFS_FS_LABEL="XFS"
    elif [[ -r /proc/device-tree/model ]] && grep -qiE 'orangepi.*rv2|ky.*x1.*rv2|spacemit.*k1' <<< "$(tr -cd '[:print:]' < /proc/device-tree/model 2>/dev/null || true)"; then
        PURE_NFS_FS="xfs"
        PURE_NFS_FS_LABEL="XFS"
    fi
fi

log_brak "BrakerBox Payload Initialization Plan:"
log_brak "  OS Boot Disk : ${OS_DISK:-unknown} (protected)"
if [[ "$SINGLE_DRIVE" == "true" ]]; then
    log_brak "  Storage Mode : Single-NVMe BlackDrive (/var/lib/postgresql/18/main + /srv/nfs_vault)"
elif [[ "$PURE_POSTGRES_MODE" == "true" ]]; then
    log_brak "  Payload NVMe : ${NVME_DEV} -> 4Kn Single-LV Slonik (vg_braker: 85%VG /mnt/nvme_pgdata + 15%VG elastic reserve)"
elif [[ "$PURE_NFS_MODE" == "true" ]]; then
    log_brak "  Payload NVMe : ${NVME_DEV} -> 4Kn Single-LV Ganesha (vg_braker: 85%VG ${PURE_NFS_FS_LABEL} /mnt/nfs_vault + 15%VG elastic reserve)"
else
    log_brak "  Payload NVMe : ${NVME_DEV} -> 4Kn Dual-LVM (vg_braker: 45% XFS /mnt/nvme_pgdata + 30% Btrfs /mnt/nfs_vault)"
fi
log_brak "  LAN CIDR     : ${LAB_SUBNET}"
log_brak "  Hostname     : ${ACTIVE_HOSTNAME}"
if [[ "$PURE_POSTGRES_MODE" == "true" ]]; then
    log_brak "  Services     : Pure ${PG_VER_LABEL} (NFS-Ganesha & PigeonCoop disabled)"
elif [[ "$PURE_NFS_MODE" == "true" ]]; then
    log_brak "  Services     : Pure NFS-Ganesha TCP :2049 (PostgreSQL, MQTT & PigeonCoop disabled)"
else
    log_brak "  PigeonCoop   : mesh=${MESH_NAME}, node_id=${ACTIVE_HOSTNAME}, rotate_secrets=${ROTATE_SECRETS}"
fi

if [[ "$DRY_RUN" == "true" ]]; then
    log_ok "[DRY-RUN] All payload safety interlocks passed; zero disk or service mutations performed."
    exit 0
fi

if [[ "$SKIP_CONFIRM" != "true" ]]; then
    if [[ ! -t 0 ]]; then
        log_fatal "Non-interactive shell detected. Pass --yes to confirm payload initialization."
    fi
    if [[ "$SINGLE_DRIVE" == "true" ]]; then
        printf "\nType 'YES' to initialize local single-NVMe BlackDrive PG18 + NFS-Ganesha + PigeonCoop services: "
    elif [[ "$PURE_POSTGRES_MODE" == "true" ]]; then
        printf "\nType 'YES' to initialize %s as BrakerBox 4Kn Single-LV Slonik (Pure PG%s) payload storage: " "$NVME_DEV" "$PG_MAJOR"
    elif [[ "$PURE_NFS_MODE" == "true" ]]; then
        printf "\nType 'YES' to initialize %s as BrakerBox 4Kn Single-LV Ganesha (Pure NFSv4.2 %s) payload storage: " "$NVME_DEV" "$PURE_NFS_FS_LABEL"
    else
        printf "\nType 'YES' to initialize %s as BrakerBox 4Kn Dual-LVM payload storage: " "$NVME_DEV"
    fi
    read -r _reply
    [[ "$_reply" == "YES" ]] || log_fatal "Aborted by operator."
fi

# 1. Optional hostname convergence
if [[ -n "$NEW_HOSTNAME" ]]; then
    if command -v hostnamectl >/dev/null 2>&1; then
        hostnamectl set-hostname "$NEW_HOSTNAME"
    else
        printf '%s\n' "$NEW_HOSTNAME" > /etc/hostname
        hostname "$NEW_HOSTNAME" || true
    fi
    if grep -qE '^127\.0\.1\.1[[:space:]]' /etc/hosts 2>/dev/null; then
        sed -i -E "s|^127\.0\.1\.1[[:space:]].*|127.0.1.1\t${NEW_HOSTNAME}|" /etc/hosts
    else
        printf '127.0.1.1\t%s\n' "$NEW_HOSTNAME" >> /etc/hosts
    fi
    log_ok "Set hostname to ${NEW_HOSTNAME}"
fi

# 2. Persist updated node.env values
NODE_ENV_FILE="${BRAKERRAK_NODE_ENV:-/etc/brakerrak/node.env}"
if [[ -f "$NODE_ENV_FILE" ]]; then
    python3 - "$NODE_ENV_FILE" "$NVME_DEV" "$LAB_SUBNET" "$ACTIVE_HOSTNAME" <<'PY'
import pathlib, re, sys

env_path = pathlib.Path(sys.argv[1])
updates = {
    "NVME_DEV": sys.argv[2],
    "LAB_SUBNET": sys.argv[3],
    "TARGET_HOSTNAME": sys.argv[4],
}
lines = env_path.read_text(encoding="utf-8").splitlines()
seen = set()
out = []
for line in lines:
    matched = False
    for key, val in updates.items():
        if re.match(rf"^\s*{re.escape(key)}\s*=", line):
            out.append(f'{key}="{val}"')
            seen.add(key)
            matched = True
            break
    if not matched:
        out.append(line)
for key, val in updates.items():
    if key not in seen:
        out.append(f'{key}="{val}"')
env_path.write_text("\n".join(out) + "\n", encoding="utf-8")
PY
    log_ok "Updated ${NODE_ENV_FILE}"
fi

# 3. Provision 4Kn LVM via RVDK (Single-LV for Slonik pure-PG, Dual-LVM for broker, or single-NVMe paths)
if [[ "$SINGLE_DRIVE" == "true" ]]; then
    install -d -m 0750 -o postgres -g postgres /var/lib/postgresql /var/lib/postgresql/18
    install -d -m 0775 /srv/nfs_vault
    log_ok "Prepared single-NVMe BlackDrive payload directories (/var/lib/postgresql/18/main + /srv/nfs_vault)"
elif [[ "$PURE_POSTGRES_MODE" == "true" ]]; then
    if mountpoint -q /mnt/nvme_pgdata 2>/dev/null && [[ "$FORCE_WIPE" != "true" ]]; then
        log_skip "Single-LV Slonik payload mount (/mnt/nvme_pgdata) already active."
    else
        NVME_ARGS=(
            mods/nvme-4kn
            --device "$NVME_DEV"
            --vg vg_braker
            --lv lv_pgdata
            --label PGDATA_NVME
            --mount /mnt/nvme_pgdata
            --pct 85%VG
        )
        if [[ "$FORCE_WIPE" == "true" ]]; then
            NVME_ARGS+=(--force-wipe --yes)
        fi
        "$RVDK_CMD" "${NVME_ARGS[@]}"
        log_ok "Provisioned 4Kn Single-LV Slonik payload storage on ${NVME_DEV}"
    fi
elif [[ "$PURE_NFS_MODE" == "true" ]]; then
    if mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$FORCE_WIPE" != "true" ]]; then
        log_skip "Single-LV Ganesha payload mount (/mnt/nfs_vault) already active."
    else
        NVME_ARGS=(
            mods/nvme-4kn
            --device "$NVME_DEV"
            --vg vg_braker
            --lv lv_nfsvault
            --label NFS_VAULT
            --mount /mnt/nfs_vault
            --fs "$PURE_NFS_FS"
            --pct 85%VG
        )
        if [[ "$FORCE_WIPE" == "true" ]]; then
            NVME_ARGS+=(--force-wipe --yes)
        fi
        "$RVDK_CMD" "${NVME_ARGS[@]}"
        log_ok "Provisioned 4Kn Single-LV Ganesha ${PURE_NFS_FS_LABEL} payload storage on ${NVME_DEV}"
    fi
elif mountpoint -q /mnt/nvme_pgdata 2>/dev/null && mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ "$FORCE_WIPE" != "true" ]]; then
    log_skip "Dual-LVM payload mounts (/mnt/nvme_pgdata + /mnt/nfs_vault) already active."
else
    NVME_ARGS=(
        mods/nvme-4kn
        --device "$NVME_DEV"
        --vg vg_braker
        --lv lv_pgdata
        --label PGDATA_NVME
        --mount /mnt/nvme_pgdata
        --with-nfs-lv
        --nfs-mount /mnt/nfs_vault
        --nfs-lv lv_nfsvault
        --nfs-label NFS_VAULT
        --primary-pct 45%VG
        --secondary-pct 30%VG
    )
    if [[ "$FORCE_WIPE" == "true" ]]; then
        NVME_ARGS+=(--force-wipe --yes)
    fi
    "$RVDK_CMD" "${NVME_ARGS[@]}"
    log_ok "Provisioned 4Kn Dual-LVM payload storage on ${NVME_DEV}"
fi

# 4. Initialize fresh PostgreSQL cluster (skipped on pure-NFS Ganesha builds)
if [[ "$PURE_NFS_MODE" != "true" ]]; then
    if [[ "$SINGLE_DRIVE" == "true" ]]; then
        PG_DATA_DIR="/var/lib/postgresql/${PG_MAJOR}/main"
    else
        PG_DATA_DIR="/mnt/nvme_pgdata/postgresql/${PG_MAJOR}/main"
    fi
    if [[ -f "${PG_DATA_DIR}/PG_VERSION" ]]; then
        log_skip "PostgreSQL ${PG_MAJOR} cluster already initialized at ${PG_DATA_DIR}."
    else
        install -d -m 0750 -o postgres -g postgres "$(dirname "$PG_DATA_DIR")"
        if command -v pg_dropcluster >/dev/null 2>&1 && [[ -d "/etc/postgresql/${PG_MAJOR}/main" ]]; then
            # Preserve BlackDrive/BiDrive/Slonik drop-in tuning files across fresh cluster creation
            _pg_conf_bak="$(mktemp -d /tmp/brak-pgconf.XXXXXX)"
            if [[ -d "/etc/postgresql/${PG_MAJOR}/main/conf.d" ]]; then
                cp -a "/etc/postgresql/${PG_MAJOR}/main/conf.d/." "${_pg_conf_bak}/" 2>/dev/null || true
            fi
            pg_dropcluster --stop "$PG_MAJOR" main >/dev/null 2>&1 || true
            pg_createcluster "$PG_MAJOR" main -d "$PG_DATA_DIR" --start-conf auto
            mkdir -p "/etc/postgresql/${PG_MAJOR}/main/conf.d"
            cp -a "${_pg_conf_bak}/." "/etc/postgresql/${PG_MAJOR}/main/conf.d/" 2>/dev/null || true
            chown -R postgres:postgres "/etc/postgresql/${PG_MAJOR}/main/conf.d"
            rm -rf "$_pg_conf_bak"
        elif command -v pg_createcluster >/dev/null 2>&1; then
            pg_createcluster "$PG_MAJOR" main -d "$PG_DATA_DIR" --start-conf auto
        else
            log_fatal "pg_createcluster not found; ensure PostgreSQL ${PG_MAJOR} is installed."
        fi
        log_ok "Initialized fresh PostgreSQL ${PG_MAJOR} cluster at ${PG_DATA_DIR}"
    fi

    PG_HBA="/etc/postgresql/${PG_MAJOR}/main/pg_hba.conf"
    if [[ -f "$PG_HBA" && "$LAB_SUBNET" != "127.0.0.1/32" ]]; then
        sed -i '/# BRAKERRAK-MANAGED-CIDR$/d' "$PG_HBA"
        printf 'host\tall\t\tall\t\t%s\t\tscram-sha-256 # BRAKERRAK-MANAGED-CIDR\n' "$LAB_SUBNET" >> "$PG_HBA"
        chown postgres:postgres "$PG_HBA"
        chmod 0640 "$PG_HBA"
    fi

    systemctl enable --now "postgresql@${PG_MAJOR}-main" postgresql.service
    log_ok "Started postgresql@${PG_MAJOR}-main & postgresql.service"
fi

# 5. Configure NFS-Ganesha LAN export & start (skipped on pure-PostgreSQL Slonik builds)
if [[ "$PURE_POSTGRES_MODE" != "true" ]]; then
    if [[ "$SINGLE_DRIVE" == "true" && ( -f /etc/ganesha/ganesha-blackdrive.conf.tmpl || -f /etc/ganesha/ganesha-blackdrive.conf ) ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-blackdrive.conf"
        GANESHA_EXPORT_DIR="/srv/nfs_vault"
    elif [[ -f /etc/ganesha/ganesha-p550-ganesha.conf.tmpl || -f /etc/ganesha/ganesha-p550-ganesha.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-p550-ganesha.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    elif [[ -f /etc/ganesha/ganesha-rv2-ganesha.conf.tmpl || -f /etc/ganesha/ganesha-rv2-ganesha.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-rv2-ganesha.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    elif [[ -f /etc/ganesha/ganesha-vf2-ganesha.conf.tmpl || -f /etc/ganesha/ganesha-vf2-ganesha.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-vf2-ganesha.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    elif [[ -f /etc/ganesha/ganesha-blackvault.conf.tmpl || -f /etc/ganesha/ganesha-blackvault.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-blackvault.conf"
        GANESHA_EXPORT_DIR="/mnt/warm_vault"
    elif [[ -f /etc/ganesha/ganesha-inferbase.conf.tmpl || -f /etc/ganesha/ganesha-inferbase.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-inferbase.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    elif [[ -f /etc/ganesha/ganesha-blackdrive.conf.tmpl || -f /etc/ganesha/ganesha-blackdrive.conf ]]; then
        GANESHA_CONF="/etc/ganesha/ganesha-blackdrive.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    else
        GANESHA_CONF="/etc/ganesha/ganesha.conf"
        GANESHA_EXPORT_DIR="/mnt/nfs_vault"
    fi
    GANESHA_CLIENTS="$LAB_SUBNET"
    if [[ ( "$GANESHA_CONF" == "/etc/ganesha/ganesha-inferbase.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-blackdrive.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-blackvault.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-p550-ganesha.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-vf2-ganesha.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-rv2-ganesha.conf" ) && "$LAB_SUBNET" != "127.0.0.1/32" && "$LAB_SUBNET" != "127.0.0.1" ]]; then
        GANESHA_CLIENTS="${LAB_SUBNET}, 127.0.0.1"
    fi
    for _gc in "$GANESHA_CONF" /etc/ganesha/ganesha.conf; do
        if [[ -f "${_gc}.tmpl" ]]; then
            sed "s|__BRAKERRAK_LAN_CIDR__|${GANESHA_CLIENTS}|g" "${_gc}.tmpl" > "$_gc"
            chmod 0644 "$_gc"
        elif [[ -f "$_gc" && "$_gc" == "$GANESHA_CONF" ]]; then
            sed -i -E "s|(Clients[[:space:]]*=[[:space:]]*)[^;]+;|\1${GANESHA_CLIENTS};|" "$_gc"
        fi
    done
    if [[ "$GANESHA_CONF" == "/etc/ganesha/ganesha-vf2-ganesha.conf" || "$GANESHA_CONF" == "/etc/ganesha/ganesha-p550-ganesha.conf" ]] \
       && mountpoint -q "$GANESHA_EXPORT_DIR" 2>/dev/null \
       && [[ "$(findmnt -no FSTYPE "$GANESHA_EXPORT_DIR" 2>/dev/null || true)" == "btrfs" ]]; then
        mount -o remount,compress=lzo,noatime "$GANESHA_EXPORT_DIR" 2>/dev/null || true
    fi
    if systemctl list-unit-files nfs-ganesha.service >/dev/null 2>&1; then
        install -d -m 0775 "$GANESHA_EXPORT_DIR"
        systemctl enable --now nfs-ganesha.service
        systemctl restart nfs-ganesha.service 2>/dev/null || true
        log_ok "Started nfs-ganesha.service (${GANESHA_CONF}, Clients=${GANESHA_CLIENTS})"
    fi
    if [[ "$PURE_NFS_MODE" == "true" ]]; then
        for _gt_svc in brakerbox-p550-ganesha-tune.service brakerbox-rv2-ganesha-tune.service brakerbox-vf2-ganesha-tune.service; do
            if systemctl list-unit-files "$_gt_svc" >/dev/null 2>&1; then
                systemctl restart "$_gt_svc" 2>/dev/null || true
            fi
        done
    fi
fi

# 6. Provision fresh cryptographic PigeonCoop credentials & schema (skipped on pure-PG Slonik & pure-NFS Ganesha)
COOP_BIN="/usr/local/bin/pigeoncoop"
COOP_CONF="/etc/pigeoncoop/pigeoncoop.toml"
COOP_TMPL="/etc/pigeoncoop/pigeoncoop.toml.tmpl"
PIGEONS_ROOT_CONF="/root/.config/pigeons/pigeons.toml"
if [[ "$PURE_POSTGRES_MODE" != "true" && "$PURE_NFS_MODE" != "true" && -x "$COOP_BIN" ]]; then
    if [[ -f "$COOP_CONF" && "$ROTATE_SECRETS" != "true" ]]; then
        log_skip "PigeonCoop configuration already exists (${COOP_CONF}); pass --rotate-secrets to regenerate."
    else
        ADMIN_PASS="$(openssl rand -hex 24)"
        INGEST_PASS="$(openssl rand -hex 24)"
        RO_PASS="$(openssl rand -hex 24)"
        MATH_PASS="$(openssl rand -hex 24)"
        MQTT_ADMIN_PASS="$(openssl rand -hex 24)"
        MQTT_EDGE_PASS="$(openssl rand -hex 24)"

        su - postgres -c "psql -v ON_ERROR_STOP=1 -c \"DO \\\$\\\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pigeoncoop_admin') THEN CREATE ROLE pigeoncoop_admin LOGIN SUPERUSER; END IF; END \\\$\\\$; ALTER ROLE pigeoncoop_admin WITH LOGIN SUPERUSER PASSWORD '${ADMIN_PASS}';\""
        su - postgres -c "psql -v ON_ERROR_STOP=1 -tc \"SELECT 1 FROM pg_database WHERE datname = 'pigeons_ctd'\" | grep -q 1 || createdb -O pigeoncoop_admin pigeons_ctd"
        su - postgres -c "psql -v ON_ERROR_STOP=1 -c \"ALTER DATABASE pigeons_ctd OWNER TO pigeoncoop_admin;\""
        su - postgres -c "psql -v ON_ERROR_STOP=1 -d pigeons_ctd -c \"DO \\\$\\\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='ctd_ingestor') THEN CREATE ROLE ctd_ingestor LOGIN; END IF; END \\\$\\\$; ALTER ROLE ctd_ingestor WITH PASSWORD '${INGEST_PASS}';\""
        su - postgres -c "psql -v ON_ERROR_STOP=1 -d pigeons_ctd -c \"DO \\\$\\\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='pigeoncare_ro') THEN CREATE ROLE pigeoncare_ro LOGIN; END IF; END \\\$\\\$; ALTER ROLE pigeoncare_ro WITH PASSWORD '${RO_PASS}';\""
        su - postgres -c "psql -v ON_ERROR_STOP=1 -d pigeons_ctd -c \"DO \\\$\\\$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='usr_pigeonmath') THEN CREATE ROLE usr_pigeonmath LOGIN; END IF; END \\\$\\\$; ALTER ROLE usr_pigeonmath WITH PASSWORD '${MATH_PASS}';\""

        COOP_GROUP="root"
        COOP_MODE="0600"
        if getent group pigeoncoop >/dev/null 2>&1; then
            COOP_GROUP="pigeoncoop"
            COOP_MODE="0640"
        fi
        install -d -m 0750 -o root -g "$COOP_GROUP" /etc/pigeoncoop
        if getent passwd pigeoncoop >/dev/null 2>&1; then
            install -d -m 0750 -o pigeoncoop -g "$COOP_GROUP" /var/lib/pigeoncoop
        fi
        if [[ -f "$COOP_TMPL" ]]; then
            python3 - "$COOP_TMPL" "$COOP_CONF" "$MESH_NAME" "$ACTIVE_HOSTNAME" "$INGEST_PASS" "$MQTT_ADMIN_PASS" "$MQTT_EDGE_PASS" <<'PY'
import pathlib, sys
tmpl = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
repl = {
    "__MESH_NAME__": sys.argv[3],
    "__NODE_ID__": sys.argv[4],
    "__INGEST_PASSWORD__": sys.argv[5],
    "__MQTT_ADMIN_PASSWORD__": sys.argv[6],
    "__MQTT_EDGE_PASSWORD__": sys.argv[7],
}
for k, v in repl.items():
    tmpl = tmpl.replace(k, v)
out = pathlib.Path(sys.argv[2])
out.write_text(tmpl, encoding="utf-8")
PY
        else
            cat > "$COOP_CONF" <<EOF
mesh_name      = "${MESH_NAME}"
node_id        = "${ACTIVE_HOSTNAME}"
tags           = ["coop", "databroker", "riscv64", "bidrive"]
self_observe   = true
poll_interval  = "5s"
spool_capacity = 10000

[mqtt]
mode          = "embedded"
listen        = "0.0.0.0:1883"
url           = "tcp://127.0.0.1:1883"
username      = "coop_admin"
password      = "${MQTT_ADMIN_PASS}"
edge_username = "edge_pigeoneer"
edge_password = "${MQTT_EDGE_PASS}"

[database]
url       = "postgres://ctd_ingestor:${INGEST_PASS}@127.0.0.1:5432/pigeons_ctd"
max_conns = 32
min_conns = 4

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
        fi
        chmod "$COOP_MODE" "$COOP_CONF"
        chown "root:${COOP_GROUP}" "$COOP_CONF"

        install -d -m 0700 /root/.config/pigeons
        cat > "$PIGEONS_ROOT_CONF" <<EOF
# Managed by BrakerRak (init-payload) — root-only Pigeons control-plane config
broker_url            = "tcp://127.0.0.1:1883"
database_url          = "postgres://pigeoncoop_admin:${ADMIN_PASS}@127.0.0.1:5432/pigeons_ctd"
readonly_database_url = "postgres://pigeoncare_ro:${RO_PASS}@127.0.0.1:5432/pigeons_ctd"
math_database_url     = "postgres://usr_pigeonmath:${MATH_PASS}@127.0.0.1:5432/pigeons_ctd"
operator              = "root"

[mqtt]
username = "coop_admin"
password = "${MQTT_ADMIN_PASS}"
EOF
        chmod 0600 "$PIGEONS_ROOT_CONF"
        chown root:root "$PIGEONS_ROOT_CONF"

        if command -v pigeons >/dev/null 2>&1; then
            pigeons coop migrate --config "$PIGEONS_ROOT_CONF"
            pigeons coop provision-roles --config "$PIGEONS_ROOT_CONF" \
                --ingest-password "$INGEST_PASS" \
                --readonly-password "$RO_PASS" \
                --math-password "$MATH_PASS"
        fi
        log_ok "Generated fresh PigeonCoop credentials in ${COOP_CONF} (${COOP_MODE} root:${COOP_GROUP}) & ${PIGEONS_ROOT_CONF} (0600)"
    fi

    if [[ -f "$COOP_CONF" ]] && getent group pigeoncoop >/dev/null 2>&1; then
        chown root:pigeoncoop /etc/pigeoncoop "$COOP_CONF"
        chmod 0750 /etc/pigeoncoop
        chmod 0640 "$COOP_CONF"
        if getent passwd pigeoncoop >/dev/null 2>&1; then
            install -d -m 0750 -o pigeoncoop -g pigeoncoop /var/lib/pigeoncoop
        fi
    fi

    if systemctl list-unit-files pigeoncoop.service >/dev/null 2>&1; then
        # Prevent TCP :1883 collision with standalone mosquitto when embedded PigeonCoop broker binds :1883
        if [[ -f "$COOP_CONF" ]] && grep -qE '^\s*listen\s*=\s*"[^"]*:1883"' "$COOP_CONF" 2>/dev/null; then
            if systemctl is-active --quiet mosquitto.service 2>/dev/null || systemctl is-enabled --quiet mosquitto.service 2>/dev/null; then
                systemctl disable --now mosquitto.service 2>/dev/null || true
            fi
        fi
        systemctl enable --now pigeoncoop.service
        systemctl restart pigeoncoop.service 2>/dev/null || true
        log_ok "Started pigeoncoop.service"
    fi
fi

rm -f /etc/update-motd.d/99-brakerbox-payload-pending

log_ok "BrakerBox payload initialization complete."
printf "\nNext recommended steps:\n"
printf "  1. Verify Day-1 readiness: sudo brakerrak ort --stage day1-post-forge\n"
if [[ "$PURE_POSTGRES_MODE" == "true" ]]; then
    printf "  2. Verify Edition DeepTune: sudo brakerrak deeptune --role brakerbox --tune %s status\n" "$SLONIK_TUNE_HINT"
elif [[ "$PURE_NFS_MODE" == "true" ]]; then
    printf "  2. Verify Edition DeepTune: sudo brakerrak deeptune --role brakerbox --tune ganesha status\n"
    printf "  3. Mount from any LAN client: sudo mount -t nfs4 -o vers=4.2,proto=tcp,nconnect=4,rsize=1048576,wsize=1048576 <node-ip>:/mnt/nfs_vault /mnt/vault\n"
else
    printf "  2. Inspect PigeonCoop credentials (root-only): sudo cat /etc/pigeoncoop/pigeoncoop.toml\n"
fi
