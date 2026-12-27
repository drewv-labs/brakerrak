#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerRak Core Runtime, Safe Env I/O & Silicon Resolution Library
# Path: brakerrak/src/scripts/lib-common.sh
#
# Provides:
#   • Standardized ANSI logging (brak_log_init, log_brak, log_info, log_step,
#     log_ok, log_skip, log_warn, log_fatal)
#   • SSH-forwarded locale hygiene (brak_sanitize_locale)
#   • Strict CLI flag argument validation (brak_require_arg)
#   • Safe caller identity resolution without `eval` (brak_resolve_user)
#   • Root-owned runtime directory management (brak_runtime_dir)
#   • Atomic same-directory file writer (brak_atomic_write)
#   • System-wide node.env path & legacy migration helper (brak_resolve_node_env)
#   • Non-executing key-value .env loader supporting multiline values (brak_load_kv_env)
#   • Safe, expansion-free node.env serializer (brak_write_node_env)
#   • Unified Device-Tree & --target silicon resolver (brak_resolve_silicon)
#   • Canonical 6-role & hierarchical --tune mappers (brak_normalize_role,
#     brak_legacy_role_default_tune, brak_role_to_rvdk_tune, brak_normalize_tune,
#     brak_tune_base, brak_tune_accel, brak_validate_role_tune)
#   • Injectable bare-metal AI accelerator & native NPU probes
#     (brak_soc_has_native_npu, brak_detect_ai_accelerator, brak_detect_all_ai_accelerators)
#   • Canonical riscv32/staged MCU target predicate (brak_is_riscv32_mcu_target)
# ==============================================================================

if [[ "${_BRAKERRAK_COMMON_SOURCED:-0}" == "1" ]]; then
    if [[ "${BASHPID:-$$}" != "${_BRAK_TRAP_PID:-}" ]]; then
        _BRAK_LEGACY_TMPFILES_PID="${BASHPID:-$$}"
    fi
    return 0
fi
_BRAKERRAK_COMMON_SOURCED="1"

export BRAKERRAK_SYSTEM_ENGINE_DIR="/usr/local/share/brakerrak/engine"
export BRAKERRAK_SYSTEM_ETC_DIR="/etc/brakerrak"
export BRAKERRAK_SYSTEM_NODE_ENV="/etc/brakerrak/node.env"

BRAKERRAK_NODE_ENV_KEYS=(
    NODE_ROLE
    TARGET_HOSTNAME
    TARGET_ARCH
    STORAGE_MEDIA
    ADMIN_USER
    LAB_SUBNET
    RVDK_TUNE_PROFILE
    BRAKERRAK_EDITION
    PIGEON_ROLE
    NVME_DEV
    MOUNT_POINT
    NFS_MOUNT_POINT
    VG_NAME
    LV_NAME
    FS_LABEL
    NFS_LV_NAME
    NFS_FS_LABEL
    WITH_RAID
    RAID_ARRAYS_JSON
    ENABLE_POSTGRES
    ENABLE_MQTT_BROKER
    MQTT_PORT
    ENABLE_NFS_SERVER
    NFS_BACKEND
    SHARE_ORT_SNAPSHOT
)

_BRAK_LOG_TAG="${_BRAK_LOG_TAG:-BRAKERRAK}"

if [[ -z "${_BRAK_TMPFILES+x}" ]]; then
    _BRAK_TMPFILES=()
fi
if [[ -z "${_BRAK_OWNED_TMPFILES+x}" ]]; then
    _BRAK_OWNED_TMPFILES=()
fi
if [[ -z "${_BRAK_EXIT_HOOKS+x}" ]]; then
    _BRAK_EXIT_HOOKS=()
fi
if [[ -z "${_BRAK_EXIT_RAN+x}" ]]; then
    _BRAK_EXIT_RAN="0"
fi
if [[ -z "${_BRAK_ROOT_PID+x}" ]]; then
    _BRAK_ROOT_PID="${BASHPID:-$$}"
fi
if [[ -z "${_BRAK_TRAP_PID+x}" ]]; then
    _BRAK_TRAP_PID="${BASHPID:-$$}"
fi
if [[ -z "${_BRAK_LEGACY_TMPFILES_PID+x}" ]]; then
    _BRAK_LEGACY_TMPFILES_PID="${BASHPID:-$$}"
fi

brak_log_init() {
    _BRAK_LOG_TAG="${1:-BRAKERRAK}"
}

log_brak()  { printf "\033[1;35m[%s]\033[0m %s\n" "${_BRAK_LOG_TAG}" "$1"; }
log_info()  { printf "\033[1;35m[%s]\033[0m %s\n" "${_BRAK_LOG_TAG}" "$1"; }
log_step()  { printf "\n\033[1;36m=== [%s] %s ===\033[0m\n" "$(date +%H:%M:%S)" "$1"; }
log_ok()    { printf "\033[1;32m  [OK]\033[0m %s\n" "$1"; }
log_skip()  { printf "\033[1;33m[SKIP]\033[0m %s\n" "$1"; }
log_warn()  { printf "\033[1;33m[WARN]\033[0m %s\n" "$1" >&2; }
log_fatal() { printf "\033[1;31m[%s:FATAL]\033[0m %s\n" "${_BRAK_LOG_TAG}" "$1" >&2; exit 1; }

# Sanitize SSH-forwarded LC_* (e.g. macOS SendEnv) before Day-0 locale-gen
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

# Fail fast when a flag expecting a value is missing its argument or receives another flag.
# Usage: brak_require_arg "$1" "${2:-}"
brak_require_arg() {
    local flag="${1:-}"
    local val="${2:-}"
    if [[ -z "$val" || "$val" == -* ]]; then
        log_fatal "Option '${flag}' requires an argument."
    fi
    return 0
}

# Safely resolve invoking user, primary group, and home directory strictly via
# getent passwd / dscl / standard home fallbacks (ZERO `eval`).
# Exports: REAL_USER, REAL_GRP, REAL_HOME
brak_resolve_user() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        REAL_USER="$(id -un 2>/dev/null || echo "${USER:-root}")"
    else
        REAL_USER="${SUDO_USER:-$(logname 2>/dev/null || id -un 2>/dev/null || echo root)}"
    fi
    if [[ ! "$REAL_USER" =~ ^[a-zA-Z0-9._-]+$ ]]; then
        REAL_USER="root"
    fi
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
    return 0
}

# Create and return a private 0700 runtime directory.
# Uses root-owned /run/brakerrak on Linux as root; falls back to mktemp -d (0700)
# on macOS or unprivileged invocations.
brak_runtime_dir() {
    local dir=""
    if [[ -n "${BRAKERRAK_RUNTIME_DIR:-}" && -d "${BRAKERRAK_RUNTIME_DIR}" && ! -L "${BRAKERRAK_RUNTIME_DIR}" ]]; then
        printf '%s\n' "${BRAKERRAK_RUNTIME_DIR}"
        return 0
    fi

    if [[ "$(uname -s)" == "Linux" && "${EUID:-$(id -u)}" -eq 0 && -d /run ]]; then
        dir="/run/brakerrak"
        if [[ -L "$dir" ]]; then
            log_fatal "Refusing symlink runtime directory: ${dir}"
        fi
        install -d -m 0700 -o 0 -g 0 "$dir"
        printf '%s\n' "$dir"
        return 0
    fi

    dir="$(mktemp -d "${TMPDIR:-/tmp}/brakerrak.XXXXXX")"
    chmod 0700 "$dir"
    printf '%s\n' "$dir"
    return 0
}

_brak_tmp_manifest_path() {
    local owner_pid="${1:-${BASHPID:-$$}}"
    local base_dir="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"
    base_dir="${base_dir%/}"
    local uid_val="${UID:-$(id -u 2>/dev/null || echo 0)}"
    printf '%s/.brak-tmp-%s-%s\n' "$base_dir" "$uid_val" "$owner_pid"
}

_brak_cleanup_tmpfiles() {
    local cur_pid="${BASHPID:-$$}"
    local _tf

    # Clean entries owned by this specific shell PID (safe across pipeline subshells)
    local -a remaining_owned=()
    for _tf in ${_BRAK_OWNED_TMPFILES[@]+"${_BRAK_OWNED_TMPFILES[@]}"}; do
        [[ -n "$_tf" ]] || continue
        if [[ "$_tf" == "${cur_pid}:"* ]]; then
            local owned_path="${_tf#*:}"
            [[ -n "$owned_path" ]] && rm -rf -- "$owned_path" 2>/dev/null || true
        else
            remaining_owned+=("$_tf")
        fi
    done
    _BRAK_OWNED_TMPFILES=(${remaining_owned[@]+"${remaining_owned[@]}"})

    # Clean legacy _BRAK_TMPFILES only in the shell PID that sourced lib-common.sh or called brak_prog_init
    if [[ "$cur_pid" == "${_BRAK_LEGACY_TMPFILES_PID:-}" ]]; then
        for _tf in ${_BRAK_TMPFILES[@]+"${_BRAK_TMPFILES[@]}"}; do
            [[ -n "$_tf" ]] && rm -rf -- "$_tf" 2>/dev/null || true
        done
        _BRAK_TMPFILES=()
    fi

    # Only clean the subshell manifest belonging to this exiting shell PID
    local manifest=""
    manifest="$(_brak_tmp_manifest_path "$cur_pid")"
    if [[ -n "$manifest" && -f "$manifest" && ! -L "$manifest" && -O "$manifest" ]]; then
        while IFS= read -r _tf || [[ -n "$_tf" ]]; do
            [[ -n "$_tf" ]] && rm -rf -- "$_tf" 2>/dev/null || true
        done < "$manifest"
        rm -f -- "$manifest" 2>/dev/null || true
    fi
}

_brak_append_exit_hook() {
    local candidate="${1:-}"
    [[ -n "$candidate" ]] || return 0
    local existing
    for existing in ${_BRAK_EXIT_HOOKS[@]+"${_BRAK_EXIT_HOOKS[@]}"}; do
        if [[ "$existing" == "$candidate" ]]; then
            return 0
        fi
    done
    _BRAK_EXIT_HOOKS+=("$candidate")
}

_brak_run_exit_hooks() {
    local rc=$?
    if [[ "${_BRAK_EXIT_RAN:-0}" == "1" ]]; then
        return "$rc"
    fi
    _BRAK_EXIT_RAN="1"

    local hook
    local i
    for (( i=${#_BRAK_EXIT_HOOKS[@]}-1; i>=0; i-- )); do
        hook="${_BRAK_EXIT_HOOKS[i]}"
        [[ -n "$hook" ]] || continue
        if declare -F "$hook" >/dev/null 2>&1; then
            "$hook" "$rc" || true
        elif [[ "$hook" == __BRAK_RAW_TRAP__:* ]]; then
            local raw_cmd="${hook#__BRAK_RAW_TRAP__:}"
            eval "$raw_cmd" || true
        fi
    done
    return "$rc"
}

_brak_on_signal() {
    local sig="$1"
    _brak_run_exit_hooks
    trap - "$sig" EXIT
    kill -"$sig" "${BASHPID:-$$}"
}

# Register a cleanup callback to run in LIFO (reverse registration) order on
# EXIT/INT/TERM without double-running or clobbering prior EXIT traps.
# Usage: brak_register_exit_hook <function_name>
brak_register_exit_hook() {
    local fn="${1:-}"
    [[ -n "$fn" ]] || return 1

    local cur_pid="${BASHPID:-$$}"
    if [[ "${_BRAK_TRAP_PID:-}" != "$cur_pid" ]]; then
        _BRAK_EXIT_RAN="0"
        _BRAK_TRAP_PID="$cur_pid"
        # Do not inherit parent shell callbacks into forked subshells/pipelines;
        # keep _brak_cleanup_tmpfiles at the bottom of the LIFO stack so tmpfiles are removed last.
        _BRAK_EXIT_HOOKS=(_brak_cleanup_tmpfiles)
    fi

    local cur_exit_trap=""
    cur_exit_trap="$(trap -p EXIT 2>/dev/null || true)"
    if [[ -n "$cur_exit_trap" && "$cur_exit_trap" != *"_brak_run_exit_hooks"* ]]; then
        local prior_cmd="$cur_exit_trap"
        prior_cmd="${prior_cmd#trap -- \'}"
        prior_cmd="${prior_cmd%\' EXIT}"
        prior_cmd="${prior_cmd//\'\\\'\'/\'}"
        if [[ -n "$prior_cmd" ]]; then
            if declare -F "$prior_cmd" >/dev/null 2>&1; then
                _brak_append_exit_hook "$prior_cmd"
            else
                _brak_append_exit_hook "__BRAK_RAW_TRAP__:${prior_cmd}"
            fi
        fi
    fi

    _brak_append_exit_hook "$fn"

    trap '_brak_run_exit_hooks' EXIT
    trap '_brak_on_signal INT' INT
    trap '_brak_on_signal TERM' TERM
    return 0
}

# Create a private temp file (or directory with -d) registered for cleanup on EXIT/INT/TERM.
# Supports both subshell capture `f="$(brak_mktemp)"` and direct `-v var` assignment.
# Usage: brak_mktemp [-d] [-v var_name] [template]
brak_mktemp() {
    local is_dir="false"
    local out_var=""
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -d) is_dir="true"; shift ;;
            -v)
                brak_require_arg "$1" "${2:-}"
                out_var="$2"
                shift 2
                ;;
            --) shift; break ;;
            *) break ;;
        esac
    done

    local template="${1:-${TMPDIR:-/tmp}/brakerrak.XXXXXX}"
    local created=""
    if [[ "$is_dir" == "true" ]]; then
        created="$(mktemp -d "$template")"
        chmod 0700 "$created"
    else
        created="$(mktemp "$template")"
        chmod 0600 "$created"
    fi

    if (( ${BASH_SUBSHELL:-0} > 0 )); then
        local owner_pid="${_BRAK_TRAP_PID:-${BASHPID:-$$}}"
        local manifest=""
        manifest="$(_brak_tmp_manifest_path "$owner_pid")"
        (
            set -o noclobber
            : > "$manifest"
        ) 2>/dev/null || true
        if [[ -f "$manifest" && ! -L "$manifest" && -O "$manifest" ]]; then
            chmod 0600 "$manifest" 2>/dev/null || true
            printf '%s\n' "$created" >> "$manifest"
        fi
    else
        _BRAK_OWNED_TMPFILES+=("${BASHPID:-$$}:${created}")
        brak_register_exit_hook _brak_cleanup_tmpfiles
    fi

    if [[ -n "$out_var" ]]; then
        printf -v "$out_var" '%s' "$created"
    else
        printf '%s\n' "$created"
    fi
}

# Atomically write stdin to <target_path> via same-directory temp file + mv -f.
# Usage: brak_atomic_write <target_path> [octal_mode=0644] [owner:group]
brak_atomic_write() {
    local target_path="$1"
    local file_mode="${2:-0644}"
    local owner_group="${3:-}"

    local dir base tmp_file
    dir="$(dirname "$target_path")"
    base="$(basename "$target_path")"
    mkdir -p "$dir"

    brak_register_exit_hook _brak_cleanup_tmpfiles

    tmp_file="$(mktemp "${dir}/.${base}.brak.XXXXXX")"
    _BRAK_OWNED_TMPFILES+=("${BASHPID:-$$}:${tmp_file}")

    cat > "$tmp_file"
    chmod "$file_mode" "$tmp_file"
    if [[ -n "$owner_group" && "${EUID:-$(id -u)}" -eq 0 ]]; then
        chown "$owner_group" "$tmp_file"
    fi
    mv -f "$tmp_file" "$target_path"
}

# Resolve per-node configuration path (/etc/brakerrak/node.env), respecting
# BRAKERRAK_NODE_ENV override and transparently migrating legacy ~/.brakerrak/node.env
# when --migrate is passed as root.
# Exports: NODE_ENV
brak_resolve_node_env() {
    local do_migrate="false"
    if [[ "${1:-}" == "--migrate" ]]; then
        do_migrate="true"
    fi

    if [[ -z "${REAL_HOME:-}" || -z "${REAL_GRP:-}" ]]; then
        brak_resolve_user
    fi

    if [[ -n "${BRAKERRAK_NODE_ENV:-}" ]]; then
        NODE_ENV="$BRAKERRAK_NODE_ENV"
        export NODE_ENV
        return 0
    fi

    NODE_ENV="$BRAKERRAK_SYSTEM_NODE_ENV"
    local legacy_env="${REAL_HOME}/.brakerrak/node.env"

    if [[ ! -f "$NODE_ENV" && -f "$legacy_env" ]]; then
        if [[ "$do_migrate" == "true" && "${EUID:-$(id -u)}" -eq 0 ]]; then
            install -d -m 0755 -o 0 -g 0 "$BRAKERRAK_SYSTEM_ETC_DIR"
            brak_atomic_write "$NODE_ENV" 0640 "0:${REAL_GRP}" < "$legacy_env"
            rm -f "$legacy_env" 2>/dev/null || true
            log_ok "Migrated legacy node configuration ${legacy_env} -> ${NODE_ENV}"
        elif [[ ! -r "$NODE_ENV" && -r "$legacy_env" ]]; then
            NODE_ENV="$legacy_env"
        fi
    fi

    export NODE_ENV
    return 0
}

# Internal helper: check whether a shell variable named $1 is currently non-empty
# without using `eval`.
_brak_var_is_nonempty() {
    local _name="$1"
    if [[ -n "${ZSH_VERSION:-}" ]]; then
        local _decl=""
        _decl="$(typeset -p "$_name" 2>/dev/null || true)"
        [[ -n "$_decl" && "$_decl" != *="''" && "$_decl" != *='""' && "$_decl" != *"=${_name}" ]]
        return $?
    fi
    [[ -n "${!_name:-}" ]]
}

# Internal helper: unescape sentinel-masked double-quoted string content into _BRAK_UNESC_OUT.
_brak_unescape_dq_masked() {
    local s="$1"
    local _s_bs=$'\x01'
    local _s_dq=$'\x02'
    s="${s//${_s_dq}/\"}"
    s="${s//\\\$/\$}"
    s="${s//\\\`/\`}"
    s="${s//${_s_bs}/\\}"
    _BRAK_UNESC_OUT="$s"
}

# Safe, non-executing key-value .env parser supporting unquoted, single-quoted,
# double-quoted, and multiline single/double-quoted values (e.g. RAID_ARRAYS_JSON).
# NEVER executes shell commands or expands variables. Preserves explicit empty
# assignments such as LAB_SUBNET="".
#
# Usage: brak_load_kv_env <env_file> [--preserve-existing] [ALLOWED_KEY ...]
#   When no ALLOWED_KEY arguments are provided, defaults to BRAKERRAK_NODE_ENV_KEYS.
brak_load_kv_env() {
    local env_file="${1:-}"
    shift || return 1
    [[ -n "$env_file" && -r "$env_file" ]] || return 1

    local preserve="false"
    if [[ "${1:-}" == "--preserve-existing" ]]; then
        preserve="true"
        shift
    fi

    local allowed_list=""
    if [[ $# -gt 0 ]]; then
        allowed_list=" $* "
    else
        allowed_list=" ${BRAKERRAK_NODE_ENV_KEYS[*]} "
    fi

    local _s_bs=$'\x01'
    local _s_dq=$'\x02'
    local _BRAK_UNESC_OUT=""
    local in_quote=""
    local ml_key=""
    local ml_val=""
    local ml_allowed="false"

    local raw_line line key val rest masked closing_part
    while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
        line="${raw_line%$'\r'}"

        if [[ "$in_quote" == "'" ]]; then
            if [[ "$line" == *"'"* ]]; then
                closing_part="${line%%\'*}"
                ml_val+=$'\n'"${closing_part}"
                if [[ "$ml_allowed" == "true" ]]; then
                    if [[ "$preserve" != "true" ]] || ! _brak_var_is_nonempty "$ml_key"; then
                        printf -v "$ml_key" '%s' "$ml_val"
                    fi
                fi
                in_quote=""
                ml_key=""
                ml_val=""
                ml_allowed="false"
            else
                ml_val+=$'\n'"${line}"
            fi
            continue
        fi

        if [[ "$in_quote" == '"' ]]; then
            masked="${line//\\\\/${_s_bs}}"
            masked="${masked//\\\"/${_s_dq}}"
            if [[ "$masked" == *'"'* ]]; then
                closing_part="${masked%%\"*}"
                _brak_unescape_dq_masked "$closing_part"
                ml_val+=$'\n'"${_BRAK_UNESC_OUT}"
                if [[ "$ml_allowed" == "true" ]]; then
                    if [[ "$preserve" != "true" ]] || ! _brak_var_is_nonempty "$ml_key"; then
                        printf -v "$ml_key" '%s' "$ml_val"
                    fi
                fi
                in_quote=""
                ml_key=""
                ml_val=""
                ml_allowed="false"
            else
                _brak_unescape_dq_masked "$masked"
                ml_val+=$'\n'"${_BRAK_UNESC_OUT}"
            fi
            continue
        fi

        # Trim leading whitespace
        line="${line#"${line%%[![:space:]]*}"}"
        [[ -z "$line" || "$line" == \#* ]] && continue

        if [[ "$line" == export[[:space:]]* ]]; then
            line="${line#export}"
            line="${line#"${line%%[![:space:]]*}"}"
        fi
        [[ "$line" == *=* ]] || continue

        key="${line%%=*}"
        val="${line#*=}"
        # Trim trailing whitespace on key
        key="${key%"${key##*[![:space:]]}"}"
        [[ "$key" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue

        local is_allowed="false"
        if [[ "$allowed_list" == *" ${key} "* ]]; then
            is_allowed="true"
        fi

        # Trim leading whitespace on value
        val="${val#"${val%%[![:space:]]*}"}"

        if [[ "${val:0:1}" == "'" ]]; then
            rest="${val:1}"
            if [[ "$rest" == *"'"* ]]; then
                val="${rest%%\'*}"
                if [[ "$is_allowed" == "true" ]]; then
                    if [[ "$preserve" != "true" ]] || ! _brak_var_is_nonempty "$key"; then
                        printf -v "$key" '%s' "$val"
                    fi
                fi
            else
                in_quote="'"
                ml_key="$key"
                ml_val="$rest"
                ml_allowed="$is_allowed"
            fi
            continue
        fi

        if [[ "${val:0:1}" == '"' ]]; then
            rest="${val:1}"
            masked="${rest//\\\\/${_s_bs}}"
            masked="${masked//\\\"/${_s_dq}}"
            if [[ "$masked" == *'"'* ]]; then
                closing_part="${masked%%\"*}"
                _brak_unescape_dq_masked "$closing_part"
                val="$_BRAK_UNESC_OUT"
                if [[ "$is_allowed" == "true" ]]; then
                    if [[ "$preserve" != "true" ]] || ! _brak_var_is_nonempty "$key"; then
                        printf -v "$key" '%s' "$val"
                    fi
                fi
            else
                in_quote='"'
                ml_key="$key"
                _brak_unescape_dq_masked "$masked"
                ml_val="$_BRAK_UNESC_OUT"
                ml_allowed="$is_allowed"
            fi
            continue
        fi

        # Unquoted value: strip trailing whitespace and inline comment preceded by whitespace
        val="${val%%[[:space:]]#*}"
        val="${val%"${val##*[![:space:]]}"}"
        if [[ "$is_allowed" == "true" ]]; then
            if [[ "$preserve" != "true" ]] || ! _brak_var_is_nonempty "$key"; then
                printf -v "$key" '%s' "$val"
            fi
        fi
    done < "$env_file"

    if [[ -n "$in_quote" ]]; then
        log_warn "Unterminated quoted value for '${ml_key}' in ${env_file}; ignored."
    fi
    return 0
}

# Format a single-line KEY="ESCAPED_VALUE" line without shell expansion hazards.
_brak_emit_dq_kv() {
    local k="$1"
    local v="$2"
    local nl=$'\n' cr=$'\r'
    v="${v//"$nl"/ }"
    v="${v//"$cr"/}"
    v="${v//\\/\\\\}"
    v="${v//\"/\\\"}"
    v="${v//\$/\\\$}"
    v="${v//\`/\\\`}"
    printf '%s="%s"\n' "$k" "$v"
}

# Format a potentially multiline value safely (single-quoted if no `'`, else escaped double-quoted).
_brak_emit_json_kv() {
    local k="$1"
    local v="$2"
    local cr=$'\r'
    v="${v//"$cr"/}"
    if [[ "$v" != *"'"* ]]; then
        printf "%s='%s'\n" "$k" "$v"
    else
        v="${v//\\/\\\\}"
        v="${v//\"/\\\"}"
        v="${v//\$/\\\$}"
        v="${v//\`/\\\`}"
        printf '%s="%s"\n' "$k" "$v"
    fi
}

# Safely serialize BrakerRak node.env atomically without unquoted <<EOF expansion bugs.
# Usage: brak_write_node_env [target_path] [owner:group] [octal_mode]
brak_write_node_env() {
    local target_path="${1:-${NODE_ENV:-$BRAKERRAK_SYSTEM_NODE_ENV}}"
    local owner_group="${2:-}"
    local file_mode="${3:-0640}"

    if [[ -z "$owner_group" && "${EUID:-$(id -u)}" -eq 0 ]]; then
        if [[ -z "${REAL_GRP:-}" ]]; then
            brak_resolve_user
        fi
        owner_group="0:${REAL_GRP:-0}"
    fi

    local parent_dir
    parent_dir="$(dirname "$target_path")"
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        install -d -m 0755 -o 0 -g 0 "$parent_dir"
    else
        mkdir -p "$parent_dir"
    fi

    local eff_role="${NODE_ROLE:-brakerbox}"
    local default_tune
    default_tune="$(brak_role_to_rvdk_tune "$eff_role")"

    {
        printf '# ==============================================================================\n'
        printf '# DREW-V Labs // BrakerRak Node Configuration (%s)\n' "$target_path"
        printf '# Role Personas: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox\n'
        printf '# ==============================================================================\n'
        _brak_emit_dq_kv "NODE_ROLE" "$eff_role"
        _brak_emit_dq_kv "TARGET_HOSTNAME" "${TARGET_HOSTNAME:-}"
        _brak_emit_dq_kv "TARGET_ARCH" "${TARGET_ARCH:-riscv64}"
        _brak_emit_dq_kv "STORAGE_MEDIA" "${STORAGE_MEDIA:-nvme}"
        _brak_emit_dq_kv "ADMIN_USER" "${ADMIN_USER:-}"
        _brak_emit_dq_kv "LAB_SUBNET" "${LAB_SUBNET-}"
        _brak_emit_dq_kv "RVDK_TUNE_PROFILE" "${RVDK_TUNE_PROFILE:-$default_tune}"
        _brak_emit_dq_kv "BRAKERRAK_EDITION" "${BRAKERRAK_EDITION:-}"
        _brak_emit_dq_kv "PIGEON_ROLE" "${PIGEON_ROLE:-pigeoneer}"
        printf '\n# Hot NVMe Storage (Dual-LVM carves NFS_MOUNT_POINT when ENABLE_NFS_SERVER=true & WITH_RAID=false)\n'
        _brak_emit_dq_kv "NVME_DEV" "${NVME_DEV:-/dev/nvme0n1}"
        _brak_emit_dq_kv "MOUNT_POINT" "${MOUNT_POINT:-/mnt/nvme_pgdata}"
        _brak_emit_dq_kv "NFS_MOUNT_POINT" "${NFS_MOUNT_POINT:-/mnt/nfs_vault}"
        _brak_emit_dq_kv "VG_NAME" "${VG_NAME:-vg_braker}"
        _brak_emit_dq_kv "LV_NAME" "${LV_NAME:-lv_pgdata}"
        _brak_emit_dq_kv "FS_LABEL" "${FS_LABEL:-PGDATA_NVME}"
        _brak_emit_dq_kv "NFS_LV_NAME" "${NFS_LV_NAME:-lv_nfsvault}"
        _brak_emit_dq_kv "NFS_FS_LABEL" "${NFS_FS_LABEL:-NFS_VAULT}"
        printf '\n# Optional USB/SATA Btrfs RAID 10 Arrays (Default: false / empty array)\n'
        _brak_emit_dq_kv "WITH_RAID" "${WITH_RAID:-false}"
        _brak_emit_json_kv "RAID_ARRAYS_JSON" "${RAID_ARRAYS_JSON:-[]}"
        printf '\n# Role Services (Toggle via role flip or explicit overrides)\n'
        _brak_emit_dq_kv "ENABLE_POSTGRES" "${ENABLE_POSTGRES:-true}"
        _brak_emit_dq_kv "ENABLE_MQTT_BROKER" "${ENABLE_MQTT_BROKER:-false}"
        _brak_emit_dq_kv "MQTT_PORT" "${MQTT_PORT:-1883}"
        _brak_emit_dq_kv "ENABLE_NFS_SERVER" "${ENABLE_NFS_SERVER:-false}"
        printf '# NFSv4 Server Backend: ganesha (default) | kernel (nfs-kernel-server override) | auto\n'
        _brak_emit_dq_kv "NFS_BACKEND" "${NFS_BACKEND:-ganesha}"
        printf '\n# Opt-In Community RISC-V Telemetry Commons\n'
        _brak_emit_dq_kv "SHARE_ORT_SNAPSHOT" "${SHARE_ORT_SNAPSHOT:-false}"
    } | brak_atomic_write "$target_path" "$file_mode" "$owner_group"
}

# Normalize role alias -> canonical 6-role name in `src/roles/<role>.env`
# (`brakerbox` | `babbagebox` | `blaisebox` | `thingbox` | `devbox` | `mulebox`).
# Retired legacy `*bench` aliases normalize to `devbox` for brownfield upgrade safety.
brak_normalize_role() {
    local raw="${1:-brakerbox}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="$(tr '[:upper:]' '[:lower:]' <<< "$raw")"
    case "$raw" in
        prod|broker|databroker|brakerbox|brakbox|brx)                 printf 'brakerbox\n' ;;
        babbagebox|babbox|bab|gpuprod)                                printf 'babbagebox\n' ;;
        blaisebox|blabox|bla|npuprod)                                 printf 'blaisebox\n' ;;
        thingbox|thgbox|tbx|tbox|iotprod)                             printf 'thingbox\n' ;;
        devbox|dev)                                                   printf 'devbox\n' ;;
        mulebox|mulbox|mul|mule)                                      printf 'mulebox\n' ;;
        devbench|devbnch)                                             printf 'devbox\n' ;;
        bench|databench|brakerbench|brakbnch|brh)                     printf 'devbox\n' ;;
        babbagebench|babbnch|bah|gpubench)                            printf 'devbox\n' ;;
        npubench|mlbench)                                             printf 'devbox\n' ;;
        thingbench|thgbnch|tbh|tbench|iotbench)                       printf 'devbox\n' ;;
        *)                                                            printf '\n' ;;
    esac
}

# Return the implied default `--tune` token (`data` | `ai` | `iot` | `base`) ONLY when
# <raw_role> is a retired legacy `*bench` alias; return empty string for all canonical roles.
brak_legacy_role_default_tune() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="$(tr '[:upper:]' '[:lower:]' <<< "$raw")"
    case "$raw" in
        bench|databench|brakerbench|brakbnch|brh)
            printf 'data\n' ;;
        babbagebench|babbnch|bah|gpubench|npubench|mlbench)
            printf 'ai\n' ;;
        thingbench|thgbnch|tbh|tbench|iotbench)
            printf 'iot\n' ;;
        devbench|devbnch)
            printf 'base\n' ;;
        *)
            printf '\n' ;;
    esac
}

# Map BrakerRak NODE_ROLE -> canonical default tune (`data` | `ai` | `iot` | `base`).
# Preserves brownfield default tune if a raw legacy `*bench` alias is passed directly.
brak_role_to_rvdk_tune() {
    local raw="${1:-brakerbox}"
    local legacy_hint
    legacy_hint="$(brak_legacy_role_default_tune "$raw")"
    if [[ -n "$legacy_hint" ]]; then
        printf '%s\n' "$legacy_hint"
        return 0
    fi
    local canon
    canon="$(brak_normalize_role "$raw")"
    case "$canon" in
        thingbox)              printf 'iot\n' ;;
        babbagebox|blaisebox)  printf 'ai\n' ;;
        devbox|mulebox)        printf 'base\n' ;;
        *)                     printf 'data\n' ;;
    esac
}

# Normalize `--tune` token/alias -> canonical hierarchical tune profile
# (`base` | `data` | `iot` | `ai` | `ai:blackhole` | `ai:hailo` | `ai:gpu` | `ai:native`),
# or empty string if invalid.
brak_normalize_tune() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="$(tr '[:upper:]' '[:lower:]' <<< "$raw")"
    case "$raw" in
        base|neutral|none|stock|clean|agnostic)              printf 'base\n' ;;
        data|datatuned)                                      printf 'data\n' ;;
        iot|iottuned|edge-iot|sensor|mcu)                    printf 'iot\n' ;;
        ai|aituned|ml|edge-ai|edge-ml|ai:auto)               printf 'ai\n' ;;
        ai:blackhole|ai:tenstorrent|ai:tt|ai:p150|ai:p150a)  printf 'ai:blackhole\n' ;;
        ai:hailo|ai:hailo8|ai:hailo10|ai:hailo10h)           printf 'ai:hailo\n' ;;
        ai:gpu|ai:amd|ai:nvidia|ai:dgpu)                     printf 'ai:gpu\n' ;;
        ai:native|native|ai:onboard|ai:soc|ai:npu)           printf 'ai:native\n' ;;
        *)                                                   printf '\n' ;;
    esac
}

# Extract base tune (`base` | `data` | `iot` | `ai`) from a tune profile.
# `rvdk deeptune` strictly accepts `data | ai | iot` (never `base` or `ai:<subtarget>`).
brak_tune_base() {
    local canon
    canon="$(brak_normalize_tune "${1:-}")"
    case "$canon" in
        ai|ai:*)       printf 'ai\n' ;;
        base|data|iot) printf '%s\n' "$canon" ;;
        *)             printf '\n' ;;
    esac
}

# Extract explicit AI accelerator sub-target (`blackhole` | `hailo` | `gpu` | `native`),
# or empty string for lazy `ai` / non-AI tunes.
brak_tune_accel() {
    local canon
    canon="$(brak_normalize_tune "${1:-}")"
    case "$canon" in
        ai:*) printf '%s\n' "${canon#ai:}" ;;
        *)    printf '\n' ;;
    esac
}

# Validate role-vs-tune (+ silicon) compatibility matrix.
# Emits concrete remediation error on stderr and returns 1 on violation.
# Usage: brak_validate_role_tune <role> <tune> [target_board] [stage_dir]
brak_validate_role_tune() {
    local raw_role="${1:-}"
    local raw_tune="${2:-}"
    local target_board="${3:-}"
    local stage_dir="${4:-}"

    local canon_role canon_tune base_tune accel_sub
    canon_role="$(brak_normalize_role "$raw_role")"
    if [[ -z "$canon_role" ]]; then
        printf "Unknown role '%s' (expected: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox)\n" "$raw_role" >&2
        return 1
    fi

    canon_tune="$(brak_normalize_tune "$raw_tune")"
    if [[ -z "$canon_tune" ]]; then
        printf "Unknown --tune profile '%s' (expected: base | data | iot | ai | ai:blackhole | ai:hailo | ai:gpu | ai:native)\n" "$raw_tune" >&2
        return 1
    fi

    base_tune="$(brak_tune_base "$canon_tune")"
    accel_sub="$(brak_tune_accel "$canon_tune")"

    case "$canon_role" in
        brakerbox)
            if [[ "$canon_tune" != "data" ]]; then
                printf "Role 'brakerbox' only supports '--tune data' (got '--tune %s'). Use '--role devbox --tune %s' for non-data workloads.\n" "$canon_tune" "$canon_tune" >&2
                return 1
            fi
            ;;
        babbagebox|blaisebox)
            if [[ "$base_tune" != "ai" ]]; then
                printf "Role '%s' only supports '--tune ai' or '--tune ai:<blackhole|hailo|gpu|native>' (got '--tune %s'). Use '--role devbox --tune %s' for non-AI workloads.\n" "$canon_role" "$canon_tune" "$canon_tune" >&2
                return 1
            fi
            ;;
        thingbox)
            if [[ "$canon_tune" != "iot" ]]; then
                printf "Role 'thingbox' only supports '--tune iot' (got '--tune %s'). Use '--role devbox --tune %s' for non-IoT workloads.\n" "$canon_tune" "$canon_tune" >&2
                return 1
            fi
            ;;
        devbox|mulebox)
            ;;
    esac

    if [[ "$target_board" == "espressif-esp32p4" || -n "$stage_dir" ]]; then
        if [[ "$canon_role" == "mulebox" ]]; then
            printf "Role 'mulebox' is a non-RISC-V supplemental DevBox and is unsupported on %s (riscv32/staged MCU target). Use '--role devbox' or '--role thingbox' instead.\n" "${target_board:-espressif-esp32p4}" >&2
            return 1
        fi
        if [[ "$canon_tune" == "data" ]]; then
            printf "Tune '--tune data' is unsupported on %s (riscv32 nommu MCU target lacks MMU/PCIe/PostgreSQL 18; supported tunes: base | iot | ai | ai:native).\n" "${target_board:-espressif-esp32p4}" >&2
            return 1
        fi
        case "$accel_sub" in
            blackhole|hailo|gpu)
                printf "PCIe accelerator tune '--tune %s' is unsupported on %s (no PCIe bus on riscv32/staged MCU target; supported AI tunes: ai | ai:native).\n" "$canon_tune" "${target_board:-espressif-esp32p4}" >&2
                return 1
                ;;
        esac
    fi

    return 0
}

# Return 0 iff <target_board> has a verified onboard/SoC-integrated NPU or AI vector engine.
brak_soc_has_native_npu() {
    local board="${1:-${TARGET_BOARD:-}}"
    board="$(tr '[:upper:]' '[:lower:]' <<< "$board")"
    case "$board" in
        eswin-eic7700x|spacemit-k1|spacemit-k3|espressif-esp32p4)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

# Probe live kernel device, sysfs, and Device-Tree nodes for an onboard NPU.
# Respects BRAKERRAK_SYSFS_ROOT, BRAKERRAK_DEV_ROOT, BRAKERRAK_DT_ROOT overrides for unit testing.
_brak_has_live_native_npu() {
    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    local dev_root="${BRAKERRAK_DEV_ROOT:-/dev}"
    local dt_root="${BRAKERRAK_DT_ROOT:-/proc/device-tree}"
    sysfs="${sysfs%/}"
    dev_root="${dev_root%/}"
    dt_root="${dt_root%/}"

    local _p
    for _p in \
        "${dev_root}"/eswin_npu* \
        "${dev_root}"/npu* \
        "${dev_root}"/rknpu* \
        "${dev_root}"/galcore* \
        "${sysfs}"/class/npu* \
        "${sysfs}"/class/misc/*npu* \
        "${sysfs}"/devices/platform/*npu* \
        "${sysfs}"/devices/platform/soc/*npu* \
        "${sysfs}"/bus/platform/drivers/eswin_npu \
        "${sysfs}"/module/eic7700_npu \
        "${dt_root}"/*npu*; do
        if [[ -e "$_p" || -L "$_p" ]]; then
            return 0
        fi
    done
    return 1
}

# Deterministic AI accelerator presence detector (`blackhole` | `hailo` | `gpu` | `native`).
# Respects BRAKERRAK_SYSFS_ROOT, BRAKERRAK_DEV_ROOT, BRAKERRAK_DT_ROOT overrides.
# Usage: brak_detect_ai_accelerator <blackhole|hailo|gpu|native> [target_board]
brak_detect_ai_accelerator() {
    local kind="${1:-}"
    local board="${2:-${TARGET_BOARD:-}}"
    kind="$(tr '[:upper:]' '[:lower:]' <<< "$kind")"

    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"

    local _dev _v _d _cls _ccss
    case "$kind" in
        blackhole)
            for _dev in "${sysfs}"/bus/pci/devices/*; do
                [[ -r "${_dev}/vendor" ]] || continue
                _v="$(tr -d '[:space:]' < "${_dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
                [[ "$_v" == "0x1e52" ]] || continue
                if [[ -r "${_dev}/device" ]]; then
                    _d="$(tr -d '[:space:]' < "${_dev}/device" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
                    # Reject legacy non-Blackhole Tenstorrent silicon (0xfaca Grayskull, 0x401e Wormhole)
                    if [[ "$_d" == "0xfaca" || "$_d" == "0x401e" ]]; then
                        continue
                    fi
                fi
                return 0
            done
            return 1
            ;;
        hailo)
            for _dev in "${sysfs}"/bus/pci/devices/*; do
                [[ -r "${_dev}/vendor" ]] || continue
                _v="$(tr -d '[:space:]' < "${_dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
                [[ "$_v" == "0x1e60" ]] && return 0
            done
            return 1
            ;;
        gpu)
            for _dev in "${sysfs}"/bus/pci/devices/*; do
                [[ -r "${_dev}/vendor" && -r "${_dev}/class" ]] || continue
                _v="$(tr -d '[:space:]' < "${_dev}/vendor" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
                case "$_v" in
                    0x1002|0x10de|0x8086) ;;
                    *) continue ;;
                esac
                _cls="$(tr -d '[:space:]' < "${_dev}/class" 2>/dev/null | tr '[:upper:]' '[:lower:]' || true)"
                _cls="${_cls#0x}"
                (( ${#_cls} >= 4 )) || continue
                _ccss="${_cls:0:4}"
                case "$_ccss" in
                    0300|0302|0380|0b40|1200) return 0 ;;
                esac
            done
            return 1
            ;;
        native)
            if brak_soc_has_native_npu "$board"; then
                return 0
            fi
            if _brak_has_live_native_npu; then
                return 0
            fi
            return 1
            ;;
        *)
            return 1
            ;;
    esac
}

# Probe all AI accelerator classes in priority order (`blackhole` -> `hailo` -> `gpu`,
# falling back to `native` when no discrete PCIe accelerator is present).
# Outputs each detected target name on its own line.
brak_detect_all_ai_accelerators() {
    local board="${1:-${TARGET_BOARD:-}}"
    local found_pcie="false"
    local kind
    for kind in blackhole hailo gpu; do
        if brak_detect_ai_accelerator "$kind" "$board"; then
            printf '%s\n' "$kind"
            found_pcie="true"
        fi
    done
    if [[ "$found_pcie" != "true" ]] && brak_detect_ai_accelerator "native" "$board"; then
        printf 'native\n'
    fi
    return 0
}

# Format a concrete fail-fast diagnostic naming the missing hardware, expected PCI vendor ID
# or SoC capability, and valid alternatives.
brak_describe_missing_ai_accelerator() {
    local kind="${1:-}"
    local board="${2:-${TARGET_BOARD:-unknown}}"
    case "$kind" in
        blackhole)
            printf "Pre-flight hardware check FAILED for '--tune ai:blackhole': no Tenstorrent Blackhole PCIe accelerator (vendor 0x1e52, excluding legacy 0xfaca/0x401e) detected on %s. Verify PCIe seating/power or use '--tune ai' (lazy auto-detect) / '--tune base'." "$board"
            ;;
        hailo)
            printf "Pre-flight hardware check FAILED for '--tune ai:hailo': no Hailo-8/10H PCIe NPU (vendor 0x1e60) detected on %s. Verify M.2/PCIe seating or use '--tune ai' (lazy auto-detect) / '--tune base'." "$board"
            ;;
        gpu)
            printf "Pre-flight hardware check FAILED for '--tune ai:gpu': no discrete PCIe GPU (vendor 0x1002 AMD, 0x10de NVIDIA, or 0x8086 Intel with display/3D/accel PCI class 0300/0302/0380/0b40/1200) detected on %s. Verify PCIe seating or use '--tune ai' / '--tune base'." "$board"
            ;;
        native)
            printf "Pre-flight hardware check FAILED for '--tune ai:native': target SoC '%s' has no verified onboard NPU/AI engine and no live NPU device node was found under /dev, /sys, or /proc/device-tree (supported native NPU SoCs: eswin-eic7700x, spacemit-k1, spacemit-k3, espressif-esp32p4). Use '--tune ai' / '--tune ai:<pcie-accel>' / '--tune base'." "$board"
            ;;
        *)
            printf "Pre-flight hardware check FAILED for unknown AI accelerator target '%s' on %s." "$kind" "$board"
            ;;
    esac
}

# Return 0 iff target is a staged or riscv32 MCU Sensor Node (e.g. espressif-esp32p4),
# explicitly excluding riscv64 Linux SBCs running on SD media (--media sd).
# Usage: brak_is_riscv32_mcu_target <target_board> <target_arch> <stage_dir>
brak_is_riscv32_mcu_target() {
    local target_board="${1:-}"
    local target_arch="${2:-}"
    local stage_dir="${3:-}"
    if [[ "$target_board" == "espressif-esp32p4" || "$target_arch" == "riscv32" || -n "$stage_dir" ]]; then
        return 0
    fi
    return 1
}

# Returns 0 if <mnt> matches a critical OS or swap mountpoint.
_brak_is_critical_mountpoint() {
    local mnt="${1:-}"
    [[ -n "$mnt" ]] || return 1
    while [[ "$mnt" != "/" && "$mnt" == */ ]]; do
        mnt="${mnt%/}"
    done
    case "$mnt" in
        /|/boot|/boot/*|/usr|/var|/var/log|/var/lib|/home|/etc|/opt|/root|/srv|"[SWAP]")
            return 0
            ;;
    esac
    return 1
}

# Query mountpoints for <dev> and descendants via `lsblk`, splitting multi-mount separators.
_brak_lsblk_mountpoints() {
    local dev="${1:-}"
    [[ -n "$dev" ]] || return 0
    command -v lsblk >/dev/null 2>&1 || return 0

    local out=""
    if ! out="$(lsblk -nr -o MOUNTPOINTS "$dev" 2>/dev/null)"; then
        out="$(lsblk -nr -o MOUNTPOINT "$dev" 2>/dev/null || true)"
    fi
    [[ -n "$out" ]] || return 0

    awk '{
        gsub(/\\x0[aA]/, "\n")
        gsub(/\\n/, "\n")
        n = split($0, parts, "\n")
        for (i = 1; i <= n; i++) {
            if (parts[i] != "") print parts[i]
        }
    }' <<< "$out"
}

# Recursively resolve a mount/swap source device <src> via `lsblk -ndo PKNAME` and
# sysfs slaves to check whether it resides on <target_dev>.
_brak_source_backs_disk() {
    local src="${1:-}"
    local target_dev="${2:-}"
    local depth="${3:-0}"
    local visited="${4:- }"

    [[ -n "$src" && -n "$target_dev" ]] || return 1
    (( depth < 16 )) || return 1

    local src_real target_real src_kname src_orig_kname target_kname target_orig_kname
    src_real="$(readlink -f "$src" 2>/dev/null || echo "$src")"
    target_real="$(readlink -f "$target_dev" 2>/dev/null || echo "$target_dev")"
    src_kname="${src_real##*/}"
    src_orig_kname="${src##*/}"
    target_kname="${target_real##*/}"
    target_orig_kname="${target_dev##*/}"

    if [[ "$src" == "$target_dev" || "$src_real" == "$target_real" \
          || ( -n "$src_kname" && "$src_kname" == "$target_kname" ) \
          || ( -n "$src_orig_kname" && "$src_orig_kname" == "$target_orig_kname" ) ]]; then
        return 0
    fi

    local visit_key="${src_kname:-$src}"
    [[ "$visited" == *" ${visit_key} "* ]] && return 1
    visited="${visited}${visit_key} "
    if [[ -n "$src_orig_kname" && "$src_orig_kname" != "$visit_key" ]]; then
        visited="${visited}${src_orig_kname} "
    fi

    local -a parent_candidates=()
    if command -v lsblk >/dev/null 2>&1; then
        local pk_out="" pk_line
        pk_out="$(lsblk -ndo PKNAME "$src" 2>/dev/null || true)"
        if [[ -z "$pk_out" && "$src_real" != "$src" ]]; then
            pk_out="$(lsblk -ndo PKNAME "$src_real" 2>/dev/null || true)"
        fi
        while IFS= read -r pk_line; do
            pk_line="${pk_line#"${pk_line%%[![:space:]]*}"}"
            pk_line="${pk_line%"${pk_line##*[![:space:]]}"}"
            [[ -n "$pk_line" ]] || continue
            if [[ "$pk_line" == /* ]]; then
                parent_candidates+=("$pk_line")
            else
                parent_candidates+=("/dev/${pk_line}")
            fi
        done <<< "$pk_out"
    fi

    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    local slave_dir="${sysfs}/class/block/${src_kname}/slaves"
    if [[ -n "$src_kname" && -d "$slave_dir" ]] && compgen -G "${slave_dir}/*" >/dev/null 2>&1; then
        local _s
        for _s in "${slave_dir}"/*; do
            [[ -e "$_s" ]] || continue
            parent_candidates+=("/dev/$(basename "$_s")")
        done
    fi

    local cand cand_kname
    for cand in ${parent_candidates[@]+"${parent_candidates[@]}"}; do
        [[ -n "$cand" ]] || continue
        cand_kname="${cand##*/}"
        if [[ "$cand_kname" == "$visit_key" || "$cand_kname" == "$src_orig_kname" ]]; then
            continue
        fi
        if _brak_source_backs_disk "$cand" "$target_dev" $(( depth + 1 )) "$visited"; then
            return 0
        fi
    done

    return 1
}

# Returns 0 if <dev> (whole disk or partition) backs a critical OS filesystem
# (/, /boot*, /usr, /var, /home, etc.) or active SWAP.
# Respects BRAKERRAK_SYSFS_ROOT and BRAKERRAK_PROC_SWAPS for unit testing.
brak_device_backs_os_or_swap() {
    local dev="${1:-}"
    [[ -n "$dev" ]] || return 1

    local mnt
    while IFS= read -r mnt; do
        [[ -n "$mnt" ]] || continue
        if _brak_is_critical_mountpoint "$mnt"; then
            return 0
        fi
    done < <(_brak_lsblk_mountpoints "$dev")

    if command -v findmnt >/dev/null 2>&1; then
        local tgt src
        while IFS=' ' read -r tgt src; do
            [[ -n "$tgt" && -n "$src" ]] || continue
            src="${src%%\[*}"
            [[ "$src" == /* ]] || continue
            if _brak_is_critical_mountpoint "$tgt" && _brak_source_backs_disk "$src" "$dev"; then
                return 0
            fi
        done < <(findmnt -rn -o TARGET,SOURCE 2>/dev/null || true)
    fi

    local swaps_file="${BRAKERRAK_PROC_SWAPS:-/proc/swaps}"
    if [[ -r "$swaps_file" ]]; then
        local swap_src
        while IFS= read -r swap_src; do
            [[ "$swap_src" == /* ]] || continue
            if _brak_source_backs_disk "$swap_src" "$dev"; then
                return 0
            fi
        done < <(awk 'NR>1 {print $1}' "$swaps_file" 2>/dev/null || true)
    fi

    return 1
}

# List whole-disk NVMe namespaces that do NOT back the active OS or SWAP.
# Optional $1: device path to exclude from results.
brak_list_non_os_nvme_disks() {
    local exclude_dev="${1:-}"
    local exclude_real=""
    [[ -n "$exclude_dev" ]] && exclude_real="$(readlink -f "$exclude_dev" 2>/dev/null || echo "$exclude_dev")"

    local -a candidates=()
    if command -v lsblk >/dev/null 2>&1; then
        local line path dtype
        while IFS= read -r line; do
            [[ -n "$line" ]] || continue
            read -r path dtype _ <<< "$line"
            [[ "$path" == /dev/nvme* ]] || continue
            if [[ -n "$dtype" && "$dtype" != "disk" ]]; then
                continue
            fi
            if [[ -z "$dtype" && ! "$path" =~ ^/dev/nvme[0-9]+n[0-9]+$ ]]; then
                continue
            fi
            candidates+=("$path")
        done < <(lsblk -dn -o PATH,TYPE 2>/dev/null || true)
    fi

    local sysfs="${BRAKERRAK_SYSFS_ROOT:-/sys}"
    sysfs="${sysfs%/}"
    if (( ${#candidates[@]} == 0 )) && compgen -G "${sysfs}/block/nvme*" >/dev/null 2>&1; then
        local sys_node
        for sys_node in "${sysfs}"/block/nvme*; do
            [[ -e "$sys_node" ]] || continue
            candidates+=("/dev/$(basename "$sys_node")")
        done
    fi

    local cand cand_real
    for cand in ${candidates[@]+"${candidates[@]}"}; do
        cand_real="$(readlink -f "$cand" 2>/dev/null || echo "$cand")"
        if [[ -n "$exclude_dev" && ( "$cand" == "$exclude_dev" || "$cand_real" == "$exclude_real" ) ]]; then
            continue
        fi
        if ! brak_device_backs_os_or_swap "$cand"; then
            printf '%s\n' "$cand"
        fi
    done
    return 0
}

# Unify Device-Tree (/proc/device-tree/model), /etc/rvdk/kit.env, and --target
# silicon resolution using vendor-qualified patterns (no bare K3/K1/M1 globs).
#
# Usage: brak_resolve_silicon [requested_target] [dt_model_override]
# Exports: TARGET_BOARD, TARGET_TAG, DT_MODEL, FACTORY_USER, STORAGE_MEDIA
# Sets (shell-local, NOT exported): TARGET_ARCH — GNU Make reserves TARGET_ARCH
# for compiler flags in its built-in COMPILE.c rule; exporting bare 'riscv64'
# breaks downstream C/deb source builds (e.g. PostgreSQL 18.7).
# Returns: 0 on successful resolution, 1 if unrecognized.
brak_resolve_silicon() {
    local requested=""
    if [[ $# -ge 1 ]]; then
        requested="$1"
    else
        requested="${TARGET_BOARD:-}"
    fi
    local dt_override="${2:-}"
    local dt_model="Unknown"
    local board=""
    local tag=""
    local factory_user=""

    if [[ -n "$dt_override" ]]; then
        dt_model="$dt_override"
    fi

    if [[ -z "$requested" && -z "$dt_override" && -r /etc/rvdk/kit.env ]]; then
        local RVDK_SOC_SLUG="" RVDK_DT_MODEL="" RVDK_BOARD_TAG="" RVDK_FACTORY_USER=""
        brak_load_kv_env /etc/rvdk/kit.env RVDK_SOC_SLUG RVDK_DT_MODEL RVDK_BOARD_TAG RVDK_FACTORY_USER || true
        if [[ -n "$RVDK_SOC_SLUG" ]]; then
            board="$RVDK_SOC_SLUG"
            dt_model="${RVDK_DT_MODEL:-Unknown}"
            tag="${RVDK_BOARD_TAG:-}"
            factory_user="${RVDK_FACTORY_USER:-}"
        fi
    fi

    if [[ "$dt_model" == "Unknown" && -r /proc/device-tree/model ]]; then
        dt_model="$(tr -d '\0' < /proc/device-tree/model 2>/dev/null || echo "Unknown")"
    fi

    if [[ -n "$requested" ]]; then
        board="$requested"
    fi

    if [[ -z "$board" ]]; then
        local dt_lc
        dt_lc="$(tr '[:upper:]' '[:lower:]' <<< "$dt_model")"
        case "$dt_lc" in
            *"premier p550"*)
                board="eswin-eic7700x"; tag="p550" ;;
            *"megrez"*)
                board="eswin-eic7700x"; tag="megrez" ;;
            *"starpro64"*)
                board="eswin-eic7700x"; tag="starpro64" ;;
            *"eic7700"*)
                board="eswin-eic7700x"; tag="p550" ;;
            *"unmatched"*|*"fu740"*)
                board="sifive-fu740"; tag="unmatched" ;;
            *"visionfive 2 lite"*|*"vf2 lite"*|*"jh7110s"*|*"jh-7110s"*)
                board="starfive-jh7110"; tag="vf2lite"; factory_user="user" ;;
            *"visionfive 2"*|*"vf2"*)
                board="starfive-jh7110"; tag="vf2"; factory_user="user" ;;
            *"milk-v mars"*|*"milkv-mars"*|*"milkv mars"*|*"starfive"*"mars"*)
                board="starfive-jh7110"; tag="mars"; factory_user="user" ;;
            *"star64"*)
                board="starfive-jh7110"; tag="star64"; factory_user="user" ;;
            *"orangepi-rv2"*|*"orangepi rv2"*|*"orange pi rv2"*)
                board="spacemit-k1"; tag="rv2"; factory_user="orangepi" ;;
            *"orangepi-r2s"*|*"orangepi r2s"*|*"orange pi r2s"*)
                board="spacemit-k1"; tag="r2s"; factory_user="orangepi" ;;
            *"orangepi-rv"*|*"orangepi rv"*|*"orange pi rv"*)
                board="starfive-jh7110"; tag="opirv"; factory_user="user" ;;
            *"jh7110"*|*"jh-7110"*)
                board="starfive-jh7110"; tag="vf2"; factory_user="user" ;;
            *"aibox-k3"*|*"firefly-k3"*|*"firefly k3"*|*"firefly"*k3*)
                board="spacemit-k3"; tag="aiboxk3" ;;
            *"jupiter 2"*|*"jupiter2"*|*"jupiter-2"*|*"k3-pico"*|*"k3 pico"*|*"spacemit k3"*|*"spacemit-k3"*|*"spacemit"*k3*)
                board="spacemit-k3"; tag="jupiter2" ;;
            *"bpi-f3"*|*"banana pi f3"*|*"bananapi-f3"*)
                board="spacemit-k1"; tag="bpif3" ;;
            *"bpi-cm6"*|*"banana pi cm6"*|*"bananapi-cm6"*)
                board="spacemit-k1"; tag="bpicm6" ;;
            *"milk-v jupiter"*|*"milkv-jupiter"*|*"milkv jupiter"*|*"jupiter"*|*"spacemit k1"*|*"spacemit-k1"*|*"spacemit m1"*|*"spacemit-m1"*|*"spacemit x60"*|*"spacemit"*|*"ky x1"*|*"ky-x1"*|*"muse pi"*|*"muse book"*)
                board="spacemit-k1"; tag="jptr1" ;;
            *"milk-v titan"*|*"milkv-titan"*|*"milkv titan"*|*"ultrarisc"*"dp1000"*|*"ultrarisc"*|*"dp1000"*)
                board="ultrarisc-dp1000"; tag="titan" ;;
            *"tenstorrent"*"atlantis"*|*"atlantis"*|*"ascalon"*)
                board="tenstorrent-atlantis"; tag="atlantis" ;;
            *"esp32-p4-wifi6"*|*"waveshare esp32-p4"*|*"esp32-p4"*|*"esp32p4"*)
                board="espressif-esp32p4"; tag="p4" ;;
            *)
                TARGET_BOARD=""
                TARGET_TAG=""
                DT_MODEL="$dt_model"
                FACTORY_USER=""
                TARGET_ARCH=""
                STORAGE_MEDIA=""
                export TARGET_BOARD TARGET_TAG DT_MODEL FACTORY_USER STORAGE_MEDIA
                return 1
                ;;
        esac
    else
        local board_lc
        board_lc="$(tr '[:upper:]' '[:lower:]' <<< "$board")"
        case "$board_lc" in
            eswin-eic7700x|eswin/eic7700x|sifive-p550|sifive/p550|p550|premier-p550)
                board="eswin-eic7700x"; [[ -z "$tag" ]] && tag="p550" ;;
            milkv-megrez|milkv/megrez|megrez)
                board="eswin-eic7700x"; [[ -z "$tag" ]] && tag="megrez" ;;
            pine64-starpro64|pine64/starpro64|starpro64)
                board="eswin-eic7700x"; [[ -z "$tag" ]] && tag="starpro64" ;;
            sifive-fu740|sifive/fu740|sifive-unmatched|sifive/unmatched|unmatched|fu740)
                board="sifive-fu740"; [[ -z "$tag" ]] && tag="unmatched" ;;
            starfive-vf2-lite|starfive/vf2-lite|vf2-lite|vf2lite)
                board="starfive-jh7110"; [[ -z "$tag" ]] && tag="vf2lite" ;;
            milkv-mars|milkv/mars|mars)
                board="starfive-jh7110"; [[ -z "$tag" ]] && tag="mars" ;;
            pine64-star64|pine64/star64|star64)
                board="starfive-jh7110"; [[ -z "$tag" ]] && tag="star64" ;;
            orangepi-rv|orangepi/rv|opirv)
                board="starfive-jh7110"; [[ -z "$tag" ]] && tag="opirv" ;;
            starfive-jh7110|starfive/jh7110|starfive-vf2|starfive/vf2|vf2|visionfive2)
                board="starfive-jh7110"; [[ -z "$tag" ]] && tag="vf2" ;;
            orangepi-rv2|orangepi/rv2|rv2)
                board="spacemit-k1"; [[ -z "$tag" ]] && tag="rv2" ;;
            orangepi-r2s|orangepi/r2s|r2s)
                board="spacemit-k1"; [[ -z "$tag" ]] && tag="r2s" ;;
            bananapi-f3|bananapi/f3|bpi-f3|bpif3)
                board="spacemit-k1"; [[ -z "$tag" ]] && tag="bpif3" ;;
            bananapi-cm6|bananapi/cm6|bpi-cm6|bpicm6)
                board="spacemit-k1"; [[ -z "$tag" ]] && tag="bpicm6" ;;
            spacemit-k1|spacemit/k1|milkv-jupiter|milkv/jupiter|jupiter|jptr1|muse-pi|musepi)
                board="spacemit-k1"; [[ -z "$tag" ]] && tag="jptr1" ;;
            firefly-aibox-k3|firefly/aibox-k3|aibox-k3|aiboxk3)
                board="spacemit-k3"; [[ -z "$tag" ]] && tag="aiboxk3" ;;
            spacemit-k3|spacemit/k3|spacemit-k3-pico-itx|k3-pico-itx|milkv-jupiter2|milkv-jupiter-2|milkv/jupiter2|milk-v/jupiter2|milk-v/jupiter-2|jupiter2|jupiter-2)
                board="spacemit-k3"; [[ -z "$tag" ]] && tag="jupiter2" ;;
            ultrarisc-dp1000|ultrarisc/dp1000|milkv-titan|milkv/titan|titan|dp1000)
                board="ultrarisc-dp1000"; [[ -z "$tag" ]] && tag="titan" ;;
            tenstorrent-atlantis|tenstorrent/atlantis|atlantis|ascalon)
                board="tenstorrent-atlantis"; [[ -z "$tag" ]] && tag="atlantis" ;;
            espressif-esp32p4|espressif/esp32p4|waveshare-esp32-p4-wifi6|waveshare/esp32-p4-wifi6|waveshare-esp32-p4|waveshare/esp32-p4|waveshare-p4|waveshare/p4|esp32-p4-wifi6|esp32-p4-wifi6-dev-kit|esp32-p4|esp32p4|p4)
                board="espressif-esp32p4"; tag="p4" ;;
            generic-riscv64|generic|riscv64)
                board="generic-riscv64"; [[ -z "$tag" ]] && tag="node" ;;
            generic-amd64|generic-x86_64|amd64|x86_64|x86-64|x64)
                board="generic-amd64"; [[ -z "$tag" ]] && tag="amd64" ;;
            generic-arm64|generic-aarch64|arm64|aarch64)
                board="generic-arm64"; [[ -z "$tag" ]] && tag="arm64" ;;
            *)
                if [[ ! "$board_lc" =~ ^[a-z0-9][a-z0-9._-]*$ ]]; then
                    TARGET_BOARD=""
                    TARGET_TAG=""
                    DT_MODEL="$dt_model"
                    FACTORY_USER=""
                    TARGET_ARCH=""
                    STORAGE_MEDIA=""
                    export TARGET_BOARD TARGET_TAG DT_MODEL FACTORY_USER STORAGE_MEDIA
                    return 1
                fi
                board="$board_lc"
                [[ -z "$tag" ]] && tag="node"
                ;;
        esac
    fi

    if [[ -z "$factory_user" ]]; then
        case "$board" in
            starfive-jh7110) factory_user="user" ;;
        esac
    fi

    local target_arch="riscv64"
    local storage_media="nvme"
    case "$board" in
        espressif-esp32p4)
            target_arch="riscv32"
            storage_media="sd"
            ;;
        generic-amd64)
            target_arch="amd64"
            ;;
        generic-arm64)
            target_arch="arm64"
            ;;
    esac

    TARGET_BOARD="$board"
    TARGET_TAG="${tag:-node}"
    DT_MODEL="$dt_model"
    FACTORY_USER="$factory_user"
    TARGET_ARCH="$target_arch"
    STORAGE_MEDIA="$storage_media"
    export TARGET_BOARD TARGET_TAG DT_MODEL FACTORY_USER STORAGE_MEDIA
    return 0
}

# Normalize BrakerRak Build Edition tune token -> canonical edition slug, or empty string.
# Editions live strictly in BrakerRak (`src/deeptune/{role}-{target}-{edition}.sh`) and
# NEVER pass directly to `rvdk deeptune --tune` (RVDK only accepts generic `data|ai|iot`).
brak_normalize_edition_tune() {
    local raw="${1:-}"
    raw="${raw#"${raw%%[![:space:]]*}"}"
    raw="${raw%"${raw##*[![:space:]]}"}"
    raw="$(tr '[:upper:]' '[:lower:]' <<< "$raw")"
    case "$raw" in
        blackdrive|singledrive)              printf 'blackdrive\n' ;;
        bidrive|blackdrive+)               printf 'bidrive\n' ;;
        blackvault)                          printf 'blackvault\n' ;;
        decanic|10gbe)                       printf 'decanic\n' ;;
        inferbase)                           printf 'inferbase\n' ;;
        slonik)                              printf 'slonik\n' ;;
        ganesha|nfs-ganesha)                 printf 'ganesha\n' ;;
        rockdrive)                           printf 'rockdrive\n' ;;
        rockvault)                           printf 'rockvault\n' ;;
        blackhole|p150a)                     printf 'blackhole\n' ;;
        hailohive)                           printf 'hailohive\n' ;;
        hailo8l|hailo-8l)                    printf 'hailo8l\n' ;;
        hailo8|hailo-8)                      printf 'hailo8\n' ;;
        hailo10h|hailo-10h|hailo10)          printf 'hailo10h\n' ;;
        a100)                                printf 'a100\n' ;;
        kyx1|ky-x1)                          printf 'kyx1\n' ;;
        rockai)                              printf 'rockai\n' ;;
        eswin20t|eswin-20t|eic7700-npu)      printf 'eswin20t\n' ;;
        *)                                   printf '\n' ;;
    esac
}

# Map canonical Edition -> underlying RVDK hierarchical tune (`data` | `ai:blackhole` | `ai:hailo` | `ai:native`).
brak_edition_to_rvdk_tune() {
    local ed
    ed="$(brak_normalize_edition_tune "${1:-}")"
    case "$ed" in
        blackdrive|bidrive|blackvault|decanic|inferbase|slonik|ganesha|rockdrive|rockvault)
            printf 'data\n' ;;
        blackhole)
            printf 'ai:blackhole\n' ;;
        hailohive|hailo8l|hailo8|hailo10h)
            printf 'ai:hailo\n' ;;
        a100|kyx1|rockai|eswin20t)
            printf 'ai:native\n' ;;
        *)
            printf '\n' ;;
    esac
}

# Map canonical Edition -> primary production role owner (`brakerbox` | `babbagebox` | `blaisebox`).
brak_edition_owner_role() {
    local ed
    ed="$(brak_normalize_edition_tune "${1:-}")"
    case "$ed" in
        blackdrive|bidrive|blackvault|decanic|inferbase|slonik|ganesha|rockdrive|rockvault)
            printf 'brakerbox\n' ;;
        blackhole|hailohive)
            printf 'babbagebox\n' ;;
        hailo8l|hailo8|hailo10h|a100|kyx1|rockai|eswin20t)
            printf 'blaisebox\n' ;;
        *)
            printf '\n' ;;
    esac
}

# Emit pure-service Edition defaults as space-separated KEY=VAL tokens (empty for standard editions).
brak_edition_service_defaults() {
    local ed
    ed="$(brak_normalize_edition_tune "${1:-}")"
    case "$ed" in
        slonik)
            printf 'ENABLE_POSTGRES=true ENABLE_MQTT_BROKER=false ENABLE_NFS_SERVER=false\n' ;;
        ganesha)
            printf 'ENABLE_POSTGRES=false ENABLE_MQTT_BROKER=false ENABLE_NFS_SERVER=true NFS_BACKEND=ganesha\n' ;;
        *)
            printf '\n' ;;
    esac
}

# Validate role-vs-Edition compatibility (+ silicon constraints).
# Usage: brak_validate_role_edition <role> <edition> [target_board] [stage_dir]
brak_validate_role_edition() {
    local raw_role="${1:-}"
    local raw_ed="${2:-}"
    local target_board="${3:-}"
    local stage_dir="${4:-}"

    local canon_role canon_ed owner_role rvdk_tune
    canon_role="$(brak_normalize_role "$raw_role")"
    if [[ -z "$canon_role" ]]; then
        printf "Unknown role '%s' (expected: brakerbox | babbagebox | blaisebox | thingbox | devbox | mulebox)\n" "$raw_role" >&2
        return 1
    fi

    canon_ed="$(brak_normalize_edition_tune "$raw_ed")"
    if [[ -z "$canon_ed" ]]; then
        printf "Unknown BrakerRak edition '%s'\n" "$raw_ed" >&2
        return 1
    fi

    owner_role="$(brak_edition_owner_role "$canon_ed")"
    rvdk_tune="$(brak_edition_to_rvdk_tune "$canon_ed")"

    case "$canon_role" in
        devbox|mulebox)
            ;;
        *)
            if [[ "$canon_role" != "$owner_role" ]]; then
                printf "Edition '--tune %s' belongs to role '%s' (got '--role %s'). Use '--role %s --tune %s' or '--role devbox --tune %s'.\n" \
                    "$canon_ed" "$owner_role" "$canon_role" "$owner_role" "$canon_ed" "$canon_ed" >&2
                return 1
            fi
            ;;
    esac

    brak_validate_role_tune "$canon_role" "$rvdk_tune" "$target_board" "$stage_dir"
}

# Map board/SoC slug (e.g. milkv/titan, ultrarisc-dp1000, sifive/p550) -> short edition target slug (`titan`, `p550`, ...).
brak_board_short_tag() {
    local raw="${1:-}"
    raw="$(tr '[:upper:]' '[:lower:]' <<< "$raw")"
    case "$raw" in
        milkv/titan|milkv-titan|titan|ultrarisc-dp1000|ultrarisc/dp1000|dp1000)   printf 'titan\n' ;;
        sifive/p550|sifive-p550|p550|eswin-eic7700x|eswin/eic7700x)             printf 'p550\n' ;;
        starfive/vf2|starfive-vf2|vf2|starfive-jh7110)                          printf 'vf2\n' ;;
        starfive/vf2-lite|starfive-vf2-lite|vf2-lite)                           printf 'vf2-lite\n' ;;
        milkv/jupiter2|milk-v/jupiter2|milk-v/jupiter-2|milkv-jupiter2|milkv-jupiter-2|jupiter2|jupiter-2|spacemit-k3|spacemit/k3|k3-pico-itx) printf 'jupiter2\n' ;;
        milkv/jupiter|milkv-jupiter|jupiter)                                    printf 'jupiter\n' ;;
        orangepi/rv2|orangepi-rv2|rv2|spacemit-k1)                              printf 'rv2\n' ;;
        tenstorrent/atlantis|tenstorrent-atlantis|atlantis)                     printf 'atlantis\n' ;;
        waveshare/esp32-p4-wifi6|espressif-esp32p4|p4)                          printf 'p4\n' ;;
        *)
            printf '%s\n' "${raw##*/}"
            ;;
    esac
}

# Map board/SoC slug (e.g. eswin-eic7700x, p550, spacemit-k3, jupiter2) -> default native-NPU edition slug when invoked via `--tune native|ai:native`.
brak_native_edition_for_board() {
    local short_target
    short_target="$(brak_board_short_tag "${1:-}")"
    case "$short_target" in
        p550|megrez|starpro64) printf 'eswin20t\n' ;;
        jupiter2|aiboxk3)      printf 'a100\n' ;;
        *)                     printf '\n' ;;
    esac
}

# Resolve flat edition DeepTune script: `${engine_dir}/src/deeptune/{role}-{target}-{edition}.sh`.
# Falls back to owner role script when invoked under `--role devbox` / `--role mulebox`.
brak_resolve_edition_script() {
    local engine_dir="${1:-}"
    local raw_role="${2:-brakerbox}"
    local raw_board="${3:-}"
    local raw_ed="${4:-}"

    local canon_role canon_ed owner_role short_target candidate
    canon_role="$(brak_normalize_role "$raw_role")"
    canon_ed="$(brak_normalize_edition_tune "$raw_ed")"
    [[ -n "$engine_dir" && -n "$canon_role" && -n "$canon_ed" ]] || return 1
    short_target="$(brak_board_short_tag "$raw_board")"
    [[ -n "$short_target" ]] || return 1

    candidate="${engine_dir}/src/deeptune/${canon_role}-${short_target}-${canon_ed}.sh"
    if [[ -f "$candidate" ]]; then
        printf '%s\n' "$candidate"
        return 0
    fi

    owner_role="$(brak_edition_owner_role "$canon_ed")"
    if [[ "$canon_role" == "devbox" || "$canon_role" == "mulebox" ]] && [[ -n "$owner_role" ]]; then
        candidate="${engine_dir}/src/deeptune/${owner_role}-${short_target}-${canon_ed}.sh"
        if [[ -f "$candidate" ]]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    fi

    return 1
}

brak_list_edition_scripts() {
    local engine_dir="${1:-}"
    local dt_dir="${engine_dir}/src/deeptune"
    printf "BrakerRak Edition DeepTune Store (%s/*.sh):\n" "$dt_dir"
    if [[ ! -d "$dt_dir" ]]; then
        printf "  (none)\n"
        return 0
    fi
    local f base found="false"
    for f in "${dt_dir}"/*.sh; do
        [[ -f "$f" ]] || continue
        found="true"
        base="$(basename "$f" .sh)"
        printf "  • %-36s (%s)\n" "$base" "$f"
    done
    if [[ "$found" == "false" ]]; then
        printf "  (no edition scripts installed yet)\n"
    fi
}

brak_register_exit_hook _brak_cleanup_tmpfiles
