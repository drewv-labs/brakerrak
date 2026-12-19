"""Tests for BrakerRak appliance image manifests, flash wrapper, sysprep, and hygiene audit."""

from __future__ import annotations

import hashlib
import json
import os
import stat
import subprocess
from pathlib import Path

import pytest

REPO_ROOT = Path(__file__).resolve().parent.parent
FORGE_SH = REPO_ROOT / "forge.sh"
FLASH_SH = REPO_ROOT / "src" / "scripts" / "flash.sh"
BUILD_IMAGE_SH = REPO_ROOT / "src" / "tools" / "build-image.sh"
INIT_PAYLOAD_SH = REPO_ROOT / "src" / "images" / "common" / "brakerbox-init-payload.sh"
TITAN_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "titan-dualdrive" / "media.json"


def _make_fake_rvdk(tmp_path: Path) -> tuple[Path, Path]:
    """Create a stub RVDK binary that records invoked env vars and CLI args to JSON."""
    log_file = tmp_path / "rvdk_invocation.json"
    fake_rvdk = tmp_path / "fake-rvdk"
    fake_rvdk.write_text(
        f"""#!/usr/bin/env python3
import json, os, sys
payload = {{
    "argv": sys.argv[1:],
    "RVDK_BOARDS_DIR": os.environ.get("RVDK_BOARDS_DIR", ""),
    "RVDK_MIRROR_URL": os.environ.get("RVDK_MIRROR_URL", ""),
    "RVDK_CACHE_DIR": os.environ.get("RVDK_CACHE_DIR", ""),
}}
with open({str(log_file)!r}, "w", encoding="utf-8") as fh:
    json.dump(payload, fh)
""",
        encoding="utf-8",
    )
    fake_rvdk.chmod(0o755)
    return fake_rvdk, log_file


def _seed_dirty_rootfs(root: Path) -> None:
    """Create a synthetic dirty rootfs simulating a live personal dev host."""
    for rel in (
        "etc/ssh/sshd_config.d",
        "etc/cloud/cloud.cfg.d",
        "etc/lvm/archive",
        "etc/lvm/backup",
        "etc/sudoers.d",
        "etc/brakerrak",
        "etc/postgresql/18/main/conf.d",
        "etc/sysctl.d",
        "etc/ganesha",
        "etc/pigeoncoop",
        "etc/systemd/system/multi-user.target.wants",
        "etc/skel",
        "home/operator/.ssh",
        "home/operator/.brakerrak",
        "root/.ssh",
        "root/.config/pigeons",
        "var/lib/dbus",
        "var/lib/brakerrak",
        "var/lib/rvdk/pgdg-riscv64/debs",
        "var/log/journal",
        "var/cache/apt/archives",
        "tmp",
        "var/tmp",
    ):
        (root / rel).mkdir(parents=True, exist_ok=True)

    (root / "etc/skel/.bashrc").write_text("# skeleton bashrc\n", encoding="utf-8")
    (root / "etc/passwd").write_text(
        "root:x:0:0:root:/root:/bin/bash\n"
        "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n"
        "operator:x:1000:1000:Lab Operator:/home/operator:/bin/bash\n",
        encoding="utf-8",
    )
    (root / "etc/shadow").write_text(
        "root:*:19000:0:99999:7:::\n"
        "nobody:*:19000:0:99999:7:::\n"
        "operator:$6$oldhash$abcdef:19000:0:99999:7:::\n",
        encoding="utf-8",
    )
    (root / "etc/group").write_text(
        "root:x:0:\n"
        "adm:x:4:operator\n"
        "sudo:x:27:operator\n"
        "operator:x:1000:\n",
        encoding="utf-8",
    )
    (root / "etc/gshadow").write_text(
        "root:*::\n"
        "adm:*::operator\n"
        "sudo:*::operator\n"
        "operator:!::\n",
        encoding="utf-8",
    )
    (root / "etc/sudoers.d/010_operator-nopasswd").write_text(
        "operator ALL=(ALL) NOPASSWD:ALL\n", encoding="utf-8"
    )
    (root / "etc/hostname").write_text("devbox-sample\n", encoding="utf-8")
    (root / "etc/hosts").write_text(
        "127.0.0.1\tlocalhost\n127.0.1.1\tdevbox-sample\n", encoding="utf-8"
    )
    (root / "etc/machine-id").write_text("0123456789abcdef0123456789abcdef\n", encoding="utf-8")
    (root / "var/lib/dbus/machine-id").write_text("0123456789abcdef\n", encoding="utf-8")
    (root / "etc/ssh/ssh_host_ed25519_key").write_text("PRIVATE KEY\n", encoding="utf-8")
    (root / "etc/ssh/sshd_config.d/00-rvdk-flash-keyonly.conf").write_text(
        "PasswordAuthentication no\n", encoding="utf-8"
    )
    (root / "etc/cloud/cloud.cfg.d/99-rvdk-ssh.cfg").write_text(
        'ssh_authorized_keys:\n  - "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest operator@lab"\n',
        encoding="utf-8",
    )
    (root / "etc/passwd-").write_text(
        "operator:x:1000:1000::/home/operator:/bin/bash\n", encoding="utf-8"
    )
    (root / "etc/group-").write_text("sudo:x:27:operator\n", encoding="utf-8")
    (root / "etc/subuid").write_text("operator:100000:65536\n", encoding="utf-8")
    (root / "etc/subgid").write_text("operator:100000:65536\n", encoding="utf-8")
    (root / "etc/lvm/archive/vg_braker_00000.vg").write_text(
        'creation_host = "devbox-sample"\n', encoding="utf-8"
    )
    (root / "etc/lvm/backup/vg_braker").write_text(
        'creation_host = "devbox-sample"\n', encoding="utf-8"
    )
    (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf").write_text(
        "# BrakerBox-Titan:BlackDrive\nshared_buffers = 8GB\n", encoding="utf-8"
    )
    (root / "etc/sysctl.d/96-brakerbox-titan-blackdrive.conf").write_text(
        "# BrakerBox-Titan:BlackDrive\nvm.dirty_bytes = 268435456\n", encoding="utf-8"
    )
    (root / "home/operator/.ssh/authorized_keys").write_text(
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITest operator@lab\n", encoding="utf-8"
    )
    (root / "home/operator/.brakerrak/bench-creds.env").write_text(
        "SECRET=supersecret\n", encoding="utf-8"
    )
    (root / "root/.ssh/authorized_keys").write_text("ssh-ed25519 AAAA root@lab\n", encoding="utf-8")
    (root / "root/.config/pigeons/creds.toml").write_text("password='secret'\n", encoding="utf-8")
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n',
        encoding="utf-8",
    )
    (root / "etc/postgresql/18/main/pg_hba.conf").write_text(
        "local all all peer\n"
        "host all all 127.0.0.1/32 scram-sha-256\n"
        "host all all 10.99.88.0/24 scram-sha-256 # RVDK-MANAGED-CIDR\n",
        encoding="utf-8",
    )
    (root / "etc/ganesha/ganesha.conf").write_text(
        'EXPORT {\n  Path = "/mnt/nfs_vault";\n  CLIENT { Clients = 10.99.88.0/24; }\n}\n',
        encoding="utf-8",
    )
    (root / "etc/pigeoncoop/pigeoncoop.toml").write_text(
        'password = "lab-secret"\n', encoding="utf-8"
    )
    (root / "etc/fstab").write_text(
        "UUID=1111-2222 / ext4 defaults 0 1\n"
        "LABEL=PGDATA_NVME /mnt/nvme_pgdata xfs noatime,nofail 0 0\n"
        "LABEL=NFS_VAULT /mnt/nfs_vault btrfs compress=zstd:1,nofail 0 0\n",
        encoding="utf-8",
    )
    (root / "var/lib/rvdk/pgdg-riscv64/debs/postgresql-18_18.7_riscv64.deb").write_bytes(b"deb")
    (root / "var/lib/brakerrak/.firstboot-done").write_text("stale\n", encoding="utf-8")
    wants = root / "etc/systemd/system/multi-user.target.wants"
    for svc in ("postgresql@18-main.service", "nfs-ganesha.service", "pigeoncoop.service"):
        (wants / svc).symlink_to(f"/lib/systemd/system/{svc}")


def test_titan_dualdrive_media_manifest_schema() -> None:
    """Validate Titan DualDrive manifest schema matches RVDK flasher expectations."""
    data = json.loads(TITAN_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/titan-dualdrive"
    assert data["tag"] == "titan-dualdrive"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"nvme", "usb"}

    for medium in ("nvme", "usb"):
        spec = data["media"][medium]
        assert spec["mode"] == "raw"
        assert spec["require_512b_sector"] is True
        assert spec["gpt_fixup"] is True
        assert spec["image"] == "brakerbox-titan-dualdrive-ubuntu-24.04-riscv64.img.zst"
        notes = "\n".join(spec["post_flash_notes"])
        assert "braker" in notes
        assert "raktime!" in notes
        assert "init-payload" in notes


def test_flash_list_detects_local_staged_image(tmp_path: Path) -> None:
    """`brakerrak flash list` reports unreleased vs staged-local status dynamically."""
    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)
    env["BRAKERRAK_STAGING_DIR"] = str(tmp_path)

    proc_unreleased = subprocess.run(
        ["bash", str(FORGE_SH), "flash", "list"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "brakerbox/titan-dualdrive" in proc_unreleased.stdout
    assert "unreleased" in proc_unreleased.stdout

    staged = tmp_path / "brakerbox-titan-dualdrive-ubuntu-24.04-riscv64.img.zst"
    staged.write_bytes(b"fake-zstd-payload")

    proc_staged = subprocess.run(
        ["bash", str(FORGE_SH), "flash", "list"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "staged-local" in proc_staged.stdout


@pytest.mark.parametrize(
    "alias",
    [
        "titan-dualdrive",
        "brakerbox-titan-dualdrive",
        "titan:dualdrive",
        "brakerbox/titan-dualdrive",
    ],
)
def test_flash_wrapper_delegates_to_rvdk_with_staging_sha256(
    tmp_path: Path, alias: str
) -> None:
    """`brakerrak flash` wraps RVDK with isolated catalog/cache and resolves --from-staging."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "brakerbox-titan-dualdrive-ubuntu-24.04-riscv64.img.zst"
    payload = b"brakerbox-titan-dualdrive-test-image"
    img_path.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (staging_dir / f"{img_path.name}.sha256").write_text(
        f"{digest}  {img_path.name}\n", encoding="utf-8"
    )

    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)
    env["RVDK_BIN"] = str(fake_rvdk)
    env["BRAKERRAK_CACHE_DIR"] = str(tmp_path / "cache")

    proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "flash",
            alias,
            "nvme",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--ssh-key",
            "auto",
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout

    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["RVDK_BOARDS_DIR"] == str(REPO_ROOT / "src" / "images")
    assert "drewv-labs/brakerrak/releases/download/images-v1" in recorded["RVDK_MIRROR_URL"]
    assert recorded["RVDK_CACHE_DIR"] == str(tmp_path / "cache")
    assert recorded["argv"] == [
        "flash",
        "brakerbox/titan-dualdrive",
        "nvme",
        "/dev/disk9",
        "--ssh-key",
        "auto",
        "--dry-run",
        "--image",
        str(img_path),
        "--sha256",
        digest,
    ]


def test_flash_wrapper_rejects_conflicting_staging_and_image_flags(tmp_path: Path) -> None:
    """Combining --from-staging and --image must fail fast."""
    fake_rvdk, _ = _make_fake_rvdk(tmp_path)
    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)
    env["RVDK_BIN"] = str(fake_rvdk)

    proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "flash",
            "titan-dualdrive",
            "nvme",
            "/dev/disk9",
            "--from-staging",
            "--image",
            "/tmp/other.img.zst",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode != 0
    assert "Cannot combine --from-staging with --image" in proc.stderr


def test_build_image_sysprep_and_fail_closed_hygiene_audit(tmp_path: Path) -> None:
    """`build-image.sh` scrubs dirty rootfs to braker (passworded sudo) and fails on drift."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)

    # 1. Dirty rootfs must fail audit
    dirty_audit = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--audit-only",
            str(root),
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    assert dirty_audit.returncode != 0
    assert "AUDIT:FAILED" in dirty_audit.stderr

    # 2. Sysprep + audit must succeed cleanly
    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout

    # Verify UID 1000 braker + passworded sudo + scrubbed state + preserved RVDK PGDG cache
    passwd_txt = (root / "etc/passwd").read_text(encoding="utf-8")
    assert "braker:x:1000:1000:" in passwd_txt
    assert "operator" not in passwd_txt
    assert not (root / "home/operator").exists()
    assert (root / "home/braker/.bashrc").is_file()
    assert not (root / "etc/sudoers.d/010_operator-nopasswd").exists()

    group_txt = (root / "etc/group").read_text(encoding="utf-8")
    assert "sudo:x:27:braker" in group_txt

    shadow_txt = (root / "etc/shadow").read_text(encoding="utf-8")
    assert "braker:$6$" in shadow_txt

    assert (root / "etc/machine-id").stat().st_size == 0
    assert not (root / "var/lib/dbus/machine-id").exists()
    assert not list((root / "etc/ssh").glob("ssh_host_*"))
    assert not (root / "etc/ssh/sshd_config.d/00-rvdk-flash-keyonly.conf").exists()
    assert not (root / "etc/cloud/cloud.cfg.d/99-rvdk-ssh.cfg").exists()
    assert (root / "etc/cloud/cloud-init.disabled").is_file()
    assert not (root / "etc/passwd-").exists()
    assert not (root / "etc/group-").exists()
    assert (root / "etc/subuid").read_text(encoding="utf-8").strip() == "braker:100000:65536"
    assert (root / "etc/subgid").read_text(encoding="utf-8").strip() == "braker:100000:65536"
    assert not list((root / "etc/lvm/archive").iterdir())
    assert not list((root / "etc/lvm/backup").iterdir())
    pg_conf_d = root / "etc/postgresql/18/main/conf.d"
    assert (pg_conf_d / "99-z-brakerbox-titan-dualdrive.conf").is_file()
    assert not (pg_conf_d / "99-z-brakerbox-titan-blackdrive.conf").exists()
    assert (root / "etc/sysctl.d/96-brakerbox-titan-dualdrive.conf").is_file()
    assert not (root / "etc/sysctl.d/96-brakerbox-titan-blackdrive.conf").exists()
    assert not (root / "etc/pigeoncoop/pigeoncoop.toml").exists()
    tmpl_txt = (root / "etc/pigeoncoop/pigeoncoop.toml.tmpl").read_text(encoding="utf-8")
    assert "batch_size     = 4000" in tmpl_txt
    assert "queue_size     = 131072" in tmpl_txt
    assert (root / "var/lib/rvdk/pgdg-riscv64/debs/postgresql-18_18.7_riscv64.deb").is_file()
    assert not (root / "var/lib/brakerrak/.firstboot-done").exists()

    fb_script = root / "usr/local/sbin/brakerbox-firstboot.sh"
    assert fb_script.is_file()
    assert bool(fb_script.stat().st_mode & stat.S_IXUSR)

    # 3. Re-introducing a NOPASSWD rule must fail audit closed
    (root / "etc/sudoers.d/010_braker-nopasswd").write_text(
        "braker ALL=(ALL) NOPASSWD:ALL\n", encoding="utf-8"
    )
    tampered_audit = subprocess.run(
        ["bash", str(BUILD_IMAGE_SH), "--audit-only", str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert tampered_audit.returncode != 0
    assert "NOPASSWD" in tampered_audit.stderr


def test_init_payload_help_runs_unprivileged() -> None:
    """`brakerrak init-payload --help` works without sudo escalation."""
    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)

    proc = subprocess.run(
        ["bash", str(FORGE_SH), "init-payload", "--help"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "sudo brakerrak init-payload" in proc.stdout
    assert "--nvme-dev" in proc.stdout


def test_build_image_subcommand_dispatches_unprivileged(tmp_path: Path) -> None:
    """`brakerrak build-image` dispatches --help, --sysprep-dir, and --audit-only without sudo."""
    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)

    help_proc = subprocess.run(
        ["bash", str(FORGE_SH), "build-image", "--help"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "sudo brakerrak build-image --source-dev" in help_proc.stdout
    assert "--audit-only" in help_proc.stdout

    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    sysprep_proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "build-image",
            "--sysprep-dir",
            str(root),
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep_proc.stdout

    audit_proc = subprocess.run(
        ["bash", str(FORGE_SH), "build-image", "--audit-only", str(root)],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in audit_proc.stdout
