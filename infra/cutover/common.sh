#!/usr/bin/env bash
# Set up a cutover step and provide the shared SSH and verification functions.
#
# Inputs
#   Source this file from a script in a prepared, private kit.
#
# Outputs
#   Changes to the kit directory, sets the tool path and host key file,
#   and holds the kit lock until the calling script exits.

set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")"

fail() {
    echo "$*" >&2
    exit 1
}

[[ -f prepared && $(stat -c %u:%a .) == "$UID:700" ]] ||
    fail 'Run 00-prepare first. Use the private kit directory.'
export PATH="$PWD/tools/bin:$PATH"

exec 9> lock
flock -n 9 || fail 'Another cutover step is running.'

oob=10.1.254.50

confirm() {
    local answer

    read -r -p "Type '$1' to continue: " answer < /dev/tty
    [[ $answer == "$1" ]] || fail 'Cancelled'
}

vyos() {
    ssh -o BatchMode=yes -o StrictHostKeyChecking=yes vyos@gateway "$@"
}

gateway() {
    ssh -o BatchMode=yes -o StrictHostKeyChecking=yes \
        -o UserKnownHostsFile="$PWD/gateway.hosts" \
        -o HostKeyAlgorithms=ssh-ed25519 "chris@$oob" "$@"
}

backup_vips() {
    local addresses vip

    addresses=$(
        ssh -o BatchMode=yes -o StrictHostKeyChecking=yes chris@10.254.254.2 \
            'systemctl is-active --quiet keepalived && ip -o -4 addr'
    )

    for vip in 10.1.2.1/24 10.1.1.1/24; do
        if [[ $1 == master ]]; then
            [[ $addresses == *" $vip "* ]] || fail "Backup lacks $vip"
        else
            [[ $addresses != *" $vip "* ]] || fail "Backup already holds $vip"
        fi
    done
}

static_dns() {
    local server name result

    for server in 10.254.53.{0,2,4} 10.254.253.53; do
        for name in gateway-ntp gateway-dhcp-dns; do
            result=$(dig +short "@$server" "$name.cbannister.casa" A)
            [[ $result =~ ^10\.5\.0\.[0-9]+$ ]] ||
                fail "Unexpected $name answer from $server"
            echo "$server $name $result"
        done
    done
}
