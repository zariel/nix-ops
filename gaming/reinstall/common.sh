# Shared by the gaming reinstall scripts; scripts.nix prepends it to each one.
export LC_ALL=C
unset TAR_OPTIONS
umask 077

# The export accepts the gaming PC's address, 10.1.2.16, which network.nix
# gives both the installed system and the installer image.
nas_export=10.254.1.101:/mnt/bighorse/backups/gaming-reinstall
# Outside /mnt, where disko mounts the new root over anything beneath it.
nas_mountpoint=/run/gaming-reinstall
nix_cache=file://$nas_mountpoint/nix-cache
install_manifest=$nas_mountpoint/install/system

require_root() {
    if (( EUID != 0 )); then
        exec sudo -- "$0" "$@"
    fi
}

mount_nas() {
    local source
    source=$(findmnt --noheadings --raw --mountpoint "$nas_mountpoint" --output SOURCE || true)
    if [[ $source == "$nas_export" ]]; then
        return 0
    fi
    if [[ -n $source ]]; then
        printf '%s is mounted from %s, not %s\n' "$nas_mountpoint" "$source" "$nas_export" >&2
        return 1
    fi
    mkdir -p -- "$nas_mountpoint"
    if ! mount -t nfs -o vers=4.2,nosuid,nodev,noexec -- "$nas_export" "$nas_mountpoint"; then
        printf 'Cannot mount %s. Check the network with: ip -br addr; ip route get 10.254.1.101\n' "$nas_export" >&2
        return 1
    fi
}
