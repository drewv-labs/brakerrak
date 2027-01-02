#!/usr/bin/env bash
# ==============================================================================
# DREW-V Labs // BrakerBox Golden Image First-Boot Provisioner
# Path: brakerrak/src/images/common/brakerbox-firstboot.sh
# Installed at: /usr/local/sbin/brakerbox-firstboot.sh
#
# Runs once on first boot of a freshly flashed BrakerRak appliance image
# (guarded by ConditionPathExists=!/var/lib/brakerrak/.firstboot-done):
#   1. Ensures a unique /etc/machine-id exists.
#   2. Generates unique OpenSSH host keys before ssh.service binds.
#   3. Dynamically expands the root GPT partition and ext4 filesystem to fill
#      the installed OS drive (supports nvme0n1, nvme1n1, sdX, mmcblkX).
#   4. Drops a login MOTD reminder until payload storage is initialized via
#      `sudo brakerrak init-payload` (never silently wipes secondary drives).
#
# Note: Network-online fastest-mirror probing runs separately once network is up
# via `brakerbox-mirror-probe.service` (`rvdk mirrors probe --first-boot`,
# guarded by ConditionPathExists=!/etc/rvdk/mirrors.env) because this unit runs
# Before=ssh.service network-pre.target.
# ==============================================================================

set -Eeuo pipefail

STAMP_DIR="/var/lib/brakerrak"
STAMP_FILE="${STAMP_DIR}/.firstboot-done"
MOTD_PENDING="/etc/update-motd.d/99-brakerbox-payload-pending"

log_fb() {
    printf '[BRAKERBOX:FIRSTBOOT] %s\n' "$1"
}

if [[ $EUID -ne 0 ]]; then
    printf '[BRAKERBOX:FIRSTBOOT:FATAL] Must run as root.\n' >&2
    exit 1
fi

if [[ -f "$STAMP_FILE" ]]; then
    log_fb "First-boot stamp already present (${STAMP_FILE}); skipping."
    exit 0
fi

mkdir -p "$STAMP_DIR"
chmod 0755 "$STAMP_DIR"

# 1. Machine ID sanity (systemd-firstboot normally runs earlier, but guarantee non-empty)
if [[ ! -s /etc/machine-id ]] && command -v systemd-machine-id-setup >/dev/null 2>&1; then
    log_fb "Generating unique /etc/machine-id..."
    systemd-machine-id-setup
fi
if [[ -s /etc/machine-id && -d /var/lib/dbus && ! -e /var/lib/dbus/machine-id ]]; then
    ln -sf /etc/machine-id /var/lib/dbus/machine-id || true
fi

# 2. Unique OpenSSH host keys
if ! compgen -G "/etc/ssh/ssh_host_*_key" >/dev/null 2>&1; then
    if command -v ssh-keygen >/dev/null 2>&1; then
        log_fb "Generating unique OpenSSH host keys..."
        ssh-keygen -A
    fi
fi

# 3. Dynamic root partition + ext4 expansion (never hardcode nvme0n1 vs nvme1n1)
_expand_rootfs() {
    local root_src="" root_fstype="" pkname="" partnum="" parent_disk="" gp_rc=0
    root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
    root_fstype="$(findmnt -no FSTYPE / 2>/dev/null || true)"

    if [[ -z "$root_src" || ! -b "$root_src" ]]; then
        log_fb "Root source '${root_src:-unknown}' is not a block device; skipping rootfs expansion."
        return 0
    fi

    local root_base=""
    root_base="$(basename "$root_src")"
    pkname="$(lsblk -no PKNAME "$root_src" 2>/dev/null | head -n 1 | tr -d '[:space:]' || true)"
    if [[ -r "/sys/class/block/${root_base}/partition" ]]; then
        partnum="$(tr -dc '0-9' < "/sys/class/block/${root_base}/partition" 2>/dev/null || true)"
    fi

    if [[ -z "$pkname" || -z "$partnum" ]]; then
        if [[ "$root_src" =~ ^(/dev/(nvme[0-9]+n[0-9]+|mmcblk[0-9]+|loop[0-9]+))p([0-9]+)$ ]]; then
            parent_disk="${BASH_REMATCH[1]}"
            partnum="${BASH_REMATCH[3]}"
        elif [[ "$root_src" =~ ^(/dev/[a-z]+)([0-9]+)$ ]]; then
            parent_disk="${BASH_REMATCH[1]}"
            partnum="${BASH_REMATCH[2]}"
        fi
    else
        parent_disk="/dev/${pkname}"
    fi

    if [[ -z "$parent_disk" || ! -b "$parent_disk" || ! "$partnum" =~ ^[0-9]+$ ]]; then
        log_fb "Could not resolve parent disk/partition for ${root_src}; skipping rootfs expansion."
        return 0
    fi

    local pttype=""
    pttype="$(blkid -s PTTYPE -o value "$parent_disk" 2>/dev/null || true)"
    if [[ "$pttype" == "gpt" ]] && command -v sgdisk >/dev/null 2>&1; then
        log_fb "Relocating backup GPT header to end of ${parent_disk}..."
        sgdisk -e "$parent_disk" >/dev/null 2>&1 || true
    fi

    if command -v growpart >/dev/null 2>&1; then
        log_fb "Expanding ${parent_disk} partition ${partnum}..."
        growpart "$parent_disk" "$partnum" || gp_rc=$?
        # growpart exits 1 when partition is already at maximum size (NOCHANGE)
        if (( gp_rc != 0 && gp_rc != 1 )); then
            log_fb "WARN: growpart exited ${gp_rc} on ${parent_disk} p${partnum}; continuing."
        fi
    fi

    if [[ "$root_fstype" == "ext4" ]] && command -v resize2fs >/dev/null 2>&1; then
        log_fb "Resizing ext4 filesystem on ${root_src}..."
        resize2fs "$root_src" || log_fb "WARN: resize2fs returned non-zero on ${root_src}; continuing."
    fi
}

_expand_rootfs

# 4. Drop role-appropriate first-boot MOTD notice
_FB_ROLE="brakerbox"
_FB_EDITION=""
if [[ -r /etc/brakerrak/node.env ]]; then
    _raw_role="$(awk -F= '/^NODE_ROLE=/ {gsub(/["'\''[:space:]]/, "", $2); print tolower($2); exit}' /etc/brakerrak/node.env 2>/dev/null || true)"
    [[ -n "$_raw_role" ]] && _FB_ROLE="$_raw_role"
    _FB_EDITION="$(awk -F= '/^BRAKERRAK_EDITION=/ {gsub(/["'\''[:space:]]/, "", $2); print tolower($2); exit}' /etc/brakerrak/node.env 2>/dev/null || true)"
fi

if [[ "$_FB_ROLE" == "blaisebox" ]]; then
    rm -f "$MOTD_PENDING"
    if [[ -d /etc/update-motd.d ]]; then
        if [[ "$_FB_EDITION" == "eswin20t" ]]; then
            cat > /etc/update-motd.d/99-blaisebox-ready <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BlaiseBox-P550:Eswin20T Edge AI Appliance — First-Boot Ready
   1. Change the default password if still active:
        passwd
   2. Verify ESWIN 20T NPU & 4x AI DSP hardware telemetry:
        /opt/eswin/bin/es_hw_watcher -i 1 -c 2
   3. Validate Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role blaisebox --tune eswin20t status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
        elif [[ "$_FB_EDITION" == "a100" ]]; then
            cat > /etc/update-motd.d/99-blaisebox-ready <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BlaiseBox-Jupiter2:A100 Edge AI Appliance — First-Boot Ready
   1. Change the default password if still active:
        passwd
   2. Verify SpacemiT K3 8x A100 & 3 MiB TCM SRAM health:
        spacemit-tcm-smi
   3. Validate Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role blaisebox --tune a100 status
        sudo brakerrak ort --stage day1-post-forge --role blaisebox --tune ai:native
======================================================================

BANNER
EOF
        else
            cat > /etc/update-motd.d/99-blaisebox-ready <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BlaiseBox Edge AI Appliance — First-Boot Ready
   1. Change the default password if still active:
        passwd
   2. Verify Hailo NPU firmware & PCIe health:
        hailortcli fw-control identify
   3. Validate Day-1 Operational Readiness & Edition DeepTune:
        sudo brakerrak deeptune --role blaisebox --tune hailo8 --status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
        fi
        chmod 0755 /etc/update-motd.d/99-blaisebox-ready
    fi
elif [[ "$_FB_ROLE" == "babbagebox" ]]; then
    rm -f "$MOTD_PENDING"
    if [[ -d /etc/update-motd.d ]]; then
        cat > /etc/update-motd.d/99-babbagebox-ready <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BabbageBox-Titan:Blackhole ML Workstation — First-Boot Ready
   1. Change the default password if still active:
        passwd
   2. Verify Tenstorrent Blackhole telemetry & 4x1GiB DMA HugePages:
        tt-smi -s
   3. Validate Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role babbagebox --tune blackhole status
        sudo brakerrak ort --stage day1-post-forge --role babbagebox --tune ai:blackhole
======================================================================

BANNER
EOF
        chmod 0755 /etc/update-motd.d/99-babbagebox-ready
    fi
elif grep -q '/srv/nfs_vault' /etc/ganesha/ganesha-blackdrive.conf.tmpl /etc/ganesha/ganesha-blackdrive.conf 2>/dev/null \
    && [[ ! -f /var/lib/postgresql/18/main/PG_VERSION ]] && [[ -d /etc/update-motd.d ]]; then
    cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox-Titan:BlackDrive — First-Boot Payload Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize local single-NVMe payload (fresh PG 18.7 cluster +
      NFS-Ganesha 4.3 export + unique PigeonCoop DB/MQTT secrets):
        sudo brakerrak init-payload
   3. Verify Day-1 Operational Readiness:
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    chmod 0755 "$MOTD_PENDING"
elif [[ "$_FB_EDITION" == "slonik18" ]] && ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null && [[ -d /etc/update-motd.d ]]; then
    cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox:Slonik18 Pure PostgreSQL 18.7 Appliance — Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize your dedicated 4Kn NVMe payload drive (Single-LV
      vg_braker/lv_pgdata 85%VG XFS + fresh PG 18.7 io_uring cluster):
        sudo brakerrak init-payload
   3. Verify Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role brakerbox --tune slonik18 status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    chmod 0755 "$MOTD_PENDING"
elif [[ "$_FB_EDITION" == "slonik19" || "$_FB_EDITION" == "slonik" ]] && ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null && [[ -d /etc/update-motd.d ]]; then
    cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox:Slonik19 Pure PostgreSQL 19.0 Appliance — Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize your dedicated 4Kn NVMe payload drive (Single-LV
      vg_braker/lv_pgdata 85%VG + fresh PostgreSQL 19.0 cluster):
        sudo brakerrak init-payload
   3. Verify Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role brakerbox --tune slonik status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    chmod 0755 "$MOTD_PENDING"
elif [[ "$_FB_EDITION" == "ganesha" ]] && ! mountpoint -q /mnt/nfs_vault 2>/dev/null && [[ -d /etc/update-motd.d ]]; then
    if [[ -f /etc/ganesha/ganesha-rv2-ganesha.conf.tmpl || -f /etc/ganesha/ganesha-rv2-ganesha.conf ]]; then
        cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox-RV2:Ganesha Pure NFSv4.2 File Server — Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize your dedicated 4Kn NVMe payload drive (Single-LV
      vg_braker/lv_nfsvault 85%VG XFS + Pure-TCP NFS-Ganesha 6.5):
        sudo brakerrak init-payload
   3. Verify Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role brakerbox --tune ganesha status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    else
        cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox:Ganesha Pure NFSv4.2 File Server — Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize your dedicated 4Kn NVMe payload drive (Single-LV
      vg_braker/lv_nfsvault 85%VG Btrfs LZO + Pure-TCP NFS-Ganesha):
        sudo brakerrak init-payload
   3. Verify Edition DeepTune & Day-1 Operational Readiness:
        sudo brakerrak deeptune --role brakerbox --tune ganesha status
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    fi
    chmod 0755 "$MOTD_PENDING"
elif ! mountpoint -q /mnt/nvme_pgdata 2>/dev/null && [[ -d /etc/update-motd.d ]]; then
    cat > "$MOTD_PENDING" <<'EOF'
#!/usr/bin/env bash
cat <<'BANNER'

======================================================================
 BrakerBox Appliance — First-Boot Payload Setup Pending
   1. Change the default password if still active:
        passwd
   2. Initialize your dedicated 4Kn NVMe payload drive (PG18 + NFS +
      fresh PigeonCoop DB/MQTT secrets):
        sudo brakerrak init-payload
   3. Verify Day-1 Operational Readiness:
        sudo brakerrak ort --stage day1-post-forge
======================================================================

BANNER
EOF
    chmod 0755 "$MOTD_PENDING"
fi

# 5. Record first-boot completion stamp atomically
{
    printf 'completed_utc=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf 'machine_id=%s\n' "$(cat /etc/machine-id 2>/dev/null || echo unknown)"
    printf 'root_source=%s\n' "$(findmnt -no SOURCE / 2>/dev/null || echo unknown)"
} > "${STAMP_FILE}.tmp"
chmod 0644 "${STAMP_FILE}.tmp"
mv -f "${STAMP_FILE}.tmp" "$STAMP_FILE"

log_fb "First-boot initialization complete."
