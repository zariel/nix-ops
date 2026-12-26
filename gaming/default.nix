# Edit this configuration file to define what should be installed on
# your system.  Help is available in the configuration.nix(5) man page
# and in the NixOS manual (accessible by running ‘nixos-help’).

{
  config,
  pkgs,
  lib,
  proton-cachy,
  ...
}:

let
  gamemodeSteamCompat = import ./pkgs/gamemode-steam-compat.nix { inherit pkgs; };
  protonGeBin10 = pkgs.callPackage ./pkgs/proton-ge-bin-10.nix { };
  wakeDisplays = pkgs.callPackage ./pkgs/wake-displays.nix { };
  gpuProfile = pkgs.writeTextFile {
    name = "gpu-profile";
    destination = "/bin/gpu-profile";
    executable = true;
    text = "#!${pkgs.python3}/bin/python3 -I\n" + builtins.readFile ./radeon.py;
  };
  toml = pkgs.formats.toml { };
in
{
  imports = [
    # Include the results of the hardware scan.
    ./hardware-configuration.nix
    ./disk-config.nix
    ./fans.nix
    ./lavd.nix
    ./local-ai.nix
    ./network.nix
  ];

  # Bootloader.
  boot = {
    tmp.cleanOnBoot = true;

    loader = {
      systemd-boot.enable = true;
      efi.canTouchEfiVariables = true;
      timeout = 5;
    };

    plymouth = {
      enable = true;
    };

    consoleLogLevel = 3;
    kernelPackages = pkgs.linuxPackages_latest;
    kernelModules = [
      "nct6775"
      "vhost_vsock"
    ];
    kernelParams = [
      "split_lock_detect=off"
      # "amdgpu.freesync_video=1" # Enable FreeSync for video playback
      # "amdgpu.dc=1" # Explicitly enable Display Core (required for DSC)
      # "amdgpu.dc_log=1"  # Uncomment to enable verbose DC debug logging

      "quiet"
      "splash"
      "boot.shell_on_fail"
      "udev.log_priority=3"
      "rd.systemd.show_status=auto"
      # Keep the firmware/Plymouth framebuffer alive through the handoff to the
      # display manager where the AMD driver supports it.
      "amdgpu.seamless=1"
      "intel_iommu=on"
      "pcie_aspm.policy=powersupersave"

      # disable NVME power saving
      # "nvme_core.default_ps_max_latency_us=0"
    ];

    kernel.sysctl = {
      "vm.max_map_count" = 2147483642; # Required for many modern games
      "vm.swappiness" = 20; # Prefer RAM/file cache for gaming; still use zram under pressure
      "fs.file-max" = 524288; # Increase file descriptor limit
    };
    kernel.sysfs = {
      devices.system.cpu.intel_pstate.hwp_dynamic_boost = 1;
    };
  };

  hardware.cpu.intel.updateMicrocode = true;

  # Keep CPU governor/EPP management independent of the desktop session.
  services.power-profiles-daemon.enable = true;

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

  # Use latest kernel via the top-level package so programs.ccache can wrap it.
  # boot.kernelPackages = pkgs.linuxPackagesFor pkgs.linux_latest;

  # TP-Link UB600 / Realtek 8761BUV advertises as 37ad:0600, but kernels before
  # the upstream quirk bind it as generic btusb and skip Realtek firmware setup.
  # Upstream patch: https://www.spinics.net/lists/linux-bluetooth/msg129364.html
  # boot.kernelPatches = [
  #   {
  #     name = "tp-link-ub600-realtek-8761buv";
  #     patch = ./patches/tp-link-ub600-realtek-8761buv.patch;
  #   }
  # ];

  sops.secrets.nix-remote-builder-key = {
    sopsFile = ../secrets/nix-remote-builder.yaml;
    key = "nix_remote_builder_private_key";
    path = "/var/lib/nix-remote-builder/id_ed25519";
    owner = "root";
    group = "root";
    mode = "0400";
  };

  networking.hostName = "gaming"; # Define your hostname.

  networking.firewall.enable = false;

  # Set your time zone.
  time.timeZone = "Europe/London";

  # Select internationalisation properties.
  i18n.defaultLocale = "en_GB.UTF-8";

  i18n.extraLocaleSettings = {
    LC_ADDRESS = "en_GB.UTF-8";
    LC_IDENTIFICATION = "en_GB.UTF-8";
    LC_MEASUREMENT = "en_GB.UTF-8";
    LC_MONETARY = "en_GB.UTF-8";
    LC_NAME = "en_GB.UTF-8";
    LC_NUMERIC = "en_GB.UTF-8";
    LC_PAPER = "en_GB.UTF-8";
    LC_TELEPHONE = "en_GB.UTF-8";
    LC_TIME = "en_GB.UTF-8";
  };

  # Enable the X11 windowing system.
  # You can disable this if you're only using the Wayland session.
  services.xserver = {
    enable = true;
    videoDrivers = [ "amdgpu" ];
    # X11 VRR fallback configuration (Wayland has native VRR support)
    deviceSection = ''
      Option "VariableRefresh" "true"
      Option "TearFree" "false"
    '';
  };

  services.fstrim.enable = true;

  # disk-config.nix provides the disk-backed swapfile that hibernation needs.
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 60;
    priority = 100;
  };

  # Default normal interactive logins to Niri managed by UWSM.
  services.displayManager.defaultSession = "niri-uwsm";
  services.displayManager.sddm = {
    enable = true;
    wayland = {
      enable = true;
      # Work around the invisible greeter cursor with Weston (SDDM #2214).
      compositor = "kwin";
    };
    settings.General.GreeterEnvironment = "QT_WAYLAND_SHELL_INTEGRATION=layer-shell,QT_SCALE_FACTOR=1.25";
  };

  # A greeter started without a monitor can stay grey after the KVM returns.
  # Wait in the Type=simple main process so graphical.target can still start.
  systemd.services.display-manager.script = lib.mkBefore ''
    ${wakeDisplays}/bin/wake-displays --wait-for-display
  '';

  services.gnome.gnome-keyring.enable = true;
  catppuccin = {
    autoEnable = true;
    enable = true;
    flavor = "mocha";
    accent = "mauve";
    plymouth.enable = true;
    sddm = {
      enable = true;
      font = "JetBrainsMono Nerd Font";
    };
    tty.enable = true;
  };
  programs.niri.enable = true;
  programs.uwsm = {
    enable = true;
    waylandCompositors.niri = {
      prettyName = "Niri";
      comment = "Niri compositor managed by UWSM";
      binPath = "${pkgs.niri}/bin/niri-session";
    };
  };
  # Shells skip home-manager's session variables while this guard is set, so
  # exporting it into the session would keep login-time values in every new
  # terminal after a switch.
  environment.sessionVariables.UWSM_NEVER_EXPORT_VARNAMES = "__HM_SESS_VARS_SOURCED";
  programs.xwayland.enable = true;

  environment.etc."xdg/menus/niri-session-applications.menu".source =
    "${pkgs.lxmenu-data}/etc/xdg/menus/lxde-applications.menu";

  # Configure keymap in X11
  services.xserver.xkb = {
    layout = lib.mkForce "gb";
    variant = "";
    model = "pc105";
  };

  # Configure console keymap
  console.keyMap = lib.mkForce "uk";

  services.kmscon = {
    enable = true;
    useXkbConfig = true;
    config = {
      font-name = "JetBrainsMono Nerd Font";
      font-size = 24;
      sb-size = 10000;
    };
  };

  # Enable CUPS to print documents.
  services.printing.enable = true;
  hardware.printers = {
    ensurePrinters = [
      {
        name = "Brother_MFC_L2800DW";
        description = "Brother MFC-L2800DW";
        deviceUri = "ipp://printer.cbannister.casa/ipp/print";
        model = "everywhere";
        ppdOptions.PageSize = "A4";
      }
    ];
    ensureDefaultPrinter = "Brother_MFC_L2800DW";
  };

  # Enable sound with pipewire.
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  security.pam.services.hyprlock = { };

  services.fwupd.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
    # If you want to use JACK applications, uncomment this
    #jack.enable = true;

    # use the example session manager (no others are packaged yet so this is enabled by default,
    # no need to redefine it in your config for now)
    #media-session.enable = true;
  };

  # Enable touchpad support (enabled default in most desktopManager).
  # services.xserver.libinput.enable = true;

  # Define a user account. Don't forget to set a password with ‘passwd’.
  users.groups = {
    apps.gid = 568;
    shared.gid = 3005;
    # The Steam library archive stores numeric group IDs and ACLs.
    steam.gid = 982;
  };
  users.users.chris = {
    isNormalUser = true;
    description = "chris";
    extraGroups = [
      "networkmanager"
      "wheel"
      "gamemode"
      "shared"
      "apps"
      "steam"
      "video"
      "render"
      "kvm"
      "libvirtd"
      "dialout"
    ];
    shell = pkgs.fish;
    packages = with pkgs; [
      kdePackages.ark
      kdePackages.dolphin
      kdePackages.dolphin-plugins
      kdePackages.gwenview
      kdePackages.kate
      kdePackages.kalk
      kdePackages.kio-extras
      kdePackages.okular
      #  thunderbird
    ];
  };

  systemd.tmpfiles.rules = lib.mkAfter [
    "q /tmp 1777 root root 2d"
    "d /var/cache/ccache 0770 root nixbld -"
    "d /var/lib/libvirt/images 0711 root root -"
    "d /var/lib/nix-remote-builder 0700 root root -"
    "d /srv/steam-library 2775 root steam -"
    "d /srv/steam-library/steamapps 2775 root steam -"
    "a+ /srv/steam-library - - - - group:steam:rwx,default:group:steam:rwx,mask::rwx,default:mask::rwx"
    "a+ /srv/steam-library/steamapps - - - - group:steam:rwx,default:group:steam:rwx,mask::rwx,default:mask::rwx"
  ];

  programs.fish.enable = true;

  # Install firefox.
  programs.firefox = {
    enable = true;
    policies.HardwareAcceleration = true;
  };

  # Allow unfree packages
  nixpkgs.config.allowUnfree = true;

  # FIXME: Remove this local override after testing Ghostty's shared OpenGL draw target.
  nixpkgs.overlays = [
    (_final: prev: {
      ghostty =
        let
          src = builtins.fetchGit {
            url = "file:///home/chris/repos/ghostty";
            rev = "06cccfeb813f56a53b12c4806ad773c218c81346";
            allRefs = true;
          };
        in
        prev.callPackage "${src}/nix/package.nix" {
          optimize = "fast";
          revision = src.shortRev;
        };
    })
    # platformio-core pins marshmallow 3.26.1, which needs flit-core < 4, through
    # python3.override. Ignoring that override gives it the stock Python set.
    # FIXME: Remove once nixpkgs-unstable includes NixOS/nixpkgs#607168.
    (_final: prev: {
      platformio-core = prev.platformio-core.override {
        python3 = prev.python3 // {
          override = _: prev.python3;
        };
      };
    })
    # FIXME: Remove once nixpkgs-unstable includes NixOS/nixpkgs#607236.
    (_final: prev: {
      gnustep-base = prev.gnustep-base.overrideAttrs (old: {
        patches = old.patches ++ [
          (prev.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/bace6f54fd5fb882cb3adc79c87cc82d5c6d9c70.patch";
            hash = "sha256-+dYOpMulyB2A4O2yILrE0EhrerEmhmN1jY4xwgdxcYo=";
          })
          (prev.fetchpatch {
            url = "https://github.com/gnustep/libs-base/commit/4a61eee44f537e5f83f68d447c29a6e5b6e40fdc.patch";
            hash = "sha256-f3v4JxHnUnIoyfecXx4B051OKyWXLLpHrUZbP9N4WYI=";
          })
        ];
      });
    })
    # zmk-studio locks bluer 0.16.1, which relies on never-type fallback that
    # current rustc rejects. Patch the vendored crate with bluer's own fix.
    # FIXME: Remove once zmk-studio locks bluer 0.17.4 or later.
    (_final: prev: {
      zmk-studio = prev.zmk-studio.overrideAttrs (old: {
        postPatch = old.postPatch + ''
          patch -d "$cargoDepsCopy"/source-registry-0/bluer-0.16.1 -p1 < ${
            prev.fetchpatch {
              url = "https://github.com/bluez/bluer/commit/dc03776df95813cf9409320a41c7e8775690ccce.patch";
              relative = "bluer";
              hash = "sha256-iGDTs9bo4NNKl3Xx8wrJH+9m7hBamACPThUOJTc3Je4=";
            }
          }
        '';
      });
    })
  ];

  programs.steam = {
    enable = true;
    remotePlay.openFirewall = true;
    dedicatedServer.openFirewall = true;
    gamescopeSession.enable = true;
    package = pkgs.steam.override {
      # extraArgs = "-silent -pipewire";
      extraArgs = "-silent";
      extraEnv = {
        DRI_PRIME = "pci-0000_03_00_0";
        # LIBVA_DRIVER_NAME = "radeonsi";
        VKD3D_CONFIG = "descriptor_heap";
        PROTON_ENABLE_WAYLAND = 1;
        FOSSILIZE_DISABLE_RATE_LIMITER = 1;
      };
    };
    protontricks.enable = true;
    extraPackages = [ gamemodeSteamCompat ];
    extraCompatPackages = with pkgs; [
      proton-ge-bin
      protonGeBin10
      proton-cachy.packages.${pkgs.stdenv.hostPlatform.system}.proton-cachyos-x86_64-v3
    ];
  };

  programs.gamemode = {
    enable = true;
    package = gamemodeSteamCompat;
    settings = {
      general = {
        renice = 10;
        # Skip the Intel iGPU power heuristic on this discrete GPU system.
        igpu_power_threshold = 10000;
        ioprio = "off";
      };
      custom = {
        start = "${pkgs.libnotify}/bin/notify-send 'GameMode started'";
        end = "${pkgs.libnotify}/bin/notify-send 'GameMode ended'";
      };
    };
  };

  programs._1password.enable = true;
  programs._1password-gui = {
    enable = true;
    package = pkgs._1password-gui.overrideAttrs (old: {
      postInstall = (old.postInstall or "") + ''
        # These bundled helpers also need Nix's loader and library paths.
        interpreter="$(patchelf --print-interpreter "$out/share/1password/1password")"
        rpath="$(patchelf --print-rpath "$out/share/1password/1password")"
        for helper in chrome_crashpad_handler 1Password-Crash-Handler 1password-mcp chrome-sandbox; do
          patchelf --set-interpreter "$interpreter" "$out/share/1password/$helper"
          patchelf --set-rpath "$rpath" "$out/share/1password/$helper"
        done
      '';
    });
    # Certain features, including CLI integration and system authentication support,
    # require enabling PolKit integration on some desktop environments (e.g. Plasma).
    polkitPolicyOwners = [ "chris" ];
  };

  # Home Manager provides the session SSH agent.
  services.gnome.gcr-ssh-agent.enable = false;

  hardware.graphics = {
    enable = lib.mkDefault true;
    enable32Bit = lib.mkDefault true;
    extraPackages = with pkgs; [
      intel-media-driver
      intel-compute-runtime
      vpl-gpu-rt
    ];
  };

  hardware.amdgpu = {
    initrd.enable = lib.mkDefault true;
    overdrive = {
      enable = true;
      # Add only the OverDrive bit (0x4000) for the fan curve and clock profiles.
      ppfeaturemask = "0xfff7ffff";
    };
  };

  systemd.services.gpu-fan-curve = {
    description = "Set the ASUS RX 9070 XT hotspot fan curve";
    wantedBy = [ "multi-user.target" ];
    serviceConfig.Type = "oneshot";
    script = ''
      # amdgpu loads in the initrd. Match the board even if DRM numbering changes.
      for gpu in /sys/bus/pci/drivers/amdgpu/*:*; do
        [[ -e "$gpu/uevent" ]] || continue
        grep -qx 'PCI_SUBSYS_ID=1043:061A' "$gpu/uevent" || continue

        # Keep the fans spinning at the curve minimum between bursts of load.
        controls="$gpu/gpu_od/fan_ctrl"
        echo 0 > "$controls/fan_zero_rpm_enable"
        echo c > "$controls/fan_zero_rpm_enable"

        # Each point requires a separate sysfs write before the firmware commit.
        curve="$controls/fan_curve"
        for point in "0 50 30" "1 65 40" "2 75 55" "3 90 76" "4 98 100"; do
          echo "$point" > "$curve"
        done
        echo c > "$curve"
      done
    '';
  };

  systemd.services.gpu-profile = {
    description = "Set the ASUS RX 9070 XT boot profile";
    wantedBy = [ "multi-user.target" ];
    # The fan curve and clocks share the driver's OverDrive commit operation.
    after = [ "gpu-fan-curve.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      ExecStart = "${gpuProfile}/bin/gpu-profile 1325";
    };
  };

  boot.loader.systemd-boot.memtest86.enable = true;

  # Make Intel RAPL power usage readable for mangohud
  systemd.services.make-rapl-readable = {
    description = "Make Intel RAPL energy counter readable";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udev-settle.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.coreutils}/bin/chmod 444 /sys/class/powercap/intel-rapl:0/energy_uj";
      RemainAfterExit = true;
    };
  };

  # List packages installed in system profile. To search, run:
  # $ nix search wget
  environment.systemPackages = with pkgs; [
    gpuProfile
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
    # inputs.nixpkgs-gamma.legacyPackages.${pkgs.system}.gamma-launcher
    #  vim # Do not forget to add an editor to edit configuration.nix! The Nano editor is also installed by default.
    #  wget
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
  ];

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

  # libvirt places every guest under machine.slice through systemd-machined.
  # Test VMs share the machine with the desktop, so the slice gets a small
  # share of contended CPU and IO; idle capacity stays usable. MemoryHigh
  # leaves about half of the 31 GiB for the session and page cache, and
  # reclaims guest pages instead of killing guests.
  systemd.slices.machine.sliceConfig = {
    CPUWeight = 20;
    IOWeight = 20;
    MemoryHigh = "14G";
    # Under sustained memory pressure oomd kills a guest here before the
    # session. Only this slice and katl-dev.slice are oomd candidates.
    ManagedOOMMemoryPressure = "kill";
  };

  # Agent and build work started through claude-dev runs in this user slice, so
  # everything it spawns inherits the limits.
  systemd.user.slices.katl-dev = {
    description = "Katl development agents and builds";
    sliceConfig = {
      CPUWeight = 30;
      IOWeight = 30;
      MemoryHigh = "10G";
      ManagedOOMMemoryPressure = "kill";
    };
  };

  virtualisation.podman = {
    enable = true;
    dockerCompat = true;
    defaultNetwork.settings.dns_enabled = true;
  };

  services.udev.packages = with pkgs; [
    openrgb
    via
    vial
    qmk-udev-rules
    platformio-core.udev
  ];
  services.udev.extraRules = ''
    # Switching the KVM back reconnects its USB keyboard and mouse even when
    # the suspended GPU misses DisplayPort hotplug. Probe from the user session.
    ACTION=="add", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_BUS}=="usb", ENV{ID_INPUT_KEYBOARD}=="1", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="gaming-display-wake.service"
    ACTION=="add", SUBSYSTEM=="input", KERNEL=="event*", ENV{ID_BUS}=="usb", ENV{ID_INPUT_MOUSE}=="1", TAG+="systemd", ENV{SYSTEMD_USER_WANTS}+="gaming-display-wake.service"

    # The TP-Link UB600's Realtek controller can stop responding to LE scan
    # commands after runtime suspend, preventing bonded devices from reconnecting.
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="37ad", ATTR{idProduct}=="0600", TEST=="power/control", ATTR{power/control}="on"

    # Keep the power button as the primary wake source. The current logs show
    # S3/S4 wakes with broad PCIe/USB/RTC wake sources enabled.
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:01.0", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:01:00.0", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:14.0", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1a.0", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.0", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.2", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="pci", KERNEL=="0000:00:1c.4", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="platform", KERNEL=="rtc_cmos", ATTR{power/wakeup}="disabled"
    ACTION=="add", SUBSYSTEM=="platform", KERNEL=="ACPI000E:00", ATTR{power/wakeup}="disabled"
  '';

  # Keep broadly safe Vulkan defaults global. Proton renderer and upscaler
  # experiments are safer as per-title Steam launch options.
  environment.sessionVariables = {
    RADV_PERFTEST = "gpl,nggc"; # Enable GPL shader compilation and NGG culling
    AMD_VULKAN_ICD = "RADV"; # Use RADV driver
    PROTON_USE_NTSYNC = "1";
  };

  home-manager.backupFileExtension = "backup";

  boot.supportedFilesystems = [ "nfs" ];
  services.rpcbind.enable = true; # needed for NFS

  systemd.mounts = [
    {
      type = "nfs";
      mountConfig = {
        Options = "noatime,vers=4.2,nconnect=8,rsize=1048576,wsize=1048576";
      };
      what = "nas.cbannister.casa:/mnt/bighorse/arr";
      where = "/mnt/bighorse/arr";
    }
  ];

  systemd.automounts = [
    {
      wantedBy = [ "multi-user.target" ];
      automountConfig = {
        TimeoutIdleSec = "600";
      };
      where = "/mnt/bighorse/arr";
    }
  ];

  fonts.packages = with pkgs; [
    font-awesome
    nerd-fonts.jetbrains-mono
  ];

  # remove this once https://github.com/nix-community/home-manager/issues/9397
  # and move back to it being managed by home-manager
  environment.etc."codex/config.toml".source = toml.generate "codex-config.toml" {
    sandbox_mode = "workspace-write";
    sandbox_workspace_write = {
      network_access = true;
      writable_roots = [
        config.home-manager.users.chris.xdg.cacheHome
      ];
    };
    model_reasoning_effort = "high";
    plan_mode_reasoning_effort = "xhigh";
    model_reasoning_summary = "detailed";
    personality = "pragmatic";
    approvals_reviewer = "auto_review";

    mcp_servers = (import ./mcp-servers.nix { inherit lib pkgs; }).codex;

    features = {
      multi_agent = true;
      apps = false;
      # Clients attach to the systemd service without installing a separate daemon package.
      daemon_auto_start = false;
      memories = true;
    };
    tui.whimsy = false;
  };

  # Some programs need SUID wrappers, can be configured further or are
  # started in user sessions.
  # programs.mtr.enable = true;
  # programs.gnupg.agent = {
  #   enable = true;
  #   enableSSHSupport = true;
  # };

  # List services that you want to enable:

  # Enable the OpenSSH daemon.
  # services.openssh.enable = true;

  # Open ports in the firewall.
  # networking.firewall.allowedTCPPorts = [ ... ];
  # networking.firewall.allowedUDPPorts = [ ... ];
  # Or disable the firewall altogether.
  # networking.firewall.enable = false;

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "25.05"; # Did you read the comment?

}
