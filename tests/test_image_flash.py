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
TITAN_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "titan-bidrive" / "media.json"
TITAN_BLACKDRIVE_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "titan-blackdrive" / "media.json"
)
P550_BLACKDRIVE_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-blackdrive" / "media.json"
)
P550_INFERBASE_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-inferbase" / "media.json"
)
P550_BLACKVAULT_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-blackvault" / "media.json"
)
P550_SLONIK18_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-slonik18" / "media.json"
)
P550_SLONIK19_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-slonik19" / "media.json"
)
P550_GANESHA_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "brakerbox" / "p550-ganesha" / "media.json"
)
P550_ESWIN20T_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "blaisebox" / "p550-eswin20t" / "media.json"
)
JUPITER2_A100_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "blaisebox" / "jupiter2-a100" / "media.json"
)
VF2_HAILO8_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "blaisebox" / "vf2-hailo8" / "media.json"
)
VF2_HAILO8L_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "blaisebox" / "vf2-hailo8l" / "media.json"
)
RV2_HAILO8_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "blaisebox" / "rv2-hailo8" / "media.json"
)
TITAN_BLACKHOLE_MEDIA_JSON = (
    REPO_ROOT / "src" / "images" / "babbagebox" / "titan-blackhole" / "media.json"
)
RV2_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "rv2-blackdrive" / "media.json"
RV2_SLONIK18_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "rv2-slonik18" / "media.json"
RV2_SLONIK19_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "rv2-slonik19" / "media.json"
RV2_GANESHA_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "rv2-ganesha" / "media.json"
VF2_SLONIK18_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "vf2-slonik18" / "media.json"
VF2_SLONIK19_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "vf2-slonik19" / "media.json"
VF2_GANESHA_MEDIA_JSON = REPO_ROOT / "src" / "images" / "brakerbox" / "vf2-ganesha" / "media.json"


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
        "etc/rvdk",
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
        "127.0.0.1\tlocalhost\n127.0.1.1\tdevbox-sample\n"
        "::1\tlocalhost devbox-sample ip6-localhost\n",
        encoding="utf-8",
    )
    (root / "etc/resolv.conf").write_text(
        "# Generated by NetworkManager\nsearch lablocal\n"
        "nameserver 10.99.88.1\nnameserver fdb1:1234:5678::1\n",
        encoding="utf-8",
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
    (root / "etc/pigeoncoop/.bench_secrets").write_text(
        "COOP_EDGE_PW=secret\n", encoding="utf-8"
    )
    (root / "etc/fstab").write_text(
        "UUID=1111-2222 / ext4 defaults 0 1\n"
        "LABEL=PGDATA_NVME /mnt/nvme_pgdata xfs noatime,nofail 0 0\n"
        "LABEL=NFS_VAULT /mnt/nfs_vault btrfs compress=zstd:1,nofail 0 0\n",
        encoding="utf-8",
    )
    (root / "var/lib/rvdk/pgdg-riscv64/debs/postgresql-18_18.7_riscv64.deb").write_bytes(b"deb")
    (root / "var/lib/brakerrak/.firstboot-done").write_text("stale\n", encoding="utf-8")
    (root / "etc/rvdk/mirrors.env").write_text(
        'RVDK_MIRRORS_PROBED="1"\nRVDK_MIRROR_DEBIAN="mirrors.edge.kernel.org/debian"\n',
        encoding="utf-8",
    )
    wants = root / "etc/systemd/system/multi-user.target.wants"
    for svc in ("postgresql@18-main.service", "nfs-ganesha.service", "pigeoncoop.service"):
        (wants / svc).symlink_to(f"/lib/systemd/system/{svc}")


def test_titan_bidrive_media_manifest_schema() -> None:
    """Validate Titan BiDrive manifest schema matches RVDK flasher expectations."""
    data = json.loads(TITAN_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/titan-bidrive"
    assert data["tag"] == "titan-bidrive"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"nvme", "usb"}

    for medium in ("nvme", "usb"):
        spec = data["media"][medium]
        assert spec["mode"] == "raw"
        assert spec["require_512b_sector"] is True
        assert spec["gpt_fixup"] is True
        assert spec["image"] == "drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img.zst"
        notes = "\n".join(spec["post_flash_notes"])
        assert "braker" in notes
        assert "raktime!" in notes
        assert "init-payload" in notes


def test_vf2_hailo8_media_manifest_schema_and_flash_alias(tmp_path: Path) -> None:
    """Validate BlaiseBox-VF2:Hailo8 manifest schema and `brakerrak flash` alias resolution."""
    data = json.loads(VF2_HAILO8_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "blaisebox/vf2-hailo8"
    assert data["tag"] == "vf2-hailo8"
    assert data["role"] == "blaisebox"
    assert data["variant"] == "hailo8"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is True
    assert spec["image"] == "drewvlabs-blaisebox-vf2-hailo8-debian-13-riscv64.img.zst"
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "hailortcli" in notes

    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / spec["image"]
    payload = b"blaisebox-vf2-hailo8-test-image"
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
            "vf2-hailo8",
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "blaisebox/vf2-hailo8", "sd", "/dev/disk9"]


def test_vf2_hailo8l_media_manifest_schema_and_flash_alias(tmp_path: Path) -> None:
    """Validate BlaiseBox-VF2:Hailo8L manifest schema and `brakerrak flash` alias resolution."""
    data = json.loads(VF2_HAILO8L_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "blaisebox/vf2-hailo8l"
    assert data["tag"] == "vf2-hailo8l"
    assert data["role"] == "blaisebox"
    assert data["variant"] == "hailo8l"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is True
    assert spec["image"] == "drewvlabs-blaisebox-vf2-hailo8l-debian-13-riscv64.img.zst"
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "hailortcli" in notes
    assert "hailo8l" in notes

    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / spec["image"]
    payload = b"blaisebox-vf2-hailo8l-test-image"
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
            "vf2-hailo8l",
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "blaisebox/vf2-hailo8l", "sd", "/dev/disk9"]


def test_rv2_hailo8_media_manifest_schema_and_flash_alias(tmp_path: Path) -> None:
    """Validate BlaiseBox-RV2:Hailo8 manifest schema and `brakerrak flash` alias resolution."""
    data = json.loads(RV2_HAILO8_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "blaisebox/rv2-hailo8"
    assert data["tag"] == "rv2-hailo8"
    assert data["role"] == "blaisebox"
    assert data["variant"] == "hailo8"
    assert data["soc"] == "spacemit/k1"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is False
    assert spec["require_512b_sector"] is False
    assert spec["root_label"] == "rvdk_sd_root"
    assert spec["image"] == "drewvlabs-blaisebox-rv2-hailo8-debian-13-riscv64.img.zst"
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "hailortcli" in notes

    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / spec["image"]
    payload = b"blaisebox-rv2-hailo8-test-image"
    img_path.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (staging_dir / f"{img_path.name}.sha256").write_text(
        f"{digest}  {img_path.name}\n", encoding="utf-8"
    )

    env = {
        "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "RVDK_BIN": str(fake_rvdk),
        "BRAKERRAK_ENGINE_DIR": str(REPO_ROOT),
    }
    proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "flash",
            "rv2-hailo8",
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "blaisebox/rv2-hailo8", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_titan_blackhole_media_manifest_schema_and_flash_alias(tmp_path: Path) -> None:
    """Validate BabbageBox-Titan:Blackhole manifest schema and `brakerrak flash` alias."""
    data = json.loads(TITAN_BLACKHOLE_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "babbagebox/titan-blackhole"
    assert data["tag"] == "titan-blackhole"
    assert data["role"] == "babbagebox"
    assert data["variant"] == "blackhole"
    assert data["soc"] == "ultrarisc/dp1000"
    assert data["default_os"] == "ubuntu-24.04"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"nvme", "usb"}

    for medium in ("nvme", "usb"):
        spec = data["media"][medium]
        assert spec["mode"] == "raw"
        assert spec["require_512b_sector"] is True
        assert spec["gpt_fixup"] is True
        assert spec["image"] == "drewvlabs-babbagebox-titan-blackhole-ubuntu-24.04-riscv64.img.zst"
        notes = "\n".join(spec["post_flash_notes"])
        assert "braker" in notes
        assert "raktime!" in notes
        assert "tt-smi" in notes

    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / data["media"]["nvme"]["image"]
    payload = b"babbagebox-titan-blackhole-test-image"
    img_path.write_bytes(payload)
    digest = hashlib.sha256(payload).hexdigest()
    (staging_dir / f"{img_path.name}.sha256").write_text(
        f"{digest}  {img_path.name}\n", encoding="utf-8"
    )

    env = {
        "PATH": "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",
        "RVDK_BIN": str(fake_rvdk),
        "BRAKERRAK_ENGINE_DIR": str(REPO_ROOT),
    }
    proc = subprocess.run(
        [
            "bash",
            str(FORGE_SH),
            "flash",
            "titan-blackhole",
            "nvme",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "babbagebox/titan-blackhole", "nvme", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_rv2_blackdrive_media_manifest_schema() -> None:
    """Validate RV2:BlackDrive manifest schema matches DOS/MBR microSD RVDK flasher contract."""
    data = json.loads(RV2_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/rv2-blackdrive"
    assert data["tag"] == "rv2-blackdrive"
    assert data["default_os"] == "debian-13"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is False
    assert spec["require_512b_sector"] is False
    assert spec["root_label"] == "rvdk_sd_root"
    assert spec["image"] == "drewvlabs-brakerbox-rv2-blackdrive-debian-13-riscv64.img.zst"
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes


def test_flash_list_detects_local_staged_image(tmp_path: Path) -> None:
    """`brakerrak flash list` reports pinned, unreleased, and staged-local states."""
    env = os.environ.copy()
    env["BRAKERRAK_ENGINE_DIR"] = str(REPO_ROOT)
    env["BRAKERRAK_STAGING_DIR"] = str(tmp_path)

    proc_pinned = subprocess.run(
        ["bash", str(FORGE_SH), "flash", "list"],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "brakerbox/titan-bidrive" in proc_pinned.stdout
    assert "babbagebox/titan-blackhole" in proc_pinned.stdout
    assert "pinned" in proc_pinned.stdout

    # Verify unreleased -> staged-local transition using an isolated unpinned manifest copy
    unpinned_images = tmp_path / "images"
    dst_dir = unpinned_images / "brakerbox" / "titan-bidrive"
    dst_dir.mkdir(parents=True)
    doc = json.loads(TITAN_MEDIA_JSON.read_text(encoding="utf-8"))
    for spec in doc["media"].values():
        spec["sha256"] = ""
    (dst_dir / "media.json").write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8")

    env_unpinned = env.copy()
    env_unpinned["BRAKERRAK_IMAGES_DIR"] = str(unpinned_images)
    proc_unreleased = subprocess.run(
        ["bash", str(FORGE_SH), "flash", "list"],
        env=env_unpinned,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "brakerbox/titan-bidrive" in proc_unreleased.stdout
    assert "unreleased" in proc_unreleased.stdout

    staged = tmp_path / "drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img.zst"
    staged.write_bytes(b"fake-zstd-payload")

    proc_staged = subprocess.run(
        ["bash", str(FORGE_SH), "flash", "list"],
        env=env_unpinned,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "staged-local" in proc_staged.stdout


@pytest.mark.parametrize(
    "alias",
    [
        "titan-bidrive",
        "brakerbox-titan-bidrive",
        "titan:bidrive",
        "brakerbox/titan-bidrive",
    ],
)
def test_flash_wrapper_delegates_to_rvdk_with_staging_sha256(
    tmp_path: Path, alias: str
) -> None:
    """`brakerrak flash` wraps RVDK with isolated catalog/cache and resolves --from-staging."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-titan-bidrive-ubuntu-24.04-riscv64.img.zst"
    payload = b"brakerbox-titan-bidrive-test-image"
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
    assert "drewv-labs/brakerrak/releases/download/brakerrak-v1" in recorded["RVDK_MIRROR_URL"]
    assert recorded["RVDK_CACHE_DIR"] == str(tmp_path / "cache")
    assert recorded["argv"] == [
        "flash",
        "brakerbox/titan-bidrive",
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
            "titan-bidrive",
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
    assert (pg_conf_d / "99-z-brakerbox-titan-bidrive.conf").is_file()
    assert not (pg_conf_d / "99-z-brakerbox-titan-blackdrive.conf").exists()
    assert (root / "etc/sysctl.d/96-brakerbox-titan-bidrive.conf").is_file()
    assert not (root / "etc/sysctl.d/96-brakerbox-titan-blackdrive.conf").exists()
    assert not (root / "etc/pigeoncoop/pigeoncoop.toml").exists()
    assert not (root / "etc/pigeoncoop/.bench_secrets").exists()
    assert "devbox-sample" not in (root / "etc/hosts").read_text(encoding="utf-8")
    assert "10.99.88.1" not in (root / "etc/resolv.conf").read_text(encoding="utf-8")
    assert "fdb1:" not in (root / "etc/resolv.conf").read_text(encoding="utf-8")
    tmpl_txt = (root / "etc/pigeoncoop/pigeoncoop.toml.tmpl").read_text(encoding="utf-8")
    assert "batch_size     = 4000" in tmpl_txt
    assert "queue_size     = 131072" in tmpl_txt
    assert (root / "var/lib/rvdk/pgdg-riscv64/debs/postgresql-18_18.7_riscv64.deb").is_file()
    assert not (root / "var/lib/brakerrak/.firstboot-done").exists()
    assert not (root / "etc/rvdk/mirrors.env").exists()

    fb_script = root / "usr/local/sbin/brakerbox-firstboot.sh"
    assert fb_script.is_file()
    assert bool(fb_script.stat().st_mode & stat.S_IXUSR)

    mp_unit = root / "etc/systemd/system/brakerbox-mirror-probe.service"
    assert mp_unit.is_file()
    mp_txt = mp_unit.read_text(encoding="utf-8")
    assert "ConditionPathExists=!/etc/rvdk/mirrors.env" in mp_txt
    assert "After=network-online.target" in mp_txt
    assert "ExecStart=/usr/local/bin/rvdk mirrors probe --first-boot" in mp_txt
    mp_want = (
        root / "etc/systemd/system/multi-user.target.wants/brakerbox-mirror-probe.service"
    )
    assert mp_want.is_symlink()

    # 2b. Re-introducing a build-host /etc/rvdk/mirrors.env must fail audit closed
    (root / "etc/rvdk").mkdir(parents=True, exist_ok=True)
    (root / "etc/rvdk/mirrors.env").write_text('RVDK_MIRRORS_PROBED="1"\n', encoding="utf-8")
    stale_mirror_audit = subprocess.run(
        ["bash", str(BUILD_IMAGE_SH), "--audit-only", str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert stale_mirror_audit.returncode != 0
    assert "/etc/rvdk/mirrors.env" in stale_mirror_audit.stderr
    (root / "etc/rvdk/mirrors.env").unlink()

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


@pytest.mark.parametrize(
    "alias",
    [
        "rv2-blackdrive",
        "brakerbox-rv2-blackdrive",
        "rv2:blackdrive",
        "brakerbox/rv2-blackdrive",
    ],
)
def test_flash_wrapper_resolves_rv2_blackdrive_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves RV2:BlackDrive aliases and DOS/MBR staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-rv2-blackdrive-debian-13-riscv64.img.zst"
    payload = b"brakerbox-rv2-blackdrive-test-image"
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
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/rv2-blackdrive", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_titan_blackdrive_media_manifest_schema() -> None:
    """Validate Titan:BlackDrive single-NVMe manifest schema matches RVDK flasher expectations."""
    data = json.loads(TITAN_BLACKDRIVE_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/titan-blackdrive"
    assert data["tag"] == "titan-blackdrive"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "blackdrive"
    assert data["default_os"] == "ubuntu-24.04"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"nvme", "usb"}

    for medium in ("nvme", "usb"):
        spec = data["media"][medium]
        assert spec["mode"] == "raw"
        assert spec["require_512b_sector"] is True
        assert spec["gpt_fixup"] is True
        assert spec["image"] == "drewvlabs-brakerbox-titan-blackdrive-ubuntu-24.04-riscv64.img.zst"
        notes = "\n".join(spec["post_flash_notes"])
        assert "braker" in notes
        assert "raktime!" in notes
        assert "init-payload" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "titan-blackdrive",
        "brakerbox-titan-blackdrive",
        "titan:blackdrive",
        "brakerbox/titan-blackdrive",
    ],
)
def test_flash_wrapper_resolves_titan_blackdrive_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves Titan:BlackDrive aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-titan-blackdrive-ubuntu-24.04-riscv64.img.zst"
    payload = b"brakerbox-titan-blackdrive-test-image"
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
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/titan-blackdrive", "nvme", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_titan_blackdrive_scrubs_ganesha_and_pgdata(tmp_path: Path) -> None:
    """Titan:BlackDrive sysprep preserves tuning and scrubs ganesha-blackdrive & live PGDATA."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    (root / "etc/ganesha/ganesha-blackdrive.conf").write_text(
        'EXPORT {\n  Path = "/srv/nfs_vault";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n",
        encoding="utf-8",
    )
    pg_main = root / "var/lib/postgresql/18/main"
    pg_main.mkdir(parents=True, exist_ok=True)
    (pg_main / "PG_VERSION").write_text("18\n", encoding="utf-8")
    nfs_vault = root / "srv/nfs_vault"
    nfs_vault.mkdir(parents=True, exist_ok=True)
    (nfs_vault / "bench_temp.bin").write_bytes(b"temp")

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-titan-blackdrive-ubuntu-24.04-riscv64.img",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout

    # BlackDrive drop-ins preserved (NOT renamed to bidrive)
    assert (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-titan-blackdrive.conf").is_file()
    assert (root / "etc/sysctl.d/96-brakerbox-titan-blackdrive.conf").is_file()

    # ganesha-blackdrive.conf scrubbed + template created
    gbd_txt = (root / "etc/ganesha/ganesha-blackdrive.conf").read_text(encoding="utf-8")
    assert "10.99.88." not in gbd_txt
    assert "Clients = 127.0.0.1;" in gbd_txt
    gbd_tmpl = (root / "etc/ganesha/ganesha-blackdrive.conf.tmpl").read_text(encoding="utf-8")
    assert "Clients = __BRAKERRAK_LAN_CIDR__;" in gbd_tmpl

    # Live PGDATA and /srv/nfs_vault residue wiped
    assert not (pg_main / "PG_VERSION").exists()
    assert not (nfs_vault / "bench_temp.bin").exists()

    # PigeonCoop template reflects Titan:BlackDrive metadata
    tmpl_txt = (root / "etc/pigeoncoop/pigeoncoop.toml.tmpl").read_text(encoding="utf-8")
    assert "ultrarisc-dp1000" in tmpl_txt
    assert "min_conns = 8" in tmpl_txt

    # Re-introducing PG_VERSION or LAN CIDR in ganesha-blackdrive.conf must fail audit closed
    (pg_main / "PG_VERSION").write_text("18\n", encoding="utf-8")
    (root / "etc/ganesha/ganesha-blackdrive.conf").write_text(
        "CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n", encoding="utf-8"
    )
    failed = subprocess.run(
        ["bash", str(BUILD_IMAGE_SH), "--audit-only", str(root)],
        capture_output=True,
        text=True,
        check=False,
    )
    assert failed.returncode != 0
    assert "ganesha-blackdrive.conf" in failed.stderr
    assert "PG_VERSION" in failed.stderr


def test_p550_blackdrive_media_manifest_schema() -> None:
    """Validate P550:BlackDrive (RockOS default) manifest matches uboot_ext4 recovery contract."""
    data = json.loads(P550_BLACKDRIVE_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/p550-blackdrive"
    assert data["tag"] == "p550-blackdrive"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "blackdrive"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["image"] == "drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img"
    assert spec["sha256"] == ""
    assert spec["fs_label"] == "P550_BRAKER"
    notes = "\n".join(spec["post_flash_notes"])
    assert "es_fs write usb 0" in notes
    assert "bond0" in notes
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes


def test_p550_inferbase_media_manifest_schema() -> None:
    """Validate P550:InferBase hybrid manifest matches uboot_ext4 recovery contract."""
    data = json.loads(P550_INFERBASE_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/p550-inferbase"
    assert data["tag"] == "p550-inferbase"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "inferbase"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["image"] == "drewvlabs-brakerbox-p550-inferbase-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-brakerbox-p550-inferbase-rockos-trixie-riscv64.img"
    assert spec["fs_label"] == "P550_INFER"
    notes = "\n".join(spec["post_flash_notes"])
    assert "es_fs write usb 0" in notes
    assert "bond0" in notes
    assert "es_hw_watcher" in notes
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "p550-inferbase",
        "brakerbox-p550-inferbase",
        "p550:inferbase",
        "brakerbox-p550:inferbase",
        "inferbase-p550",
        "brakerbox/p550-inferbase",
    ],
)
def test_flash_wrapper_resolves_p550_inferbase_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves P550:InferBase aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-p550-inferbase-rockos-trixie-riscv64.img.zst"
    payload = b"brakerbox-p550-inferbase-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/p550-inferbase", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


@pytest.mark.parametrize(
    "alias",
    [
        "p550-blackdrive",
        "brakerbox-p550-blackdrive",
        "p550:blackdrive",
        "brakerbox-p550:blackdrive",
        "blackdrive-p550",
        "brakerbox/p550-blackdrive",
    ],
)
def test_flash_wrapper_resolves_p550_blackdrive_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves P550:BlackDrive aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img.zst"
    payload = b"brakerbox-p550-blackdrive-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/p550-blackdrive", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_p550_blackdrive_preserves_bond0_and_ganesha_blackdrive(
    tmp_path: Path,
) -> None:
    """P550:BlackDrive sysprep preserves bond0, disables mosquitto, scrubs ganesha-blackdrive."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    (root / "etc/ganesha/ganesha-blackdrive.conf").write_text(
        'EXPORT {\n  Path = "/mnt/nfs_vault";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n",
        encoding="utf-8",
    )
    wants = root / "etc/systemd/system/multi-user.target.wants"
    (wants / "mosquitto.service").symlink_to("/lib/systemd/system/mosquitto.service")
    nm_usr = root / "usr/lib/NetworkManager/system-connections"
    nm_usr.mkdir(parents=True, exist_ok=True)
    (nm_usr / "90-brakerbox-bond0.nmconnection").write_text(
        "[connection]\nid=brakerbox-bond0\ntype=bond\n[bond]\nmode=balance-alb\n",
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-p550-blackdrive-rockos-trixie-riscv64.img",
            "--hostname",
            "brakerbox-p550",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert not (wants / "mosquitto.service").exists()
    assert (nm_usr / "90-brakerbox-bond0.nmconnection").is_file()

    gbd_tmpl = (root / "etc/ganesha/ganesha-blackdrive.conf.tmpl").read_text(encoding="utf-8")
    assert 'Path = "/mnt/nfs_vault";' in gbd_tmpl
    assert "Clients = __BRAKERRAK_LAN_CIDR__;" in gbd_tmpl
    gbd_live = (root / "etc/ganesha/ganesha-blackdrive.conf").read_text(encoding="utf-8")
    assert "10.99.88." not in gbd_live
    assert "Clients = 127.0.0.1;" in gbd_live

    tmpl_txt = (root / "etc/pigeoncoop/pigeoncoop.toml.tmpl").read_text(encoding="utf-8")
    assert '"blackdrive"' in tmpl_txt
    assert '"eswin-eic7700x"' in tmpl_txt
    assert "max_conns = 24" in tmpl_txt
    assert "min_conns = 6" in tmpl_txt


def test_p550_blackvault_media_manifest_schema() -> None:
    """Validate P550:BlackVault (RockOS default) manifest matches uboot_ext4 recovery contract."""
    data = json.loads(P550_BLACKVAULT_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/p550-blackvault"
    assert data["tag"] == "p550-blackvault"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "blackvault"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["image"] == "drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img"
    assert spec["sha256"] == ""
    assert spec["fs_label"] == "P550_BVLT"
    notes = "\n".join(spec["post_flash_notes"])
    assert "es_fs write usb 0" in notes
    assert "bond0" in notes
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "p550-blackvault",
        "brakerbox-p550-blackvault",
        "p550:blackvault",
        "brakerbox-p550:blackvault",
        "blackvault-p550",
        "brakerbox/p550-blackvault",
    ],
)
def test_flash_wrapper_resolves_p550_blackvault_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves P550:BlackVault aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img.zst"
    payload = b"brakerbox-p550-blackvault-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/p550-blackvault", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_p550_blackvault_normalizes_vaults_and_bond0(
    tmp_path: Path,
) -> None:
    """P550:BlackVault sysprep normalizes custom RAID paths, strips fstab, preserves bond0."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    (root / "etc/fstab").write_text(
        "PARTUUID=abc / auto defaults,noatime 1 1\n"
        "LABEL=CUSTOM_WARM /mnt/custom_warm btrfs defaults,compress=zstd:1 0 0\n"
        "LABEL=CUSTOM_COLD /mnt/custom_cold btrfs defaults,compress=zstd:1 0 0\n",
        encoding="utf-8",
    )
    (root / "etc/ganesha/ganesha-blackvault.conf").write_text(
        'EXPORT {\n  Export_Id = 10;\n  Path = "/mnt/custom_warm";\n'
        '  Pseudo = "/mnt/custom_warm";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n"
        'EXPORT {\n  Export_Id = 20;\n  Path = "/mnt/custom_cold";\n'
        '  Pseudo = "/mnt/custom_cold";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n",
        encoding="utf-8",
    )
    nm_usr = root / "usr/lib/NetworkManager/system-connections"
    nm_usr.mkdir(parents=True, exist_ok=True)
    (nm_usr / "90-brakerbox-bond0.nmconnection").write_text(
        "[connection]\nid=brakerbox-bond0\ntype=bond\n[bond]\nmode=balance-alb\n",
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-p550-blackvault-rockos-trixie-riscv64.img",
            "--hostname",
            "brakerbox-p550",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.|custom_warm|custom_cold",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout

    assert (nm_usr / "90-brakerbox-bond0.nmconnection").is_file()
    fstab_txt = (root / "etc/fstab").read_text(encoding="utf-8")
    assert "custom_warm" not in fstab_txt and "custom_cold" not in fstab_txt
    gbv_tmpl = (root / "etc/ganesha/ganesha-blackvault.conf.tmpl").read_text(encoding="utf-8")
    assert 'Path = "/mnt/warm_vault";' in gbv_tmpl
    assert 'Path = "/mnt/cold_vault";' in gbv_tmpl
    assert "Clients = __BRAKERRAK_LAN_CIDR__;" in gbv_tmpl
    gbv_live = (root / "etc/ganesha/ganesha-blackvault.conf").read_text(encoding="utf-8")
    assert "10.99.88." not in gbv_live
    assert "Clients = 127.0.0.1;" in gbv_live

    tmpl_txt = (root / "etc/pigeoncoop/pigeoncoop.toml.tmpl").read_text(encoding="utf-8")
    assert '"blackvault"' in tmpl_txt
    assert '"eswin-eic7700x"' in tmpl_txt
    assert "max_conns = 24" in tmpl_txt
    assert "min_conns = 6" in tmpl_txt


def test_p550_eswin20t_media_manifest_schema() -> None:
    """Validate BlaiseBox-P550:Eswin20T manifest matches RVDK uboot_ext4 recovery USB contract."""
    data = json.loads(P550_ESWIN20T_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "blaisebox/p550-eswin20t"
    assert data["tag"] == "p550-eswin20t"
    assert data["role"] == "blaisebox"
    assert data["variant"] == "eswin20t"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["image"] == "drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img"
    notes = "\n".join(spec["post_flash_notes"])
    assert "es_fs write usb 0" in notes
    assert "braker" in notes
    assert "raktime!" in notes
    assert "es_hw_watcher" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "p550-eswin20t",
        "blaisebox-p550-eswin20t",
        "p550:eswin20t",
        "p550-native",
        "blaisebox/p550-eswin20t",
    ],
)
def test_flash_wrapper_resolves_p550_eswin20t_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BlaiseBox-P550:Eswin20T aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-blaisebox-p550-eswin20t-rockos-trixie-riscv64.img.zst"
    payload = b"blaisebox-p550-eswin20t-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "blaisebox/p550-eswin20t", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_jupiter2_a100_media_manifest_schema() -> None:
    """Validate BlaiseBox-Jupiter2:A100 manifest matches RVDK 4Kn UEFI NVMe contract."""
    data = json.loads(JUPITER2_A100_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "blaisebox/jupiter2-a100"
    assert data["tag"] == "jupiter2-a100"
    assert data["role"] == "blaisebox"
    assert data["variant"] == "a100"
    assert data["soc"] == "spacemit/k3"
    assert data["default_os"] == "ubuntu-26.04"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"nvme"}

    spec = data["media"]["nvme"]
    assert spec["mode"] == "raw"
    assert spec["require_4kn_sector"] is True
    assert spec["gpt_fixup"] is True
    assert spec["image"] == "drewvlabs-blaisebox-jupiter2-a100-ubuntu-26.04-riscv64.img.zst"
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "spacemit-tcm-smi" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "jupiter2-a100",
        "blaisebox-jupiter2-a100",
        "jupiter2:a100",
        "jupiter2-native",
        "blaisebox/jupiter2-a100",
    ],
)
def test_flash_wrapper_resolves_jupiter2_a100_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BlaiseBox-Jupiter2:A100 aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-blaisebox-jupiter2-a100-ubuntu-26.04-riscv64.img.zst"
    payload = b"blaisebox-jupiter2-a100-test-image"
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
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "blaisebox/jupiter2-a100", "nvme", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_sysprep_scrubs_pigeoneer_and_mac_locked_netplan(tmp_path: Path) -> None:
    """Sysprep removes lab-bound pigeoneer state and strips hardware MAC locks from netplan."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    (root / "etc/pigeons").mkdir(parents=True, exist_ok=True)
    (root / "etc/netplan").mkdir(parents=True, exist_ok=True)
    (root / "etc/pigeons/pigeoneer.toml").write_text(
        'broker = "tcp://10.99.88.97:1883"\n', encoding="utf-8"
    )
    (root / "etc/pigeons/pigeoneer.env").write_text(
        "PIGEON_NODE=devbox-sample\n", encoding="utf-8"
    )
    (root / "etc/systemd/system/pigeoneer.service").write_text(
        "[Unit]\nDescription=Pigeoneer (devbox-sample)\n", encoding="utf-8"
    )
    (root / "etc/systemd/system/multi-user.target.wants/pigeoneer.service").symlink_to(
        "/etc/systemd/system/pigeoneer.service"
    )
    (root / "etc/netplan/50-cloud-init.yaml").write_text(
        "network:\n"
        "  version: 2\n"
        "  ethernets:\n"
        "    end0:\n"
        "      match:\n"
        '        macaddress: "aa:bb:cc:dd:ee:ff"\n'
        "      dhcp4: true\n",
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-blaisebox-jupiter2-a100-ubuntu-26.04-riscv64.img",
            "--hostname",
            "blaisebox-jupiter2",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.|aa:bb:cc:dd:ee:ff",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert not (root / "etc/pigeons/pigeoneer.toml").exists()
    assert not (root / "etc/pigeons/pigeoneer.env").exists()
    assert not (root / "etc/systemd/system/pigeoneer.service").exists()
    assert not (root / "etc/systemd/system/multi-user.target.wants/pigeoneer.service").exists()
    np_txt = (root / "etc/netplan/50-cloud-init.yaml").read_text(encoding="utf-8")
    assert "macaddress" not in np_txt
    assert "dhcp4: true" in np_txt


def test_vf2_slonik18_media_manifest_schema() -> None:
    """Validate BrakerBox-VF2:Slonik18 GPT microSD pure-PG flasher manifest."""
    data = json.loads(VF2_SLONIK18_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/vf2-slonik18"
    assert data["tag"] == "vf2-slonik18"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "slonik18"
    assert data["soc"] == "starfive/jh7110"
    assert data["default_os"] == "debian-13"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is True
    assert spec["require_512b_sector"] is False
    assert spec["image"] == "drewvlabs-brakerbox-vf2-slonik18-debian-13-riscv64.img.zst"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes
    assert "slonik18" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "vf2-slonik18",
        "brakerbox-vf2-slonik18",
        "vf2:slonik18",
        "brakerbox-vf2:slonik18",
        "slonik18-vf2",
        "brakerbox/vf2-slonik18",
    ],
)
def test_flash_wrapper_resolves_vf2_slonik18_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-VF2:Slonik18 aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-vf2-slonik18-debian-13-riscv64.img.zst"
    payload = b"brakerbox-vf2-slonik18-test-image"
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
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/vf2-slonik18", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_vf2_slonik18_preserves_pure_pg_tuning(tmp_path: Path) -> None:
    """VF2:Slonik18 sysprep preserves PG18/sysctl drop-ins and passes audit without NFS/Coop."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    # Remove NFS-Ganesha & PigeonCoop dirs to mirror Race-Car pure-PostgreSQL Slonik18 rootfs
    for aux in ("etc/ganesha", "etc/pigeoncoop"):
        for child in (root / aux).iterdir():
            child.unlink()
        (root / aux).rmdir()
    (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik18.conf").write_text(
        "# BrakerBox-VF2:Slonik18\nshared_buffers = 4GB\nwal_compression = lz4\n",
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-vf2-slonik18.conf").write_text(
        "# BrakerBox-VF2:Slonik18\nvm.nr_hugepages = 2176\n", encoding="utf-8"
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="slonik18"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="true"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="false"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-vf2-slonik18-debian-13-riscv64.img",
            "--hostname",
            "brakerbox-vf2",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-vf2-slonik18.conf").is_file()
    assert (root / "etc/sysctl.d/96-brakerbox-vf2-slonik18.conf").is_file()
    assert not (root / "etc/ganesha").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="slonik18"' in node_env
    assert 'ENABLE_NFS_SERVER="false"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_rv2_slonik18_media_manifest_schema() -> None:
    """Validate BrakerBox-RV2:Slonik18 DOS microSD pure-PG flasher manifest."""
    data = json.loads(RV2_SLONIK18_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/rv2-slonik18"
    assert data["tag"] == "rv2-slonik18"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "slonik18"
    assert data["soc"] == "spacemit/k1"
    assert data["default_os"] == "debian-13"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["root_label"] == "rvdk_sd_root"
    assert spec["gpt_fixup"] is False
    assert spec["require_512b_sector"] is False
    assert spec["image"] == "drewvlabs-brakerbox-rv2-slonik18-debian-13-riscv64.img.zst"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes
    assert "slonik18" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "rv2-slonik18",
        "brakerbox-rv2-slonik18",
        "rv2:slonik18",
        "brakerbox-rv2:slonik18",
        "slonik18-rv2",
        "brakerbox/rv2-slonik18",
    ],
)
def test_flash_wrapper_resolves_rv2_slonik18_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-RV2:Slonik18 aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-rv2-slonik18-debian-13-riscv64.img.zst"
    payload = b"brakerbox-rv2-slonik18-test-image"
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
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/rv2-slonik18", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_rv2_slonik18_preserves_pure_pg_tuning(tmp_path: Path) -> None:
    """RV2:Slonik18 sysprep preserves PG18/sysctl drop-ins and passes audit without NFS/Coop."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    for aux in ("etc/ganesha", "etc/pigeoncoop"):
        for child in (root / aux).iterdir():
            child.unlink()
        (root / aux).rmdir()
    (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-rv2-slonik18.conf").write_text(
        "# BrakerBox-RV2:Slonik18\nshared_buffers = 3GB\nio_combine_limit = 512kB\n",
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-rv2-slonik18.conf").write_text(
        "# BrakerBox-RV2:Slonik18\nnet.core.default_qdisc = fq_codel\n", encoding="utf-8"
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="slonik18"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="true"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="false"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-rv2-slonik18-debian-13-riscv64.img",
            "--hostname",
            "brakerbox-rv2",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-rv2-slonik18.conf").is_file()
    assert (root / "etc/sysctl.d/96-brakerbox-rv2-slonik18.conf").is_file()
    assert not (root / "etc/ganesha").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="slonik18"' in node_env
    assert 'ENABLE_NFS_SERVER="false"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_p550_slonik18_media_manifest_schema() -> None:
    """Validate BrakerBox-P550:Slonik18 manifest matches U-Boot ext4 USB pure-PG contract."""
    data = json.loads(P550_SLONIK18_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/p550-slonik18"
    assert data["tag"] == "p550-slonik18"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "slonik18"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["fs_label"] == "P550_SL18"
    assert spec["image"] == "drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "es_fs write usb 0" in notes
    assert "init-payload" in notes
    assert "slonik18" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "p550-slonik18",
        "brakerbox-p550-slonik18",
        "p550:slonik18",
        "brakerbox-p550:slonik18",
        "slonik18-p550",
        "brakerbox/p550-slonik18",
    ],
)
def test_flash_wrapper_resolves_p550_slonik18_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-P550:Slonik18 aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img.zst"
    payload = b"brakerbox-p550-slonik18-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/p550-slonik18", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_p550_slonik18_preserves_pure_pg_tuning(tmp_path: Path) -> None:
    """P550:Slonik18 sysprep preserves PG18/sysctl/NM bond0 drop-ins without NFS/Coop."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    for aux in ("etc/ganesha", "etc/pigeoncoop"):
        for child in (root / aux).iterdir():
            child.unlink()
        (root / aux).rmdir()
    (root / "usr/lib/NetworkManager/system-connections").mkdir(parents=True, exist_ok=True)
    (
        root / "usr/lib/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection"
    ).write_text(
        "[connection]\nid=brakerbox-bond0\ntype=bond\n[bond]\nmode=balance-alb\n",
        encoding="utf-8",
    )
    (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-slonik18.conf").write_text(
        "# BrakerBox-P550:Slonik18\nshared_buffers = 8GB\neffective_io_concurrency = 32\n",
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-p550-slonik18.conf").write_text(
        "# BrakerBox-P550:Slonik18\nnet.core.rps_sock_flow_entries = 0\n", encoding="utf-8"
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="slonik18"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="true"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="false"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-p550-slonik18-rockos-trixie-riscv64.img",
            "--hostname",
            "brakerbox-p550",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert (root / "etc/postgresql/18/main/conf.d/99-z-brakerbox-p550-slonik18.conf").is_file()
    assert (root / "etc/sysctl.d/96-brakerbox-p550-slonik18.conf").is_file()
    assert (
        root / "usr/lib/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection"
    ).is_file()
    assert not (root / "etc/ganesha").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="slonik18"' in node_env
    assert 'ENABLE_NFS_SERVER="false"' in node_env
    assert 'ENABLE_MQTT_BROKER="false"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_build_image_sysprep_slonik19_scrubs_pg19_hba_and_disables_unit(tmp_path: Path) -> None:
    """Slonik19 sysprep scrubs PG19 pg_hba LAN CIDRs, disables PG19, and passes audit."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    for aux in ("etc/ganesha", "etc/pigeoncoop"):
        for child in (root / aux).iterdir():
            child.unlink()
        (root / aux).rmdir()
    (root / "etc/postgresql/19/main/conf.d").mkdir(parents=True, exist_ok=True)
    (root / "etc/postgresql/19/main/pg_hba.conf").write_text(
        "local all all peer\n"
        "host all all 10.99.88.0/24 scram-sha-256 # RVDK-MANAGED-CIDR\n",
        encoding="utf-8",
    )
    (root / "etc/postgresql/19/main/conf.d/99-z-brakerbox-p550-slonik19.conf").write_text(
        "# BrakerBox-P550:Slonik19\nshared_buffers = 8GB\n",
        encoding="utf-8",
    )
    (root / "etc/systemd/system/multi-user.target.wants").mkdir(parents=True, exist_ok=True)
    (root / "etc/systemd/system/multi-user.target.wants/postgresql@19-main.service").symlink_to(
        "/lib/systemd/system/postgresql@.service"
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="slonik19"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="true"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="false"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img",
            "--hostname",
            "brakerbox-p550",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    assert (root / "etc/postgresql/19/main/conf.d/99-z-brakerbox-p550-slonik19.conf").is_file()
    assert not (
        root / "etc/systemd/system/multi-user.target.wants/postgresql@19-main.service"
    ).exists()
    pg19_hba = (root / "etc/postgresql/19/main/pg_hba.conf").read_text(encoding="utf-8")
    assert "10.99.88." not in pg19_hba
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="slonik19"' in node_env


def test_vf2_ganesha_media_manifest_schema() -> None:
    """Validate BrakerBox-VF2:Ganesha manifest matches GPT microSD pure-NFS RVDK contract."""
    data = json.loads(VF2_GANESHA_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/vf2-ganesha"
    assert data["tag"] == "vf2-ganesha"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "ganesha"
    assert data["soc"] == "starfive/jh7110"
    assert data["default_os"] == "debian-13"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["gpt_fixup"] is True
    assert spec["require_512b_sector"] is False
    assert spec["image"] == "drewvlabs-brakerbox-vf2-ganesha-debian-13-riscv64.img.zst"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes
    assert "ganesha" in notes
    assert "nconnect=4" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "vf2-ganesha",
        "brakerbox-vf2-ganesha",
        "vf2:ganesha",
        "brakerbox-vf2:ganesha",
        "ganesha-vf2",
        "brakerbox/vf2-ganesha",
    ],
)
def test_flash_wrapper_resolves_vf2_ganesha_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-VF2:Ganesha aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-vf2-ganesha-debian-13-riscv64.img.zst"
    payload = b"brakerbox-vf2-ganesha-test-image"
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
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/vf2-ganesha", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_vf2_ganesha_preserves_pure_nfs_tuning(tmp_path: Path) -> None:
    """VF2:Ganesha sysprep templates ganesha-vf2-ganesha.conf and passes without PG18/Coop."""
    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    # Remove PostgreSQL & PigeonCoop dirs to mirror Race-Car pure-NFS Ganesha rootfs
    import shutil

    shutil.rmtree(root / "etc/postgresql")
    shutil.rmtree(root / "etc/pigeoncoop")
    (root / "etc/ganesha/ganesha-vf2-ganesha.conf").write_text(
        'NFS_CORE_PARAM {\n  Enable_UDP = false;\n  RPC_Ioq_ThrdMax = 64;\n}\n'
        'EXPORT {\n  Path = "/mnt/nfs_vault";\n'
        '  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n',
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-vf2-ganesha.conf").write_text(
        "# BrakerBox-VF2:Ganesha\nvm.nr_hugepages = 0\nnet.core.netdev_budget = 1200\n",
        encoding="utf-8",
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="ganesha"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="false"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="true"\n'
        'NFS_BACKEND="ganesha"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-vf2-ganesha-debian-13-riscv64.img",
            "--hostname",
            "brakerbox-vf2",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    tmpl_p = root / "etc/ganesha/ganesha-vf2-ganesha.conf.tmpl"
    live_p = root / "etc/ganesha/ganesha-vf2-ganesha.conf"
    assert tmpl_p.is_file()
    assert "__BRAKERRAK_LAN_CIDR__" in tmpl_p.read_text(encoding="utf-8")
    assert "10.99.88." not in live_p.read_text(encoding="utf-8")
    assert "127.0.0.1" in live_p.read_text(encoding="utf-8")
    assert (root / "etc/sysctl.d/96-brakerbox-vf2-ganesha.conf").is_file()
    assert not (root / "etc/postgresql").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="ganesha"' in node_env
    assert 'ENABLE_POSTGRES="false"' in node_env
    assert 'ENABLE_NFS_SERVER="true"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_rv2_ganesha_media_manifest_schema() -> None:
    """Validate BrakerBox-RV2:Ganesha manifest matches DOS microSD pure-NFS RVDK contract."""
    data = json.loads(RV2_GANESHA_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/rv2-ganesha"
    assert data["tag"] == "rv2-ganesha"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "ganesha"
    assert data["soc"] == "spacemit/k1"
    assert data["default_os"] == "debian-13"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"sd"}

    spec = data["media"]["sd"]
    assert spec["mode"] == "raw"
    assert spec["root_label"] == "rvdk_sd_root"
    assert spec["gpt_fixup"] is False
    assert spec["require_512b_sector"] is False
    assert spec["image"] == "drewvlabs-brakerbox-rv2-ganesha-debian-13-riscv64.img.zst"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "init-payload" in notes
    assert "ganesha" in notes
    assert "nconnect=4" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "rv2-ganesha",
        "brakerbox-rv2-ganesha",
        "rv2:ganesha",
        "brakerbox-rv2:ganesha",
        "ganesha-rv2",
        "brakerbox/rv2-ganesha",
    ],
)
def test_flash_wrapper_resolves_rv2_ganesha_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-RV2:Ganesha aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-rv2-ganesha-debian-13-riscv64.img.zst"
    payload = b"brakerbox-rv2-ganesha-test-image"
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
            "sd",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/rv2-ganesha", "sd", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_rv2_ganesha_preserves_pure_nfs_tuning(tmp_path: Path) -> None:
    """RV2:Ganesha sysprep templates ganesha-rv2-ganesha.conf and passes without PG18/Coop."""
    import shutil

    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    shutil.rmtree(root / "etc/postgresql")
    shutil.rmtree(root / "etc/pigeoncoop")
    (root / "etc/ganesha/ganesha-rv2-ganesha.conf").write_text(
        "NFS_CORE_PARAM {\n  Enable_UDP = false;\n  RPC_Ioq_ThrdMax = 64;\n}\n"
        'EXPORT {\n  Path = "/mnt/nfs_vault";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n",
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-rv2-ganesha.conf").write_text(
        "# BrakerBox-RV2:Ganesha\nvm.nr_hugepages = 0\nvm.dirty_bytes = 268435456\n",
        encoding="utf-8",
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="ganesha"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="false"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="true"\n'
        'NFS_BACKEND="ganesha"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-rv2-ganesha-debian-13-riscv64.img",
            "--hostname",
            "brakerbox-rv2",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    tmpl_p = root / "etc/ganesha/ganesha-rv2-ganesha.conf.tmpl"
    live_p = root / "etc/ganesha/ganesha-rv2-ganesha.conf"
    assert tmpl_p.is_file()
    assert "__BRAKERRAK_LAN_CIDR__" in tmpl_p.read_text(encoding="utf-8")
    assert "10.99.88." not in live_p.read_text(encoding="utf-8")
    assert "127.0.0.1" in live_p.read_text(encoding="utf-8")
    assert (root / "etc/sysctl.d/96-brakerbox-rv2-ganesha.conf").is_file()
    assert not (root / "etc/postgresql").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="ganesha"' in node_env
    assert 'ENABLE_POSTGRES="false"' in node_env
    assert 'ENABLE_NFS_SERVER="true"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_p550_ganesha_media_manifest_schema() -> None:
    """Validate BrakerBox-P550:Ganesha manifest matches U-Boot ext4 USB pure-NFS contract."""
    data = json.loads(P550_GANESHA_MEDIA_JSON.read_text(encoding="utf-8"))
    assert data["schema_version"] == 1
    assert data["board"] == "brakerbox/p550-ganesha"
    assert data["tag"] == "p550-ganesha"
    assert data["role"] == "brakerbox"
    assert data["variant"] == "ganesha"
    assert data["soc"] == "eswin/eic7700x"
    assert data["default_os"] == "rockos-trixie"
    assert data["default_user"] == "braker"
    assert set(data["media"].keys()) == {"usb"}

    spec = data["media"]["usb"]
    assert spec["mode"] == "uboot_ext4"
    assert spec["fs_label"] == "P550_GNS"
    assert spec["image"] == "drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img.zst"
    assert spec["uboot_payload"] == "drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img"
    assert len(spec["sha256"]) == 64
    notes = "\n".join(spec["post_flash_notes"])
    assert "braker" in notes
    assert "raktime!" in notes
    assert "es_fs write usb 0" in notes
    assert "init-payload" in notes
    assert "ganesha" in notes
    assert "nconnect=4" in notes


@pytest.mark.parametrize(
    "alias",
    [
        "p550-ganesha",
        "brakerbox-p550-ganesha",
        "p550:ganesha",
        "brakerbox-p550:ganesha",
        "ganesha-p550",
        "brakerbox/p550-ganesha",
    ],
)
def test_flash_wrapper_resolves_p550_ganesha_staging(tmp_path: Path, alias: str) -> None:
    """`brakerrak flash` resolves BrakerBox-P550:Ganesha aliases and staging sidecars."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / "drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img.zst"
    payload = b"brakerbox-p550-ganesha-test-image"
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
            "usb",
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", "brakerbox/p550-ganesha", "usb", "/dev/disk9"]
    assert recorded["argv"][-2:] == ["--sha256", digest]


def test_build_image_sysprep_p550_ganesha_preserves_pure_nfs_tuning(tmp_path: Path) -> None:
    """P550:Ganesha sysprep templates ganesha-p550-ganesha.conf & preserves bond0 without PG18."""
    import shutil

    root = tmp_path / "rootfs"
    _seed_dirty_rootfs(root)
    shutil.rmtree(root / "etc/postgresql")
    shutil.rmtree(root / "etc/pigeoncoop")
    (root / "usr/lib/NetworkManager/system-connections").mkdir(parents=True, exist_ok=True)
    (
        root / "usr/lib/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection"
    ).write_text(
        "[connection]\nid=brakerbox-bond0\ntype=bond\n[bond]\nmode=balance-alb\n",
        encoding="utf-8",
    )
    (root / "etc/ganesha/ganesha-p550-ganesha.conf").write_text(
        "NFS_CORE_PARAM {\n  Enable_UDP = false;\n  RPC_Ioq_ThrdMax = 64;\n}\n"
        "NFSV4 {\n  Minor_Versions = 0, 1;\n}\n"
        'EXPORT {\n  Path = "/mnt/nfs_vault";\n'
        "  CLIENT { Clients = 10.99.88.0/24, 127.0.0.1; }\n}\n",
        encoding="utf-8",
    )
    (root / "etc/sysctl.d/96-brakerbox-p550-ganesha.conf").write_text(
        "# BrakerBox-P550:Ganesha\nnet.core.rps_sock_flow_entries = 0\n"
        "net.ipv4.tcp_limit_output_bytes = 1048576\n",
        encoding="utf-8",
    )
    (root / "etc/brakerrak/node.env").write_text(
        'NODE_ROLE="brakerbox"\n'
        'BRAKERRAK_EDITION="ganesha"\n'
        'TARGET_HOSTNAME="devbox-sample"\n'
        'ADMIN_USER="operator"\n'
        'LAB_SUBNET="10.99.88.0/24"\n'
        'NVME_DEV="/dev/nvme0n1"\n'
        'ENABLE_POSTGRES="false"\n'
        'ENABLE_MQTT_BROKER="false"\n'
        'ENABLE_NFS_SERVER="true"\n'
        'NFS_BACKEND="ganesha"\n',
        encoding="utf-8",
    )

    sysprep = subprocess.run(
        [
            "bash",
            str(BUILD_IMAGE_SH),
            "--sysprep-dir",
            str(root),
            "--image-name",
            "drewvlabs-brakerbox-p550-ganesha-rockos-trixie-riscv64.img",
            "--hostname",
            "brakerbox-p550",
            "--extra-forbidden",
            r"operator|devbox-sample|10\.99\.88\.",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    assert "AUDIT:OK" in sysprep.stdout
    tmpl_p = root / "etc/ganesha/ganesha-p550-ganesha.conf.tmpl"
    live_p = root / "etc/ganesha/ganesha-p550-ganesha.conf"
    assert tmpl_p.is_file()
    assert "__BRAKERRAK_LAN_CIDR__" in tmpl_p.read_text(encoding="utf-8")
    assert "10.99.88." not in live_p.read_text(encoding="utf-8")
    assert "127.0.0.1" in live_p.read_text(encoding="utf-8")
    assert (root / "etc/sysctl.d/96-brakerbox-p550-ganesha.conf").is_file()
    assert (
        root / "usr/lib/NetworkManager/system-connections/90-brakerbox-bond0.nmconnection"
    ).is_file()
    assert not (root / "etc/postgresql").exists()
    assert not (root / "etc/pigeoncoop").exists()
    node_env = (root / "etc/brakerrak/node.env").read_text(encoding="utf-8")
    assert 'BRAKERRAK_EDITION="ganesha"' in node_env
    assert 'ENABLE_POSTGRES="false"' in node_env
    assert 'ENABLE_NFS_SERVER="true"' in node_env
    assert 'LAB_SUBNET=""' in node_env


def test_slonik19_media_manifests_schema() -> None:
    """Validate P550, RV2, and VF2 Slonik19 media.json manifests match flasher contracts."""
    p550 = json.loads(P550_SLONIK19_MEDIA_JSON.read_text(encoding="utf-8"))
    assert p550["schema_version"] == 1
    assert p550["board"] == "brakerbox/p550-slonik19"
    assert p550["tag"] == "p550-slonik19"
    assert p550["variant"] == "slonik19"
    assert p550["soc"] == "eswin/eic7700x"
    p550_usb = p550["media"]["usb"]
    assert p550_usb["mode"] == "uboot_ext4"
    assert p550_usb["fs_label"] == "P550_SL19"
    assert p550_usb["image"] == "drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img.zst"
    assert len(p550_usb["sha256"]) == 64

    rv2 = json.loads(RV2_SLONIK19_MEDIA_JSON.read_text(encoding="utf-8"))
    assert rv2["schema_version"] == 1
    assert rv2["board"] == "brakerbox/rv2-slonik19"
    assert rv2["tag"] == "rv2-slonik19"
    assert rv2["variant"] == "slonik19"
    assert rv2["soc"] == "spacemit/k1"
    rv2_sd = rv2["media"]["sd"]
    assert rv2_sd["mode"] == "raw"
    assert rv2_sd["root_label"] == "rvdk_sd_root"
    assert rv2_sd["gpt_fixup"] is False
    assert rv2_sd["image"] == "drewvlabs-brakerbox-rv2-slonik19-debian-13-riscv64.img.zst"
    assert len(rv2_sd["sha256"]) == 64

    vf2 = json.loads(VF2_SLONIK19_MEDIA_JSON.read_text(encoding="utf-8"))
    assert vf2["schema_version"] == 1
    assert vf2["board"] == "brakerbox/vf2-slonik19"
    assert vf2["tag"] == "vf2-slonik19"
    assert vf2["variant"] == "slonik19"
    assert vf2["soc"] == "starfive/jh7110"
    vf2_sd = vf2["media"]["sd"]
    assert vf2_sd["mode"] == "raw"
    assert vf2_sd["gpt_fixup"] is True
    assert vf2_sd["image"] == "drewvlabs-brakerbox-vf2-slonik19-debian-13-riscv64.img.zst"
    assert len(vf2_sd["sha256"]) == 64


@pytest.mark.parametrize(
    ("alias", "board_slug", "media", "img_name"),
    [
        (
            "p550-slonik19",
            "brakerbox/p550-slonik19",
            "usb",
            "drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img.zst",
        ),
        (
            "p550-slonik",
            "brakerbox/p550-slonik19",
            "usb",
            "drewvlabs-brakerbox-p550-slonik19-rockos-trixie-riscv64.img.zst",
        ),
        (
            "rv2-slonik19",
            "brakerbox/rv2-slonik19",
            "sd",
            "drewvlabs-brakerbox-rv2-slonik19-debian-13-riscv64.img.zst",
        ),
        (
            "rv2-slonik",
            "brakerbox/rv2-slonik19",
            "sd",
            "drewvlabs-brakerbox-rv2-slonik19-debian-13-riscv64.img.zst",
        ),
        (
            "vf2-slonik19",
            "brakerbox/vf2-slonik19",
            "sd",
            "drewvlabs-brakerbox-vf2-slonik19-debian-13-riscv64.img.zst",
        ),
        (
            "vf2-slonik",
            "brakerbox/vf2-slonik19",
            "sd",
            "drewvlabs-brakerbox-vf2-slonik19-debian-13-riscv64.img.zst",
        ),
    ],
)
def test_flash_wrapper_resolves_slonik19_and_slonik_aliases(
    tmp_path: Path, alias: str, board_slug: str, media: str, img_name: str
) -> None:
    """`brakerrak flash` resolves explicit *-slonik19 and canonical *-slonik aliases."""
    fake_rvdk, log_file = _make_fake_rvdk(tmp_path)
    staging_dir = tmp_path / "brakerrak-releases"
    staging_dir.mkdir()
    img_path = staging_dir / img_name
    payload = f"{board_slug}-test-image".encode()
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
            media,
            "/dev/disk9",
            "--from-staging",
            str(staging_dir),
            "--dry-run",
        ],
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    assert "Resolved staged image" in proc.stdout
    recorded = json.loads(log_file.read_text(encoding="utf-8"))
    assert recorded["argv"][:4] == ["flash", board_slug, media, "/dev/disk9"]



