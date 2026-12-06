#!/usr/bin/env bash
# The command trace of the copy of a first move (move_in in the disk service):
# runs move_in of DISKS (a copy of image/rootfs/usr/libexec/kamerplanter/disks)
# in a sandbox once per case below, with every command that touches a disk or
# a record replaced by a stub that writes its arguments to the trace, and
# prints the trace, the sandbox's path replaced by SANDBOX. tests/unit/disks.sh
# compares it with tests/unit/fixtures/move-copy.trace, the trace of move_in
# as it was before move_copy took endpoints (51840d4), so that the first move
# runs the same commands with the same arguments, in the same order (#22).
# To write the fixture from that release again:
#   git show 51840d4:image/rootfs/usr/libexec/kamerplanter/disks >/tmp/disks-51840d4
#   bash tests/unit/lib/move-trace.sh /tmp/disks-51840d4 >tests/unit/fixtures/move-copy.trace
#
# Usage: tests/unit/lib/move-trace.sh DISKS
set -uo pipefail

root=$(cd "$(dirname "$0")/../../.." && pwd)
disks=$1
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=image/rootfs/usr/libexec/kamerplanter/disks
. "$disks"
set +e

sb=$(mktemp -d) || exit 1
trap 'command rm -rf -- "$sb"' EXIT
trace=$sb/trace
mkdir -p "$sb/sys/etc" "$sb/sys/vol/arangodb_data" "$sb/sys/vol/valkey_data" "$sb/disk"
data_disk_places=(
    "etc $sb/sys/etc"
    "pinned $sb/sys/pinned"
    "volumes/arangodb_data $sb/sys/vol/arangodb_data"
    "volumes/valkey_data $sb/sys/vol/valkey_data"
)
mnt=$sb/disk label=kp-data unit=kamerplanter-data-disk.service records=$sb/records

# t NAME ARGS...: one line of the trace, every argument quoted (printf %q),
# so a newline or a NUL format in it stays visible.
t() {
    local line
    line=$(printf '%q ' "$@")
    printf '%s\n' "${line% }" >>"$trace"
}

# The stubs. case_ is the case being run; each stub fails where its case
# says so, and otherwise answers as a disk with room and a copy that matches.
# shellcheck disable=SC2329,SC2032 # every stub below is called by move_in, none through find
{
    cp() { t cp "$@"; [ "$case_" != cp-fails ]; }
    find() {
        t find "$@"
        local a="$*"
        case $a in
            *lost+found*)
                [ "$case_" != top-fails ] || return 1
                printf 'old\0a\nb\0'
                ;;
            *'! -type f'*) printf 'sub\ndir\0' ;;
            *-exec*) ;;
            *'%P'*) printf 'kamerplanter.env\0secrets.env\0' ;;
        esac
    }
    same_tree() { t same_tree "$@"; [ "$case_" != tree-differs ]; }
    du() {
        t du "$@"
        [ "$case_" != du-fails ] || return 1
        printf '1000\t%s\n' "${*: -1}"
    }
    sync() { t sync "$@"; [ "$case_" != sync-fails ]; }
    stat() {
        t stat "$@"
        if [ "$case_" = no-space ]; then echo '1 * 1'; else echo '1000000 * 4096'; fi
    }
    install() { t install "$@"; }
    mountpoint() { t mountpoint "$@"; [ "$case_" = mount-point ] && [ "${*: -1}" = "$sb/sys/etc" ]; }
    rm() { t rm "$@"; [ "$case_" != rm-fails ]; }
    cmp() { t cmp "$@"; [ "$case_" != cmp-differs ]; }
    services_running() { t services_running; [ "$case_" != running ] || printf 'kamerplanter-backend '; }
    move_get() {
        t move_get "$@"
        [ "$1" = MOVE_ID ] && [ "$case_" != legacy ] && echo 22222222-2222-4222-8222-222222222222
        return 0
    }
    appliance_id_ensure() {
        t appliance_id_ensure
        [ "$case_" != id-fails ] || return 1
        echo 11111111-1111-4111-8111-111111111111
    }
    write_move_id() { t write_move_id "$@"; [ "$case_" != move-id-fails ]; }
    unname_user_file() { t unname_user_file "$@"; [ "$case_" != unname-fails ]; }
    move_advance() { t move_advance "$@"; }
    log_event() { t log_event "$@"; }
    move_failed() { t move_failed "$@"; }
    abandon_move() { t abandon_move "$@"; }
    undo() { t undo; }
    die() { t die "$@"; exit 1; }
    now() { echo 2026-01-01T00:00:00Z; }
}

for case_ in ok legacy running mount-point top-fails rm-fails id-fails move-id-fails du-fails no-space \
    cp-fails sync-fails cmp-differs tree-differs unname-fails; do
    printf '== %s\n' "$case_" >>"$trace"
    first_use=0
    (
        set -e
        move_in
        t first_use "$first_use"
    ) >>"$trace" 2>&1
    printf '== %s: exit %s\n' "$case_" "$?" >>"$trace"
done
sed "s|$sb|SANDBOX|g" "$trace"
