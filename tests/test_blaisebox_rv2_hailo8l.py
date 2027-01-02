"""Regression tests for BlaiseBox-RV2:Hailo8L Edition DeepTune & flash wiring."""

from __future__ import annotations

import shlex
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
LIB_COMMON_SH = REPO_ROOT / "src" / "scripts" / "lib-common.sh"
FLASH_SH = REPO_ROOT / "src" / "scripts" / "flash.sh"
RV2_HAILO8L_SH = REPO_ROOT / "src" / "deeptune" / "blaisebox-rv2-hailo8l.sh"


def _run_bash(cmd: str) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["bash", "-euo", "pipefail", "-c", cmd],
        capture_output=True,
        text=True,
        check=False,
    )


def test_rv2_hailo8l_resolution_and_validation() -> None:
    eng = shlex.quote(str(REPO_ROOT))
    res = _run_bash(
        f"source {shlex.quote(str(LIB_COMMON_SH))}\n"
        "brak_validate_role_edition blaisebox hailo8l spacemit-k1\n"
        f'printf "1:%s\\n" "$(brak_resolve_edition_script {eng} blaisebox orangepi/rv2 hailo8l)"\n'
        f'printf "2:%s\\n" "$(brak_resolve_edition_script {eng} blaisebox spacemit-k1 hailo-8l)"\n'
        f'printf "3:%s\\n" "$(brak_resolve_edition_script {eng} devbox rv2 hailo8l)"\n'
    )
    assert res.returncode == 0, res.stderr
    out = dict(line.split(":", 1) for line in res.stdout.splitlines() if ":" in line)
    for key in ("1", "2", "3"):
        assert out[key].endswith("/src/deeptune/blaisebox-rv2-hailo8l.sh")


def test_rv2_hailo8l_cli_help_and_rollback_dry_run() -> None:
    help_res = subprocess.run(
        ["bash", str(RV2_HAILO8L_SH), "--help"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert help_res.returncode == 0, help_res.stderr
    assert "--dry-run" in help_res.stdout
    assert "verify" in help_res.stdout
    assert "rollback" in help_res.stdout

    rb_res = subprocess.run(
        ["bash", str(RV2_HAILO8L_SH), "rollback", "--dry-run"],
        capture_output=True,
        text=True,
        check=False,
    )
    assert rb_res.returncode == 0, rb_res.stderr
    assert "[DRY-RUN]" in rb_res.stdout


def test_rv2_hailo8l_silicon_and_architecture_discrimination(tmp_path: Path) -> None:
    dt_dir = tmp_path / "dt"
    dt_dir.mkdir()
    (dt_dir / "model").write_text("ky x1 orangepi-rv2 board\x00", encoding="utf-8")

    pci_dir = tmp_path / "sys" / "bus" / "pci" / "devices" / "0002:01:00.0"
    pci_dir.mkdir(parents=True)
    (pci_dir / "vendor").write_text("0x1e60\n", encoding="utf-8")
    (pci_dir / "device").write_text("0x45c4\n", encoding="utf-8")

    base_env = {
        "PATH": "/usr/bin:/bin:/usr/local/bin",
        "BRAKERRAK_DT_ROOT": str(dt_dir),
        "BRAKERRAK_SYSFS_ROOT": str(tmp_path / "sys"),
    }

    # Hailo-10H (1e60:45c4) must be rejected with --tune hailo10h hint
    chk_h10 = subprocess.run(
        ["bash", str(RV2_HAILO8L_SH), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env=base_env,
    )
    assert chk_h10.returncode != 0
    assert "hailo10h" in chk_h10.stderr.lower()

    # Full Hailo-8 (1e60:2864 with Device Architecture: HAILO8) must be rejected
    (pci_dir / "device").write_text("0x2864\n", encoding="utf-8")
    chk_full8 = subprocess.run(
        ["bash", str(RV2_HAILO8L_SH), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={**base_env, "BRAKERRAK_HAILO_ARCH": "HAILO8"},
    )
    assert chk_full8.returncode != 0
    assert "hailo8" in chk_full8.stderr.lower()

    # Wrong board DT must be rejected
    (dt_dir / "model").write_text("StarFive VisionFive 2 v1.3B\x00", encoding="utf-8")
    chk_board = subprocess.run(
        ["bash", str(RV2_HAILO8L_SH), "check", "--pre-forge"],
        capture_output=True,
        text=True,
        check=False,
        env={**base_env, "BRAKERRAK_HAILO_ARCH": "HAILO8L"},
    )
    assert chk_board.returncode != 0
    assert "board mismatch" in chk_board.stderr.lower()


def test_rv2_hailo8l_linux612_read_ahead_ordering_and_hygiene() -> None:
    text = RV2_HAILO8L_SH.read_text(encoding="utf-8")
    udev_line = next(line for line in text.splitlines() if 'ATTR{queue/add_random}="0"' in line)
    assert udev_line.index('ATTR{queue/add_random}="0"') < udev_line.index(
        'ATTR{queue/read_ahead_kb}="512"'
    )
    forbidden = (
        ".".join(("10", "0", "10", "")),
        "".join(("fraker", "box")),
        "".join(("blak", "box")),
        "-".join(("devbox", "rv2")),
    )
    low = text.lower()
    for token in forbidden:
        assert token not in low, f"found forbidden lab literal in tuner script"


def test_flash_alias_resolves_rv2_hailo8l() -> None:
    text = FLASH_SH.read_text(encoding="utf-8")
    assert "rv2-hailo8l|blaisebox-rv2-hailo8l" in text
    assert "printf 'blaisebox/rv2-hailo8l\\n'" in text
