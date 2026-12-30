#!/usr/bin/env bash
# shellcheck disable=SC2329 # the stubs are called by the functions under test
# Checks the recovery passphrase (spec/distribution-requirements/ E19,
# project/requirements/data-disk-recovery.md R1, R2): `disks recovery set`
# (image/rootfs/usr/libexec/kamerplanter/disks) and the age calls of the
# shared parser (image/rootfs/usr/lib/kamerplanter/env.sh) with the real age
# through its pseudo-terminal helper (age-passphrase.py), and the notice of
# `disks status`, `kamerplanter-update status` and the console while no
# passphrase is set. Cases U1 to U4 of the plan of #232:
#   U1  the wrapped identity: a plain age file that opens with the passphrase
#       through the non-terminal path, to the public key recorded, and with no
#       other passphrase
#   U2  the passphrase: its rules, one line from stdin without a terminal,
#       never from an argument; neither it nor the identity in an argument of
#       any command run, the environment, the output or a file
#   U3  recovery.env: written only after the round trip passed, as root,
#       0600; an existing record is not replaced without the current
#       passphrase or a confirmation (the change itself, U9, is in
#       tests/unit/recovery-copies.sh)
#   U4  R2: the notice without a record, in the three places; nothing written
# Needs age and age-keygen 1.3 or newer (ci.yml installs them), python3 and jq;
# no root, no disk and no VM. Every wrap or unwrap runs age's scrypt (about 256 MiB
# and a second).
#
# Usage: tests/unit/recovery.sh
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

age_ready || exit 1
real_age=$(command -v age)
real_keygen=$(command -v age-keygen)
real_python=$(command -v python3)
echo "age $("$real_age" --version 2>&1)"
helper=$root/image/rootfs/usr/lib/kamerplanter/age-passphrase.py
# Every call of env.sh's age_passphrase in this file runs the helper of the tree.
age_passphrase_helper=$helper
# The passphrase of the cases; the other passphrases below differ from it.
PASS='correct horse battery staple 42'
WRONG='a wrong passphrase of some length'

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Every age, age-keygen and python3 the code under test runs is one of these:
# each notes its arguments in calls.log and its environment in env.log, age also
# its post-quantum settings in pqc.log, then runs the real one. With
# BREAK_ROUND_TRIP set, age -e -R encrypts to another, fresh key, so that the
# round trip fails (U3).
mkdir -p "$work/bin"
for tool in age age-keygen python3; do
    case $tool in
        age) real=$real_age ;;
        age-keygen) real=$real_keygen ;;
        python3) real=$real_python ;;
    esac
    cat >"$work/bin/$tool" <<EOF
#!/bin/bash
# One write per line: age-keygen and python3 run at once in one pipe, and
# their notes must not interleave inside a line.
printf 'ARGV %s%s\n' "$tool" "\$(printf ' %s' "\$@")" >>"$work/calls.log"
env | sed 's/^/ENV /' >>"$work/env.log"
if [ "$tool" = age ]; then
    printf '%s %s %s\n' "\${1-}" "\${AGE_PQC_REQUIRED-unset}" "\${AGE_PQC_WARNINGS-unset}" >>"$work/pqc.log"
fi
if [ "$tool" = age ] && [ -n "\${BREAK_ROUND_TRIP-}" ] && [ "\${1-}" = -e ] && [ "\${2-}" = -R ]; then
    exec "$real" -e -R <("$real_keygen" 2>/dev/null | "$real_keygen" -y)
fi
exec "$real" "\$@"
EOF
    chmod 0755 "$work/bin/$tool"
done

# set_in DIR INPUT [ARG...]: `disks recovery set` (or ARGs after set) as root,
# with the records in DIR and INPUT on stdin, which is no terminal; its
# output in DIR/out. Prints the exit status.
set_in() {
    local dir=$1 input=$2
    shift 2
    mkdir -p "$dir/disks" "$dir/tmp"
    (
        records=$dir/disks recovery_record=$dir/disks/recovery.env recovery_lock=$dir/recovery.lock
        age_passphrase_helper=$helper update_tool=true
        PATH=$work/bin:$PATH TMPDIR=$dir/tmp
        export TMPDIR BREAK_ROUND_TRIP
        # cmd_recovery sources /usr/lib/kamerplanter/env.sh, sourced here already.
        .() { :; }
        id() { echo "${AS_UID:-0}"; }
        printf '%s' "$input" | cmd_recovery set "$@" >"$dir/out" 2>&1
    )
    echo "$?"
}
field() { record_field "$1" "$2/disks/recovery.env"; }
last_line() { tail -n1 "$1/out"; }

# --- U2: the rules of a passphrase (OQ-4) ---
expect "passphrase: 12 characters are taken" "" "$(recovery_passphrase_problem 'twelve chars')"
expect "passphrase: 11 characters are not" "it is shorter than 12 characters" "$(recovery_passphrase_problem 'eleven char')"
expect "passphrase: empty" "it is shorter than 12 characters" "$(recovery_passphrase_problem '')"
expect "passphrase: 1024 characters are taken" "" "$(recovery_passphrase_problem "$(printf 'x%.0s' {1..1024})")"
expect "passphrase: 1025 are not" "it is longer than 1024 characters" "$(recovery_passphrase_problem "$(printf 'x%.0s' {1..1025})")"
expect "passphrase: a tab is a control character" "it holds a control character" "$(recovery_passphrase_problem $'twelve\tchars and more')"
expect "passphrase: an escape is one" "it holds a control character" "$(recovery_passphrase_problem $'twelve chars\e[2J')"
expect "passphrase: DEL is one" "it holds a control character" "$(recovery_passphrase_problem $'twelve chars\x7f')"
expect "passphrase: the two entries the same" "" "$(recovery_passphrase_problem "$PASS" "$PASS")"
expect "passphrase: the two entries differ" "the two entries differ" "$(recovery_passphrase_problem "$PASS" "$PASS ")"
expect "passphrase: a short one is refused before the second entry is compared" "it is shorter than 12 characters" \
    "$(recovery_passphrase_problem short other)"
expect "public key: a real one" yes "$(recovery_recipient_ok age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p && echo yes)"
expect "public key: a character outside Bech32 (b)" no "$(recovery_recipient_ok age1bl3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8p && echo yes || echo no)"
# A hybrid key (#255), each near miss one step away from the synthetic one.
hybrid_body=$(printf 'q%.0s' {1..1952})
key_ok() { if recovery_recipient_ok "$1"; then echo yes; else echo no; fi; }
expect "public key: a hybrid one" yes "$(key_ok "age1pq1$hybrid_body")"
expect "public key: a hybrid one, a character short" no "$(key_ok "age1pq1${hybrid_body%q}")"
expect "public key: a hybrid one, a character long" no "$(key_ok "age1pq1${hybrid_body}q")"
expect "public key: a hybrid one, a character outside Bech32 (b)" no "$(key_ok "age1pq1b${hybrid_body%q}")"
expect "public key: a hybrid one, its last character a line end" no "$(key_ok "age1pq1${hybrid_body%q}"$'\n')"
expect "public key: another type at the length of a hybrid one" no "$(key_ok "age1pz1$hybrid_body")"
expect "public key: the prefix of a hybrid one at the length of X25519" no "$(key_ok "age1pq1${hybrid_body:0:55}")"
expect "public key: too short" no "$(recovery_recipient_ok age1ql3z7hjy54pw3hyww5ayyfg7zqgvc7w3j2elw8zmrj2kg5sfn9aqmcac8 && echo yes || echo no)"

# --- U1, U2, U3: a passphrase set ---
ok=$work/ok
expect "set: the passphrase as one line on stdin" 0 "$(set_in "$ok" "$PASS"$'\n')"
expect "set: what it says last" \
    "the recovery passphrase is set; it is not stored on the appliance: keep it safe, off the appliance, since nothing encrypted to its key can be opened without it" \
    "$(last_line "$ok")"
rec=$ok/disks/recovery.env
expect "record: a regular file of mode 0600" "regular file 600" "$(stat -c '%F %a' "$rec" 2>&1)"
expect "record: the keys, in order" "SCHEME RECIPIENT WRAPPED SET GENERATION" "$(sed -n 's/=.*//p' "$rec" | paste -sd' ')"
expect "record: scheme and generation" "age-wrapped-1 1" "$(field SCHEME "$ok") $(field GENERATION "$ok")"
expect "record: set at a UTC time" yes "$([[ $(field SET "$ok") =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] && echo yes)"
expect "record: usable" "" "$(recovery_record_problem "$rec")"
recipient=$(field RECIPIENT "$ok")
wrapped=$(field WRAPPED "$ok")
expect "record: an age public key" yes "$(recovery_recipient_ok "$recipient" && echo yes)"
expect "record: the public key is X25519 (#255)" yes "$([[ $recipient =~ ^age1[^1]{58}$ ]] && echo yes)"
expect "record: logged without a secret" "recovery-set" "$(jq -r .event "$ok/disks/log.jsonl" 2>&1)"
# U1: a plain age file of age's passphrase format, which stock age opens with
# the passphrase alone (here through the helper, which only types it).
expect "wrapped: an age v1 file" age-encryption.org/v1 "$(base64 -d <<<"$wrapped" | head -c 21)"
expect "wrapped: with one scrypt recipient (the passphrase) and no other" "1|1" \
    "$(base64 -d <<<"$wrapped" | grep -a -c '^-> scrypt ')|$(base64 -d <<<"$wrapped" | grep -a -c '^-> ')"
unwrapped_key() {  # unwrapped_key PASSPHRASE: the public key of what stock age opens, through the helper
    { printf '%s\n' "$1"; base64 -d <<<"$wrapped"; } | python3 -I "$helper" age -d 2>/dev/null | age-keygen -y 2>/dev/null
}
expect "unwrap: with the passphrase, the identity of the public key recorded" "$recipient" "$(unwrapped_key "$PASS")"
expect "unwrap: it holds one age identity" 1 \
    "$({ printf '%s\n' "$PASS"; base64 -d <<<"$wrapped"; } | python3 -I "$helper" age -d 2>/dev/null | grep -c '^AGE-SECRET-KEY-1')"
expect "unwrap: and nothing beside it" 1 \
    "$({ printf '%s\n' "$PASS"; base64 -d <<<"$wrapped"; } | python3 -I "$helper" age -d 2>/dev/null | wc -l)"
expect "unwrap: another passphrase opens nothing" "1|" \
    "$({ printf '%s\n' "$WRONG"; base64 -d <<<"$wrapped"; } | python3 -I "$helper" age -d >"$work/wrong.out" 2>/dev/null; echo "$?|$(cat "$work/wrong.out")")"
expect "unwrap: the passphrase with the line end of a terminal (CR) opens it" "$recipient" "$(unwrapped_key "$PASS"$'\r')"
expect "recipient: as the record holds it" "$recipient" "$(recovery_recipient "$PASS" "$wrapped")"
expect "recipient: none with another passphrase" "1|" "$(r=$(recovery_recipient "$WRONG" "$wrapped" 2>/dev/null); echo "$?|$r")"
expect "round trip: with the passphrase" 0 "$(recovery_round_trip "$PASS" "$wrapped" "$recipient"; echo "$?")"
expect "round trip: not with another passphrase" 1 "$(recovery_round_trip "$WRONG" "$wrapped" "$recipient" 2>/dev/null; echo "$?")"
expect "helper: no passphrase line" 2 "$(printf '' | python3 -I "$helper" age -d 2>/dev/null; echo "$?")"
# U2: the helper and age ran (age -p wrapped it), and neither the passphrase
# nor an unwrapped identity is in an argument or the environment of any of
# them, in the output, or in any file (the sandbox, TMPDIR in it, the logs).
expect "argv: the helper wrapped with age -p" yes "$(grep -qxF "ARGV python3 -I $helper age -p" "$work/calls.log" && echo yes)"
expect "argv: and unwrapped with age -d" yes "$(grep -qxF "ARGV python3 -I $helper age -d" "$work/calls.log" && echo yes)"
expect "argv: the key generated as X25519 by name, no other generated" "ARGV age-keygen -pq=false" \
    "$(grep '^ARGV age-keygen' "$work/calls.log" | grep -vx 'ARGV age-keygen -y' | sort -u)"
# age's post-quantum settings (env.sh) reach every age, the direct calls and
# those of the helper, and its warning about X25519 keys does not show.
pqc='ALLOW_INSECURE SILENCE_I_KNOW_ITS_NOT_SAFE'
expect "age: every call with the post-quantum settings of env.sh" "-d $pqc|-e $pqc|-p $pqc" "$(sort -u "$work/pqc.log" | paste -sd'|')"
expect "set: no warning of age in what it says" "" "$(grep -F 'age: warning' "$ok/out")"
leaks() {  # leaks: the files below work that hold the passphrase or an age identity
    grep -rlaF -e "$PASS" -e AGE-SECRET-KEY "$work" | sed "s|^$work/||" | sort | paste -sd' '
}
expect "secrets: in no argument, environment, output or file" "" "$(leaks)"
: >"$work/calls.log"

# U2: the first line only, a CR at its end dropped, a last line without a
# line end; never from an argument; only as root.
opens() {  # opens DIR: whether the record in DIR is set and opens with PASS to its public key
    local r
    r=$(recovery_recipient "$PASS" "$(field WRAPPED "$1")" 2>/dev/null) && [ -n "$r" ] && [ "$r" = "$(field RECIPIENT "$1")" ] && echo yes
}
expect "set: only the first line of stdin is the passphrase" "0|yes" \
    "$(set_in "$work/lines" "$PASS"$'\n'"second line"$'\n')|$(opens "$work/lines")"
expect "set: a CR at the end of the line is dropped" "0|yes" "$(set_in "$work/crlf" "$PASS"$'\r\n')|$(opens "$work/crlf")"
expect "set: a last line without a line end" "0|yes" "$(set_in "$work/noeol" "$PASS")|$(opens "$work/noeol")"
expect "set: no passphrase on stdin" "1|no passphrase on standard input; nothing is changed|no" \
    "$(set_in "$work/empty" '')|$(last_line "$work/empty")|$([ -e "$work/empty/disks/recovery.env" ] && echo yes || echo no)"
expect "set: a short passphrase is refused, not named" "1|the passphrase is not taken: it is shorter than 12 characters; nothing is changed|no|no" \
    "$(set_in "$work/short" 'short pass'$'\n')|$(last_line "$work/short")|$([ -e "$work/short/disks/recovery.env" ] && echo yes || echo no)|$(grep -qF 'short pass' "$work/short/out" && echo yes || echo no)"
expect "set: a control character is refused" "1|the passphrase is not taken: it holds a control character; nothing is changed" \
    "$(set_in "$work/ctl" $'a passphrase\twith a tab\n')|$(last_line "$work/ctl")"
expect "set: the passphrase as an argument is a usage error" "2|no|no" \
    "$(set_in "$work/argv" "$PASS"$'\n' "$PASS")|$([ -e "$work/argv/disks/recovery.env" ] && echo yes || echo no)|$(grep -qF "$PASS" "$work/calls.log" && echo yes || echo no)"
expect "set: not as root" "1|disks recovery set must be run as root|no" \
    "$(AS_UID=1000 set_in "$work/user" "$PASS"$'\n')|$(last_line "$work/user")|$([ -e "$work/user/disks/recovery.env" ] && echo yes || echo no)"

# U3: written only after the round trip passed.
expect "set: a round trip that fails writes nothing" \
    "1|a test message encrypted to the recovery key does not decrypt with it; nothing is changed|" \
    "$(BREAK_ROUND_TRIP=1 set_in "$work/broken" "$PASS"$'\n')|$(last_line "$work/broken")|$(ls -A "$work/broken/disks")"
# A record there already is not replaced by another passphrase alone: one
# that does not open the key asks for a confirmation, and without it nothing
# changes; nor is a record replaced that cannot be used.
cp -p "$rec" "$work/before"
expect "set: a wrong current passphrase without a confirmation changes nothing" \
    "1|the recovery key is not replaced; nothing is changed|same" \
    "$(set_in "$ok" "$WRONG"$'\n')|$(last_line "$ok")|$(cmp -s "$rec" "$work/before" && echo same)"
mkdir -p "$work/bad/disks"
printf 'SCHEME=other\n' >"$work/bad/disks/recovery.env"
expect "set: a record that cannot be used is not replaced" \
    "1|the recovery record cannot be used: $work/bad/disks/recovery.env names no scheme this release knows; this release does not replace it: remove it (rm $work/bad/disks/recovery.env), then set the passphrase again; nothing is changed|SCHEME=other" \
    "$(set_in "$work/bad" "$PASS"$'\n')|$(last_line "$work/bad")|$(cat "$work/bad/disks/recovery.env")"
mkdir -p "$work/locked"
expect "set: another recovery command holds the lock" "1|another disks recovery command is running; try again once it is done; nothing is changed|no" \
    "$(exec 6>"$work/locked/recovery.lock"; flock -n 6; set_in "$work/locked" "$PASS"$'\n')|$(last_line "$work/locked")|$([ -e "$work/locked/disks/recovery.env" ] && echo yes || echo no)"
expect "secrets: none in any file after the refusals" "" "$(leaks)"

# recovery_record_problem: what makes a record unusable.
problem_of() {  # problem_of CONTENT: recovery_record_problem of a record holding CONTENT
    printf '%s' "$1" >"$work/rec.env"
    recovery_record_problem "$work/rec.env"
}
good=$(cat "$rec")
expect "record problem: the record set" "" "$(problem_of "$good")"
expect "record problem: another scheme" "$work/rec.env names no scheme this release knows" "$(problem_of "${good/SCHEME=age-wrapped-1/SCHEME=age-wrapped-2}")"
expect "record problem: no public key" "$work/rec.env holds no public key" "$(problem_of "${good/RECIPIENT=age1/RECIPIENT=x}")"
expect "record problem: no wrapped key" "$work/rec.env holds no wrapped key" "$(problem_of "${good/WRAPPED=/WRAPPED=!}")"
ln -sfn "$rec" "$work/link.env"
expect "record problem: a symbolic link" "$work/link.env is not a regular file" "$(recovery_record_problem "$work/link.env")"

# --- #255: the keys this release reads and does not write ---
# A hybrid key, as a later release wraps it: after a rollback to this one,
# its record is as usable as one set here.
hybrid=$(hybrid_wrap "$PASS")
hybrid_recipient=$(recovery_recipient "$PASS" "$hybrid")
expect "hybrid: opens with the passphrase to a hybrid public key of 1959 characters" "age1pq1|1959" \
    "${hybrid_recipient:0:7}|${#hybrid_recipient}"
expect "hybrid: opens with no other passphrase" "1|" "$(r=$(recovery_recipient "$WRONG" "$hybrid" 2>/dev/null); echo "$?|$r")"
expect "hybrid: round trip" 0 "$(recovery_round_trip "$PASS" "$hybrid" "$hybrid_recipient"; echo "$?")"
expect "hybrid: the wrapped key is taken from a file" "" "$(recovery_wrapped_problem "$hybrid")"
printf 'SCHEME=%s\nRECIPIENT=%s\nWRAPPED=%s\nSET=2026-01-01T00:00:00Z\nGENERATION=1\n' \
    "$recovery_scheme" "$hybrid_recipient" "$hybrid" >"$work/hybrid.env"
expect "hybrid: the record is usable, the passphrase set" "|ready|passphrase set on 2026-01-01T00:00:00Z" \
    "$(recovery_record=$work/hybrid.env; recovery_record_problem "$recovery_record"; echo "|$(recovery_ready && echo ready)|$(recovery_status)")"
# What the hybrid cases here and in recovery-copies.sh, recovery-export.sh and
# recover.sh show, stated for the other releases (#256).
expect "features: this image lists recovery-hybrid-key" yes \
    "$(has_feature "$root/image/rootfs" recovery-hybrid-key && echo yes || echo no)"
# v0.1.0 wrapped age-keygen's whole output, its comments included.
commented=$({ printf '%s\n' "$PASS"; age-keygen -pq=false 2>/dev/null; } | age_passphrase -p | base64 -w0)
commented_recipient=$(recovery_recipient "$PASS" "$commented")
expect "v0.1.0: a key wrapped with its comments is still read" "62|0|" \
    "${#commented_recipient}|$(recovery_round_trip "$PASS" "$commented" "$commented_recipient"; echo "$?")|$(recovery_wrapped_problem "$commented")"
expect "secrets: none in any file after the other keys" "" "$(leaks)"

# --- U4: R2, the notice while no passphrase is set ---
notice='no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)'
expect "notice: the text of the plan (5.2)" "$notice" "$recovery_notice"
expect "recovery_status: no record" "$notice" "$(recovery_record=$work/none.env; recovery_status)"
expect "recovery_status: a record" "passphrase set on $(field SET "$ok")" "$(recovery_record=$rec; recovery_status)"
expect "recovery_status: a record that cannot be used" "the recovery record cannot be used: $work/bad/disks/recovery.env names no scheme this release knows" \
    "$(recovery_record=$work/bad/disks/recovery.env; recovery_status)"
# disks status: one line after the disks, nothing written.
status_with() {  # status_with RECORD: the line recovery: of disks status, and what lies in the records after it
    (
        d=$(mktemp -d "$work/status.XXXXXX")
        records=$d/disks recovery_record=$1
        data_disk_move=$d/disks/move.env data_disk_switch=$d/disks/switch.env data_disk_former=$d/disks/former-disks
        .() { :; }
        out=$(cmd_status 2>&1)
        printf '%s|%s' "$(grep '^recovery:' <<<"$out")" "$(ls -A "$d" 2>&1)"
    )
}
expect "disks status: without a passphrase, the notice, nothing written" "recovery: $notice|" "$(status_with "$work/none.env")"
expect "disks status: with a passphrase" "recovery: passphrase set on $(field SET "$ok")|" "$(status_with "$rec")"

# kamerplanter-update status (text and JSON) and the console, in a sandbox as
# tests/unit/backup.sh runs the tool: version 1.2 booted, nothing else.
new_sandbox() {
    SB=$(mktemp -d "$work/sandbox.XXXXXX")
    sandbox_install "$SB" "$root/image/rootfs" /usr/bin/kamerplanter-update /usr/lib/kamerplanter/env.sh
    mkdir -p "$SB/var/lib/kamerplanter/update/backups" "$SB/var/lib/kamerplanter/disks" "$SB/usr/share/kamerplanter"
    cp "$root/image/rootfs/usr/share/kamerplanter/kamerplanter.env" "$SB/usr/share/kamerplanter/"
    jq -n --arg d "sha256:$(printf '%064d' 8)" '{status: {booted: {image: {imageDigest: $d, version: "1.2",
        image: {image: "ghcr.io/example/appliance:stable", transport: "registry"}}}}}' >"$SB/bootc.json"
}
bootc() { if [ "$1" = status ]; then cat "$SB/bootc.json"; fi; }
systemctl() { return 0; }
agetty() { return 0; }
tool() {  # tool ARGS...: the sandboxed update tool, stdout in SB/out; prints its exit status
    (
        sandbox_mounts
        export SB
        export -f bootc systemctl agetty
        bash "$SB/usr/bin/kamerplanter-update" "$@" </dev/null >"$SB/out" 2>"$SB/err"
        echo $?
    )
}
issue_line() { grep '^  recovery:' "$SB/run/issue.d/50-kamerplanter.issue" 2>/dev/null; }
new_sandbox
expect "update status --json: no passphrase" '0|{"passphrase":false,"set":null,"copies":[],"exported":null,"problem":null}' \
    "$(tool status --json)|$(jq -c .recovery "$SB/out" 2>&1)"
expect "update status: the notice" "0|Recovery:       $notice" "$(tool status)|$(grep '^Recovery:' "$SB/out")"
expect "console: the notice" "0|  recovery: no passphrase set (see: disks recovery set)" "$(tool issue)|$(issue_line)"
expect "R2: nothing written for it" "" "$(ls -A "$SB/var/lib/kamerplanter/disks")"
cp -p "$rec" "$SB/var/lib/kamerplanter/disks/recovery.env"
expect "update status --json: a passphrase set, no backup disk" \
    "0|{\"passphrase\":true,\"set\":\"$(field SET "$ok")\",\"generation\":1,\"previousSet\":null,\"copiesIn\":null,\"noCopies\":\"no backup disk kp-backup is set up\",\"lastFailure\":null,\"copies\":[],\"withoutCopy\":[],\"kept\":null,\"exported\":null,\"problem\":null}" \
    "$(tool status --json)|$(jq -c .recovery "$SB/out" 2>&1)"
expect "update status: when it was set, never the public key" "0|Recovery:       passphrase set on $(field SET "$ok")|no" \
    "$(tool status)|$(grep '^Recovery:' "$SB/out")|$(grep -qF "$recipient" "$SB/out" && echo yes || echo no)"
expect "console: no line with a passphrase set" "0|" "$(tool issue)|$(issue_line)"
printf 'SCHEME=other\n' >"$SB/var/lib/kamerplanter/disks/recovery.env"
expect "update status --json: a record that cannot be used" "0|false|$SB/var/lib/kamerplanter/disks/recovery.env names no scheme this release knows" \
    "$(tool status --json)|$(jq -r '.recovery.passphrase' "$SB/out" 2>&1)|$(jq -r '.recovery.problem' "$SB/out" 2>&1)"
expect "console: a record that cannot be used" "0|  recovery: the record of the passphrase cannot be used (see: disks status)" "$(tool issue)|$(issue_line)"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
