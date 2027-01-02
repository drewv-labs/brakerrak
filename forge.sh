#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Config-Driven RVDK Harness & CLI (`brakerrak`)
# Path: brakerrak/forge.sh
#
# Usage (Remote Curl Bootstrap):
#   curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role brakerbox --hostname brakerbox-vf2
#   curl -fsSL https://brakerrak.dev/forge.sh | sudo bash -s -- --role devbox
#
# Usage (Local CLI after bootstrap or install-cli.sh):
#   sudo brakerrak [forge] [--role brakerbox|babbagebox|blaisebox|thingbox|devbox|mulebox] [--target <board>] [--media <nvme|sd>] [--stage-dir <dir>] [--hostname <name>] [--with-pg|--no-pg] [--nfs-kernel|--nfs-ganesha|--nfs-auto] [--tune base|data|iot|ai|ai:blackhole|ai:hailo|ai:gpu|ai:native] [--no-deeptune] [--with-tailscale] [--tailscale-authkey-file <path>] [--no-apt-update] [--force-rebuild-pg] [--noprogbar]
#   sudo brakerrak deeptune [--role brakerbox|babbagebox|blaisebox|thingbox|devbox|mulebox] [--tune base|data|iot|ai|ai:blackhole|ai:hailo|ai:gpu|ai:native]
#   sudo brakerrak storage [status|grow-psql|grow-nfs|shrink-nfs|autotune] [--gb <N>|--mb <N>]
#   sudo brakerrak cpugov [eco|perf|status] [--persist|--ephemeral] [--json]
#   sudo brakerrak mirrors [status|probe] [--first-boot]
#   sudo brakerrak ort [--stage day0-pre-forge|day1-post-forge] [--telemetry-json <path>|--serial-port <dev>]
#   sudo brakerrak bench [seed|showdown|analyze] [args...]
#   sudo brakerrak verify [--role brakerbox|babbagebox|blaisebox|thingbox|devbox|mulebox] [--tune <profile>] [--force-rebuild-pg] [--noprogbar]
#   sudo brakerrak reset --confirm-destroy [--keep-pg-cache] [--skip-raid-wipe] [--purge-config]
#   brakerrak flash <build> <medium> <disk> [options]
#   sudo brakerrak build-image [--source-dev <dev>|--source-img <img.raw>|--audit-only <path>]
#   sudo brakerrak init-payload [--nvme-dev <dev>] [--subnet <CIDR>] [--hostname <name>]
#   brakerrak branch
#   sudo brakerrak update [--force] [--skip-rvdk]
# ==============================================================================

# Ensure compatibility when invoked via `zsh` or `bash`
if [[ -n "${ZSH_VERSION:-}" ]]; then
    emulate -L ksh
    setopt PIPE_FAIL ERR_RETURN NO_UNSET
else
    set -Eeuo pipefail
fi

if [[ -n "${BASH_SOURCE[0]:-}" ]]; then
    SCRIPT_SELF="${BASH_SOURCE[0]}"
elif [[ -n "${ZSH_VERSION:-}" && "${0:-}" != "zsh" && "${0:-}" != "-zsh" && -f "${0:-}" ]]; then
    SCRIPT_SELF="$0"
else
    SCRIPT_SELF=""
fi

if [[ -n "$SCRIPT_SELF" ]]; then
    SCRIPT_REAL="$(readlink -f "$SCRIPT_SELF" 2>/dev/null || realpath "$SCRIPT_SELF" 2>/dev/null || echo "$SCRIPT_SELF")"
    CANDIDATE_ROOT="$(cd "$(dirname "$SCRIPT_REAL")" && pwd)"
else
    CANDIDATE_ROOT=""
fi

print_usage() {
    cat <<'EOF'
Usage: sudo brakerrak [subcommand] [options]

Subcommands:
  forge (default)                     Converge OS/BSP, 4Kn NVMe, PG18, MQTT, NFSv4 & role services
  deeptune [--role <r>] [--tune <t>]  Apply role-mapped RVDK DeepTune or BrakerRak Edition (`--list` | `status`)
  storage [status|grow-psql|grow-nfs|shrink-nfs|autotune]
                                      Manage Dual-LVM elastic pool via RVDK
  cpugov [eco|perf|status] [options]  Toggle CPU clock governor via RVDK (`eco`=schedutil/dynamic, `perf`=performance)
  mirrors [status|probe] [options]    Inspect or re-probe fastest signed HTTPS package mirrors via RVDK
  ort [--stage <tag>] [--out-dir <d>] Capture read-only Day-0/Day-1 ORT & CTD provenance snapshot
  bench [seed|showdown|analyze]       Run PG18 io_uring torture benchmarks & PyArrow telemetry analysis
  verify [forge-options]              Run end-to-end convergence & Pass-2 idempotency harness
  reset --confirm-destroy [options]   Roll back NVMe to factory 512e & Day-0 state
  flash [list|<build> <medium> <disk>] Flash BrakerRak appliance images via RVDK host flasher
  build-image [options]               Capture, sysprep, shrink & audit appliance images locally
  init-payload [options]              Activate 4Kn NVMe Dual-LVM, PG18 & PigeonCoop on flashed image
  branch                              Print the short git commit hash of the active BrakerRak engine
  update [--force] [--skip-rvdk]      Pull latest RVDK + BrakerRak engine from GitHub
  ssh-install [dir] <user@host>       Push local BrakerRak engine over SSH & install CLI on target node

Forge Options (all value flags also accept --flag=value):
  --target <slug>                     Override silicon target (e.g. eswin-eic7700x, starfive-jh7110, espressif-esp32p4, amd64, arm64)
  --role <role>                       brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox
  --tune <profile|edition>            Generic: base | data | iot | ai | ai:blackhole | ai:hailo | ai:gpu | ai:native | native
                                      Editions: blackdrive | bidrive | blackvault | decanic | inferbase | slonik18 | slonik19 (alias: slonik) | ganesha |
                                      blackhole | hailohive | hailo8l | hailo8 | hailo10h | a100 | kyx1 |
                                      rockai | eswin20t (dispatches src/deeptune/{role}-{target}-{edition}.sh)
  --no-deeptune | --skip-deeptune     Skip automatic RVDK DeepTune during forge (--deeptune accepted for idempotency)
  --media <nvme|sd>                   Override target storage medium (default: nvme on riscv64, sd on riscv32)
  --stage-dir <dir>                   Host-assisted SD staging root (writes <dir>/config/node.env & ESP32-P4 artifacts)
  --hostname <name>                   Target RFC-1123 node hostname
  --user <username>                   Target admin POSIX user
  --prompt-password                   Always prompt for --user password on creation (default: auto if no SSH keys)
  --no-prompt-password                Keep --user password locked without prompting (alias: --lock-password)
  --subnet <CIDR>                     Authorized LAN CIDR (default: 10.0.0.0/24; empty "" preserved from node.env)
  --nvme-dev <device>                 Hot NVMe block device (default: /dev/nvme0n1)
  --mount-point <path>                Primary NVMe mountpoint (default: /mnt/nvme_pgdata)
  --nfs-mount <path>                  Dedicated Dual-LVM NFS mountpoint (default: /mnt/nfs_vault)
  --with-raid | --no-raid             Enable or disable USB/SATA Btrfs RAID 10 provisioning
  --with-pg | --no-pg                 Enable or disable PostgreSQL 18.7 (+ Sv39 HugePages reclamation on --no-pg)
  --with-mqtt | --no-mqtt             Enable or disable Eclipse Mosquitto broker
  --with-nfs | --no-nfs               Enable or disable NFSv4 vault exports
  --nfs-backend <ganesha|kernel|auto> Select NFSv4 backend (aliases: --nfs-ganesha, --nfs-kernel, --nfs-auto)
  --with-tailscale                    Install & configure Tailscale mesh VPN
  --tailscale-up | --tailscale-ssh    Run `tailscale up` / enable Tailscale SSH
  --tailscale-authkey-file <path>     Read Tailscale auth key from a 0600 file (or set TS_AUTHKEY env)
  --tailscale-routes <CIDRs>          Advertise subnet routes via Tailscale
  --tailscale-userspace               Force userspace networking for Tailscale
  --keep-mirrors                      Preserve existing APT/NTP/registry mirror configs (forwarded to RVDK Day-0)
  --reprobe-mirrors                   Force fresh parallel fastest-mirror probe (forwarded to RVDK Day-0)
  --no-apt-update                     Skip redundant apt-get update calls
  --force-wipe-nvme                   Force wipe/reformat hot NVMe block device
  --force-wipe-raid                   Force wipe/recreate declared Btrfs RAID arrays
  --force-rebuild-pg | --use-pkg-cache
                                      Compile PG18 from source vs prebuilt bundle cache
  --noprogbar                         Disable 2-row stacked VT100 progress bar
  --version                           Print BrakerRak engine version and exit
  -h, --help                          Show this help message and exit

Paths:
  Engine : /usr/local/share/brakerrak/engine (0755)
  Config : /etc/brakerrak/node.env (0640, root:$REAL_GRP; override via BRAKERRAK_NODE_ENV)
  Snaps  : ~/.brakerrak/snapshots (0750)
EOF
}

print_bench_help() {
    cat <<'EOF'
Usage:
  sudo brakerrak bench seed [options]      Seed deterministic PG18 I/O torture table
                                           (/usr/local/share/brakerrak/engine/src/benchmarks/seed-io-torture.sh)
  sudo brakerrak bench [showdown] [opts]   Run cold-cache sync/worker/io_uring ablation showdown
                                           (/usr/local/share/brakerrak/engine/src/benchmarks/run-iouring-showdown.sh)
  brakerrak bench analyze <run_dir> [opts] Aggregate showdown telemetry via PyArrow to Parquet/IPC
                                           (/usr/local/share/brakerrak/engine/src/benchmarks/analyze_showdown.py)
EOF
}

_brak_resolve_branch_hash() {
    local engine_root="${1:-}"
    if [[ -z "$engine_root" ]]; then
        engine_root="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
    fi
    local resolved_root="$engine_root"
    if [[ -d "$engine_root" ]]; then
        resolved_root="$(cd -P "$engine_root" 2>/dev/null && pwd -P || printf '%s' "$engine_root")"
    fi
    local commit_sha=""
    if [[ -e "${resolved_root}/.git" ]] && command -v git >/dev/null 2>&1; then
        commit_sha="$(git -c "safe.directory=${resolved_root}" -C "$resolved_root" rev-parse --short HEAD 2>/dev/null || true)"
    fi
    if [[ -z "$commit_sha" && -r "${resolved_root}/.brakerrak-version" ]]; then
        commit_sha="$(head -n 1 "${resolved_root}/.brakerrak-version" 2>/dev/null | tr -d '\r\n' || true)"
    fi
    [[ -z "$commit_sha" ]] && commit_sha="unknown"
    printf '%s\n' "$commit_sha"
}

print_branch() {
    local engine_root="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
    _brak_resolve_branch_hash "$engine_root"
}

print_version() {
    local engine_root="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
    local commit_sha
    commit_sha="$(_brak_resolve_branch_hash "$engine_root")"
    printf "brakerrak (%s) [%s]\n" "$commit_sha" "$engine_root"
}

_brak_run_bench_analyze() {
    local bench_root="$1"
    shift
    local analyzer="${bench_root}/src/benchmarks/analyze_showdown.py"
    if [[ ! -f "$analyzer" ]]; then
        printf '[BRAKERRAK:FATAL] Showdown analyzer script not found: %s\n' "$analyzer" >&2
        exit 1
    fi

    if [[ -x "${bench_root}/.venv/bin/python" ]]; then
        if "${bench_root}/.venv/bin/python" -c 'import pyarrow' >/dev/null 2>&1; then
            exec "${bench_root}/.venv/bin/python" "$analyzer" "$@"
        fi
    fi

    if command -v uv >/dev/null 2>&1 && [[ -f "${bench_root}/pyproject.toml" ]] && [[ -d "${bench_root}/.venv" || -n "${UV_PROJECT_ENVIRONMENT:-}" ]]; then
        if uv run --project "$bench_root" --no-sync python -c 'import pyarrow' >/dev/null 2>&1; then
            exec uv run --project "$bench_root" --no-sync python "$analyzer" "$@"
        fi
    fi

    if command -v python3 >/dev/null 2>&1 && python3 -c 'import pyarrow' >/dev/null 2>&1; then
        exec python3 "$analyzer" "$@"
    fi

    cat >&2 <<EOF
[BRAKERRAK:FATAL] Python 'pyarrow' is unavailable for 'brakerrak bench analyze' (engine: ${bench_root}).
Remediate by syncing the engine virtualenv as root with world-readable permissions:
  sudo uv sync --project "${bench_root}" --frozen --no-dev && sudo chmod -R a+rX "${bench_root}/.venv"
Or reinstall the BrakerRak CLI:
  curl -fsSL https://brakerrak.dev/install-cli.sh | sudo bash
EOF
    exit 1
}

# Handle unprivileged --help / --version and read-only `bench analyze` before sudo escalation
if [[ $# -gt 0 ]]; then
    case "$1" in
        -h|--help)
            print_usage
            exit 0
            ;;
        --version|-V)
            print_version
            exit 0
            ;;
        branch)
            if [[ "${2:-}" == "-h" || "${2:-}" == "--help" || "${2:-}" == "help" ]]; then
                cat <<'EOF'
Usage:
  brakerrak branch    Print the short git commit hash of the active BrakerRak engine
EOF
                exit 0
            fi
            if [[ $# -gt 1 ]]; then
                printf "[BRAKERRAK:FATAL] Unknown argument for 'brakerrak branch': %s (try 'brakerrak branch --help')\n" "$2" >&2
                exit 1
            fi
            print_branch
            exit 0
            ;;
        forge)
            for _fa in "${@:2}"; do
                case "$_fa" in
                    -h|--help)    print_usage; exit 0 ;;
                    --version|-V) print_version; exit 0 ;;
                esac
            done
            ;;
        bench)
            case "${2:-}" in
                -h|--help|help)
                    print_bench_help
                    exit 0
                    ;;
                analyze|report)
                    _BENCH_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
                    shift 2
                    _brak_run_bench_analyze "$_BENCH_ROOT" "$@"
                    ;;
            esac
            ;;
        cpugov)
            _cpugov_unpriv="false"
            case "${2:-status}" in
                status|--status|--json|-h|--help|help) _cpugov_unpriv="true" ;;
            esac
            for _ca in "${@:2}"; do
                case "$_ca" in
                    -h|--help|help) _cpugov_unpriv="true" ;;
                esac
            done
            if [[ "$_cpugov_unpriv" == "true" ]]; then
                _RVDK_EARLY=""
                for _rc in "${RVDK_BIN:-}" /usr/local/bin/rvdk /usr/bin/rvdk "${RVDK_ENGINE_DIR:-/usr/local/share/rvdk/engine}/bootstrap.sh"; do
                    if [[ -n "$_rc" && -x "$_rc" ]]; then
                        _RVDK_EARLY="$_rc"
                        break
                    fi
                done
                if [[ -z "$_RVDK_EARLY" ]]; then
                    _RVDK_EARLY="$(command -v rvdk 2>/dev/null || true)"
                fi
                if [[ -z "$_RVDK_EARLY" || ! -x "$_RVDK_EARLY" ]]; then
                    echo "[BRAKERRAK:FATAL] RVDK CLI not found; install RVDK first or run 'sudo brakerrak update'." >&2
                    exit 1
                fi
                shift
                exec "$_RVDK_EARLY" cpugov "$@"
            fi
            ;;
        mirrors|mirror)
            _mirrors_unpriv="false"
            case "${2:-status}" in
                status|--status|-h|--help|help) _mirrors_unpriv="true" ;;
            esac
            for _ma in "${@:2}"; do
                case "$_ma" in
                    -h|--help|help) _mirrors_unpriv="true" ;;
                esac
            done
            if [[ "$_mirrors_unpriv" == "true" ]]; then
                _RVDK_EARLY=""
                for _rc in "${RVDK_BIN:-}" /usr/local/bin/rvdk /usr/bin/rvdk "${RVDK_ENGINE_DIR:-/usr/local/share/rvdk/engine}/bootstrap.sh"; do
                    if [[ -n "$_rc" && -x "$_rc" ]]; then
                        _RVDK_EARLY="$_rc"
                        break
                    fi
                done
                if [[ -z "$_RVDK_EARLY" ]]; then
                    _RVDK_EARLY="$(command -v rvdk 2>/dev/null || true)"
                fi
                if [[ -z "$_RVDK_EARLY" || ! -x "$_RVDK_EARLY" ]]; then
                    echo "[BRAKERRAK:FATAL] RVDK CLI not found; install RVDK first or run 'sudo brakerrak update'." >&2
                    exit 1
                fi
                shift
                exec "$_RVDK_EARLY" mirrors "$@"
            fi
            ;;
        deeptune|deep-tune)
            if [[ "${2:-}" == "list" || "${2:-}" == "--list" ]]; then
                _DT_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
                if [[ -f "${_DT_ROOT}/src/scripts/lib-common.sh" ]]; then
                    # shellcheck disable=SC1091
                    source "${_DT_ROOT}/src/scripts/lib-common.sh"
                    brak_list_edition_scripts "$_DT_ROOT"
                    exit 0
                fi
            elif [[ "${2:-}" == "-h" || "${2:-}" == "--help" || "${2:-}" == "help" ]]; then
                cat <<'EOF'
Usage:
  brakerrak deeptune --list
  sudo brakerrak deeptune [--role <role>] [--tune <generic|edition>] [status]

Generic RVDK Tunes:
  base | data | iot | ai | ai:blackhole | ai:hailo | ai:gpu | ai:native

BrakerRak Edition DeepTunes (`src/deeptune/{role}-{target}-{edition}.sh`):
  Data      : blackdrive | bidrive | blackvault | decanic | inferbase | slonik18 | slonik19 (alias: slonik) | ganesha
  BabbageBox: blackhole | hailohive
  BlaiseBox : hailo8l | hailo8 | hailo10h | a100 | kyx1 | rockai | eswin20t (alias: native on P550)

If --tune is omitted, role defaults apply generic RVDK DeepTune (brakerbox -> data,
babbagebox/blaisebox -> ai, thingbox -> iot). Editions validate hardware preconditions
first, run the underlying generic RVDK DeepTune, then apply the edition script.
EOF
                exit 0
            fi
            ;;
        flash)
            _FLASH_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
            _FLASH_SCRIPT="${_FLASH_ROOT}/src/scripts/flash.sh"
            if [[ ! -f "$_FLASH_SCRIPT" ]]; then
                echo "[BRAKERRAK:FATAL] Flash wrapper script not found: ${_FLASH_SCRIPT}" >&2
                exit 1
            fi
            shift
            exec bash "$_FLASH_SCRIPT" "$@"
            ;;
        build-image)
            _bi_unpriv="false"
            if [[ $# -eq 1 ]]; then
                _bi_unpriv="true"
            else
                _bi_idx=2
                while (( _bi_idx <= $# )); do
                    _bi_arg="${!_bi_idx}"
                    case "$_bi_arg" in
                        -h|--help|help|-n|--dry-run|--sysprep-dir|--sysprep-dir=*)
                            _bi_unpriv="true"
                            break
                            ;;
                        --audit-only)
                            _bi_next_idx=$(( _bi_idx + 1 ))
                            if (( _bi_next_idx <= $# )) && [[ -d "${!_bi_next_idx}" ]]; then
                                _bi_unpriv="true"
                                break
                            fi
                            ;;
                        --audit-only=*)
                            if [[ -d "${_bi_arg#*=}" ]]; then
                                _bi_unpriv="true"
                                break
                            fi
                            ;;
                    esac
                    _bi_idx=$(( _bi_idx + 1 ))
                done
            fi
            if [[ "$_bi_unpriv" == "true" ]]; then
                _BI_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
                _BI_SCRIPT="${_BI_ROOT}/src/tools/build-image.sh"
                if [[ ! -f "$_BI_SCRIPT" ]]; then
                    echo "[BRAKERRAK:FATAL] Image builder script not found: ${_BI_SCRIPT}" >&2
                    exit 1
                fi
                shift
                exec bash "$_BI_SCRIPT" "$@"
            fi
            ;;
        init-payload)
            _ip_unpriv="false"
            for _ipa in "${@:2}"; do
                case "$_ipa" in
                    -h|--help|help|-n|--dry-run) _ip_unpriv="true" ;;
                esac
            done
            if [[ "$_ip_unpriv" == "true" ]]; then
                _IP_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
                _IP_SCRIPT="${_IP_ROOT}/src/images/common/brakerbox-init-payload.sh"
                if [[ ! -f "$_IP_SCRIPT" ]]; then
                    echo "[BRAKERRAK:FATAL] Payload initializer script not found: ${_IP_SCRIPT}" >&2
                    exit 1
                fi
                shift
                exec bash "$_IP_SCRIPT" "$@"
            fi
            ;;
        ssh-install)
            _SSH_ROOT="${BRAKERRAK_ENGINE_DIR:-${CANDIDATE_ROOT:-/usr/local/share/brakerrak/engine}}"
            _SSH_SCRIPT="${_SSH_ROOT}/src/scripts/ssh-install.sh"
            if [[ ! -f "$_SSH_SCRIPT" ]]; then
                echo "[BRAKERRAK:FATAL] SSH installer script not found: ${_SSH_SCRIPT}" >&2
                exit 1
            fi
            shift
            exec bash "$_SSH_SCRIPT" --default-src "$_SSH_ROOT" "$@"
            ;;
    esac
fi

_HAS_STAGE_DIR="false"
for _sa in "$@"; do
    case "$_sa" in
        --stage-dir|--stage-dir=*) _HAS_STAGE_DIR="true"; break ;;
    esac
done

if [[ $EUID -ne 0 && "$_HAS_STAGE_DIR" != "true" ]]; then
    if [[ -n "$SCRIPT_SELF" && -f "$SCRIPT_SELF" ]] && command -v sudo >/dev/null 2>&1; then
        _BRAK_SUDO_KEEP_ENV="BRAKERRAK_ENGINE_DIR,BRAKERRAK_REPO_URL,BRAKERRAK_BRANCH,BRAKERRAK_BASE_URL,BRAKERRAK_NODE_ENV,BRAKERRAK_TARGET,BRAKERRAK_NO_PROGBAR,BRAKERRAK_RUNTIME_DIR,BRAKERRAK_INSTALL_SHA256,BRAKERRAK_SYSTEM_ENGINE_DIR,BRAKERRAK_SYSTEM_ETC_DIR,BRAKERRAK_SYSTEM_NODE_ENV,BRAKERRAK_LEGACY_RVDK_COMPAT,BRAKERRAK_SYSFS_ROOT,BRAKERRAK_DEV_ROOT,BRAKERRAK_DT_ROOT,BRAKERRAK_STAGING_DIR,BOARD_SLUG,NO_PROGBAR,RVDK_BIN,RVDK_ENGINE_DIR,RVDK_BASE_URL,RVDK_INSTALL_SHA256,RVDK_NO_PROGBAR,RVDK_ENV_FILE,RVDK_KEEP_VENDOR_MIRRORS,RVDK_REPROBE_MIRRORS,APT_UPDATED,TS_AUTHKEY,TERM,COLORTERM,NO_COLOR"
        exec sudo --preserve-env="$_BRAK_SUDO_KEEP_ENV" bash "$SCRIPT_SELF" "$@"
    else
        echo "[BRAKERRAK:FATAL] Pipe into 'sudo bash' or 'sudo zsh': curl -fsSL https://brakerrak.dev/forge.sh | sudo bash" >&2
        exit 1
    fi
fi

# Re-exec under bash if invoked directly as a file under zsh
if [[ -n "${ZSH_VERSION:-}" && -n "$SCRIPT_SELF" && -f "$SCRIPT_SELF" ]] && command -v bash >/dev/null 2>&1; then
    exec bash "$SCRIPT_SELF" "$@"
fi

# Load shared core library if local checkout is already available; otherwise provide
# minimal bootstrap helpers (ZERO `eval`) until the engine is staged.
if [[ -n "$CANDIDATE_ROOT" && -f "${CANDIDATE_ROOT}/src/scripts/lib-common.sh" ]]; then
    # shellcheck disable=SC1091
    source "${CANDIDATE_ROOT}/src/scripts/lib-common.sh"
else
    BRAKERRAK_SYSTEM_ENGINE_DIR="/usr/local/share/brakerrak/engine"
    brak_log_init() { :; }
    log_brak()  { printf "\033[1;35m[BRAKERRAK]\033[0m %s\n" "$1"; }
    log_step()  { printf "\n\033[1;36m=== [%s] %s ===\033[0m\n" "$(date +%H:%M:%S)" "$1"; }
    log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
    log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
    log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
    log_fatal() { printf "\033[1;31m[BRAKERRAK:FATAL]\033[0m %s\n" "$1" >&2; exit 1; }
    brak_sanitize_locale() {
        local avail
        avail="$(locale -a 2>/dev/null || true)"
        if grep -qiE '^en_US\.utf-?8$' <<< "$avail"; then
            export LANG="en_US.UTF-8" LC_ALL="en_US.UTF-8"
        elif grep -qiE '^C\.utf-?8$' <<< "$avail"; then
            export LANG="C.UTF-8" LC_ALL="C.UTF-8"
        else
            export LANG="C" LC_ALL="C"
        fi
    }
    brak_resolve_user() {
        REAL_USER="${SUDO_USER:-$(logname 2>/dev/null || id -un 2>/dev/null || echo root)}"
        [[ ! "$REAL_USER" =~ ^[a-zA-Z0-9._-]+$ ]] && REAL_USER="root"
        REAL_GRP="$(id -gn "$REAL_USER" 2>/dev/null || echo "$REAL_USER")"
        REAL_HOME=""
        if command -v getent >/dev/null 2>&1; then
            REAL_HOME="$(getent passwd "$REAL_USER" 2>/dev/null | cut -d: -f6 || true)"
        elif command -v dscl >/dev/null 2>&1; then
            REAL_HOME="$(dscl . -read "/Users/${REAL_USER}" NFSHomeDirectory 2>/dev/null | awk '{print $2}' || true)"
        fi
        if [[ -z "$REAL_HOME" ]]; then
            if [[ "$REAL_USER" == "root" ]]; then
                REAL_HOME="/root"
            elif [[ -d "/Users/${REAL_USER}" ]]; then
                REAL_HOME="/Users/${REAL_USER}"
            elif [[ -d "/home/${REAL_USER}" ]]; then
                REAL_HOME="/home/${REAL_USER}"
            else
                REAL_HOME="/root"
            fi
        fi
        export REAL_USER REAL_GRP REAL_HOME
    }
fi

brak_log_init "BRAKERRAK"
brak_sanitize_locale
brak_resolve_user

BRAKER_DIR="${REAL_HOME}/.brakerrak"
SNAP_DIR="${BRAKER_DIR}/snapshots"
ENGINE_DIR="${BRAKERRAK_ENGINE_DIR:-${BRAKERRAK_SYSTEM_ENGINE_DIR:-/usr/local/share/brakerrak/engine}}"
REPO_URL="${BRAKERRAK_REPO_URL:-https://github.com/drewv-labs/brakerrak.git}"
REPO_BRANCH="${BRAKERRAK_BRANCH:-main}"
BRAKERRAK_BASE_URL="${BRAKERRAK_BASE_URL:-https://brakerrak.dev}"
RVDK_BASE_URL="${RVDK_BASE_URL:-https://rvdk.drewv-labs.dev}"

# Track whether `apt-get update` has already run during this forge session (true|false)
# so subsequent RVDK modules receive `--no-apt-update`.
APT_UPDATED="${APT_UPDATED:-false}"
case "$APT_UPDATED" in
    1|true|TRUE|yes|YES) APT_UPDATED="true" ;;
    *)                   APT_UPDATED="false" ;;
esac

# Delegation-first invariant: RVDK CLI subcommands are canonical for all low-level OS/service
# mutations. BRAKERRAK_LEGACY_RVDK_COMPAT=true is a temporary quarantined compatibility shim
# scheduled for removal in an upcoming release; set BRAKERRAK_LEGACY_RVDK_COMPAT=false to
# enforce strict delegation-only execution.
BRAKERRAK_LEGACY_RVDK_COMPAT="${BRAKERRAK_LEGACY_RVDK_COMPAT:-true}"
case "$BRAKERRAK_LEGACY_RVDK_COMPAT" in
    1|true|TRUE|yes|YES) BRAKERRAK_LEGACY_RVDK_COMPAT="true" ;;
    *)                   BRAKERRAK_LEGACY_RVDK_COMPAT="false" ;;
esac

_BRAK_RVDK_BIN_EXPLICIT="false"
if [[ -n "${RVDK_BIN:-}" ]]; then
    _BRAK_RVDK_BIN_EXPLICIT="true"
elif command -v rvdk >/dev/null 2>&1; then
    RVDK_BIN="$(command -v rvdk)"
elif [[ -x /usr/local/bin/rvdk ]]; then
    RVDK_BIN="/usr/local/bin/rvdk"
elif [[ -x /usr/bin/rvdk ]]; then
    RVDK_BIN="/usr/bin/rvdk"
else
    RVDK_BIN="/usr/local/bin/rvdk"
fi

_brak_resolve_rvdk_cmd() {
    if [[ "${_BRAK_RVDK_BIN_EXPLICIT:-false}" == "true" ]]; then
        [[ -n "${RVDK_BIN:-}" && -x "${RVDK_BIN}" ]] || return 1
        printf '%s\n' "$RVDK_BIN"
        return 0
    fi
    if [[ -n "${RVDK_BIN:-}" && "$RVDK_BIN" != "/usr/local/bin/rvdk" && "$RVDK_BIN" != "/usr/bin/rvdk" ]]; then
        [[ -x "${RVDK_BIN}" ]] || return 1
        printf '%s\n' "$RVDK_BIN"
        return 0
    fi
    if command -v rvdk >/dev/null 2>&1; then
        command -v rvdk
    elif [[ -x /usr/local/bin/rvdk ]]; then
        printf '/usr/local/bin/rvdk\n'
    elif [[ -x /usr/bin/rvdk ]]; then
        printf '/usr/bin/rvdk\n'
    else
        return 1
    fi
}

_brak_resolve_rvdk_engine_dir() {
    if [[ -n "${RVDK_ENGINE_DIR:-}" && -d "${RVDK_ENGINE_DIR}" ]]; then
        printf '%s\n' "${RVDK_ENGINE_DIR%/}"
        return 0
    fi
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        local resolved="" dir="" parent=""
        resolved="$(readlink -f "$rvdk_cmd" 2>/dev/null || realpath "$rvdk_cmd" 2>/dev/null || printf '%s\n' "$rvdk_cmd")"
        dir="$(dirname "$resolved")"
        if [[ -d "${dir}/boards" || -d "${dir}/bsp" || -d "${dir}/utils" || -d "${dir}/src/boards" || -d "${dir}/src/bsp" || -d "${dir}/src/utils" || -d "${dir}/src/mods" ]]; then
            printf '%s\n' "$dir"
            return 0
        fi
        parent="$(cd "${dir}/.." 2>/dev/null && pwd || true)"
        if [[ -n "$parent" && ( -d "${parent}/boards" || -d "${parent}/bsp" || -d "${parent}/utils" || -d "${parent}/src/boards" || -d "${parent}/src/bsp" || -d "${parent}/src/utils" || -d "${parent}/src/mods" ) ]]; then
            printf '%s\n' "$parent"
            return 0
        fi
    fi
    if [[ -z "$rvdk_cmd" || "$rvdk_cmd" == "/usr/local/bin/rvdk" || "$rvdk_cmd" == "/usr/bin/rvdk" ]] && [[ -d /usr/local/share/rvdk/engine ]]; then
        printf '/usr/local/share/rvdk/engine\n'
        return 0
    fi
    return 1
}

_brak_has_rvdk_script() {
    local rel_path="${1:-}"
    [[ -n "$rel_path" && "$rel_path" != /* && "$rel_path" != *".."* ]] || return 1
    local engine_dir=""
    engine_dir="$(_brak_resolve_rvdk_engine_dir || true)"
    [[ -n "$engine_dir" ]] || return 1
    [[ -f "${engine_dir}/${rel_path}" || -f "${engine_dir}/src/${rel_path}" ]]
}

_brak_resolve_board_slug() {
    local raw="${BOARD_SLUG:-}"
    if [[ -z "$raw" && -n "${NODE_ENV:-}" && -r "${NODE_ENV}" ]]; then
        BOARD_SLUG=""
        brak_load_kv_env "$NODE_ENV" BOARD_SLUG || true
        raw="${BOARD_SLUG:-}"
    fi
    if [[ -z "$raw" ]]; then
        raw="waveshare/esp32-p4-wifi6"
    fi
    if [[ "$raw" == *".."* || ! "$raw" =~ ^[a-zA-Z0-9][a-zA-Z0-9._-]*(/[a-zA-Z0-9][a-zA-Z0-9._-]*)*$ ]]; then
        log_fatal "Invalid BOARD_SLUG '${raw}' (expected relative vendor/board slug)."
    fi
    BOARD_SLUG="$raw"
    export BOARD_SLUG
}

_brak_is_optional_nvme_persona() {
    local role="${1:-}"
    if declare -F brak_normalize_role >/dev/null 2>&1; then
        local norm=""
        norm="$(brak_normalize_role "$role")"
        [[ -n "$norm" ]] && role="$norm"
    else
        role="$(tr '[:upper:]' '[:lower:]' <<< "$role")"
    fi
    case "$role" in
        blaisebox|babbagebox|devbox|mulebox) return 0 ;;
        *) return 1 ;;
    esac
}

_brak_is_block_device() {
    [[ -b "${1:-}" ]]
}

_brak_should_skip_os_backed_nvme() {
    local nvme_dev="${1:-${NVME_DEV:-/dev/nvme0n1}}"
    local force_wipe="${2:-${FORCE_WIPE_NVME:-false}}"
    local cli_nvme_dev="${3:-${CLI_NVME_DEV:-}}"
    [[ "$force_wipe" != "true" && -z "$cli_nvme_dev" ]] || return 1
    _brak_is_block_device "$nvme_dev" || return 1
    declare -F brak_device_backs_os_or_swap >/dev/null 2>&1 || return 1
    brak_device_backs_os_or_swap "$nvme_dev"
}

_brak_should_skip_optional_nvme() {
    local role="${1:-${NODE_ROLE:-}}"
    local enable_pg="${2:-${ENABLE_POSTGRES:-}}"
    local enable_nfs="${3:-${ENABLE_NFS_SERVER:-}}"
    local nvme_dev="${4:-${NVME_DEV:-/dev/nvme0n1}}"
    _brak_is_optional_nvme_persona "$role" || return 1
    [[ "$enable_pg" != "true" && "$enable_nfs" != "true" ]] || return 1
    if declare -F _brak_is_block_device >/dev/null 2>&1; then
        if _brak_is_block_device "$nvme_dev"; then
            return 1
        fi
        return 0
    fi
    [[ ! -b "$nvme_dev" ]]
}

_brak_is_accel_persona() {
    local role="${1:-}"
    if declare -F brak_normalize_role >/dev/null 2>&1; then
        local norm=""
        norm="$(brak_normalize_role "$role")"
        [[ -n "$norm" ]] && role="$norm"
    else
        role="$(tr '[:upper:]' '[:lower:]' <<< "$role")"
    fi
    case "$role" in
        blaisebox|babbagebox|devbox|mulebox) return 0 ;;
        *) return 1 ;;
    esac
}

_brak_should_skip_accel_nvme() {
    local role="${1:-${NODE_ROLE:-}}"
    local enable_pg="${2:-${ENABLE_POSTGRES:-}}"
    local enable_nfs="${3:-${ENABLE_NFS_SERVER:-}}"
    local nvme_dev="${4:-${NVME_DEV:-/dev/nvme0n1}}"
    _brak_is_accel_persona "$role" || return 1
    [[ "$enable_pg" != "true" && "$enable_nfs" != "true" ]] || return 1
    if declare -F _brak_is_block_device >/dev/null 2>&1; then
        if _brak_is_block_device "$nvme_dev"; then
            return 1
        fi
        return 0
    fi
    [[ ! -b "$nvme_dev" ]]
}

_brak_legacy_compat_allowed() {
    [[ "${ACTION:-}" == "forge" && "${BRAKERRAK_LEGACY_RVDK_COMPAT:-true}" == "true" ]]
}

_brak_service_active_or_enabled() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 1
    command -v systemctl >/dev/null 2>&1 || return 1
    systemctl is-active --quiet "$unit" 2>/dev/null && return 0
    systemctl is-enabled --quiet "$unit" 2>/dev/null && return 0
    return 1
}

# Download a remote shell script to a 0700 temp file, validate non-empty + valid
# shell shebang (+ optional SHA-256 verification), execute it, and clean up.
# Usage: _brak_fetch_and_exec_script <url> [expected_sha256] [script_args...]
_brak_fetch_and_exec_script() {
    local url="$1"
    local expected_sha256="${2:-}"
    shift 2

    if ! command -v curl >/dev/null 2>&1; then
        log_fatal "Missing curl; cannot fetch ${url}."
    fi

    local tmp_dir="${BRAKERRAK_RUNTIME_DIR:-${TMPDIR:-/tmp}}"
    local tmp_script=""
    if declare -F brak_mktemp >/dev/null 2>&1; then
        brak_mktemp -v tmp_script "${tmp_dir%/}/brakerrak-fetch.XXXXXX" || log_fatal "Failed to create temporary file for ${url}."
    else
        tmp_script="$(
            umask 077
            mktemp "${tmp_dir%/}/brakerrak-fetch.XXXXXX"
        )" || log_fatal "Failed to create temporary file for ${url}."
        if declare -p _BRAK_TMPFILES >/dev/null 2>&1; then
            _BRAK_TMPFILES+=("$tmp_script")
        fi
        if declare -F brak_register_exit_hook >/dev/null 2>&1; then
            brak_register_exit_hook _brak_cleanup_tmpfiles
        elif [[ -z "$(trap -p EXIT 2>/dev/null || true)" ]]; then
            _BRAK_FETCH_TMPFILE="$tmp_script"
            trap 'rm -f "${_BRAK_FETCH_TMPFILE:-}" 2>/dev/null || true' EXIT
            trap 'rm -f "${_BRAK_FETCH_TMPFILE:-}" 2>/dev/null || true; trap - INT; kill -INT $$' INT
            trap 'rm -f "${_BRAK_FETCH_TMPFILE:-}" 2>/dev/null || true; trap - TERM; kill -TERM $$' TERM
        fi
    fi
    if ! chmod 0700 "$tmp_script"; then
        rm -f "$tmp_script" 2>/dev/null || true
        _BRAK_FETCH_TMPFILE=""
        log_fatal "Failed to chmod 0700 temporary script ${tmp_script}."
    fi

    local curl_args=(-fsSL)
    if [[ "$url" == https://* ]]; then
        curl_args+=(--proto '=https' --tlsv1.2)
    fi
    if ! curl "${curl_args[@]}" -o "$tmp_script" "$url"; then
        rm -f "$tmp_script" 2>/dev/null || true
        log_fatal "Failed to download script: ${url}"
    fi

    if [[ ! -s "$tmp_script" ]]; then
        rm -f "$tmp_script" 2>/dev/null || true
        log_fatal "Downloaded script is empty: ${url}"
    fi

    local first_line=""
    IFS= read -r first_line < "$tmp_script" || true
    first_line="${first_line%$'\r'}"
    if [[ ! "$first_line" =~ ^#! ]] || [[ ! "$first_line" =~ (sh|bash|zsh) ]]; then
        rm -f "$tmp_script" 2>/dev/null || true
        log_fatal "Downloaded file from ${url} lacks a valid shell shebang (got: '${first_line:0:64}')."
    fi

    if [[ -n "$expected_sha256" ]]; then
        local norm_expected actual_sha=""
        norm_expected="$(tr '[:upper:]' '[:lower:]' <<< "$expected_sha256")"
        if [[ ! "$norm_expected" =~ ^[0-9a-f]{64}$ ]]; then
            rm -f "$tmp_script" 2>/dev/null || true
            log_fatal "Invalid expected SHA-256 digest for ${url}: '${expected_sha256}'"
        fi
        if command -v sha256sum >/dev/null 2>&1; then
            actual_sha="$(sha256sum "$tmp_script" | awk '{print $1}')"
        elif command -v shasum >/dev/null 2>&1; then
            actual_sha="$(shasum -a 256 "$tmp_script" | awk '{print $1}')"
        else
            rm -f "$tmp_script" 2>/dev/null || true
            log_fatal "Cannot verify SHA-256 for ${url}: neither sha256sum nor shasum is installed."
        fi
        actual_sha="$(tr '[:upper:]' '[:lower:]' <<< "$actual_sha")"
        if [[ "$actual_sha" != "$norm_expected" ]]; then
            rm -f "$tmp_script" 2>/dev/null || true
            log_fatal "SHA-256 mismatch for ${url}: expected ${norm_expected}, got ${actual_sha}"
        fi
    fi

    local rc=0
    bash "$tmp_script" "$@" || rc=$?
    rm -f "$tmp_script" 2>/dev/null || true
    _BRAK_FETCH_TMPFILE=""
    return "$rc"
}

# ==============================================================================
# 1. Parse Subcommand (forge | deeptune | storage | ort | bench | verify | reset | update)
# ==============================================================================
ACTION="forge"
if [[ $# -gt 0 ]]; then
    case "$1" in
        forge|deeptune|deep-tune|storage|cpugov|ort|bench|verify|reset|build-image|init-payload|update|self-update)
            ACTION="$1"
            shift
            ;;
    esac
fi

# ==============================================================================
# 2. Resolve Engine Path (/usr/local/share/brakerrak/engine) & Handle `update`
# ==============================================================================
if [[ "$ACTION" == "update" || "$ACTION" == "self-update" ]]; then
    RVDK_QUIET_ARGS=("--quiet")
    SKIP_RVDK_UPDATE="false"
    BRAK_UPDATE_ARGS=()
    for uarg in "$@"; do
        case "$uarg" in
            --skip-rvdk|--only-brakerrak) SKIP_RVDK_UPDATE="true" ;;
            -v|--verbose)                 RVDK_QUIET_ARGS=() ;;
            -q|--quiet|--force)           BRAK_UPDATE_ARGS+=("$uarg") ;;
            -h|--help)
                cat <<'EOF'
Usage: sudo brakerrak update [options]

Options:
  --skip-rvdk   Only update BrakerRak engine (skip RVDK update)
  --force       Discard uncommitted local changes in /usr/local/share/brakerrak/engine
  -q, --quiet   Suppress post-update banner
  -v, --verbose Show verbose RVDK update banner
  -h, --help    Show this help message and exit
EOF
                exit 0
                ;;
            *)
                log_fatal "Unknown update option: ${uarg} (try 'brakerrak update --help')"
                ;;
        esac
    done

    if [[ "$SKIP_RVDK_UPDATE" != "true" ]]; then
        if [[ -x "$RVDK_BIN" ]]; then
            "$RVDK_BIN" update ${RVDK_QUIET_ARGS[@]+"${RVDK_QUIET_ARGS[@]}"}
        elif [[ -f "/usr/local/share/rvdk/engine/install-cli.sh" ]]; then
            bash "/usr/local/share/rvdk/engine/install-cli.sh" ${RVDK_QUIET_ARGS[@]+"${RVDK_QUIET_ARGS[@]}"}
        else
            _brak_fetch_and_exec_script "${RVDK_BASE_URL}/install-cli.sh" "${RVDK_INSTALL_SHA256:-}" ${RVDK_QUIET_ARGS[@]+"${RVDK_QUIET_ARGS[@]}"}
        fi
    fi

    if [[ -n "$CANDIDATE_ROOT" && -f "${CANDIDATE_ROOT}/install-cli.sh" ]]; then
        exec bash "${CANDIDATE_ROOT}/install-cli.sh" ${BRAK_UPDATE_ARGS[@]+"${BRAK_UPDATE_ARGS[@]}"}
    elif [[ -f "${ENGINE_DIR}/install-cli.sh" ]]; then
        exec bash "${ENGINE_DIR}/install-cli.sh" ${BRAK_UPDATE_ARGS[@]+"${BRAK_UPDATE_ARGS[@]}"}
    else
        _brak_fetch_and_exec_script "${BRAKERRAK_BASE_URL}/install-cli.sh" "${BRAKERRAK_INSTALL_SHA256:-}" ${BRAK_UPDATE_ARGS[@]+"${BRAK_UPDATE_ARGS[@]}"}
        exit 0
    fi
fi

# Resolve LOCAL_ROOT without ever running `git fetch`/`git reset --hard` outside `update`/`install-cli.sh`.
if [[ -n "$CANDIDATE_ROOT" && -d "${CANDIDATE_ROOT}/src/soc-drawer" && -f "${CANDIDATE_ROOT}/src/scripts/lib-common.sh" ]]; then
    if [[ "$CANDIDATE_ROOT" == */.brakerrak/engine && "$CANDIDATE_ROOT" != "$ENGINE_DIR" ]]; then
        # Promote legacy ~/.brakerrak/engine into system-wide /usr/local/share/brakerrak/engine
        if [[ ! -d "${ENGINE_DIR}/.git" ]]; then
            install -d -m 0755 -o 0 -g 0 "$(dirname "$ENGINE_DIR")"
            rm -rf "$ENGINE_DIR"
            cp -a "$CANDIDATE_ROOT" "$ENGINE_DIR"
            chown -R 0:0 "$ENGINE_DIR" 2>/dev/null || true
            chmod -R a+rX "$ENGINE_DIR" 2>/dev/null || true
            chmod 0755 "$ENGINE_DIR"
            log_ok "Promoted legacy checkout ${CANDIDATE_ROOT} -> ${ENGINE_DIR}"
        fi
        LOCAL_ROOT="$ENGINE_DIR"
    else
        LOCAL_ROOT="$CANDIDATE_ROOT"
    fi
elif [[ -d "${ENGINE_DIR}/.git" && -f "${ENGINE_DIR}/src/scripts/lib-common.sh" ]]; then
    LOCAL_ROOT="$ENGINE_DIR"
else
    # First-time bootstrap (e.g. `curl -fsSL https://brakerrak.dev/forge.sh | sudo bash`)
    if ! command -v git >/dev/null 2>&1 || ! command -v curl >/dev/null 2>&1; then
        if command -v apt-get >/dev/null 2>&1; then
            export DEBIAN_FRONTEND=noninteractive
            if [[ "$APT_UPDATED" != "true" ]]; then
                apt-get -o Acquire::Check-Valid-Until=false -o DPkg::Lock::Timeout=120 update -q || true
                APT_UPDATED="true"
            fi
            apt-get -o DPkg::Lock::Timeout=120 install -y git ca-certificates curl
        else
            log_fatal "Missing git or curl."
        fi
    fi
    install -d -m 0755 -o 0 -g 0 "$(dirname "$ENGINE_DIR")"
    log_brak "Cloning ${REPO_URL} into ${ENGINE_DIR}..."
    _brak_clone_help="$(git clone -h 2>&1 || true)"
    _brak_clone_opts=(--no-checkout)
    if [[ "$_brak_clone_help" == *"--filter"* || "$_brak_clone_help" == *"--[no-]filter"* ]]; then
        _brak_clone_opts=(--filter=blob:none --no-checkout)
    fi
    rm -rf "$ENGINE_DIR"
    git clone "${_brak_clone_opts[@]}" --branch "$REPO_BRANCH" "$REPO_URL" "$ENGINE_DIR" -q
    git -C "$ENGINE_DIR" config core.sparseCheckout true
    git -C "$ENGINE_DIR" config core.sparseCheckoutCone false
    mkdir -p "${ENGINE_DIR}/.git/info"
    printf '/*\n!/doc/\n' > "${ENGINE_DIR}/.git/info/sparse-checkout"
    git -C "$ENGINE_DIR" checkout -q "$REPO_BRANCH"
    chown -R 0:0 "$ENGINE_DIR" 2>/dev/null || true
    chmod -R a+rX "$ENGINE_DIR" 2>/dev/null || true
    chmod 0755 "$ENGINE_DIR"
    LOCAL_ROOT="$ENGINE_DIR"
fi

# Ensure shared core library is sourced from LOCAL_ROOT
if [[ "${_BRAKERRAK_COMMON_SOURCED:-0}" != "1" ]]; then
    if [[ ! -f "${LOCAL_ROOT}/src/scripts/lib-common.sh" ]]; then
        log_fatal "Core library missing: ${LOCAL_ROOT}/src/scripts/lib-common.sh"
    fi
    # shellcheck disable=SC1091
    source "${LOCAL_ROOT}/src/scripts/lib-common.sh"
    brak_log_init "BRAKERRAK"
    brak_resolve_user
fi

# Refresh CLI symlinks on forge, if missing, or if pointing into a legacy ~/.brakerrak/engine path
_cur_bin_target="$(readlink -f /usr/local/bin/brakerrak 2>/dev/null || true)"
if [[ $EUID -eq 0 ]] && [[ "$ACTION" == "forge" || ! -L /usr/local/bin/brakerrak || "$_cur_bin_target" == */.brakerrak/engine/* ]]; then
    chmod +x "${LOCAL_ROOT}/forge.sh" "${LOCAL_ROOT}/install-cli.sh" "${LOCAL_ROOT}"/src/scripts/*.sh "${LOCAL_ROOT}"/src/benchmarks/*.sh "${LOCAL_ROOT}"/src/deeptune/*.sh "${LOCAL_ROOT}"/src/images/common/*.sh "${LOCAL_ROOT}"/src/tools/*.sh 2>/dev/null || true
    install -d -m 0755 /usr/local/bin
    ln -sf "${LOCAL_ROOT}/forge.sh" /usr/local/bin/brakerrak
    if [[ "$(uname -s)" == "Linux" && -d /usr/bin ]]; then
        ln -sf "${LOCAL_ROOT}/forge.sh" /usr/bin/brakerrak
    fi
fi

# Resolve /etc/brakerrak/node.env (transparently migrating legacy ~/.brakerrak/node.env)
if [[ "$_HAS_STAGE_DIR" == "true" ]]; then
    brak_resolve_node_env
else
    brak_resolve_node_env --migrate
fi

# Quarantined fallback for legacy `/opt/drewv-pgdg-riscv64` APT repo cleanup.
_brak_legacy_pgdg_migration_compat() {
    if ! _brak_legacy_compat_allowed; then
        log_fatal "Legacy /opt/drewv-pgdg-riscv64 cleanup required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks a migration hook."
    fi
    log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — removing /etc/apt/sources.list.d/drewv-local-pgdg.list directly (upgrade RVDK for utils/migrate-pgdg.sh, migrate-pgdg, or postgresql --migrate-legacy)."
    rm -f /etc/apt/sources.list.d/drewv-local-pgdg.list /var/lib/apt/lists/_opt_drewv-pgdg-riscv64* 2>/dev/null || true
}

# Delegate pre-FHS `/opt/drewv-pgdg-riscv64` APT repo migration to RVDK when present;
# strictly gated behind `ACTION == "forge"` so read-only/utility commands never mutate APT state.
_brak_delegate_legacy_pgdg_migration() {
    [[ "$ACTION" == "forge" ]] || return 0
    [[ -d /opt/drewv-pgdg-riscv64 || -f /etc/apt/sources.list.d/drewv-local-pgdg.list ]] || return 0

    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/migrate-pgdg.sh"; then
            "$rvdk_cmd" utils/migrate-pgdg.sh
            log_ok "Delegated legacy /opt/drewv-pgdg-riscv64 APT migration to RVDK"
            return 0
        elif grep -qE '(^|[[:space:]])migrate-pgdg([[:space:]]|$)' <<< "$("$rvdk_cmd" --help 2>/dev/null || true)"; then
            "$rvdk_cmd" migrate-pgdg
            log_ok "Delegated legacy /opt/drewv-pgdg-riscv64 APT migration to RVDK"
            return 0
        elif grep -qE -- '--migrate-legacy' <<< "$("$rvdk_cmd" postgresql --help 2>/dev/null || true)"; then
            "$rvdk_cmd" postgresql --migrate-legacy
            log_ok "Delegated legacy /opt/drewv-pgdg-riscv64 APT migration to RVDK"
            return 0
        fi
    fi
    _brak_legacy_pgdg_migration_compat
}

# Quarantined fallback for reclaiming PG18 Sv39 HugePages when RVDK is absent or lacks a hook.
_brak_reclaim_hugepages_compat() {
    local _has_conf="false"
    [[ -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf ]] && _has_conf="true"
    local _cur_hp
    _cur_hp="$(awk '/HugePages_Total:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    local _has_hp="false"
    [[ "$_cur_hp" =~ ^[0-9]+$ ]] && (( _cur_hp > 0 )) && _has_hp="true"

    if [[ "$_has_conf" != "true" && "$_has_hp" != "true" ]]; then
        return 0
    fi
    if ! _brak_legacy_compat_allowed; then
        log_fatal "HugePages reclamation required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks a HugePages reclaim subcommand."
    fi
    log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — RVDK lacks HugePages reclaim subcommand; removing /etc/sysctl.d/90-rvdk-pg18-hugepages.conf and setting vm.nr_hugepages=0 directly."

    if [[ "$_has_conf" == "true" ]]; then
        rm -f /etc/sysctl.d/90-rvdk-pg18-hugepages.conf
    fi
    if [[ -e /proc/sys/vm/nr_hugepages ]]; then
        sysctl -w vm.nr_hugepages=0 >/dev/null 2>&1 || true
    fi
    log_ok "Reclaimed static 2MB Sv39 HugePages (removed 90-rvdk-pg18-hugepages.conf & set vm.nr_hugepages=0)"
}

# Delegate HugePages disablement to RVDK CLI/hooks when available.
_brak_disable_hugepages() {
    local mode="${1:-all}"
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/reclaim-hugepages.sh"; then
            "$rvdk_cmd" utils/reclaim-hugepages.sh
            log_ok "Delegated HugePages disablement to RVDK"
            return 0
        elif [[ "$mode" != "--reclaim-only" ]] && grep -qE -- '--disable' <<< "$("$rvdk_cmd" postgresql --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk postgresql --disable
            else
                "$rvdk_cmd" postgresql --disable
            fi
            log_ok "Delegated PostgreSQL/HugePages disablement to RVDK"
            return 0
        elif grep -qE -- '--reclaim-hugepages' <<< "$("$rvdk_cmd" postgresql --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk postgresql --reclaim-hugepages
            else
                "$rvdk_cmd" postgresql --reclaim-hugepages
            fi
            log_ok "Delegated HugePages disablement to RVDK"
            return 0
        elif grep -qE -- '--reclaim-hugepages' <<< "$("$rvdk_cmd" deeptune --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk deeptune --reclaim-hugepages
            else
                "$rvdk_cmd" deeptune --reclaim-hugepages
            fi
            log_ok "Delegated HugePages disablement to RVDK"
            return 0
        fi
    fi
    _brak_reclaim_hugepages_compat
}

# Delegate PostgreSQL teardown & HugePages reclamation to RVDK first; emit deprecation warning on legacy fallback.
_brak_disable_postgresql() {
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/disable-postgresql.sh"; then
            "$rvdk_cmd" utils/disable-postgresql.sh
            log_ok "Delegated PostgreSQL disablement to RVDK"
            _brak_disable_hugepages --reclaim-only
            return 0
        elif grep -qE -- '--disable' <<< "$("$rvdk_cmd" postgresql --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk postgresql --disable
            else
                "$rvdk_cmd" postgresql --disable
            fi
            log_ok "Delegated PostgreSQL/HugePages disablement to RVDK"
            return 0
        fi
    fi

    local -a _pg_units=()
    if command -v systemctl >/dev/null 2>&1; then
        local _pgu
        while IFS= read -r _pgu; do
            [[ -n "$_pgu" ]] && _pg_units+=("$_pgu")
        done < <(
            {
                systemctl list-units --plain --type=service --all --no-legend 'postgresql@*.service' 2>/dev/null | awk '{print $1}' || true
                systemctl list-unit-files --no-legend 'postgresql@*.service' 2>/dev/null | awk '{print $1}' || true
                printf '%s\n' "postgresql@18-main.service" "postgresql@19-main.service"
            } | awk 'NF && !seen[$0]++'
        )
    fi

    local _pg_needs_disable="false"
    if _brak_service_active_or_enabled postgresql.service || _brak_service_active_or_enabled postgresql; then
        _pg_needs_disable="true"
    else
        local _pgu _pg_st
        for _pgu in ${_pg_units[@]+"${_pg_units[@]}"}; do
            _pg_st="$(systemctl is-enabled "$_pgu" 2>/dev/null || true)"
            if systemctl is-active --quiet "$_pgu" 2>/dev/null || [[ "$_pg_st" == "enabled" ]]; then
                _pg_needs_disable="true"
                break
            fi
        done
    fi

    if [[ "$_pg_needs_disable" == "true" ]]; then
        if ! _brak_legacy_compat_allowed; then
            log_fatal "PostgreSQL disablement required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks 'postgresql --disable'."
        fi
        log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — RVDK lacks 'postgresql --disable'; disabling postgresql via systemctl directly."
        local _pgu _pg_st
        for _pgu in ${_pg_units[@]+"${_pg_units[@]}"}; do
            _pg_st="$(systemctl is-enabled "$_pgu" 2>/dev/null || true)"
            if systemctl is-active --quiet "$_pgu" 2>/dev/null || [[ "$_pg_st" == "enabled" ]]; then
                systemctl disable --now "$_pgu" 2>/dev/null || systemctl stop "$_pgu" 2>/dev/null || true
            fi
        done
        systemctl disable --now postgresql 2>/dev/null || systemctl disable --now postgresql.service 2>/dev/null || true
        log_ok "Stopped & disabled postgresql to free RAM/HugePages for ${NODE_ROLE:-node} workloads"
    fi
    _brak_disable_hugepages
}

# Delegate legacy pre-RVDK Mosquitto drop-in cleanup to RVDK first; warn on compat fallback.
_brak_cleanup_legacy_mosquitto() {
    [[ -e /etc/mosquitto/conf.d/brakerrak.conf || -e /etc/mosquitto/conf.d/99-brakerrak.conf ]] || return 0
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/migrate-mosquitto.sh"; then
            "$rvdk_cmd" utils/migrate-mosquitto.sh
            log_ok "Delegated legacy Mosquitto config cleanup to RVDK"
            return 0
        elif grep -qE -- '--cleanup-legacy' <<< "$("$rvdk_cmd" mods/mosquitto --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk mods/mosquitto --cleanup-legacy
            else
                "$rvdk_cmd" mods/mosquitto --cleanup-legacy
            fi
            log_ok "Delegated legacy Mosquitto config cleanup to RVDK"
            return 0
        fi
    fi
    if ! _brak_legacy_compat_allowed; then
        log_fatal "Legacy Mosquitto config cleanup required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks migration hook."
    fi
    log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — removing legacy pre-RVDK Mosquitto drop-in(s) directly (upgrade RVDK for utils/migrate-mosquitto.sh or mods/mosquitto --cleanup-legacy)."
    rm -f /etc/mosquitto/conf.d/brakerrak.conf /etc/mosquitto/conf.d/99-brakerrak.conf 2>/dev/null || true
}

# Delegate Mosquitto disablement to RVDK first; warn on legacy systemctl fallback.
_brak_disable_mosquitto() {
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/disable-mosquitto.sh"; then
            "$rvdk_cmd" utils/disable-mosquitto.sh
            log_ok "Delegated Mosquitto disablement to RVDK"
            return 0
        elif grep -qE -- '--disable' <<< "$("$rvdk_cmd" mods/mosquitto --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk mods/mosquitto --disable
            else
                "$rvdk_cmd" mods/mosquitto --disable
            fi
            log_ok "Delegated Mosquitto disablement to RVDK"
            return 0
        fi
    fi
    if _brak_service_active_or_enabled mosquitto.service; then
        if ! _brak_legacy_compat_allowed; then
            log_fatal "Mosquitto disablement required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks 'mods/mosquitto --disable'."
        fi
        log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — RVDK lacks 'mods/mosquitto --disable'; disabling mosquitto.service via systemctl directly."
        systemctl disable --now mosquitto.service 2>/dev/null || true
        log_ok "Disabled mosquitto.service for ${NODE_ROLE:-node} isolation"
    fi
}

# Delegate legacy pre-RVDK NFS export cleanup to RVDK first; warn on compat fallback.
_brak_cleanup_legacy_nfs() {
    [[ -e /etc/exports.d/brakerrak-vaults.exports ]] || return 0
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/migrate-nfs.sh"; then
            "$rvdk_cmd" utils/migrate-nfs.sh
            log_ok "Delegated legacy NFS export cleanup to RVDK"
            return 0
        elif grep -qE -- '--cleanup-legacy' <<< "$("$rvdk_cmd" mods/nfs-vault --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk mods/nfs-vault --cleanup-legacy
            else
                "$rvdk_cmd" mods/nfs-vault --cleanup-legacy
            fi
            log_ok "Delegated legacy NFS export cleanup to RVDK"
            return 0
        fi
    fi
    if ! _brak_legacy_compat_allowed; then
        log_fatal "Legacy NFS export cleanup required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks migration hook."
    fi
    log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — removing legacy pre-RVDK /etc/exports.d/brakerrak-vaults.exports directly (upgrade RVDK for utils/migrate-nfs.sh or mods/nfs-vault --cleanup-legacy)."
    rm -f /etc/exports.d/brakerrak-vaults.exports 2>/dev/null || true
}

# Delegate NFSv4 service disablement to RVDK first; warn on legacy systemctl fallback.
_brak_disable_nfs_server() {
    local rvdk_cmd=""
    rvdk_cmd="$(_brak_resolve_rvdk_cmd || true)"
    if [[ -n "$rvdk_cmd" ]]; then
        if _brak_has_rvdk_script "utils/disable-nfs.sh"; then
            "$rvdk_cmd" utils/disable-nfs.sh
            log_ok "Delegated NFSv4 disablement to RVDK"
            return 0
        elif grep -qE -- '--disable' <<< "$("$rvdk_cmd" mods/nfs-vault --help 2>/dev/null || true)"; then
            if declare -F run_rvdk >/dev/null 2>&1; then
                run_rvdk mods/nfs-vault --disable
            else
                "$rvdk_cmd" mods/nfs-vault --disable
            fi
            log_ok "Delegated NFSv4 disablement to RVDK"
            return 0
        fi
    fi
    local _nfs_kernel_active="false" _nfs_ganesha_active="false"
    if _brak_service_active_or_enabled nfs-server.service || _brak_service_active_or_enabled nfs-kernel-server; then
        _nfs_kernel_active="true"
    fi
    if _brak_service_active_or_enabled nfs-ganesha.service; then
        _nfs_ganesha_active="true"
    fi
    if [[ "$_nfs_kernel_active" == "true" || "$_nfs_ganesha_active" == "true" ]]; then
        if ! _brak_legacy_compat_allowed; then
            log_fatal "NFSv4 disablement required, but BRAKERRAK_LEGACY_RVDK_COMPAT=false and RVDK lacks 'mods/nfs-vault --disable'."
        fi
        log_warn "DEPRECATED: BRAKERRAK_LEGACY_RVDK_COMPAT fallback active (scheduled for removal; delegation-first via RVDK is canonical) — RVDK lacks 'mods/nfs-vault --disable'; disabling NFSv4 services via systemctl directly."
        if [[ "$_nfs_kernel_active" == "true" ]]; then
            systemctl disable --now nfs-kernel-server 2>/dev/null || systemctl disable --now nfs-server.service 2>/dev/null || true
            log_ok "Disabled nfs-kernel-server for ${NODE_ROLE:-node} isolation"
        fi
        if [[ "$_nfs_ganesha_active" == "true" ]]; then
            systemctl disable --now nfs-ganesha.service 2>/dev/null || true
            log_ok "Disabled nfs-ganesha for ${NODE_ROLE:-node} isolation"
        fi
    fi
}

# ==============================================================================
# 3. Route Shared Lifecycle Subcommands Immediately (deeptune | storage | ort | bench | verify | reset)
# ==============================================================================
case "$ACTION" in
    deeptune|deep-tune)
        DT_ROLE=""
        DT_TARGET="${BRAKERRAK_TARGET:-}"
        DT_STAGE_DIR=""
        DT_EXPLICIT_TUNE=""
        DT_RESOLVED_TUNE=""
        DT_PASS_ARGS=()
        while [[ $# -gt 0 ]]; do
            case "$1" in
                --role)        brak_require_arg "$1" "${2:-}"; DT_ROLE="$2"; shift 2 ;;
                --role=*)      DT_ROLE="${1#*=}"; brak_require_arg "--role" "$DT_ROLE"; shift ;;
                --target)      brak_require_arg "$1" "${2:-}"; DT_TARGET="$2"; shift 2 ;;
                --target=*)    DT_TARGET="${1#*=}"; brak_require_arg "--target" "$DT_TARGET"; shift ;;
                --stage-dir)   brak_require_arg "$1" "${2:-}"; DT_STAGE_DIR="$2"; shift 2 ;;
                --stage-dir=*) DT_STAGE_DIR="${1#*=}"; brak_require_arg "--stage-dir" "$DT_STAGE_DIR"; shift ;;
                -t|--tune)     brak_require_arg "$1" "${2:-}"; DT_EXPLICIT_TUNE="$2"; shift 2 ;;
                --tune=*)      DT_EXPLICIT_TUNE="${1#*=}"; brak_require_arg "--tune" "$DT_EXPLICIT_TUNE"; shift ;;
                *)             DT_PASS_ARGS+=("$1"); shift ;;
            esac
        done
        if [[ -n "$DT_STAGE_DIR" ]]; then
            DT_STAGE_DIR="${DT_STAGE_DIR%/}"
            [[ -n "$DT_STAGE_DIR" ]] || log_fatal "Refusing '/' as --stage-dir."
            NODE_ENV="${DT_STAGE_DIR}/config/node.env"
        fi
        if [[ -n "$DT_ROLE" ]]; then
            _dt_norm_role="$(brak_normalize_role "$DT_ROLE")"
            [[ -z "$_dt_norm_role" ]] && log_fatal "Unknown role '${DT_ROLE}' (expected: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox)"
            _dt_legacy_hint="$(brak_legacy_role_default_tune "$DT_ROLE")"
            if [[ -n "$_dt_legacy_hint" ]]; then
                if [[ "$_dt_legacy_hint" == "base" ]]; then
                    log_warn "DEPRECATED role '${DT_ROLE}': use '--role devbox' instead."
                else
                    log_warn "DEPRECATED role '${DT_ROLE}': use '--role devbox --tune ${_dt_legacy_hint}' instead."
                fi
            fi
        fi
        DT_EDITION=""
        if [[ -z "$DT_EXPLICIT_TUNE" ]]; then
            if [[ -z "$DT_ROLE" && -r "$NODE_ENV" ]]; then
                NODE_ROLE=""
                RVDK_TUNE_PROFILE=""
                BRAKERRAK_EDITION=""
                brak_load_kv_env "$NODE_ENV" NODE_ROLE RVDK_TUNE_PROFILE BRAKERRAK_EDITION || true
                DT_ROLE="$NODE_ROLE"
                [[ -n "${RVDK_TUNE_PROFILE:-}" ]] && DT_RESOLVED_TUNE="$(brak_normalize_tune "$RVDK_TUNE_PROFILE")"
                [[ -n "${BRAKERRAK_EDITION:-}" ]] && DT_EDITION="$(brak_normalize_edition_tune "$BRAKERRAK_EDITION")"
            fi
            if [[ -z "$DT_RESOLVED_TUNE" ]]; then
                DT_RESOLVED_TUNE="$(brak_role_to_rvdk_tune "${DT_ROLE:-brakerbox}")"
            fi
        else
            _norm_dt_tune="$(brak_normalize_tune "$DT_EXPLICIT_TUNE")"
            if [[ -n "$_norm_dt_tune" ]]; then
                DT_RESOLVED_TUNE="$_norm_dt_tune"
                DT_EDITION=""
            else
                _norm_dt_ed="$(brak_normalize_edition_tune "$DT_EXPLICIT_TUNE")"
                if [[ -n "$_norm_dt_ed" ]]; then
                    DT_EDITION="$_norm_dt_ed"
                    DT_RESOLVED_TUNE="$(brak_edition_to_rvdk_tune "$_norm_dt_ed")"
                else
                    log_fatal "Unknown --tune profile or edition '${DT_EXPLICIT_TUNE}' (generic: base|data|iot|ai|ai:blackhole|ai:hailo|ai:gpu|ai:native|native | editions: blackdrive|bidrive|blackvault|decanic|inferbase|slonik18|slonik19|slonik|ganesha|blackhole|hailohive|hailo8l|hailo8|hailo10h|a100|kyx1|rockai|eswin20t)"
                fi
            fi
        fi
        if [[ -n "$DT_TARGET" ]] && ! brak_resolve_silicon "$DT_TARGET"; then
            log_fatal "Unknown --target '${DT_TARGET}'."
        elif [[ -z "$DT_TARGET" ]]; then
            brak_resolve_silicon "" >/dev/null 2>&1 || true
        fi
        _brak_resolve_board_slug
        _dt_board_script="boards/${BOARD_SLUG}/deeptune.sh"
        _dt_effective_role="${DT_ROLE:-brakerbox}"
        _dt_raw_tune_lc="$(tr '[:upper:]' '[:lower:]' <<< "${DT_EXPLICIT_TUNE:-}")"
        if [[ -z "$DT_EDITION" && "$_dt_raw_tune_lc" == "native" ]]; then
            case "$_dt_effective_role" in
                blaisebox|devbox|mulebox)
                    _dt_nat_ed="$(brak_native_edition_for_board "${TARGET_TAG:-${TARGET_BOARD:-}}")"
                    if [[ -n "$_dt_nat_ed" ]] && brak_resolve_edition_script "$LOCAL_ROOT" "$_dt_effective_role" "${TARGET_TAG:-${TARGET_BOARD:-}}" "$_dt_nat_ed" >/dev/null 2>&1; then
                        DT_EDITION="$_dt_nat_ed"
                    fi
                    ;;
            esac
        fi
        for a in ${DT_PASS_ARGS[@]+"${DT_PASS_ARGS[@]}"}; do
            if [[ "$a" == "list" || "$a" == "--list" ]]; then
                brak_list_edition_scripts "$LOCAL_ROOT"
                exit 0
            fi
            if [[ "$a" == "status" || "$a" == "--status" ]]; then
                RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "$RVDK_BIN")"
                [[ -x "$RVDK_BIN" ]] || log_fatal "RVDK CLI not found at '${RVDK_BIN}'."
                if [[ "${TARGET_BOARD:-}" == "espressif-esp32p4" || -n "$DT_STAGE_DIR" ]]; then
                    _dt_sargs=()
                    [[ -n "$DT_STAGE_DIR" ]] && _dt_sargs=(--stage-dir "$DT_STAGE_DIR")
                    "$RVDK_BIN" bsp/espressif/esp32p4/deeptune.sh status ${_dt_sargs[@]+"${_dt_sargs[@]}"}
                    if _brak_has_rvdk_script "$_dt_board_script"; then
                        exec "$RVDK_BIN" "$_dt_board_script" status ${_dt_sargs[@]+"${_dt_sargs[@]}"}
                    fi
                    log_skip "No matching RVDK board script '${_dt_board_script}' (BOARD_SLUG=${BOARD_SLUG}); skipping board-specific DeepTune status"
                    exit 0
                fi
                "$RVDK_BIN" deeptune "${DT_PASS_ARGS[@]}"
                if [[ -n "$DT_EDITION" ]]; then
                    if _dt_ed_script="$(brak_resolve_edition_script "$LOCAL_ROOT" "$_dt_effective_role" "${TARGET_TAG:-${TARGET_BOARD:-}}" "$DT_EDITION")"; then
                        bash "$_dt_ed_script" status
                    fi
                fi
                exit 0
            fi
        done
        if [[ -n "$DT_EDITION" ]]; then
            if ! _dt_val_err="$(brak_validate_role_edition "$_dt_effective_role" "$DT_EDITION" "${TARGET_BOARD:-}" "$DT_STAGE_DIR" 2>&1)"; then
                log_fatal "$_dt_val_err"
            fi
        elif [[ -n "$DT_ROLE" && -n "$DT_EXPLICIT_TUNE" ]]; then
            if ! _dt_val_err="$(brak_validate_role_tune "$DT_ROLE" "$DT_RESOLVED_TUNE" "${TARGET_BOARD:-}" "$DT_STAGE_DIR" 2>&1)"; then
                log_fatal "$_dt_val_err"
            fi
        fi
        DT_BASE_TUNE="$(brak_tune_base "$DT_RESOLVED_TUNE")"
        DT_ACCEL_SUB="$(brak_tune_accel "$DT_RESOLVED_TUNE")"
        if [[ "$DT_BASE_TUNE" == "base" ]]; then
            log_skip "Base tune active (tune=${DT_RESOLVED_TUNE}); skipping workload-specific RVDK DeepTune (pass --tune data|ai|iot or an edition to apply DeepTune)"
            exit 0
        fi
        if [[ "${TARGET_BOARD:-}" == "espressif-esp32p4" || -n "$DT_STAGE_DIR" ]]; then
            if [[ "$DT_BASE_TUNE" == "data" ]]; then
                log_fatal "Tune '--tune data' is unsupported on ${TARGET_BOARD:-espressif-esp32p4} (supported tunes: base | iot | ai | ai:native)."
            fi
            if [[ -n "$DT_ACCEL_SUB" && "$DT_ACCEL_SUB" != "native" ]]; then
                log_fatal "PCIe accelerator tune '--tune ${DT_RESOLVED_TUNE}' is unsupported on ${TARGET_BOARD:-espressif-esp32p4} (supported AI tunes: ai | ai:native)."
            fi
        elif [[ -n "$DT_ACCEL_SUB" ]]; then
            if ! brak_detect_ai_accelerator "$DT_ACCEL_SUB" "${TARGET_BOARD:-}"; then
                log_fatal "$(brak_describe_missing_ai_accelerator "$DT_ACCEL_SUB" "${TARGET_BOARD:-generic-riscv64}")"
            fi
        fi
        _dt_ed_script=""
        if [[ -n "$DT_EDITION" ]]; then
            _dt_ed_target="${TARGET_TAG:-${TARGET_BOARD:-}}"
            if ! _dt_ed_script="$(brak_resolve_edition_script "$LOCAL_ROOT" "$_dt_effective_role" "$_dt_ed_target" "$DT_EDITION")"; then
                _dt_short="$(brak_board_short_tag "$_dt_ed_target")"
                log_fatal "No Edition DeepTune script found for '${_dt_effective_role}-${_dt_short}-${DT_EDITION}.sh' in ${LOCAL_ROOT}/src/deeptune/ (run 'brakerrak deeptune --list' to view available editions)."
            fi
            log_brak "Verifying hardware & OS preconditions for Edition '${DT_EDITION}' (${_dt_ed_script})..."
            bash "$_dt_ed_script" check
        fi
        RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "$RVDK_BIN")"
        [[ -x "$RVDK_BIN" ]] || log_fatal "RVDK CLI not found at '${RVDK_BIN}'."
        if [[ "${TARGET_BOARD:-}" == "espressif-esp32p4" || -n "$DT_STAGE_DIR" ]]; then
            _dt_sargs=()
            [[ -n "$DT_STAGE_DIR" ]] && _dt_sargs=(--stage-dir "$DT_STAGE_DIR")
            "$RVDK_BIN" bsp/espressif/esp32p4/deeptune.sh --tune "$DT_BASE_TUNE" ${_dt_sargs[@]+"${_dt_sargs[@]}"} ${DT_PASS_ARGS[@]+"${DT_PASS_ARGS[@]}"}
            if _brak_has_rvdk_script "$_dt_board_script"; then
                "$RVDK_BIN" "$_dt_board_script" --tune "$DT_BASE_TUNE" ${_dt_sargs[@]+"${_dt_sargs[@]}"} ${DT_PASS_ARGS[@]+"${DT_PASS_ARGS[@]}"}
            else
                log_skip "No matching RVDK board script '${_dt_board_script}' (BOARD_SLUG=${BOARD_SLUG}); skipping board-specific DeepTune"
            fi
        else
            "$RVDK_BIN" deeptune --tune "$DT_BASE_TUNE" ${DT_PASS_ARGS[@]+"${DT_PASS_ARGS[@]}"}
        fi
        if [[ -n "$_dt_ed_script" ]]; then
            log_brak "Applying BrakerRak Edition DeepTune '${DT_EDITION}' (${_dt_ed_script})..."
            bash "$_dt_ed_script" apply
            if [[ -f "$NODE_ENV" && ! -L "$NODE_ENV" && -w "$NODE_ENV" ]]; then
                _ne_mode="$(stat -c '%a' "$NODE_ENV" 2>/dev/null || echo 0640)"
                _ne_own="$(stat -c '%u:%g' "$NODE_ENV" 2>/dev/null || echo 0:0)"
                if grep -q '^BRAKERRAK_EDITION=' "$NODE_ENV" 2>/dev/null; then
                    awk -v ed="$DT_EDITION" '/^BRAKERRAK_EDITION=/ {printf "BRAKERRAK_EDITION=\"%s\"\n", ed; next} {print}' "$NODE_ENV" \
                        | brak_atomic_write "$NODE_ENV" "$_ne_mode" "$_ne_own"
                else
                    awk -v ed="$DT_EDITION" '
                        /^RVDK_TUNE_PROFILE=/ { print; printf "BRAKERRAK_EDITION=\"%s\"\n", ed; ins=1; next }
                        { print }
                        END { if (!ins) printf "BRAKERRAK_EDITION=\"%s\"\n", ed }
                    ' "$NODE_ENV" | brak_atomic_write "$NODE_ENV" "$_ne_mode" "$_ne_own"
                fi
            fi
        fi
        exit 0
        ;;
    storage)
        if [[ -r "$NODE_ENV" ]]; then
            brak_load_kv_env "$NODE_ENV" VG_NAME LV_NAME NFS_LV_NAME MOUNT_POINT NFS_MOUNT_POINT || true
            export RVDK_ENV_FILE="$NODE_ENV"
        fi
        VG_NAME="${VG_NAME:-vg_braker}"
        LV_NAME="${LV_NAME:-lv_pgdata}"
        NFS_LV_NAME="${NFS_LV_NAME:-lv_nfsvault}"
        MOUNT_POINT="${MOUNT_POINT:-/mnt/nvme_pgdata}"
        NFS_MOUNT_POINT="${NFS_MOUNT_POINT:-/mnt/nfs_vault}"
        if [[ ! -b "/dev/${VG_NAME}/${LV_NAME}" && -b "/dev/${VG_NAME}/lv_data" ]]; then
            LV_NAME="lv_data"
        fi
        export VG_NAME LV_NAME NFS_LV_NAME MOUNT_POINT NFS_MOUNT_POINT
        RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "$RVDK_BIN")"
        [[ -x "$RVDK_BIN" ]] || log_fatal "RVDK CLI not found at '${RVDK_BIN}'."
        STORAGE_SUB="${1:-}"
        case "$STORAGE_SUB" in
            grow-psql|extend-psql|add-psql)
                shift
                exec "$RVDK_BIN" storage grow --lv "$LV_NAME" "$@"
                ;;
            grow-nfs|extend-nfs|add-nfs)
                shift
                exec "$RVDK_BIN" storage grow --lv "$NFS_LV_NAME" "$@"
                ;;
            shrink-nfs|reduce-nfs|reclaim-nfs)
                shift
                exec "$RVDK_BIN" storage shrink --lv "$NFS_LV_NAME" "$@"
                ;;
            *)
                exec "$RVDK_BIN" storage "$@"
                ;;
        esac
        ;;
    cpugov)
        RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "$RVDK_BIN")"
        [[ -x "$RVDK_BIN" ]] || log_fatal "RVDK CLI not found at '${RVDK_BIN}'."
        exec "$RVDK_BIN" cpugov "$@"
        ;;
    mirrors|mirror)
        RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "$RVDK_BIN")"
        [[ -x "$RVDK_BIN" ]] || log_fatal "RVDK CLI not found at '${RVDK_BIN}'."
        exec "$RVDK_BIN" mirrors "$@"
        ;;
    ort)
        exec bash "${LOCAL_ROOT}/src/scripts/ort-snapshot.sh" "$@"
        ;;
    bench)
        BENCH_SUB="${1:-showdown}"
        case "$BENCH_SUB" in
            -h|--help|help)
                print_bench_help
                exit 0
                ;;
            seed|seed-io-torture)
                shift
                exec bash "${LOCAL_ROOT}/src/benchmarks/seed-io-torture.sh" "$@"
                ;;
            showdown|run|io-showdown)
                shift
                exec bash "${LOCAL_ROOT}/src/benchmarks/run-iouring-showdown.sh" "$@"
                ;;
            analyze|report)
                shift
                _brak_run_bench_analyze "$LOCAL_ROOT" "$@"
                ;;
            -*)
                exec bash "${LOCAL_ROOT}/src/benchmarks/run-iouring-showdown.sh" "$@"
                ;;
            *)
                log_fatal "Unknown bench subcommand '${BENCH_SUB}' (expected: seed | showdown | analyze)"
                ;;
        esac
        ;;
    verify)
        exec bash "${LOCAL_ROOT}/src/scripts/verify-convergence.sh" "$@"
        ;;
    reset)
        exec bash "${LOCAL_ROOT}/src/scripts/reset-day0.sh" "$@"
        ;;
    build-image)
        exec bash "${LOCAL_ROOT}/src/tools/build-image.sh" "$@"
        ;;
    init-payload)
        exec bash "${LOCAL_ROOT}/src/images/common/brakerbox-init-payload.sh" "$@"
        ;;
esac

# ==============================================================================
# 4. Parse CLI Flags & Overrides for 'forge' (Strict Fail-Fast Validation)
# ==============================================================================
TARGET_BOARD="${BRAKERRAK_TARGET:-}"
CLI_ROLE=""
CLI_MEDIA=""
CLI_STAGE_DIR=""
CLI_HOSTNAME=""
CLI_USER=""
CLI_PROMPT_PASSWORD=""
CLI_KEEP_MIRRORS="false"
CLI_REPROBE_MIRRORS="false"
CLI_SUBNET=""
CLI_NVME_DEV=""
CLI_MOUNT_POINT=""
CLI_NFS_MOUNT=""
CLI_WITH_RAID=""
CLI_ENABLE_PG=""
CLI_ENABLE_MQTT=""
CLI_ENABLE_NFS=""
CLI_NFS_BACKEND=""
CLI_NO_DEEPTUNE="false"
CLI_DEEPTUNE_TUNE=""
CLI_WITH_TAILSCALE="false"
CLI_TS_AUTHKEY=""
CLI_TS_AUTHKEY_FILE=""
CLI_TS_FLAGS=()
CLI_TOPOLOGY_OVERRIDE="false"
FORCE_WIPE_NVME="false"
FORCE_WIPE_RAID="false"
FORCE_REBUILD_PG="false"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --target)
            brak_require_arg "$1" "${2:-}"
            TARGET_BOARD="$2"
            shift 2 ;;
        --target=*)
            TARGET_BOARD="${1#*=}"
            brak_require_arg "--target" "$TARGET_BOARD"
            shift ;;
        --role)
            brak_require_arg "$1" "${2:-}"
            CLI_ROLE="$2"
            shift 2 ;;
        --role=*)
            CLI_ROLE="${1#*=}"
            brak_require_arg "--role" "$CLI_ROLE"
            shift ;;
        --media)
            brak_require_arg "$1" "${2:-}"
            CLI_MEDIA="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --media=*)
            CLI_MEDIA="${1#*=}"
            brak_require_arg "--media" "$CLI_MEDIA"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --stage-dir)
            brak_require_arg "$1" "${2:-}"
            CLI_STAGE_DIR="$2"
            shift 2 ;;
        --stage-dir=*)
            CLI_STAGE_DIR="${1#*=}"
            brak_require_arg "--stage-dir" "$CLI_STAGE_DIR"
            shift ;;
        --hostname)
            brak_require_arg "$1" "${2:-}"
            CLI_HOSTNAME="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --hostname=*)
            CLI_HOSTNAME="${1#*=}"
            brak_require_arg "--hostname" "$CLI_HOSTNAME"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --user)
            brak_require_arg "$1" "${2:-}"
            CLI_USER="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --user=*)
            CLI_USER="${1#*=}"
            brak_require_arg "--user" "$CLI_USER"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --prompt-password)
            CLI_PROMPT_PASSWORD="true"
            shift ;;
        --no-prompt-password|--lock-password)
            CLI_PROMPT_PASSWORD="false"
            shift ;;
        --subnet)
            brak_require_arg "$1" "${2:-}"
            CLI_SUBNET="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --subnet=*)
            CLI_SUBNET="${1#*=}"
            brak_require_arg "--subnet" "$CLI_SUBNET"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nvme-dev)
            brak_require_arg "$1" "${2:-}"
            CLI_NVME_DEV="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --nvme-dev=*)
            CLI_NVME_DEV="${1#*=}"
            brak_require_arg "--nvme-dev" "$CLI_NVME_DEV"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --mount-point)
            brak_require_arg "$1" "${2:-}"
            CLI_MOUNT_POINT="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --mount-point=*)
            CLI_MOUNT_POINT="${1#*=}"
            brak_require_arg "--mount-point" "$CLI_MOUNT_POINT"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nfs-mount)
            brak_require_arg "$1" "${2:-}"
            CLI_NFS_MOUNT="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --nfs-mount=*)
            CLI_NFS_MOUNT="${1#*=}"
            brak_require_arg "--nfs-mount" "$CLI_NFS_MOUNT"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --with-raid)
            CLI_WITH_RAID="true"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --no-raid)
            CLI_WITH_RAID="false"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --with-pg|--with-postgres)
            CLI_ENABLE_PG="true"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --no-pg|--no-postgres)
            CLI_ENABLE_PG="false"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --with-mqtt)
            CLI_ENABLE_MQTT="true"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --no-mqtt)
            CLI_ENABLE_MQTT="false"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --with-nfs)
            CLI_ENABLE_NFS="true"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --no-nfs)
            CLI_ENABLE_NFS="false"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nfs-backend)
            brak_require_arg "$1" "${2:-}"
            CLI_NFS_BACKEND="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --nfs-backend=*)
            CLI_NFS_BACKEND="${1#*=}"
            brak_require_arg "--nfs-backend" "$CLI_NFS_BACKEND"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nfs-ganesha)
            CLI_NFS_BACKEND="ganesha"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nfs-kernel|--nfs-kernal)
            CLI_NFS_BACKEND="kernel"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --nfs-auto)
            CLI_NFS_BACKEND="auto"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --deeptune|--deep-tune|--with-deeptune)
            CLI_NO_DEEPTUNE="false"
            shift ;;
        --no-deeptune|--skip-deeptune)
            CLI_NO_DEEPTUNE="true"
            shift ;;
        --tune|-t)
            brak_require_arg "$1" "${2:-}"
            CLI_DEEPTUNE_TUNE="$2"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift 2 ;;
        --tune=*)
            CLI_DEEPTUNE_TUNE="${1#*=}"
            brak_require_arg "--tune" "$CLI_DEEPTUNE_TUNE"
            CLI_TOPOLOGY_OVERRIDE="true"
            shift ;;
        --with-tailscale|--tailscale)
            CLI_WITH_TAILSCALE="true"
            shift ;;
        --tailscale-up|--ts-up)
            CLI_WITH_TAILSCALE="true"
            CLI_TS_FLAGS+=("--up")
            shift ;;
        --tailscale-ssh|--ts-ssh)
            CLI_WITH_TAILSCALE="true"
            CLI_TS_FLAGS+=("--ssh")
            shift ;;
        --tailscale-authkey|--ts-authkey|--tailscale-authkey=*|--ts-authkey=*)
            log_fatal "Option '${1%%=*}' is no longer supported because CLI argv exposes secrets in /proc/<pid>/cmdline. Use --tailscale-authkey-file <path> (0600) or the TS_AUTHKEY environment variable." ;;
        --tailscale-authkey-file|--ts-authkey-file)
            brak_require_arg "$1" "${2:-}"
            CLI_WITH_TAILSCALE="true"
            CLI_TS_AUTHKEY_FILE="$2"
            shift 2 ;;
        --tailscale-authkey-file=*|--ts-authkey-file=*)
            CLI_TS_AUTHKEY_FILE="${1#*=}"
            brak_require_arg "${1%%=*}" "$CLI_TS_AUTHKEY_FILE"
            CLI_WITH_TAILSCALE="true"
            shift ;;
        --tailscale-routes)
            brak_require_arg "$1" "${2:-}"
            CLI_WITH_TAILSCALE="true"
            CLI_TS_FLAGS+=("--advertise-routes" "$2")
            shift 2 ;;
        --tailscale-routes=*)
            _ts_routes="${1#*=}"
            brak_require_arg "--tailscale-routes" "$_ts_routes"
            CLI_WITH_TAILSCALE="true"
            CLI_TS_FLAGS+=("--advertise-routes" "$_ts_routes")
            shift ;;
        --tailscale-userspace)
            CLI_WITH_TAILSCALE="true"
            CLI_TS_FLAGS+=("--userspace")
            shift ;;
        --keep-mirrors)
            CLI_KEEP_MIRRORS="true"
            export RVDK_KEEP_VENDOR_MIRRORS="1"
            shift ;;
        --reprobe-mirrors)
            CLI_REPROBE_MIRRORS="true"
            export RVDK_REPROBE_MIRRORS="1"
            shift ;;
        --no-apt-update|--skip-apt-update)
            APT_UPDATED="true"
            shift ;;
        --force-wipe-nvme)
            FORCE_WIPE_NVME="true"
            shift ;;
        --force-wipe-raid)
            FORCE_WIPE_RAID="true"
            shift ;;
        --force-rebuild-pg|--force-build|--compile-pg|--no-pkg-cache)
            FORCE_REBUILD_PG="true"
            shift ;;
        --use-pkg-cache)
            FORCE_REBUILD_PG="false"
            shift ;;
        --noprogbar|--no-progbar)
            export BRAKERRAK_NO_PROGBAR="1"
            export RVDK_NO_PROGBAR="1"
            shift ;;
        --version|-V)
            print_version
            exit 0 ;;
        -h|--help)
            print_usage
            exit 0 ;;
        *)
            log_fatal "Unknown argument: $1 (run 'brakerrak --help' for usage)" ;;
    esac
done

# Validate optional --media and --stage-dir overrides
if [[ -n "$CLI_MEDIA" ]]; then
    CLI_MEDIA="$(tr '[:upper:]' '[:lower:]' <<< "$CLI_MEDIA")"
    case "$CLI_MEDIA" in
        nvme|sd) ;;
        *) log_fatal "Unknown --media '${CLI_MEDIA}' (expected: nvme | sd)" ;;
    esac
fi

if [[ -n "$CLI_STAGE_DIR" ]]; then
    if [[ "$CLI_STAGE_DIR" =~ [[:cntrl:]] ]]; then
        log_fatal "Invalid --stage-dir path containing control characters."
    fi
    CLI_STAGE_DIR="${CLI_STAGE_DIR%/}"
    if [[ -z "$CLI_STAGE_DIR" ]]; then
        log_fatal "Refusing '/' as --stage-dir."
    fi
    NODE_ENV="${CLI_STAGE_DIR}/config/node.env"
    export NODE_ENV
fi

# Validate and read --tailscale-authkey-file (enforcing 0600 permissions)
if [[ -n "$CLI_TS_AUTHKEY_FILE" ]]; then
    if [[ ! -f "$CLI_TS_AUTHKEY_FILE" || ! -r "$CLI_TS_AUTHKEY_FILE" ]]; then
        log_fatal "Tailscale authkey file not found or unreadable: ${CLI_TS_AUTHKEY_FILE}"
    fi
    _ts_mode="$(stat -c '%a' "$CLI_TS_AUTHKEY_FILE" 2>/dev/null || stat -f '%Lp' "$CLI_TS_AUTHKEY_FILE" 2>/dev/null || echo "")"
    if [[ "$_ts_mode" != "600" && "$_ts_mode" != "400" ]]; then
        log_fatal "Refusing --tailscale-authkey-file '${CLI_TS_AUTHKEY_FILE}': permissions must be 0600 (found: ${_ts_mode:-unknown}). Run: chmod 0600 '${CLI_TS_AUTHKEY_FILE}'"
    fi
    CLI_TS_AUTHKEY="$(tr -d '\r\n' < "$CLI_TS_AUTHKEY_FILE")"
    if [[ -z "$CLI_TS_AUTHKEY" ]]; then
        log_fatal "Tailscale authkey file is empty: ${CLI_TS_AUTHKEY_FILE}"
    fi
fi

RUNTIME_DIR="$(brak_runtime_dir)"
export BRAKERRAK_RUNTIME_DIR="$RUNTIME_DIR"
APT_STAMP_FILE="${RUNTIME_DIR}/apt-$$.stamp"
export RVDK_APT_STAMP_FILE="$APT_STAMP_FILE"
if [[ "$APT_UPDATED" != "true" ]]; then
    rm -f "$APT_STAMP_FILE" 2>/dev/null || true
fi

# Dispatch an RVDK subcommand while propagating `--no-apt-update` once APT_UPDATED=true
# Strip GNU Make's reserved TARGET_ARCH/TARGET_MACH so bare arch tokens (e.g. riscv64)
# can never leak into downstream PGDG/dpkg-buildpackage source builds.
run_rvdk() {
    local subcmd="$1"
    shift
    if [[ "$APT_UPDATED" == "true" && "$TARGET_BOARD" != "espressif-esp32p4" && -z "$CLI_STAGE_DIR" && "$subcmd" != bsp/* && "$subcmd" != boards/* && "$subcmd" != utils/* ]]; then
        env -u TARGET_ARCH -u TARGET_MACH "$RVDK_BIN" "$subcmd" --no-apt-update "$@"
    else
        env -u TARGET_ARCH -u TARGET_MACH "$RVDK_BIN" "$subcmd" "$@"
        if [[ -f "$APT_STAMP_FILE" ]]; then
            APT_UPDATED="true"
        fi
    fi
}

# ==============================================================================
# 5. Resolve Silicon Target & Short Tag (Unified `brak_resolve_silicon`)
# ==============================================================================
if ! brak_resolve_silicon "$TARGET_BOARD"; then
    log_fatal "Could not auto-detect silicon target from Device Tree: '${DT_MODEL}'. Pass --target <board>."
fi

if [[ -n "$CLI_STAGE_DIR" && "$TARGET_BOARD" != "espressif-esp32p4" ]]; then
    log_fatal "--stage-dir host-staged SD convergence is only supported for ESP32-P4 (--target espressif-esp32p4 / p4; resolved '${TARGET_BOARD}')."
fi

if [[ "$TARGET_BOARD" == "espressif-esp32p4" ]]; then
    TARGET_ARCH="riscv32"
    STORAGE_MEDIA="sd"
    if [[ "$CLI_ENABLE_PG" == "true" ]]; then
        log_fatal "--with-pg is unsupported on ${TARGET_BOARD} (riscv32 nommu MCU-class SoC has no MMU/PCIe or PostgreSQL 18 support)."
    fi
    if [[ "$CLI_ENABLE_NFS" == "true" ]]; then
        log_fatal "--with-nfs is unsupported on ${TARGET_BOARD} (riscv32 nommu MCU-class SoC cannot host NFSv4 vault servers)."
    fi
    if [[ "$CLI_WITH_RAID" == "true" ]]; then
        log_fatal "--with-raid is unsupported on ${TARGET_BOARD} (riscv32 SD-media SoC has no PCIe/USB RAID 10 tier)."
    fi
    if [[ "$CLI_ENABLE_MQTT" == "true" ]]; then
        log_fatal "--with-mqtt is unsupported on ${TARGET_BOARD} (riscv32 nommu MCU-class SoC cannot host Eclipse Mosquitto broker)."
    fi
    if [[ "$CLI_MEDIA" == "nvme" ]]; then
        log_fatal "--media nvme is unsupported on ${TARGET_BOARD} (no PCIe/NVMe bus; use --media sd)."
    fi
    if [[ "$CLI_WITH_TAILSCALE" == "true" ]]; then
        log_fatal "--with-tailscale is unsupported on ${TARGET_BOARD} (no Go/Tailscale runtime on riscv32)."
    fi
fi

if [[ -f "${LOCAL_ROOT}/src/scripts/lib-progbar.sh" ]]; then
    # shellcheck disable=SC1091
    source "${LOCAL_ROOT}/src/scripts/lib-progbar.sh"
else
    brak_prog_init()    { :; }
    brak_prog()         { :; }
    brak_prog_cleanup() { :; }
fi

brak_prog_init "Resolving ${TARGET_BOARD} node configuration..."
log_brak "Silicon Target: ${TARGET_BOARD} (${DT_MODEL}) | Arch: ${TARGET_ARCH} | Media: ${STORAGE_MEDIA} | Action: ${ACTION}"

# ==============================================================================
# 6. CONFIG RESOLUTION (Pass 1 Template Generation, Pass 2 Load, Role & Tune Flipping)
# ==============================================================================
if [[ -z "$CLI_STAGE_DIR" ]]; then
    if [[ $EUID -eq 0 ]]; then
        install -d -m 0750 -o "$REAL_USER" -g "$REAL_GRP" "$BRAKER_DIR" "$SNAP_DIR"
    else
        mkdir -p "$BRAKER_DIR" "$SNAP_DIR"
        chmod 0750 "$BRAKER_DIR" "$SNAP_DIR" 2>/dev/null || true
    fi
fi

# If Pass 1 was run from the factory default user (e.g. 'user' on JH7110) and we are now
# running as the designated admin user before purging 'user', pre-seed /etc/brakerrak/node.env
# from /home/<factory_user>/.brakerrak/node.env when no node.env exists yet.
if [[ -z "$CLI_STAGE_DIR" && -z "${BRAKERRAK_NODE_ENV:-}" && -n "$FACTORY_USER" && "$REAL_USER" != "$FACTORY_USER" && ! -f "$NODE_ENV" && -f "/home/${FACTORY_USER}/.brakerrak/node.env" ]]; then
    install -d -m 0755 -o 0 -g 0 "$(dirname "$NODE_ENV")"
    sed "s/^ADMIN_USER=\"${FACTORY_USER}\"/ADMIN_USER=\"${REAL_USER}\"/" "/home/${FACTORY_USER}/.brakerrak/node.env" \
        | brak_atomic_write "$NODE_ENV" 0640 "0:${REAL_GRP}"
    log_ok "Adopted Pass 1 node.env from /home/${FACTORY_USER}/.brakerrak/node.env -> ${NODE_ENV}"
fi

# Validate explicit --tune fail-fast before reading/mutating node.env (generic or Edition slug)
_CLI_RAW_DEEPTUNE_TUNE="${CLI_DEEPTUNE_TUNE:-}"
if [[ -n "$CLI_DEEPTUNE_TUNE" ]]; then
    _norm_cli_tune="$(brak_normalize_tune "$CLI_DEEPTUNE_TUNE")"
    if [[ -n "$_norm_cli_tune" ]]; then
        CLI_DEEPTUNE_TUNE="$_norm_cli_tune"
    else
        _norm_cli_ed="$(brak_normalize_edition_tune "$CLI_DEEPTUNE_TUNE")"
        if [[ -n "$_norm_cli_ed" ]]; then
            CLI_DEEPTUNE_TUNE="$_norm_cli_ed"
        else
            log_fatal "Unknown --tune profile or edition '${CLI_DEEPTUNE_TUNE}' (generic: base | data | iot | ai | ai:blackhole | ai:hailo | ai:gpu | ai:native | native | editions: blackdrive | bidrive | blackvault | decanic | inferbase | slonik18 | slonik19 | slonik | ganesha | blackhole | hailohive | hailo8l | hailo8 | hailo10h | a100 | kyx1 | rockai | eswin20t)"
        fi
    fi
fi

# Ensure LAB_SUBNET, ENABLE_POSTGRES, RVDK_TUNE_PROFILE, and BRAKERRAK_EDITION start unset so
# absent keys in node.env are distinguishable from explicit persisted values.
unset LAB_SUBNET ENABLE_POSTGRES RVDK_TUNE_PROFILE BRAKERRAK_EDITION

WRITE_NODE_ENV="false"
_ROLE_FLIPPED="false"
_TUNE_FLIPPED="false"
_EDITION_FLIPPED="false"
_HAD_SAVED_ENABLE_PG="false"
_RAW_SAVED_TUNE=""
_IMPLIED_LEGACY_TUNE=""
SAVED_EDITION=""

if [[ -f "$NODE_ENV" ]]; then
    FORGE_PASS="2"
    log_brak "Pass 2 Detected: Loading node configuration from ${NODE_ENV}"
    brak_load_kv_env "$NODE_ENV" || log_fatal "Failed to read node configuration: ${NODE_ENV}"
    [[ -n "${ENABLE_POSTGRES:-}" ]] && _HAD_SAVED_ENABLE_PG="true"
    _RAW_SAVED_TUNE="${RVDK_TUNE_PROFILE:-}"
    _RAW_SAVED_ROLE="${NODE_ROLE:-brakerbox}"
    _SAVED_LEGACY_HINT="$(brak_legacy_role_default_tune "$_RAW_SAVED_ROLE")"
    SAVED_EDITION="$(brak_normalize_edition_tune "${BRAKERRAK_EDITION:-}")"

    SAVED_ROLE="$(brak_normalize_role "$_RAW_SAVED_ROLE")"
    [[ -z "$SAVED_ROLE" ]] && SAVED_ROLE="brakerbox"
    NODE_ROLE="$SAVED_ROLE"

    if [[ -n "$_SAVED_LEGACY_HINT" ]]; then
        WRITE_NODE_ENV="true"
        if [[ -z "$CLI_ROLE" ]]; then
            if [[ "$_SAVED_LEGACY_HINT" == "base" ]]; then
                log_warn "DEPRECATED role '${_RAW_SAVED_ROLE}' in ${NODE_ENV}: upgrading to canonical '--role devbox'."
            else
                log_warn "DEPRECATED role '${_RAW_SAVED_ROLE}' in ${NODE_ENV}: upgrading to canonical '--role devbox --tune ${_SAVED_LEGACY_HINT}'."
            fi
        fi
        if [[ -z "${RVDK_TUNE_PROFILE:-}" ]]; then
            RVDK_TUNE_PROFILE="$_SAVED_LEGACY_HINT"
        fi
    fi

    SAVED_TUNE="$(brak_normalize_tune "${RVDK_TUNE_PROFILE:-}")"
    if [[ -z "$SAVED_TUNE" ]]; then
        SAVED_TUNE="$(brak_role_to_rvdk_tune "$_RAW_SAVED_ROLE")"
    fi

    if [[ -n "$CLI_ROLE" ]]; then
        REQUESTED_ROLE="$(brak_normalize_role "$CLI_ROLE")"
        [[ -z "$REQUESTED_ROLE" ]] && log_fatal "Unknown role '${CLI_ROLE}' (expected: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox)"
        _CLI_LEGACY_HINT="$(brak_legacy_role_default_tune "$CLI_ROLE")"
        if [[ -n "$_CLI_LEGACY_HINT" ]]; then
            WRITE_NODE_ENV="true"
            if [[ "$_CLI_LEGACY_HINT" == "base" ]]; then
                log_warn "DEPRECATED role '${CLI_ROLE}': migrating to canonical '--role devbox'."
            else
                log_warn "DEPRECATED role '${CLI_ROLE}': migrating to canonical '--role devbox --tune ${_CLI_LEGACY_HINT}'."
            fi
            if [[ -z "$CLI_DEEPTUNE_TUNE" ]]; then
                _IMPLIED_LEGACY_TUNE="$_CLI_LEGACY_HINT"
            fi
        fi
        if [[ "$REQUESTED_ROLE" != "$SAVED_ROLE" ]]; then
            _ROLE_FLIPPED="true"
            log_brak "Stateless Persona Flip: ${SAVED_ROLE} -> ${REQUESTED_ROLE}"
            NODE_ROLE="$REQUESTED_ROLE"
            WRITE_NODE_ENV="true"
            unset ENABLE_POSTGRES ENABLE_MQTT_BROKER ENABLE_NFS_SERVER PIGEON_ROLE RVDK_TUNE_PROFILE BRAKERRAK_EDITION STORAGE_MEDIA
            if [[ -z "$CLI_HOSTNAME" && "${TARGET_HOSTNAME:-}" =~ ^(brakerbox|brakerbench|databroker|databench|babbagebox|babbagebench|blaisebox|thingbox|thingbench|devbox|devbench|mulebox)- ]]; then
                unset TARGET_HOSTNAME
            fi
        fi
    fi

    _REQ_DEVBOX_TUNE="${CLI_DEEPTUNE_TUNE:-${_IMPLIED_LEGACY_TUNE:-}}"
    if [[ -n "$_REQ_DEVBOX_TUNE" ]]; then
        _req_ed_rvdk="$(brak_edition_to_rvdk_tune "$_REQ_DEVBOX_TUNE")"
        [[ -n "$_req_ed_rvdk" ]] && _REQ_DEVBOX_TUNE="$_req_ed_rvdk"
    fi
    if [[ ( "$NODE_ROLE" == "devbox" || "$NODE_ROLE" == "mulebox" ) && "$_ROLE_FLIPPED" != "true" && -n "$_REQ_DEVBOX_TUNE" ]]; then
        if [[ "$_REQ_DEVBOX_TUNE" != "$SAVED_TUNE" ]]; then
            _TUNE_FLIPPED="true"
            _flip_label="DevBox"
            [[ "$NODE_ROLE" == "mulebox" ]] && _flip_label="MuleBox"
            log_brak "Stateless ${_flip_label} Tune Flip: ${SAVED_TUNE} -> ${_REQ_DEVBOX_TUNE}"
            unset ENABLE_POSTGRES
            RVDK_TUNE_PROFILE="$_REQ_DEVBOX_TUNE"
            WRITE_NODE_ENV="true"
        fi
    fi

    if [[ "$_ROLE_FLIPPED" != "true" && -n "$CLI_DEEPTUNE_TUNE" ]]; then
        _req_edition="$(brak_normalize_edition_tune "$CLI_DEEPTUNE_TUNE")"
        if [[ "$_req_edition" != "$SAVED_EDITION" ]]; then
            _EDITION_FLIPPED="true"
            WRITE_NODE_ENV="true"
            if [[ -n "$(brak_edition_service_defaults "$SAVED_EDITION")" || -n "$(brak_edition_service_defaults "$_req_edition")" ]]; then
                unset ENABLE_POSTGRES ENABLE_MQTT_BROKER ENABLE_NFS_SERVER
            fi
        fi
    fi

    if [[ "$CLI_TOPOLOGY_OVERRIDE" == "true" ]]; then
        WRITE_NODE_ENV="true"
    fi
else
    FORGE_PASS="1"
    WRITE_NODE_ENV="true"
    _RAW_PASS1_ROLE="${CLI_ROLE:-brakerbox}"
    NODE_ROLE="$(brak_normalize_role "$_RAW_PASS1_ROLE")"
    [[ -z "$NODE_ROLE" ]] && log_fatal "Unknown role '${CLI_ROLE}' (expected: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox)"
    _PASS1_LEGACY_HINT="$(brak_legacy_role_default_tune "$_RAW_PASS1_ROLE")"
    if [[ -n "$_PASS1_LEGACY_HINT" ]]; then
        if [[ "$_PASS1_LEGACY_HINT" == "base" ]]; then
            log_warn "DEPRECATED role '${_RAW_PASS1_ROLE}': migrating to canonical '--role devbox'."
        else
            log_warn "DEPRECATED role '${_RAW_PASS1_ROLE}': migrating to canonical '--role devbox --tune ${_PASS1_LEGACY_HINT}'."
        fi
        if [[ -z "$CLI_DEEPTUNE_TUNE" ]]; then
            _IMPLIED_LEGACY_TUNE="$_PASS1_LEGACY_HINT"
        fi
    fi
fi

if [[ -z "${CLI_DEEPTUNE_TUNE:-}" && -n "${_IMPLIED_LEGACY_TUNE:-}" ]]; then
    RVDK_TUNE_PROFILE="$_IMPLIED_LEGACY_TUNE"
fi

ROLE_ENV_FILE="${LOCAL_ROOT}/src/roles/${NODE_ROLE}.env"
[[ ! -f "$ROLE_ENV_FILE" ]] && log_fatal "Role definition file missing: ${ROLE_ENV_FILE}"
# shellcheck disable=SC1090
source "$ROLE_ENV_FILE"

BRAKERRAK_EDITION="${BRAKERRAK_EDITION:-}"
if [[ -n "$CLI_DEEPTUNE_TUNE" ]]; then
    _cli_norm_tune="$(brak_normalize_tune "$CLI_DEEPTUNE_TUNE")"
    if [[ -n "$_cli_norm_tune" ]]; then
        RVDK_TUNE_PROFILE="$_cli_norm_tune"
        BRAKERRAK_EDITION=""
    else
        _cli_norm_ed="$(brak_normalize_edition_tune "$CLI_DEEPTUNE_TUNE")"
        if [[ -n "$_cli_norm_ed" ]]; then
            BRAKERRAK_EDITION="$_cli_norm_ed"
            RVDK_TUNE_PROFILE="$(brak_edition_to_rvdk_tune "$_cli_norm_ed")"
        else
            log_fatal "Unknown --tune profile or edition '${CLI_DEEPTUNE_TUNE}' (generic: base|data|iot|ai|ai:blackhole|ai:hailo|ai:gpu|ai:native|native | editions: blackdrive|bidrive|blackvault|decanic|inferbase|slonik18|slonik19|slonik|ganesha|blackhole|hailohive|hailo8l|hailo8|hailo10h|a100|kyx1|rockai|eswin20t)"
        fi
    fi
else
    RVDK_TUNE_PROFILE="${RVDK_TUNE_PROFILE:-$(brak_role_to_rvdk_tune "$NODE_ROLE")}"
    _norm_tune="$(brak_normalize_tune "$RVDK_TUNE_PROFILE")"
    if [[ -n "$_norm_tune" ]]; then
        RVDK_TUNE_PROFILE="$_norm_tune"
    else
        RVDK_TUNE_PROFILE="$(brak_role_to_rvdk_tune "$NODE_ROLE")"
    fi
    if [[ -n "$BRAKERRAK_EDITION" ]]; then
        BRAKERRAK_EDITION="$(brak_normalize_edition_tune "$BRAKERRAK_EDITION")"
    fi
fi

# Resolve board-native Edition when invoked with `--tune native` (e.g., P550 -> eswin20t, Jupiter 2 -> a100)
_cli_raw_tune_lc="$(tr '[:upper:]' '[:lower:]' <<< "${_CLI_RAW_DEEPTUNE_TUNE:-}")"
if [[ -z "${BRAKERRAK_EDITION:-}" && "$_cli_raw_tune_lc" == "native" ]]; then
    case "${NODE_ROLE:-}" in
        blaisebox|devbox|mulebox)
            _forge_nat_ed="$(brak_native_edition_for_board "${TARGET_TAG:-${TARGET_BOARD:-}}")"
            if [[ -n "$_forge_nat_ed" ]] && brak_resolve_edition_script "$LOCAL_ROOT" "$NODE_ROLE" "${TARGET_TAG:-${TARGET_BOARD:-}}" "$_forge_nat_ed" >/dev/null 2>&1; then
                BRAKERRAK_EDITION="$_forge_nat_ed"
                if [[ "$BRAKERRAK_EDITION" != "$SAVED_EDITION" ]]; then
                    _EDITION_FLIPPED="true"
                    WRITE_NODE_ENV="true"
                fi
            fi
            ;;
    esac
fi

# Apply devbox/mulebox tune-driven ENABLE_POSTGRES default on Pass 1, role flip, tune flip,
# or brownfield node.env missing ENABLE_POSTGRES (preserving Pass-2 state otherwise).
if [[ ( "$NODE_ROLE" == "devbox" || "$NODE_ROLE" == "mulebox" ) && -z "$CLI_ENABLE_PG" ]]; then
    if [[ "$FORGE_PASS" == "1" || "$_ROLE_FLIPPED" == "true" || "$_TUNE_FLIPPED" == "true" || "$_HAD_SAVED_ENABLE_PG" != "true" ]]; then
        if [[ "$(brak_tune_base "$RVDK_TUNE_PROFILE")" == "data" ]]; then
            ENABLE_POSTGRES="true"
        else
            ENABLE_POSTGRES="false"
        fi
    fi
fi

# Apply pure-service Edition defaults (e.g., slonik = PG-only, ganesha = NFS-Ganesha-only)
# on Pass 1 or persona/tune/edition flip; explicit CLI flags below always take precedence.
if [[ -n "${BRAKERRAK_EDITION:-}" ]] && [[ "$FORGE_PASS" == "1" || "$_ROLE_FLIPPED" == "true" || "$_TUNE_FLIPPED" == "true" || "$_EDITION_FLIPPED" == "true" ]]; then
    _ed_svc_defaults="$(brak_edition_service_defaults "$BRAKERRAK_EDITION")"
    if [[ -n "$_ed_svc_defaults" ]]; then
        read -r -a _ed_svc_arr <<< "$_ed_svc_defaults"
        for _ed_kv in "${_ed_svc_arr[@]}"; do
            case "$_ed_kv" in
                ENABLE_POSTGRES=*)    ENABLE_POSTGRES="${_ed_kv#*=}" ;;
                ENABLE_MQTT_BROKER=*) ENABLE_MQTT_BROKER="${_ed_kv#*=}" ;;
                ENABLE_NFS_SERVER=*)  ENABLE_NFS_SERVER="${_ed_kv#*=}" ;;
                NFS_BACKEND=*)        NFS_BACKEND="${_ed_kv#*=}" ;;
            esac
        done
    fi
fi

TARGET_HOSTNAME="${CLI_HOSTNAME:-${TARGET_HOSTNAME:-${NODE_ROLE}-${TARGET_TAG}}}"
TARGET_ARCH="${TARGET_ARCH:-riscv64}"
if [[ -z "${CLI_MEDIA:-}" && ( -z "${STORAGE_MEDIA:-}" || "$_ROLE_FLIPPED" == "true" || "$_EDITION_FLIPPED" == "true" ) ]]; then
    if [[ "${NODE_ROLE:-}" == "blaisebox" && "${ENABLE_POSTGRES:-false}" != "true" && "${ENABLE_NFS_SERVER:-false}" != "true" ]]; then
        case "${BRAKERRAK_EDITION:-}" in
            hailo8|hailo8l|eswin20t)
                if [[ "$(findmnt -no SOURCE / 2>/dev/null || true)" == /dev/mmcblk* ]]; then
                    STORAGE_MEDIA="sd"
                fi
                ;;
        esac
    fi
fi
STORAGE_MEDIA="${CLI_MEDIA:-${STORAGE_MEDIA:-nvme}}"
ADMIN_USER="${CLI_USER:-${ADMIN_USER:-$REAL_USER}}"
LAB_SUBNET="${CLI_SUBNET:-${LAB_SUBNET-10.0.0.0/24}}"
NVME_DEV="${CLI_NVME_DEV:-${NVME_DEV:-/dev/nvme0n1}}"
MOUNT_POINT="${CLI_MOUNT_POINT:-${MOUNT_POINT:-/mnt/nvme_pgdata}}"
NFS_MOUNT_POINT="${CLI_NFS_MOUNT:-${NFS_MOUNT_POINT:-/mnt/nfs_vault}}"
VG_NAME="${VG_NAME:-vg_braker}"
LV_NAME="${LV_NAME:-lv_pgdata}"
FS_LABEL="${FS_LABEL:-PGDATA_NVME}"
NFS_LV_NAME="${NFS_LV_NAME:-lv_nfsvault}"
NFS_FS_LABEL="${NFS_FS_LABEL:-NFS_VAULT}"
WITH_RAID="${CLI_WITH_RAID:-${WITH_RAID:-false}}"
RAID_ARRAYS_JSON="${RAID_ARRAYS_JSON:-[]}"
ENABLE_POSTGRES="${CLI_ENABLE_PG:-${ENABLE_POSTGRES:-true}}"
ENABLE_MQTT_BROKER="${CLI_ENABLE_MQTT:-${ENABLE_MQTT_BROKER:-false}}"
MQTT_PORT="${MQTT_PORT:-1883}"
ENABLE_NFS_SERVER="${CLI_ENABLE_NFS:-${ENABLE_NFS_SERVER:-false}}"
NFS_BACKEND="${CLI_NFS_BACKEND:-${NFS_BACKEND:-ganesha}}"
PIGEON_ROLE="${PIGEON_ROLE:-pigeoneer}"
SHARE_ORT_SNAPSHOT="${SHARE_ORT_SNAPSHOT:-false}"

# Pre-Flight Role-vs-Tune, Edition Precondition & Explicit AI Accelerator Hardware Fail-Fast Gate
# Executes BEFORE persisting /etc/brakerrak/node.env and BEFORE any mutating RVDK stage.
FORGE_EDITION_SCRIPT=""
if [[ -n "${BRAKERRAK_EDITION:-}" ]]; then
    if ! _role_ed_err="$(brak_validate_role_edition "$NODE_ROLE" "$BRAKERRAK_EDITION" "$TARGET_BOARD" "$CLI_STAGE_DIR" 2>&1)"; then
        log_fatal "$_role_ed_err"
    fi
    _ed_target="${TARGET_TAG:-${TARGET_BOARD:-}}"
    if ! FORGE_EDITION_SCRIPT="$(brak_resolve_edition_script "$LOCAL_ROOT" "$NODE_ROLE" "$_ed_target" "$BRAKERRAK_EDITION")"; then
        _ed_short="$(brak_board_short_tag "$_ed_target")"
        log_fatal "No Edition DeepTune script found for '${NODE_ROLE}-${_ed_short}-${BRAKERRAK_EDITION}.sh' in ${LOCAL_ROOT}/src/deeptune/ (run 'brakerrak deeptune --list' to view available editions)."
    fi
    log_brak "Verifying hardware preconditions for Edition '${BRAKERRAK_EDITION}' (${FORGE_EDITION_SCRIPT})..."
    bash "$FORGE_EDITION_SCRIPT" check --pre-forge
else
    if ! _role_tune_err="$(brak_validate_role_tune "$NODE_ROLE" "$RVDK_TUNE_PROFILE" "$TARGET_BOARD" "$CLI_STAGE_DIR" 2>&1)"; then
        log_fatal "$_role_tune_err"
    fi
fi
RVDK_BASE_TUNE="$(brak_tune_base "$RVDK_TUNE_PROFILE")"
ACCEL_SUBTARGET="$(brak_tune_accel "$RVDK_TUNE_PROFILE")"
if [[ -n "$ACCEL_SUBTARGET" ]]; then
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" || -n "$CLI_STAGE_DIR" ]]; then
        if [[ "$ACCEL_SUBTARGET" != "native" ]]; then
            log_fatal "PCIe accelerator tune '--tune ${RVDK_TUNE_PROFILE}' is unsupported on ${TARGET_BOARD:-espressif-esp32p4} (no PCIe bus; supported AI tunes: ai | ai:native)."
        fi
    elif ! brak_detect_ai_accelerator "$ACCEL_SUBTARGET" "$TARGET_BOARD"; then
        log_fatal "$(brak_describe_missing_ai_accelerator "$ACCEL_SUBTARGET" "$TARGET_BOARD")"
    fi
fi

if [[ "$TARGET_BOARD" == "espressif-esp32p4" ]]; then
    TARGET_ARCH="riscv32"
    STORAGE_MEDIA="sd"
    if [[ "$ENABLE_POSTGRES" == "true" ]]; then
        ENABLE_POSTGRES="false"
        log_skip "Clamped ENABLE_POSTGRES=false for ${TARGET_BOARD} (no MMU/PCIe/PG18 on riscv32; role=${NODE_ROLE})"
    fi
    if [[ "$ENABLE_MQTT_BROKER" == "true" ]]; then
        ENABLE_MQTT_BROKER="false"
        log_skip "Clamped ENABLE_MQTT_BROKER=false for ${TARGET_BOARD} (MCU-class riscv32 target; role=${NODE_ROLE})"
    fi
    if [[ "$ENABLE_NFS_SERVER" == "true" ]]; then
        ENABLE_NFS_SERVER="false"
        log_skip "Clamped ENABLE_NFS_SERVER=false for ${TARGET_BOARD} (MCU-class riscv32 target; role=${NODE_ROLE})"
    fi
    if [[ "$WITH_RAID" == "true" ]]; then
        WITH_RAID="false"
        log_skip "Clamped WITH_RAID=false for ${TARGET_BOARD} (SD media target; role=${NODE_ROLE})"
    fi
fi

NFS_BACKEND="$(tr '[:upper:]' '[:lower:]' <<< "$NFS_BACKEND")"
case "$NFS_BACKEND" in
    ganesha|nfs-ganesha|userspace)           NFS_BACKEND="ganesha" ;;
    kernel|nfs-kernel|nfs-kernal|knfsd|nfsd) NFS_BACKEND="kernel" ;;
    auto)                                    NFS_BACKEND="auto" ;;
    *)
        log_fatal "Unknown NFS_BACKEND '${NFS_BACKEND}' (expected: ganesha | kernel | auto)"
        ;;
esac

# Upgrade legacy node.env schemas atomically if required keys are missing or use non-canonical tune aliases
if [[ "$WRITE_NODE_ENV" != "true" && -f "$NODE_ENV" ]]; then
    if ! grep -q '^NFS_MOUNT_POINT=' "$NODE_ENV" 2>/dev/null \
       || ! grep -q '^NFS_BACKEND=' "$NODE_ENV" 2>/dev/null \
       || ! grep -q '^ENABLE_POSTGRES=' "$NODE_ENV" 2>/dev/null \
       || ! grep -q '^RVDK_TUNE_PROFILE=' "$NODE_ENV" 2>/dev/null \
       || ! grep -q '^TARGET_ARCH=' "$NODE_ENV" 2>/dev/null \
       || ! grep -q '^STORAGE_MEDIA=' "$NODE_ENV" 2>/dev/null \
       || [[ "${_RAW_SAVED_TUNE:-}" != "$RVDK_TUNE_PROFILE" ]]; then
        WRITE_NODE_ENV="true"
    fi
fi

if [[ "$WRITE_NODE_ENV" == "true" ]]; then
    if [[ -n "$CLI_STAGE_DIR" ]]; then
        mkdir -p "${CLI_STAGE_DIR}/config"
        brak_write_node_env "$NODE_ENV" "" 0644
    else
        brak_write_node_env "$NODE_ENV" "0:${REAL_GRP}" 0640
    fi
    log_ok "Persisted node configuration (${NODE_ROLE} [${RVDK_TUNE_PROFILE}] -> ${TARGET_HOSTNAME}): ${NODE_ENV}"
fi

export BRAKERRAK_NODE_ENV="$NODE_ENV"
export RVDK_ENV_FILE="$NODE_ENV"
# Keep TARGET_ARCH shell-local (GNU Make injects $(TARGET_ARCH) into built-in COMPILE.c rules).
export NODE_ROLE TARGET_HOSTNAME STORAGE_MEDIA ADMIN_USER LAB_SUBNET NVME_DEV MOUNT_POINT NFS_MOUNT_POINT VG_NAME LV_NAME FS_LABEL NFS_LV_NAME NFS_FS_LABEL WITH_RAID RAID_ARRAYS_JSON ENABLE_POSTGRES ENABLE_MQTT_BROKER MQTT_PORT ENABLE_NFS_SERVER NFS_BACKEND PIGEON_ROLE RVDK_TUNE_PROFILE

# ==============================================================================
# 7. ENSURE RVDK CLI IS INSTALLED & DISPATCH MODULAR RVDK PIPELINE
# ==============================================================================
if [[ ! -x "$RVDK_BIN" ]]; then
    if [[ "$_BRAK_RVDK_BIN_EXPLICIT" != "true" ]] && command -v rvdk >/dev/null 2>&1; then
        RVDK_BIN="$(command -v rvdk)"
    elif [[ "$_BRAK_RVDK_BIN_EXPLICIT" != "true" && $EUID -eq 0 && -z "$CLI_STAGE_DIR" ]]; then
        brak_prog 5 "Stage 0A: Installing RVDK CLI..." 0 "Cloning RVDK engine..."
        log_step "0A. Installing RVDK Package Manager CLI (${RVDK_BASE_URL}/install-cli.sh)"
        _brak_fetch_and_exec_script "${RVDK_BASE_URL}/install-cli.sh" "${RVDK_INSTALL_SHA256:-}" --quiet
        RVDK_BIN="$(_brak_resolve_rvdk_cmd || echo "/usr/local/bin/rvdk")"
    else
        log_fatal "RVDK CLI not found at '${RVDK_BIN}' or PATH (install RVDK or set RVDK_BIN)."
    fi
fi

if [[ "$TARGET_BOARD" != "espressif-esp32p4" && -z "$CLI_STAGE_DIR" ]]; then
    _brak_delegate_legacy_pgdg_migration
fi

if [[ "$TARGET_BOARD" == "espressif-esp32p4" ]]; then
    brak_prog 8 "Stage 1/7: ESP32-P4 BSP Provenance (${TARGET_HOSTNAME})" 0 "Launching rvdk bsp/espressif/esp32p4/forge.sh..."
    log_step "1. RVDK ESP32-P4 BSP Provenance Convergence (Hostname: ${TARGET_HOSTNAME})"
    if [[ -n "$CLI_STAGE_DIR" ]]; then
        run_rvdk bsp/espressif/esp32p4/forge.sh --stage-dir "$CLI_STAGE_DIR"
    else
        run_rvdk bsp/espressif/esp32p4/forge.sh
    fi
else
    brak_prog 8 "Stage 1/7: Day-0 OS & Silicon BSP (${TARGET_HOSTNAME})" 0 "Launching rvdk day0..."
    log_step "1. RVDK Day-0 OS & Silicon BSP Convergence (Hostname: ${TARGET_HOSTNAME})"
    DAY0_FLAGS=(--user "$ADMIN_USER" --hostname "$TARGET_HOSTNAME" --nopasswd)
    if [[ "$CLI_PROMPT_PASSWORD" == "true" ]]; then
        DAY0_FLAGS+=(--prompt-password)
    elif [[ "$CLI_PROMPT_PASSWORD" == "false" ]]; then
        DAY0_FLAGS+=(--no-prompt-password)
    fi
    if [[ "$CLI_KEEP_MIRRORS" == "true" ]]; then
        DAY0_FLAGS+=(--keep-mirrors)
    elif [[ "$CLI_REPROBE_MIRRORS" == "true" ]]; then
        DAY0_FLAGS+=(--reprobe-mirrors)
    fi
    if [[ "${FORGE_PASS:-1}" == "2" && "$TARGET_BOARD" == "starfive-jh7110" && -f /var/lib/brakerrak/racecar-trimmed.stamp && -f /var/lib/rvdk/jh7110-debian-full-upgrade.stamp ]]; then
        DAY0_FLAGS+=(--skip-upgrade)
    fi
    run_rvdk day0 "${DAY0_FLAGS[@]}"
    if [[ $EUID -eq 0 && -z "$CLI_STAGE_DIR" ]] && ! command -v btop >/dev/null 2>&1 && command -v apt-get >/dev/null 2>&1; then
        export DEBIAN_FRONTEND=noninteractive
        if apt-get -o DPkg::Lock::Timeout=120 install -y btop >/dev/null 2>&1; then
            log_ok "Installed 'btop' system monitor"
        fi
    fi
fi

if [[ "$TARGET_BOARD" == "espressif-esp32p4" || "$STORAGE_MEDIA" == "sd" || -n "$CLI_STAGE_DIR" ]]; then
    brak_prog 35 "Stage 2/7: SD Media Target (Skipping 4Kn NVMe LVM)" 100 "mods/nvme-4kn skipped"
    log_step "2. NVMe 4Kn LVM Provisioning Skipped (${TARGET_BOARD} / media=${STORAGE_MEDIA})"
    log_skip "SD media target (${TARGET_BOARD}); skipping 4Kn NVMe LVM stage"
elif _brak_should_skip_optional_nvme "$NODE_ROLE" "$ENABLE_POSTGRES" "$ENABLE_NFS_SERVER" "$NVME_DEV"; then
    brak_prog 35 "Stage 2/7: Optional-NVMe Target (Skipping 4Kn NVMe LVM)" 100 "mods/nvme-4kn skipped"
    log_step "2. NVMe 4Kn LVM Provisioning Skipped (${NODE_ROLE} without ${NVME_DEV})"
    log_skip "Optional-NVMe persona (${NODE_ROLE}) without ${NVME_DEV} (ENABLE_POSTGRES=${ENABLE_POSTGRES}, ENABLE_NFS_SERVER=${ENABLE_NFS_SERVER}); skipping 4Kn NVMe LVM stage"
elif _brak_should_skip_os_backed_nvme "$NVME_DEV" "$FORCE_WIPE_NVME" "$CLI_NVME_DEV"; then
    brak_prog 35 "Stage 2/7: Single-Drive OS NVMe (Skipping 4Kn NVMe LVM)" 100 "mods/nvme-4kn skipped (OS rootfs)"
    log_step "2. NVMe 4Kn LVM Provisioning Skipped (Single-Drive OS NVMe: ${NVME_DEV})"
    _other_nvme="$(brak_list_non_os_nvme_disks "$NVME_DEV" | paste -sd, - 2>/dev/null || true)"
    if [[ -n "$_other_nvme" ]]; then
        log_warn "Additional non-OS NVMe block device(s) detected (${_other_nvme}); pass --nvme-dev <dev> to provision dedicated 4Kn LVM storage."
    fi
    log_skip "${NVME_DEV} backs the active OS filesystem or SWAP (single-drive NVMe boot); skipping dedicated 4Kn LVM stage (services use NVMe rootfs)"
else
    if [[ "$ENABLE_POSTGRES" != "true" && "$ENABLE_NFS_SERVER" == "true" && "$WITH_RAID" != "true" ]]; then
        _pure_nfs_fs="btrfs"
        _pure_nfs_fs_label="Btrfs"
        if [[ "$TARGET_BOARD" == "spacemit-k1" ]]; then
            _pure_nfs_fs="xfs"
            _pure_nfs_fs_label="XFS"
        fi
        brak_prog 28 "Stage 2/7: Pure-NFS 4Kn NVMe (${NVME_DEV} -> ${NFS_MOUNT_POINT} 85%VG ${_pure_nfs_fs_label})" 0 "Launching rvdk mods/nvme-4kn --fs ${_pure_nfs_fs}..."
        log_step "2. RVDK Pure-NFS 4Kn NVMe Provisioning (${NVME_DEV} -> ${NFS_MOUNT_POINT} 85%VG ${_pure_nfs_fs_label})"
        NVME_FLAGS=(--device "$NVME_DEV" --mount "$NFS_MOUNT_POINT" --vg "$VG_NAME" --lv "$NFS_LV_NAME" --label "$NFS_FS_LABEL" --fs "$_pure_nfs_fs" --pct 85%VG)
    else
        NVME_FLAGS=(--device "$NVME_DEV" --mount "$MOUNT_POINT" --vg "$VG_NAME" --lv "$LV_NAME" --label "$FS_LABEL")
        USE_DUAL_NFS_LV="false"
        if [[ "$ENABLE_NFS_SERVER" == "true" && "$WITH_RAID" != "true" ]]; then
            # Preserve brownfield single-LV nodes whose NFS vault already lives at ${MOUNT_POINT}/nfs_vault
            # while enabling Dual-LVM on fresh builds, --force-wipe-nvme, existing Dual-LVM nodes, and role flips.
            if [[ "$FORCE_WIPE_NVME" == "true" ]] \
               || mountpoint -q "$NFS_MOUNT_POINT" 2>/dev/null \
               || [[ -b "/dev/${VG_NAME}/${NFS_LV_NAME}" ]] \
               || ! mountpoint -q "$MOUNT_POINT" 2>/dev/null \
               || [[ ! -d "${MOUNT_POINT}/nfs_vault" ]]; then
                USE_DUAL_NFS_LV="true"
            fi
        fi

        if [[ "$USE_DUAL_NFS_LV" == "true" ]]; then
            brak_prog 28 "Stage 2/7: Dual-LVM 4Kn NVMe (${MOUNT_POINT} XFS + ${NFS_MOUNT_POINT} Btrfs)" 0 "Launching rvdk mods/nvme-4kn --with-nfs-lv..."
            log_step "2. RVDK Dual-LVM 4Kn NVMe Provisioning (${NVME_DEV} -> ${MOUNT_POINT} + ${NFS_MOUNT_POINT})"
            NVME_FLAGS+=(--with-nfs-lv --nfs-mount "$NFS_MOUNT_POINT" --nfs-lv "$NFS_LV_NAME" --nfs-label "$NFS_FS_LABEL")
        else
            brak_prog 28 "Stage 2/7: Hot NVMe 4Kn Storage (${NVME_DEV} -> ${MOUNT_POINT})" 0 "Launching rvdk mods/nvme-4kn..."
            log_step "2. RVDK Hot NVMe 4Kn Storage Provisioning (${NVME_DEV} -> ${MOUNT_POINT})"
        fi
    fi
    [[ "$FORCE_WIPE_NVME" == "true" ]] && NVME_FLAGS+=(--force-wipe)
    run_rvdk mods/nvme-4kn "${NVME_FLAGS[@]}"
fi

if [[ "$ENABLE_POSTGRES" == "true" ]]; then
    PG_FLAGS=(--data-mount "$MOUNT_POINT")
    [[ -n "$LAB_SUBNET" ]] && PG_FLAGS+=(--subnet "$LAB_SUBNET")
    [[ "$FORCE_REBUILD_PG" == "true" ]] && PG_FLAGS+=(--force-build)
    if [[ "${BRAKERRAK_EDITION:-}" == "slonik19" ]]; then
        brak_prog 45 "Stage 3/7: PostgreSQL 19.0 (base defaults)" 0 "Launching rvdk postgresql/19-0-base..."
        log_step "3. RVDK PostgreSQL 19.0 Convergence (base defaults)"
        run_rvdk postgresql/19-0-base "${PG_FLAGS[@]}"
    else
        brak_prog 45 "Stage 3/7: PostgreSQL 18.7 (io_uring + Sv39 HugePages)" 0 "Launching rvdk postgresql..."
        log_step "3. RVDK PostgreSQL 18.7 Convergence (io_uring + Sv39 HugePages)"
        run_rvdk postgresql "${PG_FLAGS[@]}"
    fi
else
    brak_prog 65 "Stage 3/7: PostgreSQL 18.7 Skipped (ENABLE_POSTGRES=false)" 100 "postgresql skipped (${NODE_ROLE})"
    log_step "3. PostgreSQL 18.7 Convergence Skipped (ENABLE_POSTGRES=false for ${NODE_ROLE})"
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" || -n "$CLI_STAGE_DIR" ]]; then
        log_skip "PostgreSQL 18.7 skipped on ${TARGET_BOARD} (${TARGET_ARCH}, media=${STORAGE_MEDIA})"
    else
        log_skip "PostgreSQL 18.7 disabled (ENABLE_POSTGRES=${ENABLE_POSTGRES}; role=${NODE_ROLE})"
        _brak_disable_postgresql
    fi
fi

if [[ "$WITH_RAID" == "true" ]]; then
    brak_prog 70 "Stage 4/7: Btrfs RAID 10 Vault Provisioning" 0 "Launching rvdk mods/btrfs-raid..."
    log_step "4. RVDK Btrfs RAID 10 Vault Provisioning & Tablespace Binding"
    RAID_FLAGS=(--json "$RAID_ARRAYS_JSON")
    [[ "$FORCE_WIPE_RAID" == "true" ]] && RAID_FLAGS+=(--force-wipe-raid)
    run_rvdk mods/btrfs-raid "${RAID_FLAGS[@]}"
else
    brak_prog 74 "Stage 4/7: Btrfs RAID 10 Skipped (WITH_RAID=false)" 100 "mods/btrfs-raid skipped"
    log_step "4. Btrfs RAID 10 Vault Provisioning Skipped (WITH_RAID=false)"
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" || -n "$CLI_STAGE_DIR" ]]; then
        log_skip "Btrfs RAID 10 skipped on ${TARGET_BOARD} (${TARGET_ARCH}, media=${STORAGE_MEDIA})"
    else
        log_skip "Btrfs RAID 10 disabled (WITH_RAID=${WITH_RAID}; role=${NODE_ROLE})"
    fi
fi

if [[ "$ENABLE_MQTT_BROKER" == "true" ]]; then
    brak_prog 78 "Stage 5A/7: Eclipse Mosquitto MQTT Broker (:${MQTT_PORT})" 0 "Launching rvdk mods/mosquitto..."
    log_step "5A. RVDK Eclipse Mosquitto MQTT Broker (:${MQTT_PORT} + Unix Socket)"
    _brak_cleanup_legacy_mosquitto
    run_rvdk mods/mosquitto --port "$MQTT_PORT" --data-mount "$MOUNT_POINT"
else
    brak_prog 82 "Stage 5A/7: Mosquitto MQTT Skipped (ENABLE_MQTT_BROKER=false)" 100 "mods/mosquitto skipped"
    log_step "5A. Mosquitto MQTT Broker Skipped (ENABLE_MQTT_BROKER=false)"
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" || -n "$CLI_STAGE_DIR" ]]; then
        log_skip "Mosquitto MQTT broker skipped on ${TARGET_BOARD} (${TARGET_ARCH}, media=${STORAGE_MEDIA})"
    else
        log_skip "Mosquitto MQTT broker disabled (ENABLE_MQTT_BROKER=${ENABLE_MQTT_BROKER}; role=${NODE_ROLE})"
        _brak_disable_mosquitto
    fi
fi

if [[ "$ENABLE_NFS_SERVER" == "true" ]]; then
    brak_prog 86 "Stage 5B/7: NFSv4 Vault Exports (${NFS_BACKEND} -> ${LAB_SUBNET:-auto-subnet})" 0 "Launching rvdk mods/nfs-vault..."
    log_step "5B. RVDK NFSv4 Vault Exports (${NFS_BACKEND} -> ${LAB_SUBNET:-auto-subnet})"
    _brak_cleanup_legacy_nfs
    NFS_FLAGS=(--data-mount "$MOUNT_POINT" --backend "$NFS_BACKEND")
    if [[ -n "$LAB_SUBNET" ]]; then
        NFS_FLAGS+=(--subnet "$LAB_SUBNET")
    else
        NFS_FLAGS+=(--auto-subnet)
    fi
    run_rvdk mods/nfs-vault "${NFS_FLAGS[@]}"
else
    brak_prog 90 "Stage 5B/7: NFSv4 Vault Server Skipped (ENABLE_NFS_SERVER=false)" 100 "mods/nfs-vault skipped"
    log_step "5B. NFSv4 Vault Server Skipped (ENABLE_NFS_SERVER=false)"
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" || -n "$CLI_STAGE_DIR" ]]; then
        log_skip "NFSv4 vault server skipped on ${TARGET_BOARD} (${TARGET_ARCH}, media=${STORAGE_MEDIA})"
    else
        log_skip "NFSv4 vault server disabled (ENABLE_NFS_SERVER=${ENABLE_NFS_SERVER}; role=${NODE_ROLE})"
        _brak_disable_nfs_server
    fi
fi

if [[ "$CLI_WITH_TAILSCALE" == "true" ]]; then
    brak_prog 91 "Stage 5C: Tailscale Mesh VPN (--with-tailscale)" 0 "Launching rvdk mods/tailscale..."
    log_step "5C. RVDK Tailscale Mesh VPN (--with-tailscale)"
    if [[ -n "$CLI_TS_AUTHKEY" ]]; then
        TS_AUTHKEY="$CLI_TS_AUTHKEY" run_rvdk mods/tailscale --hostname "$TARGET_HOSTNAME" ${CLI_TS_FLAGS[@]+"${CLI_TS_FLAGS[@]}"}
    else
        run_rvdk mods/tailscale --hostname "$TARGET_HOSTNAME" ${CLI_TS_FLAGS[@]+"${CLI_TS_FLAGS[@]}"}
    fi
fi

# Stage 5D: Automatic RVDK DeepTune for all non-`base` profiles (unless --no-deeptune)
if [[ "$CLI_NO_DEEPTUNE" == "true" ]]; then
    brak_prog 93 "Stage 5D: RVDK DeepTune Skipped (--no-deeptune)" 100 "deeptune skipped"
    log_step "5D. RVDK Silicon & OS DeepTune Skipped (--no-deeptune)"
    log_skip "DeepTune skipped via --no-deeptune"
elif [[ "$RVDK_BASE_TUNE" == "base" ]]; then
    brak_prog 93 "Stage 5D: RVDK DeepTune Skipped (tune=base)" 100 "base tune active"
    log_step "5D. RVDK Silicon & OS DeepTune Skipped (Role: ${NODE_ROLE} | Tune: ${RVDK_TUNE_PROFILE})"
    log_skip "Base tune active (role=${NODE_ROLE}); skipping workload-specific RVDK DeepTune"
else
    brak_prog 93 "Stage 5D: Silicon & OS Extreme DeepTune (--tune ${RVDK_BASE_TUNE})" 0 "Launching rvdk deeptune --tune ${RVDK_BASE_TUNE}..."
    log_step "5D. RVDK Silicon & OS Extreme DeepTune (Role: ${NODE_ROLE} | Tune: ${RVDK_TUNE_PROFILE} -> rvdk --tune ${RVDK_BASE_TUNE})"
    if [[ "$TARGET_BOARD" == "espressif-esp32p4" ]]; then
        _brak_resolve_board_slug
        _dt_stage_args=()
        [[ -n "$CLI_STAGE_DIR" ]] && _dt_stage_args=(--stage-dir "$CLI_STAGE_DIR")
        run_rvdk bsp/espressif/esp32p4/deeptune.sh --tune "$RVDK_BASE_TUNE" ${_dt_stage_args[@]+"${_dt_stage_args[@]}"}
        _dt_board_script="boards/${BOARD_SLUG}/deeptune.sh"
        if _brak_has_rvdk_script "$_dt_board_script"; then
            run_rvdk "$_dt_board_script" --tune "$RVDK_BASE_TUNE" ${_dt_stage_args[@]+"${_dt_stage_args[@]}"}
        else
            log_skip "No matching RVDK board script '${_dt_board_script}' (BOARD_SLUG=${BOARD_SLUG}); skipping board-specific DeepTune"
        fi
    else
        run_rvdk deeptune --tune "$RVDK_BASE_TUNE"
    fi
fi

_brak_has_hailo_pci() {
    brak_detect_ai_accelerator "hailo" "${TARGET_BOARD:-}"
}

_brak_should_provision_ai_accel() {
    [[ "${TARGET_BOARD:-}" == "espressif-esp32p4" || -n "${CLI_STAGE_DIR:-}" ]] && return 1
    local _canon_role=""
    _canon_role="$(brak_normalize_role "${NODE_ROLE:-}")"
    case "$_canon_role" in
        ""|brakerbox|thingbox) return 1 ;;
    esac
    local _raw_tune="${CLI_DEEPTUNE_TUNE:-${RVDK_TUNE_PROFILE:-}}"
    if [[ -n "$_raw_tune" && -z "$(brak_normalize_tune "$_raw_tune")" ]]; then
        local _ed_rvdk=""
        _ed_rvdk="$(brak_edition_to_rvdk_tune "$_raw_tune")"
        [[ -n "$_ed_rvdk" ]] && _raw_tune="$_ed_rvdk"
    fi
    if [[ -z "$_raw_tune" ]]; then
        _raw_tune="$(brak_role_to_rvdk_tune "${NODE_ROLE:-}")"
    fi
    local _base_tune=""
    _base_tune="$(brak_tune_base "$_raw_tune")"
    [[ "$_base_tune" == "ai" ]]
}

_brak_should_provision_hailo() {
    _brak_should_provision_ai_accel || return 1
    local _raw_tune="${CLI_DEEPTUNE_TUNE:-${RVDK_TUNE_PROFILE:-}}"
    if [[ -n "$_raw_tune" && -z "$(brak_normalize_tune "$_raw_tune")" ]]; then
        local _ed_rvdk=""
        _ed_rvdk="$(brak_edition_to_rvdk_tune "$_raw_tune")"
        [[ -n "$_ed_rvdk" ]] && _raw_tune="$_ed_rvdk"
    fi
    local _sub=""
    _sub="$(brak_tune_accel "$_raw_tune")"
    if [[ -n "$_sub" && "$_sub" != "hailo" ]]; then
        return 1
    fi
    _brak_has_hailo_pci
}

_brak_dispatch_stage5e() {
    if ! _brak_should_provision_ai_accel; then
        brak_prog 94 "Stage 5E: AI Accelerator Runtime Skipped (${RVDK_TUNE_PROFILE})" 100 "Stage 5E skipped"
        log_step "5E. AI Accelerator Runtime Provisioning Skipped (Role: ${NODE_ROLE} | Tune: ${RVDK_TUNE_PROFILE})"
        log_skip "AI accelerator runtime provisioning skipped (role=${NODE_ROLE}, tune=${RVDK_TUNE_PROFILE})"
        return 0
    fi

    local _raw_eff="${CLI_DEEPTUNE_TUNE:-${RVDK_TUNE_PROFILE:-ai}}"
    local _eff_tune="" _accel_sub=""
    _eff_tune="$(brak_normalize_tune "$_raw_eff")"
    if [[ -z "$_eff_tune" ]]; then
        _eff_tune="$(brak_edition_to_rvdk_tune "$_raw_eff")"
    fi
    [[ -z "$_eff_tune" ]] && _eff_tune="ai"
    _accel_sub="$(brak_tune_accel "$_eff_tune")"

    local -a _targets=()
    if [[ -n "$_accel_sub" ]]; then
        _targets=("$_accel_sub")
    else
        local _detected_line=""
        while IFS= read -r _detected_line; do
            [[ -n "$_detected_line" ]] && _targets+=("$_detected_line")
        done < <(brak_detect_all_ai_accelerators "${TARGET_BOARD:-}")
    fi

    if (( ${#_targets[@]} == 0 )); then
        brak_prog 94 "Stage 5E: AI Accelerator Runtime Skipped (None Detected)" 100 "No PCIe or onboard AI accelerator found"
        log_step "5E. AI Accelerator Runtime Provisioning (Role: ${NODE_ROLE} | Tune: ${_eff_tune})"
        log_warn "Lazy '--tune ai' active on ${TARGET_BOARD:-node}, but no PCIe (Blackhole/Hailo/GPU) or onboard native NPU was detected."
        log_skip "No AI accelerator hardware detected; skipping Stage 5E runtime provisioning"
        return 0
    fi

    brak_prog 94 "Stage 5E: AI Accelerator Runtime (${_targets[*]})" 0 "Dispatching AI accelerator hooks..."
    log_step "5E. AI Accelerator Runtime Provisioning (Role: ${NODE_ROLE} | Tune: ${_eff_tune} | Targets: ${_targets[*]})"

    local _t
    for _t in "${_targets[@]}"; do
        case "$_t" in
            hailo)
                if _brak_has_rvdk_script "mods/hailo/forge.sh"; then
                    run_rvdk mods/hailo --if-present
                else
                    log_warn "Hailo PCIe NPU detected (0x1e60), but installed RVDK lacks mods/hailo/forge.sh; update RVDK to provision Hailo runtime."
                fi
                ;;
            blackhole)
                if _brak_has_rvdk_script "mods/blackhole/forge.sh"; then
                    run_rvdk mods/blackhole
                elif _brak_has_rvdk_script "mods/tenstorrent/forge.sh"; then
                    run_rvdk mods/tenstorrent
                else
                    log_warn "Tenstorrent Blackhole (0x1e52) verified; RVDK does not yet ship mods/blackhole/forge.sh — ensure tt-kmd & tt-smi are installed before Day-1 ORT"
                fi
                ;;
            gpu)
                if _brak_has_rvdk_script "mods/gpu/forge.sh"; then
                    run_rvdk mods/gpu
                else
                    log_skip "Discrete PCIe GPU verified; AI OS DeepTune applied (no RVDK mods/gpu module installed)"
                fi
                ;;
            native)
                if _brak_has_rvdk_script "mods/native-npu/forge.sh"; then
                    run_rvdk mods/native-npu
                else
                    log_skip "Onboard/native NPU verified for ${TARGET_BOARD}; AI OS DeepTune applied"
                fi
                ;;
        esac
    done
}

_brak_dispatch_stage5e

# Stage 5F: BrakerRak Edition DeepTune (runs AFTER Stage 5E so newly installed accelerator drivers/runtimes are live)
if [[ "$CLI_NO_DEEPTUNE" != "true" && "$RVDK_BASE_TUNE" != "base" && -n "${FORGE_EDITION_SCRIPT:-}" ]]; then
    brak_prog 95 "Stage 5F: BrakerRak Edition DeepTune (${BRAKERRAK_EDITION})" 50 "Applying ${BRAKERRAK_EDITION}..."
    log_step "5F. BrakerRak Edition DeepTune (${NODE_ROLE} | Edition: ${BRAKERRAK_EDITION})"
    bash "$FORGE_EDITION_SCRIPT" apply
fi

_brak_unit_exists() {
    local unit="${1:-}"
    [[ -n "$unit" ]] || return 1
    command -v systemctl >/dev/null 2>&1 || return 1
    local load_state=""
    load_state="$(systemctl show -p LoadState --value "$unit" 2>/dev/null || true)"
    [[ -n "$load_state" && "$load_state" != "not-found" ]] && return 0
    local unit_files=""
    unit_files="$(systemctl list-unit-files "$unit" --no-legend 2>/dev/null || true)"
    grep -q "^${unit}[[:space:]]" <<< "$unit_files"
}

_brak_ensure_ssh_running() {
    if brak_is_riscv32_mcu_target "${TARGET_BOARD:-}" "${TARGET_ARCH:-}" "${CLI_STAGE_DIR:-}"; then
        return 0
    fi
    local systemd_run_dir="${BRAKERRAK_SYSTEMD_RUN_DIR:-/run/systemd/system}"
    if [[ ! -d "$systemd_run_dir" ]] || ! command -v systemctl >/dev/null 2>&1; then
        return 0
    fi

    # Pin openssh-server manual if installed, and reinstall if sshd was reaped during debloat/autoremove
    local _has_sshd="false"
    if command -v sshd >/dev/null 2>&1 || [[ -x /usr/sbin/sshd ]]; then
        _has_sshd="true"
    fi
    if [[ "$_has_sshd" != "true" ]] && command -v apt-get >/dev/null 2>&1; then
        log_warn "OpenSSH server binary (sshd) missing; reinstalling openssh-server to prevent lockout..."
        export DEBIAN_FRONTEND=noninteractive
        if [[ "${APT_UPDATED:-false}" != "true" ]]; then
            apt-get -o Acquire::Check-Valid-Until=false -o DPkg::Lock::Timeout=120 update -q || true
            APT_UPDATED="true"
        fi
        apt-get -o DPkg::Lock::Timeout=120 install -y openssh-server
        if command -v sshd >/dev/null 2>&1 || [[ -x /usr/sbin/sshd ]]; then
            _has_sshd="true"
        fi
    fi
    if command -v apt-mark >/dev/null 2>&1 && command -v dpkg-query >/dev/null 2>&1; then
        local _ssh_pkg_st=""
        _ssh_pkg_st="$(dpkg-query -W -f='${Status}\n' openssh-server 2>/dev/null || true)"
        if [[ "$_ssh_pkg_st" == "install ok installed" ]]; then
            apt-mark manual openssh-server >/dev/null 2>&1 || true
        fi
    fi

    # Fast-path idempotent check: same unit already active AND enabled
    local _u _ssh_converged="false"
    for _u in ssh.service sshd.service ssh.socket; do
        if systemctl is-active --quiet "$_u" 2>/dev/null && systemctl is-enabled --quiet "$_u" 2>/dev/null; then
            log_skip "OpenSSH server (${_u}) already active and enabled"
            _ssh_converged="true"
            break
        fi
    done

    if [[ "$_ssh_converged" != "true" ]]; then
        for _u in ssh.service ssh.socket sshd.service; do
            if [[ "$(systemctl is-enabled "$_u" 2>/dev/null || true)" == "masked" ]]; then
                systemctl unmask "$_u" >/dev/null 2>&1 || true
            fi
        done

        if [[ "$_has_sshd" == "true" ]]; then
            local _sshd_bin=""
            _sshd_bin="$(command -v sshd 2>/dev/null || echo /usr/sbin/sshd)"
            if ! "$_sshd_bin" -t 2>/dev/null; then
                log_warn "sshd configuration test ('${_sshd_bin} -t') reported errors; verify /etc/ssh/sshd_config before disconnecting."
            fi
        fi

        local _started_unit=""
        if systemctl is-active --quiet ssh.socket 2>/dev/null; then
            systemctl enable ssh.socket >/dev/null 2>&1 || true
            _started_unit="ssh.socket"
        elif _brak_unit_exists ssh.service; then
            if systemctl enable --now ssh.service >/dev/null 2>&1; then
                _started_unit="ssh.service"
            elif _brak_unit_exists ssh.socket && systemctl enable --now ssh.socket >/dev/null 2>&1; then
                _started_unit="ssh.socket"
            fi
        elif _brak_unit_exists sshd.service; then
            if systemctl enable --now sshd.service >/dev/null 2>&1; then
                _started_unit="sshd.service"
            fi
        elif _brak_unit_exists ssh.socket; then
            if systemctl enable --now ssh.socket >/dev/null 2>&1; then
                _started_unit="ssh.socket"
            fi
        fi

        local _ssh_active="false"
        for _u in ssh.service sshd.service ssh.socket; do
            if systemctl is-active --quiet "$_u" 2>/dev/null; then
                _ssh_active="true"
                [[ -z "$_started_unit" ]] && _started_unit="$_u"
                break
            fi
        done

        if [[ "$_ssh_active" != "true" ]]; then
            log_fatal "SSH Safety Guard FAILED: neither ssh.service, sshd.service, nor ssh.socket is active! Do NOT close this session — inspect 'sudo systemctl status ssh ssh.socket' and 'sudo sshd -t'."
        fi
        log_ok "Verified OpenSSH server active and enabled (${_started_unit})"
    fi

    # Warn before exit if ADMIN_USER has neither authorized_keys nor an unlocked password
    if [[ -n "${ADMIN_USER:-}" ]] && id -u "$ADMIN_USER" >/dev/null 2>&1; then
        local _admin_home="" _pw_stat=""
        _admin_home="$(getent passwd "$ADMIN_USER" 2>/dev/null | cut -d: -f6 || true)"
        if [[ -z "$_admin_home" || ! -s "${_admin_home}/.ssh/authorized_keys" ]]; then
            _pw_stat="$(passwd -S "$ADMIN_USER" 2>/dev/null | awk '{print $2}' || true)"
            if [[ "$_pw_stat" == "L" || "$_pw_stat" == "LK" ]]; then
                log_warn "SSH access warning: user '${ADMIN_USER}' has a locked password and no ~/.ssh/authorized_keys. Install an SSH key or run 'sudo passwd ${ADMIN_USER}' before disconnecting."
            fi
        fi
    fi
}

_brak_ensure_ssh_running

# ==============================================================================
# 8. STAGE 6: POST-FLIGHT CONVERGENCE SUMMARY
# ==============================================================================
brak_prog 95 "Stage 6/7: Collecting Post-Flight Convergence Summary..." 100 "RVDK pipeline converged"
if brak_is_riscv32_mcu_target "$TARGET_BOARD" "$TARGET_ARCH" "$CLI_STAGE_DIR"; then
    if [[ -n "$CLI_STAGE_DIR" ]]; then
        SD_MNT_INFO="staged (${CLI_STAGE_DIR})"
    elif command -v findmnt >/dev/null 2>&1 && mountpoint -q "$MOUNT_POINT" 2>/dev/null; then
        SD_MNT_INFO="$(findmnt -n -o SOURCE,TARGET,FSTYPE,OPTIONS "$MOUNT_POINT" 2>/dev/null || echo "sdmmc (mounted)")"
    else
        SD_MNT_INFO="n/a (riscv32/sd)"
    fi
    log_step "6. Post-Flight Verification Summary (Pass ${FORGE_PASS})"
    printf "  • Hostname           : %s (Role: %s | Tune: %s | Pass: %s)\n" "$TARGET_HOSTNAME" "$NODE_ROLE" "$RVDK_TUNE_PROFILE" "$FORGE_PASS"
    printf "  • CarrierPigeons Role: %s\n" "$PIGEON_ROLE"
    printf "  • Arch / Storage     : %s / media=%s\n" "$TARGET_ARCH" "$STORAGE_MEDIA"
    printf "  • CPU / Firmware     : 2x ESP32-P4 HP Harts (esp-idf / nommu)\n"
    printf "  • NVMe LBA Block Sz  : n/a (riscv32/sd)\n"
    printf "  • SD Staging / Mount : %s\n" "$SD_MNT_INFO"
    printf "  • LVM Elastic Pool   : n/a (riscv32/sd)\n"
    printf "  • PG Data Directory  : n/a (riscv32/sd)\n"
    printf "  • PG 18 Async I/O    : n/a (riscv32/sd)\n"
    printf "  • Mosquitto MQTT     : n/a (riscv32/sd)\n"
    printf "  • NFSv4 Vault Server : n/a (riscv32/sd)\n\n"
else
    CPU_HARTS="$(nproc 2>/dev/null || grep -c '^processor' /proc/cpuinfo 2>/dev/null || echo "?")"
    if [[ -r /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor ]]; then
        CPU_GOV="$(cat /sys/devices/system/cpu/cpu[0-9]*/cpufreq/scaling_governor 2>/dev/null | sort -u | paste -sd/ -)"
    else
        CPU_GOV="firmware-fixed"
    fi
    CPU_KHZ=""
    for freq_file in \
        /sys/devices/system/cpu/cpu0/cpufreq/scaling_cur_freq \
        /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_cur_freq \
        /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq; do
        if [[ -r "$freq_file" ]]; then
            CPU_KHZ="$(tr -dc '0-9' < "$freq_file" 2>/dev/null || true)"
            [[ -n "$CPU_KHZ" ]] && break
        fi
    done
    if [[ -n "$CPU_KHZ" && "$CPU_KHZ" -gt 0 ]]; then
        CPU_CLOCK_INFO="${CPU_GOV} @ $(( CPU_KHZ / 1000 )) MHz (${CPU_HARTS} Harts)"
    elif [[ -r /proc/device-tree/cpus/cpu@0/clock-frequency ]] && command -v python3 >/dev/null 2>&1; then
        DT_MHZ="$(python3 -c 'import pathlib; b=pathlib.Path("/proc/device-tree/cpus/cpu@0/clock-frequency").read_bytes(); print(int.from_bytes(b, "big") // 1000000)' 2>/dev/null || true)"
        if [[ -n "$DT_MHZ" && "$DT_MHZ" -gt 0 ]]; then
            CPU_CLOCK_INFO="${CPU_GOV} @ ${DT_MHZ} MHz (${CPU_HARTS} Harts)"
        else
            CPU_CLOCK_INFO="${CPU_GOV} (${CPU_HARTS} Harts)"
        fi
    else
        CPU_CLOCK_INFO="${CPU_GOV} (${CPU_HARTS} Harts)"
    fi

    if [[ "$STORAGE_MEDIA" == "sd" ]]; then
        LBA_SZ="n/a (sd media)"
        NVME_MNT_INFO="$(findmnt -n -o SOURCE,TARGET,FSTYPE,OPTIONS "$MOUNT_POINT" 2>/dev/null || echo "n/a (sd media)")"
    elif _brak_should_skip_optional_nvme "$NODE_ROLE" "$ENABLE_POSTGRES" "$ENABLE_NFS_SERVER" "$NVME_DEV"; then
        LBA_SZ="n/a (optional NVMe absent)"
        NVME_MNT_INFO="n/a (optional NVMe absent)"
    elif declare -F _brak_should_skip_os_backed_nvme >/dev/null 2>&1 \
         && _brak_should_skip_os_backed_nvme "$NVME_DEV" "${FORCE_WIPE_NVME:-false}" "${CLI_NVME_DEV:-}"; then
        NVME_SHORT="$(basename "$NVME_DEV")"
        LBA_SZ="$(cat "/sys/block/${NVME_SHORT}/queue/logical_block_size" 2>/dev/null || echo "unknown")"
        NVME_MNT_INFO="n/a (single-drive OS NVMe: ${NVME_DEV})"
    else
        NVME_SHORT="$(basename "$NVME_DEV")"
        LBA_SZ="$(cat "/sys/block/${NVME_SHORT}/queue/logical_block_size" 2>/dev/null || echo "unknown")"
        if [[ "$ENABLE_POSTGRES" != "true" && "$ENABLE_NFS_SERVER" == "true" ]] \
           && ! mountpoint -q "$MOUNT_POINT" 2>/dev/null \
           && mountpoint -q "$NFS_MOUNT_POINT" 2>/dev/null; then
            NVME_MNT_INFO="n/a (pure-NFS Single-LV -> ${NFS_MOUNT_POINT})"
        else
            NVME_MNT_INFO="$(findmnt -n -o SOURCE,TARGET,FSTYPE,OPTIONS "$MOUNT_POINT" 2>/dev/null || echo "unmounted")"
        fi
    fi
    NFS_LV_MNT_INFO=""
    if mountpoint -q "$NFS_MOUNT_POINT" 2>/dev/null; then
        NFS_LV_MNT_INFO="$(findmnt -n -o SOURCE,TARGET,FSTYPE,OPTIONS "$NFS_MOUNT_POINT" 2>/dev/null || true)"
    fi
    LVM_POOL_INFO=""
    if command -v vgs >/dev/null 2>&1 && vgs "$VG_NAME" >/dev/null 2>&1; then
        VG_FREE="$(vgs --noheadings -o vg_free "$VG_NAME" 2>/dev/null | xargs || true)"
        VG_TOTAL="$(vgs --noheadings -o vg_size "$VG_NAME" 2>/dev/null | xargs || true)"
        [[ -n "$VG_FREE" && -n "$VG_TOTAL" ]] && LVM_POOL_INFO="${VG_NAME}: ${VG_FREE} free of ${VG_TOTAL} (online lvextend reserve)"
    fi
    HP_TOTAL="$(awk '/HugePages_Total:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    HP_FREE="$(awk '/HugePages_Free:/ {print $2}' /proc/meminfo 2>/dev/null || echo 0)"
    [[ "$HP_TOTAL" =~ ^[0-9]+$ ]] || HP_TOTAL=0
    [[ "$HP_FREE" =~ ^[0-9]+$ ]] || HP_FREE=0
    HP_USED=$(( HP_TOTAL - HP_FREE ))
    _pg_summary_ver="18"
    [[ "${BRAKERRAK_EDITION:-}" == "slonik19" ]] && _pg_summary_ver="19"
    if [[ "$ENABLE_POSTGRES" == "true" ]]; then
        if command -v psql >/dev/null 2>&1; then
            _brak_psql_show() {
                local _guc="$1" _val=""
                _val="$(sudo -u postgres psql --cluster "${_pg_summary_ver}/main" -tAc "SHOW ${_guc};" 2>/dev/null | xargs || true)"
                if [[ -z "$_val" ]]; then
                    _val="$(sudo -u postgres psql -tAc "SHOW ${_guc};" 2>/dev/null | xargs || true)"
                fi
                printf '%s' "${_val:-unknown}"
            }
            PG_DATA_DIR="$(_brak_psql_show data_directory)"
            PG_IO_METHOD="$(_brak_psql_show io_method)"
            PG_SHBUF="$(_brak_psql_show shared_buffers)"
        else
            PG_DATA_DIR="unknown (psql unavailable)"
            PG_IO_METHOD="unknown"
            PG_SHBUF="unknown"
        fi
    else
        PG_DATA_DIR="disabled (ENABLE_POSTGRES=false)"
        PG_IO_METHOD="disabled"
        PG_SHBUF="disabled"
    fi
    MQTT_STATE="$(systemctl is-active mosquitto 2>/dev/null || true)"
    [[ -z "$MQTT_STATE" ]] && MQTT_STATE="inactive"
    if systemctl is-active --quiet nfs-server.service 2>/dev/null; then
        NFS_STATE="active (kernel nfsd)"
    elif systemctl is-active --quiet nfs-ganesha.service 2>/dev/null; then
        NFS_STATE="active (userspace nfs-ganesha)"
    else
        NFS_STATE="inactive"
    fi

    if systemctl is-active --quiet ssh.service 2>/dev/null; then
        SSH_STATE="active (ssh.service)"
    elif systemctl is-active --quiet sshd.service 2>/dev/null; then
        SSH_STATE="active (sshd.service)"
    elif systemctl is-active --quiet ssh.socket 2>/dev/null; then
        SSH_STATE="active (ssh.socket)"
    else
        SSH_STATE="inactive"
    fi

    TS_SUMMARY=""
    if [[ "$CLI_WITH_TAILSCALE" == "true" ]] || systemctl is-active --quiet tailscaled.service 2>/dev/null; then
        if systemctl is-active --quiet tailscaled.service 2>/dev/null; then
            TS_IP="$(tailscale ip -4 2>/dev/null | head -n1 || true)"
            TS_SUMMARY="active (${TS_IP:-needs 'sudo tailscale up'})"
        else
            TS_SUMMARY="inactive"
        fi
    fi

    log_step "6. Post-Flight Verification Summary (Pass ${FORGE_PASS})"
    printf "  • Hostname           : %s (Role: %s | Tune: %s | Pass: %s)\n" "$(hostname)" "$NODE_ROLE" "$RVDK_TUNE_PROFILE" "$FORGE_PASS"
    printf "  • CarrierPigeons Role: %s\n" "$PIGEON_ROLE"
    printf "  • Kernel / Arch      : %s (%s)\n" "$(uname -r)" "$(uname -m)"
    printf "  • CPU Governor/Clock : %s\n" "$CPU_CLOCK_INFO"
    if [[ "$LBA_SZ" =~ ^[0-9]+$ ]]; then
        printf "  • NVMe LBA Block Sz  : %s bytes\n" "$LBA_SZ"
    else
        printf "  • NVMe LBA Block Sz  : %s\n" "$LBA_SZ"
    fi
    printf "  • Hot NVMe Mount     : %s\n" "$NVME_MNT_INFO"
    [[ -n "$NFS_LV_MNT_INFO" ]] && printf "  • Dedicated NFS LV   : %s\n" "$NFS_LV_MNT_INFO"
    [[ -n "$LVM_POOL_INFO" ]]   && printf "  • LVM Elastic Pool   : %s\n" "$LVM_POOL_INFO"
    printf "  • PG Data Directory  : %s\n" "$PG_DATA_DIR"
    printf "  • PG %s Async I/O    : io_method = %s\n" "$_pg_summary_ver" "$PG_IO_METHOD"
    printf "  • PG Shared Buffers  : %s (HugePages in use: %s / %s)\n" "$PG_SHBUF" "$HP_USED" "$HP_TOTAL"
    printf "  • Mosquitto MQTT     : %s (Port %s)\n" "$MQTT_STATE" "$MQTT_PORT"
    printf "  • OpenSSH Server     : %s\n" "${SSH_STATE:-unknown}"
    if [[ -n "$TS_SUMMARY" ]]; then
        printf "  • NFSv4 Vault Server : %s (Subnet %s)\n" "$NFS_STATE" "${LAB_SUBNET:-auto}"
        printf "  • Tailscale Mesh VPN : %s\n\n" "$TS_SUMMARY"
    else
        printf "  • NFSv4 Vault Server : %s (Subnet %s)\n\n" "$NFS_STATE" "${LAB_SUBNET:-auto}"
    fi
fi

# ==============================================================================
# 9. STAGE 7: FACTORY DEFAULT USER MIGRATION & PURGE
# ==============================================================================
if [[ -z "$CLI_STAGE_DIR" && "$TARGET_BOARD" != "espressif-esp32p4" && -n "$FACTORY_USER" && "$FACTORY_USER" != "$ADMIN_USER" ]]; then
    if id -u "$FACTORY_USER" >/dev/null 2>&1 || [[ -d "/home/${FACTORY_USER}" ]]; then
        if [[ "$REAL_USER" == "$ADMIN_USER" ]]; then
            brak_prog 98 "Stage 7/7: Purging factory user '${FACTORY_USER}' -> '${ADMIN_USER}'" 50 "utils/purge-user.sh ${FACTORY_USER}"
            log_step "7. Migrating Artifacts & Purging Factory Default User ('${FACTORY_USER}' -> '${ADMIN_USER}')"
            "$RVDK_BIN" utils/purge-user.sh "$FACTORY_USER" \
                --to-user "$ADMIN_USER" \
                --extra-dotdir .brakerrak \
                --mount-point "$MOUNT_POINT" \
                --nfs-mount "$NFS_MOUNT_POINT"
            echo ""
        else
            log_brak "Factory user '${FACTORY_USER}' still exists (active session: '${REAL_USER}'). Log in as '${ADMIN_USER}' and re-run 'sudo brakerrak' to migrate ~/.brakerrak & purge '${FACTORY_USER}'."
        fi
    fi
fi

rm -f "$APT_STAMP_FILE" 2>/dev/null || true
brak_prog 100 "${TARGET_HOSTNAME} (${NODE_ROLE}) Forge Complete!" 100 "All RVDK stages complete"
brak_prog_cleanup
log_ok "${TARGET_HOSTNAME} (${NODE_ROLE}) Forge Complete!"
