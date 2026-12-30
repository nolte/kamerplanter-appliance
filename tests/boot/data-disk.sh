#!/usr/bin/env bash
# Boot tests with a data disk (spec/distribution-requirements/ E6-E16,
# requirement R18 of project/requirements/data-disk.md). Runs inside the tool
# container (see build/in-tools.sh), after `task image:build` and
# `task disk:build`.
#
# The appliance under test is a release: the variant "next" of
# tests/boot/variants with the release version 1.1.0, built on the image under
# test and written to its own disk, since a development build never marks a
# data disk (E13). The development build of `task disk:build` plays the older
# system in the downgrade step. The disks are qcow2 files attached as
# virtio-blk with a serial, named to the appliance by the credential
# kamerplanter.data-disk (/dev/disk/by-id/virtio-SERIAL); a disk is attached
# to a running VM through QEMU's monitor. The guests have no internet access:
# every container image comes with the disk.
#
#   tests/boot/data-disk.sh [step ...]   (default: all steps)
#
# Steps, in order, each needing the ones before it unless it says otherwise:
#   build    the release image and its disk (d0)
#   none     no data disk; the baseline of SELinux denials (d1)
#   first-reuse  on that running appliance, a move onto a disk too small for
#            the data, which fails and leaves its move-id; that disk named
#            again (emptied without a force), with another appliance's
#            move-id (refused, then taken with the force); a stale line of
#            move-targets pruned (d17, R8 of
#            project/requirements/data-disk-switch.md)
#   move     moving that running appliance onto a newly named disk, the health
#            check from it, the move-id on the disk, and the deletion of the
#            system disk's copy (d4)
#   data     a fresh appliance with a blank data disk (d2)
#   replace  a fresh appliance of the same release on the same disk: data,
#            logins and encrypted fields kept (d3)
#   missing  the same appliance without its disk, then with it again (d5)
#   downgrade  an older system on the disk: refused, then allowed (d6)
#   luks     an encrypted data disk with its key from a credential (d7)
#   backup   a backup disk next to the data disk (d8)
#   recovery on the appliance of backup, the notice while no recovery
#            passphrase is set, then `disks recovery set` and the copies on
#            the backup disk, a reboot and a change of the user file, then a
#            change of the passphrase (r1, E19, E20)
#   export   on the appliance of recovery without the backup disk, an export
#            over SSH with a pre-update backup on the data disk, and its check
#            with disks recovery verify (x1, E20a)
#   recover-prep  on the appliance of recovery, a pre-update backup of its
#            databases on the backup disk with its copy, and an export of it
#            (r2-prep)
#   recover  a new appliance with a blank data disk and that backup disk:
#            disks recover --from-backup onto the data disk in place (r2, E21)
#   recover-forced  on that running appliance, now holding an account: a
#            recovery refused without --force and with an earlier passphrase,
#            then one with --force from the export, what it replaced kept (r3)
#   recover-export  a new appliance without disks: disks recover
#            --from-export onto the system disk (x2)
#   recover-lost  the appliance of d3 without its data disk (E12): disks
#            recover --from-export --onto a blank disk, past the lost disk
#            onto the system disk, then moved onto that disk (E11); the old
#            disk attached again is relabelled kp-data-former (x3)
#   recovery-older  a release before the copies (the variant pre-recovery,
#            its scripts fetched by vm-tests.yml) on the disks of recovery:
#            the backup disk accepted, recovery/ left as it is (r7)
#   retire   retiring that backup disk, then a reboot without it (d9)
#   luks-switch  the encrypted disk of luks switched onto a blank disk with a
#            new key (d14, E17)
#   switch   the data disk of data switched onto a blank disk while running,
#            a pre-update backup taken along; a reboot with both disks (d10)
#   fallback a switch onto another disk whose health check fails: back on
#            the old disk (d11)
#   reuse    the disk of that failed switch taken again without --force (d12)
#   refuse   switches refused before anything changes, on the VM of reuse
#            (d15)
#   older    a switch, then a release before the switch on the disks it left
#            (d16, E18; needs the scripts vm-tests.yml fetches)
#   system   the data disk of data switched back onto the system disk while
#            running, a pre-update backup taken along; a reboot with the old
#            disk attached (d13, #22 item B)
#   system-older  on that running VM, the scripts of the release before the
#            switch on the data the switch left on the system disk (d16-system;
#            needs the scripts vm-tests.yml fetches)
#
# shellcheck disable=SC2016,SC2329
# SC2016: guest commands are single-quoted on purpose; they expand in the guest.
# SC2329: the step_* functions are dispatched by name at the bottom.
set -uo pipefail

WORK=.build/data-disk
mkdir -p "$WORK"
# Set again after run.sh, which resolves it, so that it never falls back to
# the development build's disk while this one does not exist yet.
export DISK=$PWD/$WORK/disk.raw
# shellcheck source=/dev/null
source "$(dirname "$0")/run.sh"
DISK=$PWD/$WORK/disk.raw
RESULTS=$OUT/data-disk-results.tsv

BASE=${IMAGE_REF:-localhost/kamerplanter-appliance:poc}
RELEASE=1.1.0
RELEASE_IMAGE=localhost/kamerplanter-appliance:test-data-disk
DEV_DISK=$PWD/.build/disk.raw
# shellcheck disable=SC2034 # read by start_vm and monitor in run.sh
VM_MONITOR=10044
API=http://127.0.0.1:18000/api/v1
# A test account in a throwaway VM.
EMAIL=data-disk@example.org
PASSWORD=Data-Disk-Test-1234
MNT=/var/mnt/kamerplanter-data
VOLUME=/var/lib/containers/storage/volumes/arangodb_data/_data
# Where each test disk is attached: its serial and file.
declare -A SERIAL=([data]=kpdata [move]=kpmove [luks]=kpluks [backup]=kpbackup [small]=kpsmall
    [next]=kpnext [fall]=kpfall [lnext]=kplnext [older]=kpolder [rdata]=kprdata [xnew]=kpxnew)

by_id() { echo "/dev/disk/by-id/virtio-${SERIAL[$1]}"; }
disk_file() { echo "$PWD/$WORK/$1.qcow2"; }
blank_disk() { rm -f "$(disk_file "$1")"; qemu-img create -q -f qcow2 "$(disk_file "$1")" "${2:-4G}"; }
overlay_of() { qemu-img create -q -f qcow2 -F raw -b "$1" "$2" 20G; }
with_disk() { VM_DISKS+=("${SERIAL[$1]} $(disk_file "$1")"); }
named() { VM_CREDENTIALS+=("kamerplanter.data-disk $(by_id "$1")"); }
reset_extras() { VM_DISKS=() VM_CREDENTIALS=(); }

# attach ROLE / detach ROLE: plugs the disk into the running VM, or out of it.
attach() {
    monitor "drive_add 0 if=none,id=h$1,file=$(disk_file "$1"),format=qcow2" \
        "device_add virtio-blk-pci,drive=h$1,id=hdev$1,serial=${SERIAL[$1]}"
}

# fail NAME TEXT: records the failure with what explains it: the diagnosis of
# run.sh, and the journal of the disk service and the update units with the
# records of the disks (NAME-disks.diagnose.txt, a name the artifact of
# vm-tests.yml takes), which say why a move or a switch stopped where it did.
fail() {
    diagnose "$1"
    {
        echo "== disk service and update units, this boot"
        guest "journalctl -b --no-pager -o short-precise -u kamerplanter-data-disk.service \
            -u kamerplanter-update-guard.service -u kamerplanter-update-health.service | tail -n 300"
        echo "== records"
        guest 'cd /var/lib/kamerplanter/disks 2>/dev/null && for f in switch.env move.env recover.env data.env naming.env former-disks move-targets; do
            if [ -e "$f" ]; then echo "-- $f"; cat -- "$f"; fi; done; echo "-- log.jsonl"; tail -n 40 log.jsonl 2>/dev/null; true'
    } >"$OUT/$1-disks.diagnose.txt" 2>&1
    record "$1" FAIL - "$2"
}

# boot_up NAME TIMEOUT: prints the seconds until web UI and API answer.
boot_up() {
    local secs
    secs=$(wait_up "$2") || { fail "$1" "web UI and API did not answer within $2s"; return 1; }
    echo "$secs"
}

# reboot_guest: reboots and waits for the new boot to be up; prints seconds.
# Fails without rebooting when the boot id cannot be read (every later id
# would differ from an empty one), and when no new boot answers (#110).
reboot_guest() {
    local id start=$SECONDS new=''
    id=$(guest cat /proc/sys/kernel/random/boot_id) && [ -n "$id" ] || return 1
    guest systemctl reboot >/dev/null 2>&1
    while ((SECONDS - start < REBOOT_TIMEOUT)); do
        new=$(guest cat /proc/sys/kernel/random/boot_id 2>/dev/null) && [ -n "$new" ] && [ "$new" != "$id" ] && break
        vm_alive || return 2
        sleep 5
    done
    [ -n "$new" ] && [ "$new" != "$id" ] || return 1
    wait_up "$REBOOT_TIMEOUT" >/dev/null || return 1
    echo $((SECONDS - start))
}

# Units that must not run while the data disk is not in place.
stopped_services() {
    guest '! systemctl is-active -q kamerplanter-config.service && ! systemctl is-active -q kamerplanter-arangodb.service &&
        ! systemctl is-active -q kamerplanter-backend.service'
}

# avc_records: the SELinux denials of this boot as the journal has them, with
# the name of the file, the source context and the process. Fails when the
# journal could not be read over SSH, so that no denials read is not taken
# for none (#110).
avc_records() {
    guest 'journalctl -b -k -g "avc:  denied" --no-pager -o cat 2>/dev/null; journalctl -b _TRANSPORT=audit -g "avc:  denied" --no-pager -o cat 2>/dev/null; true'
}

# avc_signatures [FILE]: the SELinux denials of this boot (or those recorded
# in FILE), one signature per line: command, permission, class and target
# type, without the probe bootc runs on every `bootc status` (an invalid label
# it expects to be refused).
# One line per permission: the kernel reports the same access as { read } and
# { open } in one boot and as { read open } in another, and compared as a whole
# the second would be a new denial next to a baseline that has both.
avc_signatures() {
    if [ -n "${1-}" ]; then cat "$1"; else avc_records; fi |
        sed -n 's/.*denied  { \([^}]*\) }.*comm="\([^"]*\)".*tcontext=[^:]*:[^:]*:\([^:]*\):.*tclass=\([a-z_0-9]*\).*/\2\t\1\t\4 \3/p' |
        awk -F'\t' '{ n = split($2, perms, " "); for (i = 1; i <= n; i++) print $1, perms[i], $3 }' | sort -u
}

# new_avcs NAME: the denials of this boot that the boot without a data disk
# did not have; written to NAME.avc.txt, and every denial record of this boot
# to NAME.avc-records.txt, so that a failure names the file and the process
# (#94). Both go into the run's artifacts.
# Without the baseline every check would pass unseen: a run that leaves out
# the step none (CI splits the steps into jobs) reports that as a denial.
new_avcs() {
    if ! avc_records >"$OUT/$1.avc-records.txt"; then
        echo "the SELinux denials of this boot could not be read over SSH" | tee "$OUT/$1.avc.txt"
        return
    fi
    if [ ! -f "$WORK/avc-baseline.txt" ]; then
        echo "no baseline of SELinux denials: run the step none before" | tee "$OUT/$1.avc.txt"
        return
    fi
    avc_signatures "$OUT/$1.avc-records.txt" | comm -23 - "$WORK/avc-baseline.txt" >"$OUT/$1.avc.txt"
    cat "$OUT/$1.avc.txt"
}

# placed_checks NAME [moved]: the checks of a data disk in place (P4): every
# location bound from the disk, SELinux labels as the policy wants them, no
# denial beyond the baseline, ArangoDB running on the disk's volume, the
# modes of the secrets; and, unless the data was just moved there at runtime,
# the disk service done before every reader and no secret on the system disk.
placed_checks() {
    local name=$1 out
    out=$(guest "MOVED=${2-} bash -s" <<'EOS' 2>&1
set -u
problems=()
mnt=/var/mnt/kamerplanter-data
src=$(findmnt -rnvo SOURCE -M "$mnt")
[ -n "$src" ] || problems+=("$mnt not mounted")
for path in /etc/kamerplanter /var/lib/kamerplanter/pinned \
    /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data; do
    [ "$(findmnt -rnvo SOURCE -M "$path")" = "$src" ] || problems+=("$path not bound from $src")
done
findmnt -rno OPTIONS -M "$mnt" | grep -q 'nosuid,nodev,noexec' || problems+=("$mnt lacks nosuid,nodev,noexec")
relabel=$(restorecon -nRv /etc/kamerplanter /var/lib/kamerplanter/pinned \
    /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data 2>&1 |
    grep -v 'not reset as customized by admin')
[ -z "$relabel" ] || problems+=("labels differ from the policy: ${relabel//$'\n'/; }")
[ "$(stat -c %C /var/lib/containers/storage/volumes/arangodb_data/_data | cut -d: -f3)" = container_file_t ] ||
    problems+=("arangodb _data is not container_file_t")
# Ordering: the disk service is done before any reader starts.
done_at=$(systemctl show -P ActiveEnterTimestampMonotonic kamerplanter-data-disk.service)
for unit in kamerplanter-update-guard.service kamerplanter-config.service arangodb-volume.service \
    valkey-volume.service kamerplanter-arangodb.service; do
    [ -z "$MOVED" ] || break
    started=$(systemctl show -P InactiveExitTimestampMonotonic "$unit")
    [ "$started" -ge "$done_at" ] || problems+=("$unit started before the data disk was in place")
done
[ "$(podman --storage-opt=additionalimagestore=/usr/lib/bootc/storage inspect --format '{{.State.Health.Status}}' arangodb)" = healthy ] ||
    problems+=("arangodb not healthy")
[ -n "$(ls -A "$mnt/volumes/arangodb_data/_data" 2>/dev/null)" ] || problems+=("no ArangoDB files on the disk")
[ -s "$mnt/etc/secrets.env" ] || problems+=("no secrets.env on the disk")
# The system disk holds no secret: neither under the bind nor in a
# deployment. After a move it does until the cleanup (d4-cleanup).
if [ -z "$MOVED" ]; then
    leftover=$(unshare -m sh -c 'umount /etc/kamerplanter && ls -A /etc/kamerplanter' 2>&1)
    case $leftover in *secrets.env*) problems+=("secrets.env on the system disk under the bind") ;; esac
    for d in /sysroot/ostree/deploy/*/deploy/*/etc/kamerplanter; do
        [ ! -e "$d/secrets.env" ] || problems+=("secrets.env in $d")
    done
fi
[ "$(stat -c %a "$mnt/etc")" = 700 ] && [ "$(stat -c %a "$mnt/etc/secrets.env")" = 600 ] ||
    problems+=("modes of etc/secrets.env are not 0700/0600")
printf '%s\n' "${problems[@]}"
EOS
    )
    local avcs
    avcs=$(new_avcs "$name")
    [ -z "$avcs" ] || out+=$'\n'"new SELinux denials: ${avcs//$'\n'/; }"
    out=$(sed '/^$/d' <<<"$out")
    if [ -n "$out" ]; then
        fail "$name" "${out//$'\n'/; }"
        return 1
    fi
}

# shutdown_problems: stuck or failed unmounts and closes in the journal of the
# previous boot, and the disk service stopped before a database.
shutdown_problems() {
    guest bash -s <<'EOS'
journalctl -b -1 --no-pager -o cat | grep -E 'could not be unmounted|could not be closed|still mounted|Failed unmounting|Unmounting timed out|kamerplanter-(data|backup)-disk.service: (Failed|State .stop-sigterm. timed out)' | sort -u
last() { journalctl -b -1 --no-pager -o short-monotonic | grep -F "$1" | tail -n1 | sed 's/^\[ *\([0-9.]*\)\].*/\1/'; }
disk=$(last 'Stopped kamerplanter-data-disk.service')
for unit in kamerplanter-arangodb.service kamerplanter-valkey.service; do
    stopped=$(last "Stopped $unit")
    [ -z "$disk" ] || [ -z "$stopped" ] || awk -v d="$disk" -v s="$stopped" 'BEGIN { exit !(d < s) }' &&
        echo "kamerplanter-data-disk.service stopped before $unit"
done
EOS
}

# --- API: a login and a Fernet-encrypted setting ---------------------------

login() {
    curl -s --max-time 10 -X POST "$API/auth/login" -H 'content-type: application/json' \
        -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\"}" | jq -r '.access_token // empty'
}
# authorized TOKEN: the API takes the token.
authorized() { [ "$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H "Authorization: Bearer $1" "$API/users/me")" = 200 ]; }
# The global OpenWeatherMap key, which the backend stores Fernet-encrypted
# with FERNET_KEY, as the backend decrypts it, and whether it is stored as a
# Fernet token at all.
stored_secret() {
    guest "podman exec backend python -W ignore -c 'from app.common.dependencies import get_weather_settings_service as g
s = g()
print(\"token\" if (s._stored().openweathermap_global_api_key_encrypted or \"\").startswith(\"gAAAAA\") else \"plain\")
print(s.get_effective_weather_settings().openweathermap_global_api_key)' 2>/dev/null"
}

secrets_sum() { guest "sha256sum <$MNT/etc/secrets.env | cut -d' ' -f1"; }
marker() { guest "cat $MNT/release 2>/dev/null"; }

# Until the health service has raised the marker of the disk to the release.
wait_marker() {
    local start=$SECONDS
    while ((SECONDS - start < $1)); do
        [ "$(marker)" = "$2" ] && return 0
        sleep 10
    done
    return 1
}

# --- steps -----------------------------------------------------------------

# The release on its own disk, rebuilt only when the image under test changed.
step_build() {
    local id
    podman build --quiet -t "$RELEASE_IMAGE" --build-arg BASE="$BASE" --build-arg VARIANT=next \
        --build-arg VERSION="$RELEASE" tests/boot/variants >/dev/null ||
        { record d0 FAIL - "build of the release image failed"; return 1; }
    id=$(podman image inspect --format '{{.Id}}' "$RELEASE_IMAGE")
    if [ -f "$DISK" ] && [ "$(cat "$WORK/disk.image-id" 2>/dev/null)" = "$id" ]; then
        record d0 PASS - "release $RELEASE disk up to date"
        return 0
    fi
    local start=$SECONDS
    DISK_OUT=$DISK build/disk.sh "$RELEASE_IMAGE" >"$OUT/d0.disk.log" 2>&1 ||
        { record d0 FAIL - "disk build failed, see d0.disk.log"; return 1; }
    echo "$id" >"$WORK/disk.image-id"
    record d0 PASS "$((SECONDS - start))s" "release $RELEASE built on the image under test, disk written"
}

# R18 (1): no data disk. Also the denials every boot has, for comparison.
step_none() {
    reset_extras
    overlay_of "$DISK" "$WORK/d1.qcow2"
    start_vm d1 bios virtio-scsi virtio off "$WORK/d1.qcow2" || { record d1 FAIL - "qemu did not start"; return 1; }
    local secs
    secs=$(boot_up d1 "$FIRST_BOOT_TIMEOUT") || return 1
    if ! avc_records >"$OUT/d1.avc-records.txt"; then
        fail d1 "the SELinux denials of the boot without a data disk could not be read over SSH; no baseline"
        return 1
    fi
    avc_signatures "$OUT/d1.avc-records.txt" >"$WORK/avc-baseline.txt"
    cp "$WORK/avc-baseline.txt" "$OUT/d1.avc-baseline.txt"
    local status
    status=$(guest /usr/libexec/kamerplanter/disks status)
    if ! grep -qx 'data disk: not set up' <<<"$status" ||
        guest "findmnt -rn $MNT >/dev/null || findmnt -rn /etc/kamerplanter >/dev/null"; then
        fail d1 "a data disk is in place without being named: ${status//$'\n'/; }"
        return 1
    fi
    record d1 PASS "${secs}s" "no data disk: first boot from the system disk, nothing mounted or bound ($(wc -l <"$WORK/avc-baseline.txt") baseline denial signatures)"
    # A denial for the console messages on this boot would go into the
    # baseline, and the later steps' new_avcs would no longer see it (#110):
    # it is checked here on its own, as on every boot with a console message.
    check_console d1-console 50-kamerplanter.issue
    # P8: the guard reads another deployment's features file; on composefs
    # the deployment trees under /sysroot are plain directories.
    local features
    features=$(guest 'root=$(bootc status --format=json | jq -r ".status.booted.ostree | \"/sysroot/ostree/deploy/\(.stateroot)/deploy/\(.checksum).\(.deploySerial)\"")
        grep -x backup-locations "$root/usr/lib/kamerplanter/features" && findmnt -rno FSTYPE /')
    if grep -qx backup-locations <<<"$features"; then
        record d1-features PASS - "the booted deployment's /usr/lib/kamerplanter/features is readable under /sysroot (root fs ${features##*$'\n'})"
    else
        record d1-features FAIL - "features not readable from the deployment tree: ${features//$'\n'/; }"
    fi
}

# disk_move_id ROLE: the move-id at the top of the disk of ROLE, mounted
# read-only for the look while it is not in use, as "APPLIANCE MOVE MODE",
# or "none".
disk_move_id() {
    guest "d=\$(mktemp -d) && mount -o ro $(by_id "$1") \$d && {
        if [ -f \$d/move-id ]; then
            echo \$(sed -n s/^APPLIANCE_ID=//p \$d/move-id) \$(sed -n s/^MOVE_ID=//p \$d/move-id) \$(stat -c %a \$d/move-id)
        else echo none; fi
        umount \$d; rmdir \$d; }"
}
# ids: this appliance's ID, the move ID and the state of the move record, and
# the lines of move-targets (comma-separated), separated by |; read with
# IFS='|' read -r APP MOVE STATE TARGETS.
ids() {
    guest '. /usr/lib/kamerplanter/env.sh; r=/var/lib/kamerplanter/disks
        echo "$(cat $r/appliance-id 2>/dev/null)|$(data_disk_move_field MOVE_ID)|$(data_disk_move_field STATE)|$(paste -sd, $r/move-targets 2>/dev/null)"'
}
# restart_disk: the disk unit restarted, as an operator does after a naming;
# prints its state afterwards, once systemd has no job left (settled): a
# restart issued while the services still start would merge into their start
# jobs, and a move needs them stopped.
restart_disk() {
    local waited=0
    guest 'systemctl restart kamerplanter-data-disk.service >/dev/null 2>&1; systemctl is-active kamerplanter-data-disk.service'
    until settled || ((waited >= REBOOT_TIMEOUT)); do
        sleep 5
        waited=$((waited + 5))
    done
}

# R8 (#21 finding 2): a move onto a disk too small for the data fails and
# leaves its move-id; named again, the disk is emptied without the force; with
# another appliance's move-id it is refused, and taken with the force; a stale
# line of move-targets goes at the first start. Every move here is abandoned,
# so the appliance runs on from its system disk for d4.
step_first_reuse() {
    vm_alive || { record d17 SKIP - "needs the running VM of d1"; return 1; }
    local start=$SECONDS small stale=01234567-89ab-4def-8123-456789abcdef id1 id2 id3 problems=() unit
    local app mid st targets dapp dmid dmode
    small=$(by_id small)
    # 16 MiB: less than the 32 MiB margin alone, so every move onto it fails
    # for lack of room, after the disk received its move-id.
    blank_disk small 16M
    attach small || { record d17 FAIL - "the disk could not be attached"; return 1; }
    guest "udevadm settle; test -e $small" || { fail d17 "$small did not appear"; return 1; }
    # A line an older release left in move-targets for a move that is over.
    # Without a disk set up yet, the records directory may not exist: create
    # it as the disk unit does (0700).
    guest "install -d -m 0700 /var/lib/kamerplanter/disks && echo $stale >>/var/lib/kamerplanter/disks/move-targets" ||
        { fail d17 "the stale line could not be planted in move-targets"; return 1; }

    # 1. Too small: formatted, its top emptied, the move-id written, abandoned.
    guest "/usr/libexec/kamerplanter/disks name data $small" >"$OUT/d17.txt" 2>&1
    unit=$(restart_disk)
    IFS='|' read -r app mid st targets <<<"$(ids)"
    read -r dapp dmid dmode <<<"$(disk_move_id small)"
    id1=$mid
    [ "$unit" = active ] || problems+=("too small: the disk unit is $unit, not active (the services start from the system disk)")
    [ "$st" = failed ] || problems+=("too small: the move is $st, not failed")
    guest '. /usr/lib/kamerplanter/env.sh; data_disk_move_field REASON' | grep -q 'bytes free' ||
        problems+=("too small: the move failed for another reason than room")
    [ -n "$app" ] && [ -n "$mid" ] && [ "$dapp $dmid $dmode" = "$app $mid 600" ] ||
        problems+=("too small: the move-id on the disk ($dapp $dmid $dmode) is not this appliance's and this move's ($app $mid, mode 600)")
    [ -z "$targets" ] || problems+=("too small: move-targets still lists $targets")
    guest 'grep -F "\"move-targets-pruned\"" /var/lib/kamerplanter/disks/log.jsonl' | grep -q "$stale" ||
        problems+=("the stale line of move-targets was not logged as pruned")

    # 2. Named anew (the naming withdrawn for a start, then set again): the
    # disk of this appliance's failed move is emptied without a force.
    guest "/usr/libexec/kamerplanter/disks name data none" >>"$OUT/d17.txt" 2>&1
    restart_disk >/dev/null
    guest "d=\$(mktemp -d) && mount $small \$d && touch \$d/LEFT_BEFORE && umount \$d && rmdir \$d"
    guest "/usr/libexec/kamerplanter/disks name data $small" >>"$OUT/d17.txt" 2>&1
    unit=$(restart_disk)
    IFS='|' read -r app mid st targets <<<"$(ids)"
    read -r dapp dmid dmode <<<"$(disk_move_id small)"
    id2=$mid
    [ "$unit" = active ] || problems+=("named anew: the disk unit is $unit, not active")
    [ "$st" = failed ] && [ -n "$id2" ] && [ "$id2" != "$id1" ] ||
        problems+=("named anew: no new move began (state $st, move ID $id1 then $id2)")
    [ "$dapp $dmid" = "$app $id2" ] || problems+=("named anew: the disk carries $dapp $dmid, not $app $id2")
    guest "d=\$(mktemp -d) && mount -o ro $small \$d && ! test -e \$d/LEFT_BEFORE; rc=\$?; umount \$d; rmdir \$d; exit \$rc" ||
        problems+=("named anew: what lay on the disk was not emptied")

    # 3. Another appliance's move-id: refused, nothing written; with the
    # force (once per device) emptied all the same.
    guest "/usr/libexec/kamerplanter/disks name data none" >>"$OUT/d17.txt" 2>&1
    restart_disk >/dev/null
    guest "d=\$(mktemp -d) && mount $small \$d &&
        sed -i \"s/^APPLIANCE_ID=.*/APPLIANCE_ID=\$(cat /proc/sys/kernel/random/uuid)/\" \$d/move-id && umount \$d && rmdir \$d"
    local foreign
    foreign=$(disk_move_id small)
    guest "/usr/libexec/kamerplanter/disks name data $small" >>"$OUT/d17.txt" 2>&1
    unit=$(restart_disk)
    IFS='|' read -r app mid st targets <<<"$(ids)"
    [ "$unit" != active ] || problems+=("foreign: the disk of another appliance was taken without the force")
    guest 'journalctl -b -u kamerplanter-data-disk.service --no-pager -o cat' | grep -q 'another appliance moved onto it' ||
        problems+=("foreign: the refusal does not name another appliance")
    [ "$mid" = "$id2" ] && [ "$(disk_move_id small)" = "$foreign" ] ||
        problems+=("foreign: something was written although the disk was refused (move ID $mid, disk $(disk_move_id small))")
    guest "/usr/libexec/kamerplanter/disks name data $small force" >>"$OUT/d17.txt" 2>&1
    unit=$(restart_disk)
    IFS='|' read -r app mid st targets <<<"$(ids)"
    read -r dapp dmid dmode <<<"$(disk_move_id small)"
    id3=$mid
    [ "$unit" = active ] || problems+=("forced: the disk unit is $unit, not active")
    [ "$st" = failed ] && [ -n "$id3" ] && [ "$id3" != "$id2" ] && [ "$dapp $dmid" = "$app $id3" ] ||
        problems+=("forced: the disk was not emptied for a new move (state $st, move ID $id3, disk $dapp $dmid)")
    guest 'grep -F "\"forced\"" /var/lib/kamerplanter/disks/log.jsonl && test -s /var/lib/kamerplanter/disks/forced' >/dev/null ||
        problems+=("forced: the force was not recorded as used")
    [ -z "$targets" ] || problems+=("forced: move-targets still lists $targets")

    # Back to the system disk alone for d4: no naming, the small disk blank.
    guest "/usr/libexec/kamerplanter/disks name data none" >>"$OUT/d17.txt" 2>&1
    restart_disk >/dev/null
    guest "wipefs --all --quiet $small; udevadm settle; systemctl start kamerplanter.target" >/dev/null 2>&1
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d17.status.txt" 2>&1
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services are not up from the system disk afterwards")
    if [ ${#problems[@]} -gt 0 ]; then
        fail d17 "$(printf '%s; ' "${problems[@]}")"
        return 1
    fi
    record d17 PASS "$((SECONDS - start))s" "a move onto a disk too small failed with this appliance's move-id on it (0600); named anew it was emptied without the force; with another appliance's move-id refused, then emptied once with the force (recorded); a stale move-targets line pruned and logged (R8)"
}

# R18 (4): the running appliance of d1 is moved onto a newly named disk
# (E11), checked from it, and the system disk's copy deleted.
step_move() {
    vm_alive || { record d4 SKIP - "needs the running VM of d1"; return 1; }
    # An extended attribute and a hard link the copy has to keep: the move
    # compares them (#79), and they are looked for on the disk below.
    guest "touch $VOLUME/WRITTEN_BEFORE_MOVE &&
        setfattr -n user.kamerplanter.move -v d4 $VOLUME/WRITTEN_BEFORE_MOVE &&
        ln -f $VOLUME/WRITTEN_BEFORE_MOVE $VOLUME/LINKED_BEFORE_MOVE"
    local before
    before=$(guest 'sha256sum </etc/kamerplanter/secrets.env | cut -d" " -f1')
    blank_disk move
    attach move || { record d4 FAIL - "the disk could not be attached"; return 1; }
    guest "udevadm settle; test -e $(by_id move)" || { fail d4 "$(by_id move) did not appear"; return 1; }
    local start=$SECONDS secs
    # Named in the user file, then moved without a reboot (docs: P10).
    guest "echo DATA_DISK=$(by_id move) >>/etc/kamerplanter/kamerplanter.env &&
        echo UPDATE_BACKUP_KEEP_DAYS=1 >>/etc/kamerplanter/kamerplanter.env &&
        systemctl restart kamerplanter-data-disk.service" >"$OUT/d4.restart.txt" 2>&1
    guest 'systemctl start kamerplanter.target' >/dev/null 2>&1
    secs=$(boot_up d4 "$REBOOT_TIMEOUT") || return 1
    local state waited=0
    until state=$(guest '. /usr/lib/kamerplanter/env.sh; data_disk_move_field STATE') && [ "$state" = verified ] ||
        ((waited >= 1500)); do
        sleep 10; waited=$((waited + 10))
    done
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d4.status.txt" 2>&1
    if [ "$state" != verified ]; then
        fail d4 "the move did not reach verified (state $state)"
        return 1
    fi
    if ! guest "test -e $MNT/volumes/arangodb_data/_data/WRITTEN_BEFORE_MOVE" ||
        [ "$(secrets_sum)" != "$before" ]; then
        fail d4 "the data on the disk is not the data of the system disk"
        return 1
    fi
    local moved=$MNT/volumes/arangodb_data/_data
    if [ "$(guest "getfattr --only-values -n user.kamerplanter.move $moved/WRITTEN_BEFORE_MOVE")" != d4 ] ||
        ! guest "test $moved/WRITTEN_BEFORE_MOVE -ef $moved/LINKED_BEFORE_MOVE"; then
        fail d4 "the copy on the disk lost the extended attribute or the hard link of the system disk's volume (#79)"
        return 1
    fi
    # R8: the disk carries this appliance's ID and the move's, at its top only;
    # move-targets is empty once the move is verified.
    local app mid st targets disk_id
    IFS='|' read -r app mid st targets <<<"$(ids)"
    disk_id=$(guest "echo \$(sed -n s/^APPLIANCE_ID=//p $MNT/move-id) \$(sed -n s/^MOVE_ID=//p $MNT/move-id) \$(stat -c '%a %U' $MNT/move-id)")
    if [ -z "$app" ] || [ -z "$mid" ] || [ "$disk_id" != "$app $mid 600 root" ] || [ -n "$targets" ] ||
        guest 'test -e /etc/kamerplanter/move-id'; then
        fail d4 "move-id on the disk [$disk_id], expected [$app $mid 600 root]; move-targets [$targets], expected empty; or move-id copied into /etc/kamerplanter"
        return 1
    fi
    placed_checks d4 moved || return 1
    record d4 PASS "$((SECONDS - start))s" "running appliance moved onto newly named $(by_id move) by a restart of the disk unit, healthy from it (verified), same secrets and volume data, extended attributes and hard links compared and kept, binds and labels in place (E11); move-id of this appliance and move at the top only, move-targets empty (R8)"
    # The copy on the system disk goes UPDATE_BACKUP_KEEP_DAYS after the
    # check, at the daily run of the fetch unit (cleanup); the check is moved
    # four days back instead of waiting (the 1 set above counts as the
    # minimum of 3 days, keep_days in env.sh).
    guest "sed -i 's/^VERIFIED=.*/VERIFIED=$(date -u -d '-4 days' +%FT%TZ)/' /var/lib/kamerplanter/disks/move.env &&
        systemctl start kamerplanter-update-fetch.service" >"$OUT/d4.cleanup.txt" 2>&1
    local left problems
    state=$(guest '. /usr/lib/kamerplanter/env.sh; data_disk_move_field STATE')
    left=$(guest 'ls -A /sysroot/ostree/deploy/*/deploy/*/etc/kamerplanter/; unshare -m sh -c "umount /etc/kamerplanter && ls -A /etc/kamerplanter"' 2>&1)
    problems=$(new_avcs d4-cleanup)
    if [ "$state" = cleaned ] && [ -z "$(sed '/^\//d;/^$/d' <<<"$left")" ] && [ -z "$problems" ] &&
        guest 'findmnt -rno OPTIONS -M /sysroot | grep -q "^ro,"'; then
        record d4-cleanup PASS - "system disk's copy deleted by kamerplanter-update-fetch.service (unshare, /sysroot rw only in its namespace, ro outside), no new SELinux denial"
    else
        fail d4-cleanup "state=$state left=[${left//$'\n'/ }] denials=[${problems//$'\n'/; }]"
    fi
    wait_up "$REBOOT_TIMEOUT" >/dev/null || fail d4-cleanup "services not up after the cleanup"
    stop_vm
}

# R18 (2): a fresh appliance with a blank, named data disk.
step_data() {
    reset_extras
    blank_disk data
    with_disk data
    named data
    overlay_of "$DISK" "$WORK/d2.qcow2"
    start_vm d2 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d2 FAIL - "qemu did not start"; return 1; }
    local secs
    secs=$(boot_up d2 "$FIRST_BOOT_TIMEOUT") || return 1
    if ! guest "journalctl -b -u kamerplanter-data-disk.service -o cat | grep -F 'formatted: $(by_id data)'" >/dev/null; then
        fail d2 "the disk named by the SMBIOS credential was not formatted"
        return 1
    fi
    placed_checks d2 || return 1
    wait_marker 1500 "$RELEASE" || { fail d2 "the release marker was not raised to $RELEASE (it holds '$(marker)')"; return 1; }
    record d2 PASS "${secs}s" "blank disk named by SMBIOS credential formatted, binds and labels in place, no new denial, disk service before every reader, ArangoDB on it, no secret on the system disk, marker $RELEASE after the health check"
    # Data to keep: an encrypted setting, an account, a file in the volume,
    # and a maintenance window only the disk's user file sets.
    date +%s%N | sha256sum | cut -c1-24 >"$WORK/sentinel"
    curl -sf -o /dev/null --max-time 10 -X PUT "$API/admin/weather-providers" -H 'content-type: application/json' \
        -d "{\"openweathermap_global_api_key\":\"$(cat "$WORK/sentinel")\"}" || { fail d2-data "the encrypted setting could not be stored"; return 1; }
    guest "touch $VOLUME/WRITTEN_ON_D2
        echo UPDATE_WINDOW=04:44 >>/etc/kamerplanter/kamerplanter.env
        echo KAMERPLANTER_MODE=full >>/etc/kamerplanter/kamerplanter.env
        systemctl restart kamerplanter.target"
    sleep 10
    wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail d2-data "services did not come back in full mode"; return 1; }
    curl -sf -o /dev/null --max-time 10 -X POST "$API/auth/register" -H 'content-type: application/json' \
        -d "{\"email\":\"$EMAIL\",\"password\":\"$PASSWORD\",\"display_name\":\"Data disk\"}" ||
        { fail d2-data "registration failed"; return 1; }
    local token
    token=$(login)
    if [ -z "$token" ] || ! authorized "$token"; then fail d2-data "login failed"; return 1; fi
    echo "$token" >"$WORK/token"
    secrets_sum >"$WORK/secrets.sum"
    [ "$(stored_secret)" = "token"$'\n'"$(cat "$WORK/sentinel")" ] || { fail d2-data "the setting is not stored as a Fernet token"; return 1; }
    record d2-data PASS - "encrypted setting stored as Fernet token, account registered and logged in (full mode set in the disk's user file)"
    # Reboot: the disk service and its binds stop after the databases, the
    # window comes from the disk.
    if ! secs=$(reboot_guest); then fail d2-reboot "no answer after the reboot"; return 1; fi
    local problems window
    problems=$(shutdown_problems)
    window=$(guest systemctl show kamerplanter-update-apply.timer -p TimersCalendar --value)
    if [ -n "$problems" ]; then
        fail d2-reboot "shutdown: ${problems//$'\n'/; }"
    elif [[ $window != *04:44:00* ]]; then
        fail d2-reboot "TimersCalendar is '$window', not the disk's 04:44"
    else
        record d2-reboot PASS "${secs}s" "reboot: no stuck unmount, disk service stopped after the databases; TimersCalendar after boot $window from the disk's user file"
    fi
    guest "journalctl -b -1 --no-pager -o short-monotonic | grep -E 'kamerplanter|Unmount|unmount' | tail -n 80" >"$OUT/d2.shutdown.txt" 2>&1
    stop_vm
}

# R18 (3): a fresh appliance of the same release on the same disk (E8, E10).
step_replace() {
    [ -f "$(disk_file data)" ] && [ -f "$WORK/token" ] || { record d3 SKIP - "needs the disk of d2"; return 1; }
    reset_extras
    with_disk data
    named data
    rm -f "$WORK/d3.qcow2"
    overlay_of "$DISK" "$WORK/d3.qcow2"
    start_vm d3 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record d3 FAIL - "qemu did not start"; return 1; }
    local secs token problems=()
    secs=$(boot_up d3 "$FIRST_BOOT_TIMEOUT") || return 1
    guest "journalctl -b -u kamerplanter-data-disk.service -o cat | grep -F adopted" >/dev/null ||
        problems+=("the disk was not adopted")
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] || problems+=("secrets.env differs")
    authorized "$(cat "$WORK/token")" || problems+=("the token issued before is refused")
    token=$(login)
    { [ -n "$token" ] && authorized "$token"; } || problems+=("login with the account failed")
    [ "$(stored_secret)" = "token"$'\n'"$(cat "$WORK/sentinel")" ] || problems+=("the encrypted setting cannot be read")
    guest "test -e $VOLUME/WRITTEN_ON_D2" || problems+=("the volume lost its file")
    [ "$(marker)" = "$RELEASE" ] || problems+=("marker '$(marker)', not $RELEASE")
    if [ ${#problems[@]} -gt 0 ]; then
        fail d3 "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    placed_checks d3 || return 1
    record d3 PASS "${secs}s" "fresh appliance of $RELEASE adopted the disk: same secrets, old token and new login accepted, Fernet setting decrypted, volume data and marker kept, no secret on the system disk"
    stop_vm
}

# R18 (5): the appliance of d3 without its disk (E12), then with it again.
step_missing() {
    [ -f "$WORK/d3.qcow2" ] || { record d5 SKIP - "needs the appliance of d3"; return 1; }
    reset_extras
    start_vm d5 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record d5 FAIL - "qemu did not start"; return 1; }
    # The disk service waits for the disk, then fails. settled alone does not
    # tell: before sshd answers, list-jobs reads as empty.
    local start=$SECONDS state
    until state=$(guest systemctl show -P ActiveState kamerplanter-data-disk.service 2>/dev/null) &&
        { [ "$state" = failed ] || [ "$state" = active ]; } && settled ||
        ((SECONDS - start > REBOOT_TIMEOUT)); do sleep 5; done
    local problems=() issue
    [ "$state" = failed ] || problems+=("the disk service did not fail")
    stopped_services || problems+=("services run without the disk")
    issue=$(guest 'cat /run/issue.d/40-kamerplanter-data-disk.issue')
    grep -q kp-data <<<"$issue" || problems+=("the console message does not name kp-data")
    guest 'test ! -e /etc/kamerplanter/secrets.env && test ! -e /run/kamerplanter/app.env' || problems+=("secrets were generated on the system disk")
    echo "$issue" >"$OUT/d5.issue.txt"
    if [ ${#problems[@]} -gt 0 ]; then
        fail d5 "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    record d5 PASS "$((SECONDS - start))s" "without the disk: disk service failed after its wait, services stopped, console names kp-data (${issue%%$'\n'*}), no secret on the system disk"
    # Written by the disk service when its wait for the disk ends (30 s), in
    # practice after systemd-tmpfiles-setup.service: the message takes the label of
    # /run/issue.d, not the one the Z line of kamerplanter-issue.conf
    # restores (d5-console.console.txt has both times).
    check_console d5-console 40-kamerplanter-data-disk.issue
    attach data || { fail d5-back "the disk could not be attached"; return 1; }
    guest "udevadm settle; systemctl restart kamerplanter.target"
    local secs
    if secs=$(wait_up "$REBOOT_TIMEOUT") && [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ]; then
        record d5-back PASS "${secs}s" "disk plugged in, systemctl restart kamerplanter.target: services up on the disk's secrets"
    else
        fail d5-back "services did not start after the disk was back"
    fi
    stop_vm
}

# R18 (6): an older system (the development build) on the disk the release
# marked (E13): refused, then started by the override.
step_downgrade() {
    [ -f "$(disk_file data)" ] && [ "$(cat "$WORK/token" 2>/dev/null)" ] || { record d6 SKIP - "needs the disk of d2"; return 1; }
    reset_extras
    with_disk data
    named data
    overlay_of "$DEV_DISK" "$WORK/d6.qcow2"
    start_vm d6 bios virtio-scsi virtio off "$WORK/d6.qcow2" || { record d6 FAIL - "qemu did not start"; return 1; }
    local start=$SECONDS
    until [ "$(guest systemctl show -P ActiveState kamerplanter-update-guard.service 2>/dev/null)" = failed ] && settled ||
        ((SECONDS - start > FIRST_BOOT_TIMEOUT)); do sleep 5; done
    local problems=() issue running
    running=$(guest "bootc status --format=json | jq -r '.status.booted.image.version // \"unversioned\"'")
    guest systemctl is-failed -q kamerplanter-update-guard.service || problems+=("the guard did not fail")
    stopped_services || problems+=("services run on the newer release's disk")
    issue=$(guest 'cat /run/issue.d/45-kamerplanter-release.issue')
    { grep -qF "$RELEASE" <<<"$issue" && grep -qF "allow-downgrade" <<<"$issue"; } || problems+=("the console message lacks the release or the override")
    echo "$issue" >"$OUT/d6.issue.txt"
    if [ ${#problems[@]} -gt 0 ]; then
        fail d6 "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    record d6 PASS - "development build ($running) on the disk of $RELEASE: guard failed, services stopped, console: ${issue%%$'\n'*}"
    # Written by the update guard after local-fs.target and the disk services,
    # which can be before systemd-tmpfiles-setup.service (labelled by the Z line of
    # kamerplanter-issue.conf) or after it (by the directory), as the boot
    # falls; d6-console.console.txt has both times.
    check_console d6-console 45-kamerplanter-release.issue
    local secs
    guest "kamerplanter-update allow-downgrade $RELEASE $running </dev/null" >"$OUT/d6.allow.txt" 2>&1 ||
        { fail d6-allow "allow-downgrade refused: $(tail -n1 "$OUT/d6.allow.txt")"; return 1; }
    if ! secs=$(wait_up "$REBOOT_TIMEOUT"); then fail d6-allow "services did not start after the override"; return 1; fi
    if ! authorized "$(login)" || [ "$(marker)" != "$RELEASE" ]; then
        fail d6-allow "after the override: login or marker wrong (marker '$(marker)')"
        return 1
    fi
    if ! secs=$(reboot_guest); then fail d6-allow "no answer after a reboot with the override"; return 1; fi
    record d6-allow PASS "${secs}s" "kamerplanter-update allow-downgrade $RELEASE $running restarted kamerplanter.target, services up, login works, marker stays $RELEASE; holds across a reboot"
    stop_vm
}

# Extra: an encrypted data disk, its key from a binary SMBIOS credential (E14).
# The key exists only in this shell and the VM's command line.
step_luks() {
    reset_extras
    blank_disk luks
    with_disk luks
    named luks
    local key
    key=$(head -c 64 /dev/urandom | base64 -w0)
    VM_CREDENTIALS+=("binary:kamerplanter.data-disk-key $key")
    overlay_of "$DISK" "$WORK/d7.qcow2"
    start_vm d7 bios virtio-scsi virtio off "$WORK/d7.qcow2" || { record d7 FAIL - "qemu did not start"; return 1; }
    local secs problems=()
    secs=$(boot_up d7 "$FIRST_BOOT_TIMEOUT") || return 1
    guest 'grep -qx ENCRYPTION=luks2 /var/lib/kamerplanter/disks/data.env' || problems+=("record lacks ENCRYPTION=luks2")
    guest "[ \"\$(findmnt -rnvo SOURCE -M $MNT)\" = /dev/mapper/kamerplanter-data ]" || problems+=("not mounted from the mapper")
    guest '[ "$(stat -c %a /var/lib/kamerplanter/disks/keys)" = 700 ] && [ "$(stat -c %a /var/lib/kamerplanter/disks/keys/data.key)" = 600 ]' ||
        problems+=("stored key modes are not 0700/0600")
    # The key goes to the guest on stdin, never on a command line, which the
    # audit log would record.
    printf '%s\n' "$key" | guest "umask 077; cat >/run/p9-key; trap 'rm -f /run/p9-key' EXIT
        journalctl -b --no-pager -o cat | grep -qFf /run/p9-key || grep -rqFf /run/p9-key $MNT /var/log 2>/dev/null" &&
        problems+=("the key appears in the journal or on the disk")
    if [ ${#problems[@]} -gt 0 ]; then fail d7 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    placed_checks d7 || return 1
    local pbkdf unlock
    pbkdf=$(guest "cryptsetup luksDump $(by_id luks) | sed -n 's/^\s*PBKDF:\s*//p;s/^\s*Memory:\s*//p;s/^\s*Time cost:\s*//p' | head -n3 | paste -sd' '")
    unlock=$(guest "s=\$(date +%s%N); cryptsetup open --test-passphrase --key-file /var/lib/kamerplanter/disks/keys/data.key $(by_id luks) && echo \$(( (\$(date +%s%N) - s) / 1000000 ))ms")
    record d7 PASS "${secs}s" "blank disk with key credential: LUKS2 set up, mounted from the mapper, key stored 0600 in 0700, key not in journal or on the disk; PBKDF $pbkdf, unlock with the stored key $unlock (2 vCPU)"
    # Without the credential: opened with the stored key.
    stop_vm
    reset_extras
    with_disk luks
    named luks
    start_vm d7b bios virtio-scsi virtio off "$WORK/d7.qcow2" || { record d7-reboot FAIL - "qemu did not start"; return 1; }
    secs=$(boot_up d7-reboot "$REBOOT_TIMEOUT") || return 1
    local took
    took=$(guest 'a=$(systemctl show -P ExecMainStartTimestampMonotonic kamerplanter-data-disk.service); b=$(systemctl show -P ActiveEnterTimestampMonotonic kamerplanter-data-disk.service); echo $(( (b - a) / 1000 ))ms')
    record d7-reboot PASS "${secs}s" "boot without the key credential: opened with the stored key; the disk service took $took (unlock, check, mount, binds)"
    stop_vm
    reset_extras
    start_vm d7c bios virtio-scsi virtio off "$WORK/d7.qcow2" || return 1
    secs=0
    until guest true || ((secs > 300)); do sleep 5; secs=$((secs + 5)); done
    local closes
    closes=$(guest "journalctl -b -1 --no-pager -o cat | grep -E 'kp-data disk closed|is still mounted|could not be closed' | sort -u")
    if grep -q 'kp-data disk closed' <<<"$closes" && ! grep -qE 'still mounted|could not be closed' <<<"$closes"; then
        record d7-shutdown PASS - "shutdown of the encrypted disk: unbound, unmounted, mapper closed"
    else
        record d7-shutdown FAIL - "shutdown of the encrypted disk: ${closes//$'\n'/; }"
    fi
    stop_vm
}

# Extra: a backup disk named next to the data disk of d3, set up at runtime.
step_backup() {
    [ -f "$WORK/d3.qcow2" ] || { record d8 SKIP - "needs the appliance of d3"; return 1; }
    reset_extras
    with_disk data
    blank_disk backup 6G
    with_disk backup
    VM_CREDENTIALS+=("kamerplanter.backup-disk $(by_id backup)")
    start_vm d8 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record d8 FAIL - "qemu did not start"; return 1; }
    local secs status
    secs=$(boot_up d8 "$REBOOT_TIMEOUT") || return 1
    status=$(guest /usr/libexec/kamerplanter/disks status)
    echo "$status" >"$OUT/d8.status.txt"
    if grep -q '^backup disk: kp-backup, UUID .*, mounted at /var/mnt/kamerplanter-backup' <<<"$status" &&
        guest 'findmnt -rno OPTIONS -M /var/mnt/kamerplanter-backup | grep -q nosuid,nodev,noexec'; then
        record d8 PASS "${secs}s" "blank backup disk named by credential formatted and mounted next to the data disk"
    else
        fail d8 "backup disk not set up: ${status//$'\n'/; }"
    fi
    stop_vm
}

# Extra: retiring the backup disk of d8 while the appliance runs (#59).
# Refused while the credential still names it; without the credential, done
# with the services up; after a reboot with the disk still attached, it is not
# set up again, and the update tool's guard and status run without it.
step_retire() {
    [ -f "$WORK/d3.qcow2" ] && [ -f "$(disk_file backup)" ] || { record d9 SKIP - "needs the backup disk of d8"; return 1; }
    reset_extras
    with_disk data
    with_disk backup
    VM_CREDENTIALS+=("kamerplanter.backup-disk $(by_id backup)")
    start_vm d9-named bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record d9 FAIL - "qemu did not start"; return 1; }
    local secs out status problems=() rec=/var/lib/kamerplanter/disks/backup.env backups=/var/lib/kamerplanter/update/backups
    secs=$(boot_up d9 "$REBOOT_TIMEOUT") || return 1
    out=$(guest '/usr/libexec/kamerplanter/disks retire backup 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/d9.refused.txt"
    { grep -q '^rc=1$' <<<"$out" && grep -qF 'still named by the credential kamerplanter.backup-disk' <<<"$out"; } ||
        problems+=("not refused while the credential names the disk: ${out//$'\n'/; }")
    guest "test -e $rec && mountpoint -q /var/mnt/kamerplanter-backup" || problems+=("the refused retire changed the disk")
    stop_vm
    reset_extras
    with_disk data
    with_disk backup
    start_vm d9 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record d9 FAIL - "qemu did not start"; return 1; }
    secs=$(boot_up d9 "$REBOOT_TIMEOUT") || return 1
    # Set up by its record alone; named in the naming file too, and with a
    # record of a pre-update backup on it, so that retiring has both to delete.
    guest "test -e $rec && mountpoint -q /var/mnt/kamerplanter-backup" || problems+=("the backup disk is not set up without the credential")
    # A drop-in that sets the naming credential refuses it as well, read from
    # the file without a daemon-reload (#102).
    local dropin=/etc/systemd/system/kamerplanter-backup-disk.service.d/50-retire-test.conf
    guest "install -d -m 0755 ${dropin%/*} && printf '[Service]\nSetCredential=kamerplanter.backup-disk:%s\n' $(by_id backup) >$dropin" ||
        problems+=("the drop-in could not be written")
    out=$(guest '/usr/libexec/kamerplanter/disks retire backup 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/d9.refused-dropin.txt"
    { grep -q '^rc=1$' <<<"$out" && grep -qF "the credential kamerplanter.backup-disk set in $dropin" <<<"$out"; } ||
        problems+=("not refused while a drop-in sets the credential: ${out//$'\n'/; }")
    guest "test -e $rec && mountpoint -q /var/mnt/kamerplanter-backup && rm -f -- $dropin" ||
        problems+=("the retire refused by the drop-in changed the disk, or the drop-in could not be removed")
    # The pre-update backup is recorded under a version's digest, and the
    # system disk holds an unrecorded copy of the same name, which a rollback
    # would restore once the record is gone; retire deletes it (#102). The
    # disk of d8 is unencrypted: the stored key here is one left over, and a
    # provisioned key that differs from it stays and is named.
    local digest copy keys=/var/lib/kamerplanter/disks/keys
    digest=sha256:$(printf '0%.0s' {1..64})
    copy=/var/lib/kamerplanter/update/backup/$digest
    guest "/usr/libexec/kamerplanter/disks name backup $(by_id backup) >/dev/null && install -d -m 0700 $backups &&
        printf 'LOCATION=backup-disk\n' >'$backups/$digest' && install -d -m 0700 '$copy/volumes' && touch '$copy/volumes/db' &&
        install -d -m 0700 $keys && head -c 64 /dev/urandom >$keys/backup.key &&
        head -c 64 /dev/urandom >$keys/kamerplanter.backup-disk-key && chmod 0600 $keys/backup.key $keys/kamerplanter.backup-disk-key" ||
        problems+=("the naming, the backup record, its copy or the keys could not be written")
    out=$(guest '/usr/libexec/kamerplanter/disks retire backup 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/d9.retire.txt"
    grep -q '^rc=0$' <<<"$out" || problems+=("retire failed: ${out//$'\n'/; }")
    guest '! mountpoint -q /var/mnt/kamerplanter-backup && ! test -b /dev/mapper/kamerplanter-backup' || problems+=("the disk is still mounted")
    guest "! test -e $rec && ! grep -q '^BACKUP_DISK' /var/lib/kamerplanter/disks/naming.env && ! test -e '$backups/$digest'" ||
        problems+=("the record, the naming or the backup record is left")
    guest "! test -e '$copy' && ! test -e $keys/backup.key" || problems+=("the system disk's copy of the backup or the stored key is left")
    { grep -qF "copies of a key for the backup disk are left in $keys/kamerplanter.backup-disk-key:" <<<"$out" &&
        guest "test -e $keys/kamerplanter.backup-disk-key && rm -f -- $keys/kamerplanter.backup-disk-key"; } ||
        problems+=("the provisioned key that differs is not named, or not left")
    status=$(guest /usr/libexec/kamerplanter/disks status)
    grep -qx 'backup disk: not set up' <<<"$status" || problems+=("status after retire: ${status//$'\n'/; }")
    wait_up 120 >/dev/null || problems+=("the services did not keep running")
    if [ ${#problems[@]} -gt 0 ]; then
        fail d9 "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    record d9 PASS "${secs}s" "retire refused while the credential or a drop-in names the backup disk; without them, disk unmounted and forgotten (naming, record, backup record and its system-disk copy, stored key; a differing key copy named) while the services ran"
    if ! secs=$(reboot_guest); then
        fail d9-reboot "the appliance did not come up again after the retire"
        return 1
    fi
    guest 'systemctl is-active -q kamerplanter-backup-disk.service && systemctl is-active -q kamerplanter-update-guard.service' || problems+=("the backup disk service or the guard is not active")
    guest "journalctl -b -u kamerplanter-backup-disk.service -o cat | grep -qF 'no backup disk is set up or named'" ||
        problems+=("the backup disk service did not start without a disk")
    guest "! mountpoint -q /var/mnt/kamerplanter-backup && ! test -e $rec && blkid -L kp-backup >/dev/null" ||
        problems+=("the attached disk was set up again, or its file system is gone")
    guest 'kamerplanter-update status >/dev/null' || problems+=("kamerplanter-update status failed")
    if [ ${#problems[@]} -gt 0 ]; then
        fail d9-reboot "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    record d9-reboot PASS "${secs}s" "after a reboot with the retired disk attached: not set up again, guard active, kamerplanter-update status runs"
    stop_vm
}

# --- the recovery passphrase and its copies (E19, E20, #232) ---------------

# Throwaway passphrases of a throwaway VM; they go to the guest on stdin only.
RECOVERY_PASSPHRASE='recovery test passphrase 1234'
RECOVERY_NEW='recovery test passphrase 5678 changed'
RECOVERY_RECORD=/var/lib/kamerplanter/disks/recovery.env
RECOVERY_NOTICE='no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)'
COPIES=/var/mnt/kamerplanter-backup/recovery

# copies_snapshot: the checksums of recovery/ on the backup disk as the
# running appliance leaves it, in $WORK/recovery.sums: what r7 compares with.
# Taken by r1-change and again by each step after it that boots a release
# with the copies on the backup disk (r2-prep, r2, r3), at its end.
copies_snapshot() {
    guest "cd $COPIES && sha256sum -- *" >"$WORK/recovery.sums" 2>&1
}
# The pre-update backup of r1, made by hand on the backup disk with the
# checksums the update tool records, and the version it was taken for.
RECOVERY_BACKUP=sha256:$(printf '2%.0s' {1..64})
RECOVERY_BACKUP_TO=sha256:$(printf '3%.0s' {1..64})
# passphrase_in WHAT [PASSPHRASE]: whether the guest's WHAT (a file, or
# journal for the journal of this boot) holds PASSPHRASE (by default the
# first one), which grep reads through a pipe.
passphrase_in() {
    local source="cat -- '$1'"
    [ "$1" != journal ] || source='journalctl -b --no-pager -o cat'
    printf '%s\n' "${2:-$RECOVERY_PASSPHRASE}" | guest "p=\$(cat); $source 2>/dev/null | grep -qF -f <(printf '%s\n' \"\$p\")"
}
# recovery_opens PASSPHRASE: whether the recorded wrapped identity opens with
# PASSPHRASE on the guest, through its age and age-passphrase.py, to the
# public key recorded (env.sh, as `disks recovery set` checks it).
recovery_opens() {
    printf '%s\n' "$1" | guest "p=\$(cat); . /usr/lib/kamerplanter/env.sh
        r=\$(recovery_recipient \"\$p\" \"\$(record_field WRAPPED $RECOVERY_RECORD)\") &&
            [ \"\$r\" = \"\$(record_field RECIPIENT $RECOVERY_RECORD)\" ]"
}
# copy_opens PASSPHRASE NAME: whether the copy NAME on the backup disk opens
# with PASSPHRASE on the guest: the identity wrapped in its header unwrapped
# with it, and its manifest decrypted with that identity and matching the
# header (recovery_manifest in env.sh, as a change of the passphrase checks a
# copy). Nothing of it leaves the guest.
copy_opens() {
    printf '%s\n' "$1" | guest "p=\$(cat); . /usr/lib/kamerplanter/env.sh
        h=\$(recovery_header_parse <$COPIES/$2) &&
            i=\$(recovery_unwrap \"\$p\" \"\$(recovery_field WRAPPED <<<\"\$h\")\" 2>/dev/null) &&
            recovery_manifest \"\$i\" $COPIES/$2 >/dev/null"
}
# copy_field NAME KEY: KEY of the header of the copy NAME on the backup disk.
copy_field() { guest ". /usr/lib/kamerplanter/env.sh; recovery_header_parse <$COPIES/$1 | recovery_field $2"; }
copy_sum() { guest "sha256sum <$COPIES/$1 | cut -d' ' -f1"; }
# recovery_backup: a pre-update backup on the backup disk, made by hand with
# the record the update tool writes, and the copy beside it written by the
# function the guard writes it with (recovery_backup_copy, under the lock).
recovery_backup() {
    guest bash -s <<EOS
set -euo pipefail
. /usr/lib/kamerplanter/env.sh
b=$backup_disk_mount_guest/update-backup/$RECOVERY_BACKUP
install -d -m 0700 $backup_disk_mount_guest/update-backup "\$b" "\$b/arangodb_data"
echo r1 >"\$b/arangodb_data/data"
read -r legacy full <<<"\$(backup_checksums both "\$b" .)"
install -d -m 0700 /var/lib/kamerplanter/update/backups
printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=%s\nTO=%s\n' \
    "\$(record_field UUID /var/lib/kamerplanter/disks/backup.env)" "\$legacy" "\$full" "\$(date -u +%FT%TZ)" "$RECOVERY_BACKUP_TO" \
    >/var/lib/kamerplanter/update/backups/$RECOVERY_BACKUP
recovery_locked 120 recovery_backup_copy $RECOVERY_BACKUP /var/lib/kamerplanter/update/backups/$RECOVERY_BACKUP \
    $RELEASE $RELEASE "arangodb_data valkey_data"
EOS
}
backup_disk_mount_guest=/var/mnt/kamerplanter-backup

# Extra: the recovery passphrase and its copies (r1; R1, R2, R3, R9 of
# project/requirements/data-disk-recovery.md). The appliance of d3 with the
# data disk and the backup disk of d8 (set up by its record). Without a
# passphrase, the notice in disks status, in kamerplanter-update status (text
# and JSON) and on the console, and nothing of the recovery anywhere; then
# `disks recovery set` with the passphrase as a line on stdin: the record,
# root 0600, holds neither the passphrase nor an identity, and opens with the
# passphrase (not with another) on the appliance; the passphrase is not in
# the journal; the notice is gone; current.kpr is written on the backup
# disk, opens with the passphrase, and holds no public key. A pre-update
# backup on the backup disk gets its copy beside it, and is the one kept for
# a recovery. A reboot without a change leaves current.kpr as it is; a
# change of the user file and `systemctl restart kamerplanter.target` write
# it anew (B8). The passphrase changed with the current one: generation 2,
# the same public key, every copy opens with the new passphrase and no longer
# with the old, and the status says what that means for exports kept off the
# appliance. What recovery/ holds then is kept for r7.
step_recovery() {
    [ -f "$WORK/d3.qcow2" ] && [ -f "$(disk_file backup)" ] || { record r1 SKIP - "needs the backup disk of d8"; return 1; }
    reset_extras
    with_disk data
    with_disk backup
    start_vm r1 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record r1 FAIL - "qemu did not start"; return 1; }
    local secs status out sum problems=()
    secs=$(boot_up r1 "$REBOOT_TIMEOUT") || return 1
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/r1.status.txt"
    grep -q '^backup disk: kp-backup, UUID .*, mounted at /var/mnt/kamerplanter-backup' <<<"$status" ||
        problems+=("the backup disk of d8 is not mounted (see r1.status.txt)")
    grep -qxF "recovery: $RECOVERY_NOTICE" <<<"$status" || problems+=("disks status lacks the notice (see r1.status.txt)")
    guest 'kamerplanter-update status' 2>&1 | grep -qxF "Recovery:       $RECOVERY_NOTICE" ||
        problems+=("kamerplanter-update status lacks the notice")
    out=$(guest 'kamerplanter-update status --json | jq -c .recovery' 2>&1)
    [ "$out" = '{"passphrase":false,"set":null,"copies":[],"exported":null,"problem":null}' ] ||
        problems+=("kamerplanter-update status --json says $out about the recovery")
    guest "grep -qxF '  recovery: no passphrase set (see: disks recovery set)' /run/issue.d/50-kamerplanter.issue" ||
        problems+=("the console message lacks the notice")
    guest "! test -e $RECOVERY_RECORD && ! test -e $COPIES && ! test -e $MNT/recovery" ||
        problems+=("a recovery record or a recovery directory exists before a passphrase is set")
    # Set, with the passphrase as a line on stdin (no terminal).
    out=$(printf '%s\n' "$RECOVERY_PASSPHRASE" | guest '/usr/libexec/kamerplanter/disks recovery set 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/r1-set.status.txt"
    grep -qx 'rc=0' <<<"$out" || problems+=("disks recovery set failed (see r1-set.status.txt)")
    ! grep -qF "$RECOVERY_PASSPHRASE" <<<"$out" || problems+=("disks recovery set printed the passphrase")
    [ "$(guest "stat -c '%U %a' $RECOVERY_RECORD" 2>&1)" = "root 600" ] || problems+=("$RECOVERY_RECORD is not root's with mode 0600")
    guest "grep -q '^SCHEME=age-wrapped-1\$' $RECOVERY_RECORD && ! grep -q AGE-SECRET-KEY $RECOVERY_RECORD" ||
        problems+=("$RECOVERY_RECORD names another scheme, or holds an identity")
    ! passphrase_in "$RECOVERY_RECORD" || problems+=("$RECOVERY_RECORD holds the passphrase")
    ! passphrase_in /var/lib/kamerplanter/disks/log.jsonl || problems+=("the log of the disks holds the passphrase")
    ! passphrase_in journal || problems+=("the journal holds the passphrase")
    recovery_opens "$RECOVERY_PASSPHRASE" || problems+=("the wrapped identity does not open with the passphrase to the public key recorded")
    ! recovery_opens "another passphrase 5678" || problems+=("the wrapped identity opens with another passphrase")
    # E20: current.kpr on the backup disk, set with the passphrase.
    [ "$(guest "stat -c '%U %a' $COPIES $COPIES/current.kpr | paste -sd' '" 2>&1)" = "root 700 root 600" ] ||
        problems+=("$COPIES/current.kpr was not written, or the modes are not 0700/0600")
    [ "$(copy_field current.kpr KIND)|$(copy_field current.kpr GENERATION)" = "copy|1" ] || problems+=("the header of current.kpr is not that of a copy of generation 1")
    copy_opens "$RECOVERY_PASSPHRASE" current.kpr || problems+=("current.kpr does not open with the passphrase")
    ! copy_opens "another passphrase 5678" current.kpr || problems+=("current.kpr opens with another passphrase")
    guest ". /usr/lib/kamerplanter/env.sh; ! grep -aqF -f <(record_field RECIPIENT $RECOVERY_RECORD) $COPIES/current.kpr" ||
        problems+=("current.kpr holds the public key")
    ! passphrase_in "$COPIES/current.kpr" || problems+=("current.kpr holds the passphrase")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/r1-after.status.txt"
    grep -qx 'recovery: passphrase set on [0-9T:Z-]*' <<<"$status" || problems+=("disks status does not say the passphrase is set (see r1-after.status.txt)")
    grep -qx '  current.kpr: the configuration and pins, written [0-9T:Z-]*' <<<"$status" ||
        problems+=("disks status does not list current.kpr (see r1-after.status.txt)")
    [ "$(guest 'kamerplanter-update status --json | jq -r .recovery.passphrase' 2>&1)" = true ] ||
        problems+=("kamerplanter-update status --json does not say the passphrase is set")
    ! guest "grep -q '^  recovery:' /run/issue.d/50-kamerplanter.issue" || problems+=("the console message still names the recovery")
    # The copy beside a pre-update backup on the backup disk, written as the
    # guard writes it; that backup is the one kept for a recovery (OQ-2).
    recovery_backup >"$OUT/r1-backup.status.txt" 2>&1 || problems+=("the backup on the backup disk or its copy could not be made (see r1-backup.status.txt)")
    [ "$(copy_field "$RECOVERY_BACKUP.kpr" KIND)|$(copy_field "$RECOVERY_BACKUP.kpr" BACKUP)|$(copy_field "$RECOVERY_BACKUP.kpr" DATA_RELEASE)" = "backup|$RECOVERY_BACKUP|$RELEASE" ] ||
        problems+=("the copy beside the backup has another header")
    copy_opens "$RECOVERY_PASSPHRASE" "$RECOVERY_BACKUP.kpr" || problems+=("the copy beside the backup does not open with the passphrase")
    out=$(guest "kamerplanter-update status --json | jq -c '[(.recovery.copies | map(select(.kind == \"backup\" and .own)) | length),
        (.backups[] | select(.of == \"$RECOVERY_BACKUP\") | .keptForRecovery), .recovery.kept]'" 2>&1)
    [ "$out" = "[1,true,\"$RECOVERY_BACKUP\"]" ] || problems+=("kamerplanter-update status --json says $out about the copy beside the backup and the backup kept")
    if [ ${#problems[@]} -gt 0 ]; then fail r1 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r1 PASS "${secs}s" "without a recovery passphrase the notice in disks status, kamerplanter-update status (text, JSON) and on the console; disks recovery set from stdin: record root 0600 without passphrase or identity, opens with the passphrase only, passphrase not in the journal, notice gone; current.kpr on the backup disk (0700/0600) opens with the passphrase only, without the public key; the copy beside a backup on the backup disk, which is kept for a recovery"
    # A reboot changes nothing: current.kpr stays as it is.
    sum=$(copy_sum current.kpr)
    if ! secs=$(reboot_guest); then fail r1-copies "no answer after the reboot"; return 1; fi
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    [ "$(copy_sum current.kpr)" = "$sum" ] || problems+=("current.kpr was written anew at a reboot without a change")
    # B8: the user file changed, the services restarted (not the disk units).
    guest "echo '# r1: changed' >>/etc/kamerplanter/kamerplanter.env && systemctl restart kamerplanter.target" >/dev/null 2>&1 ||
        problems+=("the user file could not be changed, or the services not restarted")
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come back after the restart")
    [ "$(copy_sum current.kpr)" != "$sum" ] || problems+=("current.kpr was not written anew after the user file changed")
    copy_opens "$RECOVERY_PASSPHRASE" current.kpr || problems+=("current.kpr written anew does not open with the passphrase")
    if [ ${#problems[@]} -gt 0 ]; then fail r1-copies "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r1-copies PASS "${secs}s" "a reboot without a change left current.kpr as it was; a change of the user file and a restart of kamerplanter.target wrote it anew"
    # R9: the passphrase changed with the current one.
    out=$(printf '%s\n%s\n' "$RECOVERY_PASSPHRASE" "$RECOVERY_NEW" | guest '/usr/libexec/kamerplanter/disks recovery set 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/r1-change.status.txt"
    grep -qx 'rc=0' <<<"$out" || problems+=("disks recovery set did not change the passphrase (see r1-change.status.txt)")
    ! grep -qF -e "$RECOVERY_PASSPHRASE" -e "$RECOVERY_NEW" <<<"$out" || problems+=("disks recovery set printed a passphrase")
    [ "$(guest ". /usr/lib/kamerplanter/env.sh; record_field GENERATION $RECOVERY_RECORD; test -n \"\$(record_field PREVIOUS_SET $RECOVERY_RECORD)\" && echo previous")" = $'2\nprevious' ] ||
        problems+=("$RECOVERY_RECORD does not hold generation 2 and the time the earlier passphrase was set")
    recovery_opens "$RECOVERY_NEW" || problems+=("the record does not open with the new passphrase to the same public key")
    ! recovery_opens "$RECOVERY_PASSPHRASE" || problems+=("the record still opens with the earlier passphrase")
    local name
    for name in current.kpr "$RECOVERY_BACKUP.kpr"; do
        [ "$(copy_field "$name" GENERATION)" = 2 ] || problems+=("$name is not of generation 2")
        copy_opens "$RECOVERY_NEW" "$name" || problems+=("$name does not open with the new passphrase")
        ! copy_opens "$RECOVERY_PASSPHRASE" "$name" || problems+=("$name still opens with the earlier passphrase")
    done
    ! passphrase_in journal "$RECOVERY_NEW" || problems+=("the journal holds the new passphrase")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/r1-change-after.status.txt"
    grep -q '^  exports made before .* open with the earlier passphrase, set on ' <<<"$status" ||
        problems+=("disks status does not say what the change means for exports (see r1-change-after.status.txt)")
    ! grep -q 'opens with an earlier passphrase only' <<<"$status" || problems+=("disks status names a copy under the earlier passphrase")
    # What r7 checks a release before the copies leaves as it is (taken
    # again by every later step that changes recovery/: copies_snapshot).
    copies_snapshot || problems+=("the copies could not be listed")
    wait_up 120 >/dev/null || problems+=("the services did not keep running")
    if [ ${#problems[@]} -gt 0 ]; then fail r1-change "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r1-change PASS - "the passphrase changed with the current one: generation 2, the same public key; the record and every copy open with the new passphrase only; the status says exports made before open with the earlier one"
    stop_vm
}

# x1: an export over the guest channel, then its check (E20a; R4, R10 of
# project/requirements/data-disk-recovery.md). The appliance of r1 (its
# passphrase changed to RECOVERY_NEW) with the data disk only: the backup
# disk it has set up is missing, so the status recommends an export, and the
# export is refused while no recorded pre-update backup can be read (the one
# of r1 lies on that disk; OQ-5 of the plan of #232). With a pre-update
# backup made by hand on the data disk, `disks recovery export` over SSH
# writes the export to the host: a header of KIND export naming that backup,
# generation 2, nothing of the backup or the manifest in the clear, no file
# left in /tmp or /var/tmp; the status records it. Copied back in, `disks
# recovery verify` checks it with the passphrase and says what it holds; the
# earlier passphrase does not open it, and a changed byte fails the check.
# The backup, its record and the copies go again, so that r7 and d9 find the
# disks as r1 left them.
EXPORT_BACKUP=sha256:$(printf '6%.0s' {1..64})
EXPORT_MARKER=x1-export-marker-of-the-test
step_export() {
    [ -f "$WORK/recovery.sums" ] || { record x1 SKIP - "needs the appliance of r1"; return 1; }
    reset_extras
    with_disk data
    start_vm x1 bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record x1 FAIL - "qemu did not start"; return 1; }
    local secs status out problems=() kpr=$WORK/x1.kpr backups=/var/lib/kamerplanter/update/backups
    secs=$(boot_up x1 "$REBOOT_TIMEOUT") || return 1
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/x1.status.txt"
    grep -qxF '  copies: none on a backup disk now: the backup disk kp-backup is missing or not mounted; keep an export off the appliance instead (disks recovery export > FILE)' <<<"$status" ||
        problems+=("disks status does not recommend an export without the backup disk (see x1.status.txt)")
    # Refused: the only recorded backup, that of r1, lies on the missing disk.
    rm -f -- "$kpr"
    guest '/usr/libexec/kamerplanter/disks recovery export' </dev/null >"$kpr" 2>"$OUT/x1-refused.txt"
    out=$?
    { [ "$out" = 1 ] && [ ! -s "$kpr" ] && grep -qF 'no pre-update backup can be exported (see above), so nothing is written' "$OUT/x1-refused.txt"; } ||
        problems+=("the export was not refused, or wrote something, without a readable pre-update backup (exit $out, see x1-refused.txt)")
    # A pre-update backup on the data disk, with the record the update tool writes.
    guest bash -s >"$OUT/x1-backup.txt" 2>&1 <<EOS || problems+=("the backup on the data disk could not be made (see x1-backup.txt)")
set -euo pipefail
. /usr/lib/kamerplanter/env.sh
b=$MNT/update-backup/$EXPORT_BACKUP
install -d -m 0700 $MNT/update-backup "\$b" "\$b/arangodb_data" "\$b/valkey_data"
echo $EXPORT_MARKER >"\$b/arangodb_data/data"
echo x1 >"\$b/valkey_data/dump.rdb"
echo $RELEASE >"\$b/data-disk-release"
read -r legacy full <<<"\$(backup_checksums both "\$b" .)"
install -d -m 0700 $backups
printf 'LOCATION=data-disk\nUUID=%s\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=%s\nTO=%s\n' \
    "\$(record_field UUID /var/lib/kamerplanter/disks/data.env)" "\$legacy" "\$full" "\$(date -u +%FT%TZ)" "$RECOVERY_BACKUP_TO" \
    >$backups/$EXPORT_BACKUP
EOS
    # The export, written over SSH to the host; its messages apart.
    guest '/usr/libexec/kamerplanter/disks recovery export' </dev/null >"$kpr" 2>"$OUT/x1-export.txt"
    out=$?
    [ "$out" = 0 ] || problems+=("disks recovery export failed with exit $out (see x1-export.txt)")
    [ "$(head -n 3 "$kpr" | sed -n 1p)|$(grep -a -m1 '^KIND=' "$kpr")|$(grep -a -m1 '^GENERATION=' "$kpr")|$(grep -a -m1 '^BACKUP=' "$kpr")" = \
        "KAMERPLANTER-RECOVERY 1|KIND=export|GENERATION=2|BACKUP=$EXPORT_BACKUP" ] ||
        problems+=("the export's header is not that of an export of generation 2 with the backup made")
    ! grep -aqF -e "$EXPORT_MARKER" -e CONFIG_SHA256 -e AGE-SECRET-KEY "$kpr" || problems+=("the export holds the backup, its manifest or an identity in the clear")
    ! grep -aqF -e "$RECOVERY_PASSPHRASE" -e "$RECOVERY_NEW" "$kpr" "$OUT/x1-export.txt" || problems+=("the export or its messages hold a passphrase")
    guest ". /usr/lib/kamerplanter/env.sh; ! grep -aqF -f <(record_field RECIPIENT $RECOVERY_RECORD) -- /dev/stdin" <"$kpr" ||
        problems+=("the export holds the public key")
    out=$(guest "grep -rlaF $EXPORT_MARKER /tmp /var/tmp 2>/dev/null; find /tmp /var/tmp -name manifest.env 2>/dev/null; true")
    [ -z "$out" ] || problems+=("the export left files in /tmp or /var/tmp: ${out//$'\n'/ }")
    out=$(guest "kamerplanter-update status --json | jq -r '.recovery.exported | \"\(.backup)|\(.generation)|\(.earlierPassphrase)\"'" 2>&1)
    [ "$out" = "$EXPORT_BACKUP|2|false" ] || problems+=("kamerplanter-update status --json says $out about the export")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/x1-after.status.txt"
    grep -qx "  exported: [0-9T:Z-]*, with the pre-update backup of ${EXPORT_BACKUP:7:12}" <<<"$status" ||
        problems+=("disks status does not show the export (see x1-after.status.txt)")
    # verify, of the export copied back in.
    guest 'cat >/root/x1.kpr' <"$kpr" || problems+=("the export could not be copied back in")
    out=$(printf '%s\n' "$RECOVERY_NEW" | guest '/usr/libexec/kamerplanter/disks recovery verify /root/x1.kpr 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/x1-verify.txt"
    { grep -qx 'rc=0' <<<"$out" && grep -qx '/root/x1.kpr checks: it opens with the passphrase, and what it holds matches its checksums; nothing is changed' <<<"$out" &&
        grep -q "^  backup:        of ${EXPORT_BACKUP:7:12}, taken .*, matching the checksum recorded when it was taken\$" <<<"$out" &&
        grep -qx '  key:           generation 2' <<<"$out"; } ||
        problems+=("disks recovery verify did not check the export (see x1-verify.txt)")
    out=$(printf '%s\n' "$RECOVERY_PASSPHRASE" | guest '/usr/libexec/kamerplanter/disks recovery verify /root/x1.kpr 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/x1-verify-earlier.txt"
    { grep -qx 'rc=1' <<<"$out" && grep -qF 'the passphrase does not open the key wrapped in /root/x1.kpr' <<<"$out"; } ||
        problems+=("the export opens with the earlier passphrase (see x1-verify-earlier.txt)")
    guest 'python3 -I -c "import sys
p = sys.argv[1]
d = bytearray(open(p, \"rb\").read())
d[len(d) - 100] ^= 1
open(p + \".bad\", \"wb\").write(bytes(d))" /root/x1.kpr' || problems+=("the damaged copy could not be made")
    out=$(printf '%s\n' "$RECOVERY_NEW" | guest '/usr/libexec/kamerplanter/disks recovery verify /root/x1.kpr.bad 2>&1; echo "rc=$?"')
    echo "$out" >"$OUT/x1-verify-damaged.txt"
    { grep -qx 'rc=1' <<<"$out" && grep -qF '/root/x1.kpr.bad does not check: ' <<<"$out"; } ||
        problems+=("a changed byte did not fail the check (see x1-verify-damaged.txt)")
    ! passphrase_in journal "$RECOVERY_NEW" || problems+=("the journal holds the passphrase")
    # What r7 and d9 find: the disks as r1 left them.
    guest "rm -rf -- /root/x1.kpr /root/x1.kpr.bad $MNT/update-backup/$EXPORT_BACKUP $backups/$EXPORT_BACKUP" ||
        problems+=("the export's backup and copies could not be removed")
    if [ ${#problems[@]} -gt 0 ]; then fail x1 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record x1 PASS "${secs}s" "without the backup disk the status recommends an export, refused without a readable pre-update backup; with one on the data disk, disks recovery export over SSH: a header of an export of generation 2 naming it, nothing in the clear, nothing left in /tmp or /var/tmp, recorded in the status; disks recovery verify checks it with the passphrase, refuses the earlier one and a changed byte"
    stop_vm
}

# --- the recovery in place (E21, #232) -------------------------------------

# The pre-update backup of r2, taken by hand on the appliance of d3 with its
# real databases stopped, as the guard takes one, with its copy beside it on
# the backup disk; the export of it, kept on the host.
RECOVER_BACKUP=sha256:$(printf '5%.0s' {1..64})
RECOVER_EXPORT=$WORK/r2.kpr
# recover_field_of KEY: KEY of the recovery record on the guest.
recover_field_of() { guest ". /usr/lib/kamerplanter/env.sh; recover_field $1"; }
# wait_recover STATE SECONDS: until the recovery record says STATE; prints
# the state it says last.
wait_recover() {
    local state waited=0
    until state=$(recover_field_of STATE) && [ "$state" = "$1" ] || ((waited >= $2)); do
        sleep 10
        waited=$((waited + 10))
    done
    echo "$state"
}
# recover_run_on NAME ARGS...: disks recover ARGS on the guest once no health
# check runs, with the current passphrase (RECOVER_PASS, by default
# RECOVERY_NEW) and the confirmation as lines of standard input; the output
# in NAME.status.txt; prints the exit status.
recover_run_on() {
    local name=$1
    shift
    {
        health_done 1500 || echo "(the test: kamerplanter-update-health.service still runs after 1500s, or its state cannot be read)"
        printf '%s\nyes\n' "${RECOVER_PASS:-$RECOVERY_NEW}" |
            guest "/usr/libexec/kamerplanter/disks recover $* 2>&1; echo rc=\$?"
    } >"$OUT/$name.status.txt" 2>&1
    sed -n 's/^rc=//p' "$OUT/$name.status.txt" | tail -n1
}
# recover_a3 NAME: what the database answers the query of A3 on the guest
# (recover_fresh_query in disks), into NAME.status.txt, for a failure.
recover_a3() {
    guest 'bash -c ". /usr/lib/kamerplanter/env.sh; . /usr/libexec/kamerplanter/disks; recover_fresh_query; echo rc=\$?"' \
        >"$OUT/$1.status.txt" 2>&1 || true
}
# recovered_checks NAME SECRETS: what a recovery of the data of d2 restores,
# with the secrets in SECRETS on the guest; one problem per line.
recovered_checks() {
    [ "$(guest "sha256sum <$2 | cut -d' ' -f1")" = "$(cat "$WORK/secrets.sum")" ] || echo "secrets.env is not that of d2"
    guest "test -e $VOLUME/WRITTEN_ON_D2" || echo "the volume does not hold the file of d2"
    local token
    token=$(login)
    { [ -n "$token" ] && authorized "$token"; } || echo "the account of d2 does not log in"
    [ "$(stored_secret)" = "token"$'\n'"$(cat "$WORK/sentinel")" ] || echo "the encrypted setting of d2 does not decrypt"
    ! passphrase_in journal "$RECOVERY_NEW" || echo "the journal holds the passphrase"
}

# r2-prep: on the appliance of d3 with the data disk of d2 and the backup
# disk of r1: its services stopped, a pre-update backup of its databases on
# the backup disk with the record and the copy the guard writes, the
# services started, and an export of it over SSH (kept on the host for x2).
# The record goes again, so that d3 is as r1 left it; the backup and its
# copy stay for r2, which deletes them.
step_recover_prep() {
    [ -f "$WORK/d3.qcow2" ] && [ -f "$(disk_file backup)" ] && [ -f "$WORK/sentinel" ] ||
        { record r2-prep SKIP - "needs the appliance of d3, the backup disk of d8 and the data of d2"; return 1; }
    reset_extras
    with_disk data
    with_disk backup
    start_vm r2-prep bios virtio-scsi virtio off "$WORK/d3.qcow2" || { record r2-prep FAIL - "qemu did not start"; return 1; }
    local secs problems=() out
    secs=$(boot_up r2-prep "$REBOOT_TIMEOUT") || return 1
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    guest bash -s >"$OUT/r2-prep-backup.status.txt" 2>&1 <<EOS || problems+=("the pre-update backup could not be taken (see r2-prep-backup.status.txt)")
set -euo pipefail
. /usr/lib/kamerplanter/env.sh
systemctl stop kamerplanter.target
b=$backup_disk_mount_guest/update-backup/$RECOVER_BACKUP
install -d -m 0700 $backup_disk_mount_guest/update-backup "\$b"
for v in arangodb_data valkey_data; do cp -a /var/lib/containers/storage/volumes/\$v "\$b/\$v"; done
echo $RELEASE >"\$b/data-disk-release"
read -r legacy full <<<"\$(backup_checksums both "\$b" .)"
printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=%s\nTO=%s\n' \
    "\$(record_field UUID /var/lib/kamerplanter/disks/backup.env)" "\$legacy" "\$full" "\$(date -u +%FT%TZ)" "$RECOVERY_BACKUP_TO" \
    >/var/lib/kamerplanter/update/backups/$RECOVER_BACKUP
recovery_locked 120 recovery_backup_copy $RECOVER_BACKUP /var/lib/kamerplanter/update/backups/$RECOVER_BACKUP \
    $RELEASE $RELEASE "arangodb_data valkey_data"
systemctl start kamerplanter.target
EOS
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come back after the backup")
    rm -f -- "$RECOVER_EXPORT"
    guest '/usr/libexec/kamerplanter/disks recovery export' </dev/null >"$RECOVER_EXPORT" 2>"$OUT/r2-prep-export.status.txt"
    out=$?
    { [ "$out" = 0 ] && [ "$(grep -a -m1 '^BACKUP=' "$RECOVER_EXPORT")" = "BACKUP=$RECOVER_BACKUP" ]; } ||
        problems+=("the export of the backup failed with exit $out (see r2-prep-export.status.txt)")
    guest "rm -f /var/lib/kamerplanter/update/backups/$RECOVER_BACKUP" || problems+=("the record of the backup could not be removed")
    if [ ${#problems[@]} -gt 0 ]; then
        guest "rm -rf $backup_disk_mount_guest/update-backup/$RECOVER_BACKUP $COPIES/$RECOVER_BACKUP.kpr" || true
        rm -f -- "$RECOVER_EXPORT"
        fail r2-prep "$(IFS=';'; echo "${problems[*]}")"
        return 1
    fi
    copies_snapshot || true
    record r2-prep PASS "${secs}s" "a pre-update backup of the databases of d2 on the backup disk, with its record and its copy beside it; an export of it over SSH"
    stop_vm
}

# r2 (R5-R7): a new appliance, a fresh system disk with a blank data disk
# named and the backup disk of r1 named by credential, first boot on fresh
# secrets and an empty database (no account but the system account, no
# plant: A3). `disks recover --from-backup --backup D`, the passphrase and
# the confirmation as lines of standard input: placed on the data disk in
# place, healthy, verified; the secrets, the account, the encrypted setting
# and the volume of d2 are back, and what it replaced is deleted. The backup
# and its copy go from the backup disk again, so that r7 finds it as r1 left
# it.
step_recover() {
    [ -f "$RECOVER_EXPORT" ] || { record r2 SKIP - "needs the backup of r2-prep"; return 1; }
    reset_extras
    blank_disk rdata 8G
    with_disk rdata
    named rdata
    with_disk backup
    VM_CREDENTIALS+=("kamerplanter.backup-disk $(by_id backup)")
    rm -f "$WORK/r2.qcow2"
    overlay_of "$DISK" "$WORK/r2.qcow2"
    start_vm r2 bios virtio-scsi virtio off "$WORK/r2.qcow2" || { record r2 FAIL - "qemu did not start"; return 1; }
    local secs problems=() rc state out
    secs=$(boot_up r2 "$FIRST_BOOT_TIMEOUT") || return 1
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    [ "$(secrets_sum)" != "$(cat "$WORK/secrets.sum")" ] || problems+=("the new appliance has the secrets of d2 before the recovery")
    rc=$(recover_run_on r2-recover --from-backup --backup "$RECOVER_BACKUP")
    state=$(wait_recover verified 1500)
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come up after the recovery")
    guest /usr/libexec/kamerplanter/disks status >"$OUT/r2.status.txt" 2>&1
    [ "$rc" = 0 ] || { problems+=("disks recover exited with '$rc' (see r2-recover.status.txt)"); recover_a3 r2-a3; }
    [ "$state" = verified ] || problems+=("the recovery is '$state', not verified (see r2.status.txt)")
    ! grep -qF "$RECOVERY_NEW" "$OUT/r2-recover.status.txt" || problems+=("disks recover printed the passphrase")
    grep -qF "  database  the pre-update backup of ${RECOVER_BACKUP:7:12}, taken " "$OUT/r2-recover.status.txt" ||
        problems+=("disks recover did not state the backup it restores (see r2-recover.status.txt)")
    [ "$(recover_field_of TARGET)|$(recover_field_of FORCED)|$(recover_field_of SOURCE)" = "data|0|backup" ] ||
        problems+=("the recovery record does not say: onto the data disk, without --force, from the backup disk")
    out=$(recovered_checks r2 "$MNT/etc/secrets.env")
    [ -z "$out" ] || problems+=("${out//$'\n'/; }")
    guest "! ls -d $MNT/recovery-before-* $MNT/recovery-stage-* 2>/dev/null | grep -q ." ||
        problems+=("what the recovery replaced, or its stage, is left on the data disk")
    grep -q '^  recovered onto the data disk kp-data on .*; healthy since ' "$OUT/r2.status.txt" ||
        problems+=("disks status does not show the recovery (see r2.status.txt)")
    [ "$(guest 'kamerplanter-update status --json | jq -r .dataRecovery.state' 2>&1)" = verified ] ||
        problems+=("kamerplanter-update status --json does not show the recovery")
    # The backup disk without the backup of r2-prep, as r7 finds it.
    guest "rm -rf $backup_disk_mount_guest/update-backup/$RECOVER_BACKUP $COPIES/$RECOVER_BACKUP.kpr" ||
        problems+=("the backup of r2-prep and its copy could not be removed")
    copies_snapshot || problems+=("the copies could not be listed")
    if [ ${#problems[@]} -gt 0 ]; then fail r2 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r2 PASS "${secs}s" "new appliance with a blank data disk and the backup disk: disks recover --from-backup restored the secrets, account, encrypted setting and volume of d2 onto the data disk in place, healthy (verified), nothing left of what it replaced, the passphrase nowhere"
}

# r3 (R7): on the appliance of r2, which now holds an account: a recovery
# from the export of r2-prep refused without --force (it names the account),
# refused with a wrong passphrase, nothing changed; with --force placed and
# verified, what it replaced kept on the data disk and named.
step_recover_forced() {
    if ! vm_alive; then record r3 SKIP - "needs the running appliance of r2"; return 1; fi
    local start=$SECONDS problems=() rc state id kept out
    guest 'cat >/root/r3.kpr' <"$RECOVER_EXPORT" || problems+=("the export could not be copied in")
    id=$(recover_field_of ID)
    rc=$(recover_run_on r3-refused --from-export /root/r3.kpr)
    { [ "$rc" = 1 ] && grep -qF 'this appliance holds user data of its own: its database holds an account other than the system account' "$OUT/r3-refused.status.txt"; } ||
        { problems+=("the recovery was not refused for the account of d2 (exit '$rc', see r3-refused.status.txt)"); recover_a3 r3-a3; }
    rc=$(RECOVER_PASS=$RECOVERY_PASSPHRASE recover_run_on r3-wrong --from-export /root/r3.kpr --force)
    { [ "$rc" = 1 ] && grep -qF 'the passphrase does not open the key wrapped in the recovery file' "$OUT/r3-wrong.status.txt"; } ||
        problems+=("the recovery was not refused for an earlier passphrase (exit '$rc', see r3-wrong.status.txt)")
    [ "$(recover_field_of ID)|$(recover_field_of STATE)" = "$id|verified" ] || problems+=("a refused recovery changed the recovery record")
    guest "! ls -d $MNT/recovery-stage-* 2>/dev/null | grep -q ." || problems+=("a refused recovery left its stage")
    rc=$(recover_run_on r3-forced --from-export /root/r3.kpr --force)
    state=$(wait_recover verified 1500)
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come up after the recovery with --force")
    guest /usr/libexec/kamerplanter/disks status >"$OUT/r3.status.txt" 2>&1
    [ "$rc" = 0 ] && [ "$state" = verified ] || problems+=("disks recover --force exited with '$rc', the recovery is '$state' (see r3-forced.status.txt)")
    grep -qF '  found     its database holds an account other than the system account; --force overwrites it' "$OUT/r3-forced.status.txt" ||
        problems+=("disks recover --force did not state what it overwrites (see r3-forced.status.txt)")
    kept=$(recover_field_of KEPT)
    [ "$(recover_field_of FORCED)|$(recover_field_of SOURCE)" = "1|export" ] && [ "$kept" = "$MNT/recovery-before-$(recover_field_of ID)" ] &&
        guest "test -d $kept/volumes/arangodb_data/_data && test -f $kept/etc/secrets.env" ||
        problems+=("what the recovery with --force replaced is not kept on the data disk and named (KEPT '$kept')")
    grep -qF "  what the recovery replaced is kept in $kept until UPDATE_BACKUP_KEEP_DAYS have passed" "$OUT/r3.status.txt" ||
        problems+=("disks status does not name what is kept (see r3.status.txt)")
    out=$(recovered_checks r3 "$MNT/etc/secrets.env")
    [ -z "$out" ] || problems+=("${out//$'\n'/; }")
    guest 'rm -f /root/r3.kpr' || true
    copies_snapshot || problems+=("the copies could not be listed")
    if [ ${#problems[@]} -gt 0 ]; then fail r3 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r3 PASS "$((SECONDS - start))s" "on an appliance with an account: refused without --force and with an earlier passphrase, nothing changed; with --force from the export placed and verified, what it replaced kept on the data disk and named in the status"
    stop_vm
}

# x2 (R4, R6): a new appliance without any extra disk, first boot; the
# export of r2-prep copied in; `disks recover --from-export FILE`: placed on
# the system disk, healthy, verified, the data of d2 back.
step_recover_export() {
    [ -f "$RECOVER_EXPORT" ] || { record x2 SKIP - "needs the export of r2-prep"; return 1; }
    reset_extras
    rm -f "$WORK/x2.qcow2"
    overlay_of "$DISK" "$WORK/x2.qcow2"
    start_vm x2 bios virtio-scsi virtio off "$WORK/x2.qcow2" || { record x2 FAIL - "qemu did not start"; return 1; }
    local secs problems=() rc state out
    secs=$(boot_up x2 "$FIRST_BOOT_TIMEOUT") || return 1
    guest 'cat >/root/x2.kpr' <"$RECOVER_EXPORT" || problems+=("the export could not be copied in")
    rc=$(recover_run_on x2-recover --from-export /root/x2.kpr)
    state=$(wait_recover verified 1500)
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come up after the recovery")
    guest /usr/libexec/kamerplanter/disks status >"$OUT/x2.status.txt" 2>&1
    [ "$rc" = 0 ] || { problems+=("disks recover exited with '$rc' (see x2-recover.status.txt)"); recover_a3 x2-a3; }
    [ "$state" = verified ] || problems+=("the recovery is '$state', not verified (see x2.status.txt)")
    [ "$(recover_field_of TARGET)|$(recover_field_of SOURCE)" = "system|export" ] ||
        problems+=("the recovery record does not say: onto the system disk, from an export")
    out=$(recovered_checks x2 /etc/kamerplanter/secrets.env)
    [ -z "$out" ] || problems+=("${out//$'\n'/; }")
    guest '! ls -d /var/lib/kamerplanter/recovery/* 2>/dev/null | grep -q .' ||
        problems+=("what the recovery replaced, or its stage, is left on the system disk")
    guest 'rm -f /root/x2.kpr' || true
    if [ ${#problems[@]} -gt 0 ]; then fail x2 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record x2 PASS "${secs}s" "new appliance without disks: disks recover --from-export restored the secrets, account, encrypted setting and volume of d2 onto the system disk, healthy (verified), nothing left of what it replaced"
    stop_vm
}

# x3 (case (b) of the plan of #232; E12, E21): the appliance of d3 booted
# without its data disk and without the backup disk, on an overlay of its
# system disk (the later steps find d3, the data disk and the backup disk
# unchanged): the data disk unit fails, the services stay stopped. `disks
# recover --from-export` is refused without --onto, before the passphrase;
# with --onto DISK, a blank disk: placed on the system disk past the lost
# disk, healthy, verified, the lost disk a former data disk; then DISK named
# by the recovery and the data moved onto it (E11), verified, the data of d2
# back. Rebooted with an overlay of the old data disk attached as well: no
# second kp-data, the old disk relabelled kp-data-former, the services up
# from DISK.
step_recover_lost() {
    [ -f "$RECOVER_EXPORT" ] && [ -f "$WORK/d3.qcow2" ] && [ -f "$(disk_file data)" ] ||
        { record x3 SKIP - "needs the appliance of d3, the data disk of d2 and the export of r2-prep"; return 1; }
    reset_extras
    blank_disk xnew 8G
    with_disk xnew
    rm -f "$WORK/x3.qcow2" "$WORK/x3-old.qcow2"
    qemu-img create -q -f qcow2 -F qcow2 -b "$PWD/$WORK/d3.qcow2" "$WORK/x3.qcow2"
    start_vm x3 bios virtio-scsi virtio off "$WORK/x3.qcow2" || { record x3 FAIL - "qemu did not start"; return 1; }
    local start=$SECONDS state problems=() rc lost new_uuid out
    until state=$(guest systemctl show -P ActiveState kamerplanter-data-disk.service 2>/dev/null) &&
        { [ "$state" = failed ] || [ "$state" = active ]; } && settled ||
        ((SECONDS - start > REBOOT_TIMEOUT)); do sleep 5; done
    { [ "$state" = failed ] && stopped_services; } ||
        { fail x3 "without its data disk the disk service is '$state', or services run"; return 1; }
    lost=$(data_uuid)
    guest 'cat >/root/x3.kpr' <"$RECOVER_EXPORT" || problems+=("the export could not be copied in")
    rc=$(recover_run_on x3-refused --from-export /root/x3.kpr)
    { [ "$rc" = 1 ] && grep -qF 'the data disk is set up but not in place' "$OUT/x3-refused.status.txt" &&
        ! grep -qF 'opening the key' "$OUT/x3-refused.status.txt"; } ||
        problems+=("the recovery without --onto was not refused before the passphrase (exit '$rc', see x3-refused.status.txt)")
    rc=$(recover_run_on x3-recover --from-export /root/x3.kpr --onto "$(by_id xnew)")
    state=$(wait_recover verified 1500)
    [ "$rc" = 0 ] && [ "$state" = verified ] ||
        problems+=("disks recover --onto exited with '$rc', the recovery is '$state' (see x3-recover.status.txt)")
    grep -qF "  past      the data disk kp-data ($lost), set up and not in place: it is not written to" "$OUT/x3-recover.status.txt" ||
        problems+=("disks recover did not state the lost disk (see x3-recover.status.txt)")
    # The move onto DISK that the recovery hands over to (E11).
    local waited=0
    until out=$(guest '. /usr/lib/kamerplanter/env.sh; data_disk_move_field STATE') && [ "$out" = verified ] || ((waited >= 1500)); do
        sleep 10
        waited=$((waited + 10))
    done
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not come up after the recovery and the move")
    guest /usr/libexec/kamerplanter/disks status >"$OUT/x3.status.txt" 2>&1
    [ "$out" = verified ] || problems+=("the move onto the new disk is '$out', not verified (see x3.status.txt)")
    new_uuid=$(data_uuid)
    { [ -n "$new_uuid" ] && [ "$new_uuid" != "$lost" ]; } || problems+=("the data disk recorded is '$new_uuid', not the new disk")
    [ "$(recover_field_of TARGET)|$(recover_field_of ONTO)|$(recover_field_of LOST_UUID)" = "system|$(by_id xnew)|$lost" ] &&
        [ -n "$(recover_field_of HANDED)" ] ||
        problems+=("the recovery record does not say: onto the system disk, then the new disk, past the lost disk, handed over")
    guest "grep -q '^$lost former ' /var/lib/kamerplanter/disks/former-disks" ||
        problems+=("the lost disk is not a former data disk (see x3.status.txt)")
    guest 'test ! -e /var/lib/kamerplanter/disks/recover-from.env && test ! -e /var/lib/kamerplanter/disks/keys/recover-from.key' ||
        problems+=("the record or the key of the lost disk is left on the system disk")
    [ "$(guest 'kamerplanter-update status --json | jq -r .dataRecovery.lostDisk' 2>&1)" = "$lost" ] ||
        problems+=("kamerplanter-update status --json does not name the lost disk")
    out=$(recovered_checks x3 "$MNT/etc/secrets.env")
    [ -z "$out" ] || problems+=("${out//$'\n'/; }")
    guest 'rm -f /root/x3.kpr' || true
    if [ ${#problems[@]} -gt 0 ]; then fail x3 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record x3 PASS "$((SECONDS - start))s" "without its data disk (services stopped): refused without --onto; disks recover --from-export --onto DISK restored the secrets, account, encrypted setting and volume of d2 onto the system disk, verified, the lost disk a former data disk; DISK then named and the data moved onto it, verified"
    stop_vm
    # The old data disk back (an overlay of it): no second kp-data.
    qemu-img create -q -f qcow2 -F qcow2 -b "$(disk_file data)" "$WORK/x3-old.qcow2"
    reset_extras
    with_disk xnew
    VM_DISKS+=("${SERIAL[data]} $PWD/$WORK/x3-old.qcow2")
    start_vm x3-back bios virtio-scsi virtio off "$WORK/x3.qcow2" || { record x3-back FAIL - "qemu did not start"; return 1; }
    local secs
    secs=$(boot_up x3-back "$REBOOT_TIMEOUT") || return 1
    problems=()
    [ "$(guest systemctl show -P ActiveState kamerplanter-data-disk.service)" = active ] ||
        problems+=("the disk service did not start with the old disk attached")
    [ "$(label_of data)" = kp-data-former ] || problems+=("the old disk is labelled '$(label_of data)', not kp-data-former")
    [ "$(data_uuid)" = "$new_uuid" ] || problems+=("the data disk recorded is not the new disk any more")
    guest "grep -q '^$lost former .* done\$' /var/lib/kamerplanter/disks/former-disks" ||
        problems+=("former-disks does not record the old disk as relabelled")
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] || problems+=("the services do not run on the secrets of d2")
    guest /usr/libexec/kamerplanter/disks status >"$OUT/x3-back.status.txt" 2>&1
    if [ ${#problems[@]} -gt 0 ]; then fail x3-back "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record x3-back PASS "${secs}s" "the old data disk attached again: relabelled kp-data-former, not taken for a second kp-data; the services up from the new disk on the secrets of d2"
    stop_vm
    rm -f "$WORK/x3.qcow2" "$WORK/x3-old.qcow2" "$(disk_file xnew)"
}

# r7: a release before the copies (the variant pre-recovery: the scripts of
# develop at e6da0c6, before #239, which vm-tests.yml fetches) on the disks
# of r1, as a fresh appliance with both disks named: it adopts the data disk,
# accepts the backup disk with recovery/ at its top, runs its guard and its
# cleanup, and leaves recovery/ and the backup of r1 as they are (§7 of the
# plan of #232).
PRE_RECOVERY_IMAGE=localhost/kamerplanter-appliance:test-pre-recovery
R7_OLD_BACKUP=sha256:$(printf '4%.0s' {1..64})
step_recovery_older() {
    [ -f "$WORK/recovery.sums" ] && [ -f "$(disk_file backup)" ] || { record r7 SKIP - "needs the disks of r1"; return 1; }
    local context=$WORK/pre-recovery secs start=$SECONDS problems=() status
    [ -f "$context/rootfs/usr/libexec/kamerplanter/disks" ] || {
        record r7 FAIL - "the scripts of the release before the copies are not in $context/rootfs (the workflow vm-tests.yml fetches them)"
        return 1
    }
    podman build --quiet -t "$PRE_RECOVERY_IMAGE" --build-arg BASE="$BASE" --build-arg VERSION=1.2.0 \
        -f tests/boot/variants/pre-recovery.Containerfile "$context" >/dev/null ||
        { record r7 FAIL - "build of the variant pre-recovery failed"; return 1; }
    DISK_OUT=$WORK/pre-recovery.raw build/disk.sh "$PRE_RECOVERY_IMAGE" >"$OUT/r7.disk.log" 2>&1 ||
        { record r7 FAIL - "disk build of the variant pre-recovery failed, see r7.disk.log"; return 1; }
    rm -f "$WORK/r7.qcow2"
    overlay_of "$PWD/$WORK/pre-recovery.raw" "$WORK/r7.qcow2"
    reset_extras
    with_disk data
    with_disk backup
    named data
    VM_CREDENTIALS+=("kamerplanter.backup-disk $(by_id backup)")
    start_vm r7 bios virtio-scsi virtio off "$WORK/r7.qcow2" || { record r7 FAIL - "qemu did not start"; return 1; }
    secs=$(boot_up r7 "$FIRST_BOOT_TIMEOUT") || return 1
    health_done 1500 || problems+=("kamerplanter-update-health.service still runs after 1500s, or its state cannot be read")
    guest 'grep -qx pre-recovery /usr/share/kamerplanter/test-variant && ! grep -q recovery_record /usr/lib/kamerplanter/env.sh' ||
        problems+=("the release booted is not the variant pre-recovery")
    status=$(guest /usr/libexec/kamerplanter/disks status 2>&1)
    echo "$status" >"$OUT/r7.status.txt"
    grep -q '^backup disk: kp-backup, UUID .*, mounted at /var/mnt/kamerplanter-backup' <<<"$status" ||
        problems+=("the backup disk with recovery/ was not accepted (see r7.status.txt)")
    guest 'systemctl is-active -q kamerplanter-backup-disk.service && systemctl is-active -q kamerplanter-update-guard.service' ||
        problems+=("the backup disk service or the guard is not active")
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] || problems+=("secrets.env differs")
    # Its cleanup, at the run of the fetch unit (as d4-cleanup): an unrecorded
    # backup older than the period, put on the backup disk for it, goes; the
    # backup of r1 is younger and stays, and recovery/ is not looked at.
    guest "b=/var/mnt/kamerplanter-backup/update-backup/$R7_OLD_BACKUP && install -d -m 0700 \$b &&
        touch -d 2000-01-01T00:00:00Z \$b && systemctl start kamerplanter-update-fetch.service" >"$OUT/r7-fetch.status.txt" 2>&1 || true
    guest "! test -e /var/mnt/kamerplanter-backup/update-backup/$R7_OLD_BACKUP" ||
        problems+=("the cleanup of the release before the copies did not delete an old unrecorded backup (see r7-fetch.status.txt)")
    guest "! grep -q '\"event\":\"cleanup\",\"result\":\"error\"' /var/lib/kamerplanter/update/log.jsonl 2>/dev/null" ||
        problems+=("the cleanup of the release before the copies logged an error")
    guest "cd $COPIES && sha256sum -- *" >"$OUT/r7-copies.status.txt" 2>&1 || true
    cmp -s "$OUT/r7-copies.status.txt" "$WORK/recovery.sums" ||
        problems+=("recovery/ on the backup disk was changed by the release before the copies (see r7-copies.status.txt)")
    guest "test -d /var/mnt/kamerplanter-backup/update-backup/$RECOVERY_BACKUP" ||
        problems+=("the backup of r1 on the backup disk is gone")
    wait_up 120 >/dev/null || problems+=("the services did not keep running")
    if [ ${#problems[@]} -gt 0 ]; then fail r7 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record r7 PASS "$((SECONDS - start))s" "a release before the copies (pre-recovery, 1.2.0) on the disks of r1: backup disk with recovery/ accepted, data disk adopted with the same secrets, guard and cleanup ran, recovery/ and the backup of r1 left as they were"
    stop_vm
}

# --- switching the data disk to another disk (E17, E18) --------------------

# The fields of the switch record and the records it changes, as the disk
# service has them.
switch_field() { guest ". /usr/lib/kamerplanter/env.sh; data_disk_switch_field $1"; }
data_uuid() { guest ". /usr/lib/kamerplanter/env.sh; record_field UUID /var/lib/kamerplanter/disks/data.env"; }
label_of() { guest "blkid -c /dev/null -s LABEL -o value $(by_id "$1")"; }
# wait_switch STATE SECONDS: until the switch record says STATE; prints the
# state it says last.
wait_switch() {
    local state waited=0
    until state=$(switch_field STATE) && [ "$state" = "$1" ] || ((waited >= $2)); do
        sleep 10
        waited=$((waited + 10))
    done
    echo "$state"
}
# health_done SECONDS: waits until no health check runs. On every boot
# kamerplanter-update-health.service checks the services (it raises the
# marker, or decides a move or a switch) and may still run when the web UI
# and the API answer; a switch is refused while it runs (R2 of
# project/requirements/data-disk-switch.md). Fails when it still runs after
# SECONDS, or its state cannot be read.
health_done() {
    local state waited=0
    while true; do
        state=$(guest 'systemctl show -P ActiveState kamerplanter-update-health.service') || state=unread
        case $state in active | activating | deactivating | reloading | unread) ;; *) return 0 ;; esac
        ((waited < $1)) || return 1
        sleep 10
        waited=$((waited + 10))
    done
}
# switch_to ROLE NAME [ARG...]: disks move data onto the disk of ROLE (or
# onto the system disk for ROLE system) once no
# health check runs, the output in NAME.switch-log.txt; prints the exit
# status. Before it, a token is issued anew and kept as the token issued
# before: an access token lives 15 minutes (the backend's
# access_token_expire_minutes), less than a chain of switches takes, so the
# check after the switch proves the signing key kept, not the token's age.
switch_to() {
    local role=$1 name=$2 token target
    shift 2
    if [ "$role" = system ]; then target=system; else target=$(by_id "$role"); fi
    {
        health_done 1500 || echo "(the test: kamerplanter-update-health.service still runs after 1500s, or its state cannot be read)"
        token=$(login)
        if [ -n "$token" ]; then echo "$token" >"$WORK/token"; else echo "(the test: no token issued before the switch; the one of d2 is kept)"; fi
        guest "/usr/libexec/kamerplanter/disks move data $target $* </dev/null 2>&1; echo rc=\$?"
    } >"$OUT/$name.switch-log.txt" 2>&1
    sed -n 's/^rc=//p' "$OUT/$name.switch-log.txt" | tail -n1
}
# with_disks ROLE...: the disks of ROLE that exist, attached at the next start.
with_disks() {
    local role
    for role in "$@"; do if [ -f "$(disk_file "$role")" ]; then with_disk "$role"; fi; done
}
# The pre-update backup of d10, made by hand on the data disk with the
# checksums the update tool records, so that the switch takes it along (R6).
SWITCH_BACKUP=sha256:$(printf '1%.0s' {1..64})
fake_backup() {
    guest bash -s <<EOS
set -euo pipefail
. /usr/lib/kamerplanter/env.sh
b=$MNT/update-backup/$SWITCH_BACKUP
install -d -m 0700 $MNT/update-backup "\$b" "\$b/volumes"
echo d10 >"\$b/volumes/data"
read -r legacy full <<<"\$(backup_checksums both "\$b" .)"
install -d -m 0700 /var/lib/kamerplanter/update/backups
printf 'LOCATION=data-disk\nUUID=%s\nSHA256=%s\nSHA256_FULL=%s\nTAKEN=%s\nTO=%s\n' \
    "\$(record_field UUID /var/lib/kamerplanter/disks/data.env)" "\$legacy" "\$full" "\$(date -u +%FT%TZ)" "$SWITCH_BACKUP" \
    >/var/lib/kamerplanter/update/backups/$SWITCH_BACKUP
EOS
}
# switched_checks NAME ROLE FROM_ROLE: after a verified switch onto the disk
# of ROLE from that of FROM_ROLE, the problems found, one per line.
switched_checks() {
    local to from
    to=$(switch_field TO_UUID) from=$(switch_field FROM_UUID)
    [ -n "$to" ] && [ "$(data_uuid)" = "$to" ] || echo "data.env names $(data_uuid), not the new disk $to"
    guest "grep -qx 'DATA_DISK=$(by_id "$2")' /var/lib/kamerplanter/disks/naming.env" || echo "the naming does not name $(by_id "$2")"
    [ "$(label_of "$2")" = kp-data ] || echo "the new disk is labelled '$(label_of "$2")', not kp-data"
    [ "$(label_of "$3")" = kp-data-former ] || echo "the old disk is labelled '$(label_of "$3")', not kp-data-former"
    guest "grep -qi '^$from former .* done\$' /var/lib/kamerplanter/disks/former-disks" || echo "former-disks lacks the old disk $from, its label written"
    ! guest "grep -qi '^$to ' /var/lib/kamerplanter/disks/former-disks" || echo "former-disks lists the data disk $to"
    guest '! test -e /var/lib/kamerplanter/disks/switch-from.env && ! test -e /var/lib/kamerplanter/disks/keys/switch-from.key && ! test -e /var/lib/kamerplanter/disks/keys/switch.key' ||
        echo "the old disk's record or a key of the switch is left"
    [ -z "$(guest 'cat /var/lib/kamerplanter/disks/move-targets 2>/dev/null')" ] || echo "move-targets is not empty"
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] || echo "secrets.env differs"
    guest "test -e $VOLUME/WRITTEN_ON_D2" || echo "the volume lost its file"
    authorized "$(cat "$WORK/token")" || echo "the token issued before is refused"
    [ "$(marker)" = "$RELEASE" ] || echo "marker '$(marker)', not $RELEASE"
    [ "$(guest 'kamerplanter-update status --json | jq -r .dataDiskSwitch.state')" = verified ] ||
        echo "kamerplanter-update status does not say the switch is verified"
}

# d10: the data disk of d2 switched onto a blank disk while the appliance
# runs, a pre-update backup taken along and its record re-pointed (R6); the
# old disk labelled kp-data-former and kept; then a reboot with both disks.
step_switch() {
    [ -f "$WORK/d2.qcow2" ] && [ -f "$WORK/token" ] || { record d10 SKIP - "needs the appliance of d2"; return 1; }
    reset_extras
    with_disk data
    blank_disk next
    with_disk next
    start_vm d10 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d10 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state problems
    secs=$(boot_up d10 "$REBOOT_TIMEOUT") || return 1
    fake_backup >"$OUT/d10.backup.txt" 2>&1 || { fail d10 "the pre-update backup could not be made"; return 1; }
    rc=$(switch_to next d10)
    state=$(wait_switch verified 1500)
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d10.status.txt" 2>&1
    if [ "$rc" != 0 ] || [ "$state" != verified ]; then
        fail d10 "disks move data exited with '$rc', the switch is '$state', not verified"
        return 1
    fi
    problems=$(switched_checks d10 next data)
    local rec=/var/lib/kamerplanter/update/backups/$SWITCH_BACKUP
    guest ". /usr/lib/kamerplanter/env.sh; [ \"\$(record_field UUID $rec)\" = \"\$(data_disk_switch_field TO_UUID)\" ] &&
        [ \"\$(backup_checksums both $MNT/update-backup/$SWITCH_BACKUP .)\" = \"\$(record_field SHA256 $rec) \$(record_field SHA256_FULL $rec)\" ]" ||
        problems+=$'\n'"the pre-update backup is not on the new disk with its checksums, or its record does not name the new disk"
    problems=$(sed '/^$/d' <<<"$problems")
    if [ -n "$problems" ]; then fail d10 "${problems//$'\n'/; }"; return 1; fi
    placed_checks d10 moved || return 1
    record d10 PASS "$((SECONDS - start))s" "data disk switched onto blank $(by_id next) while running: healthy from it (verified), same secrets, token, volume data and marker; pre-update backup taken along with its checksums, its record re-pointed; old disk kp-data-former, in former-disks, unchanged otherwise; binds and labels in place"
    if ! secs=$(reboot_guest); then fail d10-reboot "no answer after the reboot with both disks"; return 1; fi
    problems=$(shutdown_problems)
    [ "$(data_uuid)" = "$(switch_field TO_UUID)" ] && guest "[ \"\$(findmnt -rnvo SOURCE -M $MNT)\" = \"\$(readlink -f $(by_id next))\" ]" ||
        problems+=$'\n'"the data disk mounted is not the new disk"
    guest 'systemctl is-active -q kamerplanter-data-disk.service' || problems+=$'\n'"the disk service is not active (two disks labelled kp-data?)"
    problems=$(sed '/^$/d' <<<"$problems")
    if [ -n "$problems" ]; then fail d10-reboot "${problems//$'\n'/; }"; return 1; fi
    record d10-reboot PASS "${secs}s" "reboot with the old and the new disk attached: the new disk mounted, the old one (kp-data-former) not counted, no stuck unmount"
    stop_vm
}

# d11: a switch whose health check fails (one service masked, a health check
# of 4 minutes) returns to the old disk (R4): the records name it again, the
# new disk is labelled kp-data-next and kept; the mask undone, the services
# run from the old disk.
step_fallback() {
    [ -f "$WORK/d2.qcow2" ] && [ -f "$(disk_file next)" ] || { record d11 SKIP - "needs the switch of d10"; return 1; }
    reset_extras
    with_disks data next
    blank_disk fall
    with_disk fall
    start_vm d11 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d11 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state problems=() from
    secs=$(boot_up d11 "$REBOOT_TIMEOUT") || return 1
    from=$(data_uuid)
    # The boot's own health check ends on the services as they are, before
    # one of them is stopped.
    health_done 1500 || { fail d11 "the health check of the boot still runs after 1500s"; return 1; }
    # Stopped before it is masked: a unit masked while it runs keeps running
    # without the dependencies of its unit file, so the restart of the disk
    # service would not stop it, and the copy is refused while it runs.
    guest "echo UPDATE_HEALTH_TIMEOUT=4 >>/etc/kamerplanter/kamerplanter.env &&
        systemctl mask --runtime --now kamerplanter-celery-beat.service &&
        ! systemctl is-active -q kamerplanter-celery-beat.service" >"$OUT/d11.mask.txt" 2>&1 ||
        { fail d11 "the health check could not be shortened or the service masked"; return 1; }
    rc=$(switch_to fall d11)
    state=$(wait_switch failed 1200)
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d11.status.txt" 2>&1
    # Undone whatever the result, so that the later steps start healthy.
    guest "systemctl unmask --runtime kamerplanter-celery-beat.service; sed -i '/^UPDATE_HEALTH_TIMEOUT=4\$/d' /etc/kamerplanter/kamerplanter.env;
        systemctl restart kamerplanter.target" >>"$OUT/d11.mask.txt" 2>&1
    [ "$rc" = 0 ] || problems+=("disks move data exited with '$rc' (the copy and the commit should succeed)")
    [ "$state" = failed ] || problems+=("the switch is '$state', not failed")
    switch_field REASON | grep -q celery-beat || problems+=("the reason '$(switch_field REASON)' does not name the masked service")
    [ "$(data_uuid)" = "$from" ] || problems+=("data.env does not name the old disk $from again")
    guest "grep -qx 'DATA_DISK=$(by_id next)' /var/lib/kamerplanter/disks/naming.env" || problems+=("the naming does not name the old disk again")
    guest "[ \"\$(findmnt -rnvo SOURCE -M $MNT)\" = \"\$(readlink -f $(by_id next))\" ]" || problems+=("the old disk is not mounted")
    [ "$(label_of fall)" = kp-data-next ] || problems+=("the new disk is labelled '$(label_of fall)', not kp-data-next")
    guest "grep -qi '^$(switch_field TO_UUID) target ' /var/lib/kamerplanter/disks/former-disks" || problems+=("former-disks lacks the new disk")
    guest '! test -e /var/lib/kamerplanter/disks/switch-from.env && ! test -e /var/lib/kamerplanter/disks/keys/switch.key' ||
        problems+=("the old disk's record or the key of the new disk is left")
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not run again once the mask was undone")
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] && authorized "$(cat "$WORK/token")" || problems+=("secrets or token differ after the return")
    if [ ${#problems[@]} -gt 0 ]; then fail d11 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record d11 PASS "$((SECONDS - start))s" "health check from the new disk failed (celery-beat masked, 4 minutes): returned to the old disk (failed), records and naming name it again, the new disk kp-data-next and in former-disks; mask undone, services up on the same secrets and token"
    stop_vm
}

# d12: the disk of the failed switch of d11 switched onto again, without
# --force: its move-id is this appliance's and that switch's (R8).
step_reuse() {
    [ -f "$WORK/d2.qcow2" ] && [ -f "$(disk_file fall)" ] || { record d12 SKIP - "needs the failed switch of d11"; return 1; }
    reset_extras
    with_disks data next fall
    start_vm d12 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d12 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state problems
    secs=$(boot_up d12 "$REBOOT_TIMEOUT") || return 1
    rc=$(switch_to fall d12)
    state=$(wait_switch verified 1500)
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d12.status.txt" 2>&1
    if [ "$rc" != 0 ] || [ "$state" != verified ]; then
        fail d12 "disks move data exited with '$rc', the switch is '$state', not verified"
        return 1
    fi
    problems=$(switched_checks d12 fall next)
    [ "$(label_of data)" = kp-data-former ] || problems+=$'\n'"the first data disk is labelled '$(label_of data)', not kp-data-former"
    problems=$(sed '/^$/d' <<<"$problems")
    if [ -n "$problems" ]; then fail d12 "${problems//$'\n'/; }"; return 1; fi
    record d12 PASS "$((SECONDS - start))s" "the disk of the failed switch taken again without --force (its move-id this appliance's and that switch's): verified, the disk before it kp-data-former, the disk of the failed switch no longer in former-disks"
}

# d15: switches refused before anything changes: onto the system disk with
# --key-file (it is never encrypted), onto the data disk in use, onto a path
# that is not by-id or by-uuid, and onto the former data disk without
# --force; the services run on.
step_refuse() {
    if ! vm_alive; then
        [ -f "$WORK/d2.qcow2" ] || { record d15 SKIP - "needs the appliance of d2"; return 1; }
        reset_extras
        with_disks data next fall
        start_vm d15 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d15 FAIL - "qemu did not start"; return 1; }
        boot_up d15 "$REBOOT_TIMEOUT" >/dev/null || return 1
    fi
    local before after problems=() current former out
    current=$(guest "sed -n 's|^DATA_DISK=/dev/disk/by-id/||p' /var/lib/kamerplanter/disks/naming.env")
    former=$(switch_field FROM_UUID)
    before=$(guest 'cd /var/lib/kamerplanter/disks && cat switch.env data.env naming.env former-disks 2>/dev/null | sha256sum')
    # refused ARGS TEXT: disks move data ARGS fails (1, or 2 for a path it
    # does not take) and says TEXT.
    refused() {
        out=$(guest "/usr/libexec/kamerplanter/disks move data $1 </dev/null 2>&1; echo rc=\$?")
        echo "$out" >>"$OUT/d15.refused.txt"
        grep -q '^rc=[12]$' <<<"$out" && grep -qF -- "$2" <<<"$out" || problems+=("move data $1: ${out//$'\n'/ }")
    }
    refused "system --key-file /dev/null" "the system disk is not encrypted by the appliance, so --key-file does not apply to it"
    refused "/dev/disk/by-id/$current" "is the data disk in use"
    refused /dev/vdb "not a /dev/disk/by-id/ or /dev/disk/by-uuid/ path"
    refused "/dev/disk/by-uuid/$former" "--force"
    after=$(guest 'cd /var/lib/kamerplanter/disks && cat switch.env data.env naming.env former-disks 2>/dev/null | sha256sum')
    [ -n "$before" ] && [ "$before" = "$after" ] || problems+=("a refused switch changed the records")
    wait_up 120 >/dev/null || problems+=("the services did not keep running")
    if [ ${#problems[@]} -gt 0 ]; then fail d15 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record d15 PASS - "refused, records unchanged, services up: onto the system disk with --key-file, onto the data disk in use, onto a device name, onto the former data disk without --force"
    stop_vm
}

# d14: an encrypted data disk (d7) switched onto a blank disk with a new key
# from --key-file: LUKS2 on the new disk, its key stored as the data disk's,
# the old key deleted, the old disk's header labelled kp-data-former.
step_luks_switch() {
    [ -f "$WORK/d7.qcow2" ] && [ -f "$(disk_file luks)" ] || { record d14 SKIP - "needs the encrypted appliance of d7"; return 1; }
    reset_extras
    with_disk luks
    blank_disk lnext
    with_disk lnext
    start_vm d14 bios virtio-scsi virtio off "$WORK/d7.qcow2" || { record d14 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state problems=() key old_sum
    secs=$(boot_up d14 "$REBOOT_TIMEOUT") || return 1
    key=$(head -c 64 /dev/urandom | base64 -w0)
    old_sum=$(guest 'sha256sum </var/lib/kamerplanter/disks/keys/data.key | cut -d" " -f1')
    # The key goes to the guest on stdin, never on a command line.
    printf '%s' "$key" | guest 'umask 077; cat >/run/d14.key' || { fail d14 "the key file could not be written"; return 1; }
    rc=$(switch_to lnext d14 --key-file /run/d14.key)
    guest 'rm -f /run/d14.key'
    state=$(wait_switch verified 1500)
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d14.status.txt" 2>&1
    if [ "$rc" != 0 ] || [ "$state" != verified ]; then
        fail d14 "disks move data exited with '$rc', the switch is '$state', not verified"
        return 1
    fi
    guest 'grep -qx ENCRYPTION=luks2 /var/lib/kamerplanter/disks/data.env' || problems+=("data.env lacks ENCRYPTION=luks2")
    guest "[ \"\$(findmnt -rnvo SOURCE -M $MNT)\" = /dev/mapper/kamerplanter-data ] && cryptsetup status kamerplanter-data | grep -qF \"\$(readlink -f $(by_id lnext))\"" ||
        problems+=("the new disk is not mounted from the mapper")
    [ "$(guest 'sha256sum </var/lib/kamerplanter/disks/keys/data.key | cut -d" " -f1')" = "$(printf '%s' "$key" | sha256sum | cut -d' ' -f1)" ] ||
        problems+=("the stored key is not the key given")
    guest '! test -e /var/lib/kamerplanter/disks/keys/switch-from.key && ! test -e /var/lib/kamerplanter/disks/keys/switch.key' ||
        problems+=("a key of the switch is left")
    [ "$(guest 'sha256sum </var/lib/kamerplanter/disks/keys/data.key | cut -d" " -f1')" != "$old_sum" ] || problems+=("data.key is still the old key")
    [ "$(label_of luks)" = kp-data-former ] || problems+=("the old disk's header is labelled '$(label_of luks)', not kp-data-former")
    [ "$(label_of lnext)" = kp-data ] || problems+=("the new disk's header is labelled '$(label_of lnext)', not kp-data")
    printf '%s' "$key" | guest "umask 077; cat >/run/d14-key; trap 'rm -f /run/d14-key' EXIT
        journalctl -b --no-pager -o cat | grep -qFf /run/d14-key || grep -rqFf /run/d14-key $MNT /var/log 2>/dev/null" &&
        problems+=("the key appears in the journal or on the disk")
    if [ ${#problems[@]} -gt 0 ]; then fail d14 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    placed_checks d14 moved || return 1
    record d14 PASS "$((SECONDS - start))s" "encrypted data disk switched onto blank $(by_id lnext) with --key-file: LUKS2 on it, mounted from the mapper, the key given stored as data.key, the old key and the switch keys gone, the old header kp-data-former, the key in neither journal nor disk"
    stop_vm
}

# d16: a verified switch, then a release that knows data disks but not the
# switch (the variant pre-switch) on the disks it left, both attached, its
# credential naming the new disk: the new disk adopted with its data, the old
# one (kp-data-former) not counted (spec/distribution-requirements/ E18; A1).
PRE_SWITCH_IMAGE=localhost/kamerplanter-appliance:test-pre-switch
step_older() {
    [ -f "$WORK/d2.qcow2" ] && [ -f "$WORK/token" ] || { record d16 SKIP - "needs the appliance of d2"; return 1; }
    local context=$WORK/pre-switch
    [ -f "$context/rootfs/usr/libexec/kamerplanter/disks" ] || {
        record d16 FAIL - "the scripts of the release before the switch are not in $context/rootfs (the workflow vm-tests.yml fetches them)"
        return 1
    }
    reset_extras
    with_disks data next fall
    blank_disk older
    with_disk older
    start_vm d16-switch bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d16 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state from_serial from_role role problems=()
    boot_up d16 "$REBOOT_TIMEOUT" >/dev/null || return 1
    # The disk mounted, by its serial: naming.env exists only once a disk was
    # named by `disks name` or a switch; d2 named its disk by a credential.
    from_serial=$(guest "d=\$(findmnt -rnvo SOURCE -M $MNT | head -n1); [ -n \"\$d\" ] || exit 0
        for l in /dev/disk/by-id/virtio-*; do [ \"\$(readlink -f \"\$l\")\" != \"\$d\" ] || echo \"\${l#/dev/disk/by-id/virtio-}\"; done | head -n1")
    from_role=''
    for role in "${!SERIAL[@]}"; do [ "${SERIAL[$role]}" != "$from_serial" ] || from_role=$role; done
    [ -n "$from_role" ] || { fail d16 "the data disk in use ($from_serial) is none of this script's disks"; return 1; }
    rc=$(switch_to older d16)
    state=$(wait_switch verified 1500)
    if [ "$rc" != 0 ] || [ "$state" != verified ]; then
        fail d16 "disks move data exited with '$rc', the switch is '$state', not verified"
        return 1
    fi
    stop_vm
    podman build --quiet -t "$PRE_SWITCH_IMAGE" --build-arg BASE="$BASE" --build-arg VERSION=1.2.0 \
        -f tests/boot/variants/pre-switch.Containerfile "$context" >/dev/null ||
        { record d16 FAIL - "build of the variant pre-switch failed"; return 1; }
    DISK_OUT=$WORK/pre-switch.raw build/disk.sh "$PRE_SWITCH_IMAGE" >"$OUT/d16.disk.log" 2>&1 ||
        { record d16 FAIL - "disk build of the variant pre-switch failed, see d16.disk.log"; return 1; }
    rm -f "$WORK/d16.qcow2"
    overlay_of "$PWD/$WORK/pre-switch.raw" "$WORK/d16.qcow2"
    reset_extras
    with_disk "$from_role"
    with_disk older
    named older
    start_vm d16 bios virtio-scsi virtio off "$WORK/d16.qcow2" || { record d16 FAIL - "qemu did not start"; return 1; }
    secs=$(boot_up d16 "$FIRST_BOOT_TIMEOUT") || return 1
    guest 'grep -qx pre-switch /usr/share/kamerplanter/test-variant && ! grep -qx data-disk-switch /usr/lib/kamerplanter/features' ||
        problems+=("the release booted is not the variant pre-switch")
    guest "journalctl -b -u kamerplanter-data-disk.service -o cat | grep -F adopted" >/dev/null || problems+=("the new disk was not adopted")
    [ "$(secrets_sum)" = "$(cat "$WORK/secrets.sum")" ] || problems+=("secrets.env differs")
    authorized "$(cat "$WORK/token")" || problems+=("the token issued before is refused")
    guest "test -e $VOLUME/WRITTEN_ON_D2" || problems+=("the volume lost its file")
    [ "$(label_of "$from_role")" = kp-data-former ] || problems+=("the old disk is labelled '$(label_of "$from_role")', not kp-data-former")
    if [ ${#problems[@]} -gt 0 ]; then fail d16 "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    placed_checks d16 || return 1
    record d16 PASS "$((SECONDS - start))s" "after a verified switch, the release before the switch (pre-switch, 1.2.0) with both disks attached adopted the new disk: same secrets, token and volume data; the old disk (kp-data-former) not counted"
    stop_vm
}

# --- switching the data disk back onto the system disk (#22 item B) --------

# system_checks NAME: after a verified switch onto the system disk, the
# problems found, one per line: no data disk set up, mounted or bound, the
# data, the pre-update backup and every deployment's /etc/kamerplanter on
# the system disk, the naming in the user file commented out, the labels as
# the policy wants them, the old disk kp-data-former.
system_checks() {
    guest "SUM=$(cat "$WORK/secrets.sum") BACKUP=$SWITCH_BACKUP OLD=$(by_id data) VOLUME=$VOLUME bash -s" <<'EOS' 2>&1
set -u
. /usr/lib/kamerplanter/env.sh
r=/var/lib/kamerplanter/disks
[ ! -e $r/data.env ] || echo "data.env is left"
! grep -q '^DATA_DISK' $r/naming.env 2>/dev/null || echo "naming.env still names a data disk"
[ ! -e $r/move.env ] || echo "move.env is left"
[ ! -e $r/switch-from.env ] || echo "switch-from.env is left"
! findmnt -rn /var/mnt/kamerplanter-data >/dev/null || echo "the old disk is still mounted"
for path in /etc/kamerplanter /var/lib/kamerplanter/pinned \
    /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data; do
    ! mountpoint -q "$path" || echo "$path is a mount point"
done
[ "$(sha256sum </etc/kamerplanter/secrets.env | cut -d' ' -f1)" = "$SUM" ] || echo "secrets.env on the system disk differs"
for d in /sysroot/ostree/deploy/*/deploy/*/etc/kamerplanter; do
    [ "$(sha256sum <"$d/secrets.env" 2>/dev/null | cut -d' ' -f1)" = "$SUM" ] || echo "$d has not the secrets in use"
done
[ -e "$VOLUME/WRITTEN_ON_D2" ] || echo "the volume lost its file"
grep -q '^# DATA_DISK=' /etc/kamerplanter/kamerplanter.env && ! grep -q '^[[:space:]]*DATA_DISK=' /etc/kamerplanter/kamerplanter.env ||
    echo "the naming in the user file is not commented out"
rec=/var/lib/kamerplanter/update/backups/$BACKUP
[ "$(record_field LOCATION "$rec")" = system-disk ] || echo "the record of the pre-update backup says $(record_field LOCATION "$rec"), not system-disk"
[ "$(backup_checksums both "$system_backup_base/$BACKUP" .)" = "$(record_field SHA256 "$rec") $(record_field SHA256_FULL "$rec")" ] ||
    echo "the pre-update backup on the system disk does not match its checksums"
relabel=$(restorecon -nRv /etc/kamerplanter /var/lib/kamerplanter/pinned \
    /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data 2>&1 |
    grep -v 'not reset as customized by admin')
[ -z "$relabel" ] || echo "labels differ from the policy: ${relabel//$'\n'/; }"
[ "$(stat -c %C "$VOLUME" | cut -d: -f3)" = container_file_t ] || echo "arangodb _data is not container_file_t"
[ "$(blkid -c /dev/null -s LABEL -o value "$OLD")" = kp-data-former ] || echo "the old disk is not labelled kp-data-former"
grep -qi "^$(data_disk_switch_field FROM_UUID) former .* done\$" $r/former-disks || echo "former-disks lacks the old disk, its label written"
/usr/libexec/kamerplanter/disks status | grep -qx 'data disk: not set up' || echo "disks status does not say no data disk is set up"
[ "$(kamerplanter-update status --json | jq -c '[.dataDisk, .dataDiskSwitch.state, .dataDiskSwitch.disk]')" = '[null,"verified","system"]' ] ||
    echo "kamerplanter-update status does not say the switch onto the system disk is verified"
EOS
}

# d13: the data disk of d2 switched back onto the system disk while the
# appliance runs (#22 item B, E17): a pre-update backup taken along to the
# system disk's backup place, a disk naming in the user file commented out,
# /etc/kamerplanter in every deployment; healthy from the system disk, the
# old disk kp-data-former; then a reboot with the old disk attached.
step_system() {
    [ -f "$WORK/d2.qcow2" ] && [ -f "$WORK/token" ] || { record d13 SKIP - "needs the appliance of d2"; return 1; }
    reset_extras
    with_disk data
    start_vm d13 bios virtio-scsi virtio off "$WORK/d2.qcow2" || { record d13 FAIL - "qemu did not start"; return 1; }
    local secs start=$SECONDS rc state problems
    boot_up d13 "$REBOOT_TIMEOUT" >/dev/null || return 1
    fake_backup >"$OUT/d13.backup.txt" 2>&1 || { fail d13 "the pre-update backup could not be made"; return 1; }
    # Ignored on the data disk; on the system disk it would name a disk.
    guest "echo DATA_DISK=$(by_id data) >>/etc/kamerplanter/kamerplanter.env" || { fail d13 "the user file could not be changed"; return 1; }
    rc=$(switch_to system d13)
    state=$(wait_switch verified 1500)
    guest /usr/libexec/kamerplanter/disks status >"$OUT/d13.status.txt" 2>&1
    if [ "$rc" != 0 ] || [ "$state" != verified ]; then
        fail d13 "disks move data system exited with '$rc', the switch is '$state', not verified"
        return 1
    fi
    wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail d13 "the services did not answer from the system disk"; return 1; }
    problems=$(system_checks)
    authorized "$(cat "$WORK/token")" || problems+=$'\n'"the token issued before is refused"
    [ "$(stored_secret)" = "token"$'\n'"$(cat "$WORK/sentinel")" ] || problems+=$'\n'"the encrypted setting cannot be read with the secrets on the system disk"
    local avcs
    avcs=$(new_avcs d13)
    [ -z "$avcs" ] || problems+=$'\n'"new SELinux denials: ${avcs//$'\n'/; }"
    problems=$(sed '/^$/d' <<<"$problems")
    if [ -n "$problems" ]; then fail d13 "${problems//$'\n'/; }"; return 1; fi
    record d13 PASS "$((SECONDS - start))s" "data disk switched back onto the system disk while running: healthy from it (verified), no data disk set up, mounted or bound; same secrets (also in every deployment), token, encrypted setting and volume data; pre-update backup in the system disk's backup place with its checksums; the user file's naming commented out; labels as the policy wants them, no new denial; old disk kp-data-former"
    if ! secs=$(reboot_guest); then fail d13-reboot "no answer after the reboot with the old disk attached"; return 1; fi
    problems=$(shutdown_problems)
    problems+=$'\n'$(system_checks)
    guest 'systemctl is-active -q kamerplanter-data-disk.service' || problems+=$'\n'"the disk service is not active"
    [[ $(guest systemctl show kamerplanter-update-apply.timer -p TimersCalendar --value) == *04:44:00* ]] ||
        problems+=$'\n'"the maintenance window is not that of the user file now on the system disk (04:44)"
    authorized "$(cat "$WORK/token")" || problems+=$'\n'"the token issued before is refused after the reboot"
    problems=$(sed '/^$/d' <<<"$problems")
    if [ -n "$problems" ]; then fail d13-reboot "${problems//$'\n'/; }"; return 1; fi
    record d13-reboot PASS "${secs}s" "reboot with the old disk (kp-data-former) attached: the services run from the system disk, nothing mounted or bound, the window 04:44 from the user file there, no stuck unmount"
}

# d16-system: on the running VM of d13, the scripts of the release before
# the switch (disks, kamerplanter-update, env.sh, features, as the variant
# pre-switch has them) bound over this release's, and the disk service and
# the services restarted: a release that knows data disks but not the
# switch finds no data disk set up or named, and runs on the data on the
# system disk with the old disk (kp-data-former) attached (A1, E18). The
# binds are made the way a test can, not the way a rollback runs: no SELinux
# check here, d13 made it.
step_system_older() {
    vm_alive || { record d16-system SKIP - "needs the running VM of d13"; return 1; }
    local context=$WORK/pre-switch/rootfs f problems=() start=$SECONDS
    for f in usr/libexec/kamerplanter/disks usr/bin/kamerplanter-update usr/lib/kamerplanter/env.sh usr/lib/kamerplanter/features; do
        [ -f "$context/$f" ] || { record d16-system FAIL - "the scripts of the release before the switch are not in $context (the workflow vm-tests.yml fetches them)"; return 1; }
        guest "install -d -m 0755 /run/pre-switch && cat >/run/pre-switch/${f##*/} && chmod --reference=/$f /run/pre-switch/${f##*/} &&
            chcon --reference=/$f /run/pre-switch/${f##*/} && mount --bind /run/pre-switch/${f##*/} /$f" <"$context/$f" ||
            { fail d16-system "/$f could not be replaced by the release before the switch"; return 1; }
    done
    guest 'systemctl restart kamerplanter-data-disk.service; systemctl restart kamerplanter.target' >"$OUT/d16-system.restart.txt" 2>&1
    wait_up "$REBOOT_TIMEOUT" >/dev/null || problems+=("the services did not answer under the release before the switch")
    guest '! grep -qx data-disk-switch /usr/lib/kamerplanter/features' || problems+=("the features file is not that of the release before the switch")
    guest 'journalctl -u kamerplanter-data-disk.service -o cat -n 20 | grep -qx "no data disk is set up or named"' ||
        problems+=("the disk service of the release before the switch did not find that no data disk is set up or named")
    guest '/usr/libexec/kamerplanter/disks status' >"$OUT/d16-system.status.txt" 2>&1
    grep -qx 'data disk: not set up' "$OUT/d16-system.status.txt" || problems+=("its disks status does not say no data disk is set up")
    guest 'systemctl is-active -q kamerplanter-data-disk.service && ! findmnt -rn /var/mnt/kamerplanter-data >/dev/null && ! mountpoint -q /etc/kamerplanter' ||
        problems+=("a data disk is in place, or the disk service failed")
    [ "$(guest 'sha256sum </etc/kamerplanter/secrets.env | cut -d" " -f1')" = "$(cat "$WORK/secrets.sum")" ] || problems+=("secrets.env differs")
    authorized "$(cat "$WORK/token")" || problems+=("the token issued before is refused")
    guest "test -e $VOLUME/WRITTEN_ON_D2" || problems+=("the volume lost its file")
    [ "$(label_of data)" = kp-data-former ] || problems+=("the old disk is labelled '$(label_of data)', not kp-data-former")
    guest 'kamerplanter-update status --json | jq -e ".dataDisk == null"' >/dev/null || problems+=("its kamerplanter-update status does not run, or sees a data disk")
    if [ ${#problems[@]} -gt 0 ]; then fail d16-system "$(IFS=';'; echo "${problems[*]}")"; return 1; fi
    record d16-system PASS "$((SECONDS - start))s" "after a verified switch onto the system disk, the scripts of the release before the switch (disks, kamerplanter-update, env.sh, features): no data disk set up or named, services up on the same secrets, token and volume data, the old disk (kp-data-former) not used"
    stop_vm
}

kill_vm 2>/dev/null
: >"$RESULTS"
steps=("$@")
[ ${#steps[@]} -gt 0 ] || steps=(build none first-reuse move data replace missing downgrade luks luks-switch backup recovery export
    recover-prep recover recover-forced recover-export recover-lost recovery-older retire
    switch fallback reuse refuse older system system-older)
for step in "${steps[@]}"; do
    # Only first-reuse, move, refuse, system-older and recover-forced continue
    # on the VM a step before left running.
    case $step in move | first-reuse | refuse | system-older | recover-forced) ;; *) if vm_alive; then stop_vm; fi ;; esac
    "step_${step//-/_}"
    rc=$?
    [ "$rc" = 0 ] && continue
    kill_vm 2>/dev/null
    # build and data are needed by every later step.
    if [ "$step" = build ] || [ "$step" = data ]; then break; fi
done
kill_vm 2>/dev/null
# The private key is left out so that it is never world-readable, not even
# briefly (see tests/boot/run.sh).
find "$OUT" "$WORK" ! -path "$KEY" -exec chmod a+rX {} +
chmod 600 "$KEY"
echo
column -t -s $'\t' "$RESULTS"
grep -q FAIL "$RESULTS" && exit 1
exit 0
