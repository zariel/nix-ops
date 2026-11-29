{ lib, ... }:
{
  imports = [ ./disk-config.nix ];
  nixpkgs.hostPlatform = lib.mkDefault "x86_64-linux";
  boot.initrd.availableKernelModules = [
    "ahci"
    "xhci_pci"
    "ehci_pci"
    "usb_storage"
    "sd_mod"
  ];
  # Load every NIC driver in the initrd, so each interface already exists when
  # stage 2's udev applies the .link renames and networkd starts: mlx4 for the
  # LAN bond, igb for wan0 and spare0, e1000e for rescue0. None loads firmware
  # files; ConnectX-3 firmware lives in the card's flash.
  boot.initrd.kernelModules = [
    "mlx4_en"
    "igb"
    "e1000e"
  ];
  # The initrd applies current microcode at boot instead of the BIOS's.
  hardware.cpu.intel.updateMicrocode = true;
  # The chipset's TCO watchdog (iTCO_wdt) reboots the gateway if the kernel or
  # PID 1 stops servicing it, or if shutdown hangs, so a hard hang recovers
  # without anyone at the console.
  systemd.settings.Manager = {
    RuntimeWatchdogSec = "30s";
    RebootWatchdogSec = "10min";
  };
  # A panic or oops reboots after 10 s rather than leaving a hung or
  # half-working kernel routing traffic; netconsole and pstore keep its log.
  boot.kernel.sysctl = {
    "kernel.panic" = 10;
    "kernel.panic_on_oops" = 1;
  };
  # A generation that fails to reach boot-complete.target within three boots
  # falls back to the previous one. A boot counts only once the firewall loads.
  boot.loader.systemd-boot.bootCounting.enable = true;
  systemd.targets.boot-complete = {
    requisite = [ "nftables.service" ];
    after = [ "nftables.service" ];
  };
  # The menu's editor would let the console boot init=/bin/sh without the root
  # password; choosing an older generation needs no editor.
  boot.loader.systemd-boot.editor = false;
  # The single SSD's SMART warnings reach the journal and so the log collector.
  services.smartd.enable = true;
  boot.kernelModules = [
    "bonding"
    "8021q"
    "wireguard"
    "ifb"
    "sch_cake"
  ];
  # COM1 is the break-glass console on the OOB Avocent's port 2. The kernel and
  # a serial getty use it at 115200. tty0 stays last, so it is /dev/console:
  # PiKVM shows systemd's boot status and gets the initrd's emergency shell,
  # while COM1 shows kernel messages until the stage 2 getty starts.
  boot.kernelParams = [
    "console=ttyS0,115200"
    "console=tty0"
  ];
  # Log out idle shells after 15 minutes, so a console login left open on the
  # PiKVM or the Avocent does not stay logged in. Like VyOS's system login
  # timeout, this applies to every interactive bash, SSH included.
  programs.bash.interactiveShellInit = ''
    TMOUT=900
    readonly TMOUT
    export TMOUT
  '';
}
