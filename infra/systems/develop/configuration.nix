{
  config,
  lib,
  pkgs,
  ...
}:
let
  network = import ../../../lib/network.nix;
  deploymentKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDoKtllnbPNdFQrL0LLsYx6c0mFKdmbmr4bBOIqBqO1c chris@gaming";
in
{
  networking = {
    hostName = "develop";
    firewall.enable = false;
    useDHCP = false;
  };

  systemd.network = {
    enable = true;
    networks."10-lan" = {
      matchConfig.Name = "ens* enp* eth*";
      address = [ "10.1.2.199/24" ];
      gateway = [ "10.1.2.1" ];
      dns = [ network.dnsVip ];
      domains = [ "cbannister.casa" ];
    };
  };
  services.resolved.enable = true;

  boot.kernelParams = [
    "console=tty0"
    "console=ttyS0,115200n8"
    "mitigations=off"
  ];
  systemd.services."serial-getty@ttyS0".enable = true;

  services.qemuGuest.enable = true;
  services.openssh.settings = {
    PasswordAuthentication = false;
    KbdInteractiveAuthentication = false;
    PermitRootLogin = "prohibit-password";
  };

  zramSwap.enable = true;

  users.users.chris = {
    shell = pkgs.fish;
    # Terminal sessions and agents keep running between SSH logins.
    linger = true;
    extraGroups = [
      "libvirtd"
      "kvm"
    ];
    openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];
  };
  users.users.root.openssh.authorizedKeys.keys = lib.mkAfter [ deploymentKey ];

  # Remote terminal and agent tools ship prebuilt binaries.
  programs.nix-ld.enable = true;

  environment.systemPackages = with pkgs; [
    gh
    jujutsu
    ripgrep
    tmux
  ];

  virtualisation = {
    libvirtd = {
      enable = true;
      qemu = {
        package = pkgs.qemu_kvm;
        runAsRoot = true;
        swtpm.enable = true;
      };
      # Resuming a suspended Kubernetes node jumps its clock past leases and
      # certificate checks.
      onShutdown = "shutdown";
      onBoot = "ignore";
      parallelShutdown = 4;
      shutdownTimeout = 120;
    };

    # mkosi builds run in a container.
    podman = {
      enable = true;
      dockerCompat = true;
      defaultNetwork.settings.dns_enabled = true;
    };
  };

  # Katl's vmtest-run refuses to start without an active default network and
  # storage pool. NixOS defines the network without activating it, and defines
  # no pool.
  systemd.services.libvirt-defaults = {
    description = "Activate the default libvirt network and storage pool";
    wantedBy = [ "multi-user.target" ];
    requires = [ "libvirtd.service" ];
    after = [ "libvirtd.service" ];
    path = [ config.virtualisation.libvirtd.package ];
    environment.LIBVIRT_DEFAULT_URI = "qemu:///system";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      active() {
        virsh "$1-list" --name | grep -qx default
      }

      virsh net-autostart default
      active net || virsh net-start default

      mkdir -p /var/lib/libvirt/images
      virsh pool-info default >/dev/null 2>&1 ||
        virsh pool-define-as default dir --target /var/lib/libvirt/images
      virsh pool-autostart default
      active pool || virsh pool-start default
    '';
  };
}
