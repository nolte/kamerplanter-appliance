#!/usr/bin/env bash
# Checks the provisioning layer (spec/distribution-requirements/ D11, L9-L11,
# L17, L19): its place and its order among the layers of
# image/rootfs/usr/lib/kamerplanter/env.sh, the provisioning step
# (image/rootfs/usr/libexec/kamerplanter/provisioning) on fake cloud-init
# output, the configuration check (configure), the update tool and the
# maintenance window generator reading the same layers, and the ordering of
# the units. The scripts run as they ship, in a sandbox (lib/sandbox.sh);
# needs no root, no cloud-init and no VM.
#
# Usage: tests/unit/provisioning.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
image=$root/image/rootfs
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$image/usr/lib/kamerplanter/env.sh"
# shellcheck source=tests/unit/lib/sandbox.sh
. "$root/tests/unit/lib/sandbox.sh"
# shellcheck source=tests/unit/lib/search.sh
. "$root/tests/unit/lib/search.sh"
set +e

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

failures=0
expect() {  # expect NAME EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then
        printf 'ok    %s\n' "$1"
    else
        printf 'FAIL  %s\n      expected: %s\n      actual:   %s\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
has() { case $2 in *"$1"*) echo yes ;; *) echo no ;; esac; }  # has NEEDLE HAYSTACK

# --- the layers and the place of the provisioning layer (D11, L10) ---
expect "layers: defaults, provisioning file, provisioning map, secrets, user file" \
    "/usr/share/kamerplanter/kamerplanter.env /var/lib/kamerplanter/provisioning/provisioning.env /var/lib/kamerplanter/provisioning/settings.env /etc/kamerplanter/secrets.env /etc/kamerplanter/kamerplanter.env" \
    "${config_layers[*]}"
expect "the write_files target of L9" /var/lib/kamerplanter/provisioning/provisioning.env "${provisioning_file-}"
inside=none
for place in "${data_disk_places[@]}" "x /etc/kamerplanter" "x /run/kamerplanter" "x $data_disk_mount"; do
    read -r _ path <<<"$place"
    case ${provisioning_dir-}/ in "$path"/*) inside=$path ;; esac
done
expect "the provisioning layer lies on the system disk's /var, in no location a data disk binds over, nor in /etc/kamerplanter or /run/kamerplanter" \
    "yes|none" "$(case ${provisioning_dir-} in /var/lib/kamerplanter/?*) echo yes ;; *) echo no ;; esac)|$inside"
expect "tmpfiles creates the layer's directory root only" yes \
    "$(grep -Eq '^d /var/lib/kamerplanter/provisioning 0700 root root ' "$image/usr/lib/tmpfiles.d/"*.conf && echo yes)"

# --- the loader: precedence and the keys the layer never sets (L9, L11, L19) ---
lt=$work/loader
mkdir -p "$lt"
(
    provisioning_file=$lt/provisioning.env provisioning_settings=$lt/settings.env
    provisioning_layer=("$provisioning_file" "$provisioning_settings")
    printf 'A=default\nB=default\nDATA_DISK=\n' >"$lt/defaults"
    printf 'A=file\nB=file\nDATA_DISK=/dev/disk/by-id/virtio-x\n' >"${provisioning_file-}"
    printf 'A=map\nBACKUP_DISK_FORCE=1\n' >"$provisioning_settings"
    printf 'DATA_DISK=/dev/disk/by-id/virtio-u\n' >"$lt/user"
    load "$lt/defaults" "${provisioning_layer[@]}" "$lt/user"
    printf '%s|%s|%s|%s|%s|%s\n' "$(get A)" "$(get B)" "$(get DATA_DISK)" "$(get BACKUP_DISK_FORCE)" \
        "${cfg_from[A]##*/}" "${cfg_ignored[*]//$lt\//}"
) >"$lt/out"
expect "loader: the map wins over the file, naming keys of the layer dropped, the user file still names" \
    "map|file|/dev/disk/by-id/virtio-u||settings.env|DATA_DISK provisioning.env BACKUP_DISK_FORCE settings.env" "$(cat "$lt/out")"

# --- the configuration check as it ships (configure) ---
# configure_case NAME: a fresh sandbox in SB with the image's defaults; the
# layers are written by the caller, then run_configure runs it.
configure_case() {
    SB=$(mktemp -d "$work/configure.XXXXXX")
    sandbox_install "$SB" "$image" /usr/libexec/kamerplanter/configure /usr/lib/kamerplanter/env.sh
    mkdir -p "$SB/usr/share/kamerplanter" "$SB/etc/kamerplanter" "$SB/var/lib/kamerplanter/disks" \
        "$SB/var/lib/kamerplanter/pinned" "$SB/var/lib/kamerplanter/provisioning" "$SB/var/mnt/kamerplanter-data" \
        "$SB/var/lib/containers/storage/volumes/arangodb_data" "$SB/var/lib/containers/storage/volumes/valkey_data"
    cp "$image/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
}
prov_file() { printf '%s\n' "$@" >"$SB/var/lib/kamerplanter/provisioning/provisioning.env"; }
prov_map() { printf '%s\n' "$@" >"$SB/var/lib/kamerplanter/provisioning/settings.env"; }
user_file() { printf '%s\n' "$@" >"$SB/etc/kamerplanter/kamerplanter.env"; }
# address_stubs: uname and ip as configure reads the device's host name and
# addresses from them: TEST_HOST is the static host name (/etc/hostname, none
# when unset), TEST_TRANSIENT the one uname -n prints; TEST_V4 and TEST_V6 hold
# one global address of eth0 each per word, an IPv6 one with +FLAG for a flag
# such as temporary, and an address with @DEV one of the interface DEV;
# TEST_NO_IP makes ip fail without output.
# busctl is always a stub, so no case reaches an Avahi daemon of the machine
# the tests run on: TEST_MDNS is the name its Avahi announces (unset: no
# Avahi on the bus, every call fails), TEST_MDNS_STATE the state it answers,
# one word per GetState call, the last one repeating (default 2, running),
# and TEST_MDNS_FAIL a method whose call fails. Every call is appended to
# $SB/busctl.calls, every pause (sleep, a stub that returns at once) as
# "sleep N"; TEST_NO_BUSCTL leaves busctl undefined, for a PATH without it.
address_stubs() {
    # shellcheck disable=SC2329 # called by the scripts it is exported to
    uname() { printf '%s\n' "${TEST_TRANSIENT-${TEST_HOST-}}"; }
    rm -f -- "$SB/etc/hostname"
    if [ -n "${TEST_HOST+set}" ]; then printf '# static host name\n%s\n' "$TEST_HOST" >"$SB/etc/hostname"; fi
    # shellcheck disable=SC2329 # called by the scripts it is exported to
    ip() {
        local family a words dev
        [ -z "${TEST_NO_IP-}" ] || return 1
        case " $* " in *" -4 "*) family=inet words=${TEST_V4-} ;; *) family=inet6 words=${TEST_V6-} ;; esac
        for a in $words; do
            dev=eth0
            if [[ $a == *@* ]]; then dev=${a#*@} a=${a%%@*}; fi
            if [[ $a == *+* ]]; then
                printf '2: %s    %s %s/64 scope global %s dynamic\n' "$dev" "$family" "${a%%+*}" "${a#*+}"
            else
                printf '2: %s    %s %s/24 scope global dynamic noprefixroute %s\n' "$dev" "$family" "$a" "$dev"
            fi
        done
    }
    # shellcheck disable=SC2329 # called by the scripts it is exported to
    busctl() {
        local method=${!#} states n
        printf '%s\n' "$*" >>"$TEST_BUS_LOG"
        if [ -z "${TEST_MDNS+set}" ]; then
            echo "Call failed: The name org.freedesktop.Avahi was not provided by any .service files" >&2
            return 1
        fi
        if [ "$method" = "${TEST_MDNS_FAIL-}" ]; then
            echo "Call failed: Connection timed out" >&2
            return 1
        fi
        case $method in
        GetState)
            read -r -a states <<<"${TEST_MDNS_STATE-2}"
            n=$(grep -c 'GetState$' "$TEST_BUS_LOG")
            if [ "$n" -gt ${#states[@]} ]; then n=${#states[@]}; fi
            printf 'i %s\n' "${states[n - 1]}"
            ;;
        GetHostNameFqdn) printf 's "%s"\n' "$TEST_MDNS" ;;
        *) return 1 ;;
        esac
    }
    # shellcheck disable=SC2329 # called by the scripts it is exported to
    sleep() { printf 'sleep %s\n' "$*" >>"$TEST_BUS_LOG"; }
    TEST_BUS_LOG=$SB/busctl.calls
    : >"$TEST_BUS_LOG"
    export TEST_HOST TEST_TRANSIENT TEST_V4 TEST_V6 TEST_NO_IP TEST_MDNS TEST_MDNS_STATE TEST_MDNS_FAIL TEST_BUS_LOG
    export -f uname ip busctl sleep
    if [ -n "${TEST_NO_BUSCTL-}" ]; then unset -f busctl; fi
}
run_configure() {  # prints the exit status; the output is in $SB/out
    (
        MOUNTED=
        sandbox_mounts
        address_stubs
        bash "$SB/usr/libexec/kamerplanter/configure" >"$SB/out" 2>&1
        echo "$?"
    )
}
app() { sed -n "s/^$1=//p" "$SB/run/kamerplanter/app.env" 2>/dev/null; }  # app KEY: KEY as the services get it

configure_case
prov_map FRONTEND_URL=https://map.example.org KAMERPLANTER_MODE=full
expect "configure: a value of the map reaches the services" "0|https://map.example.org|full" \
    "$(run_configure)|$(app FRONTEND_URL)|$(app KAMERPLANTER_MODE)"

configure_case
prov_file FRONTEND_URL=https://file.example.org
expect "configure: a value only in the write_files file applies" "0|https://file.example.org" "$(run_configure)|$(app FRONTEND_URL)"

configure_case
prov_file FRONTEND_URL=https://file.example.org REGISTRATION_MODE=invite_only
prov_map FRONTEND_URL=https://map.example.org
expect "configure: for a key both set the map wins, the file's other keys stay" "0|https://map.example.org|invite_only" \
    "$(run_configure)|$(app FRONTEND_URL)|$(app REGISTRATION_MODE)"

configure_case
prov_file FRONTEND_URL=https://file.example.org REGISTRATION_MODE=invite_only
prov_map FRONTEND_URL=https://map.example.org
user_file FRONTEND_URL=https://user.example.org
expect "configure: the user file wins over the provisioning layer, which applies to the rest" "0|https://user.example.org|invite_only" \
    "$(run_configure)|$(app FRONTEND_URL)|$(app REGISTRATION_MODE)"

configure_case
jwt=$(printf 'p%.0s' {1..64})
prov_map "JWT_SECRET_KEY=$(printf 'm%.0s' {1..64})" FRONTEND_URL=https://map.example.org
printf 'JWT_SECRET_KEY=%s\n' "$jwt" >"$SB/etc/kamerplanter/secrets.env"
expect "configure: the secrets file wins over the provisioning layer (D11 order)" "0|$jwt|https://map.example.org" \
    "$(run_configure)|$(app JWT_SECRET_KEY)|$(app FRONTEND_URL)"

configure_case
prov_map UPDATE_WINDOW=25:00
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: an invalid provisioned value keeps the services stopped" "1|no" "$rc|$([ -e "$SB/run/kamerplanter/app.env" ] && echo yes || echo no)"
expect "configure: the message names the value and the provisioning layer" yes \
    "$(has "UPDATE_WINDOW is not a time of day as HH:MM (the window starts at 03:00 until it is fixed) (set in the provisioning layer (kamerplanter: -> settings: of the provisioning data, in $SB/var/lib/kamerplanter/provisioning/settings.env))" "$out")"
expect "configure: the message format is kept, its advice names the provisioning data and the user file" "yes|yes" \
    "$(has 'Kamerplanter configuration is invalid; the services stay stopped:' "$out")|$(has "Fix a provisioned value in the provisioning data (kamerplanter: -> settings: is read again at the next boot; $SB/var/lib/kamerplanter/provisioning/provisioning.env is written once per instance and may be edited in place), or set it in $SB/etc/kamerplanter/kamerplanter.env, which wins over it" "$out")"

configure_case
prov_map UPDATE_WINDOW=25:00 FRONTEND_URL=https://map.example.org
user_file UPDATE_WINDOW=04:00
expect "configure: a value in the user file overrides an invalid provisioned one" "0|04:00|https://map.example.org" \
    "$(run_configure)|$(app UPDATE_WINDOW)|$(app FRONTEND_URL)"

# The backend refuses to start with "*" among the origins (nolte/kamerplanter#3235).
wildcard='CORS_ORIGINS holds "*", which the backend refuses: list each origin, such as ["https://kamerplanter.example.org"], or remove CORS_ORIGINS so that it is derived'
for value in '["*"]' '["https://map.example.org", "*"]' '*'; do
    configure_case
    user_file "CORS_ORIGINS=$value"
    expect "configure: CORS_ORIGINS=$value keeps the services stopped with a message that names it" "1|no|yes" \
        "$(run_configure)|$([ -e "$SB/run/kamerplanter/app.env" ] && echo yes || echo no)|$(grep -qxF "  - $wildcard" "$SB/out" && echo yes || echo no)"
done

configure_case
prov_map 'CORS_ORIGINS=["*"]'
expect "configure: a provisioned CORS_ORIGINS with * names the provisioning layer" "1|yes" \
    "$(run_configure)|$(has "$wildcard (set in the provisioning layer" "$(cat "$SB/out")")"

configure_case
prov_map 'CORS_ORIGINS=["*"]'
user_file 'CORS_ORIGINS=["https://map.example.org"]'
expect "configure: explicit origins in the user file override a provisioned *" '0|["https://map.example.org"]' \
    "$(run_configure)|$(app CORS_ORIGINS)"

# CORS_ORIGINS and FRONTEND_URL that no layer sets come from the host name and
# the addresses of the device; a value of any layer is kept.
expect "defaults: the image sets neither CORS_ORIGINS nor FRONTEND_URL" "no|no" \
    "$(grep -q '^CORS_ORIGINS=' "$image/usr/share/kamerplanter/kamerplanter.env" && echo yes || echo no)|$(grep -q '^FRONTEND_URL=' "$image/usr/share/kamerplanter/kamerplanter.env" && echo yes || echo no)"

configure_case
expect "derived: a host name with a dot is the frontend URL, the addresses and localhost are origins" \
    '0|http://kp.example.org:8080|["http://kp.example.org:8080","http://10.0.2.15:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp.example.org TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has 'FRONTEND_URL is set in no layer; derived: http://kp.example.org:8080' "$(cat "$SB/out")")"

configure_case
expect "derived: a bare host name gives the first IPv4 address as frontend URL; every address, none of a container network, no temporary IPv6 one, no .local without a responder" \
    '0|http://192.168.1.20:8080|["http://192.168.1.20:8080","http://kamerplanter:8080","http://10.0.0.5:8080","http://[2001:db8::5]:8080","http://localhost:8080"]' \
    "$(TEST_HOST=Kamerplanter TEST_V4='10.89.0.1@podman1 192.168.1.20 10.0.0.5' TEST_V6='2001:db8::5 2001:db8::99+temporary fd00::1@veth0@if2' run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

configure_case
expect "derived: a transient host name (DHCP) is never used, without a static one the IPv4 address is the frontend URL" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://localhost:8080"]' \
    "$(TEST_TRANSIENT=kp.attacker.example TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

configure_case
expect "derived: an IPv6 address that failed duplicate address detection is no origin" \
    '0|["http://10.0.2.15:8080","http://[2001:db8::5]:8080","http://localhost:8080"]' \
    "$(TEST_V4=10.0.2.15 TEST_V6='2001:db8::5 2001:db8::7+dadfailed' run_configure)|$(app CORS_ORIGINS)"

configure_case
expect "derived: a bare host name without an address is the frontend URL" \
    '0|http://kp:8080|["http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

# The origin of a bare host name stays, with its limit in the journal (#159).
bare_warning='warning: http://kp:8080 is in CORS_ORIGINS for the host name kp, which has no dot: clients resolve it through their network (DNS, LLMNR, NetBIOS), not through this device, so a page of whichever host is answered for kp is allowed; set CORS_ORIGINS to leave it out'
configure_case
expect "derived: a bare host name stays an origin, the journal names its limit once, not that of an unresolved suffix, the services start" \
    '0|["http://10.0.2.15:8080","http://kp:8080","http://localhost:8080"]|yes|1|no' \
    "$(TEST_HOST=kp TEST_V4=10.0.2.15 run_configure)|$(app CORS_ORIGINS)|$(has "$bare_warning" "$(cat "$SB/out")")|$(grep -c 'which has no dot' "$SB/out")|$(has 'which ends in .' "$(cat "$SB/out")")"

configure_case
expect "derived: a host name with a dot gives no warning about a name without one" \
    '0|no' \
    "$(TEST_HOST=kp.example.org TEST_V4=10.0.2.15 run_configure)|$(has 'which has no dot' "$(cat "$SB/out")")"

# The .local origin only when the device's own Avahi announces the name (#148).
mdns_warning='warning: http://kp.local:8080 is not added to CORS_ORIGINS: no mDNS responder on this device announces kp.local; set CORS_ORIGINS when the web UI is opened by that name'
avahi_call='--system --auto-start=no --timeout=5 call org.freedesktop.Avahi / org.freedesktop.Avahi.Server'
calls() { tr '\n' ',' <"$SB/busctl.calls"; }  # the busctl calls and pauses of the last run
for announced in kp.local KP.Local; do
    configure_case
    expect "derived: a bare host name gives its .local origin when this device's Avahi announces it ($announced), without the .local warning" \
        "0|[\"http://kp:8080\",\"http://kp.local:8080\",\"http://localhost:8080\"]|no|$avahi_call GetState,$avahi_call GetHostNameFqdn," \
        "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=$announced run_configure)|$(app CORS_ORIGINS)|$(has 'kp.local:8080 is not added' "$(cat "$SB/out")")|$(calls)"
done

configure_case
expect "derived: without an mDNS responder the .local origin is left out, the journal says so once, the services start, busctl's error is not shown" \
    '0|["http://kp:8080","http://localhost:8080"]|yes|1|no' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(grep -c 'kp.local:8080 is not added' "$SB/out")|$(has 'Call failed' "$(cat "$SB/out")")"

configure_case
expect "derived: a responder that announces another name (a conflict renamed it) gives no .local origin" \
    '0|["http://kp:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp-2.local run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")"

configure_case
expect "derived: a responder in a collision (state 3) gives no .local origin, its name is not asked for" \
    "0|[\"http://kp:8080\",\"http://localhost:8080\"]|yes|$avahi_call GetState," \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_STATE=3 run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(calls)"

configure_case
expect "derived: a responder still registering is asked five times a second apart, then gives no .local origin" \
    "0|[\"http://kp:8080\",\"http://localhost:8080\"]|yes|5|4|no" \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_STATE=1 run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(grep -c 'GetState$' "$SB/busctl.calls")|$(grep -cx 'sleep 1' "$SB/busctl.calls")|$(has GetHostNameFqdn "$(calls)")"

configure_case
expect "derived: a responder that settles while registering gives the .local origin" \
    '0|["http://kp:8080","http://kp.local:8080","http://localhost:8080"]|3|2' \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_STATE='1 1 2' run_configure)|$(app CORS_ORIGINS)|$(grep -c 'GetState$' "$SB/busctl.calls")|$(grep -cx 'sleep 1' "$SB/busctl.calls")"

configure_case
expect "derived: a failing busctl call gives no .local origin, and the services start" \
    '0|["http://kp:8080","http://localhost:8080"]|yes|no' \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_FAIL=GetHostNameFqdn run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(has 'Call failed' "$(cat "$SB/out")")"

configure_case
expect "derived: a failing GetState call gives no .local origin, the name is not asked for, and the services start" \
    "0|[\"http://kp:8080\",\"http://localhost:8080\"]|yes|$avahi_call GetState," \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_FAIL=GetState run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(calls)"

for state in 0 4; do
    configure_case
    expect "derived: a responder in state $state (not running) gives no .local origin" \
        "0|[\"http://kp:8080\",\"http://localhost:8080\"]|yes|$avahi_call GetState," \
        "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local TEST_MDNS_STATE=$state run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(calls)"
done

# A PATH with every command of this machine but busctl: one ln per directory
# of PATH, in its order, so a name already linked keeps the earlier one.
nobus=$work/no-busctl
mkdir -p "$nobus"
IFS=: read -r -a path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
    if [ -d "$d" ]; then ln -s "$d"/* "$nobus/" 2>/dev/null; fi
done
rm -f -- "$nobus/busctl"
configure_case
expect "derived: without busctl no .local origin, the journal says so, and the services start" \
    'no|0|["http://kp:8080","http://localhost:8080"]|yes' \
    "$(PATH=$nobus command -v busctl || echo no)|$(PATH=$nobus TEST_NO_BUSCTL=1 TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS=kp.local run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")"

configure_case
expect "derived: a host name with a dot gets no .local origin and no warning, even with a responder, which is not asked" \
    '0|["http://kp.example.org:8080","http://localhost:8080"]|no|' \
    "$(TEST_HOST=kp.example.org TEST_NO_IP=1 TEST_MDNS=kp.example.org.local run_configure)|$(app CORS_ORIGINS)|$(has 'is not added to CORS_ORIGINS' "$(cat "$SB/out")")|$(calls)"

configure_case
user_file 'CORS_ORIGINS=["http://kp.local:8080"]'
expect "derived: a CORS_ORIGINS set in a layer is kept for a bare host name, the responder is not asked, no warning" \
    '0|["http://kp.local:8080"]|no|no|' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)|$(has 'is not added to CORS_ORIGINS' "$(cat "$SB/out")")|$(has 'which has no dot' "$(cat "$SB/out")")|$(calls)"

configure_case
expect "derived: an announced name with quotes and commas never reaches app.env or the journal" \
    '0|["http://kp:8080","http://localhost:8080"]|yes|no|no' \
    "$(TEST_HOST=kp TEST_NO_IP=1 TEST_MDNS='kp.local","http://evil.example' run_configure)|$(app CORS_ORIGINS)|$(has "$mdns_warning" "$(cat "$SB/out")")|$(has evil "$(cat "$SB/run/kamerplanter/app.env")")|$(has evil "$(cat "$SB/out")")"

# A static host name ending in .local is the FRONTEND_URL and an origin only
# when the device's own Avahi announces exactly that name (#159).
local_warning='warning: the host name kp.local is not used for FRONTEND_URL or CORS_ORIGINS: no mDNS responder on this device announces kp.local; set FRONTEND_URL and CORS_ORIGINS when the web UI is opened by that name'
configure_case
expect "derived: a host name ending in .local that this device's Avahi announces is the frontend URL and an origin, without a warning" \
    "0|http://kp.local:8080|[\"http://kp.local:8080\",\"http://10.0.2.15:8080\",\"http://localhost:8080\"]|no|$avahi_call GetState,$avahi_call GetHostNameFqdn," \
    "$(TEST_HOST=KP.Local TEST_V4=10.0.2.15 TEST_MDNS=kp.local run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has 'is not used for FRONTEND_URL' "$(cat "$SB/out")")|$(calls)"

configure_case
expect "derived: a host name ending in .local without an mDNS responder is neither frontend URL nor origin, the IPv4 address is, the journal says so once, the services start" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://localhost:8080"]|yes|1|no' \
    "$(TEST_HOST=kp.local TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$local_warning" "$(cat "$SB/out")")|$(grep -c 'is not used for FRONTEND_URL' "$SB/out")|$(has 'Call failed' "$(cat "$SB/out")")"

configure_case
expect "derived: a host name ending in .local without a responder and without an address ends at localhost" \
    '0|http://localhost:8080|["http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp.local TEST_NO_IP=1 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$local_warning" "$(cat "$SB/out")")"

configure_case
expect "derived: a host name ending in .local that the responder announces under another name (a conflict renamed it) is left out" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp.local TEST_V4=10.0.2.15 TEST_MDNS=kp-2.local run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$local_warning" "$(cat "$SB/out")")"

configure_case
expect "derived: a host name of more labels ending in .local is left out when the responder announces another name" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp.lab.local TEST_V4=10.0.2.15 TEST_MDNS=kp.local run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has 'warning: the host name kp.lab.local is not used for FRONTEND_URL or CORS_ORIGINS' "$(cat "$SB/out")")"

configure_case
user_file FRONTEND_URL=https://kp.example.org
expect "derived: with FRONTEND_URL set, a host name ending in .local is still checked for the derived CORS_ORIGINS" \
    '0|https://kp.example.org|["https://kp.example.org","http://10.0.2.15:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp.local TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$local_warning" "$(cat "$SB/out")")"

configure_case
user_file 'CORS_ORIGINS=["http://kp.local:8080"]'
expect "derived: with CORS_ORIGINS set, a host name ending in .local is still checked for the derived FRONTEND_URL" \
    '0|http://10.0.2.15:8080|["http://kp.local:8080"]|yes' \
    "$(TEST_HOST=kp.local TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$local_warning" "$(cat "$SB/out")")"

configure_case
user_file 'CORS_ORIGINS=["http://kp.local:8080"]' FRONTEND_URL=http://kp.local:8080
expect "derived: with both set in a layer, a host name ending in .local is not checked, the responder is not asked, no warning about it" \
    '0|http://kp.local:8080|["http://kp.local:8080"]|no|' \
    "$(TEST_HOST=kp.local TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has 'is not used for FRONTEND_URL' "$(cat "$SB/out")")|$(calls)"

# A host name ending in a suffix that clients do not resolve to this device
# stays an origin, with its limit in the journal like a bare one (#204).
suffix_warning() {  # suffix_warning HOST SUFFIX: the journal line for HOST
    printf 'warning: http://%s:8080 is in CORS_ORIGINS for the host name %s, which ends in .%s: clients resolve it through their own network or to themselves, not through this device, so a page of whichever host is answered for %s is allowed; set CORS_ORIGINS to leave it out' "$1" "$1" "$2" "$1"
}
configure_case
expect "derived: a host name ending in .localdomain is used like one without a dot, the IPv4 address is the frontend URL, the journal names its limit once" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://kamerplanter.localdomain:8080","http://localhost:8080"]|yes|1|no' \
    "$(TEST_HOST=kamerplanter.localdomain TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$(suffix_warning kamerplanter.localdomain localdomain)" "$(cat "$SB/out")")|$(grep -c 'which ends in \.' "$SB/out")|$(has 'which has no dot' "$(cat "$SB/out")")"

configure_case
expect "derived: a host name ending in .novalocal without an address is the frontend URL, the journal names its limit" \
    '0|http://host.novalocal:8080|["http://host.novalocal:8080","http://localhost:8080"]|yes|1' \
    "$(TEST_HOST=Host.NovaLocal TEST_NO_IP=1 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$(suffix_warning host.novalocal novalocal)" "$(cat "$SB/out")")|$(grep -c 'which ends in \.' "$SB/out")"

configure_case
expect "derived: a host name ending in .localhost is used like one without a dot, the journal names its limit" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://kp.localhost:8080","http://localhost:8080"]|yes|1' \
    "$(TEST_HOST=kp.localhost TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has "$(suffix_warning kp.localhost localhost)" "$(cat "$SB/out")")|$(grep -c 'which ends in \.' "$SB/out")"

configure_case
user_file 'CORS_ORIGINS=["https://kp.example.org"]'
expect "derived: a CORS_ORIGINS set in a layer is kept for a host name ending in .localdomain, no warning about it" \
    '0|["https://kp.example.org"]|no' \
    "$(TEST_HOST=kamerplanter.localdomain TEST_V4=10.0.2.15 run_configure)|$(app CORS_ORIGINS)|$(has 'which ends in .' "$(cat "$SB/out")")"

configure_case
expect "derived: a host name with a dot and no unresolved suffix gives no warning about one" \
    '0|no' \
    "$(TEST_HOST=kp.example.org TEST_V4=10.0.2.15 run_configure)|$(has 'which ends in .' "$(cat "$SB/out")")"

configure_case
expect "derived: the white space around the static host name is trimmed" \
    '0|http://kp.example.org:8080' \
    "$(TEST_HOST='  kp.example.org  ' TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)"

configure_case
expect "derived: a static host name with white space inside counts as none" \
    '0|http://10.0.2.15:8080|["http://10.0.2.15:8080","http://localhost:8080"]' \
    "$(TEST_HOST='kp example.org' TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

configure_case
expect "derived: no usable host name and no address end at localhost, as before" \
    '0|http://localhost:8080|["http://localhost:8080"]' \
    "$(TEST_HOST=localhost.localdomain run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

configure_case
user_file 'CORS_ORIGINS=["https://kp.example.org"]' FRONTEND_URL=https://kp.example.org
expect "derived: an upgraded installation keeps the values of its user file, and nothing is said to be derived" \
    '0|https://kp.example.org|["https://kp.example.org"]|no' \
    "$(TEST_HOST=other.example.org TEST_V4=10.0.2.15 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has derived "$(cat "$SB/out")")"

configure_case
prov_map FRONTEND_URL=https://map.example.org/app
expect "derived: a provisioned FRONTEND_URL is kept, and its origin leads the CORS_ORIGINS that no layer sets" \
    '0|https://map.example.org/app|["https://map.example.org","http://kp.example.org:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp.example.org TEST_NO_IP=1 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)"

configure_case
user_file FRONTEND_URL=HTTPS://KP.Example.org:443/app
expect "derived: the origin of a set FRONTEND_URL is written as a browser sends it" \
    '0|["https://kp.example.org","http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file FRONTEND_URL=https://user:pw@kp.example.org/
expect "derived: a FRONTEND_URL with user information adds no origin" \
    '0|["http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file 'FRONTEND_URL=not "a" url'
expect "derived: a FRONTEND_URL that is no URL adds no origin, and the journal says so" \
    '0|not "a" url|["http://kp:8080","http://localhost:8080"]|yes' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app FRONTEND_URL)|$(app CORS_ORIGINS)|$(has 'its origin is not added to CORS_ORIGINS' "$(cat "$SB/out")")"

configure_case
user_file 'FRONTEND_URL=https://kp.example.org?ref=mail'
expect "derived: a FRONTEND_URL with a query and no path gives its origin" \
    '0|["https://kp.example.org","http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file 'FRONTEND_URL=http://kp:abc/'
expect "derived: a FRONTEND_URL with a port that is no number adds no origin" \
    '0|["http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

# A FRONTEND_URL whose host or port no browser sends adds no origin (#116).
for url in 'http://a..b/' 'http://-x/' 'http://kp-/' 'http://kp:99999/' 'http://kp:65536/' 'http://kp:123456/' \
    'http://[:::]/' 'http://[1::2::3]/' 'http://[1:2:3:4:5:6:7:8:9]/' 'http://[1:2:3]/' 'http://[::1.2.3.256]/' \
    'http://[::1.2.3.04]/' 'http://999.1.1.1/' 'http://1.2.3.4.5/' 'http://08.1.1.1/' 'http://256.1/' \
    'http://1.2.3.256/' 'http://1.2.65536/' 'http://4294967296/' 'http://0x100000000/' 'http://kp.0x10/' \
    'http://99999999999999999999/' 'http://0x10000000000000000ff/'; do
    configure_case
    user_file "FRONTEND_URL=$url"
    expect "derived: a FRONTEND_URL with a host or port no browser sends ($url) adds no origin, and the journal says so" \
        '0|["http://kp:8080","http://localhost:8080"]|yes' \
        "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)|$(has 'its origin is not added to CORS_ORIGINS' "$(cat "$SB/out")")"
done

configure_case
user_file 'FRONTEND_URL=http://kp:/'
expect "derived: a FRONTEND_URL with an empty port gives the origin of the default port" \
    '0|["http://kp","http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file 'FRONTEND_URL=http://KP:08080/app'
expect "derived: the port of a set FRONTEND_URL loses its leading zeros, as a browser sends it" \
    '0|["http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file 'FRONTEND_URL=https://kp.example.org.:65535/'
expect "derived: a FRONTEND_URL with a trailing dot and the highest port gives its origin" \
    '0|["https://kp.example.org.:65535","http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

# An IP address gives the origin a browser sends (#126): IPv6 shortened as a
# browser shortens it, an IPv4 address inside it as two groups, IPv4 in four
# decimal octets also when written in hex, octal or fewer parts. The table is
# read from its own descriptor, so nothing in the loop can take its lines.
while read -r url origin <&3; do
    configure_case
    user_file "FRONTEND_URL=$url"
    expect "derived: a FRONTEND_URL with an IP address ($url) gives the origin a browser sends ($origin)" \
        "0|[\"$origin\",\"http://kp:8080\",\"http://localhost:8080\"]" \
        "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"
done 3<<'CASES'
http://[2001:0db8:0:0::1]:8080/ http://[2001:db8::1]:8080
http://[1:2:3:4:5:6:7::]/ http://[1:2:3:4:5:6:7:0]
http://[::ffff:192.0.2.1]/ http://[::ffff:c000:201]
http://[2001:DB8:0:0:1:0:0:1]/ http://[2001:db8::1:0:0:1]
http://[1:0:0:2:0:0:0:3]/ http://[1:0:0:2::3]
http://[0:0:0:0:0:0:0:0]/ http://[::]
http://[1:0:2:3:4:5:6:7]/ http://[1:0:2:3:4:5:6:7]
http://[0001::]/ http://[1::]
http://[::1.2.3.4]:8443/ http://[::102:304]:8443
http://[2001:db8::1]:8443/ http://[2001:db8::1]:8443
http://[::]/ http://[::]
http://[1:2:3:4:5:6:7:8]/ http://[1:2:3:4:5:6:7:8]
http://[::1:2:3:4:5:6:7]/ http://[0:1:2:3:4:5:6:7]
http://[1:2:3:4:5::1.2.3.4]/ http://[1:2:3:4:5:0:102:304]
http://0/ http://0.0.0.0
http://0x/ http://0.0.0.0
http://0X7F.1./ http://127.0.0.1
http://192.168.001.1/ http://192.168.1.1
http://0x7f.1/ http://127.0.0.1
http://1.2.3/ http://1.2.0.3
http://0x7f000001/ http://127.0.0.1
http://3232235777/ http://192.168.1.1
http://010.0.2.15/ http://8.0.2.15
http://1.0x/ http://1.0.0.0
http://192.168.1.1/ http://192.168.1.1
CASES

configure_case
user_file 'FRONTEND_URL=http://10.0.2.15.:8080/'
expect "derived: a FRONTEND_URL with an IPv4 address gives its origin, without a trailing dot" \
    '0|["http://10.0.2.15:8080","http://kp:8080","http://localhost:8080"]' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)"

configure_case
user_file 'CORS_ORIGINS=["https://kp.example.org"]' 'FRONTEND_URL=not a url'
expect "derived: a FRONTEND_URL that adds no origin is not warned about when a layer sets CORS_ORIGINS" \
    '0|["https://kp.example.org"]|not a url|no' \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)|$(app FRONTEND_URL)|$(has 'its origin is not added to CORS_ORIGINS' "$(cat "$SB/out")")"

configure_case
user_file CORS_ORIGINS=
expect "derived: a key set empty in a layer counts as set" "0||http://kp:8080" \
    "$(TEST_HOST=kp TEST_NO_IP=1 run_configure)|$(app CORS_ORIGINS)|$(app FRONTEND_URL)"

configure_case
prov_map UPDATE_WINDOW=04:00 TENANT_EXPORT_SIGNING_SECRET=short
user_file UPDATE_WINDOW=25:00
run_configure >/dev/null
expect "configure: each message names the layer its value came from" "yes|yes" \
    "$(has 'TENANT_EXPORT_SIGNING_SECRET is set but shorter than 32 characters (set in the provisioning layer' "$(cat "$SB/out")")|$(grep -qx '  - UPDATE_WINDOW is not a time of day as HH:MM (the window starts at 03:00 until it is fixed)' "$SB/out" && echo yes)"

# --- bounds of secrets and whole numbers (D12, #29, #32) ---
configure_case
prov_map "JWT_SECRET_KEY=$(printf 's%.0s' {1..31})"
expect "configure: a provisioned JWT_SECRET_KEY below 32 characters keeps the services stopped" "1|yes" \
    "$(run_configure)|$(has 'JWT_SECRET_KEY is shorter than 32 characters (set in the provisioning layer' "$(cat "$SB/out")")"

configure_case
prov_map ARANGODB_PASSWORD=fifteen-chars-x
expect "configure: a provisioned ARANGODB_PASSWORD below 16 characters keeps a new installation stopped" "1|yes" \
    "$(run_configure)|$(has 'ARANGODB_PASSWORD is shorter than 16 characters (set in the provisioning layer' "$(cat "$SB/out")")"

configure_case
prov_map ARANGODB_PASSWORD=fifteen-chars-x "JWT_SECRET_KEY=$(printf 's%.0s' {1..31})"
printf '%s' fifteen-chars-x | sha256sum | cut -d' ' -f1 >"$SB/var/lib/kamerplanter/pinned/ARANGODB_PASSWORD"
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: once a service has started, short provisioned secrets are only warned about, so updates are not rolled back" "0|yes|yes|yes|no" \
    "$rc|$(has 'warning: JWT_SECRET_KEY is shorter than 32 characters' "$out")|$(has 'warning: ARANGODB_PASSWORD is shorter than 16 characters' "$out")|$(has 'change it in the database first, then set the new value and remove' "$out")|$(has fifteen-chars-x "$out")"

configure_case
user_file "JWT_SECRET_KEY=$(printf 'u%.0s' {1..31})" ARANGODB_PASSWORD=short-password
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: short secrets in the user file are warned about by key only, the services start" "0|yes|yes|no|no" \
    "$rc|$(has 'warning: JWT_SECRET_KEY is shorter than 32 characters' "$out")|$(has 'warning: ARANGODB_PASSWORD is shorter than 16 characters' "$out")|$(has short-password "$out")|$(has uuuuuuuu "$out")"

configure_case
user_file "JWT_SECRET_KEY=$(printf 'u%.0s' {1..32})" ARANGODB_PASSWORD=sixteen-chars-ok
expect "configure: secrets of the minimum length pass without a warning" "0|no" \
    "$(run_configure)|$(has warning "$(cat "$SB/out")")"

configure_case
prov_map UPDATE_HEALTH_TIMEOUT=153722867280912931
expect "configure: an UPDATE_HEALTH_TIMEOUT beyond 9999 minutes keeps the services stopped" "1|yes" \
    "$(run_configure)|$(has 'UPDATE_HEALTH_TIMEOUT is not a whole number of minutes from 1 to 9999 (set in the provisioning layer' "$(cat "$SB/out")")"

configure_case
user_file UPDATE_HEALTH_TIMEOUT=9999 UPDATE_BACKUP_KEEP_DAYS=999999
expect "configure: the largest bounded values pass" "0|9999|999999" \
    "$(run_configure)|$(app UPDATE_HEALTH_TIMEOUT)|$(app UPDATE_BACKUP_KEEP_DAYS)"

configure_case
user_file UPDATE_BACKUP_KEEP_DAYS=1000000
expect "configure: an UPDATE_BACKUP_KEEP_DAYS of seven digits is rejected, as the update tool would not use it" "1|yes" \
    "$(run_configure)|$(has 'UPDATE_BACKUP_KEEP_DAYS is not a whole number of days from 1 to 999999' "$(cat "$SB/out")")"

configure_case
prov_file 'not a setting'
expect "configure: a line of the write_files file that is not KEY=VALUE keeps the services stopped" 1 "$(run_configure)"
expect "configure: and names the line and the provisioning layer" yes \
    "$(has "line 1 of $SB/var/lib/kamerplanter/provisioning/provisioning.env is not KEY=VALUE, in the provisioning layer" "$(cat "$SB/out")")"

configure_case
prov_map DATA_DISK=/dev/sdb DATA_DISK_FORCE=yes BACKUP_DISK=/dev/sdc FRONTEND_URL=https://map.example.org
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: naming keys of the provisioning layer are ignored, not checked (L19)" "0||0|https://map.example.org" \
    "$rc|$(app DATA_DISK)|$(app DATA_DISK_FORCE)|$(app FRONTEND_URL)"
expect "configure: each ignored key is reported with where to set it instead, never its value" "yes|yes|yes|no" \
    "$(has 'DATA_DISK in the provisioning layer (kamerplanter: -> settings: of the provisioning data' "$out")|$(has 'kamerplanter/disks name data PATH [force], or as the system credential kamerplanter.data-disk-force' "$out")|$(has 'BACKUP_DISK in the provisioning layer' "$out")|$(has /dev/sdb "$out")"

configure_case
fernet=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_')
prov_map "FERNET_KEY=$fernet"
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: a secret under settings: is used" "0|$fernet" "$rc|$(app FERNET_KEY)"
expect "configure: and warned about, naming the key and secrets:, not the value" "yes|yes|no" \
    "$(has 'warning: the secret FERNET_KEY is set in the provisioning layer' "$out")|$(has 'kamerplanter: -> secrets:' "$out")|$(has "$fernet" "$out")"
expect "configure: no FERNET_KEY is generated beside the provisioned one (L14)" 0 "$(grep -c '^FERNET_KEY=' "$SB/etc/kamerplanter/secrets.env")"

configure_case
prov_file "FERNET_KEY=$fernet"
other=$(head -c 32 /dev/urandom | base64 | tr '+/' '-_')
printf 'FERNET_KEY=%s\n' "$other" >"$SB/etc/kamerplanter/secrets.env"
rc=$(run_configure)
out=$(cat "$SB/out")
expect "configure: a provisioned secret that the secrets file overrides is warned about all the same" "0|$other|yes|no|no" \
    "$rc|$(app FERNET_KEY)|$(has "warning: the secret FERNET_KEY is set in the provisioning layer ($SB/var/lib/kamerplanter/provisioning/provisioning.env)" "$out")|$(has "$fernet" "$out")|$(has "$other" "$out")"

configure_case
prov_map FRONTEND_URL=https://map.example.org
expect "configure: no warning without a secret in the layer" "0|https://map.example.org|no" \
    "$(run_configure)|$(app FRONTEND_URL)|$(has warning "$(cat "$SB/out")")"

# --- the other readers load the same layers (L10) ---
# reader_case: a sandbox for the update tool and the window generator with
# UPDATE_WINDOW and UPDATE_HEALTH_TIMEOUT set in the layers given.
reader_case() {  # reader_case FILE_LINES MAP_LINES USER_LINES
    SB=$(mktemp -d "$work/reader.XXXXXX")
    sandbox_install "$SB" "$image" /usr/bin/kamerplanter-update /usr/lib/kamerplanter/env.sh \
        /usr/lib/systemd/system-generators/kamerplanter-update-window
    mkdir -p "$SB/usr/share/kamerplanter" "$SB/etc/kamerplanter" "$SB/var/lib/kamerplanter/provisioning"
    cp "$image/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
    printf '%b' "$1" >"$SB/var/lib/kamerplanter/provisioning/provisioning.env"
    printf '%b' "$2" >"$SB/var/lib/kamerplanter/provisioning/settings.env"
    printf '%b' "$3" >"$SB/etc/kamerplanter/kamerplanter.env"
}
window() {  # the window the sandboxed generator sets
    bash "$SB/usr/lib/systemd/system-generators/kamerplanter-update-window" "$SB/gen" &&
        sed -n 's/^OnCalendar=\*-\*-\* \(.*\):00$/\1/p' "$SB/gen/kamerplanter-update-apply.timer.d/50-window.conf"
}
count_of() {  # count_of KEY DEFAULT DIGITS: count() of the sandboxed update tool
    (
        # shellcheck source=/dev/null
        . "$SB/usr/lib/kamerplanter/env.sh"
        eval "$(sed -n '/^count() {/,/^}/p' "$SB/usr/bin/kamerplanter-update")"
        count "$@"
    )
}
reader_case 'UPDATE_WINDOW=01:15\nUPDATE_HEALTH_TIMEOUT=31\n' '' ''
expect "readers: the write_files file sets the window and the health timeout" "01:15|31" "$(window)|$(count_of UPDATE_HEALTH_TIMEOUT 20 4)"
reader_case 'UPDATE_WINDOW=01:15\nUPDATE_HEALTH_TIMEOUT=31\n' 'UPDATE_WINDOW=02:45\nUPDATE_HEALTH_TIMEOUT=41\n' ''
expect "readers: the map wins in the generator and the update tool" "02:45|41" "$(window)|$(count_of UPDATE_HEALTH_TIMEOUT 20 4)"
reader_case '' 'UPDATE_WINDOW=02:45\nUPDATE_HEALTH_TIMEOUT=41\n' 'UPDATE_WINDOW=05:05\nUPDATE_HEALTH_TIMEOUT=51\n'
expect "readers: the user file wins in the generator and the update tool" "05:05|51" "$(window)|$(count_of UPDATE_HEALTH_TIMEOUT 20 4)"
reader_case '' 'UPDATE_WINDOW=25:00\nUPDATE_HEALTH_TIMEOUT=x\n' ''
expect "readers: an invalid provisioned value falls back to the default" "03:00|20" "$(window)|$(count_of UPDATE_HEALTH_TIMEOUT 20 4)"
reader_case '' 'UPDATE_HEALTH_TIMEOUT=153722867280912931\nUPDATE_BACKUP_KEEP_DAYS=1000000\n' ''
expect "readers: values beyond their bound fall back to the default instead of overflowing" "20|7" \
    "$(count_of UPDATE_HEALTH_TIMEOUT 20 4)|$(count_of UPDATE_BACKUP_KEEP_DAYS 7 6)"
reader_case '' 'UPDATE_HEALTH_TIMEOUT=9999\n' ''
expect "readers: the largest timeout is used" 9999 "$(count_of UPDATE_HEALTH_TIMEOUT 20 4)"

# --- the provisioning step as it ships (provisioning) ---
# step_case: a sandbox for the step with cloud-init's run directory; the
# generator is a stub writing $SB/window, and systemctl notes its calls.
step_case() {
    SB=$(mktemp -d "$work/step.XXXXXX")
    sandbox_install "$SB" "$image" /usr/libexec/kamerplanter/provisioning /usr/lib/kamerplanter/env.sh
    mkdir -p "$SB/run/cloud-init" "$SB/var/lib/kamerplanter" "$SB/usr/lib/systemd/system-generators" \
        "$SB/run/systemd/generator/kamerplanter-update-apply.timer.d"
    echo 03:00 >"$SB/window"
    printf '[Timer]\nOnCalendar=*-*-* 03:00:00\n' >"$SB/run/systemd/generator/kamerplanter-update-apply.timer.d/50-window.conf"
    cat >"$SB/usr/lib/systemd/system-generators/kamerplanter-update-window" <<EOF
#!/usr/bin/bash
mkdir -p "\$1/kamerplanter-update-apply.timer.d"
printf '[Timer]\\nOnCalendar=*-*-* %s:00\\n' "\$(cat "$SB/window")" >"\$1/kamerplanter-update-apply.timer.d/50-window.conf"
EOF
    chmod 0755 "$SB/usr/lib/systemd/system-generators/kamerplanter-update-window"
}
cloud_init() {  # cloud_init PLATFORM CLOUD_CONFIG_JSON: what cloud-init leaves in /run on a boot it runs
    printf '{"v1": {"platform": "%s"}}\n' "$1" >"$SB/run/cloud-init/instance-data.json"
    printf '%s\n' "$2" >"$SB/run/cloud-init/combined-cloud-config.json"
}
# The commands that reach the system, as the step calls them. Owner root is
# what the step enforces; as any user it is noted only. The step reloads
# through timeout, which would run the real systemctl.
chown() { echo "chown $*" >>"$SB/chown-calls"; }
systemctl() { echo "systemctl $*" >>"$SB/systemctl-calls"; }
timeout() { shift; "$@"; }
run_step() {  # prints the exit status; the output is in $SB/out
    (
        export SB
        export -f chown systemctl timeout
        bash "$SB/usr/libexec/kamerplanter/provisioning" >"$SB/out" 2>&1
        echo "$?"
    )
}
layer() { grep -v '^#' "$SB/var/lib/kamerplanter/provisioning/settings.env" 2>/dev/null | paste -sd'|'; }
mode() { stat -c %a "$1" 2>/dev/null; }

step_case
cloud_init nocloud '{"kamerplanter": {"settings": {"FRONTEND_URL": "https://map.example.org", "UPDATE_HEALTH_TIMEOUT": 30, "DEBUG": false, "CORS_ORIGINS": "[\"https://a.example.org\"]", "EMPTY": null}, "secrets": {"FERNET_KEY": "marker-secret-value"}}}'
expect "step: the map becomes the layer, one KEY=VALUE per entry" \
    '0|FRONTEND_URL=https://map.example.org|UPDATE_HEALTH_TIMEOUT=30|DEBUG=false|CORS_ORIGINS=["https://a.example.org"]|EMPTY=' \
    "$(run_step)|$(layer)"
expect "step: the layer is root only, 0600 in a directory of 0700" "600|700|yes" \
    "$(mode "$SB/var/lib/kamerplanter/provisioning/settings.env")|$(mode "$SB/var/lib/kamerplanter/provisioning")|$(grep -q "chown root:root $SB/var/lib/kamerplanter/provisioning/settings.env" "$SB/chown-calls" && echo yes)"
expect "step: kamerplanter: -> secrets: is not written into the layer, nor printed (L12)" "yes|no|no" \
    "$(has FRONTEND_URL "$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env" 2>/dev/null)")|$(has marker-secret-value "$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env" 2>/dev/null)")|$(has marker-secret-value "$(cat "$SB/out")")"
expect "step: no value is printed, the same window reloads nothing" "no|yes|no" \
    "$(has map.example.org "$(cat "$SB/out")")|$(has 'renewed from the provisioning data: 5 entries' "$(cat "$SB/out")")|$([ -e "$SB/systemctl-calls" ] && echo yes || echo no)"

step_case
mkdir -m 0755 "$SB/var/lib/kamerplanter/provisioning"
printf 'FRONTEND_URL=https://file.example.org\n' >"$SB/var/lib/kamerplanter/provisioning/provisioning.env"
chmod 0644 "$SB/var/lib/kamerplanter/provisioning/provisioning.env"
cloud_init nocloud '{"kamerplanter": {"settings": {}}}'
expect "step: write_files' file and directory are made root only, the file is kept" "0|600|700|FRONTEND_URL=https://file.example.org" \
    "$(run_step)|$(mode "$SB/var/lib/kamerplanter/provisioning/provisioning.env")|$(mode "$SB/var/lib/kamerplanter/provisioning")|$(cat "$SB/var/lib/kamerplanter/provisioning/provisioning.env")"
expect "step: an empty map renews the layer to empty" "yes|" "$(has 'renewed from the provisioning data: 0 entries' "$(cat "$SB/out")")|$(layer)"

# A boot without provisioning data keeps the layer of the last boot with it.
step_case
cloud_init nocloud '{"kamerplanter": {"settings": {"FRONTEND_URL": "https://old.example.org"}}}'
run_step >/dev/null
before=$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env")
rm -f "$SB/run/cloud-init/"*
expect "step: cloud-init disabled (no data): the layer is kept" "0|$before|yes" \
    "$(run_step)|$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env")|$(has 'no provisioning data on this boot' "$(cat "$SB/out")")"
cloud_init none '{"kamerplanter": {"settings": {}}}'
expect "step: cloud-init fell back to the datasource None: the layer is kept" "0|$before|yes" \
    "$(run_step)|$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env")|$(has 'no provisioning data on this boot' "$(cat "$SB/out")")"
cloud_init nocloud '{"kamerplanter": '
expect "step: an unreadable combined cloud-config: the layer is kept" "0|$before|yes" \
    "$(run_step)|$(cat "$SB/var/lib/kamerplanter/provisioning/settings.env")|$(has 'cannot be read' "$(cat "$SB/out")")"
cloud_init nocloud '{"kamerplanter": {"settings": {"FRONTEND_URL": "https://new.example.org"}}}'
expect "step: a changed map applies on the next boot with data" "0|FRONTEND_URL=https://new.example.org" "$(run_step)|$(layer)"
cloud_init nocloud '{"hostname": "kp"}'
expect "step: data without kamerplanter: empties the layer" "0||yes" "$(run_step)|$(layer)|$(has '0 entries' "$(cat "$SB/out")")"

# A directory in the layer's place: a rename without -T moved the new layer
# into it and the step reported it as renewed. The step fails, which keeps
# the services stopped (kamerplanter-config.service requires it), moves
# nothing into the directory and leaves no temporary file (#162).
step_case
mkdir -p "$SB/var/lib/kamerplanter/provisioning/settings.env"
cloud_init nocloud '{"kamerplanter": {"settings": {"FRONTEND_URL": "https://map.example.org"}}}'
expect "step: a directory in the layer's place fails the step, nothing is moved into it, no temporary file stays" "1|settings.env|yes|no" \
    "$(run_step)|$(searched "$SB/var/lib/kamerplanter/provisioning" -mindepth 1 -printf '%P\n' | paste -sd,)|$(has 'could not be written' "$(cat "$SB/out")")|$(has 'renewed from the provisioning data' "$(cat "$SB/out")")"
# The scrub deletes cloud-init's copies in /run also after a failed step. A
# restart of the units in the same boot must not pass for a boot without
# provisioning data: the failed run left its mark, and the step fails until
# a run with provisioning data succeeds, or the reboot.
failed_mark() { [ -e "$SB/run/kamerplanter-provisioning-failed" ] && echo yes || echo no; }
expect "step: the failed run stages nothing and leaves its mark in /run" "no|yes" \
    "$([ -e "$SB/run/kamerplanter-provisioning" ] && echo yes || echo no)|$(failed_mark)"
saved=$(mktemp -d "$work/saved.XXXXXX")
mv "$SB/run/cloud-init/"* "$saved/"
rmdir "$SB/var/lib/kamerplanter/provisioning/settings.env"
expect "step: run again in that boot, the data scrubbed and the cause removed: it fails, and says to reboot" "1|yes|no|yes" \
    "$(run_step)|$(has 'failed earlier in this boot' "$(cat "$SB/out")")|$(has 'no provisioning data on this boot' "$(cat "$SB/out")")|$(failed_mark)"
mv "$saved/"* "$SB/run/cloud-init/"
expect "step: a run that succeeds with provisioning data removes the mark" "0|FRONTEND_URL=https://map.example.org|no" \
    "$(run_step)|$(layer)|$(failed_mark)"
rm -f "$SB/run/cloud-init/"*
expect "step: without the mark, a run without provisioning data ends well and leaves none" "0|yes|no" \
    "$(run_step)|$(has 'no provisioning data on this boot' "$(cat "$SB/out")")|$(failed_mark)"

# Entries that cannot be a line of the layer: the configuration check names them.
step_case
cloud_init nocloud '{"kamerplanter": {"settings": {"bad-key": "x", "LIST": [1], "LINES": "a\nINJECTED=1", "OK": "fine"}}}'
run_step >/dev/null
expect "step: invalid entries become lines that are not KEY=VALUE, never two lines" \
    'invalid entry of kamerplanter: -> settings:, the key "bad-key" is no KEY name|invalid entry of kamerplanter: -> settings:, the value of LIST is a array, not a single value|invalid entry of kamerplanter: -> settings:, the value of LINES spans several lines|OK=fine' \
    "$(layer)"
mkdir -p "$SB/usr/share/kamerplanter" "$SB/etc/kamerplanter" "$SB/var/lib/kamerplanter/pinned" "$SB/var/mnt/kamerplanter-data"
cp "$image/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
sandbox_install "$SB" "$image" /usr/libexec/kamerplanter/configure
expect "step then configure: an invalid entry keeps the services stopped, naming the provisioning layer" "1|yes|no" \
    "$(run_configure)|$(has "line 4 of $SB/var/lib/kamerplanter/provisioning/settings.env is not KEY=VALUE, in the provisioning layer" "$(cat "$SB/out")")|$(has INJECTED "$(cat "$SB/out")")"
step_case
cloud_init nocloud '{"kamerplanter": {"settings": ["FRONTEND_URL=x"]}}'
run_step >/dev/null
expect "step: settings: that is no map becomes one invalid line" 'invalid entry of the provisioning data: kamerplanter: -> settings: is not a map' "$(layer)"

# The maintenance window (L17): reloaded when the layer changes it, on
# every boot, also without data.
step_case
cloud_init nocloud '{"kamerplanter": {"settings": {"UPDATE_WINDOW": "04:30"}}}'
echo 04:30 >"$SB/window"
expect "step: a provisioned window that differs reloads systemd" "0|systemctl daemon-reload" "$(run_step)|$(cat "$SB/systemctl-calls" 2>/dev/null)"
expect "step: and says so" yes "$(has 'maintenance window reloaded' "$(cat "$SB/out")")"
rm -f "$SB/run/cloud-init/"* "$SB/systemctl-calls"
expect "step: a later boot without data reloads as well, for the kept layer" "0|systemctl daemon-reload" "$(run_step)|$(cat "$SB/systemctl-calls" 2>/dev/null)"
printf '[Timer]\nOnCalendar=*-*-* 04:30:00\n' >"$SB/run/systemd/generator/kamerplanter-update-apply.timer.d/50-window.conf"
rm -f "$SB/systemctl-calls"
expect "step: no reload when the generator saw the window already" "0||UPDATE_WINDOW=04:30" \
    "$(run_step)|$(cat "$SB/systemctl-calls" 2>/dev/null)|$(layer)"

# --- ordering of the units (L17) ---
units=$image/usr/lib/systemd/system
expect "units: the configuration check runs once the network is up, without requiring it" "yes|yes|no" \
    "$(grep -qx 'Wants=network-online.target' "$units/kamerplanter-config.service" && echo yes)|$(grep -Eq '^After=.*\bnetwork-online\.target\b' "$units/kamerplanter-config.service" && echo yes)|$(grep -Eq '^(Requires|Requisite|BindsTo)=.*network-online' "$units/kamerplanter-config.service" && echo yes || echo no)"
expect "units: the configuration check is ordered after Avahi and pulls none in" "yes|no" \
    "$(grep -Eq '^After=.*\bavahi-daemon\.service\b' "$units/kamerplanter-config.service" && echo yes)|$(grep -Eq '^(Wants|Requires|Requisite|BindsTo|Upholds)=.*avahi' "$units/kamerplanter-config.service" && echo yes || echo no)"
expect "units: the configuration check runs after the provisioning step and not when it failed" "yes|yes" \
    "$(grep -Eq '^After=.*\bkamerplanter-provisioning\.service\b' "$units/kamerplanter-config.service" && echo yes)|$(grep -Eq '^Requires=.*\bkamerplanter-provisioning\.service\b' "$units/kamerplanter-config.service" && echo yes || echo no)"
expect "units: the step is ordered after cloud-init's network stage and never pulls cloud-init in" "yes|no" \
    "$(grep -Eq '^After=.*\bcloud-init-network\.service\b' "$units/kamerplanter-provisioning.service" 2>/dev/null && echo yes)|$(grep -Eq '^(Requires|Wants|Requisite|BindsTo)=.*cloud' "$units/kamerplanter-provisioning.service" 2>/dev/null && echo yes || echo no)"
expect "units: the step is started with the services and enabled in the image" "yes|yes" \
    "$(grep -qx 'WantedBy=kamerplanter.target' "$units/kamerplanter-provisioning.service" && echo yes)|$(grep -q 'kamerplanter-provisioning.service' "$root/image/Containerfile" && echo yes)"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
