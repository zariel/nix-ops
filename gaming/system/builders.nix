{ config, ... }:
{
  nix = {
    # Local builds run while the desktop is in use, so they yield to it for
    # both CPU and disk.
    daemonCPUSchedPolicy = "idle";
    daemonIOSchedClass = "idle";

    distributedBuilds = true;
    buildMachines = [
      {
        hostName = "builder.cbannister.casa";
        system = "x86_64-linux";
        sshUser = "nix-remote-builder";
        sshKey = "/var/lib/nix-remote-builder/id_ed25519";
        # Nix expects base64 of the complete OpenSSH public key, including its type.
        publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSUdIY0NwaVJDL3RrR09JeEFNNGJTamlhc0FJRnp4VGo5aUR4aHN4by9rTks=";
        protocol = "ssh";
        maxJobs = 2; # Match the builder's concurrency budget for 16 GiB RAM.
        speedFactor = 8;
        supportedFeatures = [
          "nixos-test"
          "benchmark"
          "big-parallel"
          "kvm"
        ];
      }
    ];

    settings = {
      # Keep derivation concurrency moderate, but let large local builds such as
      # the kernel use the CPU instead of compiling with only a few jobs.
      max-jobs = 4;
      cores = 0;
      builders-use-substitutes = true;
      extra-sandbox-paths = [ config.programs.ccache.cacheDir ];
    };
  };

  # programs.ccache = {
  #   enable = true;
  #   packageNames = [ "linux_latest" ];
  #   trace = false;
  # };

  sops.secrets.nix-remote-builder-key = {
    sopsFile = ../../secrets/nix-remote-builder.yaml;
    key = "nix_remote_builder_private_key";
    path = "/var/lib/nix-remote-builder/id_ed25519";
    owner = "root";
    group = "root";
    mode = "0400";
  };
}
