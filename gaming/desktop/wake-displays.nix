{
  writeShellApplication,
  coreutils,
  libdrm,
  niri,
  systemd,
  gnused,
}:
let
  outputs = import ./outputs.nix;
in
writeShellApplication {
  name = "wake-displays";
  runtimeInputs = [
    coreutils
    libdrm
    niri
    systemd
    gnused
  ];
  text = ''
    gpu=0000:03:00.0

    # The KVM can stay connected while the primary display is missing.
    display_connected() {
      local status
      for status in /sys/bus/pci/devices/"$gpu"/drm/card*/card*-${outputs.primary}/status; do
        if [[ -r "$status" && $(< "$status") == connected ]]; then
          return 0
        fi
      done
      return 1
    }

    # Opening the DRM card resumes amdgpu and queries its connectors.
    probe_displays() {
      timeout -k 2s 10s modetest -M amdgpu -D "pci:$gpu" -c > /dev/null
    }

    case "''${1-}" in
      --wait-for-display)
        delay=2
        until display_connected; do
          probe_displays || echo "Display probe failed, retrying" >&2
          if display_connected; then
            break
          fi
          sleep "$delay"
          delay=$((delay < 8 ? delay * 2 : 15))
        done
        exit 0
        ;;
      --if-disconnected)
        if display_connected; then
          exit 0
        fi
        ;;
      "") ;;
      *)
        echo "usage: wake-displays [--if-disconnected|--wait-for-display]" >&2
        exit 2
        ;;
    esac

    probe_displays

    # Also work from SSH, where the compositor's environment is not inherited.
    if [[ -z ''${NIRI_SOCKET-} ]]; then
      NIRI_SOCKET=$(systemctl --user show-environment | sed -n 's/^NIRI_SOCKET=//p')
      export NIRI_SOCKET
    fi
    if [[ -S ''${NIRI_SOCKET-} ]]; then
      niri msg action power-on-monitors
    fi
  '';
}
