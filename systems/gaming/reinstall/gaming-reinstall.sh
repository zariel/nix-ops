# Back up the old gaming system and reinstall it onto Btrfs, from the installer
# image. See systems/gaming/REINSTALL.md.

# The ext4 root of the system being replaced.
old_root_device=/dev/disk/by-uuid/9240c0a4-0281-44ae-98a0-ab520f1b5892
old_root=/mnt/old-root
archives_dir=$nas_mountpoint/archives

usage() {
    cat <<'HELP'
Usage:
  gaming-reinstall backup         Back up the old system to the NAS and verify it.
  gaming-reinstall install [RUN]  Erase the disk, install the prepared system and restore RUN.

RUN defaults to the newest backup attempt and must have passed verification.
HELP
}

tar_flags=(--numeric-owner --acls --xattrs --xattrs-include='*' --blocking-factor=2048)

# Archive members, relative to the old root. The system archive holds the
# state a fresh install would otherwise regenerate differently: the SSH host
# key that decrypts the SOPS secrets, the machine ID behind the bond's MAC
# address, the user and group ID maps in /var/lib/nixos, and /etc/shadow,
# whose passwords activation keeps for users without a declared one.
home_paths=(./home)
steam_paths=(./srv/steam-library)
system_paths=(./root ./etc/shadow ./etc/machine-id ./etc/ssh/ssh_host_ed25519_key ./etc/ssh/ssh_host_ed25519_key.pub ./var/lib/nixos)
optional_system_paths=(./var/lib/libvirt ./var/lib/qemu ./var/lib/swtpm-localca ./var/lib/bluetooth ./var/lib/containers)

source_manifest() {
    # Include ctime to detect changes to inode metadata and replaced files.
    # The fixed fields contain no spaces, and the pathname can contain any byte except NUL.
    find "$@" -regextype posix-extended -xdev \
        \( -regex '\./home/[^/]+/(\.cache|\.local/cache)' -o -path './root/.cache' \) -prune -o \
        ! -type s -printf '%D:%i:%y:%m:%U:%G:%n:%s:%T@:%C@ %p\0' | sort -z
}

make_archive() {
    local name=$1
    shift
    local archive=$run/$name.tar
    local work=$scratch/$name

    mkdir -- "$work"
    printf '[%s] Recording source paths\n' "$name"
    source_manifest "$@" > "$work/before"
    cut -z -d ' ' -f 2- "$work/before" | sort -zu > "$work/paths"

    printf '[%s] Writing and hashing archive\n' "$name"
    tar "${tar_flags[@]}" --create --format=pax --sparse --hole-detection=seek \
        --no-recursion --null --files-from="$work/paths" --verbose --quoting-style=c \
        --file=- --index-file="$work/written" 2> "$run/$name.log" | \
        tee -- "$archive.partial" | sha256sum > "$work/write-hash"
    if [[ $(wc -l < "$work/written") -ne $(tr -cd '\000' < "$work/paths" | wc -c) ]]; then
        printf '[%s] Tar did not report writing every source path\n' "$name" >&2
        return 1
    fi
    sync -- "$archive.partial"
    mv -T -- "$archive.partial" "$archive"
}

verify_archive() {
    local name=$1
    shift
    local archive=$run/$name.tar
    local work=$scratch/$name
    local hash_pid digest
    local status=0

    printf '[%s] Comparing archive with source and hashing the read-back stream\n' "$name"
    mkfifo -- "$work/hash-input"
    sha256sum < "$work/hash-input" > "$work/hash" &
    hash_pid=$!
    # Read through the end-of-archive padding so the hash covers the entire file.
    if ! tee -- "$work/hash-input" < "$archive" | \
        tar "${tar_flags[@]}" --compare --ignore-zeros --verbose --quoting-style=c --file=- \
            > "$work/read" 2>> "$run/$name.log"; then
        status=1
    fi
    if ! wait "$hash_pid"; then
        status=1
    fi
    if (( status != 0 )); then
        # GNU tar also reports comparison failures on standard output.
        diff -u -- "$work/written" "$work/read" >> "$run/$name.log" || true
        printf '[%s] Archive differs from the source; see %s.log\n' "$name" "$run/$name" >&2
        return 1
    fi
    if ! cmp -s -- "$work/write-hash" "$work/hash"; then
        printf '[%s] Read-back checksum differs from the write stream\n' "$name" | tee -a "$run/$name.log" >&2
        return 1
    fi
    if ! cmp -s -- "$work/written" "$work/read"; then
        diff -u -- "$work/written" "$work/read" >> "$run/$name.log" || true
        printf '[%s] Archive member list differs from the write pass\n' "$name" >&2
        return 1
    fi

    source_manifest "$@" > "$work/after"
    if ! cmp -s -- "$work/before" "$work/after"; then
        comm -z -3 -- "$work/before" "$work/after" | tr '\000' '\n' > "$run/$name.changes"
        printf '[%s] Source paths or inode metadata changed during the run\n' "$name" >&2
        return 1
    fi

    read -r digest _ < "$work/hash"
    printf '%s  %s.tar\n' "$digest" "$name" > "$work/checksum"
    printf '[%s] Verified\n' "$name"
}

run_phase() {
    local action=$1 pid
    local failed=0
    local -a pids=()

    ( "$action" home "${home_paths[@]}" ) & pids+=("$!")
    ( "$action" steam "${steam_paths[@]}" ) & pids+=("$!")
    ( "$action" system "${system_paths[@]}" ) & pids+=("$!")
    for pid in "${pids[@]}"; do
        wait "$pid" || failed=1
    done
    if (( failed != 0 )); then
        printf 'Backup has not passed verification. Check logs and any .changes files in %s\n' "$run" >&2
    fi
    return "$failed"
}

backup() {
    local path superblock
    mount_nas
    mkdir -p -- "$archives_dir"
    run=$(mktemp -d "$archives_dir/run-$(date -u +%Y%m%dT%H%M%SZ.%N).XXXXXX")
    printf 'Backup directory %s\n' "$run"

    mkdir -p -- "$old_root"
    if mountpoint -q -- "$old_root"; then
        if [[ $(findmnt --noheadings --raw --mountpoint "$old_root" --output SOURCE) != "$(realpath -- "$old_root_device")" ]]; then
            printf 'Unexpected filesystem mounted at %s\n' "$old_root" >&2
            exit 1
        fi
        umount -- "$old_root"
    fi
    if findmnt --source "$(realpath -- "$old_root_device")" > /dev/null; then
        printf 'The old root must be offline before backup\n' >&2
        exit 1
    fi
    superblock=$(dumpe2fs -h "$old_root_device")
    if ! awk '
        /^Filesystem state:/ { clean = ($3 == "clean" && NF == 3) }
        /^Filesystem features:/ { features = 1; for (i = 3; i <= NF; i++) if ($i == "needs_recovery") recovery = 1 }
        END { exit !(clean && features && !recovery) }
    ' <<< "$superblock"; then
        printf 'The old ext4 filesystem needs recovery. Stop before backing up.\n' >&2
        exit 1
    fi
    # Even a read-only ext4 mount can replay the journal unless noload is set.
    mount -t ext4 -o ro,noload -- "$old_root_device" "$old_root"

    cd -- "$old_root"
    for path in "${home_paths[@]}" "${steam_paths[@]}" "${system_paths[@]}"; do
        if [[ ! -e $path ]]; then
            printf 'Required source is missing under %s: %s\n' "$old_root" "$path" >&2
            exit 1
        fi
    done
    for path in "${optional_system_paths[@]}"; do
        if [[ -d $path ]]; then
            system_paths+=("$path")
        fi
    done

    # The path lists and sort's temporary files run to several gigabytes, more
    # than the installer's RAM-backed root can be relied on to hold.
    scratch=$run/scratch
    mkdir -- "$scratch"
    trap 'rm -rf -- "$scratch"' EXIT
    export TMPDIR=$scratch
    run_phase make_archive
    drop_caches
    run_phase verify_archive

    cat -- "$scratch"/{home,steam,system}/checksum > "$run/SHA256SUMS"
    sync -- "$run/SHA256SUMS"
    date -Is > "$run/.VERIFIED.tmp"
    sync -- "$run/.VERIFIED.tmp"
    mv -T -- "$run/.VERIFIED.tmp" "$run/VERIFIED"
    sync -- "$run"
    cd /
    umount -- "$old_root"
    printf 'Verified backup %s\n' "$run"
}

# Make the next reads come from the NAS rather than this machine's page cache.
drop_caches() {
    sync
    echo 3 > /proc/sys/vm/drop_caches
}

latest_run() {
    local attempt latest=
    for attempt in "$archives_dir"/run-*; do
        [[ -d $attempt ]] && latest=$attempt
    done
    if [[ -z $latest ]]; then
        printf 'No backup attempt under %s\n' "$archives_dir" >&2
        return 1
    fi
    printf '%s\n' "$latest"
}

manifest_value() {
    local key=$1 name value
    while IFS='=' read -r name value; do
        if [[ $name == "$key" ]]; then
            printf '%s\n' "$value"
            return 0
        fi
    done < "$install_manifest"
    printf 'Missing %s in %s; run the prepare step on the old system\n' "$key" "$install_manifest" >&2
    return 1
}

extract_archive() {
    local archive=$1
    printf 'Extracting %s to /mnt\n' "$archive"
    tar --extract --file="$run/$archive" --directory=/mnt \
        --numeric-owner --same-owner --same-permissions --acls --xattrs --xattrs-include='*' \
        --delay-directory-restore
}

install_system() {
    local toplevel disko_script source_rev confirmation
    mount_nas
    if [[ -n $1 ]]; then
        run=$(realpath -e -- "$1")
    else
        run=$(latest_run)
    fi
    if [[ ! -f $run/VERIFIED || ! -f $run/SHA256SUMS ]]; then
        printf 'Choose a backup run with VERIFIED and SHA256SUMS: %s\n' "$run" >&2
        exit 1
    fi
    toplevel=$(manifest_value toplevel)
    disko_script=$(manifest_value disko_script)
    source_rev=$(manifest_value source_rev)
    if mountpoint -q -- "$old_root"; then
        umount -- "$old_root"
    fi

    printf 'Checking the archive checksums in %s before erasing anything\n' "$run"
    drop_caches
    # Match the manifest writer's order so an incomplete manifest cannot skip an archive.
    (cd -- "$run" && sha256sum -- home.tar steam.tar system.tar | diff -u -- SHA256SUMS -)

    printf 'Verifying the prepared system and disk layout in the NAS cache\n'
    nix store verify --store "$nix_cache" --recursive --no-trust "$toplevel" "$disko_script"

    printf '\nBackup:  %s (verified %s)\nSystem:  %s\nSource:  %s\n\n' \
        "$run" "$(cat -- "$run/VERIFIED")" "$toplevel" "$source_rev"
    lsblk -o NAME,SIZE,MODEL,SERIAL,FSTYPE,MOUNTPOINTS
    printf '\nThis erases the Samsung NVMe with serial S46FNA0N900402.\n'
    read -r -p 'Type ERASE to continue: ' confirmation
    if [[ $confirmation != ERASE ]]; then
        printf 'Aborted; nothing was changed.\n' >&2
        exit 1
    fi

    # The new root's directories must be readable by users; disko, nix copy and
    # nixos-install create them with the umask. The ERASE prompt above is the
    # only confirmation: this disko script does not ask.
    umask 022
    nix copy --no-check-sigs --from "$nix_cache" "$disko_script"
    "$disko_script"
    if [[ $(findmnt --noheadings --raw --mountpoint /mnt --output FSTYPE) != btrfs ]]; then
        printf 'Disko did not mount the Btrfs root at /mnt\n' >&2
        exit 1
    fi

    # Restore the system state first, so activation keeps the old user and group
    # IDs and SOPS finds the host key.
    extract_archive system.tar
    ssh-keygen -lf /mnt/etc/ssh/ssh_host_ed25519_key.pub

    printf 'Copying the system to /mnt\n'
    nix copy --no-check-sigs --from "$nix_cache" --to 'local?root=/mnt' "$toplevel"
    nixos-install --root /mnt --system "$toplevel" --no-root-passwd --no-channel-copy

    extract_archive home.tar
    extract_archive steam.tar
    sync -f -- /mnt /mnt/home /mnt/srv/steam-library
    printf '\nReinstall finished. Remove the USB stick and run: reboot\n'
}

case ${1:-} in
    backup)
        [[ $# -eq 1 ]] || { usage >&2; exit 2; }
        require_root "$@"
        backup
        ;;
    install)
        [[ $# -le 2 ]] || { usage >&2; exit 2; }
        require_root "$@"
        install_system "${2:-}"
        ;;
    --help|-h)
        usage
        ;;
    *)
        usage >&2
        exit 2
        ;;
esac
