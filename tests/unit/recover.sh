#!/usr/bin/env bash
# shellcheck disable=SC2329,SC2016 # the stubs are called by the functions under test; eval expands later
# Checks the recovery in place (spec/distribution-requirements/ E21,
# project/requirements/data-disk-recovery.md R5-R8): `disks recover`
# (image/rootfs/usr/libexec/kamerplanter/disks) with the readers and writers
# of recovery files in image/rootfs/usr/lib/kamerplanter/env.sh, with the
# real age and tar. Cases U11-U13 and U15 of the plan of #232 (U14, the update
# tool, is in tests/unit/backup.sh, beside its sandbox):
#   - U11 recover_refusal: an update undecided, a move, a switch or a
#     recovery unsettled, the data disk, the header, the passphrase, the
#     manifest, the KIND, no database (B5), the release of the data (R8, a
#     development build, unknown only with --force), user data of its own
#     (A3, R7, --force), the room; in that order
#   - U12 fresh_verdict and the pinned query; the query hands the database's
#     root password to arangosh on its standard input only
#   - U13 recover_transition; the placing and the return on trees as the
#     system disk and a data disk lay them out: what is kept, what is
#     placed, copied or renamed, the plan, each step repeated, a placing cut
#     short going on, one that fails returning, the health check's results,
#     what --force keeps until the cleanup
#   - the command end to end, from an export and from the backup disk (the
#     configuration of the newest current.kpr, OQ-7): staged, checked,
#     stated, confirmed, recorded, the unit restarted; refused with nothing
#     changed and no stage left for a wrong passphrase, user data without
#     --force, a database that cannot be asked, no confirmation, a file
#     changed, a backup that does not match its checksum, data of a newer
#     release, an update undecided, a copy without a database, not as root
#   - U15 past a lost data disk (case (b), --onto): recover_onto_refusal; the
#     commit that sets the lost disk's records aside (recover-from.env, its
#     key, move.env, its naming), a reset in it, a commit that fails half
#     way, the return that puts them back, the former disk once verified,
#     --onto DISK named once (and not over a naming made meanwhile); the
#     command refused without --onto, for an encrypted disk without
#     --unencrypted, for a naming elsewhere, a DISK not blank or too small,
#     and requested past it without asking the database; `disks name` and
#     `disks recovery export` refused while a recovery is unsettled
#   - no passphrase, identity or public key in an argument, output or file
# Needs age and age-keygen 1.3 or newer (ci.yml installs them), python3, jq,
# getfattr, flock and GNU tar; no root, no disk and no VM. Every unwrap runs age's
# scrypt (about 256 MiB and a second).
#
# Usage: tests/unit/recover.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=image/rootfs/usr/libexec/kamerplanter/disks
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
# shellcheck source=tests/unit/lib/age.sh
. "$root/tests/unit/lib/age.sh"
set +e

failures=0
expect() {  # expect NAME EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then
        printf 'ok    %s\n' "$1"
    else
        printf 'FAIL  %s\n      expected: %s\n      actual:   %s\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
starts() {  # starts NAME PREFIX ACTUAL
    if [[ $3 == "$2"* ]]; then expect "$1" "$2..." "$2..."; else expect "$1" "$2..." "$3"; fi
}
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
has() { if grep -qF -- "$1" "$2" 2>/dev/null; then echo yes; else echo no; fi; }  # has TEXT FILE

age_ready || exit 1
# Every call of env.sh's age_passphrase in this file runs the helper of the
# tree.
age_passphrase_helper=$root/image/rootfs/usr/lib/kamerplanter/age-passphrase.py
recovery_check_helper=$root/image/rootfs/usr/lib/kamerplanter/recovery-check.py
# The passphrases of the cases.
PASS='correct horse battery staple 42'
WRONG='a wrong passphrase of some length'
# The value the database container holds as its root password, in the cases
# of the query (U12).
DB_FIXTURE=FIXTURE_SETTING_database-value-of-the-test

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Every age, age-keygen, python3 and tar that runs is one of these: each notes
# its arguments in calls.log, in one write per line, then runs the real one.
mkdir -p "$work/bin"
for tool in age age-keygen python3 tar; do
    real=$(command -v "$tool")
    cat >"$work/bin/$tool" <<EOF
#!/bin/bash
printf 'ARGV %s%s\n' "$tool" "\$(printf ' %s' "\$@")" >>"$work/calls.log"
exec "$real" "\$@"
EOF
    chmod 0755 "$work/bin/$tool"
done
PATH=$work/bin:$PATH

wrapped=$(recovery_wrap "$PASS")
recipient=$(recovery_recipient "$PASS" "$wrapped")
expect "setup: a key wrapped with the passphrase" yes "$(recovery_recipient_ok "$recipient" && echo yes)"
ID=0d8b7c52-6f3e-4b1a-9a8e-3c1f2b4d5e6f
OTHER_ID=1e9c8d63-7a4f-4c2b-8b9f-4d2a3c5e6f70
d_of() { local s; s=$(printf '%64s' ''); printf 'sha256:%s' "${s// /$1}"; }  # d_of C: the digest of 64 times C
D=$(d_of a) E=$(d_of b)

# --- U11: recover_refusal --------------------------------------------------

# rf KEY=VALUE...: recover_refusal with the fields named, the others as an
# appliance that may be recovered.
rf() {
    local -A a=([pending]=1 [move]='' [switch]='' [recover]='' [data]=ok [origin]=backup [hdr]='' [unwrapped]=''
        [manifest]='' [kind]='' [database]='' [release]='' [running]=1.1.0 [fresh]='' [room]='' [need]='' [force]=0)
    local kv
    for kv in "$@"; do a[${kv%%=*}]=${kv#*=}; done
    recover_refusal "${a[pending]}" "${a[move]}" "${a[switch]}" "${a[recover]}" "${a[data]}" "${a[origin]}" \
        "${a[hdr]}" "${a[unwrapped]}" "${a[manifest]}" "${a[kind]}" "${a[database]}" "${a[release]}" \
        "${a[running]}" "${a[fresh]}" "${a[room]}" "${a[need]}" "${a[force]}"
}
expect "U11: an appliance that may be recovered, nothing known yet" "" "$(rf)"
expect "U11: everything known and in order" "" \
    "$(rf unwrapped=1 kind=backup database=1 release=1.1.0 fresh=fresh room=300 need=200)"
starts "U11: an update undecided" "an update is not decided yet" "$(rf pending=0)"
starts "U11: an update record that cannot be read" "an update is not decided yet" "$(rf pending=2)"
starts "U11: an undecided update wins over everything else" "an update is not decided yet" \
    "$(rf pending=0 switch=moved recover=placed data=missing unwrapped=0)"
for s in copying moved falling-back failed; do
    starts "U11: a move $s" "the move from the system disk onto the data disk is $s" "$(rf move=$s)"
done
for s in verified cleaned; do expect "U11: a move $s" "" "$(rf move=$s)"; done
for s in requested copying moved falling-back; do
    starts "U11: a switch $s" "a switch of the data disk is $s" "$(rf switch=$s)"
done
for s in verified failed; do expect "U11: a switch $s" "" "$(rf switch=$s)"; done
for s in requested placing placed falling-back; do
    starts "U11: a recovery $s" "a recovery is $s already" "$(rf recover=$s)"
done
for s in verified failed; do expect "U11: an earlier recovery $s" "" "$(rf recover=$s)"; done
expect "U11: no data disk: onto the system disk" "" "$(rf data=not-set-up)"
starts "U11: a data disk named, not set up yet" "a data disk is named but not set up yet" "$(rf data=named)"
starts "U11: the data disk set up and not in place (case b, PR 5)" "the data disk is set up but not in place" "$(rf data=missing)"
starts "U11: the data disk under another identity" "the data disk is mounted under another identity" "$(rf data=foreign)"
expect "U11: a header not taken" "the recovery file is not taken: it does not begin with the line" \
    "$(rf hdr='it does not begin with the line')"
expect "U11: a wrong passphrase" "the passphrase does not open the key wrapped in the recovery file" "$(rf unwrapped=0)"
expect "U11: a manifest that does not confirm the header" \
    "the recovery file does not hold what its header says: the header says another BACKUP than the manifest" \
    "$(rf unwrapped=1 manifest='the header says another BACKUP than the manifest')"
starts "U11: a copy of the configuration only (B5)" "the recovery file is a copy of the configuration only, without a database" \
    "$(rf unwrapped=1 kind=copy)"
expect "U11: an export where a copy beside a backup is asked for" "the recovery file is of KIND export, not backup" \
    "$(rf unwrapped=1 kind=export)"
expect "U11: an export from --from-export" "" "$(rf origin=export unwrapped=1 kind=export)"
starts "U11: no pre-update backup with it (B5)" "no pre-update backup comes with the recovery file" \
    "$(rf unwrapped=1 kind=backup database=0)"
starts "U11: data of a newer release (R8)" "its data is of release 1.2.0, newer than the running 1.1.0" \
    "$(rf release=1.2.0 running=1.1.0)"
starts "U11: data of a newer release, also with --force" "its data is of release 1.2.0, newer than the running 1.1.0" \
    "$(rf release=1.2.0 running=1.1.0 force=1)"
expect "U11: data of the same release" "" "$(rf release=1.1.0 running=1.1.0)"
expect "U11: data of an older release, migrated on start" "" "$(rf release=1.0.0 running=1.1.0)"
expect "U11: data of v1.0 on 1.1.0" "" "$(rf release=v1.0 running=1.1.0)"
starts "U11: a development build counts as older than every release" \
    "its data is of release 1.0.0, newer than the running unversioned build" "$(rf release=1.0.0 running=)"
starts "U11: data of a release not known" "the release of its data is not known (unknown)" "$(rf release=unknown)"
expect "U11: data of a release not known, with --force" "" "$(rf release=unknown force=1)"
expect "U11: an appliance without user data of its own" "" "$(rf fresh=fresh)"
expect "U11: user data of its own (R7)" \
    "this appliance holds user data of its own: its database holds an account other than the system account; recover with --force to overwrite it, which keeps what it replaces" \
    "$(rf fresh='data its database holds an account other than the system account')"
expect "U11: user data of its own, with --force" "" "$(rf fresh='data its database holds a plant' force=1)"
starts "U11: a database that cannot be asked counts as user data" \
    "this appliance holds user data of its own: the database could not be asked" \
    "$(rf fresh="$(fresh_verdict 1 '')")"
expect "U11: too little room" "the target has room for about 100 bytes, 200 are needed (the database, 10 % and 512 MiB)" \
    "$(rf room=100 need=200)"
expect "U11: room enough" "" "$(rf room=200 need=200)"
expect "U11: room not known (an export on standard input)" "" "$(rf room=100 need=)"
starts "U11: the passphrase is checked before the release" "the passphrase does not open" \
    "$(rf unwrapped=0 release=9.9.9)"
starts "U11: the release before user data" "its data is of release 2.0.0" \
    "$(rf release=2.0.0 fresh='data its database holds a plant')"

# --- U12: A3 ---------------------------------------------------------------

expect "U12: the query is pinned to the schema of the backend" \
    'RETURN [LENGTH(FOR u IN users FILTER u._key != "system-user" LIMIT 1 RETURN 1), LENGTH(FOR p IN plant_instances LIMIT 1 RETURN 1)]' \
    "$recover_aql"
expect "U12: no account but the system account and no plant" fresh "$(fresh_verdict 0 'KP-A3 [0,0]')"
expect "U12: after the password prompt, with a carriage return" fresh "$(fresh_verdict 0 $'Please specify a password: \nKP-A3 [0,0]\r')"
expect "U12: an account" "data its database holds an account other than the system account" "$(fresh_verdict 0 'KP-A3 [1,0]')"
expect "U12: a plant" "data its database holds a plant" "$(fresh_verdict 0 'KP-A3 [0,1]')"
expect "U12: both" "data its database holds an account other than the system account" "$(fresh_verdict 0 'KP-A3 [1,1]')"
expect "U12: the query failed" "data the database could not be asked whether it holds an account or a plant (the services must run)" \
    "$(fresh_verdict 1 'KP-A3 [0,0]')"
for out in '' 'KP-A3 [0,0,0]' 'KP-A3 [0, 0]' 'KP-A3 ["0",0]' 'KP-A3 null' 'KP-A3 [-1,0]' 'kp-a3 [0,0]' 'ArangoError 1203: collection or view not found'; do
    expect "U12: no answer that can be read ($out)" "data the database gave no answer this release can read about accounts and plants" \
        "$(fresh_verdict 0 "$out")"
done
# The query, through stand-ins: podman notes its arguments and runs the
# command it would run in the container, with the container's environment;
# arangosh notes its arguments, takes the first line of its standard input
# as the password, and answers only when it is the container's.
cat >"$work/bin/podman" <<EOF
#!/bin/bash
printf 'ARGV podman%s\n' "\$(printf ' %s' "\$@")" >>"$work/calls.log"
while [ \$# -gt 0 ] && [ "\$1" != arangodb ]; do shift; done
shift
export ARANGO_ROOT_PASSWORD=\$(cat "$work/db-fixture")
exec "\$@"
EOF
cat >"$work/bin/arangosh" <<EOF
#!/bin/bash
printf 'ARGV arangosh%s\n' "\$(printf ' %s' "\$@")" >>"$work/calls.log"
IFS= read -r line || exit 2
[ "\$(printf '%s' "\$line" | sha256sum)" = "\$(printf '%s' "\$(cat "$work/db-fixture")" | sha256sum)" ] || exit 3
printf 'Please specify a password: \n'
echo "KP-A3 [0,0]"
EOF
chmod 0755 "$work/bin/podman" "$work/bin/arangosh"
printf '%s' "$DB_FIXTURE" >"$work/db-fixture"
q=$(recover_fresh_query)
expect "U12: the query answers with the container's password on arangosh's standard input" "0|fresh" "$?|$(fresh_verdict 0 "$q")"
expect "U12: podman runs it in the container arangodb" yes \
    "$(grep -q '^ARGV podman --storage-opt=additionalimagestore=/usr/lib/bootc/storage exec arangodb sh -c ' "$work/calls.log" && echo yes)"
expect "U12: arangosh asks the database kamerplanter the pinned query" yes \
    "$(grep -F "^ARGV arangosh" "$work/calls.log" >/dev/null; grep -F -- "--server.database kamerplanter" "$work/calls.log" | grep -qF -- "$recover_aql" && echo yes)"
expect "U12: the password is in no argument" no "$(has "$DB_FIXTURE" "$work/calls.log")"
rm -f "$work/bin/podman" "$work/bin/arangosh"

# --- U13: the states and the placing ---------------------------------------

for row in none/request:requested verified/request:requested failed/request:requested \
    requested/start:placing placing/start:placing requested/abandon:failed placing/abandon:falling-back \
    placing/committed:placed placed/healthy:verified placed/unhealthy:falling-back placed/missing:placed \
    falling-back/returned:failed requested/request: placing/request: placed/request: falling-back/request: \
    none/start: requested/committed: placed/start: verified/healthy: failed/returned: falling-back/abandon:; do
    expect "U13: $row" "${row#*:}" "$(recover_transition "${row%%/*}" "$(cut -d: -f1 <<<"${row#*/}")")"
done

# appliance T: the paths of an appliance below T, as the globals of env.sh
# and disks name them, the system disk's locations below T/sys (the paths of
# data_disk_places) and a data disk mounted at T/mnt; the stubs note in
# T/calls what reaches the system.
appliance() {
    T=$1
    records=$T/disks lock=$T/disks.lock update_state=$T/update update_backups=$T/update/backups
    naming_file=$records/naming.env data_disk_record=$records/data.env data_disk_move=$records/move.env
    data_disk_switch=$records/switch.env data_disk_recover=$records/recover.env recovery_lock=$T/recovery.lock
    recovery_record=$records/recovery.env appliance_id_file=$records/appliance-id backup_disk_mount=$T/backup-disk
    recover_system_dir=$T/sys/var/lib/kamerplanter/recovery
    record=$records/data.env mnt=$T/mnt unit=kamerplanter-data-disk.service
    keys=$records/keys recover_from=$records/recover-from.env recover_from_key=$records/keys/recover-from.key
    data_disk_former=$records/former-disks
    data_disk_places=(
        "etc $T/sys/etc/kamerplanter"
        "pinned $T/sys/var/lib/kamerplanter/pinned"
        "volumes/arangodb_data $T/sys/var/lib/containers/storage/volumes/arangodb_data"
        "volumes/valkey_data $T/sys/var/lib/containers/storage/volumes/valkey_data"
    )
    mkdir -p "$records" "$update_backups"
}
# The stubs of what reaches the system; same_mount takes /etc for a mount of
# its own, as it is on the appliance.
stubs() {
    eval "real_role_vars() $(declare -f role_vars | tail -n +2)"
    role_vars() { real_role_vars "$@"; mnt=$T/mnt record=$records/$1.env; }
    .() { :; }
    id() { echo "${AS_UID:-0}"; }
    systemctl() { echo "systemctl $*" >>"$T/calls"; }
    switch_deploy_etc() { echo "deploy-etc $*" >>"$T/calls"; }
    system_places_label() { echo label >>"$T/calls"; }
    request_check() { echo check >>"$T/calls"; }
    restart_unit() { echo restart >>"$T/calls"; }
    former_relabel() { echo relabel >>"$T/calls"; }
    die() { echo "die $*" >>"$T/calls"; exit 1; }
    same_mount() {
        case $1 in */etc) return 1 ;; esac
        [ "$(stat -c %d -- "$1")" = "$(stat -c %d -- "$2")" ]
    }
}
# tree DIR WORD: the locations of data_disk_places below DIR as a layout
# (sys: the paths; disk: as on a data disk), each file holding WORD.
tree_at() {
    local dir=$1 word=$2 base
    for base in etc pinned volumes/arangodb_data/_data volumes/valkey_data/_data; do mkdir -p "$dir/$base"; done
    printf 'FIXTURE_SETTING=%s\n' "$word" >"$dir/etc/secrets.env"
    printf 'pin-%s\n' "$word" >"$dir/pinned/FIXTURE_PIN"
    printf 'db-%s\n' "$word" >"$dir/volumes/arangodb_data/_data/db"
    printf 'vk-%s\n' "$word" >"$dir/volumes/valkey_data/_data/vk"
}
sys_tree() {  # sys_tree WORD: the system disk's locations of T, holding WORD
    local p
    tree_at "$T/layout" "$1"
    mkdir -p "$T/sys/etc" "$T/sys/var/lib/kamerplanter" "$T/sys/var/lib/containers/storage/volumes"
    cp -a "$T/layout/etc" "$T/sys/etc/kamerplanter"
    cp -a "$T/layout/pinned" "$T/sys/var/lib/kamerplanter/pinned"
    for p in arangodb_data valkey_data; do cp -a "$T/layout/volumes/$p" "$T/sys/var/lib/containers/storage/volumes/$p"; done
    rm -rf "$T/layout"
}
# stage_of DIR WORD: a stage in DIR as cmd_recover leaves one.
stage_of() {
    tree_at "$T/layout" "$2"
    mkdir -p "$1/config" "$1/backup"
    mv "$T/layout/etc" "$1/config/kamerplanter"
    mv "$T/layout/pinned" "$1/config/pinned"
    mv "$T/layout/volumes/arangodb_data" "$T/layout/volumes/valkey_data" "$1/backup/"
    printf '1.1.0\n' >"$1/backup/data-disk-release"
    rm -rf "$T/layout"
}
# words_sys / words_disk: what each location of the system disk or the data
# disk holds now, "secrets|pin|db|vk".
words_of() {
    printf '%s|%s|%s|%s' "$(cat "$1/secrets.env" 2>/dev/null)" "$(cat "$2/FIXTURE_PIN" 2>/dev/null)" \
        "$(cat "$3/_data/db" 2>/dev/null)" "$(cat "$4/_data/vk" 2>/dev/null)"
}
words_sys() {
    words_of "$T/sys/etc/kamerplanter" "$T/sys/var/lib/kamerplanter/pinned" \
        "$T/sys/var/lib/containers/storage/volumes/arangodb_data" "$T/sys/var/lib/containers/storage/volumes/valkey_data"
}
words_disk() { words_of "$T/mnt/etc" "$T/mnt/pinned" "$T/mnt/volumes/arangodb_data" "$T/mnt/volumes/valkey_data"; }
OLD_WORDS='FIXTURE_SETTING=old|pin-old|db-old|vk-old'
NEW_WORDS='FIXTURE_SETTING=new|pin-new|db-new|vk-new'
RID=5a6b7c8d-1111-4222-8333-944455556666
# on T COMMAND...: COMMAND in a subshell, as the disk service on the
# appliance T.
on() {
    local t=$1
    shift
    (
        appliance "$t"
        stubs
        label=recovery
        "$@"
    )
}
requested() {  # requested TARGET [FORCED]: a recovery requested onto TARGET, its stage there
    recover_write --new STATE=requested ID=$RID SOURCE=export FILE=x.kpr TARGET="$1" BACKUP="$D" \
        TAKEN=2026-01-01T00:00:00Z DATA_RELEASE=1.1.0 FORCED="${2:-0}" REQUESTED=2026-01-02T00:00:00Z
    recover_dirs "$1" $RID
    stage_of "$recover_stage" new
}
state_of() { record_field STATE "$1/disks/recover.env"; }
field_of() { record_field "$2" "$1/disks/recover.env"; }

# Onto the system disk: placed, the plan, what is kept, repeated.
S=$work/sys1
on "$S" sys_tree old
on "$S" requested system
on "$S" recover_run system
before=$S/sys/var/lib/kamerplanter/recovery/before-$RID
expect "U13 system: placed, the restored data in the locations" "placed|$NEW_WORDS" "$(state_of "$S")|$(on "$S" words_sys)"
expect "U13 system: the plan: /etc/kamerplanter copied, the rest renamed" \
    "etc saved copy|pinned saved rename|volumes/arangodb_data saved rename|volumes/valkey_data saved rename" \
    "$(paste -sd'|' "$before/.plan")"
expect "U13 system: what it replaced is kept" "$OLD_WORDS" \
    "$(words_of "$before/etc" "$before/pinned" "$before/volumes/arangodb_data" "$before/volumes/valkey_data")"
expect "U13 system: the stage is gone; labelled, deployments written, the check requested" "no|label|deploy-etc write recover|check" \
    "$(exists "$S/sys/var/lib/kamerplanter/recovery/stage-$RID")|$(paste -sd'|' "$S/calls")"
expect "U13 system: /etc/kamerplanter stays the directory it was" yes \
    "$([ -d "$S/sys/etc/kamerplanter" ] && echo yes)"
expect "U13 system: placing again changes nothing" "0|$NEW_WORDS|$OLD_WORDS" \
    "$(on "$S" eval 'recover_dirs system $RID && recover_place system; echo $?' 2>/dev/null | tail -n1)|$(on "$S" words_sys)|$(words_of "$before/etc" "$before/pinned" "$before/volumes/arangodb_data" "$before/volumes/valkey_data")"
# The health check fails: back to what ran before (R6).
: >"$S/calls"
on "$S" recover_checked unhealthy "kamerplanter-backend is not running" >/dev/null
expect "U13 system: unhealthy: falling back, the unit restarted" "falling-back|kamerplanter-backend is not running|restart" \
    "$(state_of "$S")|$(field_of "$S" REASON)|$(paste -sd'|' "$S/calls")"
: >"$S/calls"
on "$S" recover_run system >/dev/null
expect "U13 system: returned: failed, what ran before is back, nothing kept" "failed|$OLD_WORDS|no|label|deploy-etc write recover" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(exists "$before")|$(paste -sd'|' "$S/calls")"
on "$S" eval 'recover_write STATE=falling-back; recover_run system' >/dev/null
expect "U13 system: returning again changes nothing" "failed|$OLD_WORDS" "$(state_of "$S")|$(on "$S" words_sys)"

# Healthy: verified; what it replaced goes at once, or after --force with the
# cleanup once its days have passed (OQ-8).
S=$work/sys2
on "$S" sys_tree old
on "$S" requested system
on "$S" recover_run system >/dev/null
on "$S" recover_checked healthy >/dev/null
before=$S/sys/var/lib/kamerplanter/recovery/before-$RID
expect "U13 healthy: verified, what it replaced deleted" "verified|no|yes|$NEW_WORDS" \
    "$(state_of "$S")|$(exists "$before")|$([ -n "$(field_of "$S" CLEANED)" ] && echo yes)|$(on "$S" words_sys)"
expect "U13 healthy: a second result is not taken" "0|verified" \
    "$(on "$S" recover_checked unhealthy x >/dev/null; echo $?)|$(state_of "$S")"
S=$work/sys3
on "$S" sys_tree old
on "$S" requested system 1
on "$S" recover_run system >/dev/null
on "$S" recover_checked healthy >/dev/null
before=$S/sys/var/lib/kamerplanter/recovery/before-$RID
expect "U13 --force: verified, what it replaced kept and named" "verified|yes|$before" \
    "$(state_of "$S")|$(exists "$before")|$(field_of "$S" KEPT)"
on "$S" recover_cleanup 7 >/dev/null
expect "U13 --force: kept by the cleanup before its days" "yes|" "$(exists "$before")|$(field_of "$S" CLEANED)"
on "$S" recover_write VERIFIED=2000-01-01T00:00:00Z
on "$S" recover_cleanup 7 >/dev/null
expect "U13 --force: deleted by the cleanup after its days" "no||yes" \
    "$(exists "$before")|$(field_of "$S" KEPT)|$([ -n "$(field_of "$S" CLEANED)" ] && echo yes)"

# A placing that fails returns; one cut short by a reset goes on.
S=$work/sys4
on "$S" sys_tree old
on "$S" requested system
on "$S" eval 'mv() { if [[ $3 == *stage-*/backup/valkey_data ]]; then return 1; fi; command mv "$@"; }; recover_run system' >/dev/null
expect "U13 a placing that fails: failed, what ran before is back, nothing kept" "failed|$OLD_WORDS|no|no" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(exists "$S/sys/var/lib/kamerplanter/recovery/before-$RID")|$(exists "$S/sys/var/lib/kamerplanter/recovery/stage-$RID")"
expect "U13 a placing that fails: the reason names the location" yes \
    "$(field_of "$S" REASON | grep -q 'stage-.*/backup/valkey_data could not be placed' && echo yes)"
S=$work/sys5
on "$S" sys_tree old
on "$S" requested system
on "$S" eval 'mv() { if [[ $3 == *stage-*/backup/valkey_data ]]; then return 1; fi; command mv "$@"; }; recover_abandon() { exit 3; }; recover_run system' >/dev/null
expect "U13 a reset while placing: left placing, part of it moved, the rest kept aside" "placing|FIXTURE_SETTING=new|pin-new|db-new|" \
    "$(state_of "$S")|$(on "$S" words_sys)"
on "$S" recover_run system >/dev/null
expect "U13 a reset while placing: the next start goes on" "placed|$NEW_WORDS|$OLD_WORDS" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(b=$S/sys/var/lib/kamerplanter/recovery/before-$RID; words_of "$b/etc" "$b/pinned" "$b/volumes/arangodb_data" "$b/volumes/valkey_data")"
S=$work/sys6
on "$S" sys_tree old
on "$S" requested system
rm -rf "$S/sys/var/lib/kamerplanter/recovery/stage-$RID"
on "$S" recover_run system >/dev/null
expect "U13 the stage gone before placing: failed, nothing changed" "failed|$OLD_WORDS" "$(state_of "$S")|$(on "$S" words_sys)"
S=$work/sys7
on "$S" sys_tree old
on "$S" requested system
: >"$S/disks/data.env"
on "$S" recover_run system >/dev/null
expect "U13 a data disk set up since the request: failed, nothing changed" "failed|$OLD_WORDS|yes" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(field_of "$S" REASON | grep -q 'a data disk is set up since' && echo yes)"
S=$work/sys8
on "$S" sys_tree old
on "$S" requested system
rm -rf "$S/sys/var/lib/containers/storage/volumes/valkey_data"
on "$S" recover_run system >/dev/null
on "$S" eval 'recover_checked unhealthy x; recover_run system' >/dev/null
expect "U13 a location new to the recovery is taken away again on the return" "failed|no" \
    "$(state_of "$S")|$(exists "$S/sys/var/lib/containers/storage/volumes/valkey_data")"
# A recovery onto another target is not run here.
S=$work/sys9
on "$S" sys_tree old
on "$S" requested data
on "$S" recover_run system >/dev/null
expect "U13 a recovery onto the data disk is not placed on the system disk" "requested|$OLD_WORDS" "$(state_of "$S")|$(on "$S" words_sys)"

# Onto the data disk in place: every location renamed on the disk.
S=$work/disk1
mkdir -p "$S"
on "$S" eval 'tree_at "$T/mnt" old; requested data; recover_run data' >/dev/null
expect "U13 data disk: placed, the restored data on the disk" "placed|$NEW_WORDS" "$(state_of "$S")|$(on "$S" words_disk)"
expect "U13 data disk: every location renamed; no label or deployment of the system disk touched" \
    "etc saved rename|pinned saved rename|volumes/arangodb_data saved rename|volumes/valkey_data saved rename|check" \
    "$(paste -sd'|' "$S/mnt/recovery-before-$RID/.plan")|$(paste -sd'|' "$S/calls")"
on "$S" eval 'recover_checked unhealthy x; recover_run data' >/dev/null
expect "U13 data disk: returned" "failed|$OLD_WORDS|no" "$(state_of "$S")|$(on "$S" words_disk)|$(exists "$S/mnt/recovery-before-$RID")"

# --- the command, end to end -----------------------------------------------

# source_appliance DIR: the appliance a recovery file comes from: its
# configuration, its pins, its ID, its recovery key, and a pre-update backup
# D in DIR/backup-disk/update-backup/D with its record; prints the lines of
# `kamerplanter-update export-source` for it.
source_appliance() {
    local b sums legacy full
    appliance "$1"
    recovery_etc=$T/sys/etc/kamerplanter recovery_pins=$T/sys/var/lib/kamerplanter/pinned
    mkdir -p "$recovery_etc" "$recovery_pins"
    printf 'FIXTURE_SETTING=from-the-source\n' >"$recovery_etc/secrets.env"
    printf 'DATA_DISK=/dev/disk/by-id/virtio-old\nKAMERPLANTER_MODE=full\n' >"$recovery_etc/kamerplanter.env"
    printf 'pin-from-the-source\n' >"$recovery_pins/FIXTURE_PIN"
    printf '%s\n' "$ID" >"$appliance_id_file"
    printf 'SCHEME=%s\nRECIPIENT=%s\nWRAPPED=%s\nSET=2026-01-01T00:00:00Z\nGENERATION=1\n' \
        "$recovery_scheme" "$recipient" "$wrapped" >"$recovery_record"
    b=$backup_disk_mount/update-backup/$D
    mkdir -p "$b/arangodb_data/_data/sub" "$b/valkey_data/_data"
    printf 'db-from-the-source\n' >"$b/arangodb_data/_data/db"
    printf 'x\n' >"$b/arangodb_data/_data/sub/x"
    ln "$b/arangodb_data/_data/sub/x" "$b/arangodb_data/_data/sub/x-link"
    printf 'vk-from-the-source\n' >"$b/valkey_data/_data/vk"
    printf '1.1.0\n' >"$b/data-disk-release"
    sums=$(backup_checksums both "$b" .)
    read -r legacy full <<<"$sums"
    printf 'LOCATION=backup-disk\nUUID=bbbbbbbb-0000-4000-8000-000000000000\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=2026-01-01T00:00:00Z\nTO=%s\n' \
        "$legacy" "$full" "$E" >"$update_backups/$D"
    printf 'BACKUP=%s\nDIR=%s\nDATA_RELEASE=1.1.0\nRELEASE=1.1.0\nBACKUP_LOCATION=backup-disk\nBACKUP_DISK_UUID=bbbbbbbb-0000-4000-8000-000000000000\nBACKUP_SHA256=%s\nBACKUP_SHA256_FULL=%s\nBACKUP_TAKEN=2026-01-01T00:00:00Z\nBACKUP_TO=%s\nVOLUMES=arangodb_data valkey_data\n' \
        "$D" "$b" "$legacy" "$full" "$E"
}
SRC=$work/source
(
    stubs
    source_appliance "$SRC" >"$work/source.lines"
    src=$(cat "$work/source.lines")
    recovery_export_write "$ID" 1.1.0 "$src" >"$work/export.kpr"
    # A copy beside the backup, then a newer configuration in current.kpr.
    recovery_backup_copy "$D" "$update_backups/$D" 1.1.0 1.1.0 "arangodb_data valkey_data"
    sleep 1
    printf 'FIXTURE_SETTING=newer-than-the-backup\n' >"$recovery_etc/secrets.env"
    recovery_write current.kpr copy "" 1.1.0 "$ID" RELEASE=1.1.0 WRITTEN_BY=test >/dev/null
    # An export whose backup was changed after its checksum was recorded.
    printf 'changed\n' >>"$backup_disk_mount/update-backup/$D/valkey_data/_data/vk"
    recovery_export_write "$ID" 1.1.0 "$src" >"$work/export-changed.kpr"
    printf 'vk-from-the-source\n' >"$backup_disk_mount/update-backup/$D/valkey_data/_data/vk"
)
expect "setup: an export, a copy beside the backup and current.kpr" "yes|yes|yes|yes" \
    "$([ -s "$work/export.kpr" ] && echo yes)|$([ -s "$work/export-changed.kpr" ] && echo yes)|$(exists "$SRC/backup-disk/recovery/$D.kpr")|$(exists "$SRC/backup-disk/recovery/current.kpr")"
python3 -I -c 'import sys
d = bytearray(open(sys.argv[1], "rb").read())
d[len(d) - 100] ^= 1
open(sys.argv[2], "wb").write(bytes(d))' "$work/export.kpr" "$work/export-damaged.kpr"
# recover_on DIR STDIN ARGS...: `disks recover ARGS` as root on a fresh
# appliance below DIR (its system disk holding "old", no data disk), with
# STDIN as its standard input; its messages in DIR.out. A3_OUT and A3_RC are
# what the database answers, RUNNING the release that runs. Prints the exit
# status.
recover_on() {
    local dir=$1 input=$2
    shift 2
    (
        appliance "$dir"
        stubs
        sys_tree old
        recover_fresh_query() { printf '%s\n' "${A3_OUT-KP-A3 [0,0]}"; return "${A3_RC:-0}"; }
        recover_running_release() { printf '%s' "${RUNNING-1.1.0}"; }
        # Case (b): a lost data disk (LOST_DISK), what else names a data
        # disk (SOURCES), and the disk of --onto DISK (ONTO_WHY, ONTO_ROOM).
        switch_sources() { printf '%s' "${SOURCES-}"; }
        owner_problem() { :; }
        recover_onto_check() { onto_why=${ONTO_WHY-} onto_room=${ONTO_ROOM:-999999999999}; }
        if [ -n "${LOST_DISK-}" ]; then
            printf 'LABEL=kp-data\nTYPE=ext4\nUUID=%s\nENCRYPTION=%s\n' "$LOST" "${LOST_ENC:-none}" >"$records/data.env"
            printf 'DATA_DISK=/dev/disk/by-id/virtio-lost\n' >"$naming_file"
        fi
        if [ -n "${BACKUP_DISK-}" ]; then
            mkdir -p "$backup_disk_mount"
            cp -a "$BACKUP_DISK/." "$backup_disk_mount/"
            printf 'UUID=bbbbbbbb-0000-4000-8000-000000000000\n' >"$records/backup.env"
            mount_present() { true; }
            mounted_uuid() { echo bbbbbbbb-0000-4000-8000-000000000000; }
        fi
        if [ -n "${PENDING-}" ]; then mkdir -p "$update_state" && printf '%s\n' "$PENDING" >"$update_state/pending"; fi
        cmd_recover "$@" <<<"$input" >"$dir.out" 2>&1
    )
    echo $?
}
no_trace() {  # no_trace DIR: no record, no stage, the system disk as it was
    echo "$(exists "$1/disks/recover.env")|$(ls -A "$1/sys/var/lib/kamerplanter/recovery" 2>/dev/null)|$(T=$1; data_disk_places=(
        "etc $T/sys/etc/kamerplanter" "pinned $T/sys/var/lib/kamerplanter/pinned"
        "volumes/arangodb_data $T/sys/var/lib/containers/storage/volumes/arangodb_data"
        "volumes/valkey_data $T/sys/var/lib/containers/storage/volumes/valkey_data"); words_sys)"
}
said() { grep -qF -- "$2" "$1.out" && echo yes || echo no; }  # said DIR TEXT

# From an export: staged, checked, stated, recorded, the unit restarted.
R=$work/r1
rc=$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")
stage=$R/sys/var/lib/kamerplanter/recovery/stage-$(field_of "$R" ID)
expect "export: requested (the restart is a stand-in), its record" \
    "1|requested|export|system|$D|1.1.0|0|$work/export.kpr" \
    "$rc|$(state_of "$R")|$(field_of "$R" SOURCE)|$(field_of "$R" TARGET)|$(field_of "$R" BACKUP)|$(field_of "$R" DATA_RELEASE)|$(field_of "$R" FORCED)|$(field_of "$R" FILE)"
expect "export: the unit restarted, the services started" "yes|yes" \
    "$(has 'systemctl restart kamerplanter-data-disk.service' "$R/calls")|$(has 'systemctl start --no-block kamerplanter.target' "$R/calls")"
expect "export: staged: configuration, pins, both volumes with the hard link" \
    "FIXTURE_SETTING=from-the-source|pin-from-the-source|db-from-the-source|vk-from-the-source|yes" \
    "$(words_of "$stage/config/kamerplanter" "$stage/config/pinned" "$stage/backup/arangodb_data" "$stage/backup/valkey_data")|$([ "$stage/backup/arangodb_data/_data/sub/x" -ef "$stage/backup/arangodb_data/_data/sub/x-link" ] && echo yes)"
expect "export: the disk naming of the other appliance commented out" "yes|yes" \
    "$(grep -qx '# DATA_DISK=/dev/disk/by-id/virtio-old' "$stage/config/kamerplanter/kamerplanter.env" && echo yes)|$(has KAMERPLANTER_MODE=full "$stage/config/kamerplanter/kamerplanter.env")"
expect "export: the statement says what is restored and what is lost (R5)" "yes|yes|yes" \
    "$(said "$R" "  database  the pre-update backup of ${D:7:12}, taken 2026-01-01T00:00:00Z, data of release 1.1.0 (arangodb_data valkey_data)")|$(said "$R" '  lost      everything written after 2026-01-01T00:00:00Z is not in it')|$(said "$R" '  onto      the system disk')"
on "$R" recover_run system >/dev/null
expect "export: placed by the unit" "placed|FIXTURE_SETTING=from-the-source|pin-from-the-source|db-from-the-source|vk-from-the-source" \
    "$(state_of "$R")|$(on "$R" words_sys)"
expect "export: a second recovery is refused while the first is not settled" "1|yes" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'a recovery is placed already')"

# From an export whose key is hybrid, which a later release sets and this one
# reads (#255).
hybrid=$(hybrid_wrap "$PASS")
hybrid_recipient=$(recovery_recipient "$PASS" "$hybrid")
(
    stubs
    recipient=$hybrid_recipient wrapped=$hybrid source_appliance "$work/hybrid-source" >"$work/hybrid-source.lines"
    recovery_export_write "$ID" 1.1.0 "$(cat "$work/hybrid-source.lines")" >"$work/export-hybrid.kpr"
)
R=$work/r1h
rc=$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export-hybrid.kpr")
on "$R" recover_run system >/dev/null
expect "export with a hybrid key: requested, then placed by the unit" \
    "age1pq1|1|placed|FIXTURE_SETTING=from-the-source|pin-from-the-source|db-from-the-source|vk-from-the-source" \
    "${hybrid_recipient:0:7}|$rc|$(state_of "$R")|$(on "$R" words_sys)"

# From the backup disk: the database beside the copy, the configuration of
# the newest current.kpr (OQ-7).
R=$work/r2
rc=$(BACKUP_DISK=$SRC/backup-disk recover_on "$R" "$PASS"$'\nyes' --from-backup)
stage=$R/sys/var/lib/kamerplanter/recovery/stage-$(field_of "$R" ID)
expect "backup disk: requested, from the copy beside the backup" "1|requested|backup|$D.kpr|yes" \
    "$rc|$(state_of "$R")|$(field_of "$R" SOURCE)|$(field_of "$R" FILE)|$(field_of "$R" CONFIG_FROM | grep -q '^current.kpr of ' && echo yes)"
expect "backup disk: the configuration of current.kpr, the database of the backup" \
    "FIXTURE_SETTING=newer-than-the-backup|pin-from-the-source|db-from-the-source|vk-from-the-source" \
    "$(words_of "$stage/config/kamerplanter" "$stage/config/pinned" "$stage/backup/arangodb_data" "$stage/backup/valkey_data")"
# current.kpr of another installation is not taken.
mkdir -p "$work/other-disk"
cp -a "$SRC/backup-disk/." "$work/other-disk/"
(
    stubs
    source_appliance "$work/other" >/dev/null
    backup_disk_mount=$work/other-disk
    printf '%s\n' "$OTHER_ID" >"$appliance_id_file"
    printf 'FIXTURE_SETTING=another-installation\n' >"$recovery_etc/secrets.env"
    recovery_write current.kpr copy "" 1.1.0 "$OTHER_ID" RELEASE=1.1.0 >/dev/null
)
R=$work/r3
rc=$(BACKUP_DISK=$work/other-disk recover_on "$R" "$PASS"$'\nyes' --from-backup --backup "$D")
stage=$R/sys/var/lib/kamerplanter/recovery/stage-$(field_of "$R" ID)
expect "backup disk: current.kpr of another installation: the configuration beside the backup" \
    "1|$D.kpr|FIXTURE_SETTING=from-the-source" "$rc|$(field_of "$R" CONFIG_FROM)|$(cat "$stage/config/kamerplanter/secrets.env")"
R=$work/r4
expect "backup disk: --backup of a backup without its copy refused" "1|yes|no||$OLD_WORDS" \
    "$(BACKUP_DISK=$SRC/backup-disk recover_on "$R" "$PASS"$'\nyes' --from-backup --backup "$E")|$(said "$R" "$E.kpr is not a regular file")|$(no_trace "$R")"
R=$work/r5
expect "no backup disk: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-backup)|$(said "$R" 'the backup disk is not set up and in place')|$(no_trace "$R")"

# Refused, with nothing changed and no stage left.
R=$work/n1
expect "a wrong passphrase: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$WRONG"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'the passphrase does not open the key wrapped in the recovery file')|$(no_trace "$R")"
R=$work/n2
expect "no passphrase: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" '' --from-export "$work/export.kpr")|$(said "$R" 'no passphrase given')|$(no_trace "$R")"
R=$work/n3
expect "user data of its own, without --force: refused (R7)" "1|yes|no||$OLD_WORDS" \
    "$(A3_OUT='KP-A3 [1,0]' recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'this appliance holds user data of its own: its database holds an account other than the system account')|$(no_trace "$R")"
R=$work/n4
expect "a database that cannot be asked, without --force: refused" "1|yes|no||$OLD_WORDS" \
    "$(A3_RC=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'the database could not be asked')|$(no_trace "$R")"
R=$work/f1
expect "user data of its own, with --force: requested, FORCED, the statement says what is found and kept" "1|requested|1|yes|yes" \
    "$(A3_OUT='KP-A3 [0,2]' recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --force)|$(state_of "$R")|$(field_of "$R" FORCED)|$(said "$R" '  found     its database holds a plant; --force overwrites it')|$(said "$R" 'until UPDATE_BACKUP_KEEP_DAYS after the services passed the health check')"
R=$work/n5
expect "no confirmation: cancelled" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nno' --from-export "$work/export.kpr")|$(said "$R" 'cancelled')|$(no_trace "$R")"
R=$work/n6
expect "no confirmation line at all: cancelled" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS" --from-export "$work/export.kpr")|$(said "$R" 'cancelled')|$(no_trace "$R")"
R=$work/n7
expect "a changed byte: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export-damaged.kpr")|$(said "$R" 'could not be decrypted and unpacked whole')|$(no_trace "$R")"
R=$work/n8
expect "a backup changed after its checksum was recorded: refused (R6)" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export-changed.kpr")|$(said "$R" 'the pre-update backup does not match the checksum recorded when it was taken')|$(no_trace "$R")"
R=$work/n9
expect "data of a newer release: refused (R8)" "1|yes|no||$OLD_WORDS" \
    "$(RUNNING=1.0.0 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'its data is of release 1.1.0, newer than the running 1.0.0')|$(no_trace "$R")"
R=$work/n10
expect "an update undecided: refused before the passphrase" "1|yes|no|no||$OLD_WORDS" \
    "$(PENDING="$D $E checking" recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'an update is not decided yet')|$(said "$R" 'opening the key')|$(no_trace "$R")"
R=$work/n11
expect "a copy of the configuration only: refused (B5)" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$SRC/backup-disk/recovery/current.kpr")|$(said "$R" 'a copy of the configuration only, without a database')|$(no_trace "$R")"
R=$work/n12
expect "not as root: refused" "1|yes|no||$OLD_WORDS" \
    "$(AS_UID=1000 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'disks recover must be run as root')|$(no_trace "$R")"
R=$work/n13
expect "no file: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/none.kpr")|$(said "$R" 'cannot be read as a file')|$(no_trace "$R")"
R=$work/n14
expect "--backup with an export: usage" 2 "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --backup "$D")"
# An export on standard input asks on the terminal; without one (setsid: no
# controlling terminal) it is refused.
cat >"$work/recover-driver.sh" <<EOF
# recover-driver.sh DIR ARGS...: disks recover ARGS as root, its records below DIR.
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
R=\$1
shift
records=\$R/disks lock=\$R/disks.lock update_state=\$R/update recovery_lock=\$R/recovery.lock naming_file=\$R/disks/naming.env
data_disk_move=\$R/disks/move.env data_disk_switch=\$R/disks/switch.env data_disk_recover=\$R/disks/recover.env recover_system_dir=\$R/recovery
id() { echo 0; }
.() { :; }
systemctl() { :; }
mkdir -p "\$records"
cmd_recover "\$@"
EOF
R=$work/n15
expect "an export on standard input without a terminal: refused" "1|yes|no|" \
    "$(setsid -w bash "$work/recover-driver.sh" "$R" --from-export - <"$work/export.kpr" >"$R.out" 2>&1; echo $?)|$(said "$R" 'the passphrase is asked for on the terminal, and there is none')|$(exists "$R/disks/recover.env")|$(ls -A "$R/recovery" 2>/dev/null)"

# --- U15: past a lost data disk (case (b), --onto) -------------------------

LOST=c0ffee00-1111-4222-8333-944455556666
LOST_NAME=/dev/disk/by-id/virtio-lost
NEW_DISK=/dev/disk/by-id/virtio-new
expect "U15: --onto past a lost disk may go on" "" "$(rf data=lost)"
starts "U15: a lost disk without --onto names --onto" \
    "the data disk is set up but not in place (see: systemctl status kamerplanter-data-disk.service); to recover without it, give --onto system" \
    "$(rf data=missing)"
for row in "ok|||0|" "not-set-up|||0|" "lost|system|none|0|" "lost|$NEW_DISK|none|0|" "lost|system|luks2|1|" "missing|system|none|0|" \
    "foreign|system|none|0|" "ok|system||0|--onto is for a data disk that is set up and not in place" \
    "not-set-up|$NEW_DISK||0|--onto is for a data disk that is set up and not in place" \
    "ok|||1|--unencrypted goes with --onto" "lost|system|none|1|--unencrypted is for a lost data disk that was encrypted" \
    "lost|system|luks2|0|the lost data disk was encrypted (LUKS2), and the recovery restores its data onto the system disk unencrypted; give --unencrypted to recover so" \
    "lost|$NEW_DISK|luks2|0|the lost data disk was encrypted (LUKS2), and the recovery restores its data onto the system disk unencrypted, until the move onto $NEW_DISK has passed its health check and its keeping period; give --unencrypted to recover so"; do
    IFS='|' read -r a b c e want <<<"$row"
    starts "U15 recover_onto_refusal $a, --onto '${b}', ${c:-no} encryption, --unencrypted $e" "$want" "$(recover_onto_refusal "$a" "$b" "$c" "$e")"
    if [ -z "$want" ]; then expect "U15 recover_onto_refusal $a, --onto '${b}': nothing to refuse" "" "$(recover_onto_refusal "$a" "$b" "$c" "$e")"; fi
done

# lost_requested ONTO: on T, a data disk set up (encrypted, its key stored,
# named, a move of it recorded) and not in place, and a recovery past it
# requested onto the system disk, with --onto ONTO, its stage there; the
# record of the lost disk kept as the command keeps it.
lost_requested() {
    sys_tree old
    mkdir -p "$keys"
    printf 'LABEL=kp-data\nTYPE=ext4\nUUID=%s\nENCRYPTION=luks2\nNAMED=%s\n' "$LOST" "$LOST_NAME" >"$record"
    printf 'lost-disk-key-fixture\n' >"$keys/data.key"
    printf 'DATA_DISK=%s\nDATA_DISK_FORCE=1\nBACKUP_DISK=/dev/disk/by-id/virtio-bk\n' "$LOST_NAME" >"$naming_file"
    printf 'STATE=cleaned\nMOVE_ID=%s\n' "$ID" >"$data_disk_move"
    cp "$record" "$recover_from"
    recover_write --new STATE=requested ID=$RID SOURCE=export FILE=x.kpr TARGET=system ONTO="$1" BACKUP="$D" \
        TAKEN=2026-01-01T00:00:00Z DATA_RELEASE=1.1.0 FORCED=0 UNENCRYPTED=1 LOST_UUID=$LOST LOST_ENCRYPTION=luks2 \
        LOST_NAMING="$LOST_NAME" REQUESTED=2026-01-02T00:00:00Z
    recover_dirs system $RID
    stage_of "$recover_stage" new
}
# lost_records T: the records of T as "data.env|recover-from.env|data.key|
# recover-from.key|move.env|archived move.env|naming.env|former-disks".
lost_records() {
    local r=$1/disks
    printf '%s|%s|%s|%s|%s|%s|%s|%s' "$(exists "$r/data.env")" "$(exists "$r/recover-from.env")" "$(exists "$r/keys/data.key")" \
        "$(exists "$r/keys/recover-from.key")" "$(exists "$r/move.env")" "$(exists "$r/move-before-recover-$RID.env")" \
        "$(grep -v '^#' "$r/naming.env" 2>/dev/null | paste -sd,)" "$(cut -d' ' -f1,2,3,5 "$r/former-disks" 2>/dev/null | paste -sd,)"
}
# The commit: placed on the system disk; the records name no data disk.
S=$work/lost1
mkdir -p "$S"
on "$S" lost_requested system
on "$S" recover_run system >/dev/null
expect "U15 commit: placed on the system disk, the restored data in the locations" "placed|$NEW_WORDS" "$(state_of "$S")|$(on "$S" words_sys)"
expect "U15 commit: data.env, the key, move.env and the naming of the lost disk set aside; not yet a former disk" \
    "no|yes|no|yes|no|yes|BACKUP_DISK=/dev/disk/by-id/virtio-bk|" "$(lost_records "$S")"
expect "U15 commit: the key kept byte for byte" lost-disk-key-fixture "$(cat "$S/disks/keys/recover-from.key")"
expect "U15 commit: labelled, deployments written, the check requested; nothing relabelled" "label|deploy-etc write recover|check" \
    "$(paste -sd'|' "$S/calls")"
# Healthy: verified, the lost disk a former disk (pending its label), its
# record and its key gone; --onto system names no disk.
: >"$S/calls"
on "$S" recover_checked healthy >/dev/null
expect "U15 healthy: verified, a former disk pending its label, record and key gone, move.env kept aside, no disk named" \
    "verified|no|no|no|no|no|yes|BACKUP_DISK=/dev/disk/by-id/virtio-bk|$LOST former $RID pending|relabel" \
    "$(state_of "$S")|$(lost_records "$S")|$(paste -sd'|' "$S/calls")"
expect "U15 healthy: the status names the former data disk" yes \
    "$(on "$S" recover_status | grep -qxF "  past the lost data disk $LOST, a former data disk now (labelled kp-data-former once it is attached)" && echo yes)"
on "$S" recover_settle >/dev/null
expect "U15 settle: a later start changes nothing" "verified|no|no|no|no|no|yes|BACKUP_DISK=/dev/disk/by-id/virtio-bk|$LOST former $RID pending|" \
    "$(state_of "$S")|$(lost_records "$S")|$(field_of "$S" HANDED)"

# A reset between the commit's records and its record: the next start
# completes it.
S=$work/lost2
mkdir -p "$S"
on "$S" lost_requested system
on "$S" eval 'eval "real_advance() $(declare -f recover_advance | tail -n +2)"; recover_advance() { [ "$1" != committed ] || exit 3; real_advance "$@"; }; recover_run system' >/dev/null
expect "U15 a reset before the commit is recorded: placing, the records set aside already" \
    "placing|no|yes|no|yes|no|yes|BACKUP_DISK=/dev/disk/by-id/virtio-bk|" "$(state_of "$S")|$(lost_records "$S")"
on "$S" recover_run system >/dev/null
expect "U15 a reset before the commit is recorded: the next start commits" "placed|$NEW_WORDS|no|yes|no|yes|no|yes|BACKUP_DISK=/dev/disk/by-id/virtio-bk|" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(lost_records "$S")"

# Unhealthy: back to what ran before, the lost disk set up again (and missing
# again, E12), its naming without the force, nothing of it a former disk.
S=$work/lost3
mkdir -p "$S"
on "$S" lost_requested system
on "$S" recover_run system >/dev/null
on "$S" recover_checked unhealthy "kamerplanter-backend is not running" >/dev/null
on "$S" recover_run system >/dev/null
expect "U15 fallback: failed, what ran before is back, the records name the lost disk again" \
    "failed|$OLD_WORDS|yes|yes|yes|no|yes|no|DATA_DISK=$LOST_NAME,BACKUP_DISK=/dev/disk/by-id/virtio-bk|" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(lost_records "$S")"
expect "U15 fallback: data.env and the key as they were" "yes|lost-disk-key-fixture" \
    "$(cmp -s "$S/disks/data.env" "$S/disks/recover-from.env" && echo yes)|$(cat "$S/disks/keys/data.key")"
on "$S" recover_settle >/dev/null
expect "U15 fallback: the next start deletes the record kept at the request" "yes|no" \
    "$(exists "$S/disks/data.env")|$(exists "$S/disks/recover-from.env")"
on "$S" eval 'recover_write STATE=falling-back; recover_run system' >/dev/null
expect "U15 fallback: returning again changes nothing" "failed|$OLD_WORDS|yes|no|yes|no|yes|no" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(lost_records "$S" | cut -d'|' -f1-6)"

# A commit that fails half way returns what it set aside already.
S=$work/lost4
mkdir -p "$S"
on "$S" lost_requested system
on "$S" eval 'mv() { if [[ ${4-} == *move-before-recover-* ]]; then return 1; fi; command mv "$@"; }; recover_run system' >/dev/null
expect "U15 a commit that fails: failed, what ran before and the records of the lost disk back" \
    "failed|$OLD_WORDS|yes|yes|yes|no|yes|no|DATA_DISK=$LOST_NAME,DATA_DISK_FORCE=1,BACKUP_DISK=/dev/disk/by-id/virtio-bk|" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(lost_records "$S")"
expect "U15 a commit that fails: the reason names it" yes \
    "$(field_of "$S" REASON | grep -qF "could not be kept as $S/disks/move-before-recover-$RID.env" && echo yes)"

# Abandoned before anything moved: nothing of the lost disk changed.
S=$work/lost5
mkdir -p "$S"
on "$S" lost_requested system
rm -rf "$S/sys/var/lib/kamerplanter/recovery/stage-$RID"
on "$S" recover_run system >/dev/null
on "$S" recover_settle >/dev/null
expect "U15 the stage gone: failed, the lost disk's records untouched, the kept record gone" \
    "failed|$OLD_WORDS|yes|no|yes|no|yes|no|DATA_DISK=$LOST_NAME,DATA_DISK_FORCE=1,BACKUP_DISK=/dev/disk/by-id/virtio-bk|" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(lost_records "$S")"
# Another data disk set up since the request: abandoned.
S=$work/lost6
mkdir -p "$S"
on "$S" eval 'lost_requested system; sed -i "s/^UUID=.*/UUID=0a0a0a0a-0000-4000-8000-000000000000/" "$record"'
on "$S" recover_run system >/dev/null
expect "U15 another data disk set up since the request: failed, nothing changed" "failed|$OLD_WORDS|yes" \
    "$(state_of "$S")|$(on "$S" words_sys)|$(field_of "$S" REASON | grep -q 'a data disk is set up since' && echo yes)"

# --onto DISK: verified, the unit restarted; DISK named once (E11 moves the
# data onto it at that start).
S=$work/lost7
mkdir -p "$S"
on "$S" lost_requested "$NEW_DISK"
on "$S" recover_run system >/dev/null
expect "U15 --onto DISK: the status before the check says where the data goes" yes \
    "$(on "$S" recover_status | grep -qxF "  once it is verified, the data is moved onto $NEW_DISK" && echo yes)"
: >"$S/calls"
on "$S" recover_checked healthy >/dev/null
expect "U15 --onto DISK: verified, DISK named without a force, recorded, the unit restarted" \
    "verified|DATA_DISK=$NEW_DISK,BACKUP_DISK=/dev/disk/by-id/virtio-bk|yes|relabel|restart" \
    "$(state_of "$S")|$(lost_records "$S" | cut -d'|' -f7)|$([ -n "$(field_of "$S" HANDED)" ] && [ "$(field_of "$S" HANDED)" != skipped ] && echo yes)|$(paste -sd'|' "$S/calls")"
on "$S" eval 'printf "BACKUP_DISK=/dev/disk/by-id/virtio-bk\n" >"$naming_file"; recover_settle' >/dev/null
expect "U15 --onto DISK: named once only, not again after a naming removed by hand" "BACKUP_DISK=/dev/disk/by-id/virtio-bk" \
    "$(lost_records "$S" | cut -d'|' -f7)"
# A reset between the recovery verified and DISK named: the next start names it.
S=$work/lost8
mkdir -p "$S"
on "$S" eval 'lost_requested "$NEW_DISK"; recover_run system; recover_write STATE=verified VERIFIED=2026-01-03T00:00:00Z' >/dev/null
on "$S" recover_settle >/dev/null
expect "U15 --onto DISK after a reset: named at the next start" "DATA_DISK=$NEW_DISK,BACKUP_DISK=/dev/disk/by-id/virtio-bk|yes" \
    "$(lost_records "$S" | cut -d'|' -f7)|$([ -n "$(field_of "$S" HANDED)" ] && echo yes)"
# A data disk named meanwhile: DISK is not named over it.
S=$work/lost9
mkdir -p "$S"
on "$S" eval 'lost_requested "$NEW_DISK"; recover_run system; recover_write STATE=verified; printf "DATA_DISK=/dev/disk/by-id/virtio-other\n" >"$naming_file"' >/dev/null
on "$S" recover_settle >/dev/null
expect "U15 --onto DISK over a naming made meanwhile: skipped, the naming kept" "skipped|DATA_DISK=/dev/disk/by-id/virtio-other" \
    "$(field_of "$S" HANDED)|$(lost_records "$S" | cut -d'|' -f7)"
expect "U15 --onto DISK skipped: the status says so" yes \
    "$(on "$S" recover_status | grep -qxF "  $NEW_DISK was not named as data disk: a data disk was set up or named already" && echo yes)"

# The command, past a lost data disk. The database is not asked (A3_RC=1
# would refuse it otherwise).
no_trace_lost() {  # no_trace_lost DIR: no_trace, the data disk record as it was, none kept
    echo "$(no_trace "$1")|$(grep -c "^UUID=$LOST$" "$1/disks/data.env")|$(exists "$1/disks/recover-from.env")"
}
R=$work/b1
expect "U15 command: a lost disk without --onto: refused before the passphrase" "1|yes|no|no||$OLD_WORDS|1|no" \
    "$(LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr")|$(said "$R" 'the data disk is set up but not in place')|$(said "$R" 'opening the key')|$(no_trace_lost "$R")"
R=$work/b2
rc=$(A3_RC=1 LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto system)
expect "U15 command: --onto system: requested onto the system disk, past the lost disk, its record kept" \
    "1|requested|system|system|$LOST|none|$LOST_NAME|yes" \
    "$rc|$(state_of "$R")|$(field_of "$R" TARGET)|$(field_of "$R" ONTO)|$(field_of "$R" LOST_UUID)|$(field_of "$R" LOST_ENCRYPTION)|$(field_of "$R" LOST_NAMING)|$(cmp -s "$R/disks/data.env" "$R/disks/recover-from.env" && echo yes)"
expect "U15 command: --onto system: the statement names the lost disk and what is kept" "yes|yes|yes" \
    "$(said "$R" "  past      the data disk kp-data ($LOST), set up and not in place: it is not written to")|$(said "$R" '  found     the data of the lost disk out of reach; what lies on the system disk underneath is kept')|$(said "$R" '  onto      the system disk')"
on "$R" recover_run system >/dev/null
expect "U15 command: --onto system: placed by the unit, no data disk recorded" "placed|FIXTURE_SETTING=from-the-source|no" \
    "$(state_of "$R")|$(on "$R" words_sys | cut -d'|' -f1)|$(exists "$R/disks/data.env")"
R=$work/b3
expect "U15 command: an encrypted lost disk without --unencrypted: refused before the passphrase" "1|yes|no|no||$OLD_WORDS|1|no" \
    "$(LOST_ENC=luks2 LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto system)|$(said "$R" 'the lost data disk was encrypted (LUKS2)')|$(said "$R" 'opening the key')|$(no_trace_lost "$R")"
R=$work/b4
expect "U15 command: an encrypted lost disk with --unencrypted: requested, the statement says it" "1|requested|1|luks2|yes" \
    "$(A3_RC=1 LOST_ENC=luks2 LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto system --unencrypted)|$(state_of "$R")|$(field_of "$R" UNENCRYPTED)|$(field_of "$R" LOST_ENCRYPTION)|$(said "$R" 'lands on the system disk unencrypted (--unencrypted)')"
R=$work/b5
expect "U15 command: --onto without a lost disk: refused" "1|yes|no||$OLD_WORDS" \
    "$(recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto system)|$(said "$R" '--onto is for a data disk that is set up and not in place')|$(no_trace "$R")"
R=$work/b6
expect "U15 command: --onto a path that is no disk path: usage" "2|no" \
    "$(LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto /dev/sdb)|$(exists "$R/disks/recover.env")"
R=$work/b7
expect "U15 command: a data disk named elsewhere: refused" "1|yes|no||$OLD_WORDS|1|no" \
    "$(SOURCES='the credential kamerplanter.data-disk in /etc/credstore/kamerplanter.data-disk' LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto system)|$(said "$R" 'the data disk is also named by the credential kamerplanter.data-disk')|$(no_trace_lost "$R")"
R=$work/b8
expect "U15 command: --onto DISK that is not blank: refused" "1|yes|no||$OLD_WORDS|1|no" \
    "$(ONTO_WHY="$NEW_DISK (/dev/vdc) is not blank (ext4)" LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto "$NEW_DISK")|$(said "$R" "$NEW_DISK (/dev/vdc) is not blank (ext4)")|$(no_trace_lost "$R")"
R=$work/b9
expect "U15 command: --onto DISK too small for the data: refused" "1|yes|no||$OLD_WORDS|1|no" \
    "$(ONTO_ROOM=1000 LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto "$NEW_DISK")|$(said "$R" "$NEW_DISK has room for about 1000 bytes once it is formatted")|$(no_trace_lost "$R")"
R=$work/b10
expect "U15 command: --onto DISK: requested, the statement names the move" "1|requested|system|$NEW_DISK|yes" \
    "$(A3_RC=1 LOST_DISK=1 recover_on "$R" "$PASS"$'\nyes' --from-export "$work/export.kpr" --onto "$NEW_DISK")|$(state_of "$R")|$(field_of "$R" TARGET)|$(field_of "$R" ONTO)|$(said "$R" "  onto      the system disk, then, once the services passed the health check, by a move onto $NEW_DISK")"

# No disk named and no export written while a recovery is unsettled; both
# again once it is settled.
S=$work/locks
mkdir -p "$S"
for s in requested placing placed falling-back; do
    on "$S" recover_write --new STATE=$s
    expect "U15 disks name while a recovery is $s: refused, the naming unchanged" "1|no|yes" \
        "$(on "$S" cmd_name data "$NEW_DISK" 2>"$S.out" >/dev/null; echo $?)|$(exists "$S/disks/naming.env")|$(has "a recovery is $s (see: disks status); name disks once it is verified or failed" "$S.out")"
done
on "$S" recover_write --new STATE=verified
expect "U15 disks name once the recovery is verified: named" "0|DATA_DISK=$NEW_DISK" \
    "$(on "$S" cmd_name data "$NEW_DISK" >/dev/null 2>&1; echo $?)|$(grep -v '^#' "$S/disks/naming.env")"
printf 'SCHEME=%s\nRECIPIENT=%s\nWRAPPED=%s\nSET=2026-01-01T00:00:00Z\nGENERATION=1\n' "$recovery_scheme" "$recipient" "$wrapped" >"$S/disks/recovery.env"
for s in requested placing placed falling-back verified; do
    on "$S" recover_write --new STATE=$s
    rc=$(on "$S" eval 'update_tool=false; recovery_export' >"$S.export" 2>"$S.out"; echo $?)
    if [ "$s" = verified ]; then
        expect "U15 export once the recovery is verified: past that check" "1|no|yes|0" \
            "$rc|$(has 'a recovery is' "$S.out")|$(has 'no pre-update backup can be exported' "$S.out")|$(stat -c %s "$S.export")"
    else
        expect "U15 export while a recovery is $s: refused, nothing written" "1|yes|0" \
            "$rc|$(has "a recovery is $s (see: disks status); export once it is verified or failed; nothing is written" "$S.out")|$(stat -c %s "$S.export")"
    fi
done

# --- no secret anywhere ----------------------------------------------------

expect "secrets: no passphrase in any file, output or argument" "" "$(grep -rlaF -e "$PASS" -e "$WRONG" "$work" 2>/dev/null)"
expect "secrets: no identity in any file, output or argument" "" "$(grep -rlaF AGE-SECRET-KEY "$work" 2>/dev/null)"
expect "secrets: the public key only in the recovery records" "" \
    "$(grep -rlaF -e "$recipient" -e "$hybrid_recipient" "$work" 2>/dev/null | grep -v '/disks/recovery\.env$')"
expect "secrets: no key in an argument" no "$(has age1 "$work/calls.log")"
expect "secrets: age decrypted with an identity from a pipe" yes "$(grep -Eq '^ARGV age -d -i /dev/fd/[0-9]+$' "$work/calls.log" && echo yes)"
expect "secrets: age only with a passphrase on its terminal, or a key from a pipe" "" \
    "$(grep '^ARGV age ' "$work/calls.log" | grep -Ev '^ARGV age (-d|-p|-d -i /dev/fd/[0-9]+|-e -R /dev/fd/[0-9]+)$')"

echo
if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
