# Run on the old gaming system before the reinstall. scripts.nix defines
# toplevel, disko_script and source_rev: the Btrfs system and its disk layout,
# built from this flake, which the installer image copies from the NAS.
if [[ $source_rev == *-dirty ]]; then
    printf "Commit the change first: the installed system must match a revision (%s)\n" "$source_rev" >&2
    exit 1
fi
require_root "$@"
mount_nas

printf 'Copying %s and its disk layout to the NAS cache\n' "$toplevel"
mkdir -p -- "$(dirname -- "$install_manifest")"
nix --extra-experimental-features nix-command copy \
    --to "$nix_cache?compression=zstd&parallel-compression=true" "$toplevel" "$disko_script"
nix --extra-experimental-features nix-command path-info \
    --store "$nix_cache" "$toplevel" "$disko_script" > /dev/null

# The installer reads this manifest as key=value lines; replace it in one rename.
cat > "$install_manifest.tmp" <<EOF
toplevel=$toplevel
disko_script=$disko_script
source_rev=$source_rev
EOF
sync -- "$install_manifest.tmp"
mv -T -- "$install_manifest.tmp" "$install_manifest"
sync -- "$(dirname -- "$install_manifest")"
printf 'Prepared the reinstall of %s (source %s)\n' "$toplevel" "$source_rev"
