#!/usr/bin/env bash
# shellcheck disable=SC2329 # the stubs are called by the functions under test
# Checks the export of a recovery file and the check of one
# (spec/distribution-requirements/ E20a, project/requirements/data-disk-
# recovery.md R4, R10): `disks recovery export` and `disks recovery verify`
# (image/rootfs/usr/libexec/kamerplanter/disks), the writer and the check in
# image/rootfs/usr/lib/kamerplanter/env.sh with recovery-check.py beside it,
# and `kamerplanter-update export-source` and the statuses of the export,
# with the real age and tar. Case U10 of the plan of #232:
#   - the checksums recovery-check.py computes from a tar stream as it
#     passes are those backup_checksums legacy and recovery_digest compute
#     over the trees; what it refuses in a stream
#   - recovery_check_problem: which failure it names
#   - an export round trip: written to stdout only, its header and manifest,
#     its members, no temporary file left, EXPORTED recorded and logged;
#     verify passes, for an export, a copy and a backup copy, also from a
#     pipe, and says what the file holds
#   - verify fails for a wrong or missing passphrase, a file changed, cut
#     short, with another header, and an export whose backup was changed
#     after its checksum was recorded; verify - without a terminal refused
#   - the export refused without a passphrase, without a pre-update backup
#     (OQ-5), to a terminal, not as root, with the data disk not in place,
#     while an update action or another recovery command runs; one whose age
#     fails says so and records nothing
#   - export-source: the newest backup that checks, a damaged one skipped,
#     none refused
#   - the statuses: the last export, one under an earlier passphrase, and
#     the export recommended while no backup disk takes copies
#   - no passphrase, identity or public key in an argument, output or file,
#     and the configuration and the backup nowhere in the clear
# Needs age and age-keygen 1.3 or newer (ci.yml installs them), python3, jq,
# getfattr, setsid and GNU tar; no root, no disk and no VM. Every wrap or unwrap runs
# age's scrypt (about 256 MiB and a second).
#
# Usage: tests/unit/recovery-export.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=image/rootfs/usr/libexec/kamerplanter/disks
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
# shellcheck source=tests/unit/lib/sandbox.sh
. "$root/tests/unit/lib/sandbox.sh"
# shellcheck source=tests/unit/lib/search.sh
. "$root/tests/unit/lib/search.sh"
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
exists() { if [ -e "$1" ]; then echo yes; else echo no; fi; }
has() { if grep -qF -- "$1" "$2" 2>/dev/null; then echo yes; else echo no; fi; }  # has TEXT FILE

age_ready || exit 1
real_python=$(command -v python3)
# Every call of env.sh's age_passphrase and recovery_check in this file runs
# the helpers of the tree.
age_passphrase_helper=$root/image/rootfs/usr/lib/kamerplanter/age-passphrase.py
recovery_check_helper=$root/image/rootfs/usr/lib/kamerplanter/recovery-check.py
# The passphrases of the cases.
PASS='correct horse battery staple 42'
WRONG='a wrong passphrase of some length'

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

# The key of the cases, wrapped with PASS, and the identity it holds, in
# variables only.
wrapped=$(recovery_wrap "$PASS")
recipient=$(recovery_recipient "$PASS" "$wrapped")
identity=$(recovery_unwrap "$PASS" "$wrapped")
expect "setup: a key wrapped with the passphrase" yes "$(recovery_recipient_ok "$recipient" && [ -n "$identity" ] && echo yes)"
key_record() {  # key_record FILE: a record of the key of the cases, generation 1
    mkdir -p "$(dirname "$1")"
    printf 'SCHEME=%s\nRECIPIENT=%s\nWRAPPED=%s\nSET=2026-01-01T00:00:00Z\nGENERATION=1\n' \
        "$recovery_scheme" "$recipient" "$wrapped" >"$1"
    chmod 0600 "$1"
}
ID=0d8b7c52-6f3e-4b1a-9a8e-3c1f2b4d5e6f
DATA_UUID=cccccccc-bbbb-cccc-dddd-eeeeeeeeeeee
CREATED=2026-01-02T03:04:05Z
d_of() { local s; s=$(printf '%64s' ''); printf 'sha256:%s' "${s// /$1}"; }  # d_of C: the digest of 64 times C
D=$(d_of a) E=$(d_of b)

# backup_tree DIR: a pre-update backup in DIR as the guard leaves one: the
# volumes, with a file whose name holds a space, an empty file, a hard link,
# a symbolic link, a directory with the setgid bit and a user attribute, and
# the copy of the release marker. 7 files, 46 bytes besides the hard link.
backup_tree() {
    mkdir -p "$1/arangodb_data/sub" "$1/valkey_data"
    printf 'database-content-of-the-test\n' >"$1/arangodb_data/data"
    printf 'more\n' >"$1/arangodb_data/a file"
    : >"$1/arangodb_data/empty"
    printf 'x\n' >"$1/arangodb_data/sub/x"
    ln "$1/arangodb_data/sub/x" "$1/arangodb_data/sub/x-link"
    ln -s data "$1/arangodb_data/link"
    printf 'rdb\n' >"$1/valkey_data/dump.rdb"
    printf '1.1.0\n' >"$1/data-disk-release"
    chmod 0700 "$1"
    chmod 0750 "$1/arangodb_data"
    chmod 0600 "$1/arangodb_data/data"
    chmod 2770 "$1/valkey_data"
    setfattr -n user.kamerplanter -v test "$1/arangodb_data/data" 2>/dev/null || true
}

# machine DIR: an appliance below DIR, as the globals of env.sh and disks
# name them: the configuration, the pins, this appliance's ID and the
# recovery record of the key of the cases; no data disk and no backup disk
# set up; the pre-update backup D in DIR/backup-D with the record the update
# tool keeps, which the stub DIR/update-tool prints for export-source while
# DIR/source exists (as kamerplanter-update export-source prints it).
machine() {
    records=$1/disks recovery_record=$1/disks/recovery.env recovery_lock=$1/recovery.lock
    appliance_id_file=$1/disks/appliance-id data_disk_record=$1/disks/data.env
    backup_disk_mount=$1/backup-disk recovery_etc=$1/etc/kamerplanter recovery_pins=$1/pinned
    update_state=$1/update update_backups=$1/update/backups lock=$1/disks.lock update_tool=$1/update-tool label=recovery
    if [ ! -e "$1/disks" ]; then
        local sums legacy full
        mkdir -p "$records" "$recovery_etc" "$recovery_pins" "$update_backups" "$1/tmp"
        printf 'FIXTURE_SETTING=the-secrets-file-of-the-test\n' >"$recovery_etc/secrets.env"
        printf 'KAMERPLANTER_DOMAIN=example\n' >"$recovery_etc/kamerplanter.env"
        printf 'pin\n' >"$recovery_pins/POSTGRES_PASSWORD"
        printf '%s\n' "$ID" >"$appliance_id_file"
        key_record "$recovery_record"
        backup_tree "$1/backup-$D"
        sums=$(backup_checksums both "$1/backup-$D" .)
        read -r legacy full <<<"$sums"
        printf 'BACKUP=%s\nDIR=%s\nDATA_RELEASE=1.1.0\nRELEASE=1.2.0\nBACKUP_LOCATION=data-disk\nBACKUP_DISK_UUID=%s\nBACKUP_SHA256=%s\nBACKUP_SHA256_FULL=%s\nBACKUP_TAKEN=%s\nBACKUP_TO=%s\nVOLUMES=arangodb_data valkey_data\n' \
            "$D" "$1/backup-$D" "$DATA_UUID" "$legacy" "$full" "$CREATED" "$E" >"$1/source"
        cat >"$update_tool" <<EOF
#!/bin/bash
[ "\$1" = export-source ] || exit 0
if [ -f "$1/source" ]; then cat "$1/source"; else echo "no pre-update backup is recorded on this appliance" >&2; exit 1; fi
EOF
        chmod 0755 "$update_tool"
    fi
}
systemctl() { echo inactive; }

# export_on DIR [OUT]: `disks recovery export` as root on the appliance below
# DIR, its standard output in OUT (DIR.kpr), its messages in DIR.err, TMPDIR
# in DIR/tmp. Prints the exit status.
export_on() {
    (
        machine "$1"
        .() { :; }
        id() { echo "${AS_UID:-0}"; }
        TMPDIR=$1/tmp
        export TMPDIR
        cmd_recovery export >"${2:-$1.kpr}" 2>"$1.err"
    )
    echo "$?"
}
# verify_on INPUT FILE: `disks recovery verify FILE` as a user other than
# root, INPUT on stdin (no terminal); its output in work/v.out and
# work/v.err. Prints the exit status.
verify_on() {
    (
        machine "$work/m"
        .() { :; }
        id() { echo 1000; }
        printf '%s' "$1" | cmd_recovery verify "$2" >"$work/v.out" 2>"$work/v.err"
    )
    echo "$?"
}
last_err() { tail -n1 "$work/v.err"; }
fr() { record_field "$1" "$2/disks/recovery.env"; }  # fr KEY DIR: KEY of the recovery record of DIR
# opens FILE: the manifest of the recovery file FILE, opened with PASS alone
# (the identity unwrapped from its header; recovery_manifest).
opens() {
    local h i
    h=$(recovery_header_parse <"$1") || return 1
    i=$(recovery_unwrap "$PASS" "$(recovery_field WRAPPED <<<"$h")" 2>/dev/null) || return 1
    recovery_manifest "$i" "$1"
}
payload() {  # payload FILE: the decrypted payload of FILE, with the identity of the cases
    local h
    h=$(recovery_header_parse <"$1") || return 1
    tail -c +"$(($(recovery_field LENGTH <<<"$h") + 1))" -- "$1" | age -d -i <(printf '%s\n' "$identity") 2>/dev/null
}
field_of() { recovery_header_parse <"$2" | recovery_field "$1"; }  # field_of KEY FILE: KEY of the header of FILE

# --- the checksums of recovery-check.py, against env.sh's own ---
m=$work/m
machine "$m"
mkdir -p "$work/manifest"
printf 'FORMAT=1\n' >"$work/manifest/manifest.env"
check_of() {  # check_of [BACKUP_DIR]: what recovery-check.py reports of the payload with the manifest of work/manifest
    local args=()
    mapfile -t args < <(recovery_check_args "${1:+export}")
    recovery_payload "$work/manifest" "${1-}" | python3 -I "$recovery_check_helper" "${args[@]}"
}
report=$(check_of "$m/backup-$D")
expect "check: the manifest first, as its lines" "M FORMAT=1" "$(grep '^M ' <<<"$report" | head -n1)"
expect "check: the backup's checksum is that of backup_checksums legacy" "SUM backup $(backup_checksums legacy "$m/backup-$D" .)" \
    "$(grep '^SUM backup ' <<<"$report")"
expect "check: the configuration's checksum is that of recovery_digest" "SUM config $(recovery_digest)" "$(grep '^SUM config ' <<<"$report")"
config_bytes=$(cat "$m/etc/kamerplanter/kamerplanter.env" "$m/etc/kamerplanter/secrets.env" "$m/pinned/POSTGRES_PASSWORD" | wc -c)
expect "check: the files and bytes counted (the hard link once)" "FILES config 3 $config_bytes|FILES backup 7 46" \
    "$(grep '^FILES ' <<<"$report" | paste -sd'|')"
expect "check: no problem" "" "$(grep '^PROBLEM' <<<"$report")"
report=$(check_of)
expect "check: a copy's payload, the configuration alone" "SUM config $(recovery_digest)|" \
    "$(grep '^SUM config ' <<<"$report")|$(grep '^SUM backup ' <<<"$report")"
expect "check: a backup in a copy's payload is refused" "PROBLEM it holds a member its kind does not: backup|1" \
    "$({ recovery_payload "$work/manifest" "$m/backup-$D" | python3 -I "$recovery_check_helper" config:etc=./kamerplanter config:pinned=./pinned; echo "$?"; } 2>/dev/null | grep -v '^M ' | paste -sd'|')"
expect "check: a stream without the manifest first" "PROBLEM its first member is not manifest.env of at most 65536 bytes" \
    "$(tar -cf - -C "$m" etc | python3 -I "$recovery_check_helper" config:etc=./kamerplanter)"
"$real_python" -I - "$work/escape.tar" <<'PY'
import io, sys, tarfile
with tarfile.open(sys.argv[1], "w", format=tarfile.PAX_FORMAT) as archive:
    for name, data in (("manifest.env", b"FORMAT=1\n"), ("etc/../escape", b"x")):
        info = tarfile.TarInfo(name)
        info.size = len(data)
        archive.addfile(info, io.BytesIO(data))
PY
expect "check: a name with .. is refused, after the manifest" "M FORMAT=1|PROBLEM a member's name holds an empty, . or .. component: etc/../escape" \
    "$(python3 -I "$recovery_check_helper" config:etc=./kamerplanter <"$work/escape.tar" | paste -sd'|')"
expect "check: no tar stream" "PROBLEM its tar stream is damaged or cut short|1" \
    "$({ printf 'not a tar stream' | python3 -I "$recovery_check_helper" config:etc=./kamerplanter; echo "$?"; } | paste -sd'|')"
expect "check: wrong arguments" 2 "$(python3 -I "$recovery_check_helper" config </dev/null 2>/dev/null; echo "$?")"

# --- recovery_check_problem: which failure it names ---
h=$(recovery_header_text export 1 "$wrapped" "$ID" "$CREATED" "$D" 1.1.0 | recovery_header_parse)
mlines=$(for k in "${recovery_manifest_keys[@]}"; do printf 'M %s=%s\n' "$k" "$(recovery_field "$k" <<<"$h")"; done)
good=$mlines$'\nM CONFIG_SHA256=c1\nM BACKUP_SHA256=b1\nSUM config c1\nSUM backup b1\nAGE 0\nCHECK 0'
expect "problem: none" "" "$(recovery_check_problem "$h" "$good")"
expect "problem: age failed on its own" "its encrypted part does not open with the key wrapped in its header, or was changed or cut short" \
    "$(recovery_check_problem "$h" $'PROBLEM its tar stream is damaged or cut short\nAGE 1\nCHECK 1')"
expect "problem: the check stopped early, age in a closed pipe" "its first member is not manifest.env" \
    "$(recovery_check_problem "$h" $'PROBLEM its first member is not manifest.env\nAGE 141\nCHECK 1')"
expect "problem: the header not confirmed" "the header says another CREATED than the manifest" \
    "$(recovery_check_problem "$h" "${good/CREATED=$CREATED/CREATED=2000-01-01T00:00:00Z}")"
expect "problem: the configuration does not match" "the configuration and the pins in it do not match the checksum its manifest records" \
    "$(recovery_check_problem "$h" "${good/SUM config c1/SUM config c2}")"
expect "problem: the backup does not match" "the pre-update backup in it does not match the checksum recorded when it was taken" \
    "$(recovery_check_problem "$h" "${good/SUM backup b1/SUM backup b2}")"
expect "problem: an export without its backup's checksum" "the pre-update backup in it does not match the checksum recorded when it was taken" \
    "$(recovery_check_problem "$h" "${good/M BACKUP_SHA256=b1/M OTHER=b1}")"

# --- an export round trip ---
x=$work/x
expect "export: written" "0|the export is written: keep it off the appliance and apart from the passphrase, and check it with disks recovery verify FILE" \
    "$(export_on "$x")|$(tail -n1 "$x.err")"
expect "export: its header, an export of generation 1 with the backup it holds" "export|1|$D|1.1.0|$ID" \
    "$(field_of KIND "$x.kpr")|$(field_of GENERATION "$x.kpr")|$(field_of BACKUP "$x.kpr")|$(field_of DATA_RELEASE "$x.kpr")|$(field_of APPLIANCE_ID "$x.kpr")"
manifest=$(opens "$x.kpr")
mf() { recovery_field "$1" <<<"$manifest"; }
expect "export: it opens with the passphrase alone, the manifest with the backup's record" \
    "export|$(cd "$x" && machine "$x" && recovery_digest)|1.2.0|data-disk|$DATA_UUID|$(record_field BACKUP_SHA256 "$x/source")|$(record_field BACKUP_SHA256_FULL "$x/source")|$CREATED|$E|arangodb_data valkey_data|export" \
    "$(mf KIND)|$(mf CONFIG_SHA256)|$(mf RELEASE)|$(mf BACKUP_LOCATION)|$(mf BACKUP_DISK_UUID)|$(mf BACKUP_SHA256)|$(mf BACKUP_SHA256_FULL)|$(mf BACKUP_TAKEN)|$(mf BACKUP_TO)|$(mf VOLUMES)|$(mf WRITTEN_BY)"
expect "export: the manifest first, then etc/, pinned/ and the backup" \
    "manifest.env|etc/|etc/kamerplanter.env|etc/secrets.env|pinned/|pinned/POSTGRES_PASSWORD|backup/|backup/arangodb_data/|backup/arangodb_data/a file|backup/arangodb_data/data|backup/arangodb_data/empty|backup/arangodb_data/link|backup/arangodb_data/sub/|backup/arangodb_data/sub/x|backup/arangodb_data/sub/x-link|backup/data-disk-release|backup/valkey_data/|backup/valkey_data/dump.rdb" \
    "$(payload "$x.kpr" | tar -tf - 2>/dev/null | paste -sd'|')"
expect "export: the secrets and the database as they are" "FIXTURE_SETTING=the-secrets-file-of-the-test|database-content-of-the-test" \
    "$(payload "$x.kpr" | tar -xOf - etc/secrets.env 2>/dev/null)|$(payload "$x.kpr" | tar -xOf - backup/arangodb_data/data 2>/dev/null)"
expect "export: the setgid bit of a directory kept" "drwxrws---" \
    "$(payload "$x.kpr" | tar -tvf - --numeric-owner 2>/dev/null | grep ' backup/valkey_data/$' | cut -c1-10)"
expect "export: neither the configuration nor the database in the clear, no public key" "no|no|no" \
    "$(has the-secrets-file-of-the-test "$x.kpr")|$(has database-content-of-the-test "$x.kpr")|$(has "$recipient" "$x.kpr")"
expect "export: no temporary file left" "" "$(searched "$x/tmp" -mindepth 1)"
expect "export: recorded with its backup and generation" "yes|$D|1" \
    "$([[ $(fr EXPORTED "$x") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$ ]] && echo yes)|$(fr EXPORTED_BACKUP "$x")|$(fr EXPORTED_GENERATION "$x")"
expect "export: logged" "recovery-export" "$(jq -r .event "$x/disks/log.jsonl" | tail -n1)"
expect "export: tar asked for the attributes it supports" yes "$(grep -q '^ARGV tar .*--xattrs .*--xattrs-include=\*' "$work/calls.log" && echo yes)"

# verify: the export, with the passphrase as the first line of stdin.
expect "verify: the export checks" "0|$x.kpr checks: it opens with the passphrase, and what it holds matches its checksums; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$x.kpr")|$(head -n1 "$work/v.out")"
expect "verify: what it holds" \
    "  kind:          an export: the configuration, the secrets, the pins and the database of a pre-update backup|  key:           generation 1|  configuration: 3 files, $config_bytes bytes|  data release:  1.1.0|  backup:        of aaaaaaaaaaaa, taken $CREATED; 7 files, 46 bytes, matching the checksum recorded when it was taken" \
    "$(sed -n '2p;4,7p' "$work/v.out" | paste -sd'|')"
expect "verify: when and by which release" yes "$(grep -qx "  written:       [0-9T:Z-]* by release 1.2.0, on the appliance $ID" "$work/v.out" && echo yes)"
expect "verify: from a pipe" 0 "$(verify_on "$PASS"$'\n' <(cat "$x.kpr"))"
expect "verify: a wrong passphrase" "1|the passphrase does not open the key wrapped in $x.kpr; nothing is checked" \
    "$(verify_on "$WRONG"$'\n' "$x.kpr")|$(last_err)"
expect "verify: no passphrase" "1|no passphrase given; nothing is checked" "$(verify_on '' "$x.kpr")|$(last_err)"
expect "verify: not a recovery file" "1|$x.err is no recovery file this release reads: it does not begin with the line KAMERPLANTER-RECOVERY 1" \
    "$(verify_on "$PASS"$'\n' "$x.err")|$(last_err)"
expect "verify: a directory" "1|$x cannot be read as a file" "$(verify_on "$PASS"$'\n' "$x")|$(last_err)"
# A file changed in its encrypted part, cut short, or with another header.
hlen=$(field_of LENGTH "$x.kpr")
size=$(stat -c %s "$x.kpr")
cp "$x.kpr" "$work/flipped.kpr"
"$real_python" -I -c 'import sys
p, o = sys.argv[1], int(sys.argv[2])
d = bytearray(open(p, "rb").read())
d[o] ^= 1
open(p, "wb").write(bytes(d))' "$work/flipped.kpr" "$((hlen + (size - hlen) / 2))"
age_says="its encrypted part does not open with the key wrapped in its header, or was changed or cut short"
expect "verify: one bit changed in the encrypted part" "1|$work/flipped.kpr does not check: $age_says; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$work/flipped.kpr")|$(last_err)"
head -c -64 "$x.kpr" >"$work/short.kpr"
expect "verify: cut short" "1|$work/short.kpr does not check: $age_says; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$work/short.kpr")|$(last_err)"
xh=$(recovery_header_parse <"$x.kpr")
{
    recovery_header_text export 1 "$wrapped" "$ID" 2000-01-01T00:00:00Z "$D" "$(recovery_field DATA_RELEASE <<<"$xh")"
    tail -c +"$((hlen + 1))" -- "$x.kpr"
} >"$work/reheaded.kpr"
expect "verify: another time in the header than in the manifest" \
    "1|$work/reheaded.kpr does not check: the header says another CREATED than the manifest; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$work/reheaded.kpr")|$(last_err)"
# An export whose backup was changed after its checksum was recorded (the
# stub names it all the same; export-source itself refuses it, below).
s=$work/stale
machine "$s"
printf 'changed after the backup\n' >>"$s/backup-$D/arangodb_data/data"
expect "export: a backup changed after its record is written all the same by the stub" 0 "$(export_on "$s")"
expect "verify: the backup does not match its recorded checksum" \
    "1|$s.kpr does not check: the pre-update backup in it does not match the checksum recorded when it was taken; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$s.kpr")|$(last_err)"
# verify - without a terminal: refused (setsid: no controlling terminal).
cat >"$work/driver.sh" <<EOF
# driver.sh ARGS...: disks recovery ARGS as root, sourced as the cases source it.
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
age_passphrase_helper=$age_passphrase_helper recovery_check_helper=$recovery_check_helper
id() { echo 0; }
.() { :; }
cmd_recovery "\$@"
EOF
expect "verify -: without a terminal, refused" \
    "1|with the recovery file on standard input the passphrase is asked for on the terminal, and there is none: name the file instead (disks recovery verify FILE), with the passphrase as the first line of standard input; nothing is checked" \
    "$(setsid -w bash "$work/driver.sh" verify - <"$x.kpr" >/dev/null 2>"$work/d.err"; echo "$?")|$(tail -n1 "$work/d.err")"
# A copy and a backup copy check as well.
(
    machine "$m"
    mkdir -p "$backup_disk_mount"
    recovery_write current.kpr copy "" 1.2.0 "$ID" "WRITTEN_BY=test" >/dev/null
    printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=x\nSHA256_FULL=y\nTAKEN=%s\nTO=%s\n' "$DATA_UUID" "$CREATED" "$E" >"$update_backups/$D"
    recovery_backup_copy "$D" "$update_backups/$D" 1.1.0 1.2.0 "arangodb_data valkey_data"
)
expect "verify: a copy" "0|  kind:          a copy of the configuration, the secrets and the pins|no" \
    "$(verify_on "$PASS"$'\n' "$m/backup-disk/recovery/current.kpr")|$(sed -n 2p "$work/v.out")|$(grep -q '^  backup:' "$work/v.out" && echo yes || echo no)"
expect "verify: a backup copy" "0|  backup:        of aaaaaaaaaaaa, taken $CREATED; the backup itself lies beside this copy on the backup disk" \
    "$(verify_on "$PASS"$'\n' "$m/backup-disk/recovery/$D.kpr")|$(grep '^  backup:' "$work/v.out")"

# --- refusals ---
n=$work/nobackup
machine "$n"
rm -f "$n/source"
expect "export: no pre-update backup, refused, nothing written (OQ-5)" "1|0|yes|yes|" \
    "$(export_on "$n")|$(stat -c %s "$n.kpr")|$(has 'no pre-update backup is recorded on this appliance' "$n.err")|$(has 'no pre-update backup can be exported (see above), so nothing is written' "$n.err")|$(fr EXPORTED "$n")"
p=$work/nopass
machine "$p"
rm -f "$p/disks/recovery.env"
expect "export: no passphrase, refused, no lock file" \
    "1|0|no recovery passphrase is set: an export is encrypted to its key; set one first (disks recovery set); nothing is written|no" \
    "$(export_on "$p")|$(stat -c %s "$p.kpr")|$(tail -n1 "$p.err")|$(exists "$p/recovery.lock")"
expect "export: not as root" "1|disks recovery export must be run as root" "$(AS_UID=1000 export_on "$work/user")|$(tail -n1 "$work/user.err")"
expect "export: with an argument, a usage error" 2 \
    "$( (machine "$x"; .() { :; }; id() { echo 0; }; cmd_recovery export now >/dev/null 2>&1); echo "$?")"
expect "export: the data disk not in place" "1|0|the data disk kp-data is not in place, so the configuration and the pins on it cannot be read; nothing is written" \
    "$(data_disk_placed() { return 1; }; export_on "$work/placed")|$(stat -c %s "$work/placed.kpr")|$(tail -n1 "$work/placed.err")"
mkdir -p "$x/update"
expect "export: an update action running" "1|0|an update action is running; export the recovery file once it is done" \
    "$(exec 6>"$x/update/.lock"; flock -n 6; export_on "$x" "$work/busy.kpr")|$(stat -c %s "$work/busy.kpr")|$(tail -n1 "$x.err")"
expect "export: another recovery command running" "1|another disks recovery command is running; try again once it is done; nothing is written" \
    "$(exec 6>"$x/recovery.lock"; flock -n 6; export_on "$x" "$work/busy2.kpr")|$(tail -n1 "$x.err")"
mkdir -p "$work/broken-bin"
printf '#!/bin/bash\ncat >/dev/null; exit 1\n' >"$work/broken-bin/age"
chmod 0755 "$work/broken-bin/age"
before=$(fr EXPORTED "$x")
expect "export: age failing, said and logged, nothing recorded" \
    "1|the export failed: what reached standard output is incomplete and of no use; delete it|recovery-export-failed|$before" \
    "$(PATH=$work/broken-bin:$PATH export_on "$x" "$work/broken.kpr")|$(tail -n1 "$x.err")|$(jq -r .event "$x/disks/log.jsonl" | tail -n1)|$(fr EXPORTED "$x")"
# To a terminal: refused before anything else, nothing written to it.
on_terminal() {  # on_terminal COMMAND...: COMMAND with a pseudo-terminal as stdin, stdout and stderr; prints what it wrote there, then its exit status
    "$real_python" -I -c 'import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[1], sys.argv[1:])
out = b""
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
_, status = os.waitpid(pid, 0)
sys.stdout.buffer.write(out)
print("rc=%d" % os.waitstatus_to_exitcode(status))' "$@"
}
out=$(on_terminal bash "$work/driver.sh" export)
expect "export: to a terminal, refused, nothing of an export there" "yes|no|yes" \
    "$(grep -qF 'standard output is a terminal: an export is a binary file to keep off the appliance' <<<"$out" && echo yes)|$(grep -qF "$recovery_magic" <<<"$out" && echo yes || echo no)|$(grep -q '^rc=1' <<<"$out" && echo yes)"

# --- export-source: the newest backup that checks ---
OLD=sha256:$(printf '%064d' 7) NEW=sha256:$(printf '%064d' 8)
new_sandbox() {
    SB=$(mktemp -d "$work/sandbox.XXXXXX")
    sandbox_install "$SB" "$root/image/rootfs" /usr/bin/kamerplanter-update /usr/lib/kamerplanter/env.sh
    st=$SB/var/lib/kamerplanter/update
    mkdir -p "$st/backups" "$st/backup" "$SB/var/lib/kamerplanter/disks" "$SB/usr/share/kamerplanter"
    cp "$root/image/rootfs/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
    jq -n --arg old "$OLD" --arg new "$NEW" '{status: {
        booted: {image: {imageDigest: $new, version: "1.2", image: {image: "ghcr.io/example/appliance:stable", transport: "registry"}}},
        rollback: {image: {imageDigest: $old, version: "1.1", image: {image: "ghcr.io/example/appliance:stable", transport: "registry"}}}}}' >"$SB/bootc.json"
}
bootc() { if [ "$1" = status ]; then cat "$SB/bootc.json"; fi; }
agetty() { return 0; }
tool() {  # tool ARGS...: the sandboxed update tool, its output in SB/out and SB/err; prints its exit status
    (
        sandbox_mounts
        export SB
        export -f bootc systemctl agetty
        bash "$SB/usr/bin/kamerplanter-update" "$@" </dev/null >"$SB/out" 2>"$SB/err"
        echo $?
    )
}
system_backup() {  # system_backup D TAKEN: a backup of D on the system disk with its record
    local sums legacy full
    backup_tree "$st/backup/$1"
    sums=$(backup_checksums both "$st/backup/$1" .)
    read -r legacy full <<<"$sums"
    printf 'LOCATION=system-disk\nUUID=\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=%s\nTO=%s\n' "$legacy" "$full" "$2" "$E" >"$st/backups/$1"
}
new_sandbox
expect "export-source: no backup recorded" "1|no pre-update backup is recorded on this appliance" "$(tool export-source)|$(tail -n1 "$SB/err")"
system_backup "$D" 2026-01-01T00:00:00Z
system_backup "$E" 2026-02-01T00:00:00Z
printf 'changed\n' >>"$st/backup/$E/valkey_data/dump.rdb"
expect "export-source: the newer backup damaged, the older one named" \
    "0|$D|$st/backup/$D|1.1.0|1.2|system-disk|$(record_field SHA256 "$st/backups/$D")|$(record_field SHA256_FULL "$st/backups/$D")|2026-01-01T00:00:00Z|$E|arangodb_data valkey_data" \
    "$(tool export-source)|$(record_field BACKUP "$SB/out")|$(record_field DIR "$SB/out")|$(record_field DATA_RELEASE "$SB/out")|$(record_field RELEASE "$SB/out")|$(record_field BACKUP_LOCATION "$SB/out")|$(record_field BACKUP_SHA256 "$SB/out")|$(record_field BACKUP_SHA256_FULL "$SB/out")|$(record_field BACKUP_TAKEN "$SB/out")|$(record_field BACKUP_TO "$SB/out")|$(record_field VOLUMES "$SB/out")"
expect "export-source: why the newer one is skipped" yes \
    "$(grep -qF "the pre-update backup of bbbbbbbbbbbb is not exported: it does not match the checksum recorded when it was taken" "$SB/err" && echo yes)"
printf 'changed\n' >>"$st/backup/$D/data-disk-release"
expect "export-source: none checks" "1|no recorded pre-update backup can be read whole now|" \
    "$(tool export-source)|$(tail -n1 "$SB/err")|$(cat "$SB/out")"

# --- the statuses ---
expect "status: the last export, the export recommended without a backup disk" \
    "  exported: $(fr EXPORTED "$x"), with the pre-update backup of aaaaaaaaaaaa|  copies: none on a backup disk now: no backup disk kp-backup is set up; keep an export off the appliance instead (disks recovery export > FILE)" \
    "$( (machine "$x"; recovery_details) | grep -e '^  exported:' -e '^  copies:' | paste -sd'|')"
record_set "$x/disks/recovery.env" GENERATION=2 PREVIOUS_SET=2026-01-01T00:00:00Z
expect "status: after a change of the passphrase, the export opens with the earlier one" \
    "  exports made before 2026-01-01T00:00:00Z open with the earlier passphrase, set on 2026-01-01T00:00:00Z|  exported: $(fr EXPORTED "$x"), with the pre-update backup of aaaaaaaaaaaa; opens with an earlier passphrase only" \
    "$( (machine "$x"; recovery_details) | grep -e '^  exports made' -e '^  exported:' | paste -sd'|')"
new_sandbox
cp -p "$x/disks/recovery.env" "$SB/var/lib/kamerplanter/disks/recovery.env"
tool status --json >/dev/null
expect "update status --json: the last export" "$(fr EXPORTED "$x")|$D|1|true|no backup disk kp-backup is set up" \
    "$(jq -r '.recovery.exported | "\(.time)|\(.backup)|\(.generation)|\(.earlierPassphrase)"' "$SB/out")|$(jq -r .recovery.noCopies "$SB/out")"
tool status >/dev/null
expect "update status: the last export, the export recommended" \
    "  exported:     $(fr EXPORTED "$x"), with the pre-update backup of aaaaaaaaaaaa; opens with an earlier passphrase only|  copies:       none on a backup disk now: no backup disk kp-backup is set up; keep an export off the appliance instead (disks recovery export > FILE)" \
    "$(grep -e '^  exported:' -e '^  copies:' "$SB/out" | paste -sd'|')"
expect "update status: never the public key" no "$(has "$recipient" "$SB/out")"

# --- #255: a hybrid key, which a later release sets and this one reads ---
hybrid=$(hybrid_wrap "$PASS")
hybrid_recipient=$(recovery_recipient "$PASS" "$hybrid")
expect "hybrid: a key wrapped with the passphrase" age1pq1 "${hybrid_recipient:0:7}"
y=$work/hybrid
recipient=$hybrid_recipient wrapped=$hybrid machine "$y"
expect "hybrid: exported, the wrapped key in the header" "0|yes" \
    "$(export_on "$y")|$([ "$(field_of WRAPPED "$y.kpr")" = "$hybrid" ] && echo yes)"
expect "hybrid: the export checks" "0|$y.kpr checks: it opens with the passphrase, and what it holds matches its checksums; nothing is changed" \
    "$(verify_on "$PASS"$'\n' "$y.kpr")|$(head -n1 "$work/v.out")"
expect "hybrid: not with a wrong passphrase" "1|the passphrase does not open the key wrapped in $y.kpr; nothing is checked" \
    "$(verify_on "$WRONG"$'\n' "$y.kpr")|$(last_err)"

# --- secrets ---
expect "secrets: no passphrase or identity in any file, output or argument" "" \
    "$(grep -rlaF -e "$PASS" -e "$WRONG" -e AGE-SECRET-KEY "$work" | sed "s|^$work/||" | sort | paste -sd' ')"
expect "secrets: the public key only in the records" "" \
    "$(grep -rlaF -e "$recipient" -e "$hybrid_recipient" "$work" | grep -v '/recovery\.env$' | sed "s|^$work/||" | sort | paste -sd' ')"
expect "secrets: age ran with no key in its arguments" yes \
    "$(grep -q '^ARGV age -e ' "$work/calls.log" && grep -q '^ARGV age -d ' "$work/calls.log" && ! grep -q 'age1' "$work/calls.log" && echo yes)"
expect "secrets: the configuration in the clear only where it lives" "" \
    "$(grep -rlaF the-secrets-file-of-the-test "$work" | grep -v '/etc/kamerplanter/secrets\.env$' | sed "s|^$work/||" | sort | paste -sd' ')"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
