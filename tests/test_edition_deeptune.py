"""Tests for BrakerRak Edition DeepTune store, role/edition validation, and RVDK boundary."""

from __future__ import annotations

import re
import shlex
import subprocess
from pathlib import Path

import pytest

from brakerrak_ort.profiles import (
    CANONICAL_TUNES,
    EDITION_ALIASES,
    EDITION_SPECS,
    ROLE_DEFAULTS,
    default_tune_for_role,
    edition_to_rvdk_tune,
    normalize_edition_tune,
)

REPO_ROOT = Path(__file__).resolve().parent.parent
LIB_COMMON_SH = REPO_ROOT / "src" / "scripts" / "lib-common.sh"
FORGE_SH = REPO_ROOT / "forge.sh"
DEEPTUNE_STORE = REPO_ROOT / "src" / "deeptune"
RVDK_REPO = REPO_ROOT.parent / "riscv-data-kit"


def _run_bash(script: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", "-euo", "pipefail", "-c", script],
        capture_output=True,
        text=True,
        check=False,
    )


def test_edition_parity_between_python_profiles_and_lib_common() -> None:
    """100% Bash/Python parity across EDITION_SPECS and EDITION_ALIASES."""
    for slug, spec in EDITION_SPECS.items():
        assert spec.slug == slug
        assert spec.owner_role in ROLE_DEFAULTS
        assert spec.rvdk_tune in CANONICAL_TUNES
        assert normalize_edition_tune(slug) == slug
        assert edition_to_rvdk_tune(slug) == spec.rvdk_tune

    inputs = sorted(
        set(EDITION_ALIASES.keys())
        | set(EDITION_SPECS.keys())
        | {"DUALDRIVE", "BlackVault", "HAILO-10H", "data", "ai", "iot", "unknown-edition"}
    )
    lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    for idx, raw in enumerate(inputs):
        q = shlex.quote(raw)
        lines.append(
            f'printf "ED|{idx}|%s|%s|%s\\n" '
            f'"$(brak_normalize_edition_tune {q})" '
            f'"$(brak_edition_to_rvdk_tune {q})" '
            f'"$(brak_edition_owner_role {q})"'
        )
    res = _run_bash("\n".join(lines))
    assert res.returncode == 0, res.stderr

    parsed: dict[int, tuple[str, str, str]] = {}
    for line in res.stdout.splitlines():
        if not line.startswith("ED|"):
            continue
        _, idx_s, norm, rvdk_t, owner = line.split("|", 4)
        parsed[int(idx_s)] = (norm, rvdk_t, owner)

    assert len(parsed) == len(inputs)
    for idx, raw in enumerate(inputs):
        py_norm = normalize_edition_tune(raw)
        py_rvdk = edition_to_rvdk_tune(raw)
        py_owner = EDITION_SPECS[py_norm].owner_role if py_norm is not None else None
        assert parsed[idx] == (py_norm or "", py_rvdk or "", py_owner or ""), (
            f"Mismatch for {raw!r}"
        )


@pytest.mark.parametrize(
    ("role", "expected_tune"),
    [
        ("brakerbox", "data"),
        ("babbagebox", "ai"),
        ("blaisebox", "ai"),
        ("thingbox", "iot"),
        ("devbox", "base"),
        ("mulebox", "base"),
    ],
)
def test_default_role_tune_when_omitted(role: str, expected_tune: str) -> None:
    """Omitting --tune maps each BrakerRak role onto its generic RVDK base tune."""
    assert default_tune_for_role(role) == expected_tune
    res = _run_bash(
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        f"brak_role_to_rvdk_tune {shlex.quote(role)}"
    )
    assert res.returncode == 0, res.stderr
    assert res.stdout.strip() == expected_tune


@pytest.mark.parametrize(
    ("role", "edition", "target", "should_pass"),
    [
        ("brakerbox", "dualdrive", "ultrarisc-dp1000", True),
        ("brakerbox", "blackdrive", "ultrarisc-dp1000", True),
        ("brakerbox", "singledrive", "eswin-eic7700x", True),
        ("brakerbox", "blackvault", "ultrarisc-dp1000", True),
        ("brakerbox", "decanic", "ultrarisc-dp1000", True),
        ("brakerbox", "inferbase", "eswin-eic7700x", True),
        ("brakerbox", "rockdrive", "eswin-eic7700x", True),
        ("brakerbox", "rockvault", "eswin-eic7700x", True),
        ("babbagebox", "blackhole", "ultrarisc-dp1000", True),
        ("babbagebox", "p150a", "ultrarisc-dp1000", True),
        ("babbagebox", "hailohive", "ultrarisc-dp1000", True),
        ("blaisebox", "hailo8l", "starfive-jh7110", True),
        ("blaisebox", "hailo8", "eswin-eic7700x", True),
        ("blaisebox", "hailo10h", "eswin-eic7700x", True),
        ("blaisebox", "a100", "spacemit-k3", True),
        ("blaisebox", "kyx1", "spacemit-k1", True),
        ("blaisebox", "rockai", "eswin-eic7700x", True),
        ("devbox", "dualdrive", "ultrarisc-dp1000", True),
        ("devbox", "blackhole", "ultrarisc-dp1000", True),
        # Cross-role rejections
        ("brakerbox", "blackhole", "ultrarisc-dp1000", False),
        ("brakerbox", "hailo10h", "eswin-eic7700x", False),
        ("babbagebox", "dualdrive", "ultrarisc-dp1000", False),
        ("babbagebox", "hailo10h", "ultrarisc-dp1000", False),
        ("blaisebox", "blackvault", "eswin-eic7700x", False),
        ("blaisebox", "blackhole", "ultrarisc-dp1000", False),
        ("thingbox", "blackdrive", "starfive-jh7110", False),
        # Silicon boundary rejections (ESP32-P4 lacks MMU/PCIe)
        ("devbox", "dualdrive", "espressif-esp32p4", False),
        ("devbox", "blackhole", "espressif-esp32p4", False),
    ],
)
def test_role_vs_edition_validation_matrix(
    role: str,
    edition: str,
    target: str,
    should_pass: bool,
) -> None:
    """Edition tunes enforce role ownership and underlying silicon constraints."""
    res = _run_bash(
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        f"brak_validate_role_edition "
        f"{shlex.quote(role)} {shlex.quote(edition)} {shlex.quote(target)}"
    )
    if should_pass:
        assert res.returncode == 0, res.stderr
    else:
        assert res.returncode != 0
        assert res.stderr.strip() != ""


def test_flat_edition_store_naming_and_resolution() -> None:
    """Flat store uses {role}-{target}-{edition}.sh and resolves via target aliases & devbox."""
    scripts = sorted(DEEPTUNE_STORE.glob("*.sh"))
    assert len(scripts) >= 2
    name_re = re.compile(r"^(brakerbox|babbagebox|blaisebox|thingbox)-[a-z0-9-]+-[a-z0-9]+\.sh$")
    for path in scripts:
        assert name_re.match(path.name), f"Invalid edition script name: {path.name}"
        help_res = subprocess.run(
            ["bash", str(path), "--help"],
            capture_output=True,
            text=True,
            check=False,
        )
        assert help_res.returncode == 0, f"--help failed on {path.name}: {help_res.stderr}"

    eng = shlex.quote(str(REPO_ROOT))
    res = _run_bash(
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        f'printf "1:%s\\n" "$(brak_resolve_edition_script {eng} brakerbox milkv/titan dualdrive)"\n'
        f'printf "2:%s\\n" "$(brak_resolve_edition_script {eng} brakerbox dp1000 blackvault)"\n'
        f'printf "3:%s\\n" "$(brak_resolve_edition_script {eng} devbox titan dualdrive)"\n'
        f'r4="$(brak_resolve_edition_script {eng} brakerbox p550 dualdrive || echo X)"\n'
        'printf "4:%s\\n" "$r4"\n'
    )
    assert res.returncode == 0, res.stderr
    out = dict(line.split(":", 1) for line in res.stdout.splitlines() if ":" in line)
    assert out["1"].endswith("/src/deeptune/brakerbox-titan-dualdrive.sh")
    assert out["2"].endswith("/src/deeptune/brakerbox-titan-blackvault.sh")
    assert out["3"].endswith("/src/deeptune/brakerbox-titan-dualdrive.sh")
    assert out["4"] == "X"


def test_deeptune_list_and_fail_fast_preconditions() -> None:
    """`brakerrak deeptune --list` enumerates editions and `check` fails fast off-target."""
    list_res = subprocess.run(
        ["bash", str(FORGE_SH), "deeptune", "--list"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert list_res.returncode == 0, list_res.stderr
    assert "brakerbox-titan-dualdrive" in list_res.stdout
    assert "brakerbox-titan-blackvault" in list_res.stdout

    for script_name in ("brakerbox-titan-dualdrive.sh", "brakerbox-titan-blackvault.sh"):
        chk = subprocess.run(
            ["bash", str(DEEPTUNE_STORE / script_name), "check"],
            capture_output=True,
            text=True,
            check=False,
        )
        assert chk.returncode != 0
        assert "BRAKERRAK:EDITION-CHECK:FAILED" in chk.stderr


def test_rvdk_rejects_brakerrak_edition_tunes() -> None:
    """Upstream RVDK rejects BrakerRak edition slugs (`blackvault`, `dualdrive`)."""
    os_dt = RVDK_REPO / "src" / "os" / "deeptune.sh"
    titan_dt = RVDK_REPO / "src" / "boards" / "milkv" / "titan" / "deeptune.sh"
    if not os_dt.is_file() or not titan_dt.is_file():
        pytest.skip("Sibling riscv-data-kit checkout not present")

    for script in (os_dt, titan_dt):
        for bad_tune in ("blackvault", "dualdrive", "blackhole", "hailo10h"):
            res = subprocess.run(
                ["bash", str(script), "--tune", bad_tune],
                capture_output=True,
                text=True,
                check=False,
            )
            assert res.returncode != 0, f"{script.name} unexpectedly accepted --tune {bad_tune}"
            assert "Invalid --tune" in res.stderr
