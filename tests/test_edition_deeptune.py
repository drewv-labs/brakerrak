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
        | {
            "BIDRIVE",
            "BlackVault",
            "Slonik",
            "Ganesha",
            "NFS-Ganesha",
            "HAILO-10H",
            "data",
            "ai",
            "iot",
            "unknown-edition",
        }
    )
    lines = [f"source {shlex.quote(str(LIB_COMMON_SH))}"]
    for idx, raw in enumerate(inputs):
        q = shlex.quote(raw)
        lines.append(
            f'printf "ED|{idx}|%s|%s|%s|%s\\n" '
            f'"$(brak_normalize_edition_tune {q})" '
            f'"$(brak_edition_to_rvdk_tune {q})" '
            f'"$(brak_edition_owner_role {q})" '
            f'"$(brak_edition_service_defaults {q})"'
        )
    res = _run_bash("\n".join(lines))
    assert res.returncode == 0, res.stderr

    parsed: dict[int, tuple[str, str, str, str]] = {}
    for line in res.stdout.splitlines():
        if not line.startswith("ED|"):
            continue
        _, idx_s, norm, rvdk_t, owner, svc_defaults = line.split("|", 5)
        parsed[int(idx_s)] = (norm, rvdk_t, owner, svc_defaults)

    assert len(parsed) == len(inputs)
    for idx, raw in enumerate(inputs):
        py_norm = normalize_edition_tune(raw)
        py_rvdk = edition_to_rvdk_tune(raw)
        py_spec = EDITION_SPECS[py_norm] if py_norm is not None else None
        py_owner = py_spec.owner_role if py_spec is not None else None
        expected_svc_tokens: list[str] = []
        if py_spec is not None:
            if py_spec.enable_postgres is not None:
                expected_svc_tokens.append(
                    f"ENABLE_POSTGRES={'true' if py_spec.enable_postgres else 'false'}"
                )
            if py_spec.enable_mqtt_broker is not None:
                expected_svc_tokens.append(
                    f"ENABLE_MQTT_BROKER={'true' if py_spec.enable_mqtt_broker else 'false'}"
                )
            if py_spec.enable_nfs_server is not None:
                expected_svc_tokens.append(
                    f"ENABLE_NFS_SERVER={'true' if py_spec.enable_nfs_server else 'false'}"
                )
            if py_spec.nfs_backend is not None:
                expected_svc_tokens.append(f"NFS_BACKEND={py_spec.nfs_backend}")
        py_svc = " ".join(expected_svc_tokens)
        assert parsed[idx] == (py_norm or "", py_rvdk or "", py_owner or "", py_svc), (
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
        ("brakerbox", "bidrive", "ultrarisc-dp1000", True),
        ("brakerbox", "blackdrive", "ultrarisc-dp1000", True),
        ("brakerbox", "blackdrive", "starfive-jh7110", True),
        ("brakerbox", "singledrive", "eswin-eic7700x", True),
        ("brakerbox", "blackvault", "ultrarisc-dp1000", True),
        ("brakerbox", "decanic", "ultrarisc-dp1000", True),
        ("brakerbox", "inferbase", "eswin-eic7700x", True),
        ("brakerbox", "slonik18", "ultrarisc-dp1000", True),
        ("brakerbox", "slonik18", "starfive-jh7110", True),
        ("brakerbox", "slonik19", "eswin-eic7700x", True),
        ("brakerbox", "slonik", "ultrarisc-dp1000", True),
        ("brakerbox", "slonik", "starfive-jh7110", True),
        ("brakerbox", "ganesha", "eswin-eic7700x", True),
        ("brakerbox", "nfs-ganesha", "ultrarisc-dp1000", True),
        ("brakerbox", "blackvault", "eswin-eic7700x", True),
        ("brakerbox", "rockdrive", "eswin-eic7700x", False),
        ("brakerbox", "rockvault", "eswin-eic7700x", False),
        ("babbagebox", "blackhole", "ultrarisc-dp1000", True),
        ("babbagebox", "p150a", "ultrarisc-dp1000", True),
        ("babbagebox", "hailohive", "ultrarisc-dp1000", True),
        ("blaisebox", "hailo8l", "starfive-jh7110", True),
        ("blaisebox", "hailo8", "eswin-eic7700x", True),
        ("blaisebox", "hailo10h", "eswin-eic7700x", True),
        ("blaisebox", "a100", "spacemit-k3", True),
        ("blaisebox", "kyx1", "spacemit-k1", True),
        ("blaisebox", "rockai", "eswin-eic7700x", True),
        ("blaisebox", "eswin20t", "eswin-eic7700x", True),
        ("blaisebox", "eswin-20t", "eswin-eic7700x", True),
        ("devbox", "bidrive", "ultrarisc-dp1000", True),
        ("devbox", "blackdrive", "starfive-jh7110", True),
        ("devbox", "slonik", "starfive-jh7110", True),
        ("devbox", "ganesha", "eswin-eic7700x", True),
        ("devbox", "blackhole", "ultrarisc-dp1000", True),
        # Cross-role rejections
        ("brakerbox", "blackhole", "ultrarisc-dp1000", False),
        ("brakerbox", "hailo10h", "eswin-eic7700x", False),
        ("babbagebox", "bidrive", "ultrarisc-dp1000", False),
        ("babbagebox", "slonik", "ultrarisc-dp1000", False),
        ("babbagebox", "hailo10h", "ultrarisc-dp1000", False),
        ("blaisebox", "blackvault", "eswin-eic7700x", False),
        ("blaisebox", "ganesha", "eswin-eic7700x", False),
        ("blaisebox", "blackhole", "ultrarisc-dp1000", False),
        ("thingbox", "blackdrive", "starfive-jh7110", False),
        ("thingbox", "slonik", "starfive-jh7110", False),
        # Silicon boundary rejections (ESP32-P4 lacks MMU/PCIe)
        ("devbox", "bidrive", "espressif-esp32p4", False),
        ("devbox", "slonik", "espressif-esp32p4", False),
        ("devbox", "ganesha", "espressif-esp32p4", False),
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
        f'printf "1:%s\\n" "$(brak_resolve_edition_script {eng} brakerbox milkv/titan bidrive)"\n'
        f'printf "2:%s\\n" "$(brak_resolve_edition_script {eng} brakerbox dp1000 blackvault)"\n'
        f'printf "3:%s\\n" "$(brak_resolve_edition_script {eng} devbox titan bidrive)"\n'
        f'r4="$(brak_resolve_edition_script {eng} brakerbox p550 bidrive || echo X)"\n'
        'printf "4:%s\\n" "$r4"\n'
        f'printf "5:%s\\n" "$(brak_resolve_edition_script {eng} blaisebox starfive/vf2 hailo8)"\n'
        f'printf "6:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox starfive-jh7110 hailo-8)"\n'
        f'printf "7:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 hailo8)"\n'
        f'printf "8:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox orangepi/rv2 blackdrive)"\n'
        f'printf "9:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox spacemit-k1 singledrive)"\n'
        f'printf "10:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 blackdrive)"\n'
        f'printf "11:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive/vf2 blackdrive)"\n'
        f'printf "12:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive-jh7110 blackdrive)"\n'
        f'printf "13:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 blackdrive)"\n'
        f'printf "14:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox milkv/titan blackdrive)"\n'
        f'printf "15:%s\\n" "$(brak_resolve_edition_script {eng} brakerbox dp1000 singledrive)"\n'
        f'printf "16:%s\\n" "$(brak_resolve_edition_script {eng} devbox titan blackdrive)"\n'
        f'printf "17:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox starfive/vf2 hailo8l)"\n'
        f'printf "18:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox starfive-jh7110 hailo-8l)"\n'
        f'printf "19:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 hailo8l)"\n'
        f'printf "20:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 blackdrive)"\n'
        f'printf "21:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x singledrive)"\n'
        f'printf "22:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 blackdrive)"\n'
        f'printf "70:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 inferbase)"\n'
        f'printf "71:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x inferbase)"\n'
        f'printf "72:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 inferbase)"\n'
        f'printf "23:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox orangepi/rv2 hailo8)"\n'
        f'printf "24:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox spacemit-k1 hailo-8)"\n'
        f'printf "25:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 hailo8)"\n'
        f'printf "26:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} babbagebox milkv/titan blackhole)"\n'
        f'printf "27:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} babbagebox dp1000 p150a)"\n'
        f'printf "28:%s\\n" "$(brak_resolve_edition_script {eng} devbox titan blackhole)"\n'
        f'printf "29:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox sifive/p550 eswin20t)"\n'
        f'printf "30:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} blaisebox eswin-eic7700x eswin-20t)"\n'
        f'printf "31:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 eswin20t)"\n'
        f'printf "32:%s\\n" "$(brak_native_edition_for_board sifive/p550)"\n'
        f'printf "33:%s\\n" "$(brak_normalize_tune native)"\n'
        f'printf "34:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 blackvault)"\n'
        f'printf "35:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x blackvault)"\n'
        f'printf "36:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 blackvault)"\n'
        f'printf "40:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive/vf2 slonik18)"\n'
        f'printf "41:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive-jh7110 slonik18)"\n'
        f'printf "42:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 slonik18)"\n'
        f'printf "43:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox orangepi/rv2 slonik18)"\n'
        f'printf "44:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox spacemit-k1 slonik18)"\n'
        f'printf "45:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 slonik18)"\n'
        f'printf "46:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 slonik18)"\n'
        f'printf "47:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x slonik18)"\n'
        f'printf "48:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 slonik18)"\n'
        f'printf "58:%s\\n" "$(brak_normalize_edition_tune slonik)"\n'
        f'printf "59:%s\\n" "$(brak_normalize_edition_tune slonik19)"\n'
        f'printf "60:%s\\n" "$(brak_normalize_edition_tune slonik18)"\n'
        f'printf "61:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive/vf2 slonik19)"\n'
        f'printf "62:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive-jh7110 slonik)"\n'
        f'printf "63:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 slonik)"\n'
        f'printf "64:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox orangepi/rv2 slonik19)"\n'
        f'printf "65:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox spacemit-k1 slonik)"\n'
        f'printf "66:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 slonik)"\n'
        f'printf "67:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 slonik19)"\n'
        f'printf "68:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x slonik)"\n'
        f'printf "69:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 slonik)"\n'
        f'printf "49:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive/vf2 ganesha)"\n'
        f'printf "50:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox starfive-jh7110 nfs-ganesha)"\n'
        f'printf "51:%s\\n" "$(brak_resolve_edition_script {eng} devbox vf2 ganesha)"\n'
        f'printf "52:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox orangepi/rv2 ganesha)"\n'
        f'printf "53:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox spacemit-k1 nfs-ganesha)"\n'
        f'printf "54:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 ganesha)"\n'
        f'printf "55:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox sifive/p550 ganesha)"\n'
        f'printf "56:%s\\n" "$(brak_resolve_edition_script '
        f'{eng} brakerbox eswin-eic7700x nfs-ganesha)"\n'
        f'printf "57:%s\\n" "$(brak_resolve_edition_script {eng} devbox p550 ganesha)"\n'
    )
    assert res.returncode == 0, res.stderr
    out = dict(line.split(":", 1) for line in res.stdout.splitlines() if ":" in line)
    assert out["1"].endswith("/src/deeptune/brakerbox-titan-bidrive.sh")
    assert out["2"].endswith("/src/deeptune/brakerbox-titan-blackvault.sh")
    assert out["3"].endswith("/src/deeptune/brakerbox-titan-bidrive.sh")
    assert out["4"] == "X"
    assert out["5"].endswith("/src/deeptune/blaisebox-vf2-hailo8.sh")
    assert out["6"].endswith("/src/deeptune/blaisebox-vf2-hailo8.sh")
    assert out["7"].endswith("/src/deeptune/blaisebox-vf2-hailo8.sh")
    assert out["8"].endswith("/src/deeptune/brakerbox-rv2-blackdrive.sh")
    assert out["9"].endswith("/src/deeptune/brakerbox-rv2-blackdrive.sh")
    assert out["10"].endswith("/src/deeptune/brakerbox-rv2-blackdrive.sh")
    assert out["11"].endswith("/src/deeptune/brakerbox-vf2-blackdrive.sh")
    assert out["12"].endswith("/src/deeptune/brakerbox-vf2-blackdrive.sh")
    assert out["13"].endswith("/src/deeptune/brakerbox-vf2-blackdrive.sh")
    assert out["14"].endswith("/src/deeptune/brakerbox-titan-blackdrive.sh")
    assert out["15"].endswith("/src/deeptune/brakerbox-titan-blackdrive.sh")
    assert out["16"].endswith("/src/deeptune/brakerbox-titan-blackdrive.sh")
    assert out["17"].endswith("/src/deeptune/blaisebox-vf2-hailo8l.sh")
    assert out["18"].endswith("/src/deeptune/blaisebox-vf2-hailo8l.sh")
    assert out["19"].endswith("/src/deeptune/blaisebox-vf2-hailo8l.sh")
    assert out["20"].endswith("/src/deeptune/brakerbox-p550-blackdrive.sh")
    assert out["21"].endswith("/src/deeptune/brakerbox-p550-blackdrive.sh")
    assert out["22"].endswith("/src/deeptune/brakerbox-p550-blackdrive.sh")
    assert out["70"].endswith("/src/deeptune/brakerbox-p550-inferbase.sh")
    assert out["71"].endswith("/src/deeptune/brakerbox-p550-inferbase.sh")
    assert out["72"].endswith("/src/deeptune/brakerbox-p550-inferbase.sh")
    assert out["23"].endswith("/src/deeptune/blaisebox-rv2-hailo8.sh")
    assert out["24"].endswith("/src/deeptune/blaisebox-rv2-hailo8.sh")
    assert out["25"].endswith("/src/deeptune/blaisebox-rv2-hailo8.sh")
    assert out["26"].endswith("/src/deeptune/babbagebox-titan-blackhole.sh")
    assert out["27"].endswith("/src/deeptune/babbagebox-titan-blackhole.sh")
    assert out["28"].endswith("/src/deeptune/babbagebox-titan-blackhole.sh")
    assert out["29"].endswith("/src/deeptune/blaisebox-p550-eswin20t.sh")
    assert out["30"].endswith("/src/deeptune/blaisebox-p550-eswin20t.sh")
    assert out["31"].endswith("/src/deeptune/blaisebox-p550-eswin20t.sh")
    assert out["32"] == "eswin20t"
    assert out["33"] == "ai:native"
    assert out["34"].endswith("/src/deeptune/brakerbox-p550-blackvault.sh")
    assert out["35"].endswith("/src/deeptune/brakerbox-p550-blackvault.sh")
    assert out["36"].endswith("/src/deeptune/brakerbox-p550-blackvault.sh")
    assert out["40"].endswith("/src/deeptune/brakerbox-vf2-slonik18.sh")
    assert out["41"].endswith("/src/deeptune/brakerbox-vf2-slonik18.sh")
    assert out["42"].endswith("/src/deeptune/brakerbox-vf2-slonik18.sh")
    assert out["43"].endswith("/src/deeptune/brakerbox-rv2-slonik18.sh")
    assert out["44"].endswith("/src/deeptune/brakerbox-rv2-slonik18.sh")
    assert out["45"].endswith("/src/deeptune/brakerbox-rv2-slonik18.sh")
    assert out["46"].endswith("/src/deeptune/brakerbox-p550-slonik18.sh")
    assert out["47"].endswith("/src/deeptune/brakerbox-p550-slonik18.sh")
    assert out["48"].endswith("/src/deeptune/brakerbox-p550-slonik18.sh")
    assert out["58"] == "slonik19"
    assert out["59"] == "slonik19"
    assert out["60"] == "slonik18"
    assert out["61"].endswith("/src/deeptune/brakerbox-vf2-slonik19.sh")
    assert out["62"].endswith("/src/deeptune/brakerbox-vf2-slonik19.sh")
    assert out["63"].endswith("/src/deeptune/brakerbox-vf2-slonik19.sh")
    assert out["64"].endswith("/src/deeptune/brakerbox-rv2-slonik19.sh")
    assert out["65"].endswith("/src/deeptune/brakerbox-rv2-slonik19.sh")
    assert out["66"].endswith("/src/deeptune/brakerbox-rv2-slonik19.sh")
    assert out["67"].endswith("/src/deeptune/brakerbox-p550-slonik19.sh")
    assert out["68"].endswith("/src/deeptune/brakerbox-p550-slonik19.sh")
    assert out["69"].endswith("/src/deeptune/brakerbox-p550-slonik19.sh")
    assert out["49"].endswith("/src/deeptune/brakerbox-vf2-ganesha.sh")
    assert out["50"].endswith("/src/deeptune/brakerbox-vf2-ganesha.sh")
    assert out["51"].endswith("/src/deeptune/brakerbox-vf2-ganesha.sh")
    assert out["52"].endswith("/src/deeptune/brakerbox-rv2-ganesha.sh")
    assert out["53"].endswith("/src/deeptune/brakerbox-rv2-ganesha.sh")
    assert out["54"].endswith("/src/deeptune/brakerbox-rv2-ganesha.sh")
    assert out["55"].endswith("/src/deeptune/brakerbox-p550-ganesha.sh")
    assert out["56"].endswith("/src/deeptune/brakerbox-p550-ganesha.sh")
    assert out["57"].endswith("/src/deeptune/brakerbox-p550-ganesha.sh")


def test_deeptune_list_and_fail_fast_preconditions(tmp_path: Path) -> None:
    """`brakerrak deeptune --list` enumerates editions and `check` fails fast off-target."""
    list_res = subprocess.run(
        ["bash", str(FORGE_SH), "deeptune", "--list"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert list_res.returncode == 0, list_res.stderr
    assert "brakerbox-titan-bidrive" in list_res.stdout
    assert "brakerbox-titan-blackdrive" in list_res.stdout
    assert "brakerbox-titan-blackvault" in list_res.stdout
    assert "brakerbox-p550-blackdrive" in list_res.stdout
    assert "brakerbox-p550-inferbase" in list_res.stdout
    assert "brakerbox-p550-blackvault" in list_res.stdout
    assert "brakerbox-p550-rockdrive" not in list_res.stdout
    assert "brakerbox-p550-rockvault" not in list_res.stdout
    assert "brakerbox-p550-slonik18" in list_res.stdout
    assert "brakerbox-p550-slonik19" in list_res.stdout
    assert "brakerbox-p550-ganesha" in list_res.stdout
    assert "brakerbox-rv2-blackdrive" in list_res.stdout
    assert "brakerbox-rv2-slonik18" in list_res.stdout
    assert "brakerbox-rv2-slonik19" in list_res.stdout
    assert "brakerbox-rv2-ganesha" in list_res.stdout
    assert "brakerbox-vf2-blackdrive" in list_res.stdout
    assert "brakerbox-vf2-slonik18" in list_res.stdout
    assert "brakerbox-vf2-slonik19" in list_res.stdout
    assert "brakerbox-vf2-ganesha" in list_res.stdout
    assert "blaisebox-vf2-hailo8" in list_res.stdout
    assert "blaisebox-vf2-hailo8l" in list_res.stdout
    assert "blaisebox-rv2-hailo8" in list_res.stdout
    assert "blaisebox-p550-eswin20t" in list_res.stdout
    assert "babbagebox-titan-blackhole" in list_res.stdout

    for script_name in (
        "brakerbox-titan-bidrive.sh",
        "brakerbox-titan-blackdrive.sh",
        "brakerbox-titan-blackvault.sh",
        "brakerbox-p550-blackdrive.sh",
        "brakerbox-p550-inferbase.sh",
        "brakerbox-p550-blackvault.sh",
        "brakerbox-p550-slonik18.sh",
        "brakerbox-p550-slonik19.sh",
        "brakerbox-p550-ganesha.sh",
        "brakerbox-rv2-blackdrive.sh",
        "brakerbox-rv2-slonik18.sh",
        "brakerbox-rv2-slonik19.sh",
        "brakerbox-rv2-ganesha.sh",
        "brakerbox-vf2-blackdrive.sh",
        "brakerbox-vf2-slonik18.sh",
        "brakerbox-vf2-slonik19.sh",
        "brakerbox-vf2-ganesha.sh",
        "blaisebox-vf2-hailo8.sh",
        "blaisebox-vf2-hailo8l.sh",
        "blaisebox-rv2-hailo8.sh",
        "blaisebox-p550-eswin20t.sh",
        "babbagebox-titan-blackhole.sh",
    ):
        chk = subprocess.run(
            ["bash", str(DEEPTUNE_STORE / script_name), "check"],
            capture_output=True,
            text=True,
            check=False,
        )
        assert chk.returncode != 0
        assert "BRAKERRAK:EDITION-CHECK:FAILED" in chk.stderr

    # Verify Hailo-8 vs Hailo-10H PCI device-ID discrimination in blaisebox-vf2-hailo8.sh
    dt_dir = tmp_path / "dt"
    dt_dir.mkdir()
    (dt_dir / "model").write_text("StarFive VisionFive 2 v1.3B\x00", encoding="utf-8")
    pci_dir = tmp_path / "sys" / "bus" / "pci" / "devices" / "0001:01:00.0"
    pci_dir.mkdir(parents=True)
    (pci_dir / "vendor").write_text("0x1e60\n", encoding="utf-8")
    (pci_dir / "device").write_text("0x45c4\n", encoding="utf-8")
    chk_h10 = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-vf2-hailo8.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
        },
    )
    assert chk_h10.returncode != 0
    assert "hailo10h" in chk_h10.stderr.lower()

    # Verify Hailo-8L vs Hailo-10H vs full Hailo-8 discrimination in blaisebox-vf2-hailo8l.sh
    chk_8l_h10 = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-vf2-hailo8l.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
        },
    )
    assert chk_8l_h10.returncode != 0
    assert "hailo10h" in chk_8l_h10.stderr.lower()

    (pci_dir / "device").write_text("0x2864\n", encoding="utf-8")
    chk_8l_full8 = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-vf2-hailo8l.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
            "BRAKERRAK_HAILO_ARCH": "HAILO8",
        },
    )
    assert chk_8l_full8.returncode != 0
    assert "hailo8" in chk_8l_full8.stderr.lower()

    (pci_dir / "device").write_text("0x45c4\n", encoding="utf-8")

    # Regression guard: Linux 6.12 blk-sysfs resets read_ahead_kb when add_random is written
    for vf2_hailo_script in ("blaisebox-vf2-hailo8.sh", "blaisebox-vf2-hailo8l.sh"):
        vf2_src = (DEEPTUNE_STORE / vf2_hailo_script).read_text(encoding="utf-8")
        udev_line = next(
            line for line in vf2_src.splitlines() if 'ATTR{queue/read_ahead_kb}="512"' in line
        )
        assert udev_line.index('ATTR{queue/add_random}="0"') < udev_line.index(
            'ATTR{queue/read_ahead_kb}="512"'
        ), (
            f"read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules "
            f"({vf2_hailo_script})"
        )

    # Verify RV2:BlackDrive board-mismatch rejection, udev ordering & systemd ordering guard
    rv2_src = (DEEPTUNE_STORE / "brakerbox-rv2-blackdrive.sh").read_text(encoding="utf-8")
    rv2_udev = next(
        line for line in rv2_src.splitlines() if 'ATTR{queue/read_ahead_kb}="256"' in line
    )
    assert rv2_udev.index('ATTR{queue/add_random}="0"') < rv2_udev.index(
        'ATTR{queue/read_ahead_kb}="256"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules"
    expected_after = (
        "After=network-online.target multi-user.target spacemit-k1-irq-affinity.service"
    )
    assert expected_after in rv2_src
    assert 'ethtool -K "$NIC" gro off' in rv2_src

    chk_rv2_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-rv2-blackdrive.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
        },
    )
    assert chk_rv2_mismatch.returncode != 0
    assert "board mismatch" in chk_rv2_mismatch.stderr.lower()

    # Verify VF2:BlackDrive Hailo-only rejection, Linux 6.12 udev ordering & APST stdin guard
    empty_dev = tmp_path / "empty_dev"
    empty_dev.mkdir()
    chk_vf2_bd = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-vf2-blackdrive.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_vf2_bd.returncode != 0
    assert "blaisebox --tune hailo8" in chk_vf2_bd.stderr

    vf2_bd_src = (DEEPTUNE_STORE / "brakerbox-vf2-blackdrive.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "512"):
        bd_udev = next(
            line
            for line in vf2_bd_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert bd_udev.index('ATTR{queue/add_random}="0"') < bd_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in vf2_bd_src

    # Verify VF2:Slonik18 Hailo-only rejection, board mismatch, Linux 6.12 udev ordering,
    # APST stdin guard, 4GB/2176 Sv39 HugePages, lz4 WAL, pure-SQL NIC, MTA trap & btrfs mask
    chk_vf2_slonik_hailo = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-vf2-slonik18.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_vf2_slonik_hailo.returncode != 0
    assert "blaisebox --tune hailo8" in chk_vf2_slonik_hailo.stderr

    vf2_slonik_src = (DEEPTUNE_STORE / "brakerbox-vf2-slonik18.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "512"):
        slonik_udev = next(
            line
            for line in vf2_slonik_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert slonik_udev.index('ATTR{queue/add_random}="0"') < slonik_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in vf2_slonik_src
    assert 'PG_SHARED_BUFFERS="4GB"' in vf2_slonik_src
    assert 'PG_HUGEPAGES="2176"' in vf2_slonik_src
    assert "wal_compression = lz4" in vf2_slonik_src
    assert "backend_flush_after = 0" in vf2_slonik_src
    assert "commit_delay = 0" in vf2_slonik_src
    assert 'ethtool -C "$NIC" rx-usecs 32 tx-usecs 128 tx-frames 8' in vf2_slonik_src
    assert "install btrfs /bin/false" in vf2_slonik_src
    assert "bsd-mailx gpg-wks-server" in vf2_slonik_src
    assert "racecar-trimmed.stamp" in vf2_slonik_src

    # Verify VF2:Ganesha Hailo-only rejection, Linux 6.12 udev ordering (ra=512 LAST),
    # APST stdin guard, Pure-TCP Ganesha 6.5 (Enable_UDP=false, Enable_NFS_Stats=false,
    # RPC_Ioq_ThrdMax=64, Delegations=None, Only_Numeric_Owners=true), compress=lzo,
    # 128M/384M VM, nr_hugepages=0, Pure-NFS NIC (50/250/16), MTA trap & trim stamp
    chk_vf2_ganesha_hailo = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-vf2-ganesha.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_vf2_ganesha_hailo.returncode != 0
    assert "blaisebox --tune hailo8" in chk_vf2_ganesha_hailo.stderr

    vf2_gan_src = (DEEPTUNE_STORE / "brakerbox-vf2-ganesha.sh").read_text(encoding="utf-8")
    gan_udev_lines = [
        line for line in vf2_gan_src.splitlines() if 'ATTR{queue/read_ahead_kb}="512"' in line
    ]
    assert len(gan_udev_lines) >= 2
    for gan_udev in gan_udev_lines:
        assert gan_udev.index('ATTR{queue/add_random}="0"') < gan_udev.index(
            'ATTR{queue/read_ahead_kb}="512"'
        ), "read_ahead_kb=512 must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in vf2_gan_src
    assert "vm.nr_hugepages = 0" in vf2_gan_src
    assert 'VM_DIRTY_BG_BYTES="134217728"' in vf2_gan_src
    assert 'VM_DIRTY_BYTES="402653184"' in vf2_gan_src
    assert "net.core.netdev_budget = 1200" in vf2_gan_src
    assert "net.ipv4.tcp_limit_output_bytes = 262144" in vf2_gan_src
    assert "Enable_UDP = false;" in vf2_gan_src
    assert "Enable_NFS_Stats = false;" in vf2_gan_src
    assert "RPC_Ioq_ThrdMax = 64;" in vf2_gan_src
    assert "Only_Numeric_Owners = true;" in vf2_gan_src
    assert "Delegations = false;" in vf2_gan_src
    assert "Delegations = None;" in vf2_gan_src
    assert "compress=lzo,noatime" in vf2_gan_src
    assert 'ethtool -C "$NIC" rx-usecs 50 tx-usecs 250 tx-frames 16' in vf2_gan_src
    assert "install btrfs /bin/false" not in vf2_gan_src
    assert "bsd-mailx gpg-wks-server" in vf2_gan_src
    assert "racecar-trimmed.stamp" in vf2_gan_src

    # Verify RV2:Slonik18 board-mismatch & unbound-NVMe diagnostics, Linux 6.12+ udev ordering,
    # APST stdin guard, spacemit-k1-irq-affinity systemd ordering, GRO=off + RPS=60 + fq_codel,
    # 3GB/1695 Sv39 HugePages, 512kB combine, gather=6, lz4 WAL, 64MB wal_buffers & bgwriter
    chk_rv2_slonik_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-rv2-slonik18.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_rv2_slonik_mismatch.returncode != 0
    assert "board mismatch" in chk_rv2_slonik_mismatch.stderr.lower()

    rv2_slonik_dt_dir = tmp_path / "rv2_slonik_dt"
    rv2_slonik_dt_dir.mkdir()
    (rv2_slonik_dt_dir / "model").write_text("ky x1 orangepi-rv2 board\x00", encoding="utf-8")
    rv2_unbound_sys = tmp_path / "rv2_unbound_sys"
    rv2_nvme_pci = rv2_unbound_sys / "bus" / "pci" / "devices" / "0001:01:00.0"
    rv2_nvme_pci.mkdir(parents=True)
    (rv2_nvme_pci / "class").write_text("0x010802\n", encoding="utf-8")
    chk_rv2_slonik_unbound = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-rv2-slonik18.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(rv2_slonik_dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(rv2_unbound_sys),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_rv2_slonik_unbound.returncode != 0
    assert "unbound from 'nvme'" in chk_rv2_slonik_unbound.stderr

    rv2_slonik_src = (DEEPTUNE_STORE / "brakerbox-rv2-slonik18.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "512"):
        rv2_sl_udev = next(
            line
            for line in rv2_slonik_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert rv2_sl_udev.index('ATTR{queue/add_random}="0"') < rv2_sl_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in rv2_slonik_src
    assert expected_after in rv2_slonik_src
    assert 'ethtool -K "$NIC" gro off' in rv2_slonik_src
    assert "printf '60' > \"${q}/rps_cpus\"" in rv2_slonik_src
    assert "fq_codel target 2ms interval 20ms ecn" in rv2_slonik_src
    assert "shared_buffers = 3GB" in rv2_slonik_src
    assert 'HP_WANT="1695"' in rv2_slonik_src
    assert "io_combine_limit = 512kB" in rv2_slonik_src
    assert "max_parallel_workers_per_gather = 6" in rv2_slonik_src
    assert "wal_compression = lz4" in rv2_slonik_src
    assert "wal_buffers = 64MB" in rv2_slonik_src
    assert "bgwriter_lru_maxpages = 600" in rv2_slonik_src
    assert "install hailo_pci /bin/false" in rv2_slonik_src

    # Verify RV2:Ganesha board-mismatch & unbound-NVMe diagnostics, Linux 6.12+ udev ordering,
    # APST stdin guard, spacemit-k1-irq-affinity systemd ordering, GRO=off + RPS=60 + fq_codel,
    # Pure-TCP Ganesha 6.5 (Enable_UDP=false, Active_krb5=false, Disable_ACL=true, M3 200k,
    # RPC_Ioq_ThrdMax=64, MemoryHigh=6G), nr_hugepages=0, 64M/256M VM, vfs_cache_pressure=25,
    # Hailo & btrfs /bin/false blacklist, and Race-Car trim stamp
    chk_rv2_gan_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-rv2-ganesha.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_rv2_gan_mismatch.returncode != 0
    assert "board mismatch" in chk_rv2_gan_mismatch.stderr.lower()

    chk_rv2_gan_unbound = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-rv2-ganesha.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(rv2_slonik_dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(rv2_unbound_sys),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_rv2_gan_unbound.returncode != 0
    assert "unbound from 'nvme'" in chk_rv2_gan_unbound.stderr

    rv2_gan_src = (DEEPTUNE_STORE / "brakerbox-rv2-ganesha.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "512"):
        rv2_g_udev = next(
            line
            for line in rv2_gan_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert rv2_g_udev.index('ATTR{queue/add_random}="0"') < rv2_g_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in rv2_gan_src
    assert expected_after in rv2_gan_src
    assert 'ethtool -K "$NIC" gro off' in rv2_gan_src
    assert "printf '60' > \"${q}/rps_cpus\"" in rv2_gan_src
    assert "fq_codel target 2ms interval 20ms ecn" in rv2_gan_src
    assert "vm.nr_hugepages = 0" in rv2_gan_src
    assert "vm.dirty_background_bytes = 67108864" in rv2_gan_src
    assert "vm.dirty_bytes = 268435456" in rv2_gan_src
    assert "vm.vfs_cache_pressure = 25" in rv2_gan_src
    assert "Enable_UDP = false;" in rv2_gan_src
    assert "Active_krb5 = false;" in rv2_gan_src
    assert "RPC_Ioq_ThrdMax = 64;" in rv2_gan_src
    assert "Entries_HWMark = 200000;" in rv2_gan_src
    assert "Disable_ACL = true;" in rv2_gan_src
    assert "Delegations = None;" in rv2_gan_src
    assert "MemoryHigh=6G" in rv2_gan_src
    assert "install hailo_pci /bin/false" in rv2_gan_src
    assert "install btrfs /bin/false" in rv2_gan_src
    assert "racecar-trimmed.stamp" in rv2_gan_src

    # Verify Titan:BlackDrive preconditions, udev ordering, APST guard, lz4 & Ganesha Minor_Versions
    titan_bd_src = (DEEPTUNE_STORE / "brakerbox-titan-blackdrive.sh").read_text(encoding="utf-8")
    titan_udev = next(
        line
        for line in titan_bd_src.splitlines()
        if 'ATTR{queue/read_ahead_kb}="256"' in line
    )
    assert titan_udev.index('ATTR{queue/add_random}="0"') < titan_udev.index(
        'ATTR{queue/read_ahead_kb}="256"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in titan_bd_src
    assert "wal_compression = lz4" in titan_bd_src
    assert "Minor_Versions = 0, 1, 2;" in titan_bd_src

    chk_titan_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-titan-blackdrive.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_titan_mismatch.returncode != 0
    assert "board mismatch" in chk_titan_mismatch.stderr.lower()

    # Verify P550:BlackDrive (RockOS default) preconditions, udev add_random-before-read_ahead_kb,
    # Ganesha 5.9 Minor_Versions=0,1 (READ_PLUS fix), RPC_Ioq_ThrdMax=16, 6GB/huge_pages=off,
    # bond0 balance-alb in /usr/lib/NetworkManager, RPS=c, pwm1=60 & cycle-free boot unit
    p550_bd_src = (DEEPTUNE_STORE / "brakerbox-p550-blackdrive.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "128"):
        bd_udev = next(
            line
            for line in p550_bd_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert bd_udev.index('ATTR{queue/add_random}="0"') < bd_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_bd_src
    assert "RPC_Ioq_ThrdMax = 16;" in p550_bd_src
    assert "Minor_Versions = 0, 1;" in p550_bd_src
    assert "wal_compression = lz4" in p550_bd_src
    assert "huge_pages = off" in p550_bd_src
    assert 'PG_SHARED_BUFFERS="6GB"' in p550_bd_src
    assert "mode=balance-alb" in p550_bd_src
    assert "/usr/lib/NetworkManager/system-connections" in p550_bd_src
    assert 'echo c > "${rxq}/rps_cpus"' in p550_bd_src
    assert "printf '60' > \"${h}/pwm1\"" in p550_bd_src
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in p550_bd_src
    assert "After=network-online.target local-fs.target\n" in p550_bd_src
    assert "systemd-gpt-auto-generator" in p550_bd_src
    assert "nm-online -q -t 15" in p550_bd_src

    chk_p550_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-p550-blackdrive.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_mismatch.stderr.lower()

    # Verify P550:InferBase hybrid DataBroker + ESWIN 20T NPU invariants:
    # udev add_random-before-read_ahead_kb, Ganesha 5.9 Minor_Versions=0,1 + RPC_Ioq_ThrdMax=16,
    # 6GB/huge_pages=off/lz4/VIP QoS, PigeonCoop 150/200 QoS, hybrid rx-usecs=64 + RPS=c,
    # pwm1=90%, NPU+DSP kmods preserved (never blacklisted), linux-libc-dev preserved,
    # --dry-run / --verify / rollback support, and cycle-free boot unit
    p550_ib_src = (DEEPTUNE_STORE / "brakerbox-p550-inferbase.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "128"):
        ib_udev = next(
            line
            for line in p550_ib_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert ib_udev.index('ATTR{queue/add_random}="0"') < ib_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_ib_src
    assert "RPC_Ioq_ThrdMax = 16;" in p550_ib_src
    assert "Minor_Versions = 0, 1;" in p550_ib_src
    assert "wal_compression = lz4" in p550_ib_src
    assert "huge_pages = off" in p550_ib_src
    assert 'PG_SHARED_BUFFERS="6GB"' in p550_ib_src
    assert "mode=balance-alb" in p550_ib_src
    assert "/usr/lib/NetworkManager/system-connections" in p550_ib_src
    assert 'ethtool -C "$nic" rx-usecs 64 tx-usecs 128 tx-frames 16' in p550_ib_src
    assert 'echo c > "${rxq}/rps_cpus"' in p550_ib_src
    assert "printf '90' > \"${h}/pwm1\"" in p550_ib_src
    assert "npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0" in p550_ib_src
    assert "blacklist eic7700_npu" not in p550_ib_src
    assert "blacklist eic7700_dsp" not in p550_ib_src
    assert '"$devpkg" != "linux-libc-dev"' in p550_ib_src
    assert "CPUWeight=150" in p550_ib_src and "IOWeight=200" in p550_ib_src
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in p550_ib_src
    assert "After=network-online.target local-fs.target\n" in p550_ib_src
    assert "systemd-gpt-auto-generator" in p550_ib_src
    assert "nm-online -q -t 15" in p550_ib_src
    assert "--dry-run" in p550_ib_src and "--verify" in p550_ib_src and "rollback" in p550_ib_src

    chk_p550_ib_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-p550-inferbase.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_ib_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_ib_mismatch.stderr.lower()

    # Verify P550:BlackVault (RockOS default) preconditions, 3-tier udev
    # add_random-before-read_ahead_kb, Ganesha 5.9 Minor_Versions=0,1 + RPC_Ioq_ThrdMax=64,
    # 6GB/huge_pages=off, lz4, bond0 balance-alb in /usr/lib/NetworkManager, RPS=e, pwm1=60
    p550_bv_src = (DEEPTUNE_STORE / "brakerbox-p550-blackvault.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "128", "1024"):
        bv_udev = next(
            line
            for line in p550_bv_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert bv_udev.index('ATTR{queue/add_random}="0"') < bv_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_bv_src
    assert "RPC_Ioq_ThrdMax = 64;" in p550_bv_src
    assert "Minor_Versions = 0, 1;" in p550_bv_src
    assert "wal_compression = lz4" in p550_bv_src
    assert "huge_pages = off" in p550_bv_src
    assert 'PG_SHARED_BUFFERS="6GB"' in p550_bv_src
    assert "mode=balance-alb" in p550_bv_src
    assert "/usr/lib/NetworkManager/system-connections" in p550_bv_src
    assert 'echo e > "${rxq}/rps_cpus"' in p550_bv_src
    assert "printf '60' > \"${h}/pwm1\"" in p550_bv_src
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in p550_bv_src
    assert "After=network-online.target local-fs.target\n" in p550_bv_src
    assert "systemd-gpt-auto-generator" in p550_bv_src
    assert "nm-online -q -t 15" in p550_bv_src

    chk_p550_bv_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-p550-blackvault.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_bv_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_bv_mismatch.stderr.lower()

    # Verify P550:Slonik18 pure-PG preconditions, udev add_random-before-read_ahead_kb,
    # 8GB/huge_pages=off, eic=32, lz4, gather=2, 128M/512M dirty, asymmetric NIC (rx=25/tx=1000/32,
    # RPS=0, RFS=0, busy_poll=0), btrfs /bin/false, pwm1=60 & cycle-free boot unit
    p550_sl_src = (DEEPTUNE_STORE / "brakerbox-p550-slonik18.sh").read_text(encoding="utf-8")
    for ra_val in ("256", "128"):
        sl_udev = next(
            line
            for line in p550_sl_src.splitlines()
            if f'ATTR{{queue/read_ahead_kb}}="{ra_val}"' in line
        )
        assert sl_udev.index('ATTR{queue/add_random}="0"') < sl_udev.index(
            f'ATTR{{queue/read_ahead_kb}}="{ra_val}"'
        ), f"read_ahead_kb={ra_val} must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_sl_src
    assert 'PG_SHARED_BUFFERS="8GB"' in p550_sl_src
    assert "huge_pages = off" in p550_sl_src
    assert "effective_io_concurrency = 32" in p550_sl_src
    assert "maintenance_io_concurrency = 32" in p550_sl_src
    assert "io_combine_limit = 256kB" in p550_sl_src
    assert "max_parallel_workers_per_gather = 2" in p550_sl_src
    assert "wal_compression = lz4" in p550_sl_src
    assert 'PG_VAC_BUF_LIMIT="64MB"' in p550_sl_src
    assert "checkpoint_flush_after = 1MB" in p550_sl_src
    assert "bgwriter_flush_after = 1MB" in p550_sl_src
    assert "bgwriter_lru_maxpages = 800" in p550_sl_src
    assert "vm.dirty_background_bytes = 134217728" in p550_sl_src
    assert "vm.dirty_bytes = 536870912" in p550_sl_src
    assert "mode=balance-alb" in p550_sl_src
    assert "/usr/lib/NetworkManager/system-connections" in p550_sl_src
    assert 'ethtool -C "$nic" rx-usecs 25 tx-usecs 1000 tx-frames 32' in p550_sl_src
    assert 'echo 0 > "${rxq}/rps_cpus"' in p550_sl_src
    assert "net.core.rps_sock_flow_entries = 0" in p550_sl_src
    assert "install btrfs /bin/false" in p550_sl_src
    assert "install fusb303b /bin/false" in p550_sl_src
    assert "printf '60' > \"${h}/pwm1\"" in p550_sl_src
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in p550_sl_src
    assert "After=network-online.target local-fs.target\n" in p550_sl_src
    assert "systemd-gpt-auto-generator" in p550_sl_src
    assert "nm-online -q -t 15" in p550_sl_src

    chk_p550_sl_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-p550-slonik18.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_sl_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_sl_mismatch.stderr.lower()

    # Verify P550:Ganesha pure-NFS preconditions, SMMU-matched ra=128 udev ordering,
    # APST stdin guard, Btrfs compress=lzo, 512M/2048M dirty bytes, L3-matched 4 MiB TCP +
    # 1 MiB TSQ + asymmetric st_gmac (rx=25/tx=1000/32, RPS=0, RFS=0, busy_poll=0),
    # warning-free TCP-only Ganesha 5.9 (Minor_Versions=0,1, RPC_Ioq_ThrdMax=64,
    # Enable_NFS_Stats=false, Only_Numeric_Owners=true, NParts=31), pwm1=60, cycle-free unit,
    # and no btrfs /bin/false blacklist
    p550_gn_src = (DEEPTUNE_STORE / "brakerbox-p550-ganesha.sh").read_text(encoding="utf-8")
    gn_udev_lines = [
        line for line in p550_gn_src.splitlines() if 'ATTR{queue/read_ahead_kb}="128"' in line
    ]
    assert len(gn_udev_lines) >= 2
    for gn_udev in gn_udev_lines:
        assert gn_udev.index('ATTR{queue/add_random}="0"') < gn_udev.index(
            'ATTR{queue/read_ahead_kb}="128"'
        ), "read_ahead_kb=128 must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_gn_src
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in p550_gn_src
    assert "remount,compress=lzo,noatime" in p550_gn_src
    assert "install btrfs /bin/false" not in p550_gn_src
    assert "install fusb303b /bin/false" in p550_gn_src
    assert "Enable_UDP = false;" in p550_gn_src
    assert "Minor_Versions = 0, 1;" in p550_gn_src
    assert "Enable_NFS_Stats = false;" in p550_gn_src
    assert "Only_Numeric_Owners = true;" in p550_gn_src
    assert "RPC_Ioq_ThrdMax = 64;" in p550_gn_src
    assert "NParts = 31;" in p550_gn_src
    assert 'MDCACHE_ENTRIES="524288"' in p550_gn_src
    assert 'GANESHA_MEM_HIGH="18G"' in p550_gn_src
    assert 'VM_DIRTY_BG_BYTES="536870912"' in p550_gn_src
    assert 'VM_DIRTY_BYTES="2147483648"' in p550_gn_src
    assert "net.core.rmem_max = 4194304" in p550_gn_src
    assert "net.ipv4.tcp_limit_output_bytes = 1048576" in p550_gn_src
    assert "net.core.netdev_budget = 1200" in p550_gn_src
    assert "net.core.rps_sock_flow_entries = 0" in p550_gn_src
    assert "net.core.busy_poll = 0" in p550_gn_src
    assert "mode=balance-alb" in p550_gn_src
    assert "/usr/lib/NetworkManager/system-connections" in p550_gn_src
    assert 'ethtool -C "$nic" rx-usecs 25 tx-usecs 1000 tx-frames 32' in p550_gn_src
    assert 'echo 0 > "${rxq}/rps_cpus"' in p550_gn_src
    assert "printf '60' > \"${h}/pwm1\"" in p550_gn_src
    assert "After=network-online.target local-fs.target\n" in p550_gn_src
    assert "systemd-gpt-auto-generator" in p550_gn_src
    assert "nm-online -q -t 15" in p550_gn_src

    chk_p550_gn_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "brakerbox-p550-ganesha.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_gn_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_gn_mismatch.stderr.lower()

    # Verify RV2:Hailo8 Hailo-10H discrimination, board mismatch, Linux 6.12 udev ordering,
    # systemd ordering after spacemit-k1-irq-affinity, GRO=off & non-OS NVMe unbind guard
    rv2_dt_dir = tmp_path / "rv2_dt"
    rv2_dt_dir.mkdir()
    (rv2_dt_dir / "model").write_text("ky x1 orangepi-rv2 board\x00", encoding="utf-8")
    chk_rv2_h10 = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-rv2-hailo8.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(rv2_dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
        },
    )
    assert chk_rv2_h10.returncode != 0
    assert "hailo10h" in chk_rv2_h10.stderr.lower()

    chk_rv2_h8_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-rv2-hailo8.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
        },
    )
    assert chk_rv2_h8_mismatch.returncode != 0
    assert "board mismatch" in chk_rv2_h8_mismatch.stderr.lower()

    rv2_h8_src = (DEEPTUNE_STORE / "blaisebox-rv2-hailo8.sh").read_text(encoding="utf-8")
    rv2_h8_udev = next(
        line for line in rv2_h8_src.splitlines() if 'ATTR{queue/read_ahead_kb}="512"' in line
    )
    assert rv2_h8_udev.index('ATTR{queue/add_random}="0"') < rv2_h8_udev.index(
        'ATTR{queue/read_ahead_kb}="512"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules"
    assert expected_after in rv2_h8_src
    assert 'ethtool -K "$NIC" gro off' in rv2_h8_src
    assert "0x010802" in rv2_h8_src and "/driver/unbind" in rv2_h8_src

    # Verify Titan:Blackhole preconditions, Wormhole/Grayskull discrimination, 1GiB HugePages,
    # Linux 6.12 udev ordering (ra=512 LAST), APST stdin guard, GOMP_SPINCOUNT=0 & no OMP_PROC_BIND
    titan_dt_dir = tmp_path / "titan_dt"
    titan_dt_dir.mkdir()
    (titan_dt_dir / "model").write_text("Milk-V Titan (UltraRISC UR-DP1000)\x00", encoding="utf-8")
    tt_sys = tmp_path / "tt_sys"
    tt_pci = tt_sys / "bus" / "pci" / "devices" / "0000:01:00.0"
    tt_pci.mkdir(parents=True)
    (tt_pci / "vendor").write_text("0x1e52\n", encoding="utf-8")
    (tt_pci / "device").write_text("0x401e\n", encoding="utf-8")
    chk_bh_wh = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "babbagebox-titan-blackhole.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(titan_dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tt_sys),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_bh_wh.returncode != 0
    assert "wormhole" in chk_bh_wh.stderr.lower()

    (tt_pci / "device").write_text("0xfaca\n", encoding="utf-8")
    chk_bh_gs = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "babbagebox-titan-blackhole.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(titan_dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tt_sys),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_bh_gs.returncode != 0
    assert "grayskull" in chk_bh_gs.stderr.lower()

    chk_bh_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "babbagebox-titan-blackhole.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_SYSFS_ROOT": str(tt_sys),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_bh_mismatch.returncode != 0
    assert "board mismatch" in chk_bh_mismatch.stderr.lower()

    bh_src = (DEEPTUNE_STORE / "babbagebox-titan-blackhole.sh").read_text(encoding="utf-8")
    bh_udev = next(
        line for line in bh_src.splitlines() if 'ATTR{queue/read_ahead_kb}="512"' in line
    )
    assert bh_udev.index('ATTR{queue/add_random}="0"') < bh_udev.index(
        'ATTR{queue/read_ahead_kb}="512"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules"
    assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in bh_src
    assert "hugepages-1048576kB" in bh_src
    assert "export GOMP_SPINCOUNT=0" in bh_src
    assert "export OMP_PROC_BIND=" not in bh_src
    assert '"default-shm-size": "4G"' in bh_src
    assert "precedence ::ffff:0:0/96  100" in bh_src
    assert "corepvt-ultrarisc" in bh_src
    assert "ultrarisc,dp1000-pvt" in bh_src
    assert 'BUILT_MODULE_NAME[0]=\\"corepvt-ultrarisc\\"' in bh_src
    assert "UR-DP1000 PVT" in bh_src

    # Verify P550:Eswin20T preconditions, udev add_random-before-read_ahead_kb,
    # systemd ordering after RVDK EIC7700X services, non-OS NVMe unbind, fan pwm1=80 & BBR+RPS=8
    chk_p550_e20_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-p550-eswin20t.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_p550_e20_mismatch.returncode != 0
    assert "board mismatch" in chk_p550_e20_mismatch.stderr.lower()

    p550_e20_src = (DEEPTUNE_STORE / "blaisebox-p550-eswin20t.sh").read_text(encoding="utf-8")
    p550_e20_udev = next(
        line for line in p550_e20_src.splitlines() if 'ATTR{queue/read_ahead_kb}="128"' in line
    )
    assert p550_e20_udev.index('ATTR{queue/add_random}="0"') < p550_e20_udev.index(
        'ATTR{queue/read_ahead_kb}="128"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.12+ udev rules"
    assert 'ATTR{queue/rq_affinity}="1"' in p550_e20_src
    assert "eic7700x-cpufreq-performance.service" in p550_e20_src
    assert "eic7700x-irq-affinity.service" in p550_e20_src
    assert "rvdk-p550-fusb-off.service" in p550_e20_src
    assert "0x010802" in p550_e20_src and "/driver/unbind" in p550_e20_src
    assert "npu_debug_control=0 npu_dump_data_enable=0 loop_buf_enable=0" in p550_e20_src
    assert "printf '80' > \"${h}/pwm1\"" in p550_e20_src
    assert "net.ipv4.tcp_congestion_control = bbr" in p550_e20_src
    assert "ethtool -C \"$nic\" rx-usecs 100 tx-usecs 128 tx-frames 16" in p550_e20_src

    # Verify Jupiter2:A100 preconditions, native board mapping, Linux 6.18+ udev ordering,
    # multi-UID TCM guard (fs.protected_regular=0), THP dual-optimum, and RVDK service ordering
    res_nat_j2 = _run_bash(
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        "brak_native_edition_for_board jupiter2\n"
        "brak_native_edition_for_board spacemit-k3\n"
    )
    assert res_nat_j2.returncode == 0, res_nat_j2.stderr
    assert res_nat_j2.stdout.splitlines() == ["a100", "a100"]

    chk_j2_mismatch = subprocess.run(
        ["bash", str(DEEPTUNE_STORE / "blaisebox-jupiter2-a100.sh"), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={
            "PATH": "/usr/bin:/bin:/usr/local/bin",
            "BRAKERRAK_DT_ROOT": str(dt_dir),
            "BRAKERRAK_DEV_ROOT": str(empty_dev),
        },
    )
    assert chk_j2_mismatch.returncode != 0
    assert "board mismatch" in chk_j2_mismatch.stderr.lower()

    j2_src = (DEEPTUNE_STORE / "blaisebox-jupiter2-a100.sh").read_text(encoding="utf-8")
    j2_udev = next(
        line for line in j2_src.splitlines() if 'ATTR{queue/read_ahead_kb}="512"' in line
    )
    assert j2_udev.index('ATTR{queue/add_random}="0"') < j2_udev.index(
        'ATTR{queue/read_ahead_kb}="512"'
    ), "read_ahead_kb must come AFTER add_random in Linux 6.18+ udev rules"
    assert "fs.protected_regular = 0" in j2_src
    assert "transparent_hugepage=always" in j2_src
    assert "blaisebox-nothp-exec" in j2_src
    assert "blaisebox-tcm-reaper" in j2_src
    assert "spacemit-k3-irq-affinity.service" in j2_src
    assert "rvdk-jupiter2-net-tune.service" in j2_src
    assert "rvdk-thp-tune.service" in j2_src
    assert 'ethtool -C "$NIC" rx-usecs 16' in j2_src
    assert "net.ipv4.tcp_congestion_control = bbr" in j2_src
    assert "nproc --all" in j2_src

    # Verify BRAKERRAK_EDITION is persisted in node.env key allowlist
    lib_src = LIB_COMMON_SH.read_text(encoding="utf-8")
    assert "BRAKERRAK_EDITION" in lib_src


def test_forge_rvdk_script_discovery_supports_src_layout(tmp_path: Path) -> None:
    """`_brak_has_rvdk_script` discovers modules under both flat and `src/` RVDK engine layouts."""
    forge_text = FORGE_SH.read_text(encoding="utf-8")
    fn_block = ""
    fn_names = (
        "_brak_resolve_rvdk_cmd",
        "_brak_resolve_rvdk_engine_dir",
        "_brak_has_rvdk_script",
    )
    for fn_name in fn_names:
        start = forge_text.index(f"{fn_name}() {{")
        end = forge_text.index("\n}\n", start) + 3
        fn_block += forge_text[start:end] + "\n"

    src_engine = tmp_path / "rvdk-src-layout"
    hailo_mod = src_engine / "src" / "mods" / "hailo"
    hailo_mod.mkdir(parents=True)
    (hailo_mod / "forge.sh").write_text("#!/usr/bin/env bash\n", encoding="utf-8")
    bootstrap = src_engine / "bootstrap.sh"
    bootstrap.write_text("#!/usr/bin/env bash\n", encoding="utf-8")
    bootstrap.chmod(0o755)

    res = _run_bash(
        fn_block
        + f"RVDK_BIN={shlex.quote(str(bootstrap))}\n"
        + 'if _brak_has_rvdk_script "mods/hailo/forge.sh"; '
        + "then echo FOUND; else echo MISSING; fi\n"
        + 'if _brak_has_rvdk_script "mods/nonexistent/forge.sh"; '
        + "then echo BAD; else echo OK_MISS; fi\n"
    )
    assert res.returncode == 0, res.stderr
    assert res.stdout.splitlines() == ["FOUND", "OK_MISS"]


def test_pure_service_editions_cli_help_and_defaults() -> None:
    """`slonik18`/`slonik19` (pure PgSQL) and `ganesha` surface in help & service defaults."""
    for args in (["--help"], ["deeptune", "--help"]):
        res = subprocess.run(
            ["bash", str(FORGE_SH), *args],
            capture_output=True,
            text=True,
            check=False,
        )
        assert res.returncode == 0, res.stderr
        assert "slonik18" in res.stdout
        assert "slonik19" in res.stdout
        assert "ganesha" in res.stdout

    for slug in ("slonik18", "slonik19"):
        spec = EDITION_SPECS[slug]
        assert spec.enable_postgres is True
        assert spec.enable_mqtt_broker is False
        assert spec.enable_nfs_server is False

    ganesha = EDITION_SPECS["ganesha"]
    assert ganesha.enable_postgres is False
    assert ganesha.enable_mqtt_broker is False
    assert ganesha.enable_nfs_server is True
    assert ganesha.nfs_backend == "ganesha"


def test_rvdk_rejects_brakerrak_edition_tunes() -> None:
    """Upstream RVDK rejects BrakerRak edition slugs (blackvault, bidrive, slonik, ganesha)."""
    os_dt = RVDK_REPO / "src" / "os" / "deeptune.sh"
    titan_dt = RVDK_REPO / "src" / "boards" / "milkv" / "titan" / "deeptune.sh"
    if not os_dt.is_file() or not titan_dt.is_file():
        pytest.skip("Sibling riscv-data-kit checkout not present")

    for script in (os_dt, titan_dt):
        for bad_tune in ("blackvault", "bidrive", "slonik", "ganesha", "blackhole", "hailo10h"):
            res = subprocess.run(
                ["bash", str(script), "--tune", bad_tune],
                capture_output=True,
                text=True,
                check=False,
            )
            assert res.returncode != 0, f"{script.name} unexpectedly accepted --tune {bad_tune}"
            assert "Invalid --tune" in res.stderr


def test_slonik19_deeptune_scripts_pg19_invariants(tmp_path: Path) -> None:
    """Validate PG 19.0 GUCs, udev ordering, APST guard, and pre-forge checks for Slonik19."""
    p550_src = (DEEPTUNE_STORE / "brakerbox-p550-slonik19.sh").read_text(encoding="utf-8")
    rv2_src = (DEEPTUNE_STORE / "brakerbox-rv2-slonik19.sh").read_text(encoding="utf-8")
    vf2_src = (DEEPTUNE_STORE / "brakerbox-vf2-slonik19.sh").read_text(encoding="utf-8")

    for name, src in (
        ("p550", p550_src),
        ("rv2", rv2_src),
        ("vf2", vf2_src),
    ):
        assert "/etc/postgresql/19/main" in src, f"{name} missing PG 19 config dir"
        assert "postgresql@19-main" in src, f"{name} missing postgresql@19-main unit"
        assert "\nio_workers =" not in src, f"{name} contains removed PG 18 io_workers GUC"
        assert "io_min_workers = 2" in src, f"{name} missing PG 19 io_min_workers"
        assert "autovacuum_max_parallel_workers = 2" in src, (
            f"{name} missing PG 19 parallel autovacuum"
        )
        assert "wal_compression = lz4" in src, f"{name} missing lz4 WAL compression"
        assert "-f 0x0c -v 0 -l 256 -d /dev/zero </dev/null" in src, (
            f"{name} missing APST stdin guard"
        )
        assert "blacklist btrfs" in src, f"{name} missing btrfs blacklist"

    assert "install btrfs /bin/false" in p550_src
    assert 'PG_SHARED_BUFFERS="8GB"' in p550_src
    assert "io_max_workers = 8" in p550_src
    assert "io_max_concurrency = 256" in p550_src
    assert "effective_io_concurrency = 32" in p550_src
    assert "io_combine_limit = 256kB" in p550_src
    assert 'PG_VAC_BUF_LIMIT="64MB"' in p550_src

    assert "install hailo_pci /bin/false" in rv2_src
    assert "io_max_workers = 4" in rv2_src
    assert "io_combine_limit = 1MB" in rv2_src
    assert "effective_io_concurrency = 64" in rv2_src

    assert "install btrfs /bin/false" in vf2_src

    assert 'PG_SHARED_BUFFERS="4GB"' in vf2_src
    assert 'PG_HUGEPAGES="2192"' in vf2_src
    assert "io_max_workers = 4" in vf2_src
    assert "effective_io_concurrency = 16" in vf2_src
    assert "io_combine_limit = 256kB" in vf2_src
    assert "enable_eager_aggregate = on" in vf2_src
    assert "racecar-trimmed.stamp" in vf2_src

    dt_dir = tmp_path / "dt"
    dt_dir.mkdir()
    (dt_dir / "model").write_text("Unknown Generic Board\n", encoding="utf-8")
    empty_dev = tmp_path / "dev"
    empty_dev.mkdir()
    for script_name in (
        "brakerbox-p550-slonik19.sh",
        "brakerbox-rv2-slonik19.sh",
        "brakerbox-vf2-slonik19.sh",
    ):
        chk = subprocess.run(
            ["bash", str(DEEPTUNE_STORE / script_name), "check", "--pre-forge"],
            capture_output=True,
            text=True,
            check=False,
            env={
                "PATH": "/usr/bin:/bin:/usr/local/bin",
                "BRAKERRAK_DT_ROOT": str(dt_dir),
                "BRAKERRAK_DEV_ROOT": str(empty_dev),
            },
        )
        assert chk.returncode != 0, f"{script_name} should reject unknown board"
        assert "board mismatch" in chk.stderr.lower()
