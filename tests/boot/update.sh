#!/usr/bin/env bash
# Update and rollback tests (spec/update-and-rollback/). Runs inside the tool
# container (see build/in-tools.sh), after `task image:build`.
#
# The appliance under test is installed from a disk built the way a release
# builds it: the system image is pushed, signed, into a registry, and the disk
# is written from the pushed image with that registry as update source. Here
# the registry runs locally as registry.test:5000, reachable from the guest
# through QEMU's host address, and a key generated for the run signs.
#
#   tests/boot/update.sh [step ...]   (default: all steps)
#
# shellcheck disable=SC2329
# SC2329: the step_* functions are dispatched by name at the bottom.
set -uo pipefail

# The directory first: run.sh resolves DISK, which comes out empty for a
# path below a missing directory, and build/disk.sh then writes the
# development build's disk instead (.build/disk.raw).
mkdir -p .build/update
export DISK=$PWD/.build/update/disk.raw
# shellcheck source=/dev/null
source "$(dirname "$0")/run.sh"
DISK=$PWD/.build/update/disk.raw
RESULTS=$OUT/update-results.tsv

BASE=${IMAGE_REF:-localhost/kamerplanter-appliance:poc}
WORK=.build/update
REGISTRY=registry.test:5000
CHANNEL=$REGISTRY/kamerplanter-appliance:stable
# Pulled through Google's Docker Hub mirror: CI runners hit the anonymous
# Docker Hub pull limit. Same digest as docker.io/library/registry:3.
REGISTRY_IMAGE=mirror.gcr.io/library/registry:3@sha256:82f6ff4a7f982960c8aa51617fea3aabc485df6e55cce80d22deb1de36f1bc3c
# A healthy release passes in about 2 minutes; the budget leaves room
# for a slow host and bounds how long u5 and u6 wait for a broken one.
HEALTH_MINUTES=${HEALTH_MINUTES:-5}
# With a data disk the volume is bound from it onto the same path
# (data_disk_places in image/rootfs/usr/lib/kamerplanter/env.sh), so this path
# and the one in the broken variant hold with and without one.
VOLUME=/var/lib/containers/storage/volumes/arangodb_data/_data

mkdir -p "$WORK"

# The registry, its signature attachments and its name, on the tool side.
setup_tools() {
    grep -q ' registry.test$' /etc/hosts || echo '127.0.0.1 registry.test' >>/etc/hosts
    mkdir -p /etc/containers/registries.conf.d /etc/containers/registries.d
    printf '[[registry]]\nlocation = "%s"\ninsecure = true\n' "$REGISTRY" \
        >/etc/containers/registries.conf.d/50-update-test.conf
    printf 'docker:\n  %s/kamerplanter-appliance:\n    use-sigstore-attachments: true\n' "$REGISTRY" \
        >/etc/containers/registries.d/update-test.yaml
    local key
    for key in trusted other; do
        [ -f "$WORK/$key.pub" ] && continue
        printf 'test-%s\n' "$key" >"$WORK/$key.pass"
        skopeo generate-sigstore-key --output-prefix "$WORK/$key" --passphrase-file "$WORK/$key.pass" >/dev/null
    done
}

registry_up() {
    podman container exists update-registry && return 0
    mkdir -p "$WORK/registry"
    podman run -d --rm --name update-registry --network host \
        -e REGISTRY_HTTP_ADDR=127.0.0.1:5000 -v "$PWD/$WORK/registry":/var/lib/registry \
        "$REGISTRY_IMAGE" >/dev/null
    for _ in $(seq 30); do curl -sf "http://$REGISTRY/v2/" >/dev/null && return 0; sleep 1; done
    echo "registry did not start" >&2
    return 1
}

registry_down() { podman stop -t 5 update-registry >/dev/null 2>&1 || true; }

# publish <local image> <key>: push signed as the release channel; prints the
# digest. The image goes through an OCI layout first, as in the release
# workflow: layers that local storage cannot reproduce byte for byte cannot be
# signed on the way out of it, but they can once they are files.
publish() {
    rm -rf "$WORK/oci"
    podman push --quiet --remove-signatures "$1" "oci:$WORK/oci" >/dev/null || return 1
    skopeo copy --quiet --dest-tls-verify=false \
        --sign-by-sigstore-private-key "$WORK/$2.private" --sign-passphrase-file "$WORK/$2.pass" \
        --digestfile "$WORK/digest" "oci:$WORK/oci" "docker://$CHANNEL" >/dev/null || return 1
    cat "$WORK/digest"
}

# Release versions of the variants. The image under test is a development
# build, which any release may follow; between releases only a newer one may
# (spec A4): wrong is newer than next, so that only its signature stops it,
# and old is older than next.
declare -A VARIANT_VERSION=([next]=1.1.0 [wrong]=1.2.0 [broken]=1.3.0 [old]=1.0.0)

declare -A BUILT=()
build_variant() {
    BUILT[$1]=1
    podman build --quiet -t "localhost/kamerplanter-appliance:test-$1" \
        --build-arg BASE="$BASE" --build-arg VARIANT="$1" --build-arg VERSION="${VARIANT_VERSION[$1]}" \
        tests/boot/variants >/dev/null
}

# need_variant <variant>: builds it unless this run already did (in the
# window step), so that a step run without the window step, as in a CI job of
# `install auto` or `install uefi`, never takes a variant left over from an
# earlier run on another image.
need_variant() { [ -n "${BUILT[$1]-}" ] || build_variant "$1"; }

# The guest reaches the registry under the same name, trusts the run's key
# for it, and gets a short health budget and an immediate window spread.
prepare_guest() {
    guest "grep -q ' registry.test\$' /etc/hosts || echo '10.0.2.2 registry.test' >>/etc/hosts
        mkdir -p /etc/containers/registries.conf.d /etc/containers/registries.d /etc/kamerplanter-test \
            /etc/systemd/system/kamerplanter-update-apply.timer.d
        printf '[[registry]]\nlocation = \"$REGISTRY\"\ninsecure = true\n' >/etc/containers/registries.conf.d/50-update-test.conf
        printf 'docker:\n  $REGISTRY/kamerplanter-appliance:\n    use-sigstore-attachments: true\n' >/etc/containers/registries.d/update-test.yaml
        printf '[Timer]\nRandomizedDelaySec=0\n' >/etc/systemd/system/kamerplanter-update-apply.timer.d/90-test.conf
        echo UPDATE_HEALTH_TIMEOUT=$HEALTH_MINUTES >>/etc/kamerplanter/kamerplanter.env"
    guest "cat >/etc/kamerplanter-test/trusted.pub" <"$WORK/trusted.pub"
    guest "jq '.transports.docker[\"$REGISTRY/kamerplanter-appliance\"] = [{type: \"sigstoreSigned\",
        keyPath: \"/etc/kamerplanter-test/trusted.pub\", signedIdentity: {type: \"matchRepository\"}}]' \
        /usr/share/containers/policy.json >/etc/containers/policy.json && systemctl daemon-reload"
}

booted_digest() { guest "bootc status --format=json | jq -r .status.booted.image.imageDigest"; }
boot_id() { guest cat /proc/sys/kernel/random/boot_id 2>/dev/null; }
last_event() { guest "tail -n1 /var/lib/kamerplanter/update/log.jsonl"; }
has_event() { guest "grep -F '\"event\":\"$1\"' /var/lib/kamerplanter/update/log.jsonl | grep -qF '$2'"; }

# wait_reboot <boot id> <timeout>: until the guest runs with another boot id.
# An empty boot id (it could not be read) fails at once: every id would
# differ from it, also that of the boot still running (#110).
wait_reboot() {
    local start=$SECONDS id
    [ -n "$1" ] || return 1
    while ((SECONDS - start < $2)); do
        id=$(boot_id) && [ -n "$id" ] && [ "$id" != "$1" ] && { echo "$id"; return 0; }
        vm_alive || return 2
        sleep 10
    done
    return 1
}

# Until no update is being checked any more (health decided, or rollback done).
wait_decided() {
    local start=$SECONDS
    while ((SECONDS - start < $1)); do
        guest test ! -e /var/lib/kamerplanter/update/pending 2>/dev/null &&
            guest systemctl is-active -q kamerplanter-update-guard.service 2>/dev/null &&
            ! guest systemctl is-active -q kamerplanter-update-health.service 2>/dev/null &&
            return 0
        vm_alive || return 2
        sleep 10
    done
    return 1
}

fail() { diagnose "$1"; guest "cat /var/lib/kamerplanter/update/log.jsonl" >"$OUT/$1.update-log.txt" 2>&1; record "$1" FAIL - "$2"; }

# Push the image under test, build a disk from the pushed image, and boot it
# the first time without any network: every container image has to come
# with the disk.
step_install() {
    setup_tools
    # A fresh registry for every installation.
    podman rm --force update-registry >/dev/null 2>&1
    rm -rf "$WORK/registry"
    registry_up || { record u1 FAIL - "registry did not start"; return 1; }
    local digest
    digest=$(publish "$BASE" trusted) || { record u1 FAIL - "push of $BASE failed"; return 1; }
    podman pull --quiet "$REGISTRY/kamerplanter-appliance@$digest" >/dev/null
    echo "$digest" >"$WORK/base.digest"
    DISK_OUT=$DISK build/disk.sh "$REGISTRY/kamerplanter-appliance@$digest" "$CHANNEL" >"$OUT/u1.disk.log" 2>&1 ||
        { record u1 FAIL - "disk build failed, see u1.disk.log"; return 1; }
    new_overlay "$OUT/u1.qcow2"
    start_vm u1 bios virtio-scsi virtio off "$OUT/u1.qcow2"
    local secs
    if ! secs=$(wait_up "$FIRST_BOOT_TIMEOUT"); then
        fail u1 "first boot without network did not reach web UI and API"
        return 1
    fi
    record u1 PASS "${secs}s" "first boot without network; bound container images came with the disk (B4)"
    local source booted masked
    source=$(guest "bootc status --format=json | jq -r .spec.image.image")
    booted=$(booted_digest)
    masked=$(guest systemctl is-enabled bootc-fetch-apply-updates.timer 2>/dev/null)
    if [ "$source" = "$CHANNEL" ] && [ "$booted" = "$digest" ] && [ "$masked" = masked ] &&
        has_event install ok; then
        record u1-source PASS - "source $source, booted the pushed digest, bootc timer masked, install recorded (A2)"
    else
        fail u1-source "source=$source booted=$booted pushed=$digest bootc timer=$masked"
    fi
    stop_vm
}

# A healthy release is fetched, staged and activated in the maintenance
# window; the registry is gone before the window, so the new version starts
# from what was staged.
step_window() {
    [ -f "$OUT/u1.qcow2" ] || { record u2 SKIP - "needs the disk of the install step"; return 1; }
    registry_up
    vm_alive || start_vm u2 bios virtio-scsi virtio on "$OUT/u1.qcow2"
    wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail u2 "appliance did not come up"; return 1; }
    prepare_guest
    guest "touch $VOLUME/WRITTEN_BEFORE_UPDATE"
    local variant
    for variant in next wrong broken old; do
        build_variant "$variant" || { record u2 FAIL - "build of variant $variant failed"; return 1; }
    done
    local next
    next=$(publish localhost/kamerplanter-appliance:test-next trusted) || { record u2 FAIL - "push failed"; return 1; }
    echo "$next" >"$WORK/next.digest"
    guest kamerplanter-update fetch >"$OUT/u2.fetch.txt" 2>&1 || { fail u2 "fetch failed"; return 1; }
    [ "$(guest "bootc status --format=json | jq -r .status.staged.image.imageDigest")" = "$next" ] ||
        { fail u2 "the new release was not staged"; return 1; }
    registry_down
    local window id
    # Four minutes: /boot goes unused for longer than the 120-second idle
    # timeout of its automount before the window reboots (#39).
    window=$(guest "date -d '+4 min' +%H:%M")
    guest "echo UPDATE_WINDOW=$window >>/etc/kamerplanter/kamerplanter.env && systemctl daemon-reload"
    mount_state u2 "staged, window at $window"
    guest kamerplanter-update status >"$OUT/u2.status-before.txt" 2>&1
    id=$(boot_id) && [ -n "$id" ] || { fail u2 "the boot id could not be read before the window at $window"; return 1; }
    wait_reboot "$id" 600 >/dev/null || { fail u2 "no reboot within the window at $window"; return 1; }
    wait_decided 1800 || { fail u2 "the health check did not decide"; return 1; }
    if [ "$(booted_digest)" = "$next" ] && has_event health ok &&
        guest test -d "/var/lib/kamerplanter/update/backup/$(cat "$WORK/base.digest")"; then
        record u2 PASS - "staged release activated in the window at $window without registry, healthy, data backed up (B4, C1, C3, C4, D2)"
    else
        fail u2 "not running the new release healthy after the window: $(last_event)"
    fi
    guest kamerplanter-update status >"$OUT/u2.status-after.txt" 2>&1
    # The guard of the next update reads the features of the release it
    # would roll back to from that deployment's tree (backup locations, D8).
    local features
    # shellcheck disable=SC2016 # expands in the guest
    features=$(guest 'root=$(bootc status --format=json | jq -r ".status.rollback.ostree | \"/sysroot/ostree/deploy/\(.stateroot)/deploy/\(.checksum).\(.deploySerial)\"")
        echo "$root"; grep -x backup-locations "$root/usr/lib/kamerplanter/features"' 2>&1)
    if [ "$(guest "bootc status --format=json | jq -r '.status.rollback.ostree.checksum // empty'")" = "" ]; then
        record u2-features SKIP - "no rollback deployment: needs the healthy update of the window step"
    elif [ "$(tail -n1 <<<"$features")" = backup-locations ]; then
        record u2-features PASS - "the rollback deployment's features file is readable under /sysroot ($(head -n1 <<<"$features"))"
    else
        record u2-features FAIL - "the rollback deployment's features file is not readable: ${features//$'\n'/; }"
    fi
}

# A release signed with another key is not staged.
step_signature() {
    registry_up
    local wrong before
    before=$(booted_digest)
    wrong=$(publish localhost/kamerplanter-appliance:test-wrong other) || { record u3 FAIL - "push failed"; return 1; }
    if guest kamerplanter-update fetch >"$OUT/u3.fetch.txt" 2>&1; then
        fail u3 "fetch of a release signed with another key succeeded"
    elif [ "$(guest "bootc status --format=json | jq -r '.status.staged.image.imageDigest // empty'")" = "$wrong" ]; then
        fail u3 "the release signed with another key was staged"
    elif [ "$(booted_digest)" = "$before" ] && has_event fetch error; then
        record u3 PASS - "release signed with another key rejected and recorded (B3, E5)"
    else
        fail u3 "unexpected state: $(last_event)"
    fi
}

# A correctly signed release older than the running one is not staged.
step_forward() {
    local next
    next=$(cat "$WORK/next.digest")
    if [ "$(booted_digest)" != "$next" ]; then
        record u3-forward SKIP - "needs the healthy update of the window step"
        return 0
    fi
    registry_up
    publish localhost/kamerplanter-appliance:test-old trusted >/dev/null || { record u3-forward FAIL - "push failed"; return 1; }
    if guest kamerplanter-update fetch >"$OUT/u3-forward.fetch.txt" 2>&1; then
        fail u3-forward "fetch of an older release succeeded"
    elif [ -n "$(guest "bootc status --format=json | jq -r '.status.staged.image.imageDigest // empty'")" ]; then
        fail u3-forward "the older release was staged"
    elif [ "$(booted_digest)" = "$next" ] && has_event fetch "not newer than the running"; then
        record u3-forward PASS - "signed release older than the running one refused and recorded (A4)"
    else
        fail u3-forward "unexpected state: $(last_event)"
    fi
}

# Manual return to the previous version restores the data from before the
# update, and the release left is never applied again.
step_manual() {
    local id base next
    base=$(cat "$WORK/base.digest")
    next=$(cat "$WORK/next.digest")
    # Starts from the healthy update of the window step: next running, base
    # the previous version.
    if [ "$(booted_digest)" != "$next" ] ||
        [ "$(guest "bootc status --format=json | jq -r '.status.rollback.image.imageDigest // empty'")" != "$base" ]; then
        record u4 SKIP - "needs the healthy update of the window step"
        return 0
    fi
    guest "touch $VOLUME/WRITTEN_AFTER_UPDATE"
    id=$(boot_id) && [ -n "$id" ] || { fail u4 "the boot id could not be read before the rollback command"; return 1; }
    guest "kamerplanter-update rollback </dev/null" >"$OUT/u4.rollback.txt" 2>&1
    wait_reboot "$id" 600 >/dev/null || { fail u4 "no reboot after the rollback command"; return 1; }
    wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail u4 "previous version did not come up"; return 1; }
    wait_decided 300
    if [ "$(booted_digest)" != "$base" ]; then
        fail u4 "booted $(booted_digest), not the previous version $base"
    elif guest test -e "$VOLUME/WRITTEN_AFTER_UPDATE" || ! guest test -e "$VOLUME/WRITTEN_BEFORE_UPDATE"; then
        fail u4 "the data was not restored to its state before the update"
    elif ! guest grep -qx "$next" /var/lib/kamerplanter/update/failed; then
        fail u4 "the release left is not marked as never to be applied again"
    else
        # The channel still carries it: it must not come back.
        publish localhost/kamerplanter-appliance:test-next trusted >/dev/null
        guest kamerplanter-update fetch >"$OUT/u4.fetch.txt" 2>&1
        if [ -n "$(guest "bootc status --format=json | jq -r '.status.staged.image.imageDigest // empty'")" ]; then
            fail u4 "the release left by rollback was staged again"
        else
            record u4 PASS - "manual rollback restored the previous version and its data; release not retried (F1, F2, F4, D3)"
            restore_xattr "$base" "$next"
        fi
    fi
}

# #99 (item 5): an extended attribute that the restore destination has on
# the root of a volume, and the backup has not, set between the backup and
# the restore. copy_volumes (kamerplanter-update) replaces a volume that is
# no mount point as a whole, and copies into one that is, as a volume bound
# from a data disk, with cp -a SRC/. DST/, which keeps an attribute the
# destination has; it then removes every attribute of the volume root that
# the backup's has not (xattrs_like), since the full checksum of the
# restored copy covers them. Before that fix the restore of the mount point
# was refused (vm-tests run 47555795740). This suite has no data disk, so the
# mount point is a bind mount of the volume onto itself. The restore is
# replayed on the previous version that u4 left running: the guard is
# stopped, which stops every container (they require it), the pending record
# of the manual rollback is written again, and the guard started, as on the
# boot after a rollback. u4-xattr-dir (valkey_data, no mount point) and
# u4-xattr-mount (arangodb_data, a mount point) PASS when the restore was
# accepted (rollback done) and the attribute is gone afterwards, and FAIL
# when it was refused, the attribute was kept, or the case could not be
# run; each row is also a notice on the run. u4-xattr-cleanup FAILs when
# what a case changed could not be undone; the steps after u4 run all the
# same unless the cleanup failed. Each replay that passes leaves its traces
# in the update state of the VM: one more "rollback done" event, and the
# release of u4 once more in the list of failed ones. Raw output:
# u4-xattr.update-log.txt.
XATTR=user.kamerplanter-test
XATTR_LOG=/var/lib/kamerplanter/update/log.jsonl

# xattr_replay FROM TO RAW: the guard's restore once more, for the manual
# rollback from TO to FROM; prints the result and detail of the rollback
# event it logged ("done: ..." when the restore was accepted, "refused: ..."
# or "error: ..." when not), nothing when it logged none.
xattr_replay() {
    local lines
    lines=$(guest "wc -l <$XATTR_LOG") || return 1
    guest "systemctl stop kamerplanter-update-guard.service &&
        printf '%s\n' '$1 $2 manual' >/var/lib/kamerplanter/update/pending &&
        sync /var/lib/kamerplanter/update/pending" >>"$3" 2>&1 || return 1
    guest systemctl start kamerplanter-update-guard.service >>"$3" 2>&1
    guest "tail -n +$((lines + 1)) $XATTR_LOG" >>"$3" 2>&1
    guest "tail -n +$((lines + 1)) $XATTR_LOG | jq -r 'select(.event == \"rollback\") | \"\(.result): \(.detail)\"' | tail -n1"
}

# xattr_case NAME DIR WHAT FROM TO RAW: sets the attribute on DIR, replays
# the restore and records whether it passed and removed the attribute. After
# a refusal it removes the attribute and replays once more, so that the
# volumes hold the restored data and the update state no pending record.
# Fails when the case did not pass.
xattr_case() {
    local outcome kept text verdict=PASS
    guest "setfattr -n $XATTR -v 99 $2 && getfattr -d -m - $2" >>"$6" 2>&1 ||
        { record "$1" FAIL - "the attribute could not be set on $2"; return 1; }
    outcome=$(xattr_replay "$4" "$5" "$6") || { record "$1" FAIL - "the restore could not be replayed"; return 1; }
    [ -n "$outcome" ] || { record "$1" FAIL - "the replayed guard logged no rollback event (see u4-xattr.update-log.txt)"; return 1; }
    if guest "getfattr --only-values -n $XATTR $2" >/dev/null 2>&1; then kept=kept; else kept=gone; fi
    case $outcome:$kept in done:*:gone) ;; *) verdict=FAIL ;; esac
    text="#99 item 5: $XATTR set on $2 ($3) between backup and restore; restore $outcome; attribute afterwards: $kept"
    [ "$verdict" = PASS ] || text="expected the restore to pass and the attribute to be gone; $text"
    record "$1" "$verdict" - "$text"
    # A workflow command: %, CR and LF in its message are escaped.
    text=${text//%/%25}
    text=${text//$'\r'/%0D}
    echo "::notice title=$1 (#99 item 5)::${text//$'\n'/%0A}"
    case $outcome in done:*) [ "$verdict" = PASS ]; return ;; esac
    guest "setfattr -x $XATTR $2" >>"$6" 2>&1
    outcome=$(xattr_replay "$4" "$5" "$6")
    case $outcome in
        done:*) return 1 ;;
        *)
            record u4-xattr-cleanup FAIL - "without the attribute on $2 the replayed restore did not pass either: ${outcome:-no rollback event}"
            return 1
            ;;
    esac
}

restore_xattr() {
    local vols=/var/lib/containers/storage/volumes raw=$OUT/u4-xattr.update-log.txt rc=0
    if ! guest "grep -q '^SHA256_FULL=.' /var/lib/kamerplanter/update/backups/$1"; then
        record u4-xattr SKIP - "the backup record of $1 holds no SHA256_FULL: the legacy checksum has no attributes"
        return 0
    fi
    : >"$raw"
    xattr_case u4-xattr-dir "$vols/valkey_data" "no mount point" "$1" "$2" "$raw" || rc=1
    if [ "$rc" = 0 ]; then
        if guest "mount --bind $vols/arangodb_data $vols/arangodb_data && mountpoint -q $vols/arangodb_data && findmnt $vols/arangodb_data" >>"$raw" 2>&1; then
            xattr_case u4-xattr-mount "$vols/arangodb_data" "a mount point, as bound from a data disk" "$1" "$2" "$raw" || rc=1
        else
            record u4-xattr-mount FAIL - "$vols/arangodb_data could not be bound onto itself"
            rc=1
        fi
    fi
    # Always undone, whatever the cases did: an attribute a restore kept, the
    # bind mount, and the stopped containers, which start again with the
    # target. A pending record left means the volumes may not hold what was
    # verified: then the later steps do not run on them. The reload is only
    # in case systemd keeps a unit for the bind mount gone.
    guest "setfattr -x $XATTR $vols/arangodb_data; setfattr -x $XATTR $vols/valkey_data" >/dev/null 2>&1
    if guest test -e /var/lib/kamerplanter/update/pending; then
        fail u4-xattr-cleanup "a replayed restore left its pending record: the volumes may not hold the restored data; the services stay stopped"
        return 1
    fi
    if ! guest "{ ! mountpoint -q $vols/arangodb_data || umount $vols/arangodb_data; } && systemctl daemon-reload && systemctl start kamerplanter.target" >>"$raw" 2>&1 ||
        ! wait_up "$REBOOT_TIMEOUT" >/dev/null; then
        fail u4-xattr-cleanup "the bind mount could not be undone, or the services did not come back"
        return 1
    fi
    record u4-xattr-cleanup PASS - "attribute removed, bind mount undone, services back"
    # A case that did not pass is a FAIL row; the steps after it still run,
    # since the state is undone.
    [ "$rc" = 0 ] || echo "u4-xattr: a case did not pass (see the FAIL row above)"
    return 0
}

# A release that writes to the data and never becomes healthy is rolled back
# on its own, with the data restored, and never tried again.
# auto_rollback <step> <vm name> <firmware>
auto_rollback() {
    local step=$1 base id
    base=$(booted_digest)
    registry_up
    publish localhost/kamerplanter-appliance:test-broken trusted >"$WORK/broken.digest" ||
        { record "$step" FAIL - "push failed"; return 1; }
    guest "rm -f $VOLUME/WRITTEN_BY_BROKEN"
    id=$(boot_id) && [ -n "$id" ] || { fail "$step" "the boot id could not be read before the broken release is applied"; return 1; }
    guest kamerplanter-update apply-now >"$OUT/$step.apply.txt" 2>&1
    id=$(wait_reboot "$id" 900) || { fail "$step" "no reboot into the broken release"; return 1; }
    # Health budget, then the rollback reboot.
    wait_reboot "$id" $((HEALTH_MINUTES * 60 + 900)) >/dev/null ||
        { fail "$step" "no rollback reboot after the health budget"; return 1; }
    wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail "$step" "previous version did not come up after rollback"; return 1; }
    wait_decided 300
    local broken
    broken=$(cat "$WORK/broken.digest")
    if [ "$(booted_digest)" != "$base" ]; then
        fail "$step" "booted $(booted_digest) after rollback, not $base"
    elif guest test -e "$VOLUME/WRITTEN_BY_BROKEN"; then
        fail "$step" "what the broken release wrote is still in the data"
    elif ! has_event health failed || ! has_event rollback "never applied again"; then
        fail "$step" "the record lacks the failed check or the rollback: $(last_event)"
    elif ! guest grep -qx "$broken" /var/lib/kamerplanter/update/failed; then
        fail "$step" "the broken release is not marked as never to be applied again"
    else
        guest kamerplanter-update fetch >"$OUT/$step.fetch.txt" 2>&1
        if [ -n "$(guest "bootc status --format=json | jq -r '.status.staged.image.imageDigest // empty'")" ]; then
            fail "$step" "the broken release was staged again"
        else
            record "$step" PASS - "$3: unhealthy release rolled back with data restored, recorded, not retried (D3, E1-E5)"
        fi
    fi
}

# Continues on the VM the steps before it left running; right after the
# install step (CI runs `install auto` as a job of its own) it starts the
# installed disk itself, as the window step does.
step_auto() {
    if ! vm_alive; then
        [ -f "$OUT/u1.qcow2" ] || { record u5 SKIP - "needs the disk of the install step"; return 1; }
        setup_tools
        registry_up
        start_vm u5 bios virtio-scsi virtio on "$OUT/u1.qcow2"
        wait_up "$REBOOT_TIMEOUT" >/dev/null || { fail u5 "appliance did not come up"; return 1; }
        prepare_guest
    fi
    need_variant broken || { record u5 FAIL - "build of variant broken failed"; return 1; }
    auto_rollback u5 u1 bios
    stop_vm
}

# The same on UEFI, from a fresh install of the update disk.
step_uefi() {
    [ -f "$DISK" ] || { record u6 SKIP - "needs the disk of the install step"; return 1; }
    setup_tools
    need_variant broken || { record u6 FAIL - "build of variant broken failed"; return 1; }
    registry_up
    new_overlay "$OUT/u6.qcow2"
    start_vm u6 uefi virtio-scsi virtio on "$OUT/u6.qcow2"
    wait_up "$FIRST_BOOT_TIMEOUT" >/dev/null || { fail u6 "first boot on UEFI failed"; return 1; }
    prepare_guest
    auto_rollback u6 u6 uefi
    stop_vm
}

kill_vm 2>/dev/null
: >"$RESULTS"
steps=("$@")
[ ${#steps[@]} -gt 0 ] || steps=(install window signature forward manual auto uefi)
for step in "${steps[@]}"; do "step_$step" || break; done
kill_vm 2>/dev/null
registry_down
# The private key is left out so that it is never world-readable, not even
# briefly (see tests/boot/run.sh).
find "$OUT" ! -path "$KEY" -exec chmod a+rX {} +
chmod 600 "$KEY"
echo
column -t -s $'\t' "$RESULTS"
grep -q FAIL "$RESULTS" && exit 1
exit 0
