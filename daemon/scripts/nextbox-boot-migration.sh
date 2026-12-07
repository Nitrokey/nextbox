#!/bin/bash
# Migrate /boot to /boot/firmware and switch from raspberrypi-kernel to linux-image-rpi-v8
# This fixes updates done with a previous version of the debian update script that did not account for this before

set -eo pipefail
exec >> /var/log/nextbox-boot-migration.log 2>&1
trap 'echo "===== ERROR in line $LINENO: $BASH_COMMAND ====="' ERR

DONE=/var/lib/nextbox/boot-migration.done

echo "===== Starting boot migration on $(date -Iseconds) ====="

#disable package manager interactions
export DEBIAN_FRONTEND=noninteractive
export APT_LISTCHANGES_FRONTEND=none
export NEEDRESTART_SUSPEND=1
export UCF_FORCE_CONFFNEW=1

# retry network dependent apt-get calls, recovering an interrupted dpkg state between attempts
# 5 minute waits in between attempts
apt_retry() {
    local i
    for i in 1 2 3; do
        apt-get -o Acquire::Retries=3 "$@" && return 0
        echo "===== attempt $i failed: apt-get $* ====="
        sleep 300
        dpkg --force-confnew --configure -a || true
    done
    return 1
}

# only run the migration on debian 12 systems
if ! grep -qx 'VERSION_ID="12"' /etc/os-release; then
    echo "===== not Debian 12, skipping ====="
    exit 0
fi

# nothing to do when boot is already on /boot/firmware
if grep -qE '^[^#[:space:]]+[[:space:]]+/boot/firmware[[:space:]]' /etc/fstab; then
    echo "===== system already migrated, nothing to do ====="
    mkdir -p "$(dirname "$DONE")"
    touch "$DONE"
    exit 0
fi

# update package list
echo "===== updating package lists ====="
dpkg --force-confnew --configure -a || true
apt_retry -o APT::Update::Error-Mode=any update

echo "===== moving boot partition to /boot/firmware ====="

if mountpoint -q /boot; then umount /boot; fi
if ! mountpoint -q /boot/firmware && [ -n "$(ls -A /boot/firmware 2>/dev/null)" ]; then
    mv /boot/firmware "/boot/firmware.rootfs-old-$(date +%s)"
fi
mkdir -p /boot/firmware
sed -E -i 's|^([^#[:space:]]+[[:space:]]+)/boot([[:space:]])|\1/boot/firmware\2|' /etc/fstab
systemctl daemon-reload
if ! mountpoint -q /boot/firmware; then mount /boot/firmware; fi
mountpoint -q /boot/firmware

# Add new firmware and kernel
echo "===== installing new firmware and kernel ====="
apt_retry -o Dpkg::Options::="--force-confnew" install -y --reinstall raspi-firmware
apt_retry -o Dpkg::Options::="--force-confnew" install -y linux-image-rpi-v8 linux-headers-rpi-v8
# Purge old kernel as last step
apt-get purge -y raspberrypi-kernel || true

echo "===== cleanup ====="

apt-get -fuy autoremove || true

# set migration marker file
mkdir -p "$(dirname "$DONE")"
touch "$DONE"

#reboot
echo "===== migration finished: rebooting ====="
systemctl reboot
