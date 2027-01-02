"""Regression tests for shell safety interlocks, exit hooks, and silicon alias parity."""

from __future__ import annotations

import ast
import os
import re
import shlex
import signal
import subprocess
from collections.abc import Sequence
from pathlib import Path

import pytest

from brakerrak_ort.env import parse_kv_content
from brakerrak_ort.profiles import (
    CANONICAL_TUNES,
    LEGACY_ROLE_DEFAULT_TUNES,
    ROLE_ALIASES,
    ROLE_DEFAULTS,
    SOC_ALIASES,
    SOC_PROFILES,
    TUNE_ALIASES,
    default_tune_for_role,
    detect_soc_from_dt_model,
    legacy_role_default_tune,
    normalize_role,
    normalize_tune,
    resolve_profile,
    split_tune_profile,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
FORGE_SH = REPO_ROOT / "forge.sh"
LIB_COMMON_SH = REPO_ROOT / "src" / "scripts" / "lib-common.sh"
LIB_PROGBAR_SH = REPO_ROOT / "src" / "scripts" / "lib-progbar.sh"
RESET_DAY0_SH = REPO_ROOT / "src" / "scripts" / "reset-day0.sh"
VERIFY_CONVERGENCE_SH = REPO_ROOT / "src" / "scripts" / "verify-convergence.sh"
PROFILES_PY = REPO_ROOT / "brakerrak_ort" / "profiles.py"

# Fallback globs intentionally broader in lib-common.sh than vendor-qualified DT matching in Python.
SHELL_ONLY_DT_FALLBACK_PATTERNS = frozenset(
    {
        '*"starfive"*"mars"*',
        '*"jupiter"*',
        '*"spacemit"*',
    }
)


def _extract_case_block(script_text: str, case_header: str) -> str:
    start = script_text.index(case_header)
    end = script_text.index("esac", start)
    return script_text[start:end]


def _parse_lib_common_cli_aliases() -> dict[str, str]:
    text = LIB_COMMON_SH.read_text(encoding="utf-8")
    cli_block = _extract_case_block(text, 'case "$board_lc" in')
    parsed: dict[str, str] = {}
    pattern = re.compile(r'^\s*([a-z0-9/|_-]+)\)\s*\n\s*board="([^"]+)"', re.MULTILINE)
    for match in pattern.finditer(cli_block):
        aliases_raw, board = match.groups()
        for alias in aliases_raw.split("|"):
            parsed[alias] = board
    assert parsed, "Failed to parse CLI aliases from src/scripts/lib-common.sh"
    return parsed


def _parse_lib_common_dt_patterns() -> list[tuple[str, str, str]]:
    text = LIB_COMMON_SH.read_text(encoding="utf-8")
    dt_block = _extract_case_block(text, 'case "$dt_lc" in')
    parsed: list[tuple[str, str, str]] = []
    pattern = re.compile(r'^\s*([^\n*]*\*[^\n]+)\)\s*\n\s*board="([^"]+)"', re.MULTILINE)
    for match in pattern.finditer(dt_block):
        pats_raw, board = match.groups()
        for raw_pat in pats_raw.strip().split("|"):
            pat = raw_pat.strip()
            sample = " ".join(pat.replace("*", " ").replace('"', "").split())
            parsed.append((pat, sample, board))
    assert parsed, "Failed to parse DT patterns from src/scripts/lib-common.sh"
    return parsed


def _extract_python_dt_tokens() -> dict[str, list[str]]:
    tree = ast.parse(PROFILES_PY.read_text(encoding="utf-8"))
    out: dict[str, list[str]] = {}
    for node in tree.body:
        if isinstance(node, ast.FunctionDef) and node.name == "detect_soc_from_dt_model":
            for stmt in node.body:
                if not isinstance(stmt, ast.If) or not stmt.body:
                    continue
                ret = stmt.body[0]
                if not isinstance(ret, ast.Return) or not isinstance(ret.value, ast.Constant):
                    continue
                if not isinstance(ret.value.value, str):
                    continue
                target_slug = ret.value.value
                tokens = [
                    c.value
                    for c in ast.walk(stmt.test)
                    if isinstance(c, ast.Constant) and isinstance(c.value, str)
                ]
                out.setdefault(target_slug, []).extend(tokens)
    assert out, "Failed to extract DT tokens from brakerrak_ort/profiles.py"
    return out


def _isolated_shell_env(tmp_path: Path) -> dict[str, str]:
    tmp_dir = tmp_path / "tmp"
    xdg_dir = tmp_path / "xdg"
    tmp_dir.mkdir(exist_ok=True)
    xdg_dir.mkdir(exist_ok=True)
    env = os.environ.copy()
    env["TMPDIR"] = str(tmp_dir)
    env["XDG_RUNTIME_DIR"] = str(xdg_dir)
    env["BRAKERRAK_NO_PROGBAR"] = "1"
    env["TERM"] = "dumb"
    return env


def test_cli_alias_parity_between_lib_common_and_profiles() -> None:
    sh_aliases = _parse_lib_common_cli_aliases()

    # Direction 1: Every CLI alias in src/scripts/lib-common.sh matches resolve_profile().
    for alias, sh_slug in sh_aliases.items():
        assert resolve_profile(alias).slug == sh_slug
        assert SOC_ALIASES.get(alias) == sh_slug

    # Direction 2: Exact key-set parity with SOC_ALIASES and live bash brak_resolve_silicon.
    assert set(sh_aliases.keys()) == set(SOC_ALIASES.keys())

    probe_lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    for alias in sorted(SOC_ALIASES):
        q_alias = shlex.quote(alias)
        q_upper = shlex.quote(alias.upper())
        probe_lines.append(
            f"brak_resolve_silicon {q_alias} && printf '%s=%s\\n' {q_alias} \"$TARGET_BOARD\""
        )
        probe_lines.append(
            f"brak_resolve_silicon {q_upper} && printf '%s=%s\\n' {q_upper} \"$TARGET_BOARD\""
        )

    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", "\n".join(probe_lines)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"brak_resolve_silicon failed:\n{proc.stderr}"

    resolved_map: dict[str, str] = {}
    for line in proc.stdout.splitlines():
        key, val = line.split("=", 1)
        resolved_map[key] = val

    for alias, expected_slug in SOC_ALIASES.items():
        assert resolved_map.get(alias) == expected_slug
        assert resolved_map.get(alias.upper()) == expected_slug


def test_dt_model_substring_parity_between_lib_common_and_profiles() -> None:
    dt_patterns = _parse_lib_common_dt_patterns()

    # Verify every DT pattern in src/scripts/lib-common.sh resolves in bash and matches Python.
    probe_lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    for idx, (_, sample, _) in enumerate(dt_patterns):
        probe_lines.append(
            f"brak_resolve_silicon '' {shlex.quote(sample)} && "
            f"printf '%d=%s\\n' {idx} \"$TARGET_BOARD\""
        )

    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", "\n".join(probe_lines)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"brak_resolve_silicon DT resolution failed:\n{proc.stderr}"

    sh_results = dict(line.split("=", 1) for line in proc.stdout.splitlines())
    for idx, (raw_pat, sample, expected_board) in enumerate(dt_patterns):
        assert sh_results.get(str(idx)) == expected_board
        if raw_pat not in SHELL_ONLY_DT_FALLBACK_PATTERNS:
            assert detect_soc_from_dt_model(sample) == expected_board
            assert resolve_profile(None, dt_model=sample).slug == expected_board

    # Reverse direction: every DT token in profiles.py resolves identically in bash.
    py_dt_tokens = _extract_python_dt_tokens()
    rev_lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    expected_rev: list[tuple[str, str]] = []
    for expected_slug, tokens in py_dt_tokens.items():
        for tok in tokens:
            idx = len(expected_rev)
            expected_rev.append((tok, expected_slug))
            rev_lines.append(
                f"brak_resolve_silicon '' {shlex.quote(tok)} && "
                f"printf '%d=%s\\n' {idx} \"$TARGET_BOARD\""
            )

    rev_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", "\n".join(rev_lines)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert rev_proc.returncode == 0, f"Reverse DT resolution failed:\n{rev_proc.stderr}"

    rev_results = dict(line.split("=", 1) for line in rev_proc.stdout.splitlines())
    for idx, (tok, expected_slug) in enumerate(expected_rev):
        assert rev_results.get(str(idx)) == expected_slug
        assert resolve_profile(None, dt_model=tok).slug == expected_slug


@pytest.mark.parametrize(
    "bad_path",
    [
        "/",
        "/mnt",
        "/mnt/",
        "/srv",
        "/var",
        "/home",
        "/etc",
        "/usr",
        "/root",
        "/boot",
        "/mnt/..",
        "/mnt/pgdata/../../etc",
        "/mnt/ ",
        "mnt/pgdata",
        "",
    ],
)
def test_reset_validate_rm_mountpoint_rejects_unsafe_paths(bad_path: str) -> None:
    script = (
        f"source {shlex.quote(str(RESET_DAY0_SH))}\n"
        f"_reset_validate_rm_mountpoint {shlex.quote(bad_path)}\n"
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode != 0, f"Expected rejection for {bad_path!r}"


@pytest.mark.parametrize(
    "good_path",
    [
        "/mnt/pgdata",
        "/srv/warmvault",
        "/var/lib/brakerrak/pgdata",
    ],
)
def test_reset_validate_rm_mountpoint_accepts_safe_paths(good_path: str) -> None:
    script = (
        f"source {shlex.quote(str(RESET_DAY0_SH))}\n"
        f"_reset_validate_rm_mountpoint {shlex.quote(good_path)}\n"
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"Expected acceptance for {good_path!r}: {proc.stderr}"


def test_exit_hook_cleans_mktemp_and_legacy_tmpfiles_on_normal_exit(tmp_path: Path) -> None:
    env = _isolated_shell_env(tmp_path)
    marker_file = tmp_path / "custom_hook_ran"
    script = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
source {shlex.quote(str(LIB_PROGBAR_SH))}
custom_hook() {{
    printf 'ran\\n' > {shlex.quote(str(marker_file))}
}}
brak_prog_init "normal-exit-test"
brak_register_exit_hook custom_hook

brak_mktemp -v tf_direct
tf_sub="$(brak_mktemp)"
brak_mktemp -d -v td_dir
legacy_tf="$(mktemp "${{TMPDIR}}/legacy.XXXXXX")"
_BRAK_TMPFILES+=("$legacy_tf")

[[ -f "$tf_direct" && -f "$tf_sub" && -d "$td_dir" && -f "$legacy_tf" ]]
printf '%s\\n%s\\n%s\\n%s\\n' "$tf_direct" "$tf_sub" "$td_dir" "$legacy_tf"
"""
    proc = subprocess.run(
        ["bash", "-c", script],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    created_paths = [Path(line) for line in proc.stdout.splitlines() if line.strip()]
    assert len(created_paths) == 4
    assert marker_file.read_text(encoding="utf-8") == "ran\n"
    for p in created_paths:
        assert not p.exists(), f"Expected tempfile {p} to be cleaned up on exit"
    assert not list((tmp_path / "xdg").glob(".brak-tmp-*"))


def test_exit_hook_cleans_mktemp_and_legacy_tmpfiles_on_sigterm(tmp_path: Path) -> None:
    env = _isolated_shell_env(tmp_path)
    paths_file = tmp_path / "paths.txt"
    script = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
source {shlex.quote(str(LIB_PROGBAR_SH))}
brak_prog_init "sigterm-test"

brak_mktemp -v tf_direct
tf_sub="$(brak_mktemp)"
legacy_tf="$(mktemp "${{TMPDIR}}/legacy.XXXXXX")"
_BRAK_TMPFILES+=("$legacy_tf")

printf '%s\\n%s\\n%s\\n' "$tf_direct" "$tf_sub" "$legacy_tf" > {shlex.quote(str(paths_file))}
printf 'READY\\n'
sleep 30 &
wait "$!"
"""
    proc = subprocess.Popen(
        ["bash", "-c", script],
        env=env,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert proc.stdout is not None
        ready = proc.stdout.readline().strip()
        assert ready == "READY"
        created_paths = [
            Path(line) for line in paths_file.read_text(encoding="utf-8").splitlines() if line
        ]
        assert len(created_paths) == 3
        for p in created_paths:
            assert p.exists()

        proc.send_signal(signal.SIGTERM)
        rc = proc.wait(timeout=5)
        assert rc == -signal.SIGTERM
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait(timeout=5)

    for p in created_paths:
        assert not p.exists(), f"Expected tempfile {p} to be cleaned up on SIGTERM"
    assert not list((tmp_path / "xdg").glob(".brak-tmp-*"))


def test_parent_tmpfiles_survive_atomic_write_pipeline_and_clean_on_exit(tmp_path: Path) -> None:
    env = _isolated_shell_env(tmp_path)
    target_file = tmp_path / "out" / "node.env"
    script = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
source {shlex.quote(str(LIB_PROGBAR_SH))}
brak_prog_init "pipeline-test"

brak_mktemp -v parent_direct
parent_sub="$(brak_mktemp)"
legacy_tf="$(mktemp "${{TMPDIR}}/legacy.XXXXXX")"
_BRAK_TMPFILES+=("$legacy_tf")

printf 'atomic-payload\\n' | brak_atomic_write {shlex.quote(str(target_file))}

[[ -f "$parent_direct" ]] || {{ echo "parent_direct missing after pipeline" >&2; exit 1; }}
[[ -f "$parent_sub" ]] || {{ echo "parent_sub missing after pipeline" >&2; exit 1; }}
[[ -f "$legacy_tf" ]] || {{ echo "legacy_tf missing after pipeline" >&2; exit 1; }}

printf 'SURVIVED=true\\n'
printf '%s\\n%s\\n%s\\n' "$parent_direct" "$parent_sub" "$legacy_tf"
"""
    proc = subprocess.run(
        ["bash", "-c", script],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    lines = proc.stdout.splitlines()
    assert lines[0] == "SURVIVED=true"
    parent_paths = [Path(line) for line in lines[1:] if line.strip()]
    assert len(parent_paths) == 3

    assert target_file.read_text(encoding="utf-8") == "atomic-payload\n"
    for p in parent_paths:
        assert not p.exists(), f"Expected parent tempfile {p} to be cleaned up on parent exit"
    assert not list((tmp_path / "xdg").glob(".brak-tmp-*"))


@pytest.mark.parametrize(
    ("role", "expected_tune"),
    [
        ("devbox", "base"),
        ("devbench", "base"),
        ("dev", "base"),
        ("bench", "data"),
        ("thingbench", "iot"),
        ("thingbox", "iot"),
        ("tbx", "iot"),
        ("tbh", "iot"),
        ("brakerbox", "data"),
        ("brakerbench", "data"),
        ("databroker", "data"),
        ("databench", "data"),
        ("blaisebox", "ai"),
        ("blabox", "ai"),
        ("bla", "ai"),
        ("npubench", "ai"),
        ("babbagebox", "ai"),
        ("babbagebench", "ai"),
    ],
)
def test_brak_role_to_rvdk_tune_mappings(role: str, expected_tune: str) -> None:
    script = (
        f"source {shlex.quote(str(LIB_COMMON_SH))}\nbrak_role_to_rvdk_tune {shlex.quote(role)}\n"
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.strip() == expected_tune


def test_brak_resolve_silicon_p4_resolves_espressif_esp32p4_and_tag() -> None:
    script = (
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        "brak_resolve_silicon p4\n"
        'printf "%s|%s|devbox-%s\\n" "$TARGET_BOARD" "$TARGET_TAG" "$TARGET_TAG"\n'
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout.strip() == "espressif-esp32p4|p4|devbox-p4"


def _extract_shell_functions(script_path: Path, fn_names: Sequence[str]) -> str:
    text = script_path.read_text(encoding="utf-8")
    chunks: list[str] = []
    for name in fn_names:
        pattern = re.compile(rf"^{re.escape(name)}\(\)\s*\{{.*?^\}}", re.MULTILINE | re.DOTALL)
        match = pattern.search(text)
        assert match is not None, f"Failed to locate shell function {name}() in {script_path}"
        chunks.append(match.group(0))
    return "\n".join(chunks)


def _extract_verify_destructive_re() -> str:
    text = VERIFY_CONVERGENCE_SH.read_text(encoding="utf-8")
    match = re.search(r"^DESTRUCTIVE_RE=.*$", text, re.MULTILINE)
    assert match is not None, "Failed to locate DESTRUCTIVE_RE in src/scripts/verify-convergence.sh"
    return match.group(0)


def _extract_forge_storage_case() -> str:
    text = FORGE_SH.read_text(encoding="utf-8")
    start = text.index("    storage)\n")
    end = text.index("    ort)\n", start)
    return 'case "$ACTION" in\n' + text[start:end] + "esac\n"


def _write_executable(path: Path, content: str) -> Path:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")
    path.chmod(0o755)
    return path


def test_verify_destructive_re_ignores_skip_lines_including_ansi(tmp_path: Path) -> None:
    log_file = tmp_path / "pass2.log"
    log_file.write_text(
        "\n".join(
            [
                "=== [12:00:00] 1. RVDK Day-0 OS ===",
                "[SKIP] Already converged",
                "=== [12:00:01] 2. RVDK Hot NVMe ===",
                "[SKIP] Skipping nvme format /dev/nvme0n1 --lbaf=1 (already 4Kn)",
                "\x1b[1;33m[SKIP]\x1b[0m Skipping mkfs.xfs -s size=4096 /dev/vg_braker/lv_pgdata",
                "  \x1b[1;33m[SKIP]\x1b[0m Skipping mkfs.ext4 on /dev/vg_braker/lv_pgdata",
                "=== [12:00:02] 3. RVDK PostgreSQL 18.7 ===",
                "\x1b[1;33m[SKIP]\x1b[0m Skipping pg_createcluster 18 main\r",
                "[SKIP]: Skipping initdb -D /mnt/nvme_pgdata/pgdata",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_strip_ansi_stream",
            "_verify_filter_non_skip_lines",
            "_verify_check_destructive_pass2_log",
        ),
    )
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            _extract_verify_destructive_re(),
            helpers,
            f"_verify_check_destructive_pass2_log {shlex.quote(str(log_file))}",
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"Expected [SKIP] lines to be ignored:\n{proc.stderr}"


@pytest.mark.parametrize(
    "bad_line",
    [
        "nvme format /dev/nvme0n1 --lbaf=1 --force",
        "\x1b[1;32m[EXEC]\x1b[0m mkfs.xfs -f /dev/vg_braker/lv_pgdata",
        "Running mkfs.ext4 /dev/vg_braker/lv_pgdata",
        "pg_createcluster 18 main --start",
        "\x1b[1;31m[ERR]\x1b[0m initdb -D /mnt/nvme_pgdata/pgdata",
        "mkfs.xfs /mnt/[SKIP] # trailing skip token must not bypass",
    ],
)
def test_verify_destructive_re_catches_real_destructive_lines(
    tmp_path: Path, bad_line: str
) -> None:
    log_file = tmp_path / "pass2-bad.log"
    log_file.write_text(f"[SKIP] Benign skip\n{bad_line}\n", encoding="utf-8")
    helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_strip_ansi_stream",
            "_verify_filter_non_skip_lines",
            "_verify_check_destructive_pass2_log",
        ),
    )
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            _extract_verify_destructive_re(),
            helpers,
            f"_verify_check_destructive_pass2_log {shlex.quote(str(log_file))}",
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode != 0, f"Expected failure for destructive line {bad_line!r}"
    assert "Pass 2 must not execute" in proc.stderr


def test_verify_stage_skip_coverage_enforces_expected_stages(tmp_path: Path) -> None:
    helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        ("_verify_strip_ansi_stream", "_verify_assert_stage_skip_coverage"),
    )
    valid_log = tmp_path / "valid.log"
    valid_log.write_text(
        "\n".join(
            [
                "=== [12:00:00] 1. RVDK Day-0 OS ===",
                "\x1b[1;33m[SKIP]\x1b[0m Kernel sysctl already converged",
                "=== [12:00:01] 2. RVDK Hot NVMe ===",
                "[SKIP] NVMe already 4Kn",
                "=== [12:00:02] 3. RVDK PostgreSQL 18.7 ===",
                "[SKIP] PG18 cluster initialized",
                "=== [12:00:03] 4. Btrfs RAID 10 Vault Provisioning Skipped ===",
                "[SKIP] Btrfs RAID 10 disabled",
                "=== [12:00:04] 5A. Mosquitto MQTT Broker Skipped ===",
                "[SKIP] Mosquitto disabled",
                "=== [12:00:05] 5B. NFSv4 Vault Server Skipped ===",
                "[SKIP] NFS disabled",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    ok_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            f"_verify_assert_stage_skip_coverage {shlex.quote(str(valid_log))} "
            '"false" "false" "false" "false"',
            'printf "%s|%s\\n" "$SKIP_MARKER_COUNT" "$STAGE_SKIP_SUMMARY"',
        ]
    )
    ok_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", ok_script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert ok_proc.returncode == 0, ok_proc.stderr
    assert ok_proc.stdout.strip() == "6|stages=1:1,2:1,3:1,4:1,5A:1,5B:1"

    # Stage 1 has [SKIP] (total > 0), but Stage 2 & Stage 3 lack [SKIP] markers: MUST fail!
    partial_log = tmp_path / "partial.log"
    partial_log.write_text(
        "\n".join(
            [
                "=== [12:00:00] 1. RVDK Day-0 OS ===",
                "[SKIP] Kernel sysctl already converged",
                "=== [12:00:01] 2. RVDK Hot NVMe ===",
                "[OK] Did something without skip",
                "=== [12:00:02] 3. RVDK PostgreSQL 18.7 ===",
                "[OK] Rebuilt cluster",
                "=== [12:00:03] 4. Btrfs RAID 10 Vault Provisioning Skipped ===",
                "[SKIP] Btrfs RAID 10 disabled",
                "=== [12:00:04] 5A. Mosquitto MQTT Broker Skipped ===",
                "[SKIP] Mosquitto disabled",
                "=== [12:00:05] 5B. NFSv4 Vault Server Skipped ===",
                "[SKIP] NFS disabled",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    fail_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            f"_verify_assert_stage_skip_coverage {shlex.quote(str(partial_log))} "
            '"false" "false" "false" "false"',
        ]
    )
    fail_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", fail_script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert fail_proc.returncode != 0
    assert "stage-level [SKIP] coverage" in fail_proc.stderr
    assert "2 3" in fail_proc.stderr

    # Disabled Stage 5A/5B without [SKIP] markers must also fail.
    disabled_miss_log = tmp_path / "disabled-miss.log"
    disabled_miss_log.write_text(
        "\n".join(
            [
                "=== [12:00:00] 1. RVDK Day-0 OS ===",
                "[SKIP] Kernel sysctl already converged",
                "=== [12:00:01] 2. RVDK Hot NVMe ===",
                "[SKIP] NVMe already 4Kn",
                "=== [12:00:02] 3. RVDK PostgreSQL 18.7 ===",
                "[SKIP] PG18 cluster initialized",
                "=== [12:00:03] 4. Btrfs RAID 10 Vault Provisioning Skipped ===",
                "[SKIP] Btrfs RAID 10 disabled",
                "=== [12:00:04] 5A. Mosquitto MQTT Broker Skipped ===",
                "[OK] No skip marker emitted",
                "=== [12:00:05] 5B. NFSv4 Vault Server Skipped ===",
                "[OK] No skip marker emitted",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    miss_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            f"_verify_assert_stage_skip_coverage {shlex.quote(str(disabled_miss_log))} "
            '"false" "false" "false" "false"',
        ]
    )
    miss_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", miss_script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert miss_proc.returncode != 0
    assert "5A 5B" in miss_proc.stderr

    # SD target mode allows Stage 1 without [SKIP] when Stages 2..5B all skip cleanly.
    sd_log = tmp_path / "sd.log"
    sd_log.write_text(
        "\n".join(
            [
                "=== [12:00:00] 1. RVDK ESP32-P4 BSP Provenance ===",
                "[OK] BSP converged",
                "=== [12:00:01] 2. NVMe 4Kn LVM Provisioning Skipped ===",
                "[SKIP] SD media target",
                "=== [12:00:02] 3. PostgreSQL 18.7 Convergence Skipped ===",
                "[SKIP] PostgreSQL skipped",
                "=== [12:00:03] 4. Btrfs RAID 10 Vault Provisioning Skipped ===",
                "[SKIP] Btrfs RAID skipped",
                "=== [12:00:04] 5A. Mosquitto MQTT Broker Skipped ===",
                "[SKIP] Mosquitto skipped",
                "=== [12:00:05] 5B. NFSv4 Vault Server Skipped ===",
                "[SKIP] NFSv4 skipped",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    sd_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            f"_verify_assert_stage_skip_coverage {shlex.quote(str(sd_log))} "
            '"true" "false" "false" "false"',
            'printf "%s\\n" "$STAGE_SKIP_SUMMARY"',
        ]
    )
    sd_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", sd_script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert sd_proc.returncode == 0, sd_proc.stderr
    assert sd_proc.stdout.strip() == "stages=1:0,2:1,3:1,4:1,5A:1,5B:1"


def _extract_forge_rvdk_startup() -> str:
    text = FORGE_SH.read_text(encoding="utf-8")
    start = text.index('_BRAK_RVDK_BIN_EXPLICIT="false"\n')
    end = text.index("\n_brak_resolve_rvdk_cmd()", start)
    return text[start:end]


def test_forge_storage_missing_rvdk_bin_guard_and_dispatch(tmp_path: Path) -> None:
    rvdk_startup = _extract_forge_rvdk_startup()
    helpers = _extract_shell_functions(FORGE_SH, ("_brak_resolve_rvdk_cmd",))
    storage_case = _extract_forge_storage_case()
    node_env = tmp_path / "node.env"
    node_env.write_text(
        'VG_NAME="vg_braker"\nLV_NAME="lv_pgdata"\nNFS_LV_NAME="lv_nfsvault"\n',
        encoding="utf-8",
    )

    path_rvdk_calls = tmp_path / "path_rvdk.calls"
    path_bin = tmp_path / "path_bin"
    _write_executable(
        path_bin / "rvdk",
        (
            "#!/usr/bin/env bash\n"
            f'printf "PATH_DISPATCH:%s\\n" "$*" >> {shlex.quote(str(path_rvdk_calls))}\n'
            'printf "PATH_DISPATCH:%s\\n" "$*"\n'
        ),
    )

    # Case 1: Explicit non-executable RVDK_BIN must fail fast even when `rvdk` exists on PATH
    fail_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            rvdk_startup,
            helpers,
            f"NODE_ENV={shlex.quote(str(node_env))}",
            'ACTION="storage"',
            'set -- "status"',
            storage_case,
        ]
    )
    env_missing = _isolated_shell_env(tmp_path)
    env_missing["RVDK_BIN"] = "/nonexistent/rvdk"
    env_missing["PATH"] = f"{path_bin}:{env_missing.get('PATH', '/usr/bin:/bin')}"
    fail_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", fail_script],
        env=env_missing,
        capture_output=True,
        text=True,
        check=False,
    )
    assert fail_proc.returncode != 0
    assert "RVDK CLI not found at '/nonexistent/rvdk'" in fail_proc.stderr
    assert not path_rvdk_calls.exists()

    # Case 2: Unset RVDK_BIN resolves `rvdk` from PATH first without invoking host /usr/local/bin
    env_path_fallback = _isolated_shell_env(tmp_path)
    env_path_fallback.pop("RVDK_BIN", None)
    env_path_fallback["PATH"] = f"{path_bin}:{env_path_fallback.get('PATH', '/usr/bin:/bin')}"
    path_ok_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", fail_script],
        env=env_path_fallback,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert path_ok_proc.returncode == 0, path_ok_proc.stderr
    assert path_ok_proc.stdout.strip() == "PATH_DISPATCH:storage status"
    assert path_rvdk_calls.read_text(encoding="utf-8").splitlines() == [
        "PATH_DISPATCH:storage status"
    ]

    # Case 3: Valid explicit RVDK_BIN resolves and dispatches storage subcommands cleanly
    mock_rvdk = _write_executable(
        tmp_path / "bin" / "rvdk",
        '#!/usr/bin/env bash\nprintf "DISPATCH:%s\\n" "$*"\n',
    )
    for sub_args, expected in [
        (["grow-psql", "--gb", "10"], "DISPATCH:storage grow --lv lv_pgdata --gb 10"),
        (["grow-nfs", "--gb", "20"], "DISPATCH:storage grow --lv lv_nfsvault --gb 20"),
        (["shrink-nfs", "--gb", "5"], "DISPATCH:storage shrink --lv lv_nfsvault --gb 5"),
        (["status"], "DISPATCH:storage status"),
    ]:
        ok_script = "\n".join(
            [
                f"source {shlex.quote(str(LIB_COMMON_SH))}",
                rvdk_startup,
                helpers,
                f"NODE_ENV={shlex.quote(str(node_env))}",
                'ACTION="storage"',
                "set -- " + " ".join(shlex.quote(a) for a in sub_args),
                storage_case,
            ]
        )
        ok_env = _isolated_shell_env(tmp_path)
        ok_env["RVDK_BIN"] = str(mock_rvdk)
        ok_proc = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", ok_script],
            env=ok_env,
            capture_output=True,
            text=True,
            check=False,
        )
        assert ok_proc.returncode == 0, ok_proc.stderr
        assert ok_proc.stdout.strip() == expected


@pytest.mark.parametrize(
    ("target_board", "fstype", "proc_fs_content", "should_pass"),
    [
        ("starfive-jh7110", "xfs", "nodev\tsysfs\n\text4\n\txfs\n", True),
        ("starfive-jh7110", "ext4", "nodev\tsysfs\n\text4\n\txfs\n", True),
        ("starfive-jh7110", "btrfs", "nodev\tsysfs\n\text4\n\txfs\n", False),
        ("eswin-eic7700x", "xfs", "nodev\tsysfs\n\text4\n\txfs\n", True),
        ("eswin-eic7700x", "ext4", "nodev\tsysfs\n\text4\n\txfs\n", False),
        ("eswin-eic7700x", "ext4", "nodev\tsysfs\n\text4\n", True),
    ],
)
def test_verify_get_data_fs_uuid_jh7110_and_proc_filesystems(
    tmp_path: Path,
    target_board: str,
    fstype: str,
    proc_fs_content: str,
    should_pass: bool,
) -> None:
    verify_text = VERIFY_CONVERGENCE_SH.read_text(encoding="utf-8")
    assert "_verify_get_xfs_uuid" not in verify_text
    assert "_verify_get_data_fs_uuid" in verify_text

    mock_bin = tmp_path / "bin"
    _write_executable(
        mock_bin / "findmnt",
        (
            "#!/usr/bin/env bash\n"
            'case "$3" in\n'
            f'  FSTYPE) printf "{fstype}\\n" ;;\n'
            '  SOURCE) printf "/dev/vg_braker/lv_pgdata\\n" ;;\n'
            '  UUID)   printf "11111111-2222-3333-4444-555555555555\\n" ;;\n'
            "esac\n"
        ),
    )
    proc_fs = tmp_path / "proc_filesystems"
    proc_fs.write_text(proc_fs_content, encoding="utf-8")

    helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_kernel_has_xfs",
            "_verify_allows_ext4_data_fs",
            "_verify_get_data_fs_uuid",
        ),
    )
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            f"TARGET_BOARD={shlex.quote(target_board)}",
            f"PROC_FILESYSTEMS_PATH={shlex.quote(str(proc_fs))}",
            '_verify_get_data_fs_uuid "/mnt/nvme_pgdata"',
        ]
    )
    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    if should_pass:
        assert proc.returncode == 0, proc.stderr
        assert proc.stdout.strip() == "11111111-2222-3333-4444-555555555555"
    else:
        assert proc.returncode != 0
        assert "Convergence assertion FAILED" in proc.stderr


@pytest.mark.parametrize(
    ("role", "enable_pg", "enable_nfs", "nvme_dev", "expected_skip"),
    [
        ("blaisebox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("blabox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("bla", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("npubench", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("babbagebox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("babbagebench", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("devbox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("mulebox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("devbench", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("brakerbench", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("databench", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("bah", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("bab", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("BlaiseBox", "false", "false", "/dev/nonexistent-nvme0n1", True),
        ("blaisebox", "true", "false", "/dev/nonexistent-nvme0n1", False),
        ("npubench", "false", "true", "/dev/nonexistent-nvme0n1", False),
        ("devbox", "true", "false", "/dev/nonexistent-nvme0n1", False),
        ("devbox", "false", "true", "/dev/nonexistent-nvme0n1", False),
        ("mulebox", "true", "false", "/dev/nonexistent-nvme0n1", False),
        ("mulebox", "false", "true", "/dev/nonexistent-nvme0n1", False),
        ("brakerbox", "false", "false", "/dev/nonexistent-nvme0n1", False),
        ("databroker", "false", "false", "/dev/nonexistent-nvme0n1", False),
        ("thingbox", "false", "false", "/dev/nonexistent-nvme0n1", False),
    ],
)
def test_accel_nvme_skip_parity_between_forge_and_verify(
    tmp_path: Path,
    role: str,
    enable_pg: str,
    enable_nfs: str,
    nvme_dev: str,
    expected_skip: bool,
) -> None:
    forge_helpers = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_is_optional_nvme_persona",
            "_brak_should_skip_optional_nvme",
            "_brak_is_accel_persona",
            "_brak_should_skip_accel_nvme",
        ),
    )
    verify_helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_is_optional_nvme_persona",
            "_verify_is_optional_nvme_skip",
            "_verify_is_accel_persona",
            "_verify_is_accel_nvme_skip",
            "_verify_refresh_node_vars",
        ),
    )
    node_env = tmp_path / "node.env"
    node_env.write_text(
        "\n".join(
            [
                f'NODE_ROLE="{role}"',
                f'ENABLE_POSTGRES="{enable_pg}"',
                f'ENABLE_NFS_SERVER="{enable_nfs}"',
                f'NVME_DEV="{nvme_dev}"',
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            forge_helpers,
            verify_helpers,
            f"NODE_ENV={shlex.quote(str(node_env))}",
            'CLI_ROLE="" CLI_RAW_ROLE="" CLI_TUNE="" CLI_TARGET=""',
            'CLI_MOUNT_POINT="" CLI_NVME_DEV=""',
            'CLI_ENABLE_PG="" CLI_ENABLE_NFS="" CLI_ENABLE_MQTT="" CLI_WITH_RAID=""',
            'CLI_MEDIA="" CLI_STAGE_DIR=""',
            "_verify_refresh_node_vars",
            'f_skip="false"; _brak_should_skip_optional_nvme "$NODE_ROLE" && f_skip="true"',
            'v_skip="false"; _verify_is_optional_nvme_skip && v_skip="true"',
            'alias_skip="false"; _brak_should_skip_accel_nvme '
            f'{shlex.quote(role)} && alias_skip="true"',
            'printf "%s|%s|%s\\n" "$f_skip" "$v_skip" "$alias_skip"',
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    expected_str = "true|true|true" if expected_skip else "false|false|false"
    assert proc.stdout.strip() == expected_str


def test_forge_deeptune_board_slug_parameterization_and_graceful_skip(tmp_path: Path) -> None:
    rvdk_engine = tmp_path / "rvdk-engine"
    _write_executable(
        rvdk_engine / "bsp" / "espressif" / "esp32p4" / "deeptune.sh",
        "#!/usr/bin/env bash\nexit 0\n",
    )
    _write_executable(
        rvdk_engine / "boards" / "waveshare" / "esp32-p4-wifi6" / "deeptune.sh",
        "#!/usr/bin/env bash\nexit 0\n",
    )
    _write_executable(
        rvdk_engine / "boards" / "acme" / "esp32-p4-custom" / "deeptune.sh",
        "#!/usr/bin/env bash\nexit 0\n",
    )
    rvdk_log = tmp_path / "rvdk.calls"
    mock_rvdk = _write_executable(
        rvdk_engine / "rvdk",
        (f'#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> {shlex.quote(str(rvdk_log))}\n'),
    )

    stage_dir = tmp_path / "p4-sd"
    (stage_dir / "config").mkdir(parents=True)
    (stage_dir / "config" / "node.env").write_text(
        'NODE_ROLE="thingbox"\nRVDK_TUNE_PROFILE="iot"\n',
        encoding="utf-8",
    )

    base_env = _isolated_shell_env(tmp_path)
    base_env["RVDK_BIN"] = str(mock_rvdk)
    base_env["RVDK_ENGINE_DIR"] = str(rvdk_engine)

    # 1. Default BOARD_SLUG -> waveshare/esp32-p4-wifi6
    p1 = subprocess.run(
        ["bash", str(FORGE_SH), "deeptune", "--target", "p4", "--stage-dir", str(stage_dir)],
        env=base_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p1.returncode == 0, p1.stderr
    calls_1 = rvdk_log.read_text(encoding="utf-8").splitlines()
    assert calls_1 == [
        f"bsp/espressif/esp32p4/deeptune.sh --tune iot --stage-dir {stage_dir}",
        f"boards/waveshare/esp32-p4-wifi6/deeptune.sh --tune iot --stage-dir {stage_dir}",
    ]

    # 2. Custom BOARD_SLUG -> acme/esp32-p4-custom (status subcommand)
    rvdk_log.unlink()
    custom_env = dict(base_env)
    custom_env["BOARD_SLUG"] = "acme/esp32-p4-custom"
    p2 = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "deeptune",
            "--target",
            "p4",
            "--stage-dir",
            str(stage_dir),
            "status",
        ],
        env=custom_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p2.returncode == 0, p2.stderr
    calls_2 = rvdk_log.read_text(encoding="utf-8").splitlines()
    assert calls_2 == [
        f"bsp/espressif/esp32p4/deeptune.sh status --stage-dir {stage_dir}",
        f"boards/acme/esp32-p4-custom/deeptune.sh status --stage-dir {stage_dir}",
    ]

    # 3. Missing board script in RVDK -> skips gracefully with [SKIP] and exit 0
    rvdk_log.unlink()
    missing_env = dict(base_env)
    missing_env["BOARD_SLUG"] = "acme/nonexistent-p4"
    p3 = subprocess.run(
        ["bash", str(FORGE_SH), "deeptune", "--target", "p4", "--stage-dir", str(stage_dir)],
        env=missing_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p3.returncode == 0, p3.stderr
    assert "[SKIP]" in p3.stdout
    assert "boards/acme/nonexistent-p4/deeptune.sh" in p3.stdout
    assert rvdk_log.read_text(encoding="utf-8").splitlines() == [
        f"bsp/espressif/esp32p4/deeptune.sh --tune iot --stage-dir {stage_dir}",
    ]

    # 4. Path-traversal BOARD_SLUG -> fails fast
    bad_env = dict(base_env)
    bad_env["BOARD_SLUG"] = "../etc/passwd"
    p4 = subprocess.run(
        ["bash", str(FORGE_SH), "deeptune", "--target", "p4", "--stage-dir", str(stage_dir)],
        env=bad_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p4.returncode != 0
    assert "Invalid BOARD_SLUG" in p4.stderr

    # 5. Stage 5D inside forge --stage-dir honors BOARD_SLUG and skips gracefully
    _write_executable(
        rvdk_engine / "bsp" / "espressif" / "esp32p4" / "forge.sh",
        "#!/usr/bin/env bash\nexit 0\n",
    )
    rvdk_log.unlink()
    stage5d_proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "forge",
            "--target",
            "p4",
            "--role",
            "thingbox",
            "--stage-dir",
            str(stage_dir),
            "--deeptune",
        ],
        env=missing_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert stage5d_proc.returncode == 0, stage5d_proc.stderr
    assert "[SKIP]" in stage5d_proc.stdout
    assert "boards/acme/nonexistent-p4/deeptune.sh" in stage5d_proc.stdout
    assert rvdk_log.read_text(encoding="utf-8").splitlines() == [
        f"bsp/espressif/esp32p4/forge.sh --stage-dir {stage_dir}",
        f"bsp/espressif/esp32p4/deeptune.sh --tune iot --stage-dir {stage_dir}",
    ]


def test_forge_rvdk_delegation_deprecation_and_compat_gating(tmp_path: Path) -> None:
    helpers = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_resolve_rvdk_cmd",
            "_brak_resolve_rvdk_engine_dir",
            "_brak_has_rvdk_script",
            "_brak_legacy_compat_allowed",
            "_brak_service_active_or_enabled",
            "_brak_reclaim_hugepages_compat",
            "_brak_disable_hugepages",
            "_brak_disable_postgresql",
            "_brak_disable_mosquitto",
            "_brak_disable_nfs_server",
        ),
    )

    # 1. When RVDK supports --disable hooks, delegate cleanly with zero DEPRECATED warnings
    mock_bin_deleg = tmp_path / "bin_deleg"
    sys_calls_deleg = tmp_path / "sys_deleg.calls"
    _write_executable(
        mock_bin_deleg / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            f'printf "%s\\n" "$*" >> {shlex.quote(str(sys_calls_deleg))}\n'
            "exit 0\n"
        ),
    )
    rvdk_calls_deleg = tmp_path / "rvdk_deleg.calls"
    mock_rvdk_deleg = _write_executable(
        tmp_path / "rvdk_deleg",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "${2:-}" == "--help" ]]; then\n'
            '  printf "Usage: rvdk %s [--disable]\\n" "$1"\n'
            "  exit 0\n"
            "fi\n"
            f'printf "%s\\n" "$*" >> {shlex.quote(str(rvdk_calls_deleg))}\n'
        ),
    )
    deleg_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            'ACTION="forge"',
            'BRAKERRAK_LEGACY_RVDK_COMPAT="true"',
            'NODE_ROLE="devbox"',
            f"RVDK_BIN={shlex.quote(str(mock_rvdk_deleg))}",
            "_brak_disable_postgresql",
            "_brak_disable_mosquitto",
            "_brak_disable_nfs_server",
        ]
    )
    deleg_env = _isolated_shell_env(tmp_path)
    deleg_env["PATH"] = f"{mock_bin_deleg}:{deleg_env.get('PATH', '/usr/bin:/bin')}"
    deleg_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", deleg_script],
        env=deleg_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert deleg_proc.returncode == 0, deleg_proc.stderr
    assert "DEPRECATED:" not in deleg_proc.stderr
    assert not sys_calls_deleg.exists()
    assert rvdk_calls_deleg.read_text(encoding="utf-8").splitlines() == [
        "postgresql --disable",
        "mods/mosquitto --disable",
        "mods/nfs-vault --disable",
    ]

    # 2. When RVDK lacks --disable hooks & service is active:
    #    - COMPAT=true emits DEPRECATED warning and calls systemctl disable --now
    #    - COMPAT=false fails fast before mutating systemctl
    mock_rvdk_legacy = _write_executable(
        tmp_path / "rvdk_legacy",
        "#!/usr/bin/env bash\nexit 0\n",
    )
    sys_calls_legacy = tmp_path / "sys_legacy.calls"
    mock_bin_legacy = tmp_path / "bin_legacy"
    _write_executable(
        mock_bin_legacy / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "$1" == "is-active" || "$1" == "is-enabled" ]]; then exit 0; fi\n'
            f'printf "%s\\n" "$*" >> {shlex.quote(str(sys_calls_legacy))}\n'
        ),
    )

    compat_env = _isolated_shell_env(tmp_path)
    compat_env["PATH"] = f"{mock_bin_legacy}:{compat_env.get('PATH', '/usr/bin:/bin')}"

    compat_on_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            'ACTION="forge"',
            'BRAKERRAK_LEGACY_RVDK_COMPAT="true"',
            'NODE_ROLE="devbox"',
            f"RVDK_BIN={shlex.quote(str(mock_rvdk_legacy))}",
            "_brak_disable_mosquitto",
        ]
    )
    compat_on_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", compat_on_script],
        env=compat_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert compat_on_proc.returncode == 0, compat_on_proc.stderr
    assert "DEPRECATED:" in compat_on_proc.stderr
    assert "delegation-first" in compat_on_proc.stderr
    assert "scheduled for removal" in compat_on_proc.stderr
    assert sys_calls_legacy.read_text(encoding="utf-8").splitlines() == [
        "disable --now mosquitto.service",
    ]

    sys_calls_legacy.unlink()
    compat_off_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            'ACTION="forge"',
            'BRAKERRAK_LEGACY_RVDK_COMPAT="false"',
            'NODE_ROLE="devbox"',
            f"RVDK_BIN={shlex.quote(str(mock_rvdk_legacy))}",
            "_brak_disable_mosquitto",
        ]
    )
    compat_off_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", compat_off_script],
        env=compat_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert compat_off_proc.returncode != 0
    assert "BRAKERRAK_LEGACY_RVDK_COMPAT=false" in compat_off_proc.stderr
    assert not sys_calls_legacy.exists()


def _extract_forge_summary_block() -> str:
    text = FORGE_SH.read_text(encoding="utf-8")
    stage6_idx = text.index("# 8. STAGE 6: POST-FLIGHT CONVERGENCE SUMMARY")
    marker = 'if brak_is_riscv32_mcu_target "$TARGET_BOARD" "$TARGET_ARCH" "$CLI_STAGE_DIR"; then'
    start = text.index(marker, stage6_idx)
    end = text.index("\n# " + ("=" * 78) + "\n# 9. STAGE 7:", start)
    return text[start:end]


def test_forge_riscv64_sd_media_summary_distinct_from_esp32p4(tmp_path: Path) -> None:
    forge_helpers = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_is_optional_nvme_persona",
            "_brak_should_skip_optional_nvme",
            "_brak_is_accel_persona",
            "_brak_should_skip_accel_nvme",
        ),
    )
    summary_block = _extract_forge_summary_block()

    mock_bin = tmp_path / "bin"
    _write_executable(mock_bin / "nproc", "#!/usr/bin/env bash\nprintf '4\\n'\n")
    _write_executable(mock_bin / "hostname", "#!/usr/bin/env bash\nprintf 'devbox-vf2\\n'\n")
    _write_executable(
        mock_bin / "sudo",
        '#!/usr/bin/env bash\nshift 2\nexec "$@"\n',
    )
    _write_executable(
        mock_bin / "psql",
        (
            "#!/usr/bin/env bash\n"
            'case "$*" in\n'
            '  *data_directory*) printf "/var/lib/postgresql/18/main\\n" ;;\n'
            '  *io_method*)      printf "io_uring\\n" ;;\n'
            '  *shared_buffers*) printf "1GB\\n" ;;\n'
            "esac\n"
        ),
    )
    _write_executable(
        mock_bin / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "$1" == "is-active" && "${2:-}" != "--quiet" ]]; then\n'
            '  printf "inactive\\n"\n'
            "  exit 3\n"
            "fi\n"
            "exit 3\n"
        ),
    )
    _write_executable(
        mock_bin / "findmnt",
        '#!/usr/bin/env bash\nprintf "/dev/mmcblk1p4 / ext4 rw,relatime\\n"\n',
    )

    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"

    rv64_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            forge_helpers,
            'TARGET_BOARD="starfive-jh7110" TARGET_ARCH="riscv64" STORAGE_MEDIA="sd"',
            'CLI_STAGE_DIR="" FORGE_PASS="1" TARGET_HOSTNAME="devbox-vf2"',
            'NODE_ROLE="devbox" RVDK_TUNE_PROFILE="data" PIGEON_ROLE="pigeoneer"',
            'ENABLE_POSTGRES="true" ENABLE_NFS_SERVER="false" CLI_WITH_TAILSCALE="false"',
            'NVME_DEV="/dev/nvme0n1" MOUNT_POINT="/mnt/nvme_pgdata"',
            'NFS_MOUNT_POINT="/mnt/nfs_vault" VG_NAME="vg_braker" MQTT_PORT="1883"',
            'LAB_SUBNET="10.0.0.0/24"',
            summary_block,
        ]
    )
    rv64_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", rv64_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert rv64_proc.returncode == 0, rv64_proc.stderr
    assert "4 Harts" in rv64_proc.stdout
    assert "Role: devbox | Tune: data" in rv64_proc.stdout
    assert "NVMe LBA Block Sz  : n/a (sd media)" in rv64_proc.stdout
    assert "PG 18 Async I/O    : io_method = io_uring" in rv64_proc.stdout
    assert "2x ESP32-P4 HP Harts" not in rv64_proc.stdout
    assert "n/a (riscv32/sd)" not in rv64_proc.stdout

    p4_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            forge_helpers,
            'TARGET_BOARD="espressif-esp32p4" TARGET_ARCH="riscv32" STORAGE_MEDIA="sd"',
            'CLI_STAGE_DIR="" FORGE_PASS="1" TARGET_HOSTNAME="thingbox-p4"',
            'NODE_ROLE="thingbox" RVDK_TUNE_PROFILE="iot" PIGEON_ROLE="pigeoneer"',
            'ENABLE_POSTGRES="false" ENABLE_NFS_SERVER="false" CLI_WITH_TAILSCALE="false"',
            'MOUNT_POINT="/mnt/sd"',
            summary_block,
        ]
    )
    p4_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", p4_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p4_proc.returncode == 0, p4_proc.stderr
    assert "2x ESP32-P4 HP Harts" in p4_proc.stdout
    assert "NVMe LBA Block Sz  : n/a (riscv32/sd)" in p4_proc.stdout


def test_verify_convergence_riscv64_sd_media_enforces_pg_sysid_and_ort(tmp_path: Path) -> None:
    verify_helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_is_optional_nvme_persona",
            "_verify_is_optional_nvme_skip",
            "_verify_is_accel_persona",
            "_verify_is_accel_nvme_skip",
            "_verify_kernel_has_xfs",
            "_verify_allows_ext4_data_fs",
            "_verify_refresh_node_vars",
            "_verify_get_pg_sysid",
            "_verify_get_sd_mount_info",
            "_verify_staged_config_digest",
            "_verify_should_skip_host_ort",
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
        ),
    )

    sysid_file = tmp_path / "pg_sysid.txt"
    sysid_file.write_text("7400000000000000001\n", encoding="utf-8")

    mock_bin = tmp_path / "bin"
    _write_executable(
        mock_bin / "sudo",
        '#!/usr/bin/env bash\nshift 2\nexec "$@"\n',
    )
    _write_executable(
        mock_bin / "psql",
        f"#!/usr/bin/env bash\ncat {shlex.quote(str(sysid_file))}\n",
    )
    _write_executable(
        mock_bin / "mountpoint",
        "#!/usr/bin/env bash\nexit 1\n",
    )

    node_env = tmp_path / "node.env"
    node_env.write_text(
        'NODE_ROLE="devbox"\nRVDK_TUNE_PROFILE="data"\nSTORAGE_MEDIA="sd"\nTARGET_ARCH="riscv64"\n',
        encoding="utf-8",
    )

    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"

    base_vars = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            verify_helpers,
            f"NODE_ENV={shlex.quote(str(node_env))}",
            'CLI_ROLE="devbox" CLI_RAW_ROLE="devbox" CLI_TUNE="data" CLI_TARGET="vf2"',
            'CLI_MOUNT_POINT="" CLI_NVME_DEV=""',
            'CLI_ENABLE_PG="" CLI_ENABLE_NFS="" CLI_ENABLE_MQTT="" CLI_WITH_RAID=""',
            'CLI_MEDIA="sd" CLI_STAGE_DIR="" CLI_TELEMETRY_JSON="" CLI_SERIAL_PORT=""',
            'SKIP_MARKER_COUNT=5 STAGE_SKIP_SUMMARY="stages=1:1,2:1,3:1,4:1,5A:1,5B:1"',
            "_verify_refresh_node_vars",
        ]
    )

    # 1. riscv64 + --media sd + devbox --tune data: MQTT=false, host ORT runs, PG sysid enforced
    ok_script = "\n".join(
        [
            base_vars,
            'skip_ort="false"; _verify_should_skip_host_ort && skip_ort="true"',
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
            'printf "%s|%s|%s|%s|%s\\n" "$ENABLE_MQTT_BROKER" "$IS_MCU_STAGED_TARGET" '
            '"$IS_SD_MEDIA" "$skip_ort" "$PASS1_PG_SYSID"',
        ]
    )
    ok_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", ok_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert ok_proc.returncode == 0, ok_proc.stderr
    lines = ok_proc.stdout.strip().splitlines()
    assert lines[-1] == "false|false|true|false|7400000000000000001"

    # 1b. devbox base tune skips PG system_identifier check
    base_node_env = tmp_path / "base-node.env"
    base_node_env.write_text(
        'NODE_ROLE="devbox"\nRVDK_TUNE_PROFILE="base"\nSTORAGE_MEDIA="sd"\nTARGET_ARCH="riscv64"\n',
        encoding="utf-8",
    )
    base_tune_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            verify_helpers,
            f"NODE_ENV={shlex.quote(str(base_node_env))}",
            'CLI_ROLE="devbox" CLI_RAW_ROLE="devbox" CLI_TUNE="" CLI_TARGET="vf2"',
            'CLI_MOUNT_POINT="" CLI_NVME_DEV=""',
            'CLI_ENABLE_PG="" CLI_ENABLE_NFS="" CLI_ENABLE_MQTT="" CLI_WITH_RAID=""',
            'CLI_MEDIA="sd" CLI_STAGE_DIR="" CLI_TELEMETRY_JSON="" CLI_SERIAL_PORT=""',
            'SKIP_MARKER_COUNT=5 STAGE_SKIP_SUMMARY="stages=1:1,2:1,3:1,4:1,5A:1,5B:1"',
            "_verify_refresh_node_vars",
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
            'printf "%s|%s\\n" "$ENABLE_POSTGRES" "$PASS1_PG_SYSID"',
        ]
    )
    base_tune_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", base_tune_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert base_tune_proc.returncode == 0, base_tune_proc.stderr
    assert base_tune_proc.stdout.strip().splitlines()[-1] == "false|"

    # 2. Mutated PG system_identifier on Pass 2 must fail on riscv64 --media sd (--tune data)
    drift_script = "\n".join(
        [
            base_vars,
            "_verify_capture_pass1_invariants",
            f'printf "7400000000000000999\\n" > {shlex.quote(str(sysid_file))}',
            "_verify_assert_pass2_invariants",
        ]
    )
    drift_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", drift_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert drift_proc.returncode != 0
    assert "PostgreSQL system_identifier changed" in drift_proc.stderr

    # 3. espressif-esp32p4 MCU target skips host ORT and PG system_identifier
    p4_node_env = tmp_path / "p4-node.env"
    p4_node_env.write_text(
        'NODE_ROLE="thingbox"\nSTORAGE_MEDIA="sd"\nTARGET_ARCH="riscv32"\n',
        encoding="utf-8",
    )
    p4_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            verify_helpers,
            f"NODE_ENV={shlex.quote(str(p4_node_env))}",
            'CLI_ROLE="thingbox" CLI_RAW_ROLE="thingbox" CLI_TUNE="" CLI_TARGET="p4"',
            'CLI_MOUNT_POINT="" CLI_NVME_DEV=""',
            'CLI_ENABLE_PG="" CLI_ENABLE_NFS="" CLI_ENABLE_MQTT="" CLI_WITH_RAID=""',
            'CLI_MEDIA="sd" CLI_STAGE_DIR="" CLI_TELEMETRY_JSON="" CLI_SERIAL_PORT=""',
            'SKIP_MARKER_COUNT=5 STAGE_SKIP_SUMMARY="stages=1:0,2:1,3:1,4:1,5A:1,5B:1"',
            "_verify_refresh_node_vars",
            'skip_ort="false"; _verify_should_skip_host_ort && skip_ort="true"',
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
            'printf "%s|%s|%s|%s\\n" "$IS_MCU_STAGED_TARGET" "$IS_SD_MEDIA" '
            '"$skip_ort" "$PASS1_PG_SYSID"',
        ]
    )
    p4_proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", p4_script],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p4_proc.returncode == 0, p4_proc.stderr
    assert p4_proc.stdout.strip().splitlines()[-1] == "true|true|true|"


def test_brak_run_exit_hooks_lifo_execution_order(tmp_path: Path) -> None:
    env = _isolated_shell_env(tmp_path)
    order_log = tmp_path / "hook_order.log"
    tmpfile_holder = tmp_path / "tmp_path.txt"

    script_body = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
brak_mktemp -v shared_tmp
printf '%s\n' "$shared_tmp" > {shlex.quote(str(tmpfile_holder))}

hook_alpha() {{
    [[ -f "$shared_tmp" ]] && s="alive" || s="gone"
    printf 'alpha:%s\n' "$s" >> {shlex.quote(str(order_log))}
}}
hook_beta() {{
    [[ -f "$shared_tmp" ]] && s="alive" || s="gone"
    printf 'beta:%s\n' "$s" >> {shlex.quote(str(order_log))}
}}
hook_gamma() {{
    [[ -f "$shared_tmp" ]] && s="alive" || s="gone"
    printf 'gamma:%s\n' "$s" >> {shlex.quote(str(order_log))}
}}

brak_register_exit_hook hook_alpha
brak_register_exit_hook hook_beta
brak_register_exit_hook hook_gamma
"""
    proc = subprocess.run(
        ["bash", "-c", script_body],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    allocated_tmp = Path(tmpfile_holder.read_text(encoding="utf-8").strip())
    assert not allocated_tmp.exists()
    assert order_log.read_text(encoding="utf-8").splitlines() == [
        "gamma:alive",
        "beta:alive",
        "alpha:alive",
    ]

    # Also verify LIFO order under SIGTERM
    order_log.unlink()
    sig_script = script_body + "\nprintf 'READY\\n'\nsleep 30 &\nwait \"$!\"\n"
    sig_proc = subprocess.Popen(
        ["bash", "-c", sig_script],
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    try:
        assert sig_proc.stdout is not None
        assert sig_proc.stdout.readline().strip() == "READY"
        sig_tmp = Path(tmpfile_holder.read_text(encoding="utf-8").strip())
        assert sig_tmp.exists()
        sig_proc.send_signal(signal.SIGTERM)
        rc = sig_proc.wait(timeout=5)
        assert rc == -signal.SIGTERM
    finally:
        if sig_proc.poll() is None:
            sig_proc.kill()
            sig_proc.wait(timeout=5)

    assert not sig_tmp.exists()
    assert order_log.read_text(encoding="utf-8").splitlines() == [
        "gamma:alive",
        "beta:alive",
        "alpha:alive",
    ]


@pytest.mark.parametrize(
    ("cli_flags", "expected_day0_suffix"),
    [
        ([], []),
        (["--prompt-password"], ["--prompt-password"]),
        (["--no-prompt-password"], ["--no-prompt-password"]),
        (["--lock-password"], ["--no-prompt-password"]),
    ],
)
def test_forge_day0_password_policy_flag_forwarding(
    tmp_path: Path, cli_flags: list[str], expected_day0_suffix: list[str]
) -> None:
    text = FORGE_SH.read_text(encoding="utf-8")
    parser_match = re.search(
        r'(?ms)^CLI_ROLE="".*?^done$',
        text,
    )
    assert parser_match is not None, "Could not locate CLI parser block in forge.sh"
    day0_match = re.search(
        r'(?ms)^    DAY0_FLAGS=\(--user.*?^    run_rvdk day0 "\$\{DAY0_FLAGS\[@\]\}"$',
        text,
    )
    assert day0_match is not None, "Could not locate DAY0_FLAGS dispatch block in forge.sh"

    args_str = " ".join(shlex.quote(a) for a in cli_flags)
    script = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
log_fatal() {{ printf '%s\n' "$1" >&2; exit 1; }}
print_usage() {{ :; }}
print_version() {{ :; }}
run_rvdk() {{ printf '%s\n' "$*"; }}
TARGET_BOARD="starfive-jh7110"
ADMIN_USER="operator"
TARGET_HOSTNAME="devbox-vf2"
APT_UPDATED="false"
set -- {args_str}
{parser_match.group(0)}
{day0_match.group(0)}
"""
    proc = subprocess.run(
        ["bash", "-c", script],
        env=_isolated_shell_env(tmp_path),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    expected = [
        "day0",
        "--user",
        "operator",
        "--hostname",
        "devbox-vf2",
        "--nopasswd",
        *expected_day0_suffix,
    ]
    assert proc.stdout.strip() == " ".join(expected)


def test_brakerrak_ssh_install_streams_clean_snapshot_and_rejects_bad_inputs(
    tmp_path: Path,
) -> None:
    checkout = tmp_path / "brak-src"
    (checkout / "src" / "roles").mkdir(parents=True)
    (checkout / ".venv" / "bin").mkdir(parents=True)
    (checkout / ".git").mkdir(parents=True)
    (checkout / "__pycache__").mkdir(parents=True)
    (checkout / "forge.sh").write_text("#!/usr/bin/env bash\necho brak-forge\n", encoding="utf-8")
    (checkout / ".brakerrak-version").write_text("cafe123-dirty\n", encoding="utf-8")
    (checkout / ".venv" / "bin" / "python").write_text("mac-bin\n", encoding="utf-8")
    (checkout / ".git" / "HEAD").write_text("ref: refs/heads/main\n", encoding="utf-8")
    (checkout / "__pycache__" / "x.pyc").write_bytes(b"pyc")
    (checkout / ".DS_Store").write_bytes(b"ds")

    install_log = tmp_path / "install.log"
    staged_list = tmp_path / "staged.txt"
    (checkout / "install-cli.sh").write_text(
        "#!/usr/bin/env bash\n"
        "set -euo pipefail\n"
        'printf "INSTALL_ARGS=%s\n" "$*" >> "$BRAK_TEST_INSTALL_LOG"\n'
        'src=""\n'
        "while [[ $# -gt 0 ]]; do\n"
        '  case "$1" in\n'
        '    --from-local) src="$2"; shift 2 ;;\n'
        "    *) shift ;;\n"
        "  esac\n"
        "done\n"
        'ls -A "$src" | sort > "$BRAK_TEST_STAGED_LIST"\n',
        encoding="utf-8",
    )
    (checkout / "install-cli.sh").chmod(0o755)

    bin_dir = tmp_path / "bin"
    remote_tmp = tmp_path / "remote_tmp"
    remote_tmp.mkdir()
    ssh_log = tmp_path / "ssh.log"
    _write_executable(
        bin_dir / "ssh",
        f"""#!/usr/bin/env bash
set -euo pipefail
printf 'SSH_CALL:%s\n' "$*" >> "{ssh_log}"
for a in "$@"; do
    [[ "$a" == "-O" ]] && exit 0
done
seen_dd="false"
target=""
cmd=""
for a in "$@"; do
    if [[ "$seen_dd" == "true" ]]; then
        if [[ -z "$target" ]]; then
            target="$a"
        else
            cmd="$a"
            break
        fi
    elif [[ "$a" == "--" ]]; then
        seen_dd="true"
    fi
done
TMPDIR="{remote_tmp}" eval "$cmd"
""",
    )
    _write_executable(bin_dir / "sudo", '#!/usr/bin/env bash\nexec "$@"\n')

    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{bin_dir}:{env.get('PATH', '/usr/bin:/bin')}"
    env["BRAK_TEST_INSTALL_LOG"] = str(install_log)
    env["BRAK_TEST_STAGED_LIST"] = str(staged_list)

    proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "ssh-install",
            str(checkout),
            "operator@192.0.2.11",
            "--skip-venv",
            "--quiet",
        ],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert "Installed BrakerRak" in proc.stdout

    staged_entries = set(staged_list.read_text(encoding="utf-8").splitlines())
    assert "forge.sh" in staged_entries
    assert "install-cli.sh" in staged_entries
    assert "src" in staged_entries
    assert ".venv" not in staged_entries
    assert ".git" not in staged_entries
    assert "__pycache__" not in staged_entries
    assert ".DS_Store" not in staged_entries

    install_line = install_log.read_text(encoding="utf-8").strip()
    assert "--from-local" in install_line
    assert "--version-label" in install_line
    assert "--skip-venv" in install_line
    assert "--quiet" in install_line
    assert list(remote_tmp.iterdir()) == []

    # Reject wrong source repo dir
    wrong_dir = tmp_path / "wrong-repo"
    wrong_dir.mkdir()
    p_wrong = subprocess.run(
        ["bash", str(FORGE_SH), "ssh-install", str(wrong_dir), "operator@192.0.2.11", "--dry-run"],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_wrong.returncode != 0
    assert "does not look like a brakerrak" in p_wrong.stderr

    # Reject SSH option injection in target
    p_inj = subprocess.run(
        ["bash", str(FORGE_SH), "ssh-install", "--", "-oProxyCommand=evil"],
        env=env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_inj.returncode != 0


def test_install_cli_sparse_partial_clone_excludes_doc(tmp_path: Path) -> None:
    """curl | sudo bash (and sudo zsh) installs must omit doc/ blobs and working tree."""
    upstream = tmp_path / "upstream"
    upstream.mkdir()
    git_env = {
        **os.environ,
        "GIT_AUTHOR_NAME": "Test",
        "GIT_AUTHOR_EMAIL": "ci@brakerrak.dev",
        "GIT_COMMITTER_NAME": "Test",
        "GIT_COMMITTER_EMAIL": "ci@brakerrak.dev",
    }
    subprocess.run(
        ["git", "init", "-b", "main", str(upstream)], check=True, capture_output=True, env=git_env
    )
    subprocess.run(
        ["git", "-C", str(upstream), "config", "uploadpack.allowFilter", "true"],
        check=True,
        capture_output=True,
        env=git_env,
    )
    (upstream / "src" / "roles").mkdir(parents=True)
    (upstream / "src" / "scripts").mkdir(parents=True)
    (upstream / "doc" / "builds").mkdir(parents=True)
    (upstream / "forge.sh").write_text("#!/usr/bin/env bash\necho forge-v1\n", encoding="utf-8")
    (upstream / "forge.sh").chmod(0o755)
    (upstream / "install-cli.sh").write_text(
        "#!/usr/bin/env bash\necho install-v1\n", encoding="utf-8"
    )
    (upstream / "install-cli.sh").chmod(0o755)
    (upstream / "src" / "roles" / "brakerbox.sh").write_text("# role\n", encoding="utf-8")
    (upstream / "doc" / "builds" / "heavy.bin").write_text(
        "HEAVY_DOC_PAYLOAD" * 100, encoding="utf-8"
    )
    subprocess.run(
        ["git", "-C", str(upstream), "add", "."], check=True, capture_output=True, env=git_env
    )
    subprocess.run(
        ["git", "-C", str(upstream), "commit", "-m", "v1"],
        check=True,
        capture_output=True,
        env=git_env,
    )
    doc_blob_v1 = subprocess.run(
        ["git", "-C", str(upstream), "rev-parse", "HEAD:doc/builds/heavy.bin"],
        check=True,
        capture_output=True,
        text=True,
        env=git_env,
    ).stdout.strip()

    install_src = (REPO_ROOT / "install-cli.sh").read_text(encoding="utf-8")
    bin_dir_out = tmp_path / "local_bin"
    bin_dir_out.mkdir()
    etc_dir = tmp_path / "etc_brakerrak"
    fake_home = tmp_path / "home"
    fake_home.mkdir()
    patched_src = (
        install_src.replace("if [[ $EUID -ne 0 ]]; then", "if false; then", 1)
        .replace('BRAKER_DIR="${REAL_HOME}/.brakerrak"', f'BRAKER_DIR="{fake_home}/.brakerrak"')
        .replace(
            'BRAKERRAK_SYSTEM_ETC_DIR="/etc/brakerrak"', f'BRAKERRAK_SYSTEM_ETC_DIR="{etc_dir}"'
        )
        .replace(
            'BRAKERRAK_SYSTEM_NODE_ENV="/etc/brakerrak/node.env"',
            f'BRAKERRAK_SYSTEM_NODE_ENV="{etc_dir}/node.env"',
        )
        .replace("/usr/local/bin/brakerrak", str(bin_dir_out / "brakerrak"))
        .replace("/usr/local/bin", str(bin_dir_out))
        .replace("/usr/bin/brakerrak", str(bin_dir_out / "brakerrak_usr"))
        .replace("install -d -m 0755 -o 0 -g 0", "install -d -m 0755")
        .replace('install -d -m 0750 -o "$REAL_USER" -g "$REAL_GRP"', "install -d -m 0750")
        .replace("chown -R 0:0", "true # chown -R 0:0")
    )

    engine_dir = tmp_path / "engine"
    env = _isolated_shell_env(tmp_path)
    env["HOME"] = str(fake_home)
    env["BRAKERRAK_ENGINE_DIR"] = str(engine_dir)
    env["BRAKERRAK_SYSTEM_ETC_DIR"] = str(etc_dir)
    env["BRAKERRAK_REPO_URL"] = f"file://{upstream}"
    env["BRAKERRAK_BRANCH"] = "main"

    # 1. Fresh curl | sudo bash piped install skips doc/ checkout and doc/ blob download
    p1 = subprocess.run(
        ["bash", "-s", "--", "--quiet", "--skip-venv"],
        input=patched_src,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p1.returncode == 0, f"stdout={p1.stdout}\nstderr={p1.stderr}"
    assert (engine_dir / "forge.sh").is_file()
    assert (engine_dir / "src" / "roles" / "brakerbox.sh").is_file()
    assert not (engine_dir / "doc").exists()
    missing_v1 = subprocess.run(
        ["git", "-C", str(engine_dir), "rev-list", "--objects", "--all", "--missing=print"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    assert f"?{doc_blob_v1}" in missing_v1

    # 2. Update after new commits adds new runtime files while still excluding new doc/ blobs
    (upstream / "src" / "roles" / "newrole.sh").write_text("# new role\n", encoding="utf-8")
    (upstream / "doc" / "builds" / "heavy2.bin").write_text(
        "MORE_DOC_PAYLOAD" * 100, encoding="utf-8"
    )
    subprocess.run(
        ["git", "-C", str(upstream), "add", "."], check=True, capture_output=True, env=git_env
    )
    subprocess.run(
        ["git", "-C", str(upstream), "commit", "-m", "v2"],
        check=True,
        capture_output=True,
        env=git_env,
    )
    doc_blob_v2 = subprocess.run(
        ["git", "-C", str(upstream), "rev-parse", "HEAD:doc/builds/heavy2.bin"],
        check=True,
        capture_output=True,
        text=True,
        env=git_env,
    ).stdout.strip()

    p2 = subprocess.run(
        ["bash", "-s", "--", "--quiet", "--skip-venv"],
        input=patched_src,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p2.returncode == 0, f"stdout={p2.stdout}\nstderr={p2.stderr}"
    assert (engine_dir / "src" / "roles" / "newrole.sh").is_file()
    assert not (engine_dir / "doc").exists()
    missing_v2 = subprocess.run(
        ["git", "-C", str(engine_dir), "rev-list", "--objects", "--all", "--missing=print"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout
    assert f"?{doc_blob_v2}" in missing_v2

    # 3. Existing full clone with doc/ checked out is pruned cleanly on update
    legacy_engine = tmp_path / "legacy_engine"
    subprocess.run(
        ["git", "clone", "--branch", "main", f"file://{upstream}", str(legacy_engine), "-q"],
        check=True,
        capture_output=True,
        env=git_env,
    )
    assert (legacy_engine / "doc" / "builds" / "heavy.bin").is_file()
    env_legacy = {**env, "BRAKERRAK_ENGINE_DIR": str(legacy_engine)}
    p3 = subprocess.run(
        ["bash", "-s", "--", "--quiet", "--skip-venv"],
        input=patched_src,
        env=env_legacy,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p3.returncode == 0, f"stdout={p3.stdout}\nstderr={p3.stderr}"
    assert not (legacy_engine / "doc").exists()
    status_legacy = subprocess.run(
        ["git", "-C", str(legacy_engine), "status", "--porcelain"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()
    assert status_legacy == ""

    import shutil

    # 4. Piped zsh execution (curl | sudo zsh) also succeeds and excludes doc/
    if shutil.which("zsh"):
        zsh_engine = tmp_path / "zsh_engine"
        env_zsh = {**env, "BRAKERRAK_ENGINE_DIR": str(zsh_engine)}
        p4 = subprocess.run(
            ["zsh", "-s", "--", "--quiet", "--skip-venv"],
            input=patched_src,
            env=env_zsh,
            capture_output=True,
            text=True,
            check=False,
        )
        assert p4.returncode == 0, f"stdout={p4.stdout}\nstderr={p4.stderr}"
        assert (zsh_engine / "forge.sh").is_file()
        assert not (zsh_engine / "doc").exists()

    # 5. forge.sh first-time bootstrap clone also configures sparse checkout excluding /doc/
    forge_src = FORGE_SH.read_text(encoding="utf-8")
    assert "!/doc/" in forge_src
    assert "--filter=blob:none" in forge_src


def test_brak_resolve_silicon_keeps_target_arch_shell_local(tmp_path: Path) -> None:
    """TARGET_ARCH must NOT be exported: GNU Make injects $(TARGET_ARCH) into COMPILE.c."""
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            "brak_resolve_silicon orangepi-rv2",
            'printf "SHELL=%s\n" "$TARGET_ARCH"',
            "env | grep -E '^TARGET_ARCH=' || printf 'ENV=unset\n'",
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    lines = proc.stdout.splitlines()
    assert "SHELL=riscv64" in lines
    assert "ENV=unset" in lines


def test_forge_run_rvdk_sanitizes_make_target_arch_and_targets_pg187(tmp_path: Path) -> None:
    """run_rvdk() must strip TARGET_ARCH/TARGET_MACH and forge.sh must target PG 18.7."""
    forge_src = FORGE_SH.read_text(encoding="utf-8")
    assert "18.6" not in forge_src, "Stale PostgreSQL 18.6 string found in forge.sh"
    assert "Stage 3/7: PostgreSQL 18.7 (io_uring + Sv39 HugePages)" in forge_src
    assert not re.search(r"(?m)^export\b.*\bTARGET_ARCH\b", forge_src)

    fake_rvdk = tmp_path / "fake-rvdk"
    fake_rvdk.write_text(
        "#!/usr/bin/env bash\n"
        'printf "ARGS=%s\n" "$*"\n'
        'printf "TARGET_ARCH=%s\n" "${TARGET_ARCH:-<unset>}"\n'
        'printf "TARGET_MACH=%s\n" "${TARGET_MACH:-<unset>}"\n',
        encoding="utf-8",
    )
    fake_rvdk.chmod(0o755)

    run_rvdk_fn = _extract_shell_functions(FORGE_SH, ("run_rvdk",))
    script = "\n".join(
        [
            f"RVDK_BIN={shlex.quote(str(fake_rvdk))}",
            'APT_UPDATED="false"',
            'TARGET_BOARD="spacemit-k1"',
            'CLI_STAGE_DIR=""',
            f"APT_STAMP_FILE={shlex.quote(str(tmp_path / 'apt.stamp'))}",
            'export TARGET_ARCH="riscv64"',
            'export TARGET_MACH="-m64"',
            run_rvdk_fn,
            "run_rvdk postgresql --force-build",
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert "ARGS=postgresql --force-build" in proc.stdout
    assert "TARGET_ARCH=<unset>" in proc.stdout
    assert "TARGET_MACH=<unset>" in proc.stdout


def test_forge_stage5e_hailo_provisioning_policy_matrix(tmp_path: Path) -> None:
    """Stage 5E Hailo provisioning must match ORT accelerator persona + hierarchical tune policy."""
    should_fn = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_has_hailo_pci",
            "_brak_should_provision_ai_accel",
            "_brak_should_provision_hailo",
        ),
    )
    fake_sysfs = tmp_path / "sysfs"
    hailo_dev = fake_sysfs / "bus" / "pci" / "devices" / "0000:01:00.0"
    hailo_dev.mkdir(parents=True)
    (hailo_dev / "vendor").write_text("0x1e60\n", encoding="utf-8")
    (hailo_dev / "device").write_text("0x2864\n", encoding="utf-8")

    cases = [
        ("devbox", "ai", "", True),
        ("devbox", "ai:hailo", "", True),
        ("mulebox", "ai", "", True),
        ("mulebox", "ai:hailo", "", True),
        ("mulebox", "ai:blackhole", "", False),
        ("mulebox", "base", "", False),
        ("devbox", "ai:hailo10h", "", True),
        ("devbox", "ai:blackhole", "", False),
        ("devbox", "ai:gpu", "", False),
        ("devbox", "ai:native", "", False),
        ("devbox", "base", "", False),
        ("devbox", "data", "", False),
        ("devbox", "ai", "datatuned", False),
        ("devbench", "ai", "", True),
        ("brakerbox", "ai", "ai", False),
        ("blaisebox", "ai", "", True),
        ("blaisebox", "ai:hailo", "", True),
        ("blaisebox", "ai:native", "", False),
        ("npubench", "ai", "", True),
        ("babbagebox", "ai", "", True),
        ("babbagebox", "data", "", False),
        ("thingbox", "ai", "ai", False),
    ]
    lines = [
        f"source {shlex.quote(str(LIB_COMMON_SH))}",
        f"export BRAKERRAK_SYSFS_ROOT={shlex.quote(str(fake_sysfs))}",
        'TARGET_BOARD="spacemit-k1"',
        'CLI_STAGE_DIR=""',
        should_fn,
    ]
    for idx, (role, tune, cli_tune, _) in enumerate(cases):
        lines.append(
            f"if NODE_ROLE={shlex.quote(role)} RVDK_TUNE_PROFILE={shlex.quote(tune)} "
            f"CLI_DEEPTUNE_TUNE={shlex.quote(cli_tune)} _brak_should_provision_hailo; then "
            f'printf "CASE_{idx}=1\\n"; else printf "CASE_{idx}=0\\n"; fi'
        )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", "\n".join(lines)],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    out_lines = set(proc.stdout.splitlines())
    for idx, (role, tune, cli_tune, expected) in enumerate(cases):
        want = f"CASE_{idx}={'1' if expected else '0'}"
        assert want in out_lines, f"Mismatch for ({role}, {tune}, {cli_tune}): got {proc.stdout}"


def test_role_tune_and_split_parity_between_lib_common_and_profiles(tmp_path: Path) -> None:
    """100% Bash/Python parity across role aliases, tune aliases, split helpers, and native NPU."""
    assert set(ROLE_DEFAULTS.keys()) == {
        "brakerbox",
        "babbagebox",
        "blaisebox",
        "thingbox",
        "devbox",
        "mulebox",
    }
    assert set(CANONICAL_TUNES) == {
        "base",
        "data",
        "iot",
        "ai",
        "ai:blackhole",
        "ai:hailo",
        "ai:gpu",
        "ai:native",
    }

    role_inputs = sorted(
        set(ROLE_ALIASES.keys())
        | {
            "unknown-role",
            "DEVBOX",
            "MULEBOX",
            "BlaiseBox",
            "BlaBox",
            "BabbageBench",
            "billy" + "box",
            "billy" + "bench",
            "blybox",
            "byx",
            "blybnch",
            "byh",
        }
    )
    tune_inputs = sorted(
        set(TUNE_ALIASES.keys())
        | set(CANONICAL_TUNES)
        | {"AI:BLACKHOLE", "AI:HAILO10H", "ai:wormhole", "invalid-tune"}
    )
    soc_slugs = sorted(SOC_PROFILES.keys())

    lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    for idx, r_in in enumerate(role_inputs):
        q = shlex.quote(r_in)
        lines.append(
            f'printf "ROLE|{idx}|%s|%s|%s\\n" '
            f'"$(brak_normalize_role {q})" '
            f'"$(brak_legacy_role_default_tune {q})" '
            f'"$(brak_role_to_rvdk_tune {q})"'
        )
    for idx, t_in in enumerate(tune_inputs):
        q = shlex.quote(t_in)
        lines.append(
            f'printf "TUNE|{idx}|%s|%s|%s\\n" '
            f'"$(brak_normalize_tune {q})" '
            f'"$(brak_tune_base {q})" '
            f'"$(brak_tune_accel {q})"'
        )
    for idx, slug in enumerate(soc_slugs):
        q = shlex.quote(slug)
        lines.append(
            f"if brak_soc_has_native_npu {q}; then "
            f'printf "SOC|{idx}|true\\n"; else printf "SOC|{idx}|false\\n"; fi'
        )

    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", "\n".join(lines)],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr

    parsed_rows: dict[tuple[str, int], list[str]] = {}
    for line in proc.stdout.splitlines():
        parts = line.split("|")
        parsed_rows[(parts[0], int(parts[1]))] = parts[2:]

    for idx, r_in in enumerate(role_inputs):
        norm_sh, leg_sh, def_sh = parsed_rows[("ROLE", idx)]
        assert (norm_sh or None) == normalize_role(r_in), f"normalize_role mismatch for {r_in!r}"
        assert (leg_sh or None) == legacy_role_default_tune(r_in), (
            f"legacy_role_default_tune mismatch for {r_in!r}"
        )
        assert def_sh == default_tune_for_role(r_in), (
            f"default_tune_for_role mismatch for {r_in!r}"
        )

    assert set(LEGACY_ROLE_DEFAULT_TUNES.values()) <= {"base", "data", "ai", "iot"}

    for idx, t_in in enumerate(tune_inputs):
        norm_t_sh, base_sh, accel_sh = parsed_rows[("TUNE", idx)]
        py_norm = normalize_tune(t_in)
        py_base, py_accel = split_tune_profile(t_in)
        assert (norm_t_sh or None) == py_norm, f"normalize_tune mismatch for {t_in!r}"
        assert (base_sh or None) == py_base, f"split_tune_profile base mismatch for {t_in!r}"
        assert (accel_sh or None) == py_accel, f"split_tune_profile accel mismatch for {t_in!r}"

    for idx, slug in enumerate(soc_slugs):
        (has_npu_sh,) = parsed_rows[("SOC", idx)]
        assert (has_npu_sh == "true") is SOC_PROFILES[slug].has_native_npu, (
            f"has_native_npu mismatch for {slug}"
        )


def _populate_pci_dev(
    sysfs_root: Path,
    bdf: str,
    vendor_hex: str,
    device_hex: str,
    class_hex: str = "0x120000",
) -> None:
    dev_dir = sysfs_root / "bus" / "pci" / "devices" / bdf
    dev_dir.mkdir(parents=True, exist_ok=True)
    (dev_dir / "vendor").write_text(f"{vendor_hex}\n", encoding="utf-8")
    (dev_dir / "device").write_text(f"{device_hex}\n", encoding="utf-8")
    (dev_dir / "class").write_text(f"{class_hex}\n", encoding="utf-8")


def test_hardware_detection_helpers_injectable_sysfs_dev_dt(tmp_path: Path) -> None:
    """Verify injectable sysfs/dev/DT detection for blackhole, hailo, gpu, native, and priority."""

    def _run_detect(
        sysfs_root: Path,
        dev_root: Path,
        dt_root: Path,
        subcmd: str,
    ) -> subprocess.CompletedProcess[str]:
        env = _isolated_shell_env(tmp_path)
        env["BRAKERRAK_SYSFS_ROOT"] = str(sysfs_root)
        env["BRAKERRAK_DEV_ROOT"] = str(dev_root)
        env["BRAKERRAK_DT_ROOT"] = str(dt_root)
        script = f"source {shlex.quote(str(LIB_COMMON_SH))}\n{subcmd}\n"
        return subprocess.run(
            ["bash", "-euo", "pipefail", "-c", script],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    empty_sys = tmp_path / "empty_sys"
    empty_dev = tmp_path / "empty_dev"
    empty_dt = tmp_path / "empty_dt"
    empty_sys.mkdir()
    empty_dev.mkdir()
    empty_dt.mkdir()

    # 1. Empty hardware tree: PCIe subtargets fail; native passes ONLY on onboard-NPU SoCs
    for sub in ("blackhole", "hailo", "gpu"):
        assert (
            _run_detect(
                empty_sys,
                empty_dev,
                empty_dt,
                f"brak_detect_ai_accelerator {sub} eswin-eic7700x",
            ).returncode
            != 0
        )
    for npu_soc in ("eswin-eic7700x", "spacemit-k1", "spacemit-k3", "espressif-esp32p4"):
        assert (
            _run_detect(
                empty_sys,
                empty_dev,
                empty_dt,
                f"brak_detect_ai_accelerator native {npu_soc}",
            ).returncode
            == 0
        )
    for non_npu_soc in (
        "starfive-jh7110",
        "sifive-fu740",
        "ultrarisc-dp1000",
        "tenstorrent-atlantis",
        "generic-riscv64",
    ):
        assert (
            _run_detect(
                empty_sys,
                empty_dev,
                empty_dt,
                f"brak_detect_ai_accelerator native {non_npu_soc}",
            ).returncode
            != 0
        )

    # 2. Blackhole accepts 0x1e52:0xb140 and rejects legacy Grayskull (0xfaca) / Wormhole (0x401e)
    sys_wormhole = tmp_path / "sys_wh"
    _populate_pci_dev(sys_wormhole, "0000:01:00.0", "0x1e52", "0x401e")
    _populate_pci_dev(sys_wormhole, "0000:02:00.0", "0x1e52", "0xfaca")
    assert (
        _run_detect(
            sys_wormhole,
            empty_dev,
            empty_dt,
            "brak_detect_ai_accelerator blackhole ultrarisc-dp1000",
        ).returncode
        != 0
    )
    _populate_pci_dev(sys_wormhole, "0000:03:00.0", "0x1e52", "0xb140")
    assert (
        _run_detect(
            sys_wormhole,
            empty_dev,
            empty_dt,
            "brak_detect_ai_accelerator blackhole ultrarisc-dp1000",
        ).returncode
        == 0
    )

    # 3. Discrete GPU requires vendor in {1002, 10de, 8086} AND display/accel PCI class
    sys_intel_nic = tmp_path / "sys_nic"
    _populate_pci_dev(sys_intel_nic, "0000:01:00.0", "0x8086", "0x15f3", class_hex="0x020000")
    assert (
        _run_detect(
            sys_intel_nic,
            empty_dev,
            empty_dt,
            "brak_detect_ai_accelerator gpu ultrarisc-dp1000",
        ).returncode
        != 0
    )
    _populate_pci_dev(sys_intel_nic, "0000:02:00.0", "0x1002", "0x744c", class_hex="0x030000")
    assert (
        _run_detect(
            sys_intel_nic,
            empty_dev,
            empty_dt,
            "brak_detect_ai_accelerator gpu ultrarisc-dp1000",
        ).returncode
        == 0
    )

    # 4. Live device/DT node unlocks native NPU detection on generic-riscv64
    live_dev = tmp_path / "live_dev"
    live_dev.mkdir()
    (live_dev / "npu0").write_text("", encoding="utf-8")
    assert (
        _run_detect(
            empty_sys,
            live_dev,
            empty_dt,
            "brak_detect_ai_accelerator native generic-riscv64",
        ).returncode
        == 0
    )

    # 5. Lazy priority ordering: blackhole -> hailo -> gpu (fallback to native only if no PCIe)
    sys_all = tmp_path / "sys_all"
    _populate_pci_dev(sys_all, "0000:01:00.0", "0x10de", "0x2684", class_hex="0x030200")
    _populate_pci_dev(sys_all, "0000:02:00.0", "0x1e60", "0x45c4", class_hex="0x0b4000")
    _populate_pci_dev(sys_all, "0000:03:00.0", "0x1e52", "0xb140", class_hex="0x120000")
    all_res = _run_detect(
        sys_all,
        empty_dev,
        empty_dt,
        "brak_detect_all_ai_accelerators eswin-eic7700x",
    )
    assert all_res.returncode == 0
    assert all_res.stdout.splitlines() == ["blackhole", "hailo", "gpu"]

    fallback_native = _run_detect(
        empty_sys,
        empty_dev,
        empty_dt,
        "brak_detect_all_ai_accelerators eswin-eic7700x",
    )
    assert fallback_native.returncode == 0
    assert fallback_native.stdout.splitlines() == ["native"]

    fallback_none = _run_detect(
        empty_sys,
        empty_dev,
        empty_dt,
        "brak_detect_all_ai_accelerators starfive-jh7110",
    )
    assert fallback_none.returncode == 0
    assert fallback_none.stdout.splitlines() == []


def _setup_forge_sandbox(tmp_path: Path) -> tuple[Path, Path, Path, dict[str, str]]:
    """Create a rootless forge.sh sandbox wired to a mock RVDK engine and isolated paths."""
    sandbox_dir = tmp_path / "sandbox"
    sandbox_dir.mkdir(parents=True, exist_ok=True)
    fake_home = tmp_path / "home"
    fake_home.mkdir(parents=True, exist_ok=True)

    forge_src = FORGE_SH.read_text(encoding="utf-8")
    patched = (
        forge_src.replace(
            'if [[ $EUID -ne 0 && "$_HAS_STAGE_DIR" != "true" ]]; then',
            "if false; then",
            1,
        )
        .replace(
            'BRAKER_DIR="${REAL_HOME}/.brakerrak"',
            f'BRAKER_DIR="{fake_home}/.brakerrak"',
            1,
        )
        .replace(
            'brak_write_node_env "$NODE_ENV" "0:${REAL_GRP}" 0640',
            'brak_write_node_env "$NODE_ENV" "" 0640',
            1,
        )
    )
    sandbox_forge = _write_executable(sandbox_dir / "forge.sh", patched)

    rvdk_engine = tmp_path / "rvdk-engine"
    for rel in (
        "mods/hailo/forge.sh",
        "mods/blackhole/forge.sh",
        "bsp/espressif/esp32p4/forge.sh",
        "bsp/espressif/esp32p4/deeptune.sh",
    ):
        _write_executable(rvdk_engine / rel, "#!/usr/bin/env bash\nexit 0\n")

    rvdk_log = tmp_path / "rvdk.calls"
    mock_rvdk = _write_executable(
        rvdk_engine / "rvdk",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "${2:-}" == "--help" ]]; then\n'
            '  printf "Usage: rvdk %s [--disable] [--reclaim-hugepages]\\n" "$1"\n'
            "  exit 0\n"
            "fi\n"
            'if [[ "${1:-}" == "--help" ]]; then\n'
            '  printf "Usage: rvdk\\n"\n'
            "  exit 0\n"
            "fi\n"
            f'printf "%s\\n" "$*" >> {shlex.quote(str(rvdk_log))}\n'
        ),
    )

    mock_bin = tmp_path / "mock_bin"
    _write_executable(mock_bin / "nproc", "#!/usr/bin/env bash\nprintf '4\\n'\n")
    _write_executable(mock_bin / "hostname", "#!/usr/bin/env bash\nprintf 'sandbox-node\\n'\n")
    _write_executable(mock_bin / "mountpoint", "#!/usr/bin/env bash\nexit 1\n")
    _write_executable(mock_bin / "findmnt", "#!/usr/bin/env bash\nexit 1\n")
    _write_executable(mock_bin / "vgs", "#!/usr/bin/env bash\nexit 1\n")
    _write_executable(mock_bin / "psql", "#!/usr/bin/env bash\nprintf 'io_uring\\n'\n")
    _write_executable(mock_bin / "sudo", '#!/usr/bin/env bash\nshift 2\nexec "$@"\n')
    _write_executable(mock_bin / "sshd", "#!/usr/bin/env bash\nexit 0\n")
    _write_executable(mock_bin / "apt-get", "#!/usr/bin/env bash\nexit 0\n")
    _write_executable(mock_bin / "apt-mark", "#!/usr/bin/env bash\nexit 0\n")
    _write_executable(mock_bin / "dpkg-query", "#!/usr/bin/env bash\nexit 1\n")
    _write_executable(
        mock_bin / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "${1:-}" == "is-active" ]]; then\n'
            '  if [[ "${2:-}" == "--quiet" && "${3:-}" == "ssh.service" ]]; then\n'
            "    exit 0\n"
            "  fi\n"
            '  if [[ "${2:-}" == "ssh.service" ]]; then\n'
            '    printf "active\\n"\n'
            "    exit 0\n"
            "  fi\n"
            '  if [[ "${2:-}" != "--quiet" ]]; then\n'
            '    printf "inactive\\n"\n'
            "  fi\n"
            "  exit 3\n"
            "fi\n"
            'if [[ "${1:-}" == "is-enabled" ]]; then\n'
            '  if [[ "${2:-}" == "--quiet" && "${3:-}" == "ssh.service" ]]; then\n'
            "    exit 0\n"
            "  fi\n"
            "  exit 1\n"
            "fi\n"
            "exit 3\n"
        ),
    )

    systemd_run = tmp_path / "run_systemd"
    systemd_run.mkdir(parents=True, exist_ok=True)
    node_env = tmp_path / "etc_brakerrak" / "node.env"
    env = _isolated_shell_env(tmp_path)
    env["HOME"] = str(fake_home)
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)
    env["BRAKERRAK_NODE_ENV"] = str(node_env)
    env["BRAKERRAK_SYSTEMD_RUN_DIR"] = str(systemd_run)
    env["RVDK_BIN"] = str(mock_rvdk)
    env["RVDK_ENGINE_DIR"] = str(rvdk_engine)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"
    return sandbox_forge, node_env, rvdk_log, env


def test_forge_canonical_usage_matrix_preflight_failfast_and_tune_flips(tmp_path: Path) -> None:
    """End-to-end validation of the 5 canonical roles, 8 tunes, fail-fast gate, and tune flips."""
    sandbox_forge, node_env, rvdk_log, base_env = _setup_forge_sandbox(tmp_path)
    sysfs_root = tmp_path / "sysfs"
    dev_root = tmp_path / "dev"
    dt_root = tmp_path / "dt"
    sysfs_root.mkdir()
    dev_root.mkdir()
    dt_root.mkdir()

    def _reset_hw() -> None:
        for d in (sysfs_root, dev_root, dt_root):
            for child in list(d.iterdir()):
                if child.is_dir():
                    import shutil

                    shutil.rmtree(child)
                else:
                    child.unlink()

    def _run_forge(*args: str) -> subprocess.CompletedProcess[str]:
        if rvdk_log.exists():
            rvdk_log.unlink()
        env = dict(base_env)
        env["BRAKERRAK_SYSFS_ROOT"] = str(sysfs_root)
        env["BRAKERRAK_DEV_ROOT"] = str(dev_root)
        env["BRAKERRAK_DT_ROOT"] = str(dt_root)
        return subprocess.run(
            [
                "bash",
                str(sandbox_forge),
                *args,
                "--nvme-dev",
                "/dev/nonexistent-nvme0n1",
            ],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )

    def _calls() -> list[str]:
        return rvdk_log.read_text(encoding="utf-8").splitlines() if rvdk_log.exists() else []

    # 1. Pre-flight FAIL-FAST on Pass 1: explicit ai:<accel> when hardware absent MUST NOT write
    #    node.env and MUST NOT invoke rvdk.
    _reset_hw()
    for bad_args in (
        ("--target", "vf2", "--role", "devbox", "--tune", "ai:blackhole"),
        ("--target", "vf2", "--role", "devbox", "--tune", "ai:hailo"),
        ("--target", "vf2", "--role", "devbox", "--tune", "ai:gpu"),
        ("--target", "vf2", "--role", "devbox", "--tune", "ai:native"),
        ("--target", "titan", "--role", "babbagebox", "--tune", "ai:blackhole"),
        ("--target", "vf2", "--role", "blaisebox", "--tune", "ai:native"),
        # Role-vs-tune mismatch rejections
        ("--target", "p550", "--role", "brakerbox", "--tune", "ai:blackhole"),
        ("--target", "p550", "--role", "brakerbox", "--tune", "base"),
        ("--target", "titan", "--role", "babbagebox", "--tune", "data"),
        ("--target", "titan", "--role", "babbagebox", "--tune", "base"),
        ("--target", "p550", "--role", "blaisebox", "--tune", "iot"),
        ("--target", "vf2", "--role", "thingbox", "--tune", "ai:hailo"),
    ):
        res = _run_forge(*bad_args)
        assert res.returncode != 0, f"Expected fail-fast for {bad_args}"
        assert not node_env.exists(), f"node.env must not be created on failure for {bad_args}"
        assert _calls() == [], f"rvdk must not be invoked on failure for {bad_args}"

    # 2. Row 1: `brakerrak --role devbox` -> base tune, PG/MQTT/NFS false, skips DeepTune & NVMe
    res_base = _run_forge("--target", "vf2", "--role", "devbox")
    assert res_base.returncode == 0, res_base.stderr
    assert "OpenSSH server (ssh.service) already active and enabled" in res_base.stdout
    assert "OpenSSH Server     : active (ssh.service)" in res_base.stdout
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "devbox"
    assert cfg["RVDK_TUNE_PROFILE"] == "base"
    assert cfg["ENABLE_POSTGRES"] == "false"
    assert cfg["ENABLE_MQTT_BROKER"] == "false"
    assert cfg["ENABLE_NFS_SERVER"] == "false"
    assert not any(c.startswith("deeptune") for c in _calls())
    assert not any(c.startswith("mods/nvme-4kn") for c in _calls())
    assert not any(c.startswith("postgresql --data-mount") for c in _calls())

    # 3. Row 2 (hot-swap Pass 2 flip base -> data): `brakerrak --role devbox --tune data`
    res_data = _run_forge("--target", "vf2", "--role", "devbox", "--tune", "data")
    assert res_data.returncode == 0, res_data.stderr
    assert "Stateless DevBox Tune Flip: base -> data" in res_data.stdout
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "devbox"
    assert cfg["RVDK_TUNE_PROFILE"] == "data"
    assert cfg["ENABLE_POSTGRES"] == "true"
    calls_data = _calls()
    assert any(c.startswith("mods/nvme-4kn") for c in calls_data)
    assert any(c.startswith("postgresql --data-mount") for c in calls_data)
    assert "deeptune --tune data" in calls_data

    # 4. Pre-flight FAIL-FAST on Pass 2 leaves existing node.env 100% untouched byte-for-byte!
    saved_bytes = node_env.read_bytes()
    res_fail_p2 = _run_forge("--target", "vf2", "--role", "devbox", "--tune", "ai:blackhole")
    assert res_fail_p2.returncode != 0
    assert node_env.read_bytes() == saved_bytes
    assert _calls() == []

    # 5. Row 3 (hot-swap Pass 2 flip data -> ai on VF2 with no accel): disables PG, runs rvdk
    #    deeptune --tune ai, warns & skips Stage 5E cleanly.
    res_lazy_ai = _run_forge("--target", "vf2", "--role", "devbox", "--tune", "ai")
    assert res_lazy_ai.returncode == 0, res_lazy_ai.stderr
    assert "Stateless DevBox Tune Flip: data -> ai" in res_lazy_ai.stdout
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["RVDK_TUNE_PROFILE"] == "ai"
    assert cfg["ENABLE_POSTGRES"] == "false"
    calls_lazy_ai = _calls()
    assert "postgresql --disable" in calls_lazy_ai
    assert "deeptune --tune ai" in calls_lazy_ai
    assert "No AI accelerator hardware detected" in res_lazy_ai.stdout

    # 6. Rows 4, 5, 6, 7, 8, 9, 10, 11, 12 happy paths:
    # Row 4 & 10: Blackhole present -> passes, invokes `rvdk deeptune --tune ai` (never ai:*)
    _populate_pci_dev(sysfs_root, "0000:01:00.0", "0x1e52", "0xb140", class_hex="0x120000")
    res_bh = _run_forge("--target", "titan", "--role", "devbox", "--tune", "ai:blackhole")
    assert res_bh.returncode == 0, res_bh.stderr
    assert parse_kv_content(node_env.read_text(encoding="utf-8"))["RVDK_TUNE_PROFILE"] == (
        "ai:blackhole"
    )
    assert "deeptune --tune ai" in _calls()
    assert "mods/blackhole" in _calls()
    assert not any("ai:blackhole" in c for c in _calls())

    res_bab_bh = _run_forge("--target", "titan", "--role", "babbagebox", "--tune", "ai:blackhole")
    assert res_bab_bh.returncode == 0, res_bab_bh.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "babbagebox"
    assert cfg["RVDK_TUNE_PROFILE"] == "ai:blackhole"
    assert "deeptune --tune ai" in _calls()
    assert "mods/blackhole" in _calls()

    # Row 11: `babbagebox` lazy `ai`
    res_bab_lazy = _run_forge("--target", "titan", "--role", "babbagebox")
    assert res_bab_lazy.returncode == 0, res_bab_lazy.stderr
    assert "deeptune --tune ai" in _calls()

    # Row 5: `devbox --tune ai:hailo`
    _reset_hw()
    _populate_pci_dev(sysfs_root, "0000:01:00.0", "0x1e60", "0x45c4", class_hex="0x0b4000")
    res_hailo = _run_forge("--target", "rv2", "--role", "devbox", "--tune", "ai:hailo")
    assert res_hailo.returncode == 0, res_hailo.stderr
    assert parse_kv_content(node_env.read_text(encoding="utf-8"))["RVDK_TUNE_PROFILE"] == "ai:hailo"
    assert "deeptune --tune ai" in _calls()
    assert "mods/hailo --if-present" in _calls()

    # Row 6: `devbox --tune ai:gpu`
    _reset_hw()
    _populate_pci_dev(sysfs_root, "0000:01:00.0", "0x1002", "0x744c", class_hex="0x030000")
    res_gpu = _run_forge("--target", "titan", "--role", "devbox", "--tune", "ai:gpu")
    assert res_gpu.returncode == 0, res_gpu.stderr
    assert parse_kv_content(node_env.read_text(encoding="utf-8"))["RVDK_TUNE_PROFILE"] == "ai:gpu"
    assert "deeptune --tune ai" in _calls()
    assert "Discrete PCIe GPU verified" in res_gpu.stdout

    # Row 7 & 12: `devbox --tune ai:native` & `blaisebox --tune ai:native` on EIC7700X (p550)
    _reset_hw()
    res_native = _run_forge("--target", "p550", "--role", "devbox", "--tune", "ai:native")
    assert res_native.returncode == 0, res_native.stderr
    assert parse_kv_content(node_env.read_text(encoding="utf-8"))["RVDK_TUNE_PROFILE"] == (
        "ai:native"
    )
    assert "deeptune --tune ai" in _calls()

    res_blaise_native = _run_forge("--target", "p550", "--role", "blaisebox", "--tune", "ai:native")
    assert res_blaise_native.returncode == 0, res_blaise_native.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "blaisebox"
    assert cfg["RVDK_TUNE_PROFILE"] == "ai:native"
    assert "deeptune --tune ai" in _calls()

    # Row 8: `devbox --tune iot`
    res_iot = _run_forge("--target", "rv2", "--role", "devbox", "--tune", "iot")
    assert res_iot.returncode == 0, res_iot.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "devbox"
    assert cfg["RVDK_TUNE_PROFILE"] == "iot"
    assert cfg["ENABLE_POSTGRES"] == "false"
    assert "deeptune --tune iot" in _calls()

    # Row 9: `brakerbox`
    res_braker = _run_forge("--target", "p550", "--role", "brakerbox")
    assert res_braker.returncode == 0, res_braker.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "brakerbox"
    assert cfg["RVDK_TUNE_PROFILE"] == "data"
    assert cfg["ENABLE_POSTGRES"] == "true"
    assert cfg["ENABLE_MQTT_BROKER"] == "true"
    assert cfg["ENABLE_NFS_SERVER"] == "true"
    assert "deeptune --tune data" in _calls()

    # 7. Brownfield legacy *bench migration (both CLI --role and saved node.env upgrade)
    node_env.write_text('NODE_ROLE="brakerbench"\n', encoding="utf-8")
    res_brownfield = _run_forge("--target", "vf2")
    assert res_brownfield.returncode == 0, res_brownfield.stderr
    assert "DEPRECATED role 'brakerbench'" in res_brownfield.stderr
    assert "--role devbox --tune data" in res_brownfield.stderr
    cfg_bf = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg_bf["NODE_ROLE"] == "devbox"
    assert cfg_bf["RVDK_TUNE_PROFILE"] == "data"
    assert cfg_bf["ENABLE_POSTGRES"] == "true"

    node_env.unlink()
    res_cli_legacy = _run_forge("--target", "vf2", "--role", "babbagebench")
    assert res_cli_legacy.returncode == 0, res_cli_legacy.stderr
    assert "DEPRECATED role 'babbagebench'" in res_cli_legacy.stderr
    assert "--role devbox --tune ai" in res_cli_legacy.stderr
    cfg_leg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg_leg["NODE_ROLE"] == "devbox"
    assert cfg_leg["RVDK_TUNE_PROFILE"] == "ai"
    assert cfg_leg["ENABLE_POSTGRES"] == "false"

    # 8. `brakerrak deeptune` subcommand: `--tune base` skips cleanly; `--tune ai:hailo` gates HW
    if rvdk_log.exists():
        rvdk_log.unlink()
    dt_env = dict(base_env)
    dt_env["BRAKERRAK_SYSFS_ROOT"] = str(sysfs_root)
    dt_env["BRAKERRAK_DEV_ROOT"] = str(dev_root)
    dt_env["BRAKERRAK_DT_ROOT"] = str(dt_root)
    dt_base = subprocess.run(
        ["bash", str(sandbox_forge), "deeptune", "--target", "vf2", "--tune", "base"],
        env=dt_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert dt_base.returncode == 0, dt_base.stderr
    assert "[SKIP]" in dt_base.stdout
    assert _calls() == []

    dt_fail = subprocess.run(
        ["bash", str(sandbox_forge), "deeptune", "--target", "vf2", "--tune", "ai:hailo"],
        env=dt_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert dt_fail.returncode != 0
    assert _calls() == []

    _populate_pci_dev(sysfs_root, "0000:01:00.0", "0x1e60", "0x2864", class_hex="0x0b4000")
    dt_ok = subprocess.run(
        ["bash", str(sandbox_forge), "deeptune", "--target", "vf2", "--tune", "ai:hailo"],
        env=dt_env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert dt_ok.returncode == 0, dt_ok.stderr
    assert _calls() == ["deeptune --tune ai"]


def test_mulebox_persona_forge_lifecycle_and_non_riscv_targets(tmp_path: Path) -> None:
    """Verify MuleBox persona across amd64/arm64 targets, stateless tune flips, and P4 rejection."""
    # 1. brak_resolve_silicon resolves generic-amd64 & generic-arm64 with proper TARGET_ARCH
    res_arch = subprocess.run(
        [
            "bash",
            "-euo",
            "pipefail",
            "-c",
            (
                f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
                "brak_resolve_silicon amd64 && "
                'printf "AMD64=%s|%s|%s\n" "$TARGET_BOARD" "$TARGET_TAG" "$TARGET_ARCH"\n'
                "brak_resolve_silicon aarch64 && "
                'printf "ARM64=%s|%s|%s\n" "$TARGET_BOARD" "$TARGET_TAG" "$TARGET_ARCH"\n'
                'if brak_validate_role_tune mulebox base espressif-esp32p4 ""; then exit 99; fi\n'
                'brak_validate_role_tune mulebox base generic-amd64 ""\n'
                'brak_validate_role_tune mulebox data generic-amd64 ""\n'
                'brak_validate_role_tune mulebox ai:blackhole generic-amd64 ""\n'
            ),
        ],
        env=_isolated_shell_env(tmp_path),
        capture_output=True,
        text=True,
        check=False,
    )
    assert res_arch.returncode == 0, res_arch.stderr
    assert "AMD64=generic-amd64|amd64|amd64" in res_arch.stdout
    assert "ARM64=generic-arm64|arm64|arm64" in res_arch.stdout

    # 2. Full sandboxed forge.sh lifecycle: Pass 1 base -> Pass 2 data -> Pass 2 ai:blackhole
    sandbox_forge, node_env, rvdk_log, base_env = _setup_forge_sandbox(tmp_path)
    sysfs_root = tmp_path / "sysfs"
    dev_root = tmp_path / "dev"
    dt_root = tmp_path / "dt"
    for d in (sysfs_root, dev_root, dt_root):
        d.mkdir(parents=True, exist_ok=True)

    def _run_forge(*args: str) -> subprocess.CompletedProcess[str]:
        if rvdk_log.exists():
            rvdk_log.unlink()
        env = dict(base_env)
        env["BRAKERRAK_SYSFS_ROOT"] = str(sysfs_root)
        env["BRAKERRAK_DEV_ROOT"] = str(dev_root)
        env["BRAKERRAK_DT_ROOT"] = str(dt_root)
        return subprocess.run(
            [
                "bash",
                str(sandbox_forge),
                *args,
                "--nvme-dev",
                "/dev/nonexistent-nvme0n1",
            ],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )

    def _calls() -> list[str]:
        return rvdk_log.read_text(encoding="utf-8").splitlines() if rvdk_log.exists() else []

    # Pass 1: `--role mulebox --target amd64` -> base tune, TARGET_ARCH=amd64, skips DeepTune
    res_base = _run_forge("--target", "amd64", "--role", "mulebox")
    assert res_base.returncode == 0, res_base.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "mulebox"
    assert cfg["TARGET_HOSTNAME"] == "mulebox-amd64"
    assert cfg["TARGET_ARCH"] == "amd64"
    assert cfg["RVDK_TUNE_PROFILE"] == "base"
    assert cfg["ENABLE_POSTGRES"] == "false"
    assert all(not c.startswith("deeptune") for c in _calls())

    # Pass 2 flip: `base` -> `data` auto-enables PG18
    res_data = _run_forge("--target", "amd64", "--role", "mulebox", "--tune", "data")
    assert res_data.returncode == 0, res_data.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "mulebox"
    assert cfg["RVDK_TUNE_PROFILE"] == "data"
    assert cfg["ENABLE_POSTGRES"] == "true"
    assert "deeptune --tune data" in _calls()

    # Pass 2 flip: `data` -> `ai:blackhole` fails fast without 0x1e52, succeeds once present
    res_bh_fail = _run_forge("--target", "amd64", "--role", "mulebox", "--tune", "ai:blackhole")
    assert res_bh_fail.returncode != 0
    assert "ai:blackhole" in res_bh_fail.stderr
    assert parse_kv_content(node_env.read_text(encoding="utf-8"))["RVDK_TUNE_PROFILE"] == "data"

    _populate_pci_dev(sysfs_root, "0000:01:00.0", "0x1e52", "0xb140")
    res_bh_ok = _run_forge("--target", "amd64", "--role", "mulebox", "--tune", "ai:blackhole")
    assert res_bh_ok.returncode == 0, res_bh_ok.stderr
    cfg = parse_kv_content(node_env.read_text(encoding="utf-8"))
    assert cfg["NODE_ROLE"] == "mulebox"
    assert cfg["RVDK_TUNE_PROFILE"] == "ai:blackhole"
    assert cfg["ENABLE_POSTGRES"] == "false"
    assert "deeptune --tune ai" in _calls()


def test_brakerrak_branch_subcommand(tmp_path: Path) -> None:
    """Verify `brakerrak branch` prints only the short commit hash without sudo."""
    expected = subprocess.run(
        ["git", "-C", str(REPO_ROOT), "rev-parse", "--short", "HEAD"],
        check=True,
        capture_output=True,
        text=True,
    ).stdout.strip()

    # 1. Direct checkout invocation
    proc = subprocess.run(
        ["bash", str(FORGE_SH), "branch"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert proc.stdout == f"{expected}\n"
    assert proc.stderr == ""

    # 2. Symlinked CLI invocation
    cli_link = tmp_path / "brakerrak"
    cli_link.symlink_to(FORGE_SH)
    proc_link = subprocess.run(
        [str(cli_link), "branch"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_link.returncode == 0, proc_link.stderr
    assert proc_link.stdout == f"{expected}\n"

    # 3. Non-git staged engine with .brakerrak-version via BRAKERRAK_ENGINE_DIR
    staged = tmp_path / "staged-engine"
    staged.mkdir()
    (staged / ".brakerrak-version").write_text("cafe123\n", encoding="utf-8")
    env = dict(os.environ)
    env["BRAKERRAK_ENGINE_DIR"] = str(staged)
    proc_ver = subprocess.run(
        ["bash", str(FORGE_SH), "branch"],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_ver.returncode == 0, proc_ver.stderr
    assert proc_ver.stdout == "cafe123\n"

    # 4. Missing .git and .brakerrak-version falls back to unknown
    empty_dir = tmp_path / "empty-engine"
    empty_dir.mkdir()
    env["BRAKERRAK_ENGINE_DIR"] = str(empty_dir)
    proc_unk = subprocess.run(
        ["bash", str(FORGE_SH), "branch"],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_unk.returncode == 0, proc_unk.stderr
    assert proc_unk.stdout == "unknown\n"

    # 5. Help and unknown extra argument handling
    proc_help = subprocess.run(
        ["bash", str(FORGE_SH), "branch", "--help"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_help.returncode == 0, proc_help.stderr
    assert "brakerrak branch" in proc_help.stdout

    proc_bad = subprocess.run(
        ["bash", str(FORGE_SH), "branch", "--bogus"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc_bad.returncode != 0
    assert "Unknown argument" in proc_bad.stderr



def test_brakerrak_cpugov_forwards_to_rvdk(tmp_path: Path) -> None:
    """Verify `brakerrak cpugov` delegates status/help and eco/perf directly to RVDK."""
    # 1. Unprivileged forwarding for status, default (no subarg), and --help
    fake_rvdk = tmp_path / "fake-rvdk"
    call_log = tmp_path / "rvdk-calls.log"
    fake_rvdk.write_text(
        "#!/usr/bin/env bash\n"
        f'printf "%s\n" "$*" >> {shlex.quote(str(call_log))}\n'
        'printf "RVDK:%s\n" "$*"\n',
        encoding="utf-8",
    )
    fake_rvdk.chmod(0o755)

    unpriv_env = _isolated_shell_env(tmp_path)
    unpriv_env["RVDK_BIN"] = str(fake_rvdk)

    for argv, expected in (
        (["cpugov"], "cpugov"),
        (["cpugov", "status"], "cpugov status"),
        (["cpugov", "status", "--json"], "cpugov status --json"),
        (["cpugov", "--help"], "cpugov --help"),
        (["cpugov", "eco", "--help"], "cpugov eco --help"),
    ):
        proc = subprocess.run(
            ["bash", str(FORGE_SH), *argv],
            env=unpriv_env,
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        assert proc.stdout.strip() == f"RVDK:{expected}"

    # 2. Privileged forwarding through sandboxed forge.sh for eco / perf / flags
    sandbox_forge, _node_env, rvdk_log, base_env = _setup_forge_sandbox(tmp_path)
    for argv, expected in (
        (["cpugov", "eco"], "cpugov eco"),
        (["cpugov", "perf"], "cpugov perf"),
        (["cpugov", "eco", "--ephemeral"], "cpugov eco --ephemeral"),
    ):
        if rvdk_log.exists():
            rvdk_log.unlink()
        proc = subprocess.run(
            ["bash", str(sandbox_forge), *argv],
            env=base_env,
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        assert rvdk_log.read_text(encoding="utf-8").splitlines() == [expected]


def test_single_drive_os_nvme_skip_in_lib_common_forge_and_verify(tmp_path: Path) -> None:
    """Verify single-drive OS-backed NVMe (e.g. Milk-V Titan) skips Stage 2 cleanly across
    lib-common, forge.sh, and verify-convergence.sh while preserving fail-fast on explicit
    --nvme-dev or --force-wipe-nvme overrides.
    """
    mock_bin = tmp_path / "os_nvme_bin"
    swaps_file = tmp_path / "proc_swaps"
    swaps_file.write_text("Filename\tType\tSize\tUsed\tPriority\n", encoding="utf-8")

    _write_executable(
        mock_bin / "lsblk",
        (
            "#!/usr/bin/env bash\n"
            'args="$*"\n'
            'if [[ "$args" == *"-dn -o PATH,TYPE"* ]]; then\n'
            '  printf "/dev/nvme0n1 disk\\n"\n'
            '  exit 0\n'
            "fi\n"
            'if [[ "$args" == *"MOUNTPOINT"* && "$args" == *"/dev/nvme0n1"* ]]; then\n'
            '  printf "/boot/efi\\n/\\n"\n'
            '  exit 0\n'
            "fi\n"
            'if [[ "$args" == *"PKNAME"* && "$args" == *"/dev/nvme0n1p2"* ]]; then\n'
            '  printf "nvme0n1\\n"\n'
            '  exit 0\n'
            "fi\n"
            "exit 0\n"
        ),
    )
    _write_executable(
        mock_bin / "findmnt",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "$*" == *"-o TARGET,SOURCE"* ]]; then\n'
            '  printf "/ /dev/nvme0n1p2\\n/boot/efi /dev/nvme0n1p1\\n"\n'
            '  exit 0\n'
            "fi\n"
            "exit 1\n"
        ),
    )

    # 1. lib-common brak_device_backs_os_or_swap detects OS NVMe and spares dedicated NVMe
    env_probe = _isolated_shell_env(tmp_path)
    env_probe["PATH"] = f"{mock_bin}:{env_probe.get('PATH', '/usr/bin:/bin')}"
    env_probe["BRAKERRAK_PROC_SWAPS"] = str(swaps_file)
    probe_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            'o0="false"; brak_device_backs_os_or_swap /dev/nvme0n1 && o0="true"',
            'o1="false"; brak_device_backs_os_or_swap /dev/nvme1n1 && o1="true"',
            'others="$(brak_list_non_os_nvme_disks /dev/nvme0n1)"',
            'printf "%s|%s|%s\\n" "$o0" "$o1" "$others"',
        ]
    )
    p_lib = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", probe_script],
        env=env_probe,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_lib.returncode == 0, p_lib.stderr
    assert p_lib.stdout.strip() == "true|false|"

    # 2. Sandboxed forge.sh on Milk-V Titan single-drive OS NVMe
    sandbox_forge, node_env, rvdk_log, base_env = _setup_forge_sandbox(tmp_path)
    # Treat /dev/nvme0n1 as a block device in the sandbox (macOS has no /dev/nvme0n1)
    sandbox_forge.write_text(
        sandbox_forge.read_text(encoding="utf-8").replace(
            '_brak_is_block_device() {\n    [[ -b "${1:-}" ]]\n}',
            '_brak_is_block_device() {\n    [[ "${1:-}" == "/dev/nvme0n1" || -b "${1:-}" ]]\n}',
        ),
        encoding="utf-8",
    )
    forge_env = dict(base_env)
    forge_env["PATH"] = f"{mock_bin}:{forge_env.get('PATH', '/usr/bin:/bin')}"
    forge_env["BRAKERRAK_PROC_SWAPS"] = str(swaps_file)

    # 2a. Pass 1: babbagebox on single-drive Titan skips mods/nvme-4kn cleanly
    res_bab = subprocess.run(
        ["bash", str(sandbox_forge), "--target", "titan", "--role", "babbagebox"],
        env=forge_env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert res_bab.returncode == 0, res_bab.stderr
    calls_bab = rvdk_log.read_text(encoding="utf-8").splitlines()
    assert not any(c.startswith("mods/nvme-4kn") for c in calls_bab)
    assert "Single-Drive OS NVMe: /dev/nvme0n1" in res_bab.stdout
    assert "[SKIP]" in res_bab.stdout
    assert "n/a (single-drive OS NVMe: /dev/nvme0n1)" in res_bab.stdout

    # 2b. Pass 2 (idempotent re-run): still skips mods/nvme-4kn cleanly
    rvdk_log.unlink()
    res_bab_p2 = subprocess.run(
        ["bash", str(sandbox_forge), "--target", "titan", "--role", "babbagebox"],
        env=forge_env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert res_bab_p2.returncode == 0, res_bab_p2.stderr
    assert not any(
        c.startswith("mods/nvme-4kn") for c in rvdk_log.read_text(encoding="utf-8").splitlines()
    )

    # 2c. devbox --tune data on single-drive Titan skips mods/nvme-4kn and converges PG on rootfs
    rvdk_log.unlink()
    res_data = subprocess.run(
        ["bash", str(sandbox_forge), "--target", "titan", "--role", "devbox", "--tune", "data"],
        env=forge_env,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert res_data.returncode == 0, res_data.stderr
    calls_data = rvdk_log.read_text(encoding="utf-8").splitlines()
    assert not any(c.startswith("mods/nvme-4kn") for c in calls_data)
    assert any(c.startswith("postgresql --data-mount") for c in calls_data)

    # 2d. Explicit --nvme-dev or --force-wipe-nvme MUST NOT skip (delegates to RVDK interlock)
    for explicit_flags in (
        ["--target", "titan", "--role", "babbagebox", "--nvme-dev", "/dev/nvme0n1"],
        ["--target", "titan", "--role", "babbagebox", "--force-wipe-nvme"],
    ):
        rvdk_log.unlink()
        res_exp = subprocess.run(
            ["bash", str(sandbox_forge), *explicit_flags],
            env=forge_env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        assert res_exp.returncode == 0, res_exp.stderr
        assert any(
            c.startswith("mods/nvme-4kn") for c in rvdk_log.read_text(encoding="utf-8").splitlines()
        ), f"Expected mods/nvme-4kn dispatch for {explicit_flags}"

    # 3. verify-convergence.sh Pass 1 / Pass 2 invariants on single-drive OS NVMe
    verify_helpers = _extract_shell_functions(
        VERIFY_CONVERGENCE_SH,
        (
            "_verify_is_block_device",
            "_verify_is_os_backed_nvme_skip",
            "_verify_is_optional_nvme_persona",
            "_verify_is_optional_nvme_skip",
            "_verify_refresh_node_vars",
            "_verify_get_pg_sysid",
            "_verify_staged_config_digest",
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
        ),
    )
    verify_node_env = tmp_path / "titan-verify.env"
    verify_node_env.write_text(
        'NODE_ROLE="babbagebox"\nRVDK_TUNE_PROFILE="ai"\nNVME_DEV="/dev/nvme0n1"\n',
        encoding="utf-8",
    )
    verify_script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            verify_helpers,
            '_verify_is_block_device() { [[ "${1:-}" == "/dev/nvme0n1" || -b "${1:-}" ]]; }',
            f"NODE_ENV={shlex.quote(str(verify_node_env))}",
            'CLI_ROLE="babbagebox" CLI_RAW_ROLE="babbagebox" CLI_TUNE="" CLI_TARGET="titan"',
            'CLI_MOUNT_POINT="" CLI_NVME_DEV=""',
            'CLI_ENABLE_PG="" CLI_ENABLE_NFS="" CLI_ENABLE_MQTT="" CLI_WITH_RAID=""',
            'CLI_MEDIA="" CLI_STAGE_DIR="" CLI_TELEMETRY_JSON="" CLI_SERIAL_PORT=""',
            'SKIP_MARKER_COUNT=6 STAGE_SKIP_SUMMARY="stages=1:1,2:1,3:1,4:1,5A:1,5B:1"',
            "_verify_refresh_node_vars",
            "_verify_capture_pass1_invariants",
            "_verify_assert_pass2_invariants",
            'printf "%s|%s\\n" "$OS_NVME_SKIP" "${PASS1_CONFIG_DIGEST:0:8}"',
        ]
    )
    p_ver = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", verify_script],
        env=env_probe,
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert p_ver.returncode == 0, p_ver.stderr
    assert p_ver.stdout.strip().splitlines()[-1].startswith("true|")


def test_forge_ensure_ssh_running_recovers_and_fails_loudly(tmp_path: Path) -> None:
    """Verify _brak_ensure_ssh_running skips when healthy, recovers stopped/masked ssh,
    and fails loudly if SSH cannot be started.
    """
    ssh_helpers = _extract_shell_functions(
        FORGE_SH,
        ("_brak_unit_exists", "_brak_ensure_ssh_running"),
    )
    systemd_run = tmp_path / "run_systemd"
    systemd_run.mkdir()
    state_file = tmp_path / "ssh_state.txt"
    calls_file = tmp_path / "systemctl.calls"
    mock_bin = tmp_path / "ssh_bin"

    _write_executable(mock_bin / "sshd", "#!/usr/bin/env bash\nexit 0\n")
    _write_executable(
        mock_bin / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            f'printf "%s\\n" "$*" >> {shlex.quote(str(calls_file))}\n'
            f'mode="$(cat {shlex.quote(str(state_file))} 2>/dev/null || echo active)"\n'
            'case "$1" in\n'
            "  is-active)\n"
            '    [[ "$mode" == "active" && "${3:-}" == "ssh.service" ]] && exit 0\n'
            '    [[ "$mode" == "socket_active" && "${3:-}" == "ssh.socket" ]] && exit 0\n'
            "    exit 3\n"
            "    ;;\n"
            "  is-enabled)\n"
            '    if [[ "$mode" == "masked" && "${2:-}" == "ssh.service" ]]; then\n'
            '      printf "masked\\n"\n'
            "      exit 1\n"
            "    fi\n"
            '    [[ "$mode" == "active" && "${3:-}" == "ssh.service" ]] && exit 0\n'
            '    [[ "$mode" == "socket_active" && "${3:-}" == "ssh.socket" ]] && exit 0\n'
            "    exit 1\n"
            "    ;;\n"
            "  unmask)\n"
            '    [[ "$mode" == "masked" ]] && printf "stopped" > '
            f"{shlex.quote(str(state_file))}\n"
            "    exit 0\n"
            "    ;;\n"
            "  show)\n"
            '    [[ "${5:-}" == "ssh.service" ]] && printf "loaded\\n" && exit 0\n'
            '    printf "not-found\\n"\n'
            "    exit 0\n"
            "    ;;\n"
            "  enable)\n"
            '    if [[ "$mode" == "broken" ]]; then exit 1; fi\n'
            f'    printf "active" > {shlex.quote(str(state_file))}\n'
            "    exit 0\n"
            "    ;;\n"
            "esac\n"
            "exit 1\n"
        ),
    )

    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"
    env["BRAKERRAK_SYSTEMD_RUN_DIR"] = str(systemd_run)

    def _run(mode: str, target_board: str = "ultrarisc-dp1000") -> subprocess.CompletedProcess[str]:
        state_file.write_text(mode, encoding="utf-8")
        if calls_file.exists():
            calls_file.unlink()
        script = "\n".join(
            [
                f"source {shlex.quote(str(LIB_COMMON_SH))}",
                ssh_helpers,
                f'TARGET_BOARD="{target_board}" TARGET_ARCH="riscv64" CLI_STAGE_DIR=""',
                'ADMIN_USER=""',
                "_brak_ensure_ssh_running",
            ]
        )
        return subprocess.run(
            ["bash", "-euo", "pipefail", "-c", script],
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    # 1. Already active + enabled -> idempotent [SKIP]
    p_ok = _run("active")
    assert p_ok.returncode == 0, p_ok.stderr
    assert "[SKIP]" in p_ok.stdout
    assert "already active and enabled" in p_ok.stdout
    assert "enable " not in calls_file.read_text(encoding="utf-8")

    # 2. Ubuntu 24.04 socket-activated ssh.socket active + enabled -> idempotent [SKIP]
    p_sock = _run("socket_active")
    assert p_sock.returncode == 0, p_sock.stderr
    assert "[SKIP]" in p_sock.stdout
    assert "ssh.socket" in p_sock.stdout

    # 3. Masked + stopped ssh.service -> unmasks, enables --now, and succeeds
    p_rec = _run("masked")
    assert p_rec.returncode == 0, p_rec.stderr
    assert "[OK]" in p_rec.stdout
    calls = calls_file.read_text(encoding="utf-8")
    assert "unmask ssh.service" in calls
    assert "enable --now ssh.service" in calls

    # 4. Completely broken SSH -> fails loudly BEFORE operator closes terminal
    p_bad = _run("broken")
    assert p_bad.returncode != 0
    assert "SSH Safety Guard FAILED" in p_bad.stderr
    assert "Do NOT close this session" in p_bad.stderr

    # 5. ESP32-P4 MCU target -> skips cleanly without invoking systemctl
    p_p4 = _run("broken", target_board="espressif-esp32p4")
    assert p_p4.returncode == 0, p_p4.stderr
    assert not calls_file.exists()


def test_forge_postflight_summary_targets_active_pg_cluster_when_coexisting(tmp_path: Path) -> None:
    """When PG 18 (5433) and PG 19 (5432, down) coexist, Stage 6 queries via --cluster."""
    forge_helpers = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_is_optional_nvme_persona",
            "_brak_should_skip_optional_nvme",
            "_brak_is_block_device",
            "_brak_should_skip_os_backed_nvme",
        ),
    )
    summary_block = _extract_forge_summary_block()
    mock_bin = tmp_path / "bin"
    mock_bin.mkdir()

    _write_executable(
        mock_bin / "sudo",
        (
            "#!/usr/bin/env bash\n"
            'while [[ "${1:-}" == -* ]]; do\n'
            '  [[ "$1" == "-u" ]] && shift\n'
            "  shift\n"
            "done\n"
            'exec "$@"\n'
        ),
    )
    _write_executable(
        mock_bin / "psql",
        (
            "#!/usr/bin/env bash\n"
            'cluster=""\n'
            'sql=""\n'
            "while [[ $# -gt 0 ]]; do\n"
            '  case "$1" in\n'
            '    --cluster) cluster="$2"; shift 2 ;;\n'
            '    -c|-tAc)   sql="$2"; shift 2 ;;\n'
            "    *)         shift ;;\n"
            "  esac\n"
            "done\n"
            'if [[ "$cluster" == "${EXPECTED_CLUSTER:-}" ]]; then\n'
            '  case "$sql" in\n'
            '    *data_directory*) printf "/mnt/nvme_pgdata/postgresql/%s\\n" "$cluster" ;;\n'
            '    *io_method*)      printf "io_uring\\n" ;;\n'
            '    *shared_buffers*) printf "8GB\\n" ;;\n'
            "  esac\n"
            "  exit 0\n"
            "fi\n"
            'echo "psql: error: connection on default port 5432 failed" >&2\n'
            "exit 2\n"
        ),
    )
    _write_executable(
        mock_bin / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            'if [[ "$1" == "is-active" && "${2:-}" != "--quiet" ]]; then printf "inactive\\n"; fi\n'
            "exit 3\n"
        ),
    )
    _write_executable(
        mock_bin / "findmnt",
        (
            "#!/usr/bin/env bash\n"
            'printf "/dev/mapper/vg_braker-lv_pgdata /mnt/nvme_pgdata xfs rw\\n"\n'
        ),
    )
    _write_executable(mock_bin / "nproc", "#!/usr/bin/env bash\nprintf '4\\n'\n")
    _write_executable(mock_bin / "vgs", "#!/usr/bin/env bash\nexit 1\n")

    for edition, expected_cluster, expected_label in (
        ("", "18/main", "PG 18 Async I/O    : io_method = io_uring"),
        ("slonik19", "19/main", "PG 19 Async I/O    : io_method = io_uring"),
    ):
        env = _isolated_shell_env(tmp_path)
        env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"
        env["EXPECTED_CLUSTER"] = expected_cluster
        script = "\n".join(
            [
                f"source {shlex.quote(str(LIB_COMMON_SH))}",
                forge_helpers,
                'TARGET_BOARD="eswin-eic7700x" TARGET_ARCH="riscv64" STORAGE_MEDIA="nvme"',
                'CLI_STAGE_DIR="" FORGE_PASS="2" TARGET_HOSTNAME="devbox-p550"',
                f'NODE_ROLE="devbox" RVDK_TUNE_PROFILE="data" BRAKERRAK_EDITION="{edition}"',
                'PIGEON_ROLE="pigeoneer" ENABLE_POSTGRES="true" ENABLE_NFS_SERVER="false"',
                'CLI_WITH_TAILSCALE="false" NVME_DEV="/dev/nvme0n1" MOUNT_POINT="/mnt/nvme_pgdata"',
                'NFS_MOUNT_POINT="/mnt/nfs_vault" VG_NAME="vg_braker" MQTT_PORT="1883"',
                'LAB_SUBNET="10.0.0.0/24"',
                summary_block,
            ]
        )
        proc = subprocess.run(
            ["bash", "-euo", "pipefail", "-c", script],
            env=env,
            stdin=subprocess.DEVNULL,
            capture_output=True,
            text=True,
            check=False,
        )
        assert proc.returncode == 0, proc.stderr
        assert f"PG Data Directory  : /mnt/nvme_pgdata/postgresql/{expected_cluster}" in proc.stdout
        assert expected_label in proc.stdout
        assert "PG Shared Buffers  : 8GB" in proc.stdout


def test_brak_disable_postgresql_compat_stops_active_cluster_when_meta_inactive(
    tmp_path: Path,
) -> None:
    """Legacy compat stops active @18-main & disables @19-main when postgresql.service is dead."""
    helpers = _extract_shell_functions(
        FORGE_SH,
        (
            "_brak_resolve_rvdk_cmd",
            "_brak_resolve_rvdk_engine_dir",
            "_brak_has_rvdk_script",
            "_brak_legacy_compat_allowed",
            "_brak_service_active_or_enabled",
            "_brak_reclaim_hugepages_compat",
            "_brak_disable_hugepages",
            "_brak_disable_postgresql",
        ),
    )
    mock_bin = tmp_path / "bin"
    state_dir = tmp_path / "state"
    mock_bin.mkdir()
    (state_dir / "enabled").mkdir(parents=True)
    (state_dir / "active").mkdir(parents=True)
    # Realistic state after `rvdk postgresql` on a node with a coexisting enabled PG19 cluster:
    (state_dir / "enabled" / "postgresql.service").write_text("", encoding="utf-8")
    (state_dir / "enabled" / "postgresql@19-main.service").write_text("", encoding="utf-8")
    (state_dir / "active" / "postgresql@18-main.service").write_text("", encoding="utf-8")

    _write_executable(
        mock_bin / "systemctl",
        (
            "#!/usr/bin/env bash\n"
            f"STATE_DIR={shlex.quote(str(state_dir))}\n"
            'cmd="${1:-}"; shift || true\n'
            'norm() { [[ "$1" == *.* ]] && printf "%s" "$1" || printf "%s.service" "$1"; }\n'
            'is_active() { [[ -f "${STATE_DIR}/active/$(norm "$1")" ]]; }\n'
            'is_enabled() { [[ -f "${STATE_DIR}/enabled/$(norm "$1")" ]]; }\n'
            'case "$cmd" in\n'
            "  is-active)\n"
            '    [[ "${1:-}" == "--quiet" ]] && shift\n'
            '    is_active "$1" && exit 0 || exit 3\n'
            "    ;;\n"
            "  is-enabled)\n"
            '    [[ "${1:-}" == "--quiet" ]] && shift\n'
            '    if is_enabled "$1"; then printf "enabled\\n"; exit 0; fi\n'
            '    if [[ -f "${STATE_DIR}/enabled-runtime/$(norm "$1")" ]]; then\n'
            '      printf "enabled-runtime\\n"; exit 0\n'
            "    fi\n"
            '    printf "disabled\\n"; exit 1\n'
            "    ;;\n"
            "  disable)\n"
            '    now=0; [[ "${1:-}" == "--now" ]] && { now=1; shift; }\n'
            '    for u in "$@"; do\n'
            '      nu="$(norm "$u")"\n'
            '      rm -f "${STATE_DIR}/enabled/${nu}"\n'
            '      if (( now == 1 )) && is_active "$nu"; then\n'
            '        rm -f "${STATE_DIR}/active/${nu}"\n'
            "      fi\n"
            "    done\n"
            "    exit 0\n"
            "    ;;\n"
            "  stop)\n"
            '    for u in "$@"; do rm -f "${STATE_DIR}/active/$(norm "$u")"; done\n'
            "    exit 0\n"
            "    ;;\n"
            "  list-units)\n"
            '    for f in "${STATE_DIR}/active"/*; do\n'
            '      [[ -f "$f" ]] && printf "%s loaded active running x\\n" "$(basename "$f")"\n'
            "    done\n"
            "    exit 0\n"
            "    ;;\n"
            "  list-unit-files)\n"
            '    for f in "${STATE_DIR}/enabled"/*; do\n'
            '      [[ -f "$f" ]] && printf "%s enabled enabled\\n" "$(basename "$f")"\n'
            "    done\n"
            "    exit 0\n"
            "    ;;\n"
            "esac\n"
            "exit 0\n"
        ),
    )
    _write_executable(mock_bin / "sysctl", "#!/usr/bin/env bash\nexit 0\n")
    mock_rvdk = _write_executable(tmp_path / "rvdk_legacy", "#!/usr/bin/env bash\nexit 0\n")

    env = _isolated_shell_env(tmp_path)
    env["PATH"] = f"{mock_bin}:{env.get('PATH', '/usr/bin:/bin')}"
    script = "\n".join(
        [
            f"source {shlex.quote(str(LIB_COMMON_SH))}",
            helpers,
            'ACTION="forge"',
            'BRAKERRAK_LEGACY_RVDK_COMPAT="true"',
            'NODE_ROLE="devbox"',
            f"RVDK_BIN={shlex.quote(str(mock_rvdk))}",
            "_brak_disable_postgresql",
        ]
    )
    proc = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert not (state_dir / "active" / "postgresql@18-main.service").exists()
    assert not (state_dir / "enabled" / "postgresql@19-main.service").exists()
    assert not (state_dir / "enabled" / "postgresql.service").exists()

    # Pass 2: generator-backed enabled-runtime on inactive @18-main must NOT re-trigger disable
    (state_dir / "enabled-runtime").mkdir(parents=True, exist_ok=True)
    (state_dir / "enabled-runtime" / "postgresql@18-main.service").write_text("", encoding="utf-8")
    proc2 = subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc2.returncode == 0, proc2.stderr
    assert "DEPRECATED:" not in proc2.stderr


@pytest.mark.parametrize(
    ("cli_flags", "expected_day0_suffix"),
    [
        (["--keep-mirrors"], ["--keep-mirrors"]),
        (["--reprobe-mirrors"], ["--reprobe-mirrors"]),
    ],
)
def test_forge_day0_mirror_flag_forwarding(
    tmp_path: Path, cli_flags: list[str], expected_day0_suffix: list[str]
) -> None:
    text = FORGE_SH.read_text(encoding="utf-8")
    parser_match = re.search(r'(?ms)^CLI_ROLE="".*?^done$', text)
    assert parser_match is not None, "Could not locate CLI parser block in forge.sh"
    day0_match = re.search(
        r'(?ms)^    DAY0_FLAGS=\(--user.*?^    run_rvdk day0 "\$\{DAY0_FLAGS\[@\]\}"$',
        text,
    )
    assert day0_match is not None, "Could not locate DAY0_FLAGS dispatch block in forge.sh"

    args_str = " ".join(shlex.quote(a) for a in cli_flags)
    script = f"""
set -euo pipefail
source {shlex.quote(str(LIB_COMMON_SH))}
log_fatal() {{ printf '%s\\n' "$1" >&2; exit 1; }}
print_usage() {{ :; }}
print_version() {{ :; }}
run_rvdk() {{ printf '%s\\n' "$*"; }}
TARGET_BOARD="starfive-jh7110"
ADMIN_USER="operator"
TARGET_HOSTNAME="devbox-vf2"
APT_UPDATED="false"
set -- {args_str}
{parser_match.group(0)}
{day0_match.group(0)}
"""
    proc = subprocess.run(
        ["bash", "-c", script],
        env=_isolated_shell_env(tmp_path),
        stdin=subprocess.DEVNULL,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    expected = [
        "day0",
        "--user",
        "operator",
        "--hostname",
        "devbox-vf2",
        "--nopasswd",
        *expected_day0_suffix,
    ]
    assert proc.stdout.strip().split() == expected


def test_brakerrak_mirrors_status_delegates_unprivileged_to_rvdk(tmp_path: Path) -> None:
    log_file = tmp_path / "rvdk_mirrors.log"
    fake_rvdk = _write_executable(
        tmp_path / "fake-rvdk",
        f"""#!/usr/bin/env bash
printf '%s\\n' "$*" > {shlex.quote(str(log_file))}
printf '[RVDK:MIRRORS] ok\\n'
""",
    )
    env = _isolated_shell_env(tmp_path)
    env["RVDK_BIN"] = str(fake_rvdk)
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)

    proc = subprocess.run(
        ["bash", str(FORGE_SH), "mirrors", "status"],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, proc.stderr
    assert "[RVDK:MIRRORS] ok" in proc.stdout
    assert log_file.read_text(encoding="utf-8").strip() == "mirrors status"


def test_verify_convergence_forwards_reprobe_mirrors_to_pass1_only() -> None:
    text = (REPO_ROOT / "src" / "scripts" / "verify-convergence.sh").read_text(encoding="utf-8")
    assert "--no-pkg-cache|--reprobe-mirrors)" in text
    assert "RVDK_KEEP_VENDOR_MIRRORS,RVDK_REPROBE_MIRRORS" in text

