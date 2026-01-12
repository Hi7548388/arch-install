#!/usr/bin/env bash
set -euo pipefail

# Arch "the Arch way" TUI installer
# Requires: archiso environment, pacstrap, dialog (optional but recommended)

### ================================
###  HELPERS
### ================================
have_dialog=false
if command -v dialog >/dev/null 2>&1; then
    have_dialog=true
fi

ask() {
    local prompt="$1"
    local __resultvar="$2"
    local default="${3:-}"

    if $have_dialog; then
        local tmp
        tmp=$(mktemp)
        dialog --inputbox "$prompt" 10 60 "$default" 2>"$tmp" || { rm -f "$tmp"; exit 1; }
        local val
        val=$(<"$tmp")
        rm -f "$tmp"
        eval "$__resultvar=\"\$val\""
    else
        read -rp "$prompt [${default}]: " val
        val="${val:-$default}"
        eval "$__resultvar=\"\$val\""
    fi
}

choose() {
    local prompt="$1"
    local __resultvar="$2"
    shift 2
    local options=("$@")

    if $have_dialog; then
        local tmp
        tmp=$(mktemp)
        dialog --menu "$prompt" 15 60 6 "${options[@]}" 2>"$tmp" || { rm -f "$tmp"; exit 1; }
        local val
        val=$(<"$tmp")
        rm -f "$tmp"
        eval "$__resultvar=\"\$val\""
    else
        echo "$prompt"
        local i=1
        for opt in "${options[@]}"; do
            echo "  $i) $opt"
            ((i++))
        done
        local choice
        read -rp "Choose [1-${#options[@]}]: " choice
        local idx=$((choice-1))
        eval "$__resultvar=\"${options[$idx]}\""
    fi
}

msg() {
    local text="$1"
    if $have_dialog; then
        dialog --msgbox "$text" 10 60
    else
        echo -e "\n$text\n"
    fi
}

confirm() {
    local prompt="$1"
    if $have_dialog; then
        dialog --yesno "$prompt" 10 60
        return $?
    else
        read -rp "$prompt [y/N]: " ans
        [[ "$ans" == "y" || "$ans" == "Y" ]]
    fi
}

### ================================
###  PRE-FLIGHT
### ================================
if [[ $EUID -ne 0 ]]; then
    echo "Run this script as root."
    exit 1
fi

if ! ping -c1 archlinux.org >/dev/null 2>&1; then
    msg "Warning: No network connectivity detected. Make sure you're online before continuing."
fi

### ================================
###  DISK SELECTION
### ================================
mapfile -t disks < <(lsblk -dno NAME,SIZE,TYPE | awk '$3=="disk"{print "/dev/"$1" ("$2")"}')

if ((${#disks[@]} == 0)); then
    msg "No disks found."
    exit 1
fi

choose "Select target disk (WILL BE ERASED):" DISK "${disks[@]}"
DISK="${DISK%% *}"   # strip size info

confirm "This will ERASE ALL DATA on $DISK. Continue?" || exit 1

### ================================
###  BASIC CONFIG
### ================================
ask "Hostname" HOSTNAME "archlinux"
ask "Username" USERNAME "user"
ask "Timezone (e.g. US/Central)" TIMEZONE "US/Central"

choose "Filesystem for root partition" ROOT_FS \
    "ext4" "btrfs" "xfs"

choose "Create swap?" SWAP_CHOICE \
    "yes" "no"

if [[ "$SWAP_CHOICE" == "yes" ]]; then
    ask "Swap size (e.g. 4G)" SWAP_SIZE "4G"
fi

choose "Install bootloader" BOOTLOADER \
    "systemd-boot" "grub"

choose "Desktop environment (optional)" DESKTOP_ENV \
    "none" "gnome" "plasma" "xfce"

### ================================
###  PARTITIONING
### ================================
msg "Partitioning $DISK with GPT: EFI + root${SWAP_CHOICE:+ + swap}."

# Wipe and create GPT
wipefs -a "$DISK"
sgdisk -Z "$DISK"
sgdisk -o "$DISK"

# EFI: 512M, then optional swap, then root
sgdisk -n1:0:+512M -t1:ef00 -c1:"EFI" "$DISK"

part_num=2
if [[ "$SWAP_CHOICE" == "yes" ]]; then
    sgdisk -n2:0:+"$SWAP_SIZE" -t2:8200 -c2:"SWAP" "$DISK"
    part_num=3
fi

sgdisk -n${part_num}:0:0 -t${part_num}:8300 -c${part_num}:"ROOT" "$DISK"

partprobe "$DISK"
sleep 2

EFI_PART="${DISK}1"
if [[ "$SWAP_CHOICE" == "yes" ]]; then
    SWAP_PART="${DISK}2"
    ROOT_PART="${DISK}3"
else
    ROOT_PART="${DISK}2"
fi

### ================================
###  FORMATTING
### ================================
msg "Formatting partitions."

mkfs.fat -F32 "$EFI_PART"

case "$ROOT_FS" in
    ext4) mkfs.ext4 -F "$ROOT_PART" ;;
    btrfs) mkfs.btrfs -f "$ROOT_PART" ;;
    xfs) mkfs.xfs -f "$ROOT_PART" ;;
esac

if [[ "$SWAP_CHOICE" == "yes" ]]; then
    mkswap "$SWAP_PART"
fi

### ================================
###  MOUNTING
### ================================
msg "Mounting filesystems."

mount "$ROOT_PART" /mnt

if [[ "$ROOT_FS" == "btrfs" ]]; then
    # Optional: simple subvolume layout
    btrfs subvolume create /mnt/@
    btrfs subvolume create /mnt/@home
    umount /mnt
    mount -o subvol=@ "$ROOT_PART" /mnt
    mkdir -p /mnt/home
    mount -o subvol=@home "$ROOT_PART" /mnt/home
fi

mkdir -p /mnt/boot
mount "$EFI_PART" /mnt/boot

if [[ "$SWAP_CHOICE" == "yes" ]]; then
    swapon "$SWAP_PART"
fi

### ================================
###  MIRRORS & BASE INSTALL
### ================================
msg "Updating mirrors (if reflector available) and installing base system."

if command -v reflector >/dev/null 2>&1; then
    reflector --latest 20 --sort rate --save /etc/pacman.d/mirrorlist || true
fi

pacstrap /mnt base linux linux-firmware vim networkmanager

### ================================
###  FSTAB
### ================================
genfstab -U /mnt >> /mnt/etc/fstab

### ================================
###  CHROOT CONFIG
### ================================
msg "Entering chroot to configure system."

arch-chroot /mnt /bin/bash <<EOF
set -e

echo "$HOSTNAME" > /etc/hostname

ln -sf /usr/share/zoneinfo/$TIMEZONE /etc/localtime || true
hwclock --systohc

sed -i 's/#en_US.UTF-8/en_US.UTF-8/' /etc/locale.gen
locale-gen
echo "LANG=en_US.UTF-8" > /etc/locale.conf

echo "127.0.0.1   localhost" > /etc/hosts
echo "::1         localhost" >> /etc/hosts
echo "127.0.1.1   $HOSTNAME.localdomain $HOSTNAME" >> /etc/hosts

systemctl enable NetworkManager

echo "Set root password:"
passwd

useradd -m -G wheel -s /bin/bash "$USERNAME"
echo "Set password for $USERNAME:"
passwd "$USERNAME"

sed -i 's/# %wheel ALL=(ALL) ALL/%wheel ALL=(ALL) ALL/' /etc/sudoers

# Bootloader
if [[ "$BOOTLOADER" == "systemd-boot" ]]; then
    bootctl install

    ROOT_UUID=\$(blkid -s UUID -o value "$ROOT_PART")
    cat >/boot/loader/loader.conf <<LOADER
default arch
timeout 3
editor no
LOADER

    cat >/boot/loader/entries/arch.conf <<ENTRY
title   Arch Linux
linux   /vmlinuz-linux
initrd  /initramfs-linux.img
options root=UUID=\$ROOT_UUID rw
ENTRY

elif [[ "$BOOTLOADER" == "grub" ]]; then
    pacman --noconfirm -S grub efibootmgr
    mkdir -p /boot/efi
    mount "$EFI_PART" /boot/efi || true
    grub-install --target=x86_64-efi --efi-directory=/boot --bootloader-id=GRUB
    grub-mkconfig -o /boot/grub/grub.cfg
fi

# Desktop environment
if [[ "$DESKTOP_ENV" != "none" ]]; then
    pacman --noconfirm -S xorg-server xorg-xinit

    if [[ "$DESKTOP_ENV" == "gnome" ]]; then
        pacman --noconfirm -S gnome gnome-shell-extensions
        systemctl enable gdm
    elif [[ "$DESKTOP_ENV" == "plasma" ]]; then
        pacman --noconfirm -S plasma kde-applications sddm
        systemctl enable sddm
    elif [[ "$DESKTOP_ENV" == "xfce" ]]; then
        pacman --noconfirm -S xfce4 xfce4-goodies lightdm lightdm-gtk-greeter
        systemctl enable lightdm
    fi
fi

EOF

msg "Installation complete. You can now:
1) run: umount -R /mnt
2) run: swapoff -a (if used)
3) reboot"


