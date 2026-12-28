{ config, pkgs, ... }:
{
  environment.systemPackages = with pkgs; [
    helix
    nil
    htop
    btop
    iotop
    lm_sensors
    openrgb
    pciutils
    linux-firmware
    file
    lsof
    usbutils
    fio
    nfs-utils
    libdrm
    libva-utils
    mpv
    xdg-utils
    shared-mime-info
    nvme-cli
    smartmontools
    config.boot.kernelPackages.cpupower
    config.boot.kernelPackages.turbostat
    caligula
    mstflint
    tcpdump
    wireshark-cli
    via
    vial
    # qmk
    qmk-udev-rules
    xwayland-satellite
    lxmenu-data
    # flint
    bluez

    qemu_kvm
    go
    libvirt
    virt-manager
    faugus-launcher
    ddcutil
  ];
}
