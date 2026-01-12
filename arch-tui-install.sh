#!/bin/env bash
set -euo pipefail

### ================================
###  CONFIGURATION
### ================================
DISK="/dev/sda"          # CHANGE THIS
HOSTNAME="archlinux"
USERNAME="user"

EFI_SIZE="512M"
ROOT_FS="ext4"           # ext4, btrfs, xfs, etc.

### ================================
###  CHECKS
### ================================
if [[ $EUID -ne 0 ]]; then
    echo "Run as root"
    exit 1
fi

if [[ ! -b "$DISK" ]]; then
    echo "Disk $DISK not found"
    exit 1
fi

### ================================
###  PARTITIONING
### ================================
echo "Creating GPT partition table on $DISK"
parted -s "$DISK" mklabel gpt

echo "Creating EFI partition"
parted -s "$DISK" mkpart ESP fat32 1MiB "$EFI_SIZE"
parted -s "$DISK" set 1 esp on

echo "Creating root partition"
parted -s "$DISK" mkpart primary "$EFI_SIZE" 100%

EFI_PART="${DISK}1"
ROOT_PART="${DISK}2"

### ================================
###  FORMATTING
### ================================
echo "Formatting EFI partition"
mkfs.fat -F32 "$EFI_PART"

echo "Formatting root partition as $ROOT_FS"
mkfs."$ROOT_FS" "$ROOT_PART"

### ================================
###  MOUNTING
### ================================
echo "Mounting root partition"
mount "$ROOT_PART" /mnt

echo "Creating and mounting EFI directory"
mkdir -p /mnt/boot
mount "$EFI_PART" /mnt/boot

### ================================
###  BASE INSTALL
### ================================
echo "Updating mirrors"
reflector --latest 20 --sort rate --save /etc/pacman.d/mirrorlist

echo "Installing base system"
pacstrap /mnt base linux linux-firmware vim networkmanager

### ================================
###  FSTAB
### ================================
echo "Generating fstab"
genfstab -U /mnt >> /mnt/etc/fstab

### ================================
###  CHROOT CONFIG
### ================================
arch-chroot /mnt /bin/bash <<EOF
echo "$HOSTNAME" > /etc/hostname

ln -sf /usr/share/zoneinfo/US/Central /etc/localtime
hwclock --systohc

sed -i 's/#en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen

systemctl enable NetworkManager

echo "Set root password:"
passwd

useradd -m -G wheel "$USERNAME"
echo "Set password for $USERNAME:"
passwd "$USERNAME"

sed -i 's/# %wheel ALL=(ALL) ALL/%wheel ALL=(ALL) ALL/' /etc/sudoers
EOF

echo "Installation complete. You can reboot now."
