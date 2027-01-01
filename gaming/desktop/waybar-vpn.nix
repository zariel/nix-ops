{ pkgs }:
pkgs.writeShellApplication {
  name = "waybar-vpn";
  runtimeInputs = [
    pkgs.fuzzel
    pkgs.jq
    pkgs.libnotify
  ];
  text = ''
    rows=()
    actions=()
    profiles=()
    active=()
    class=disabled
    tooltip="WireGuard"

    states=$(vpn list) || states=""
    while read -r profile state; do
      [[ -n $profile ]] || continue
      tooltip+=$'\n'"$profile: $state"
      case "$state" in
        active)
          active+=("$profile")
          action=stop
          [[ $class != disabled ]] || class=enabled
          ;;
        inactive) action=start ;;
        failed) action=start; class=failed ;;
        activating|deactivating|reloading)
          [[ $class == failed ]] || class=pending
          continue
          ;;
        *) class=failed; continue ;;
      esac
      rows+=("''${action^} $profile  ($state)")
      actions+=("$action")
      profiles+=("$profile")
    done <<< "$states"

    if [[ $1 == menu ]]; then
      if (( ''${#rows[@]} == 0 )); then
        notify-send WireGuard "$tooltip"
        exit 0
      fi
      index=$(printf '%s\n' "''${rows[@]}" |
        fuzzel --dmenu --index --only-match --no-sort --minimal-lines --prompt='WireGuard  ') || exit 0

      # Keep the displayed action even if the service changes while the menu is open.
      action=''${actions[index]}
      profile=''${profiles[index]}
      if ! vpn "$action" "$profile"; then
        notify-send -u critical WireGuard "Failed to $action $profile"
        exit 1
      fi
      exit 0
    fi

    label="''${active[*]}"
    case "$class" in
      disabled) label=off ;;
      pending) label="''${label:+$label }…" ;;
      failed) label="''${label:+$label }!" ;;
    esac
    [[ -n $states ]] || { label=unavailable; class=failed; }
    jq -cn --arg text "VPN $label" --arg class "$class" --arg tooltip "$tooltip" \
      '{text: $text, class: $class, tooltip: $tooltip}'
  '';
}
