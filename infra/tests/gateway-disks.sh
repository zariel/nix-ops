#!/usr/bin/env bash
# Run from the repository root. Only regular files in a fresh directory are
# attached. Each failure case uses an independent copy of the installed pair.
set -euo pipefail
vm=$(nix build ./infra#gateway-disks --no-link --print-out-paths)
work=$(mktemp -d)
echo "Disk lab: $work"
cd "$work"
# Never attach a host device, even if the real Intel drives are connected.
trap 'rm -f -- "$work/a.raw" "$work/b.raw"' EXIT
attach() {
    local id=$1 serial=$2 port=$3
    disks+=(-drive "if=none,id=$id,file=$work/$id.raw,format=raw,discard=unmap"
        -device "ide-hd,bus=sata.$port,drive=$id,model=INTEL SSDSC2BB240G6,serial=$serial")
}
select_disks() {
    disks=()
    if [[ $1 != b ]]; then attach a PHWA61830147240AGN 0; fi
    if [[ $1 != a ]]; then attach b PHWA61830145240AGN 1; fi
}
select_disks both
truncate -s 240057409536 a.raw b.raw
timeout 240 "$vm/bin/run-disk-lab-vm" -device ich9-ahci,id=sata "${disks[@]}" >install.log 2>&1
grep '^GATEWAY-INSTALLED' install.log
for mode in both a b; do
    echo "UEFI boot with $mode"
    select_disks "$mode"
    cp "$vm/OVMF_VARS.fd" vars.fd
    chmod u+w vars.fd
    timeout 150 "$vm/qemu-system-x86_64" -enable-kvm -cpu host -m 4096 -smp 4 -nic none -display none -serial stdio -no-reboot \
        -drive "if=pflash,format=raw,readonly=on,file=$vm/OVMF_CODE.fd" \
        -drive if=pflash,format=raw,file=vars.fd -device ich9-ahci,id=sata -snapshot "${disks[@]}" >"$mode.log" 2>&1
    if [[ $mode != b ]]; then grep -E '^ESP ready /boot[[:space:]]*$' "$mode.log"; fi
    if [[ $mode != a ]]; then grep '^ESP ready /boot-alt' "$mode.log"; fi
    if [[ $mode == both ]]; then
        [[ $(grep -c 'devid .*path /dev/' "$mode.log") == 12 ]]
    else
        [[ $(grep -c 'devid .*MISSING' "$mode.log") == 6 ]]
    fi
    grep '^GATEWAY-DISKS-PASS' "$mode.log"
done
