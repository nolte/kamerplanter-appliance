#!/usr/bin/env bash
# shellcheck disable=SC2329 # the stubs are called by the functions under test
# Checks the recovery copies on the backup disk and the change of the
# recovery passphrase (spec/distribution-requirements/ E20,
# project/requirements/data-disk-recovery.md R3, R9): the format and the
# writer of image/rootfs/usr/lib/kamerplanter/env.sh, `disks recovery set`
# and `disks recovery refresh` (image/rootfs/usr/libexec/kamerplanter/disks),
# and the guard, the cleanup and the status of kamerplanter-update, with the
# real age. Cases U5 to U9 of the plan of #232:
#   U5  the header of a recovery file: what is taken and what is refused, and
#       the manifest that must confirm it
#   U6  the writer: a copy that opens with the passphrase alone, its payload
#       (the manifest first, then etc/ and pinned/), never the public key; an
#       earlier copy left as it was when a write fails; recovery/ refused as
#       a link, a file or on another file system; current.kpr written only
#       when the configuration, the disk or the key's generation changed, and
#       only onto a usable backup disk
#   U7  the guard: the copy beside a backup it takes on the backup disk, none
#       beside one on the system disk or without a passphrase, and a copy
#       that cannot be written logged without failing the guard
#   U8  the cleanup: the copy deleted with its backup, an orphan of this
#       appliance deleted, another appliance's copy and the backup beside it
#       kept, the newest backup on the backup disk kept while a passphrase is
#       set; the status of the copies (JSON and text)
#   U9  R9: a change with the current passphrase (the same key, every copy's
#       header rewritten, the payload unchanged), one without it (a new key,
#       this appliance's copies deleted), a change interrupted before the
#       record and run again, a copy the change did not reach; no
#       passphrase, identity or public key in an argument, output or file
# Needs age and age-keygen 1.3 or newer (ci.yml installs them), python3, jq and
# getfattr; no root, no disk and no VM. Every wrap or unwrap runs age's scrypt (about
# 256 MiB and a second).
#
# Usage: tests/unit/recovery-copies.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=image/rootfs/usr/libexec/kamerplanter/disks
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
# shellcheck source=tests/unit/lib/sandbox.sh
. "$root/tests/unit/lib/sandbox.sh"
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
yes_no() { if "$@"; then echo yes; else echo no; fi; }
names() { find "$1" -mindepth 1 -maxdepth 1 -printf '%f\n' | LC_ALL=C sort | paste -sd' '; }  # names DIR: what DIR holds, sorted
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }

age_ready || exit 1
real_age=$(command -v age)
real_keygen=$(command -v age-keygen)
real_python=$(command -v python3)
# Every call of env.sh's age_passphrase in this file runs the helper of the tree.
age_passphrase_helper=$root/image/rootfs/usr/lib/kamerplanter/age-passphrase.py
# The passphrases of the cases.
PASS='correct horse battery staple 42'
NEWPASS='a new recovery passphrase 1234'
WRONG='a wrong passphrase of some length'

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Every age, age-keygen and python3 that runs is one of these: each notes its
# arguments in calls.log, in one write per line, then runs the real one.
mkdir -p "$work/bin"
for tool in age age-keygen python3; do
    case $tool in
        age) real=$real_age ;;
        age-keygen) real=$real_keygen ;;
        python3) real=$real_python ;;
    esac
    cat >"$work/bin/$tool" <<EOF
#!/bin/bash
printf 'ARGV %s%s\n' "$tool" "\$(printf ' %s' "\$@")" >>"$work/calls.log"
exec "$real" "\$@"
EOF
    chmod 0755 "$work/bin/$tool"
done
PATH=$work/bin:$PATH

# The key of the cases, wrapped with PASS, and the identity it holds, in
# variables only.
wrapped=$(recovery_wrap "$PASS")
recipient=$(recovery_recipient "$PASS" "$wrapped")
identity=$(recovery_unwrap "$PASS" "$wrapped")
expect "setup: a key wrapped with the passphrase" yes "$(recovery_recipient_ok "$recipient" && [ -n "$identity" ] && echo yes)"
SET_BEFORE=2026-01-01T00:00:00Z
key_record() {  # key_record FILE: a record of the key of the cases, generation 1
    mkdir -p "$(dirname "$1")"
    printf 'SCHEME=%s\nRECIPIENT=%s\nWRAPPED=%s\nSET=%s\nGENERATION=1\n' \
        "$recovery_scheme" "$recipient" "$wrapped" "$SET_BEFORE" >"$1"
    chmod 0600 "$1"
}
ID=0d8b7c52-6f3e-4b1a-9a8e-3c1f2b4d5e6f
OTHER_ID=99999999-8888-7777-6666-555555555555
BACKUP_UUID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
CREATED=2026-01-02T03:04:05Z
d_of() { local s; s=$(printf '%64s' ''); printf 'sha256:%s' "${s// /$1}"; }  # d_of C: the digest of 64 times C
D=$(d_of a) E=$(d_of b)

# The backup disk is mounted, under the UUID recorded for it, unless
# BACKUP_GONE is set; the data disk is not set up.
mount_present() { [ "$1" = "$backup_disk_mount" ] && [ -z "${BACKUP_GONE-}" ]; }
mounted_uuid() { if [ "$1" = "$backup_disk_mount" ]; then printf '%s' "$BACKUP_UUID"; fi; }

# machine DIR: the records, the configuration, the pins and the backup disk
# of an appliance below DIR, as the globals of env.sh and disks name them;
# with a recovery record of the key of the cases, this appliance's ID and the
# backup disk set up.
machine() {
    records=$1/disks recovery_record=$1/disks/recovery.env recovery_lock=$1/recovery.lock
    appliance_id_file=$1/disks/appliance-id data_disk_record=$1/disks/data.env
    backup_disk_mount=$1/backup recovery_etc=$1/etc/kamerplanter recovery_pins=$1/pinned
    update_backups=$1/backups update_tool=true label=recovery
    if [ ! -e "$1/disks" ]; then
        mkdir -p "$records" "$backup_disk_mount" "$recovery_etc" "$recovery_pins" "$update_backups"
        printf 'FIXTURE_SETTING=the-secrets-file-of-the-test\n' >"$recovery_etc/secrets.env"
        printf 'KAMERPLANTER_DOMAIN=example\n' >"$recovery_etc/kamerplanter.env"
        printf 'pin\n' >"$recovery_pins/POSTGRES_PASSWORD"
        printf '%s\n' "$ID" >"$appliance_id_file"
        printf 'UUID=%s\n' "$BACKUP_UUID" >"$records/backup.env"
        key_record "$recovery_record"
    fi
}

# hdr KIND GENERATION WRAPPED ID CREATED BACKUP RELEASE: a header, each
# argument defaulted to those of a copy of the cases.
hdr() { recovery_header_text "${1:-copy}" "${2:-1}" "${3:-$wrapped}" "${4:-$ID}" "${5:-$CREATED}" "${6-}" "${7:-1.2.0}"; }
parsed() {  # parsed < HEADER: the exit status of recovery_header_parse, and its last line
    local out rc
    out=$(cat >"$work/h"; recovery_header_parse <"$work/h")
    rc=$?
    printf '%s|%s' "$rc" "${out##*$'\n'}"
}
# opens PASSPHRASE FILE: the manifest of the recovery file FILE, opened with
# PASSPHRASE alone: the identity unwrapped from its header, the payload
# decrypted with it (recovery_manifest).
opens() {
    local h i
    h=$(recovery_header_parse <"$2") || return 1
    i=$(recovery_unwrap "$1" "$(recovery_field WRAPPED <<<"$h")" 2>/dev/null) || return 1
    recovery_manifest "$i" "$2"
}
payload() {  # payload FILE: the checksum of what follows the header of FILE
    local h
    h=$(recovery_header_parse <"$1") || return 1
    tail -c +"$(($(recovery_field LENGTH <<<"$h") + 1))" -- "$1" | sha256sum | cut -d' ' -f1
}
members() {  # members FILE: the members of the payload of FILE, decrypted with the identity of the cases
    local h
    h=$(recovery_header_parse <"$1") || return 1
    tail -c +"$(($(recovery_field LENGTH <<<"$h") + 1))" -- "$1" | age -d -i <(printf '%s\n' "$identity") 2>/dev/null | tar -tf - 2>/dev/null
}
member() {  # member FILE NAME: the member NAME of the payload of FILE, decrypted with the identity of the cases
    local h
    h=$(recovery_header_parse <"$1") || return 1
    tail -c +"$(($(recovery_field LENGTH <<<"$h") + 1))" -- "$1" | age -d -i <(printf '%s\n' "$identity") 2>/dev/null | tar -xOf - "$2" 2>/dev/null
}
field_of() { recovery_header_parse <"$2" | recovery_field "$1"; }  # field_of KEY FILE: KEY of the header of FILE
fake_copy() {  # fake_copy FILE KIND BACKUP ID: a recovery file with that header, and no age stream after it
    { hdr "$2" 1 "$wrapped" "$4" "$CREATED" "$3" 1.1; printf 'not an age stream\n'; } >"$1"
}

# --- U5: the header ---
n=$(hdr | wc -c)
{ hdr; printf 'binary\0after it\n'; } >"$work/good"
expect "header: a copy, its fields in order, and where the stream starts" \
    "FORMAT=1|KIND=copy|SCHEME=age-wrapped-1|GENERATION=1|WRAPPED=$wrapped|APPLIANCE_ID=$ID|CREATED=$CREATED|BACKUP=|DATA_RELEASE=1.2.0|LENGTH=$n" \
    "$(recovery_header_parse <"$work/good" | paste -sd'|')"
expect "header: what follows LENGTH is the stream" "binary" "$(tail -c +"$((n + 1))" "$work/good" | head -c 6)"
expect "header: a backup copy names its backup" "0|LENGTH=$(hdr backup 1 "" "" "" "$D" | wc -c)" "$(hdr backup 1 "" "" "" "$D" | parsed)"
expect "header: an export names the backup it holds, of a release unknown" "0|LENGTH=$(hdr export 3 "" "" "" "$D" unknown | wc -c)" \
    "$(hdr export 3 "" "" "" "$D" unknown | parsed)"
expect "header: an export without its backup" "1|PROBLEM=KIND export names no backup" "$(hdr export 3 "" "" "" "" unknown | parsed)"
expect "header: empty" "1|PROBLEM=it does not begin with the line KAMERPLANTER-RECOVERY 1" "$(printf '' | parsed)"
expect "header: another format line" "1|PROBLEM=it does not begin with the line KAMERPLANTER-RECOVERY 1" \
    "$(hdr | sed '1s/.*/KAMERPLANTER-RECOVERY 2/' | parsed)"
expect "header: no empty line" "1|PROBLEM=its header ends before the empty line" "$(hdr | sed '$d' | parsed)"
expect "header: longer than 4096 bytes" "1|PROBLEM=its header is longer than 4096 bytes" \
    "$({ echo "$recovery_magic"; printf 'FORMAT=%s\n' "$(printf '1%.0s' {1..4100})"; } | parsed)"
expect "header: a key in lower case" "1|PROBLEM=a line of its header is not KEY=VALUE in printable characters" \
    "$(hdr | sed 's/^FORMAT=1$/format=1/' | parsed)"
expect "header: a tab in a value" "1|PROBLEM=a line of its header is not KEY=VALUE in printable characters" \
    "$(hdr | sed 's/^DATA_RELEASE=.*/DATA_RELEASE=1.2.0\tx/' | parsed)"
expect "header: a key twice" "1|PROBLEM=its header holds FORMAT twice" "$(hdr | sed 's/^FORMAT=1$/FORMAT=1\nFORMAT=1/' | parsed)"
expect "header: an unknown key" "1|PROBLEM=EXTRA is no key of a recovery file" "$(hdr | sed 's/^FORMAT=1$/FORMAT=1\nEXTRA=x/' | parsed)"
expect "header: a key missing" "1|PROBLEM=its header lacks DATA_RELEASE" "$(hdr | sed '/^DATA_RELEASE=/d' | parsed)"
expect "header: FORMAT 2" "1|PROBLEM=FORMAT is not 1" "$(hdr | sed 's/^FORMAT=1$/FORMAT=2/' | parsed)"
expect "header: another kind" "1|PROBLEM=KIND is none of copy, backup, export" "$(hdr other | parsed)"
expect "header: another scheme" "1|PROBLEM=SCHEME is not age-wrapped-1" "$(hdr | sed 's/^SCHEME=.*/SCHEME=age-wrapped-2/' | parsed)"
expect "header: generation 0" "1|PROBLEM=GENERATION is no whole number" "$(hdr copy 0 | parsed)"
expect "header: an ID in upper case" "1|PROBLEM=APPLIANCE_ID is no UUID in lower case" "$(hdr copy 1 "" "${ID^^}" | parsed)"
expect "header: a time that is none" "1|PROBLEM=CREATED is no UTC time" "$(hdr copy 1 "" "" yesterday | parsed)"
expect "header: a backup that is no digest" "1|PROBLEM=BACKUP is not the digest of a version" "$(hdr backup 1 "" "" "" sha256:xyz | parsed)"
expect "header: a release that is none" "1|PROBLEM=DATA_RELEASE is neither a release nor unknown" "$(hdr copy 1 "" "" "" "" 1.x | parsed)"
expect "header: a backup copy without its backup" "1|PROBLEM=KIND backup names no backup" "$(hdr backup | parsed)"
expect "header: a copy that names a backup" "1|PROBLEM=KIND copy names a backup" "$(hdr copy 1 "" "" "" "$D" | parsed)"
expect "header: a wrapped key that is no age file" "1|PROBLEM=the wrapped key is no age file" "$(hdr copy 1 "$(printf hello | base64 -w0)" | parsed)"
salt=$(printf 'A%.0s' {1..22})
scrypt() { printf 'age-encryption.org/v1\n-> scrypt %s %s\nbody\n' "$salt" "$1" | base64 -w0; }
expect "wrapped: the key of the cases" "" "$(recovery_wrapped_problem "$wrapped")"
expect "wrapped: the work factor 2^22 is taken" "" "$(recovery_wrapped_problem "$(scrypt 22)")"
expect "wrapped: 2^23 is not" "the work factor of the wrapped key (2^23) lies outside 2^10 to 2^22" "$(recovery_wrapped_problem "$(scrypt 23)")"
expect "wrapped: 2^9 is not" "the work factor of the wrapped key (2^9) lies outside 2^10 to 2^22" "$(recovery_wrapped_problem "$(scrypt 9)")"
expect "wrapped: wrapped to a public key" "the wrapped key is not wrapped with a passphrase alone" \
    "$(recovery_wrapped_problem "$(printf 'age-encryption.org/v1\n-> X25519 abc\nbody\n' | base64 -w0)")"
expect "wrapped: not base64" "the wrapped key is not base64 of at most 2048 characters" "$(recovery_wrapped_problem 'not base64!')"
expect "wrapped: too long" "the wrapped key is not base64 of at most 2048 characters" "$(recovery_wrapped_problem "$(printf 'A%.0s' {1..2052})")"
expect "name: current.kpr" yes "$(yes_no recovery_copy_name_ok current.kpr)"
expect "name: beside a backup" yes "$(yes_no recovery_copy_name_ok "$D.kpr")"
expect "name: not beside a backup" no "$(yes_no recovery_copy_name_ok x.kpr)"
expect "name: the backup itself" no "$(yes_no recovery_copy_name_ok "$D")"
expect "name: a path" no "$(yes_no recovery_copy_name_ok ../current.kpr)"
# The manifest confirms the header (its keys but GENERATION and WRAPPED).
h=$(hdr | recovery_header_parse)
m=$(for k in "${recovery_manifest_keys[@]}"; do printf '%s=%s\n' "$k" "$(recovery_field "$k" <<<"$h")"; done)
expect "manifest: the header's fields" "" "$(recovery_manifest_problem "$h" "$m"$'\nCONFIG_SHA256=x')"
expect "manifest: another generation in the header does not matter" "" "$(recovery_manifest_problem "$(hdr copy 7 | recovery_header_parse)" "$m")"
expect "manifest: another kind" "the header says another KIND than the manifest" "$(recovery_manifest_problem "$h" "${m/KIND=copy/KIND=export}")"
expect "manifest: a key missing" "the manifest lacks APPLIANCE_ID" "$(recovery_manifest_problem "$h" "$(grep -v '^APPLIANCE_ID=' <<<"$m")")"
expect "manifest: a key twice" "the manifest holds KIND twice" "$(recovery_manifest_problem "$h" "$m"$'\nKIND=copy')"
expect "manifest: a line that is not KEY=VALUE" "a line of the manifest is not KEY=VALUE" "$(recovery_manifest_problem "$h" "$m"$'\nnot a line')"

# --- U6: the writer ---
machine "$work/w"
dir=$backup_disk_mount/recovery
digest=$(recovery_write current.kpr copy "" 1.2.0 "$ID" "WRITTEN_BY=test")
expect "write: prints the checksum of the configuration and the pins" "$(recovery_digest)" "$digest"
expect "write: recovery/ 0700, the copy 0600, nothing else" "700|600|current.kpr" \
    "$(stat -c %a "$dir")|$(stat -c %a "$dir/current.kpr")|$(names "$dir")"
expect "write: the header of a copy of generation 1" "copy|1|$ID||1.2.0" \
    "$(field_of KIND "$dir/current.kpr")|$(field_of GENERATION "$dir/current.kpr")|$(field_of APPLIANCE_ID "$dir/current.kpr")|$(field_of BACKUP "$dir/current.kpr")|$(field_of DATA_RELEASE "$dir/current.kpr")"
expect "write: the wrapped key of the record in its header" "$wrapped" "$(field_of WRAPPED "$dir/current.kpr")"
expect "write: it opens with the passphrase alone, its manifest as the header says" \
    "FORMAT=1|KIND=copy|SCHEME=age-wrapped-1|APPLIANCE_ID=$ID|CREATED=$(field_of CREATED "$dir/current.kpr")|BACKUP=|DATA_RELEASE=1.2.0|CONFIG_SHA256=$digest|WRITTEN_BY=test" \
    "$(opens "$PASS" "$dir/current.kpr" | paste -sd'|')"
expect "write: not with another passphrase" "" "$(opens "$WRONG" "$dir/current.kpr" 2>/dev/null)"
expect "write: not with another identity" 1 \
    "$(recovery_manifest "$("$real_keygen" 2>/dev/null)" "$dir/current.kpr" >/dev/null 2>&1; echo "$?")"
expect "write: the manifest first, then etc/ and pinned/" \
    "manifest.env|etc/|etc/kamerplanter.env|etc/secrets.env|pinned/|pinned/POSTGRES_PASSWORD" \
    "$(members "$dir/current.kpr" | paste -sd'|')"
expect "write: the secrets as they are" "FIXTURE_SETTING=the-secrets-file-of-the-test" "$(member "$dir/current.kpr" etc/secrets.env)"
expect "write: no public key in the copy" no "$(grep -qaF "$recipient" "$dir/current.kpr" && echo yes || echo no)"
cp -p "$dir/current.kpr" "$work/w-before"
# A write that fails leaves the earlier copy as it was, and nothing beside it.
expect "write: the configuration unreadable: fails" 1 \
    "$(recovery_etc=$work/w/none recovery_write current.kpr copy "" 1.2.0 "$ID" >/dev/null 2>&1; echo "$?")"
mkdir -p "$work/broken-bin"
printf '#!/bin/bash\ncat >/dev/null; exit 1\n' >"$work/broken-bin/age"
chmod 0755 "$work/broken-bin/age"
expect "write: age failing: fails" 1 "$(PATH=$work/broken-bin:$PATH recovery_write current.kpr copy "" 1.2.0 "$ID" >/dev/null 2>&1; echo "$?")"
expect "write: after the failures, the earlier copy as it was, no temporary file" "same|current.kpr" \
    "$(cmp -s "$dir/current.kpr" "$work/w-before" && echo same)|$(names "$dir")"
expect "write: a name that is no copy's" 1 "$(recovery_write ../x.kpr copy "" 1.2.0 "$ID" >/dev/null 2>&1; echo "$?")"
# recovery/ only as a directory of its own on the backup disk.
expect "dir: as it is" "" "$(recovery_dir_problem)"
mv "$dir" "$work/w-dir"
ln -s "$work/w-dir" "$dir"
expect "dir: a symbolic link" "$dir is a symbolic link|1" \
    "$(recovery_dir_problem)|$(recovery_write current.kpr copy "" 1.2.0 "$ID" >/dev/null 2>&1; echo "$?")"
rm -f "$dir"
printf x >"$dir"
expect "dir: a file" "$dir is not a directory" "$(recovery_dir_problem)"
rm -f "$dir"
mv "$work/w-dir" "$dir"
expect "dir: on another file system" "$dir is on another file system than $backup_disk_mount" \
    "$(stat() { if [ "${!#}" = "$dir" ]; then echo 4242; else command stat "$@"; fi; }; recovery_dir_problem)"
expect "dir: the mount point missing" "$work/w/none is not a directory" "$(backup_disk_mount=$work/w/none recovery_dir_problem)"
expect "delete: the copy beside a backup, through no link" "yes|no" \
    "$(cp "$dir/current.kpr" "$dir/$D.kpr"; yes_no recovery_copy_delete "$D")|$(exists "$dir/$D.kpr")"

# The refresh: current.kpr only when something changed, only onto a usable
# backup disk (each in a subshell, as disks runs it).
machine "$work/f"
dir=$backup_disk_mount/recovery
refresh() { (machine "$work/f"; recovery_refresh "${1:-refresh}") >"$work/f.out" 2>&1; echo "$?"; }
sum() { sha256sum <"$dir/current.kpr" 2>/dev/null | cut -d' ' -f1; }
fr() { record_field "$1" "$recovery_record"; }
expect "refresh: the first copy" "0|copy|1" "$(refresh set)|$(field_of KIND "$dir/current.kpr")|$(field_of GENERATION "$dir/current.kpr")"
expect "refresh: recorded with the checksum, the disk and the generation" "$(recovery_digest)|$BACKUP_UUID|1||" \
    "$(fr CURRENT_DIGEST)|$(fr CURRENT_DISK)|$(fr CURRENT_GENERATION)|$(fr CURRENT_PROBLEM)|$(fr CURRENT_FAILED)"
expect "refresh: why, in the manifest" "set" "$(opens "$PASS" "$dir/current.kpr" | recovery_field WRITTEN_BY)"
expect "refresh: the release of the data unknown without a data disk" unknown "$(field_of DATA_RELEASE "$dir/current.kpr")"
expect "refresh: logged" "recovery-copy" "$(jq -r .event "$records/log.jsonl" | tail -n1)"
before=$(sum)
expect "refresh: nothing changed, nothing written" "0|$before|the recovery copy current.kpr on the backup disk is up to date" \
    "$(refresh)|$(sum)|$(tail -n1 "$work/f.out")"
touch -d 2000-01-01 "$recovery_etc/secrets.env"
expect "refresh: a time changed only, nothing written" "0|$before" "$(refresh)|$(sum)"
printf 'KAMERPLANTER_DOMAIN=changed\n' >"$recovery_etc/kamerplanter.env"
expect "refresh: the user file changed, written anew" "0|changed|$(recovery_digest)" \
    "$(refresh)|$([ "$(sum)" != "$before" ] && echo changed)|$(fr CURRENT_DIGEST)"
before=$(sum)
printf 'pin2\n' >"$recovery_pins/OTHER"
expect "refresh: a pin added, written anew" "0|changed" "$(refresh)|$([ "$(sum)" != "$before" ] && echo changed)"
before=$(sum)
BACKUP_UUID=bbbbbbbb-bbbb-cccc-dddd-eeeeeeeeeeee
printf 'UUID=%s\n' "${BACKUP_UUID^^}" >"$records/backup.env"
expect "refresh: another backup disk, written anew" "0|changed|$BACKUP_UUID" "$(refresh)|$([ "$(sum)" != "$before" ] && echo changed)|$(fr CURRENT_DISK)"
before=$(sum)
record_set "$recovery_record" GENERATION=2
expect "refresh: another generation, written anew" "0|changed|2|2" \
    "$(refresh)|$([ "$(sum)" != "$before" ] && echo changed)|$(field_of GENERATION "$dir/current.kpr")|$(fr CURRENT_GENERATION)"
before=$(sum)
rm -f "$dir/current.kpr"
expect "refresh: the copy gone, written anew" "0|yes" "$(refresh)|$(exists "$dir/current.kpr")"
before=$(sum)
printf 'KAMERPLANTER_DOMAIN=again\n' >"$recovery_etc/kamerplanter.env"
expect "refresh: no backup disk mounted: nothing written, an export is needed" \
    "0|$before|no recovery copy on a backup disk: the backup disk kp-backup is missing or not mounted; keep an export off the appliance instead (disks recovery export > FILE)" \
    "$(BACKUP_GONE=1 refresh)|$(sum)|$(tail -n1 "$work/f.out")"
expect "refresh: another disk mounted: nothing written" "0|$before" "$(BACKUP_UUID=$OTHER_ID refresh)|$(sum)"
mv "$records/backup.env" "$work/f-backup.env"
expect "refresh: no backup disk set up: nothing written" \
    "0|$before|no recovery copy on a backup disk: no backup disk kp-backup is set up; keep an export off the appliance instead (disks recovery export > FILE)" \
    "$(refresh)|$(sum)|$(tail -n1 "$work/f.out")"
mv "$work/f-backup.env" "$records/backup.env"
printf 'ENCRYPTION=luks2\nUUID=x\n' >"$data_disk_record"
expect "refresh: an encrypted data disk, an unencrypted backup disk: nothing written (OQ-15)" "0|$before" \
    "$( (data_disk_placed() { return 0; }; machine "$work/f"; recovery_refresh refresh) >/dev/null 2>&1; echo "$?")|$(sum)"
rm -f "$data_disk_record"
mv "$dir" "$work/f-dir"
ln -s "$work/f-dir" "$dir"
expect "refresh: recovery/ a link: fails, recorded, logged" "1|$dir is a symbolic link|yes|recovery-copy-failed" \
    "$(refresh)|$(fr CURRENT_PROBLEM)|$([ -n "$(fr CURRENT_FAILED)" ] && echo yes)|$(jq -r .event "$records/log.jsonl" | tail -n1)"
rm -f "$dir"
mv "$work/f-dir" "$dir"
expect "refresh: a copy written again clears the failure" "0|changed||" \
    "$(refresh)|$([ "$(sum)" != "$before" ] && echo changed)|$(fr CURRENT_PROBLEM)|$(fr CURRENT_FAILED)"
mkdir -p "$work/none"
expect "refresh: without a record nothing at all (R2)" "0||" \
    "$( (machine "$work/none"; rm -f "$recovery_record"; recovery_refresh refresh) >"$work/none.out" 2>&1; echo "$?")|$(cat "$work/none.out")|$(names "$work/none/backup")"
expect "disks recovery refresh: without a record, no lock file either" "0|no" \
    "$( (machine "$work/none"; .() { :; }; id() { echo 0; }; cmd_recovery refresh) >/dev/null 2>&1; echo "$?")|$(exists "$work/none/recovery.lock")"

# --- U7: the guard writes the copy beside a backup on the backup disk ---
OLD=sha256:$(printf '%064d' 7) NEW=sha256:$(printf '%064d' 8)
checksum=$(printf '%064d' 9)
BACKUP_UUID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
# new_sandbox [norecord]: a tree for kamerplanter-update in SB, as
# tests/unit/backup.sh makes it (1.2, $NEW, booted; 1.1, $OLD, its rollback,
# with backup-locations), with the configuration, the pins, this appliance's
# ID, the backup disk set up and mounted under its UUID unless SB/backup-gone
# exists, and the recovery record of the key of the cases unless norecord.
new_sandbox() {
    SB=$(mktemp -d "$work/sandbox.XXXXXX")
    sandbox_install "$SB" "$root/image/rootfs" /usr/bin/kamerplanter-update /usr/lib/kamerplanter/env.sh
    st=$SB/var/lib/kamerplanter/update
    bk=$SB/var/mnt/kamerplanter-backup
    mkdir -p "$st/backups" "$st/backup" "$SB/var/lib/kamerplanter/disks" "$SB/var/lib/kamerplanter/pinned" "$SB/run" "$bk" \
        "$SB/var/mnt/kamerplanter-data" "$SB/etc/kamerplanter" "$SB/usr/share/kamerplanter" "$SB/usr/libexec/kamerplanter" \
        "$SB/var/lib/containers/storage/volumes/arangodb_data/_data" "$SB/var/lib/containers/storage/volumes/valkey_data" \
        "$SB/sysroot/ostree/deploy/default/deploy/$checksum.0/usr/lib/kamerplanter"
    cp "$root/image/rootfs/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
    printf 'backup-locations\n' >"$SB/sysroot/ostree/deploy/default/deploy/$checksum.0/usr/lib/kamerplanter/features"
    printf '#!/bin/bash\nexit 0\n' >"$SB/usr/libexec/kamerplanter/disks"
    chmod 0755 "$SB/usr/libexec/kamerplanter/disks"
    printf 'FIXTURE_SETTING=the-secrets-file-of-the-test\n' >"$SB/etc/kamerplanter/secrets.env"
    printf 'pin\n' >"$SB/var/lib/kamerplanter/pinned/POSTGRES_PASSWORD"
    printf 'data' >"$SB/var/lib/containers/storage/volumes/arangodb_data/_data/f"
    printf '%s\n' "$ID" >"$SB/var/lib/kamerplanter/disks/appliance-id"
    printf 'UUID=%s\n' "$BACKUP_UUID" >"$SB/var/lib/kamerplanter/disks/backup.env"
    [ "${1-}" = norecord ] || key_record "$SB/var/lib/kamerplanter/disks/recovery.env"
    cat >>"$SB/usr/lib/kamerplanter/env.sh" <<EOF
# tests/unit/recovery-copies.sh: the backup disk is mounted, under its UUID.
mount_present() { [ "\$1" = "$bk" ] && [ ! -e "$SB/backup-gone" ]; }
mounted_uuid() { if [ "\$1" = "$bk" ]; then printf '%s' "$BACKUP_UUID"; fi; }
EOF
    jq -n --arg old "$OLD" --arg new "$NEW" --arg sum "$checksum" '{status: {
        booted: {image: {imageDigest: $new, version: "1.2", image: {image: "ghcr.io/example/appliance:stable", transport: "registry"}}},
        rollback: {image: {imageDigest: $old, version: "1.1", image: {image: "ghcr.io/example/appliance:stable", transport: "registry"}},
                   ostree: {stateroot: "default", checksum: $sum, deploySerial: 0}}}}' >"$SB/bootc.json"
}
bootc() { if [ "$1" = status ]; then cat "$SB/bootc.json"; else echo "bootc $*" >>"$SB/calls"; fi; }
skopeo() { echo "no network" >&2; return 1; }
systemctl() { return 0; }
podman() { echo healthy; }
curl() { return 0; }
agetty() { return 0; }
sleep() { return 0; }
tool() {  # tool ARGS...: the sandboxed update tool, its output in SB/out; prints its exit status
    (
        sandbox_mounts
        export SB
        export -f bootc skopeo systemctl podman curl agetty sleep
        bash "$SB/usr/bin/kamerplanter-update" "$@" </dev/null >"$SB/out" 2>"$SB/err"
        echo $?
    )
}
logged() { jq -r --arg e "$1" 'select(.event == $e) | .result' "$st/log.jsonl" 2>/dev/null | paste -sd' '; }

new_sandbox
echo "$OLD" >"$st/good"
expect "guard: the first boot of the new version takes the backup on the backup disk" "0|backup-disk|yes|$OLD $NEW checking" \
    "$(tool guard)|$(record_field LOCATION "$st/backups/$OLD")|$(exists "$bk/update-backup/$OLD")|$(cat "$st/pending")"
copy=$bk/recovery/$OLD.kpr
expect "guard: the copy beside it, logged" "yes|copy" "$(exists "$copy")|$(logged recovery)"
expect "guard: the header of a backup copy, the release of its data that of the version left" "backup|$OLD|1.1|$ID|1" \
    "$(field_of KIND "$copy")|$(field_of BACKUP "$copy")|$(field_of DATA_RELEASE "$copy")|$(field_of APPLIANCE_ID "$copy")|$(field_of GENERATION "$copy")"
manifest=$(opens "$PASS" "$copy")
mf() { recovery_field "$1" <<<"$manifest"; }
expect "guard: the copy opens with the passphrase, with the backup's record in it" \
    "1.2|backup-disk|$BACKUP_UUID|$(record_field SHA256 "$st/backups/$OLD")|$(record_field SHA256_FULL "$st/backups/$OLD")|$(record_field TAKEN "$st/backups/$OLD")|$NEW|arangodb_data valkey_data" \
    "$(mf RELEASE)|$(mf BACKUP_LOCATION)|$(mf BACKUP_DISK_UUID)|$(mf BACKUP_SHA256)|$(mf BACKUP_SHA256_FULL)|$(mf BACKUP_TAKEN)|$(mf BACKUP_TO)|$(mf VOLUMES)"
expect "guard: the configuration and the pins in it" "manifest.env|etc/|etc/secrets.env|pinned/|pinned/POSTGRES_PASSWORD" \
    "$(members "$copy" | paste -sd'|')"
expect "guard: only the copy beside the backup in recovery/" "$OLD.kpr" "$(names "$bk/recovery")"
expect "guard: the copy is not in update-backup/" "$OLD" "$(names "$bk/update-backup")"
# A copy that cannot be written: logged, and the guard goes on.
new_sandbox
echo "$OLD" >"$st/good"
rm -f "$SB/var/lib/kamerplanter/disks/appliance-id"
expect "guard: no ID of this appliance: no copy, logged, the guard succeeds with the backup" "0|error|no|yes|$OLD $NEW checking" \
    "$(tool guard)|$(logged recovery)|$(exists "$bk/recovery/$OLD.kpr")|$(exists "$bk/update-backup/$OLD")|$(cat "$st/pending")"
expect "guard: the error names why" yes \
    "$(jq -r 'select(.event == "recovery") | .detail' "$st/log.jsonl" | grep -qF 'no ID of this appliance is recorded' && echo yes)"
new_sandbox
echo "$OLD" >"$st/good"
touch "$SB/backup-gone"
expect "guard: the backup on the system disk: no copy" "0|system-disk||no" \
    "$(tool guard)|$(record_field LOCATION "$st/backups/$OLD")|$(logged recovery)|$(exists "$bk/recovery")"
new_sandbox norecord
echo "$OLD" >"$st/good"
expect "guard: no passphrase: no copy, no recovery/ (R2)" "0|backup-disk||no" \
    "$(tool guard)|$(record_field LOCATION "$st/backups/$OLD")|$(logged recovery)|$(exists "$bk/recovery")"

# --- U8: the cleanup and the status ---
# Recorded on the backup disk and due: A (older) and B (the newest), each
# with its copy; not recorded and old: F beside another appliance's copy, G
# beside one of this appliance; copies whose backup is gone: H of this
# appliance, I of another; and current.kpr.
A=$(d_of a) B=$(d_of b) F=$(d_of c) G=$(d_of d) H=$(d_of e) I=$(d_of f)
cleanup_layout() {
    local d
    mkdir -p "$bk/recovery"
    for d in "$A" "$B" "$F" "$G"; do mkdir -p "$bk/update-backup/$d"; done
    printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=x\nTAKEN=2000-01-01T00:00:00Z\n' "$BACKUP_UUID" >"$st/backups/$A"
    printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=x\nTAKEN=2000-02-01T00:00:00Z\n' "$BACKUP_UUID" >"$st/backups/$B"
    touch -d 2000-01-01T00:00:00Z "$bk/update-backup/$F" "$bk/update-backup/$G"
    fake_copy "$bk/recovery/$A.kpr" backup "$A" "$ID"
    fake_copy "$bk/recovery/$B.kpr" backup "$B" "$ID"
    fake_copy "$bk/recovery/$F.kpr" backup "$F" "$OTHER_ID"
    fake_copy "$bk/recovery/$G.kpr" backup "$G" "$ID"
    fake_copy "$bk/recovery/$H.kpr" backup "$H" "$ID"
    fake_copy "$bk/recovery/$I.kpr" backup "$I" "$OTHER_ID"
    fake_copy "$bk/recovery/current.kpr" copy "" "$ID"
}
left() {  # left: the backups and the copies on the backup disk, and the records
    local d out=()
    for d in "$bk/update-backup" "$bk/recovery" "$st/backups"; do
        out+=("$(names "$d" | tr ' ' '\n' | sed 's/^sha256:\(.\).*/\1/' | LC_ALL=C sort | paste -sd' ')")
    done
    printf '%s|%s|%s' "${out[@]}"
}
new_sandbox
cleanup_layout
expect "cleanup: a fetch offline fails" 1 "$(tool fetch)"
expect "cleanup: A and its copy deleted; B kept as the newest on the backup disk; F kept beside another's copy; G deleted with its copy; H deleted; I and current.kpr kept" \
    "b c|b c current.kpr f|b" "$(left)"
expect "cleanup: no error logged" "" "$(jq -r 'select(.event == "cleanup" and .result == "error") | .detail' "$st/log.jsonl")"
expect "cleanup: the orphan's deletion logged" yes \
    "$(jq -r 'select(.event == "cleanup") | .detail' "$st/log.jsonl" | grep -qF "deleted the recovery copy beside the pre-update backup of $(printf 'e%.0s' {1..12})" && echo yes)"
tool status --json >/dev/null
expect "status --json: B kept for the recovery, with no date of deletion" "true|null|$B" \
    "$(jq -r --arg b "$B" '.backups[] | select(.of == $b) | .keptForRecovery' "$SB/out")|$(jq -r --arg b "$B" '.backups[] | select(.of == $b) | .deleteAfter' "$SB/out")|$(jq -r .recovery.kept "$SB/out")"
expect "status --json: where the copies are, none failed, none missing" "$bk/recovery|null|null|[]" \
    "$(jq -r .recovery.copiesIn "$SB/out")|$(jq -r .recovery.noCopies "$SB/out")|$(jq -r .recovery.lastFailure "$SB/out")|$(jq -c .recovery.withoutCopy "$SB/out")"
expect "status --json: the copies" \
    "current.kpr copy null true false|$B.kpr backup $B true false|$F.kpr backup $F false false|$I.kpr backup $I false false" \
    "$(jq -r '.recovery.copies | sort_by(.file)[] | "\(.file) \(.kind) \(.backup) \(.own) \(.earlierPassphrase)"' "$SB/out" | paste -sd'|')"
expect "status --json: never the public key" no "$(grep -qF "$recipient" "$SB/out" && echo yes || echo no)"
tool status >/dev/null
expect "status: the copies, another installation's named" "  copies:       in $bk/recovery|  copy:         $F.kpr: left by another installation, written $CREATED" \
    "$(grep '^  copies: ' "$SB/out")|$(grep -F "  copy:         $F.kpr:" "$SB/out")"
expect "status: B kept" yes "$(grep -qF '; kept while a recovery passphrase is set, as the newest on the backup disk' "$SB/out" && echo yes)"
rm -f "$bk/recovery/$B.kpr"
expect "status --json: a backup on the backup disk without its copy" "[\"$B\"]" "$(tool status --json >/dev/null; jq -c .recovery.withoutCopy "$SB/out")"
# Without a passphrase: no backup is held and no orphan deleted; a backup
# is still deleted with the copy beside it, and another appliance's copy
# still keeps its backup.
new_sandbox norecord
cleanup_layout
tool fetch >/dev/null
expect "cleanup without a passphrase: A and B deleted with their copies, F kept, G deleted with its copy, H kept" \
    "c|c current.kpr e f|" "$(left)"

# --- U9: R9, changing the passphrase ---
# set_on DIR INPUT: `disks recovery set` as root on the appliance below DIR,
# with INPUT on stdin (no terminal); its output in DIR.out. Prints the exit
# status.
set_on() {
    (
        machine "$1"
        .() { :; }
        id() { echo 0; }
        printf '%s' "$2" | cmd_recovery set >"$1.out" 2>&1
    )
    echo "$?"
}
details() { (machine "$1"; recovery_details); }
# prepared DIR: an appliance with current.kpr written by the refresh, the
# backup D on the backup disk with its copy, and another appliance's copy E.
prepared() {
    (
        machine "$1"
        recovery_refresh set >/dev/null 2>&1
        mkdir -p "$backup_disk_mount/update-backup/$D"
        printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=x\nSHA256_FULL=y\nTAKEN=%s\nTO=%s\n' "$BACKUP_UUID" "$CREATED" "$NEW" >"$update_backups/$D"
        recovery_backup_copy "$D" "$update_backups/$D" 1.1 1.2 "arangodb_data valkey_data"
        fake_copy "$backup_disk_mount/recovery/$E.kpr" backup "$E" "$OTHER_ID"
    )
}
r=$work/r9
prepared "$r"
rd=$r/backup/recovery
expect "change: prepared" "current.kpr $D.kpr $E.kpr" "$(names "$rd")"
cp -p "$r/disks/recovery.env" "$work/r9-record"
cp -p "$rd/$E.kpr" "$work/r9-other"
cp -p "$rd/$D.kpr" "$work/r9-d-gen1"
pc=$(payload "$rd/current.kpr") pd=$(payload "$rd/$D.kpr")
# Without the current passphrase and without a confirmation, nothing changes.
expect "change: no current passphrase, no confirmation: refused" "1|the recovery key is not replaced; nothing is changed|same|current.kpr $D.kpr $E.kpr" \
    "$(set_on "$r" $'\nno\n'"$NEWPASS"$'\n')|$(tail -n1 "$r.out")|$(cmp -s "$r/disks/recovery.env" "$work/r9-record" && echo same)|$(names "$rd")"
# With the current passphrase: the same key, wrapped with the new one.
expect "change: with the current passphrase" \
    "0|the recovery passphrase is changed; it is not stored on the appliance: keep it safe, off the appliance; exports made before open with the earlier passphrase" \
    "$(set_on "$r" "$PASS"$'\n'"$NEWPASS"$'\n')|$(tail -n1 "$r.out")"
rf() { record_field "$1" "$r/disks/recovery.env"; }
expect "change: the record: the same public key, generation 2, when the earlier passphrase was set" "$recipient|2|$SET_BEFORE|changed|2" \
    "$(rf RECIPIENT)|$(rf GENERATION)|$(rf PREVIOUS_SET)|$([ "$(rf SET)" != "$SET_BEFORE" ] && [ "$(rf WRAPPED)" != "$wrapped" ] && echo changed)|$(rf CURRENT_GENERATION)"
expect "change: the record opens with the new passphrase, not with the earlier one" "$recipient|" \
    "$(recovery_recipient "$NEWPASS" "$(rf WRAPPED)" 2>/dev/null)|$(recovery_recipient "$PASS" "$(rf WRAPPED)" 2>/dev/null)"
for name in current.kpr "$D.kpr"; do
    expect "change: $name of generation 2, with the new wrapped key in its header" "2|yes" \
        "$(field_of GENERATION "$rd/$name")|$([ "$(field_of WRAPPED "$rd/$name")" = "$(rf WRAPPED)" ] && echo yes)"
    expect "change: $name opens with the new passphrase, not with the earlier one" "yes|no" \
        "$(opens "$NEWPASS" "$rd/$name" >/dev/null 2>&1 && echo yes || echo no)|$(opens "$PASS" "$rd/$name" >/dev/null 2>&1 && echo yes || echo no)"
done
expect "change: the payloads byte for byte as they were" "$pc|$pd" "$(payload "$rd/current.kpr")|$(payload "$rd/$D.kpr")"
expect "change: another appliance's copy as it was, nothing else in recovery/" "same|current.kpr $D.kpr $E.kpr" \
    "$(cmp -s "$rd/$E.kpr" "$work/r9-other" && echo same)|$(names "$rd")"
expect "change: logged" "recovery-changed" "$(jq -r .event "$r/disks/log.jsonl" | grep -x recovery-changed)"
expect "change: the status says what it means for exports" \
    "  key generation 2|  exports made before $(rf SET) open with the earlier passphrase, set on $SET_BEFORE" \
    "$(details "$r" | head -n2 | paste -sd'|')"
expect "change: no copy under the earlier passphrase" "" "$(details "$r" | grep 'opens with an earlier passphrase only')"
# A copy the change did not reach: the status names it.
cp -p "$rd/$D.kpr" "$work/r9-d-gen2"
cp -p "$work/r9-d-gen1" "$rd/$D.kpr"
expect "change: a copy of generation 1 left: named" \
    "  $D.kpr: beside the pre-update backup of ${D:7:12}, written $(field_of CREATED "$rd/$D.kpr"); opens with an earlier passphrase only" \
    "$(details "$r" | grep -F "  $D.kpr:")"
cp -p "$work/r9-d-gen2" "$rd/$D.kpr"
# A change interrupted before the record (the copies rewritten, the record
# not): run again with the earlier passphrase as the current one, it
# converges. A copy of this appliance that does not open (no age stream) is
# named and left.
cp -p "$work/r9-record" "$r/disks/recovery.env"
fake_copy "$rd/$H.kpr" backup "$H" "$ID"
expect "change again: the copies rewritten, the record not: run with the earlier passphrase, the broken copy named" \
    "1|the recovery passphrase is changed; these copies in $rd could not be rewritten or deleted, and open with the earlier passphrase only: $H.kpr" \
    "$(set_on "$r" "$PASS"$'\n'"$NEWPASS"$'\n')|$(tail -n1 "$r.out")"
expect "change again: the record of generation 2, the same key" "$recipient|2" "$(rf RECIPIENT)|$(rf GENERATION)"
for name in current.kpr "$D.kpr"; do
    expect "change again: $name opens with the new passphrase, generation 2" "yes|2" \
        "$(opens "$NEWPASS" "$rd/$name" >/dev/null 2>&1 && echo yes || echo no)|$(field_of GENERATION "$rd/$name")"
done
expect "change again: the broken copy left as it was" 1 "$(field_of GENERATION "$rd/$H.kpr")"

# Without the current passphrase (an empty line), confirmed: a new key, this
# appliance's copies deleted, a new current.kpr; another appliance's copy
# stays.
b=$work/rb
prepared "$b"
bd=$b/backup/recovery
cp -p "$bd/$E.kpr" "$work/rb-other"
expect "replace: without the current passphrase, confirmed" \
    "0|the recovery passphrase is changed; it is not stored on the appliance: keep it safe, off the appliance; exports made before open with the earlier passphrase" \
    "$(set_on "$b" $'\nyes\n'"$NEWPASS"$'\n')|$(tail -n1 "$b.out")"
bf() { record_field "$1" "$b/disks/recovery.env"; }
recipient2=$(bf RECIPIENT)
expect "replace: a new key of generation 2, when the earlier passphrase was set" "new|2|$SET_BEFORE" \
    "$([ "$recipient2" != "$recipient" ] && recovery_recipient_ok "$recipient2" && echo new)|$(bf GENERATION)|$(bf PREVIOUS_SET)"
expect "replace: the record opens with the new passphrase to the new key" "$recipient2" "$(recovery_recipient "$NEWPASS" "$(bf WRAPPED)" 2>/dev/null)"
expect "replace: this appliance's copies deleted, another's kept, a new current.kpr" "current.kpr $E.kpr|same" \
    "$(names "$bd")|$(cmp -s "$bd/$E.kpr" "$work/rb-other" && echo same)"
expect "replace: current.kpr of generation 2 opens with the new passphrase, not with the earlier one" "2|yes|no" \
    "$(field_of GENERATION "$bd/current.kpr")|$(opens "$NEWPASS" "$bd/current.kpr" >/dev/null 2>&1 && echo yes || echo no)|$(opens "$PASS" "$bd/current.kpr" >/dev/null 2>&1 && echo yes || echo no)"
expect "replace: logged" "recovery-replaced" "$(jq -r .event "$b/disks/log.jsonl" | grep -x recovery-replaced)"
expect "replace: the status names the backup without a copy" "  the pre-update backup of ${D:7:12} on the backup disk has no copy beside it" \
    "$(details "$b" | grep -F 'has no copy beside it')"

# --- #255: a hybrid key, which a later release sets and this one reads ---
hybrid=$(hybrid_wrap "$PASS")
hybrid_recipient=$(recovery_recipient "$PASS" "$hybrid")
expect "hybrid: a key wrapped with the passphrase" age1pq1 "${hybrid_recipient:0:7}"
# The hold (recovery_hold): the newest backup survives the cleanup, as with
# an X25519 key above.
new_sandbox
recipient=$hybrid_recipient wrapped=$hybrid key_record "$SB/var/lib/kamerplanter/disks/recovery.env"
held=$(record_field RECIPIENT "$SB/var/lib/kamerplanter/disks/recovery.env")
expect "hybrid: the record of the cleanup holds a hybrid key" "age1pq1|1959" "${held:0:7}|${#held}"
cleanup_layout
tool fetch >/dev/null
expect "hybrid: the cleanup keeps B as the newest on the backup disk" "b c|b c current.kpr f|b" "$(left)"
# The copies: written by the refresh and beside a backup, then their headers
# rewritten by a change of the passphrase, the key staying the hybrid one.
y=$work/hybrid
recipient=$hybrid_recipient wrapped=$hybrid prepared "$y"
yd=$y/backup/recovery
yf() { record_field "$1" "$y/disks/recovery.env"; }
expect "hybrid: the copies written" "current.kpr $D.kpr $E.kpr" "$(names "$yd")"
for name in current.kpr "$D.kpr"; do
    expect "hybrid: $name opens with the passphrase" yes "$(opens "$PASS" "$yd/$name" >/dev/null 2>&1 && echo yes || echo no)"
done
expect "hybrid: the passphrase changed with the current one, the key kept, generation 2" "0|same|2" \
    "$(set_on "$y" "$PASS"$'\n'"$NEWPASS"$'\n')|$([ "$(yf RECIPIENT)" = "$hybrid_recipient" ] && echo same)|$(yf GENERATION)"
for name in current.kpr "$D.kpr"; do
    expect "hybrid: $name opens with the new passphrase, not with the earlier one" "yes|no" \
        "$(opens "$NEWPASS" "$yd/$name" >/dev/null 2>&1 && echo yes || echo no)|$(opens "$PASS" "$yd/$name" >/dev/null 2>&1 && echo yes || echo no)"
done

# No passphrase, no identity and no public key in an argument of any command
# run, in an output or in a file; the public keys only in the records.
expect "secrets: no passphrase or identity in any file, output or argument" "" \
    "$(grep -rlaF -e "$PASS" -e "$NEWPASS" -e AGE-SECRET-KEY "$work" | sed "s|^$work/||" | sort | paste -sd' ')"
expect "secrets: the public keys only in the records" "" \
    "$(grep -rlaF -e "$recipient" -e "$recipient2" -e "$hybrid_recipient" "$work" | grep -v -e '/recovery\.env$' -e '/r9-record$' | sed "s|^$work/||" | sort | paste -sd' ')"
expect "secrets: age ran with no key in its arguments" yes \
    "$(grep -q '^ARGV age ' "$work/calls.log" && ! grep -q 'age1' "$work/calls.log" && echo yes)"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
