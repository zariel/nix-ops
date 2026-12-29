{ config, pkgs, ... }:
{
  virtualisation.libvirtd = {
    enable = true;
    qemu = {
      package = pkgs.qemu_kvm;
      swtpm.enable = true;
      runAsRoot = true;
    };
    # Development and test VMs (Katl nodes among them) must stop cleanly at host
    # shutdown. Resuming a suspended Kubernetes node jumps its clock past leases
    # and certificate checks, and serial suspends make shutdown time unbounded.
    onShutdown = "shutdown";
    onBoot = "ignore";
    parallelShutdown = 4;
    shutdownTimeout = 120;
  };

  programs.virt-manager.enable = true;

  systemd = {
    tmpfiles.rules = [ "d /var/lib/libvirt/images 0711 root root -" ];

    # Katl's vmtest-run refuses to start without an active default network and
    # storage pool. NixOS defines the network without activating it, and defines
    # no pool.
    services.libvirt-defaults = {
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

        virsh pool-info default >/dev/null 2>&1 ||
          virsh pool-define-as default dir --target /var/lib/libvirt/images
        virsh pool-autostart default
        active pool || virsh pool-start default
      '';
    };
  };
}
