# shellcheck shell=bash
# Reads the Kamerplanter configuration files; sourced at the top level, not
# run. Every reader uses it: the configuration check
# (/usr/libexec/kamerplanter/configure), the update tool
# (/usr/bin/kamerplanter-update) and the maintenance window generator
# (/usr/lib/systemd/system-generators/kamerplanter-update-window), so a value
# means the same to all of them.
#
# KEY=VALUE per line, the value taken literally. A trailing CR, leading
# whitespace, empty lines and comments are dropped; every other line that is
# not KEY=VALUE is listed in cfg_invalid. Later files win, missing files are
# skipped; cfg_from names the file each value came from. Every reader loads
# the layers of config_layers below, with load_config.
#
# It also names the locations of the data disk (data_disk_places below),
# which the disk service binds and every writer checks, the record of a move
# onto the data disk (data_disk_move), the reading of the record of the
# update being checked (pending_record), and holds the release comparison and
# the release marker of the data disk (release_version below), and the
# locations of the pre-update backup with the decisions about them
# (backup_locations below), the record of the recovery passphrase with
# the age calls around it (recovery_record below), and the record of a
# recovery in place (data_disk_recover below).
declare -A cfg cfg_from
cfg_invalid=()
cfg_ignored=()
load() {
    cfg=()
    cfg_from=()
    cfg_invalid=()
    cfg_ignored=()
    local file line number key layer
    for file in "$@"; do
        [ -e "$file" ] || continue
        number=0
        layer=other
        if provisioning_source "$file"; then layer=provisioning; fi
        while IFS= read -r line || [ -n "$line" ]; do
            number=$((number + 1))
            line=${line%$'\r'}
            line=${line#"${line%%[![:space:]]*}"}
            case $line in '' | '#'*) continue ;; esac
            key=${line%%=*}
            if [[ $line != *=* || ! $key =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
                cfg_invalid+=("line $number of $file is not KEY=VALUE")
                continue
            fi
            if [ "$layer" = provisioning ] && provisioning_ignores "$key"; then
                cfg_ignored+=("$key $file")
                continue
            fi
            cfg[$key]=${line#*=}
            cfg_from[$key]=$file
        done <"$file"
    done
}
get() { printf '%s' "${cfg[$1]-}"; }
# source_of KEY: the file the value of KEY came from; empty when no file sets it.
source_of() { printf '%s' "${cfg_from[$1]-}"; }

# The layers of the configuration (spec/distribution-requirements/ D11, L10),
# later wins:
#   config_defaults        the defaults, part of the image
#   provisioning_file      the provisioning layer: the file that cloud-init's
#   provisioning_settings  write_files may write, then the settings of the
#                          map kamerplanter: -> settings: of the provisioning
#                          data, so the map wins over the file (L9)
#   config_secrets         the generated secrets (configure)
#   config_user            the user's own values
# The provisioning layer lies on the system disk, also with a data disk: in
# no location of data_disk_places below, not in /etc/kamerplanter, and not in
# /run/kamerplanter, which the configuration check empties when it fails.
# /usr/libexec/kamerplanter/provisioning renews provisioning_settings on
# every boot that has provisioning data and keeps it on a boot without; it
# never writes the user file.
config_defaults=/usr/share/kamerplanter/kamerplanter.env
provisioning_dir=/var/lib/kamerplanter/provisioning
provisioning_file=$provisioning_dir/provisioning.env
provisioning_settings=$provisioning_dir/settings.env
config_secrets=/etc/kamerplanter/secrets.env
config_user=/etc/kamerplanter/kamerplanter.env
provisioning_layer=("$provisioning_file" "$provisioning_settings")
config_layers=("$config_defaults" "${provisioning_layer[@]}" "$config_secrets" "$config_user")

# load_config: loads the layers of config_layers, as every reader does.
load_config() { load "${config_layers[@]}"; }

# The provisioned secrets (spec/distribution-requirements/ L12, L13, L17).
# They never become part of a layer: the configuration check
# (/usr/libexec/kamerplanter/configure) takes them into config_secrets,
# filling only keys that file does not hold.
#   provisioning_staging  where the provisioning step
#                         (/usr/libexec/kamerplanter/provisioning) stages the
#                         map kamerplanter: -> secrets: for the check: a
#                         directory of mode 0700 in /run, which is in memory.
#                         Not /run/kamerplanter, which the check empties when
#                         it fails: a take-over that waits for the data disk
#                         still finds them at `systemctl restart
#                         kamerplanter.target`. The check deletes them once
#                         it has taken them over.
#   staged_secrets        the map, one KEY=VALUE per line (0600); a line that
#                         is not KEY=VALUE says what is wrong with an entry,
#                         never with its value
#   staged_instance       cloud-init's id of the instance they belong to
#   secrets_taken         the id of the instance whose map was taken over, on
#                         the system disk beside the provisioning layer: the
#                         map is taken over once per instance (L12)
#   secret_credentials    the prefix of the system credentials that supply
#                         one secret each, kamerplanter.secret.<KEY>, read on
#                         every boot (L13)
# Only the keys of provisionable_secret_keys are taken over: the secrets the
# check generates (D9) and TENANT_EXPORT_SIGNING_SECRET, which it checks. Any
# other key would carry a setting, such as the naming of a disk (L19), into
# the secrets file, past the rules of the provisioning layer.
provisioning_staging=/run/kamerplanter-provisioning
# shellcheck disable=SC2034 # read by configure and the provisioning step
{
    staged_secrets=$provisioning_staging/secrets.env
    staged_instance=$provisioning_staging/instance
    secrets_taken=$provisioning_dir/secrets-taken
    secret_credentials=kamerplanter.secret.
}
generated_secret_keys=(ARANGODB_PASSWORD JWT_SECRET_KEY FERNET_KEY ERASURE_TOMBSTONE_SALT LOG_PSEUDONYM_SALT)
provisionable_secret_keys=("${generated_secret_keys[@]}" TENANT_EXPORT_SIGNING_SECRET)
# provisionable_secret KEY: whether a provisioned KEY is taken over.
provisionable_secret() {
    local k
    for k in "${provisionable_secret_keys[@]}"; do [ "$1" != "$k" ] || return 0; done
    return 1
}

# provisioning_source FILE: whether FILE is a file of the provisioning layer.
provisioning_source() {
    local f
    for f in "${provisioning_layer[@]}"; do [ "$1" != "$f" ] || return 0; done
    return 1
}

# The keys that name a data or backup disk or force its format. The
# provisioning layer never sets them (L11, L19): load drops them there and
# lists them in cfg_ignored as "KEY FILE"; a disk is named only from the
# system side (/usr/libexec/kamerplanter/disks, Naming).
provisioning_ignored_keys=(DATA_DISK DATA_DISK_FORCE BACKUP_DISK BACKUP_DISK_FORCE)
provisioning_ignores() {
    local k
    for k in "${provisioning_ignored_keys[@]}"; do [ "$1" != "$k" ] || return 0; done
    return 1
}

# The maintenance window generator and the drop-in it wrote at boot. At boot
# it runs before /var and any disk are mounted, so it reads neither the
# provisioning layer nor the user file of a data disk; whoever brings one of
# them into place reloads systemd when window_stale says so.
window_generator=/usr/lib/systemd/system-generators/kamerplanter-update-window
window_conf=/run/systemd/generator/kamerplanter-update-apply.timer.d/50-window.conf

# window_stale: whether the maintenance window the generator writes now
# differs from the drop-in it wrote at boot. Not stale when the generator
# fails now: a reload would not help then either.
window_stale() {
    local tmp rc=1
    tmp=$(mktemp -d)
    if "$window_generator" "$tmp" >/dev/null 2>&1 &&
        ! cmp -s -- "$tmp/kamerplanter-update-apply.timer.d/50-window.conf" "$window_conf"; then
        rc=0
    fi
    rm -rf -- "$tmp"
    return "$rc"
}

# disk_path_ok PATH: whether PATH names a disk the only way
# spec/distribution-requirements/ E7 allows, /dev/disk/by-id/NAME or
# /dev/disk/by-uuid/NAME, with NAME one path component in the characters udev
# uses for these links. The configuration check and the disk service
# (/usr/libexec/kamerplanter/disks) both test a naming with it.
disk_path_ok() {
    local re='^/dev/disk/by-(id|uuid)/[-0-9A-Za-z#+.:=@_]+$'
    [[ $1 =~ $re ]] && [ "${1##*/}" != . ] && [ "${1##*/}" != .. ]
}

# user_file_trusted [RECORD]: whether the user file
# /etc/kamerplanter/kamerplanter.env may name disks (DATA_DISK, BACKUP_DISK
# and their *_FORCE): only while it lies on the system disk, since no data
# disk is set up (RECORD, by default data_disk_record below, is missing) and
# nothing is mounted onto /etc/kamerplanter. On a data disk it may have been
# changed elsewhere, so the disk service ignores those keys there, and the
# configuration check does not check them.
user_file_trusted() {
    [ ! -e "${1:-$data_disk_record}" ] && ! mountpoint -q /etc/kamerplanter
}

# The data disk (spec/distribution-requirements/ E6, E9). It is set up when
# its record exists and is mounted at data_disk_mount. Each entry of
# data_disk_places, "DIRECTORY PATH", is a directory on the disk that the
# disk service (/usr/libexec/kamerplanter/disks) binds onto the PATH the
# readers use, so configure, the update tool, the window generator and Podman
# keep their paths with and without a data disk. The update state
# (/var/lib/kamerplanter/update/) and the disk records
# (/var/lib/kamerplanter/disks/) stay on the system disk
# (spec/update-and-rollback/ D9).
data_disk_record=/var/lib/kamerplanter/disks/data.env
data_disk_mount=/var/mnt/kamerplanter-data
data_disk_places=(
    "etc /etc/kamerplanter"
    "pinned /var/lib/kamerplanter/pinned"
    "volumes/arangodb_data /var/lib/containers/storage/volumes/arangodb_data"
    "volumes/valkey_data /var/lib/containers/storage/volumes/valkey_data"
)

# bound_from DIRECTORY PATH: whether the top mount at PATH is DIRECTORY of the
# file system mounted at data_disk_mount.
bound_from() {
    mountpoint -q -- "$2" || return 1
    [ "$(stat -c %d -- "$2")" = "$(stat -c %d -- "$data_disk_mount")" ] || return 1
    [ "$(findmnt -rno FSROOT -M "$2" | tail -n1)" = "/$1" ]
}

# data_disk_placed: succeeds when no data disk is set up, or when it is
# mounted and every location of data_disk_places is bound from it. Whatever
# writes the configuration or the data checks this first, so that nothing is
# ever written to the system disk underneath a location of the data disk.
data_disk_placed() {
    [ -e "$data_disk_record" ] || return 0
    mountpoint -q -- "$data_disk_mount" || return 1
    local place dir path
    for place in "${data_disk_places[@]}"; do
        read -r dir path <<<"$place"
        bound_from "$dir" "$path" || return 1
    done
}

# data_disk_present: whether the device the data disk is mounted from still
# answers: a direct read of its first block, past the page cache. A disk
# pulled or failed while mounted keeps its mount, so the mount alone does not
# tell (spec/distribution-requirements/ E11, E12: a missing disk is no failed
# start).
data_disk_present() { mount_present "$data_disk_mount"; }

# mount_present MOUNT: whether the device mounted at MOUNT still answers, read
# as data_disk_present reads it; the backup disk is checked the same way.
mount_present() {
    local src
    mountpoint -q -- "$1" || return 1
    src=$(findmnt -rnvo SOURCE -M "$1" 2>/dev/null | tail -n1)
    [ -b "$src" ] || return 1
    dd if="$src" of=/dev/null bs=4096 count=1 iflag=direct status=none 2>/dev/null
}

# luks_uuid DM_UUID: the UUID of the LUKS2 container a dm-crypt mapping was
# opened from, taken from the mapping's device-mapper UUID
# (CRYPT-LUKS2-<UUID without dashes>-<NAME>); empty for any other mapping.
luks_uuid() {
    local re='^CRYPT-LUKS2-([0-9A-Fa-f]{32})-' h
    [[ $1 =~ $re ]] || return 0
    h=${BASH_REMATCH[1],,}
    printf '%s-%s-%s-%s-%s' "${h:0:8}" "${h:8:4}" "${h:12:4}" "${h:16:4}" "${h:20:12}"
}

# mounted_uuid MOUNT: the identity of the disk mounted at MOUNT as the disk
# service records it (spec/distribution-requirements/ E8): the LUKS2 UUID
# when it is mounted from an opened container, else the UUID of its file
# system, in lower case; empty when nothing is mounted there.
mounted_uuid() {
    local src k u
    mountpoint -q -- "$1" || return 0
    src=$(findmnt -rnvo SOURCE -M "$1" 2>/dev/null | tail -n1)
    [ -b "$src" ] || return 0
    k=$(lsblk -nrdo KNAME -- "$src" 2>/dev/null || true)
    if [ -n "$k" ]; then u=$(luks_uuid "$(cat "/sys/class/block/$k/dm/uuid" 2>/dev/null || true)"); fi
    if [ -z "${u-}" ]; then u=$(blkid -p -o value -s UUID -- "$src" 2>/dev/null || true); fi
    printf '%s' "${u,,}"
}

# The move of an appliance's data from the system disk onto a newly named
# data disk (spec/distribution-requirements/ E11), recorded on the system disk
# by the disk service (/usr/libexec/kamerplanter/disks, which explains the
# states). One KEY=VALUE per line; STATE is copying, moved, verified,
# cleaned, falling-back or failed. The update tool reads it to check the
# services after a move and to delete the system copy once it may.
data_disk_move=/var/lib/kamerplanter/disks/move.env

# data_disk_move_field KEY [FILE]: the value of KEY in the move record; empty
# when there is none.
data_disk_move_field() { record_field "$1" "${2:-$data_disk_move}"; }

# record_field KEY FILE: the value of KEY in a record of KEY=VALUE lines (the
# disk records, the move record, the backup records); empty when FILE or KEY
# is missing.
record_field() {
    [ -f "$2" ] || return 0
    sed -n "s/^$1=//p" -- "$2" | tail -n1
}

# record_set FILE KEY=VALUE...: sets the KEYs in the record FILE, the other
# lines kept, durably: a reader sees the old or the new record. Newlines in a
# VALUE become spaces. Shared by the update tool (backup records) and the disk
# service (the switch of the data disk re-points them).
record_set() {
    local file=$1 tmp pair names=()
    shift
    for pair in "$@"; do names+=("${pair%%=*}"); done
    install -d -m 0700 "$(dirname "$file")" || return 1
    tmp=$(mktemp "$file.XXXXXX") || return 1
    if {
        if [ -f "$file" ]; then grep -v -E "^($(IFS='|'; echo "${names[*]}"))=" -- "$file" || true; fi
        for pair in "$@"; do printf '%s\n' "${pair//$'\n'/ }"; done
    } >"$tmp" && sync "$tmp" && mv -fT -- "$tmp" "$file" && sync -f "$(dirname "$file")"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 1
}

# recorded_sum RECORD: "FORMAT SUM", the checksum the backup of a backup
# RECORD is verified with (spec/update-and-rollback/ D10; backup_checksums
# below): full with the SHA256_FULL the record holds, else legacy with its
# SHA256. A record of an earlier release holds only SHA256; one of this
# release holds both, and an earlier release verifies SHA256 when it is
# returned to. The disk service verifies a backup it moves with it as well.
recorded_sum() {
    local full
    full=$(record_field SHA256_FULL "$1")
    if [ -n "$full" ]; then
        printf 'full %s' "$full"
    else
        printf 'legacy %s' "$(record_field SHA256 "$1")"
    fi
}

# The switch of the data disk to another disk, or back onto the system disk
# (TARGET system; spec/distribution-requirements/ E17), recorded on the
# system disk by the disk service (/usr/libexec/kamerplanter/disks, `disks
# move data DISK|system`, which explains the states). After a switch onto the
# system disk no data disk is set up (no data_disk_record), and the record of
# the first move is kept apart from data_disk_move. STATE is requested,
# copying, moved, verified, falling-back or
# failed; the switch is unsettled from requested to falling-back, and the
# update tool refuses to apply or return to a release meanwhile (E18).
# former-disks lists the disks a switch left, one "UUID KIND MOVE_ID SINCE
# RELABEL" per line: KIND former (the disk switched from) or target (the disk
# of a switch that fell back), RELABEL done or pending (the label that keeps
# it from being taken for the data disk is not written yet).
data_disk_switch=/var/lib/kamerplanter/disks/switch.env
data_disk_former=/var/lib/kamerplanter/disks/former-disks

# data_disk_switch_field KEY: the value of KEY in the switch record; empty
# when there is none.
data_disk_switch_field() { record_field "$1" "$data_disk_switch"; }

# switch_unsettled: whether a switch of the data disk is under way: its record
# says requested, copying, moved or falling-back.
switch_unsettled() {
    case $(data_disk_switch_field STATE) in
        requested | copying | moved | falling-back) return 0 ;;
    esac
    return 1
}

# relabel_pending: whether a disk a switch left still waits for its label
# (former-disks, RELABEL pending): a release before the switch would take it
# for the data disk.
relabel_pending() {
    [ -f "$data_disk_former" ] || return 1
    awk '$5 == "pending" { found = 1 } END { exit !found }' "$data_disk_former"
}

# cleanup_due SINCE DAYS NOW: whether something kept for DAYS days
# (UPDATE_BACKUP_KEEP_DAYS) from SINCE may be deleted at NOW, all in epoch
# seconds: the system disk's copy of data moved onto the data disk, from the
# time the services passed the health check from it, and a pre-update backup,
# from the time it was taken. A time that is not a number is never due.
cleanup_due() {
    [[ $1 =~ ^[0-9]+$ && $2 =~ ^[0-9]+$ && $3 =~ ^[0-9]+$ ]] || return 1
    [ "$3" -ge $(($1 + $2 * 86400)) ]
}

# pending_record FILE: the record of the update being checked
# (/var/lib/kamerplanter/update/pending, written by kamerplanter-update) as
# every reader takes it, so that none skips an update another counts as
# decided: the words FROM TO PHASE of its first line, single-spaced, when the
# first names the release left. Status 0 with a record; 1 with none: no file,
# an empty one, which a write cut short leaves, or a first line without a
# word; 2 when the file is there but cannot be read. There the readers differ
# on purpose: one that must not act too early (configure deleting a legacy
# pin, disks retire) counts it as a record, kamerplanter-update, which could
# decide nothing from it, as none.
pending_record() {
    local p from='' to='' phase=''
    [ -e "$1" ] || [ -L "$1" ] || return 1
    p=$(cat -- "$1" 2>/dev/null) || return 2
    read -r from to phase _ <<<"$p" || true
    [ -n "$from" ] || return 1
    printf '%s\n' "$from${to:+ $to}${phase:+ $phase}"
}

# Releases (spec/update-and-rollback/ A4, A7). One comparison serves the
# update tool, which offers and activates only newer releases, and the release
# marker of the data disk below, which keeps an older release off a disk a
# newer one has used.
#
# Releases are versioned X.Y or X.Y.Z, optionally with a leading v (the
# release tag); anything else is a development build.
release_version() {
    local v=${1#v}
    [[ $v =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || return 1
    printf '%s' "$v"
}
# forward CANDIDATE RUNNING: whether version CANDIDATE may follow RUNNING
# (spec A4): a release only after an older release. A development build runs
# anything after it, and is never accepted after a release.
forward() {
    local candidate running
    running=$(release_version "$2") || return 0
    candidate=$(release_version "$1") || return 1
    [ "$candidate" != "$running" ] &&
        [ "$(printf '%s\n%s\n' "$running" "$candidate" | sort -V | tail -n1)" = "$candidate" ]
}

# The release marker (spec/distribution-requirements/ E13): the file
# "release" at the top of the data disk holds the highest release whose
# services passed the health check of spec/update-and-rollback/ E1 on it. It
# lies outside every location of data_disk_places, so it is neither part of
# /etc/kamerplanter, which configure reads and the deployments merge, nor of a
# volume a container writes to. The update tool (/usr/bin/kamerplanter-update)
# raises it, checks it before any container starts, and keeps a copy with
# every pre-update backup; nothing else of the update state is on the disk.
data_disk_marker=$data_disk_mount/release

# data_disk_release: the release the marker of a set-up, mounted data disk
# holds; empty when no data disk is set up, it is not mounted, or it carries
# no marker; "unreadable" when the marker is not a regular file or holds no
# release. Reads only, and at most 64 bytes.
data_disk_release() {
    [ -e "$data_disk_record" ] && mountpoint -q -- "$data_disk_mount" || return 0
    [ -e "$data_disk_marker" ] || [ -L "$data_disk_marker" ] || return 0
    local line
    if [ -f "$data_disk_marker" ] && [ ! -L "$data_disk_marker" ] &&
        line=$(head -c 64 -- "$data_disk_marker" 2>/dev/null) && release_version "${line%%$'\n'*}"; then
        return 0
    fi
    printf unreadable
}

# marker_refuses MARKER RUNNING: whether the release RUNNING keeps the
# services stopped on a data disk whose marker holds MARKER (E13). No marker
# (MARKER empty) refuses nothing. A marker newer than RUNNING refuses, decided
# by forward; an unreadable marker refuses every release, since the release
# that wrote it is unknown. A development build counts as older than any
# release (forward): it is refused on every marked disk, also on one marked
# by the oldest release, and runs only on a disk without a marker.
marker_refuses() {
    [ -n "$1" ] || return 1
    release_version "$1" >/dev/null || return 0
    forward "$1" "$2"
}

# marker_raises RUNNING MARKER: whether the release RUNNING, once its services
# passed the health check, writes itself into a marker that holds MARKER: only
# a release, and only over no marker, an older one or an unreadable one. A
# development build never writes the marker, so it never raises one a release
# set and leaves an unmarked disk unmarked.
marker_raises() {
    release_version "$1" >/dev/null || return 1
    [ -z "$2" ] || forward "$1" "$2"
}

# downgrade_allowed MARKER RUNNING FILE: whether FILE, the overrides that
# `kamerplanter-update allow-downgrade` records in the update state, lets the
# release RUNNING use a disk marked MARKER. One line "MARKER RUNNING TIME"
# per override; an override holds only for its own pair.
downgrade_allowed() {
    [ -f "$3" ] || return 1
    awk -v m="$1" -v r="$2" '$1 == m && $2 == r { found = 1 } END { exit !found }' "$3"
}

# ---------------------------------------------------------------------------
# Where the pre-update backup goes (spec/update-and-rollback/ D2, D5, D8,
# D10). The update tool (/usr/bin/kamerplanter-update) takes it, restores
# it, and deletes it; the decisions below have no side effects, and
# tests/unit/backup.sh checks them.
#
# The locations, in the order of D8: the backup disk, the data disk, the
# system disk. A backup of the version D is the directory D below the
# location's base (backup_base): the volumes of data_volumes in the update
# tool, and a copy of the release marker of the data disk (data-disk-release).
# On the data disk the base lies at the top of the disk, outside every
# location of data_disk_places and beside the release marker, so a backup is
# never part of /etc/kamerplanter or a volume; on the system disk it is the
# directory the update tool always used. Where each backup is, and its
# checksum, is recorded in the update state on the system disk
# (spec/update-and-rollback/ D9, D10).
backup_disk_mount=/var/mnt/kamerplanter-backup
backup_locations=(backup-disk data-disk system-disk)

# backup_first REASON...: the first location of backup_locations whose
# REASON, given in that order, is empty, the one that takes the backup;
# fails when every location has a reason not to.
backup_first() {
    local i=0 loc
    for loc in "${backup_locations[@]}"; do
        i=$((i + 1))
        [ $i -le $# ] || return 1
        if [ -z "${!i}" ]; then printf '%s' "$loc"; return 0; fi
    done
    return 1
}

system_backup_base=/var/lib/kamerplanter/update/backup

# backup_base LOCATION: the directory the backups at LOCATION are kept in.
backup_base() {
    case $1 in
        backup-disk) printf '%s' "$backup_disk_mount/update-backup" ;;
        data-disk) printf '%s' "$data_disk_mount/update-backup" ;;
        system-disk) printf '%s' "$system_backup_base" ;;
        *) return 1 ;;
    esac
}

# backup_root LOCATION: the directory the base of LOCATION lies in, and on
# whose file system it must be: the mount point of the disk, or the update
# state on the system disk.
backup_root() {
    case $1 in
        backup-disk) printf '%s' "$backup_disk_mount" ;;
        data-disk) printf '%s' "$data_disk_mount" ;;
        system-disk) printf '%s' "${system_backup_base%/*}" ;;
        *) return 1 ;;
    esac
}

# list NAME COMMAND...: reads the NUL-separated output of COMMAND into the
# array NAME, and fails when COMMAND fails. A search (find) is read through
# this: in a process substitution or a pipe alone its exit status is lost, and
# a place it could not read would pass for an empty one (#119, #149; the
# pre-commit hook no-find-in-process-substitution refuses a find in a process
# substitution in the image's scripts).
list() {
    local -n list_into=$1
    shift
    # shellcheck disable=SC2034 # a nameref: the array of the caller
    mapfile -d '' -t list_into < <("$@")
    wait "$!"
}

# replace FILE: replaces FILE with what stdin delivers, durably: a reader sees
# either the old or the new content, and the new content survives a power
# loss. Every step is checked, so it fails also where set -e does not apply
# (in a condition): a failed step leaves no temporary file behind, and FILE
# as it was, unless the step is the last one, the sync of the directory
# after the rename. It fails too when FILE is a directory, into which a
# rename without -T would move the new content and succeed, the write
# reported although it did not happen (#144, #162); a link to a directory is
# replaced, not followed. The configuration check, the disk service and the
# provisioning step replace their records and settings through this one
# function; a caller ends its command when it fails. The pre-commit hook
# no-rename-into-a-directory refuses a rename without -T in the image's
# scripts.
replace() {
    local tmp
    tmp=$(mktemp "$(dirname "$1")/.$(basename "$1").XXXXXX") || return 1
    if cat >"$tmp" && sync "$tmp" && mv -fT -- "$tmp" "$1" && sync "$(dirname "$1")"; then
        return 0
    fi
    rm -f -- "$tmp"
    return 1
}

# Deleting and writing backups. A disk, a USB stick above all, may have been
# prepared elsewhere: its update-backup, or an entry in it, may be a symbolic
# link to anywhere on the system, which root would follow. So a backup is
# written or deleted only as a directory of its own, named as the update tool
# names it (backup_name_ok), directly in a base that is a directory of its
# own, both on the file system of the location; anything else at a location
# is left alone, and never followed.

# backup_name_ok NAME: whether NAME is the name of a backup: the digest of
# the version it was taken when leaving (sha256:<64 hex digits>).
backup_name_ok() { [[ $1 =~ ^sha256:[0-9a-f]{64}$ ]]; }

# backup_base_problem LOCATION: why no backup is written to or deleted at
# LOCATION; empty when its base may be used. Its root must be a directory,
# and its base, when it exists, a directory on the same file system; neither
# may be a symbolic link. Reads only.
backup_base_problem() {
    local root base
    if ! root=$(backup_root "$1") || ! base=$(backup_base "$1"); then
        echo "$1 is no location of the pre-update backup"
        return
    fi
    if [ -L "$root" ] || [ ! -d "$root" ]; then echo "$root is not a directory"; return; fi
    if [ -L "$base" ]; then echo "$base is a symbolic link"; return; fi
    [ -e "$base" ] || return 0
    if [ ! -d "$base" ]; then echo "$base is not a directory"; return; fi
    [ "$(stat -c %d -- "$base")" = "$(stat -c %d -- "$root")" ] || echo "$base is on another file system than $root"
}

# backup_entry_problem LOCATION NAME: why the backup NAME at LOCATION is not
# written, restored or deleted; empty when it may be: NAME is the name of a
# backup, the base may be used, and the backup, when it exists, is a
# directory on the file system of the base, not a symbolic link. Reads only.
backup_entry_problem() {
    local problem dir
    backup_name_ok "$2" || { echo "the name of the backup is not the digest of a version"; return; }
    problem=$(backup_base_problem "$1")
    if [ -n "$problem" ]; then echo "$problem"; return; fi
    dir=$(backup_base "$1")/$2
    if [ -L "$dir" ]; then echo "$dir is a symbolic link"; return; fi
    [ -e "$dir" ] || return 0
    if [ ! -d "$dir" ]; then echo "$dir is not a directory"; return; fi
    [ "$(stat -c %d -- "$dir")" = "$(stat -c %d -- "$(backup_base "$1")")" ] || echo "$dir is on another file system"
}

# backup_entries LOCATION: the names of the backups at LOCATION, one per
# line: the directories directly in its base, on its file system, named as a
# backup. Symbolic links, files and other names are not listed; nothing is
# when the base may not be used. Fails, after listing what it found, when the
# base could not be read through: the list is not whole then (#149).
backup_entries() {
    local base dev d name entry found=() rc=0
    [ -z "$(backup_base_problem "$1")" ] || return 0
    base=$(backup_base "$1")
    [ -d "$base" ] || return 0
    dev=$(stat -c %d -- "$base")
    list found find "$base" -ignore_readdir_race -mindepth 1 -maxdepth 1 -type d -printf '%D %f\0' || rc=$?
    for entry in ${found[@]+"${found[@]}"}; do
        d=${entry%% *} name=${entry#* }
        if [ "$d" = "$dev" ] && backup_name_ok "$name"; then printf '%s\n' "$name"; fi
    done
    return "$rc"
}

# backup_delete LOCATION NAME: deletes the backup NAME at LOCATION, never
# through a symbolic link and never on another file system, and on the backup
# disk the recovery copy beside it (recovery/NAME.kpr); fails, deleting
# nothing, when backup_entry_problem names a problem, and says it.
backup_delete() {
    local problem dir
    problem=$(backup_entry_problem "$1" "$2")
    if [ -n "$problem" ]; then
        echo "$problem; nothing is deleted there" >&2
        return 1
    fi
    dir=$(backup_base "$1")/$2
    if [ -e "$dir" ]; then rm -rf --one-file-system -- "$dir" || return 1; fi
    # The recovery copy beside a backup on the backup disk goes with it
    # (recovery_copy_delete below; R3 of #232).
    [ "$1" != backup-disk ] || recovery_copy_delete "$2"
}

# backup_create LOCATION NAME: an empty directory (0700) for the backup NAME
# at LOCATION, in place of an earlier one; the base is created when missing,
# never over a link. Fails, and says why, when backup_entry_problem names a
# problem.
backup_create() {
    local problem base
    problem=$(backup_entry_problem "$1" "$2")
    if [ -n "$problem" ]; then
        echo "$problem; no backup is written there" >&2
        return 1
    fi
    base=$(backup_base "$1")
    if [ ! -e "$base" ]; then mkdir -m 0700 -- "$base" || return 1; fi
    backup_delete "$1" "$2" && mkdir -m 0700 -- "$base/$2"
}

# backup_checksums WHICH ROOT ENTRY [ROOT ENTRY]...: the checksums of a
# pre-update backup (spec/update-and-rollback/ D10), over the tree made of
# each ENTRY below its ROOT: "." for everything in ROOT (a backup), "./NAME"
# for NAME in it (the data a backup was restored to, which lies in more than
# one place). The pairs come sorted by NAME, and no NAME begins with another.
# WHICH is legacy, full or both ("LEGACY FULL"). Fails when anything cannot
# be read.
#   legacy  recorded as SHA256 and verified by every release with
#           backup-locations, byte for byte as they compute it: the type,
#           mode, owner, path and link target of everything, and the content
#           of every file.
#   full    recorded as SHA256_FULL besides it: all of legacy, and the
#           extended attributes of everything (the SELinux label, the ACLs
#           and any other), and which files are hard links of one another.
#           Every part is one record, the records are sorted, and a path or
#           link target is preceded by its length, so no two trees share one
#           set of records. Needs getfattr (attr).
# A copy that cp -a made has the checksums of what it copied: inode numbers
# and link counts, which differ, are not part of them.
backup_checksums() (
    export LC_ALL=C
    # Whatever the caller's options: a find that fails makes its pipe below fail (#189).
    set -o pipefail
    which=$1
    shift
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf -- "$tmp"' EXIT
    { : >"$tmp/list" && : >"$tmp/sums" && : >"$tmp/meta" && : >"$tmp/attrs"; } || exit 1
    while [ $# -ge 2 ]; do
        depth=()
        [ "$2" != . ] || depth=(-mindepth 1)
        (
            cd -- "$1" || exit 1
            find "$2" ${depth[@]+"${depth[@]}"} -printf '%y %m %U:%G %p -> %l\n' >>"$tmp/list" || exit 1
            find "$2" ${depth[@]+"${depth[@]}"} -type f -print0 | sort -z | xargs -0r sha256sum -- >>"$tmp/sums" || exit 1
            [ "$which" != legacy ] || exit 0
            find "$2" ${depth[@]+"${depth[@]}"} -printf '%y %m %U:%G %D:%i %n\0%p\0%l\0' >>"$tmp/meta" || exit 1
            find "$2" ${depth[@]+"${depth[@]}"} -print0 | xargs -0r getfattr -h -d -m - -e hex -- >>"$tmp/attrs" || exit 1
        ) || exit 1
        shift 2
    done
    legacy=$({ sort -- "$tmp/list" && cat -- "$tmp/sums"; } | sha256sum) || exit 1
    legacy=${legacy%% *}
    if [ "$which" = legacy ]; then
        printf '%s' "$legacy"
        exit 0
    fi
    full=$(
        {
            printf 'kamerplanter-backup-checksum 2\0'
            {
                # The content; sha256sum escapes a name with a newline.
                while IFS= read -r line; do printf 'C %s\0' "$line"; done <"$tmp/sums"
                # Type, mode, owner, path and link target; of the paths of
                # one file, each names the first.
                declare -A first=()
                linked=()
                while IFS=' ' read -r -d '' y m o id n && IFS= read -r -d '' p && IFS= read -r -d '' l; do
                    printf 'M %s %s %s %s:%s %s:%s\0' "$y" "$m" "$o" "${#p}" "$p" "${#l}" "$l"
                    if [ "$y" = f ] && [ "$n" -gt 1 ]; then
                        if [ -z "${first[$id]+set}" ] || [[ $p < ${first[$id]} ]]; then first[$id]=$p; fi
                        linked+=("$id" "$p")
                    fi
                done <"$tmp/meta"
                for ((i = 0; i < ${#linked[@]}; i += 2)); do
                    p=${linked[i + 1]}
                    c=${first[${linked[i]}]}
                    [ "$p" = "$c" ] || printf 'H %s:%s %s:%s\0' "${#p}" "$p" "${#c}" "$c"
                done
                # The extended attributes; getfattr escapes a newline in a
                # name and gives every value in hex, so each line is one.
                file=
                while IFS= read -r line; do
                    case $line in
                        '# file: '*) file=${line#'# file: '} ;;
                        '') ;;
                        *) printf 'X %s\n%s\0' "$file" "$line" ;;
                    esac
                done <"$tmp/attrs"
            } | sort -z
        } | sha256sum
    ) || exit 1
    full=${full%% *}
    case $which in
        full) printf '%s' "$full" ;;
        *) printf '%s %s' "$legacy" "$full" ;;
    esac
)

# xattr_names PATH: the names of the extended attributes of PATH itself
# (never of what a link points to), of every namespace that backup_checksums
# full covers (getfattr -m -: user, security with the SELinux label, system
# with the ACLs, trusted), one per line as getfattr escapes them, which is
# how setfattr reads a name back. Fails when they cannot be read.
xattr_names() {
    local out line
    out=$(LC_ALL=C getfattr -h --absolute-names -m - -- "$1") || return 1
    while IFS= read -r line; do
        case $line in '# file: '* | '') ;; *) printf '%s\n' "$line" ;; esac
    done <<<"$out"
}

# xattrs_like SRC DST [NAME]...: removes from DST itself (not from what it
# holds) every extended attribute whose name SRC itself does not carry, and
# each NAME DST carries, in every namespace xattr_names lists (#99, item 5).
# cp -a SRC/. DST/ copies the attributes of SRC onto DST but keeps those DST
# has besides, and what it creates in DST inherits a default ACL of DST
# (system.posix_acl_default) before it gets that of its source: run with
# that NAME before the copy and without after it, DST then carries exactly
# the attributes of SRC, as backup_checksums full counts them; a name both
# carry keeps the value cp -a gave it. An SELinux label is removed only when
# SRC has none, and the kernel may refuse that. Fails when a name cannot be
# read or removed, or DST then carries a name besides those of SRC without
# the NAMEs; a name of SRC that DST still lacks is no failure.
xattrs_like() (
    set -o pipefail
    local src=$1 dst=$2 want have got xa
    local -A keep=()
    shift 2
    want=$(xattr_names "$src") || exit 1
    have=$(xattr_names "$dst") || exit 1
    while IFS= read -r xa; do
        [ -z "$xa" ] || keep["$xa"]=1
    done <<<"$want"
    for xa in "$@"; do unset 'keep["$xa"]'; done
    while IFS= read -r xa; do
        [ -z "$xa" ] || [ -n "${keep["$xa"]+set}" ] || setfattr -h -x "$xa" -- "$dst" || exit 1
    done <<<"$have"
    # Only what DST carries besides counts: before the copy it may still lack
    # a name of SRC, which cp -a then gives it (the checksums compare those).
    got=$(xattr_names "$dst") || exit 1
    while IFS= read -r xa; do
        [ -z "$xa" ] || [ -n "${keep["$xa"]+set}" ] || exit 1
    done <<<"$got"
)

# keep_days VALUE: the days a pre-update backup, and the system disk's copy of
# data moved onto the data disk, are kept, from UPDATE_BACKUP_KEEP_DAYS: a
# whole number of days, at least backup_keep_min. The user file lies on the
# data disk when one is set up, so whoever changes the disk elsewhere can set
# it; the minimum keeps a backup for a rollback that long all the same. 7, the
# default, when VALUE is no whole number of at most six digits (the
# configuration check reports it).
backup_keep_min=3
keep_days() {
    if [[ $1 =~ ^[1-9][0-9]{0,5}$ ]]; then
        if [ "$1" -lt "$backup_keep_min" ]; then printf '%s' "$backup_keep_min"; else printf '%s' "$1"; fi
    else
        printf 7
    fi
}

# backup_fs LOCATION: the path whose file system receives a backup at
# LOCATION, as its free space is reported.
backup_fs() {
    case $1 in
        backup-disk) printf '%s' "$backup_disk_mount" ;;
        data-disk) printf '%s' "$data_disk_mount" ;;
        system-disk) printf '%s' /var ;;
        *) return 1 ;;
    esac
}

# The features of a release (/usr/lib/kamerplanter/features in its tree).
# The guard writes the pre-update backup only where the release it would
# roll back to finds it: a release without "backup-locations" (one from
# before the backup locations) looks for it on the system disk only.
release_features=/usr/lib/kamerplanter/features

# has_feature ROOT NAME: whether the release whose tree is at ROOT (empty for
# the running one) lists NAME in its features file; not when it has none.
has_feature() {
    local file=$1$release_features
    [ -f "$file" ] && grep -v '^[[:space:]]*#' -- "$file" 2>/dev/null | tr -d '[:blank:]\r' | grep -Fqx -- "$2"
}

# rollback_reach SUPPORT VERSION: why the backup goes to the system disk only,
# for the release VERSION it would roll back to; empty when that release
# finds it at every location. SUPPORT is supported (its tree lists
# backup-locations), unsupported (it does not, or has no features file), or
# unknown (its tree cannot be found, or it is not the release that was left):
# then the safe assumption is the system disk.
rollback_reach() {
    case $1 in
        supported) ;;
        unsupported) echo "the release to roll back to (${2:-unversioned}) only finds backups on the system disk" ;;
        *) echo "the release to roll back to cannot be determined, so the backup goes where every release finds it, the system disk" ;;
    esac
}

# backup_where LOCATION: LOCATION in a message.
backup_where() {
    case $1 in
        backup-disk) printf 'the backup disk kp-backup' ;;
        data-disk) printf 'the data disk kp-data' ;;
        system-disk) printf 'the system disk' ;;
        *) printf '%s' "$1" ;;
    esac
}

# backup_need BYTES: the free space a backup of volumes holding BYTES needs:
# a copy of them plus a margin of 10 % and 512 MiB (spec D5), the same at
# every location.
backup_need() { printf '%s' $(($1 * 11 / 10 + 512 * 1024 * 1024)); }

# backup_refusal LOCATION STATE DATA_ENCRYPTED PROTECTED: why LOCATION does
# not receive the backup; empty when it may. STATE is what the update tool
# found there:
#   ok          usable: the system disk; a disk set up, mounted under the
#               identity recorded for it (E8), and answering
#   not-set-up  no such disk is set up
#   missing     set up, but not mounted or not answering
#   foreign     mounted, but not under the identity recorded for it
#   moving      the data disk, while a move onto it is not verified yet: a
#               return to the system copy would leave the backup behind
# DATA_ENCRYPTED is 1 when the data disk is encrypted; PROTECTED is 1 when
# LOCATION is as well protected: an encrypted disk, or the system disk when
# the key of the data disk is kept on it. With an encrypted data disk only
# such a location is used (D8, spec/distribution-requirements/ E16); that
# rule is told first, also for a disk that is missing.
backup_refusal() {
    local where
    where=$(backup_where "$1")
    case $2 in
        not-set-up) echo "no ${where#the } is set up"; return ;;
    esac
    if [ "$3" = 1 ] && [ "$4" != 1 ]; then
        case $1 in
            system-disk) echo "the data disk kp-data is encrypted, and its key is not kept on the system disk" ;;
            *) echo "the data disk kp-data is encrypted, and $where is not" ;;
        esac
        return
    fi
    case $2 in
        ok) ;;
        missing) echo "$where is missing or not mounted" ;;
        foreign) echo "$where is mounted under another identity than the one it was set up with" ;;
        moving) echo "the move onto $where is not verified yet" ;;
        *) echo "$where is in an unknown state ($2)" ;;
    esac
}

# space_problem FREE NEED FS: why a backup that needs NEED bytes does not fit
# into the FREE bytes of the file system at FS; empty when it fits.
space_problem() {
    [ "$1" -ge "$2" ] || echo "$1 bytes free in $3, $2 needed for the pre-update backup"
}

# backup_summary LOCATION REASON [LOCATION REASON...]: the reason no location
# receives the backup, from the reasons of the locations that are set up.
# With the system disk alone it is that one reason, as without any disk.
backup_summary() {
    if [ $# -eq 2 ]; then printf '%s' "$2"; return; fi
    local out=''
    while [ $# -ge 2 ]; do
        out+="${out:+; }$(backup_where "$1"): $2"
        shift 2
    done
    printf 'no location takes the pre-update backup: %s' "$out"
}

# restore_problem LOCATION STATE RECORDED CURRENT: why a backup recorded at
# LOCATION cannot be read now; empty when it can. STATE is as for
# backup_refusal; RECORDED is the identity of the disk the backup was written
# to, CURRENT the identity of the disk set up for LOCATION now (both empty
# for the system disk). Protection does not matter for reading.
restore_problem() {
    local where
    where=$(backup_where "$1")
    [ "$1" = system-disk ] && return 0
    case $2 in
        not-set-up) echo "it is on $where ($3), which is no longer set up"; return ;;
        missing) echo "it is on $where ($3), which is missing or not mounted"; return ;;
        foreign) echo "it is on $where ($3), but the disk mounted there has another identity"; return ;;
        ok | moving) ;;
        *) echo "it is on $where, which is in an unknown state ($2)"; return ;;
    esac
    [ -n "$3" ] && [ "${3,,}" = "${4,,}" ] ||
        echo "it is on $where with the identity ${3:-unknown}, but the disk set up there now is ${4:-unknown}"
}

# The recovery passphrase (spec/distribution-requirements/ E19,
# project/requirements/data-disk-recovery.md R1, R2). `disks recovery set`
# (/usr/libexec/kamerplanter/disks) generates a random age identity (a key
# pair) and wraps its private half with the passphrase in age's own
# passphrase format (a scrypt recipient, the standard age v1 file), so that
# stock age opens it with the passphrase alone (age -d). Kept on the system
# disk, root only, in recovery_record: SCHEME (recovery_scheme), RECIPIENT
# (the public key, which no status shows), WRAPPED (the wrapped identity, the
# age file in base64 on one line), SET (when) and GENERATION. Never the
# passphrase, never the identity unwrapped. A change of the passphrase (R9)
# raises GENERATION and keeps the time the earlier one was set as
# PREVIOUS_SET; the copies on the backup disk (below) add CURRENT_DIGEST,
# CURRENT_DISK, CURRENT_GENERATION and CURRENT_WRITTEN (what current.kpr
# holds, on which disk, under which generation, since when), and
# CURRENT_PROBLEM and CURRENT_FAILED when the last copy could not be written.
#
# age reads a passphrase only from its terminal, so age_passphrase below runs
# it on a pseudo-terminal of its own (age-passphrase.py beside this file),
# with the passphrase as the first line of its standard input. The passphrase
# travels from the shell only through printf, a builtin, into a pipe, and the
# unwrapped identity only through pipes and /dev/fd: neither is ever written
# to a file, passed as an argument of a command, put in the environment, or
# printed. age's scrypt takes about 256 MiB of memory and a second or so,
# each time the identity is wrapped or unwrapped.
#
# While no record is there, the statuses and the console say so
# (recovery_notice), and nothing else depends on it (R2).
recovery_record=/var/lib/kamerplanter/disks/recovery.env
recovery_scheme=age-wrapped-1
age_passphrase_helper=/usr/lib/kamerplanter/age-passphrase.py
recovery_passphrase_min=12
recovery_passphrase_max=1024
recovery_notice='no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)'

# What age does with a key that is not post-quantum (X25519), set here instead
# of left to age's defaults, for every age the scripts run, directly or
# through age-passphrase.py. Since 1.4.0 age warns on stderr when it encrypts
# to such a key or decrypts with one; the administrator cannot act on that,
# since this release generates X25519 on purpose (recovery_wrap). And age
# announces a default that refuses to encrypt to such a key (its
# ALLOW_ONLY_DECRYPT), which would end the copies and exports of every
# appliance whose record holds one. age comes unpinned from Fedora, so either
# could change with any build. Records with an X25519 key need this also once
# new keys are hybrid (#256). age 1.3 reads neither variable; age refuses a
# value it does not know, and then the build fails (image/Containerfile).
export AGE_PQC_REQUIRED=ALLOW_INSECURE
export AGE_PQC_WARNINGS=SILENCE_I_KNOW_ITS_NOT_SAFE

# recovery_passphrase_problem PASSPHRASE [AGAIN]: why PASSPHRASE is not taken
# as a recovery passphrase; empty when it is. AGAIN, when given, is the
# second entry, which must be the same. A control character is refused: the
# terminal age reads it from would take it for an edit or a signal. Never
# names the passphrase.
recovery_passphrase_problem() {
    if [[ $1 == *[[:cntrl:]]* ]]; then
        echo "it holds a control character"
    elif [ "${#1}" -lt "$recovery_passphrase_min" ]; then
        echo "it is shorter than $recovery_passphrase_min characters"
    elif [ "${#1}" -gt "$recovery_passphrase_max" ]; then
        echo "it is longer than $recovery_passphrase_max characters"
    elif [ $# -ge 2 ] && [ "$1" != "$2" ]; then
        echo "the two entries differ"
    fi
}

# recovery_read_passphrase NAME: reads a new recovery passphrase into the
# variable NAME. On a terminal it asks twice, without echo; without one it
# reads one line from standard input (a trailing CR dropped), as a script or
# a test hands it over. Never from an argument, the environment or a file
# named on a command line. Fails, with the reason on stderr, when there is
# none or recovery_passphrase_problem refuses it.
recovery_read_passphrase() {
    local entry='' entry_again='' why
    if [ -t 0 ]; then
        IFS= read -rs -p "Recovery passphrase (at least $recovery_passphrase_min characters): " entry || true
        echo >&2
        why=$(recovery_passphrase_problem "$entry")
        if [ -z "$why" ]; then
            IFS= read -rs -p "The same passphrase again: " entry_again || true
            echo >&2
            why=$(recovery_passphrase_problem "$entry" "$entry_again")
        fi
    else
        if ! IFS= read -r entry && [ -z "$entry" ]; then
            echo "no passphrase on standard input; nothing is changed" >&2
            return 1
        fi
        entry=${entry%$'\r'}
        why=$(recovery_passphrase_problem "$entry")
    fi
    if [ -n "$why" ]; then
        echo "the passphrase is not taken: $why; nothing is changed" >&2
        return 1
    fi
    printf -v "$1" '%s' "$entry"
}

# age_passphrase ARGS...: age ARGS with the passphrase as the first line of
# standard input; the rest of standard input is age's input. age asks for
# the passphrase on a pseudo-terminal, where the helper types it.
age_passphrase() { python3 -I "$age_passphrase_helper" age "$@"; }

# recovery_recipient_ok VALUE: whether VALUE is an age public key of one of
# the two types this release reads, each at its exact length:
#   X25519   age1 and 58 characters of Bech32: 62
#   hybrid   (ML-KEM-768 and X25519, post-quantum) age1pq1 and 1952: 1959.
#            Its 1184 + 32 bytes are 1946 characters of five bits, and the
#            checksum 6. Computed from the format; the build prints the
#            length it measures (image/Containerfile).
# The character 1 is not in Bech32's set, so no key passes for both.
recovery_recipient_ok() {
    [[ $1 =~ ^age1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{58}$ ]] ||
        { [ "${#1}" = 1959 ] && [[ $1 =~ ^age1pq1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]+$ ]]; }
}

# recovery_wrap PASSPHRASE: prints a new random age identity wrapped with
# PASSPHRASE: the age file (scrypt recipient) in base64 on one line. The
# identity goes from age-keygen into the pipe to age only.
#
# The key is X25519, asked for by name: age-keygen generates a hybrid key by
# default since 1.4.0. The first release, v0.1.0, takes a record with a
# hybrid key for broken; after a rollback to it, its cleanup would no longer
# hold the newest backup on the backup disk (recovery_hold) and would delete
# it. So this release reads both types and still writes X25519; a later one
# generates hybrid keys (#255).
#
# Only the line of the private key is wrapped, not the comments age-keygen
# writes above it: one repeats the public key, and with a hybrid one the
# wrapped key would exceed what recovery_wrapped_problem takes. Records set
# by v0.1.0 hold the comments, which age skips.
recovery_wrap() {
    { printf '%s\n' "$1"; age-keygen -pq=false 2>/dev/null | grep -v '^#'; } | age_passphrase -p | base64 -w0
}

# recovery_unwrap PASSPHRASE WRAPPED: writes the identity that WRAPPED
# (recovery_wrap) holds to stdout, which must be a pipe or /dev/fd; fails
# when PASSPHRASE does not open it.
recovery_unwrap() {
    { printf '%s\n' "$1"; printf '%s' "$2" | base64 -d; } | age_passphrase -d
}

# recovery_recipient PASSPHRASE WRAPPED: prints the public key of the
# identity WRAPPED holds; fails when PASSPHRASE does not open it, or what it
# holds is no age identity. age-keygen's messages are dropped: one about what
# it was given might quote it.
recovery_recipient() {
    local recipient
    recipient=$(recovery_unwrap "$1" "$2" | age-keygen -y 2>/dev/null) || return 1
    recovery_recipient_ok "$recipient" || return 1
    printf '%s' "$recipient"
}

# recovery_round_trip PASSPHRASE WRAPPED RECIPIENT: whether a random test
# message encrypted to RECIPIENT decrypts with the identity WRAPPED holds,
# unwrapped with PASSPHRASE into a pipe that age reads as its identity file.
recovery_round_trip() {
    local probe back
    probe=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n') && [ -n "$probe" ] || return 1
    back=$(printf '%s' "$probe" | age -e -R <(printf '%s\n' "$3") | age -d -i <(recovery_unwrap "$1" "$2" 2>/dev/null) 2>/dev/null) || return 1
    [ "$back" = "$probe" ]
}

# recovery_record_problem FILE: why the recovery record FILE cannot be used;
# empty when it can. Reads the record only; never shows a value of it.
recovery_record_problem() {
    if [ -L "$1" ] || [ ! -f "$1" ]; then
        echo "$1 is not a regular file"
    elif [ ! -r "$1" ]; then
        echo "$1 cannot be read"
    elif [ "$(record_field SCHEME "$1")" != "$recovery_scheme" ]; then
        echo "$1 names no scheme this release knows"
    elif ! recovery_recipient_ok "$(record_field RECIPIENT "$1")"; then
        echo "$1 holds no public key"
    elif ! [[ $(record_field WRAPPED "$1") =~ ^[A-Za-z0-9+/]+={0,2}$ ]]; then
        echo "$1 holds no wrapped key"
    fi
}

# recovery_status: what `disks status` and `kamerplanter-update status` say
# about the recovery passphrase, after "recovery: ": recovery_notice while
# no record is there, when it was set, or why the record cannot be used.
recovery_status() {
    local problem
    if [ ! -e "$recovery_record" ] && [ ! -L "$recovery_record" ]; then
        printf '%s' "$recovery_notice"
        return 0
    fi
    problem=$(recovery_record_problem "$recovery_record")
    if [ -n "$problem" ]; then
        printf 'the recovery record cannot be used: %s' "$problem"
    else
        printf 'passphrase set on %s' "$(record_field SET "$recovery_record")"
    fi
}

# ---------------------------------------------------------------------------
# Recovery copies (spec/distribution-requirements/ E20,
# project/requirements/data-disk-recovery.md R3, R9). While a recovery
# passphrase is set and a backup disk is usable, the configuration
# (/etc/kamerplanter: secrets.env, kamerplanter.env) and the pins
# (/var/lib/kamerplanter/pinned) are kept on the backup disk, encrypted to
# the public key of recovery_record, in the directory recovery/ at the top of
# the disk (recovery_dir), beside update-backup/ and never inside it: a
# release before the copies refuses a backup disk whose update-backup/ holds
# anything but backups, and verifies a backup over everything in its
# directory. Every release since the backup disk ignores other names at the
# top of the disk.
#
#   current.kpr   the configuration and the pins as they are now, written by
#                 `disks recovery set`, at the end of `disks start backup`,
#                 and by `disks recovery refresh` after the configuration
#                 check (kamerplanter-config.service), each time only when
#                 they changed, the backup disk is another one, or the key's
#                 generation is another (the CURRENT_* fields of
#                 recovery_record)
#   D.kpr         beside the pre-update backup update-backup/D: the
#                 configuration and the pins at that backup, and the
#                 backup's record with its checksums, which are otherwise
#                 kept on the system disk only; written by the update tool's
#                 guard after the backup, deleted with it (backup_delete)
#
# A recovery file (*.kpr; the export below is one too) is a plaintext
# header, then an age stream encrypted to the public key:
#
#   KAMERPLANTER-RECOVERY 1
#   FORMAT=1
#   KIND=copy|backup|export
#   SCHEME=age-wrapped-1
#   GENERATION=<the key's generation in recovery_record>
#   WRAPPED=<the identity wrapped with the passphrase, as in recovery_record>
#   APPLIANCE_ID=<the ID of the appliance that wrote it>
#   CREATED=<UTC time>
#   BACKUP=<the digest D of the backup beside it (backup) or in it (export);
#          empty for a copy>
#   DATA_RELEASE=<the release of the data, or unknown>
#   <an empty line>
#   <age v1, binary, to the public key of recovery_record (X25519, or hybrid
#   in a file of a later release; recovery_recipient_ok)>
#
# Each file carries the wrapped identity, so it opens with the passphrase
# alone, also on another machine and with stock age, by hand: the header's
# WRAPPED in base64, decoded and opened with age -d, is the identity that
# opens the rest (age -d -i). Writing needs no passphrase: the public key
# and the wrapped identity are in recovery_record. The public key is never
# written into a file, an argument, the journal or an output: only the
# appliance can write a copy that opens with the passphrase (B7 of the plan;
# age itself does not authenticate the writer). The header is a hint, read
# without the passphrase (which appliance wrote it, beside which backup); the
# payload is a tar stream (pax, names sorted, numeric owners) whose first
# member, manifest.env, repeats the header's fields except GENERATION and
# WRAPPED, which a change of the passphrase rewrites without touching the
# payload, and adds CONFIG_SHA256 (backup_checksums legacy of etc and pinned),
# and for a backup copy the backup's record; then etc/ and pinned/. Nothing
# is ever decrypted to a file: the manifest is read from a pipe.
#
# One writer at a time: every writer holds recovery_lock (recovery_locked).
# A file is written as replace writes a record: a hidden temporary file in
# recovery/, synced, then renamed over the old one.
recovery_lock=/run/kamerplanter-recovery.lock
recovery_etc=/etc/kamerplanter
recovery_pins=/var/lib/kamerplanter/pinned
appliance_id_file=/var/lib/kamerplanter/disks/appliance-id
recovery_magic='KAMERPLANTER-RECOVERY 1'
recovery_header_max=4096
recovery_manifest_max=65536
# The header's keys, in the order they are written; the manifest repeats
# those of recovery_manifest_keys.
recovery_header_keys=(FORMAT KIND SCHEME GENERATION WRAPPED APPLIANCE_ID CREATED BACKUP DATA_RELEASE)
recovery_manifest_keys=(FORMAT KIND SCHEME APPLIANCE_ID CREATED BACKUP DATA_RELEASE)
# The bounds of age's scrypt work factor (log2 N) in a wrapped identity that
# is read from a file: age wraps with 18; a file that asks for far more would
# take the memory of the appliance to open.
recovery_kdf_min=10
recovery_kdf_max=22
# The check of a recovery file's payload as it streams past (recovery_check
# below), and what the statuses recommend while no backup disk takes a copy.
recovery_check_helper=/usr/lib/kamerplanter/recovery-check.py
# shellcheck disable=SC2034 # read by disks and kamerplanter-update
recovery_export_hint='keep an export off the appliance instead (disks recovery export > FILE)'

# recovery_dir: the directory of the copies at the top of the backup disk.
recovery_dir() { printf '%s/recovery' "$backup_disk_mount"; }

# recovery_copy_name_ok NAME: whether NAME is the name of a copy:
# current.kpr, or D.kpr with D the name of a backup (backup_name_ok).
recovery_copy_name_ok() {
    [ "$1" = current.kpr ] || { [[ $1 == *.kpr ]] && backup_name_ok "${1%.kpr}"; }
}

# recovery_appliance_id: the ID of this appliance (appliance-id, which the
# disk service records), in lower case; empty when none is recorded or the
# record cannot be read as one.
recovery_appliance_id() {
    local id
    [ -f "$appliance_id_file" ] && [ ! -L "$appliance_id_file" ] || return 0
    id=$(head -c 64 -- "$appliance_id_file" 2>/dev/null) || return 0
    id=${id%%$'\n'*}
    if [[ $id =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]]; then
        printf '%s' "${id,,}"
    fi
}

# recovery_ready: whether a recovery passphrase is set with a record this
# release can use. Without one, nothing of the copies acts (R2).
recovery_ready() {
    { [ -e "$recovery_record" ] || [ -L "$recovery_record" ]; } && [ -z "$(recovery_record_problem "$recovery_record")" ]
}

# recovery_dir_problem: why no copy is written to or deleted from
# recovery_dir; empty when it may be: the mount point is a directory, and
# recovery/, when it exists, a directory on the same file system; neither is
# a symbolic link. A bad recovery/ does not refuse the backup disk (a release
# before the copies would accept it): only the copies stop, and the status
# says why. Reads only.
recovery_dir_problem() {
    local root=$backup_disk_mount dir
    dir=$(recovery_dir)
    if [ -L "$root" ] || [ ! -d "$root" ]; then echo "$root is not a directory"; return; fi
    if [ -L "$dir" ]; then echo "$dir is a symbolic link"; return; fi
    [ -e "$dir" ] || return 0
    if [ ! -d "$dir" ]; then echo "$dir is not a directory"; return; fi
    [ "$(stat -c %d -- "$dir")" = "$(stat -c %d -- "$root")" ] || echo "$dir is on another file system than $root"
}

# recovery_disk_problem DATA_RECORD BACKUP_RECORD: why the backup disk takes
# no copy now; empty when it does: it is set up (BACKUP_RECORD), mounted
# under the identity recorded for it and answering, and with an encrypted
# data disk (DATA_RECORD) encrypted as well (E16, OQ-15 of the plan), as
# the update tool's location_state and backup_refusal decide for a backup.
recovery_disk_problem() {
    local state uuid enc=0 prot=0
    if [ ! -e "$2" ]; then
        state=not-set-up
    elif ! mount_present "$backup_disk_mount"; then
        state=missing
    else
        uuid=$(record_field UUID "$2")
        if [ "$(mounted_uuid "$backup_disk_mount")" != "${uuid,,}" ]; then state=foreign; else state=ok; fi
    fi
    if [ -e "$1" ] && [ "$(record_field ENCRYPTION "$1")" = luks2 ]; then enc=1; fi
    if [ "$(record_field ENCRYPTION "$2")" = luks2 ]; then prot=1; fi
    backup_refusal backup-disk "$state" "$enc" "$prot"
}

# recovery_sources: "ROOT ./NAME" per line for what a copy holds, as
# backup_checksums takes them: /etc/kamerplanter, and the pins when there
# are any. Fails when /etc/kamerplanter is no directory.
recovery_sources() {
    [ -d "$recovery_etc" ] && [ ! -L "$recovery_etc" ] || return 1
    printf '%s ./%s\n' "$(dirname -- "$recovery_etc")" "${recovery_etc##*/}"
    if [ -d "$recovery_pins" ] && [ ! -L "$recovery_pins" ]; then
        printf '%s ./%s\n' "$(dirname -- "$recovery_pins")" "${recovery_pins##*/}"
    fi
}

# recovery_digest: the checksum of what a copy holds (backup_checksums
# legacy over /etc/kamerplanter and the pins: the type, mode, owner, path and
# content of everything, never a time), which tells whether current.kpr must
# be written anew. Fails when anything cannot be read.
recovery_digest() {
    local sources args=() root name
    sources=$(recovery_sources) || return 1
    while read -r root name; do args+=("$root" "$name"); done <<<"$sources"
    backup_checksums legacy "${args[@]}"
}

# recovery_wrapped_problem WRAPPED: why WRAPPED, read from a file, is not
# taken as a wrapped identity; empty when it is: base64 of an age v1 file
# with one scrypt recipient whose work factor lies within recovery_kdf_min
# and recovery_kdf_max. Opens nothing.
recovery_wrapped_problem() {
    local text first second logn re='^-> scrypt [A-Za-z0-9+/]{22} ([0-9]{1,2})$'
    if ! [[ $1 =~ ^[A-Za-z0-9+/]+={0,2}$ ]] || [ "${#1}" -gt 2048 ]; then
        echo "the wrapped key is not base64 of at most 2048 characters"
        return
    fi
    text=$(printf '%s' "$1" | base64 -d 2>/dev/null | head -c 256 | tr -d '\000' | head -n 3) || true
    first=${text%%$'\n'*}
    second=${text#*$'\n'}
    second=${second%%$'\n'*}
    if [ "$first" != age-encryption.org/v1 ]; then echo "the wrapped key is no age file"; return; fi
    if ! [[ $second =~ $re ]]; then echo "the wrapped key is not wrapped with a passphrase alone"; return; fi
    logn=$((10#${BASH_REMATCH[1]}))
    if [ "$logn" -lt "$recovery_kdf_min" ] || [ "$logn" -gt "$recovery_kdf_max" ]; then
        echo "the work factor of the wrapped key (2^$logn) lies outside 2^$recovery_kdf_min to 2^$recovery_kdf_max"
    fi
}

# recovery_value_problem KEY VALUE: why VALUE is not taken for KEY of a
# header or a manifest; empty when it is.
recovery_value_problem() {
    local uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    local time='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$'
    case $1 in
        FORMAT) [ "$2" = 1 ] || echo "FORMAT is not 1" ;;
        KIND) case $2 in copy | backup | export) ;; *) echo "KIND is none of copy, backup, export" ;; esac ;;
        SCHEME) [ "$2" = "$recovery_scheme" ] || echo "SCHEME is not $recovery_scheme" ;;
        GENERATION) [[ $2 =~ ^[1-9][0-9]{0,8}$ ]] || echo "GENERATION is no whole number" ;;
        WRAPPED) recovery_wrapped_problem "$2" ;;
        APPLIANCE_ID) [[ $2 =~ $uuid ]] || echo "APPLIANCE_ID is no UUID in lower case" ;;
        CREATED) [[ $2 =~ $time ]] || echo "CREATED is no UTC time" ;;
        BACKUP) [ -z "$2" ] || backup_name_ok "$2" || echo "BACKUP is not the digest of a version" ;;
        DATA_RELEASE) [ "$2" = unknown ] || release_version "$2" >/dev/null || echo "DATA_RELEASE is neither a release nor unknown" ;;
        *) echo "$1 is no key of a recovery file" ;;
    esac
}

# recovery_header_text KIND GENERATION WRAPPED APPLIANCE_ID CREATED BACKUP
# DATA_RELEASE: the header of a recovery file, its empty last line included.
recovery_header_text() {
    printf '%s\nFORMAT=1\nKIND=%s\nSCHEME=%s\nGENERATION=%s\nWRAPPED=%s\nAPPLIANCE_ID=%s\nCREATED=%s\nBACKUP=%s\nDATA_RELEASE=%s\n\n' \
        "$recovery_magic" "$1" "$recovery_scheme" "$2" "$3" "$4" "$5" "$6" "$7"
}

# recovery_header_parse < FILE: reads the header of a recovery file from
# stdin, up to and including its empty line, and nothing after it. Prints
# its fields, one KEY=VALUE per line in the order of recovery_header_keys,
# then LENGTH=<the bytes of the header>, where the age stream starts. When
# the header is not taken, prints PROBLEM=<why> and fails: no line
# KAMERPLANTER-RECOVERY 1 first, more than recovery_header_max bytes, a line
# that is not KEY=VALUE in printable ASCII, a key twice, unknown or missing,
# a value recovery_value_problem refuses, or a KIND that does not go with
# BACKUP (a backup copy names the backup beside it, an export the backup it
# holds; a copy names none).
recovery_header_parse() {
    local LC_ALL=C line total key value k problem re='^([A-Z_]+)=([ -~]*)$'
    local -A seen=()
    if ! IFS= read -r -n 64 line || [ "$line" != "$recovery_magic" ]; then
        echo "PROBLEM=it does not begin with the line $recovery_magic"
        return 1
    fi
    total=$((${#line} + 1))
    while true; do
        if ! IFS= read -r -n "$recovery_header_max" line; then
            echo "PROBLEM=its header ends before the empty line"
            return 1
        fi
        total=$((total + ${#line} + 1))
        if [ "$total" -gt "$recovery_header_max" ]; then
            echo "PROBLEM=its header is longer than $recovery_header_max bytes"
            return 1
        fi
        [ -n "$line" ] || break
        if ! [[ $line =~ $re ]]; then
            echo "PROBLEM=a line of its header is not KEY=VALUE in printable characters"
            return 1
        fi
        key=${BASH_REMATCH[1]} value=${BASH_REMATCH[2]}
        if [ -n "${seen[$key]+set}" ]; then echo "PROBLEM=its header holds $key twice"; return 1; fi
        problem=$(recovery_value_problem "$key" "$value")
        if [ -n "$problem" ]; then echo "PROBLEM=$problem"; return 1; fi
        seen[$key]=$value
    done
    for k in "${recovery_header_keys[@]}"; do
        if [ -z "${seen[$k]+set}" ]; then echo "PROBLEM=its header lacks $k"; return 1; fi
    done
    case ${seen[KIND]} in
        backup | export) [ -n "${seen[BACKUP]}" ] || { echo "PROBLEM=KIND ${seen[KIND]} names no backup"; return 1; } ;;
        *) [ -z "${seen[BACKUP]}" ] || { echo "PROBLEM=KIND ${seen[KIND]} names a backup"; return 1; } ;;
    esac
    for k in "${recovery_header_keys[@]}"; do printf '%s=%s\n' "$k" "${seen[$k]}"; done
    printf 'LENGTH=%s\n' "$total"
}

# recovery_field KEY < LINES: the value of KEY in KEY=VALUE lines (a parsed
# header or a manifest); empty when it is missing.
recovery_field() { sed -n "s/^$1=//p" | tail -n1; }

# recovery_manifest_problem HEADER MANIFEST: why the manifest (the first
# member of the payload, which the passphrase alone opens and age
# authenticates) does not confirm the header (recovery_header_parse); empty
# when it does: every key of recovery_manifest_keys with the same value,
# every line KEY=VALUE, no key twice.
recovery_manifest_problem() {
    local LC_ALL=C line k re='^([A-Z][A-Z0-9_]*)=([ -~]*)$'
    local -A seen=()
    if [ "${#2}" -gt "$recovery_manifest_max" ]; then echo "the manifest is longer than $recovery_manifest_max bytes"; return; fi
    while IFS= read -r line; do
        [ -n "$line" ] || continue
        if ! [[ $line =~ $re ]]; then echo "a line of the manifest is not KEY=VALUE"; return; fi
        if [ -n "${seen[${BASH_REMATCH[1]}]+set}" ]; then echo "the manifest holds ${BASH_REMATCH[1]} twice"; return; fi
        seen[${BASH_REMATCH[1]}]=${BASH_REMATCH[2]}
    done <<<"$2"
    for k in "${recovery_manifest_keys[@]}"; do
        if [ -z "${seen[$k]+set}" ]; then echo "the manifest lacks $k"; return; fi
        if [ "${seen[$k]}" != "$(recovery_field "$k" <<<"$1")" ]; then
            echo "the header says another $k than the manifest"
            return
        fi
    done
}

# recovery_payload MANIFEST_DIR [BACKUP_DIR]: the payload of a recovery file
# on stdout, a tar stream: MANIFEST_DIR/manifest.env first, then
# /etc/kamerplanter as etc/ and the pins as pinned/ (recovery_sources), and
# with BACKUP_DIR (an export) everything in that pre-update backup as
# backup/, with the extended attributes, the ACLs and the SELinux labels
# where this tar carries them (recovery_tar_meta). Fails when tar does.
recovery_payload() {
    local sources root name args=(-C "$1" manifest.env) xform=() meta=()
    sources=$(recovery_sources) || return 1
    while read -r root name; do
        name=${name#./}
        args+=(-C "$root" "$name")
        case $root/$name in
            "$recovery_etc") xform+=("--transform=flags=rhS;s,^$name,etc,") ;;
            *) xform+=("--transform=flags=rhS;s,^$name,pinned,") ;;
        esac
    done <<<"$sources"
    if [ -n "${2-}" ]; then
        # The directory of the backup itself becomes backup/, each entry in
        # it backup/NAME; tar names them ./ and ./NAME below -C.
        args+=(-C "$2" .)
        xform+=('--transform=flags=rhS;s,^\./,backup/,;s,^\.$,backup,')
        mapfile -t meta < <(recovery_tar_meta)
    fi
    LC_ALL=C tar --create --file=- --format=pax --sort=name --numeric-owner \
        --pax-option=delete=atime,delete=ctime ${meta[@]+"${meta[@]}"} "${xform[@]}" "${args[@]}"
}

# recovery_tar_meta: the options of tar that carry the extended attributes
# (of every namespace), the ACLs and the SELinux labels of what an export
# holds, one per line, each only when this tar supports it: a tar built
# without SELinux refuses --selinux as a usage error.
recovery_tar_meta() {
    local flag
    for flag in --xattrs --acls --selinux; do
        tar --create --file=/dev/null --files-from=/dev/null "$flag" >/dev/null 2>&1 || continue
        printf '%s\n' "$flag"
        if [ "$flag" = --xattrs ]; then printf '%s\n' '--xattrs-include=*'; fi
    done
}

# recovery_write NAME KIND BACKUP DATA_RELEASE APPLIANCE_ID [LINE...]: writes
# the recovery file recovery_dir/NAME of KIND, encrypted to the public key of
# recovery_record and with its wrapped identity and generation in the header;
# each LINE (KEY=VALUE) is added to the manifest. Needs no passphrase.
# Prints the checksum of what it holds (CONFIG_SHA256). Fails, saying why on
# stderr and leaving an earlier file of that NAME as it was, when anything
# cannot be read or written; recovery/ is created (0700) when missing, never
# over a link. The caller holds recovery_lock.
recovery_write() (
    set -o pipefail
    umask 077
    name=$1 kind=$2 backup=$3 release=$4 id=$5
    shift 5
    say() { echo "$*" >&2; exit 1; }
    recovery_copy_name_ok "$name" || say "$name is no name of a recovery copy"
    [ -z "$(recovery_record_problem "$recovery_record")" ] || say "the recovery record cannot be used"
    recipient=$(record_field RECIPIENT "$recovery_record")
    wrapped=$(record_field WRAPPED "$recovery_record")
    generation=$(record_field GENERATION "$recovery_record")
    created=$(date -u +%FT%TZ)
    header=$(recovery_header_text "$kind" "$generation" "$wrapped" "$id" "$created" "$backup" "$release")
    parsed=$(recovery_header_parse <<<"$header"$'\n') || say "its header is not taken: ${parsed#PROBLEM=}"
    problem=$(recovery_dir_problem)
    [ -z "$problem" ] || say "$problem"
    dir=$(recovery_dir)
    digest=$(recovery_digest) || say "the configuration in $recovery_etc or the pins in $recovery_pins could not be read"
    work=$(mktemp -d) || say "no temporary directory"
    copy_tmp=
    trap 'rm -rf -- "$work"; if [ -n "$copy_tmp" ]; then rm -f -- "$copy_tmp"; fi' EXIT
    {
        for k in "${recovery_manifest_keys[@]}"; do printf '%s=%s\n' "$k" "$(recovery_field "$k" <<<"$parsed")"; done
        printf 'CONFIG_SHA256=%s\n' "$digest"
        for line in "$@"; do printf '%s\n' "${line//$'\n'/ }"; done
    } >"$work/manifest.env" || say "the manifest could not be written"
    if [ ! -e "$dir" ]; then mkdir -m 0700 -- "$dir" || say "$dir could not be created"; fi
    copy_tmp=$(mktemp "$dir/.$name.XXXXXX") || say "no temporary file in $dir"
    # age's messages are dropped: one about its recipient might quote the
    # public key.
    if ! { printf '%s\n\n' "$header" && recovery_payload "$work" | age -e -R <(printf '%s\n' "$recipient") 2>/dev/null; } >"$copy_tmp"; then
        say "the copy could not be encrypted and written to $dir"
    fi
    again=$(recovery_header_parse <"$copy_tmp") || say "the copy written does not read back: ${again#PROBLEM=}"
    [ "$(recovery_field WRAPPED <<<"$again")" = "$wrapped" ] || say "the copy written does not read back"
    { sync "$copy_tmp" && mv -fT -- "$copy_tmp" "$dir/$name" && sync "$dir"; } || say "the copy could not be put in place as $dir/$name"
    copy_tmp=
    printf '%s' "$digest"
)

# recovery_backup_copy D RECORD DATA_RELEASE RELEASE VOLUMES: the copy
# beside the pre-update backup D on the backup disk (D.kpr, KIND backup),
# holding the backup's record RECORD (its location, disk, checksums, when
# and for which version it was taken), the release DATA_RELEASE of its data,
# the release RELEASE that wrote it and the names VOLUMES of its volumes.
# As recovery_write; the caller holds recovery_lock. Fails when RECORD does
# not say the backup is on the backup disk, or no appliance ID is recorded.
recovery_backup_copy() {
    local id
    backup_name_ok "$1" || { echo "$1 is not the name of a backup" >&2; return 1; }
    [ "$(record_field LOCATION "$2")" = backup-disk ] || { echo "the backup of $1 is not on the backup disk" >&2; return 1; }
    id=$(recovery_appliance_id)
    [ -n "$id" ] || { echo "no ID of this appliance is recorded in $appliance_id_file" >&2; return 1; }
    recovery_write "$1.kpr" backup "$1" "$3" "$id" "RELEASE=$4" \
        "BACKUP_LOCATION=backup-disk" "BACKUP_DISK_UUID=$(record_field UUID "$2")" \
        "BACKUP_SHA256=$(record_field SHA256 "$2")" "BACKUP_SHA256_FULL=$(record_field SHA256_FULL "$2")" \
        "BACKUP_TAKEN=$(record_field TAKEN "$2")" "BACKUP_TO=$(record_field TO "$2")" "VOLUMES=$5" >/dev/null
}

# recovery_locked SECONDS COMMAND...: COMMAND under recovery_lock, waiting
# for it up to SECONDS; fails, saying so, when it is not free by then.
recovery_locked() {
    local wait=$1
    shift
    (
        exec 7>"$recovery_lock" || exit 1
        flock -w "$wait" 7 || { echo "another recovery command holds $recovery_lock" >&2; exit 1; }
        "$@"
    )
}

# recovery_copy_delete NAME: deletes the copy beside the backup NAME on the
# backup disk (NAME.kpr), as backup_delete deletes the backup: only as a
# regular file in a recovery/ that may be used, never through a link.
# Succeeds when there is none.
recovery_copy_delete() {
    local f
    [ -z "$(recovery_dir_problem)" ] || return 0
    f=$(recovery_dir)/$1.kpr
    [ -f "$f" ] && [ ! -L "$f" ] || return 0
    rm -f -- "$f"
}

# recovery_copies_list: the copies in recovery_dir, one line per file named
# as a copy (recovery_copy_name_ok), its fields separated by |: NAME KIND
# GENERATION CREATED BACKUP OWN PROBLEM, with OWN yes for a copy this
# appliance wrote (APPLIANCE_ID), no for another appliance's, and PROBLEM why
# its header is not taken (the other fields empty then). Nothing when
# recovery/ may not be used or does not exist. Fails, after listing what it
# found, when recovery/ could not be read through.
recovery_copies_list() {
    local dir own id found=() entry type name h rc=0
    [ -z "$(recovery_dir_problem)" ] || return 0
    dir=$(recovery_dir)
    [ -d "$dir" ] || return 0
    id=$(recovery_appliance_id)
    list found find "$dir" -ignore_readdir_race -mindepth 1 -maxdepth 1 -printf '%y %f\0' || rc=$?
    for entry in ${found[@]+"${found[@]}"}; do
        type=${entry%% *} name=${entry#* }
        recovery_copy_name_ok "$name" || continue
        if [ "$type" != f ]; then
            printf '%s||||||%s\n' "$name" "it is not a regular file"
        elif h=$(recovery_header_parse <"$dir/$name" 2>/dev/null); then
            own=no
            if [ -n "$id" ] && [ "$(recovery_field APPLIANCE_ID <<<"$h")" = "$id" ]; then own=yes; fi
            printf '%s|%s|%s|%s|%s|%s|\n' "$name" "$(recovery_field KIND <<<"$h")" "$(recovery_field GENERATION <<<"$h")" \
                "$(recovery_field CREATED <<<"$h")" "$(recovery_field BACKUP <<<"$h")" "$own"
        else
            printf '%s||||||%s\n' "$name" "its header is not taken: ${h#PROBLEM=}"
        fi
    done
    return "$rc"
}

# recovery_copy_own NAME: whether the copy recovery_dir/NAME is a regular
# file whose header names this appliance; not when its header is not taken.
recovery_copy_own() {
    local f id h
    id=$(recovery_appliance_id)
    f=$(recovery_dir)/$1
    [ -n "$id" ] && [ -f "$f" ] && [ ! -L "$f" ] || return 1
    h=$(recovery_header_parse <"$f" 2>/dev/null) || return 1
    [ "$(recovery_field APPLIANCE_ID <<<"$h")" = "$id" ]
}

# recovery_manifest IDENTITY FILE: the manifest of the recovery file FILE,
# decrypted with the age identity IDENTITY (the text recovery_unwrap prints),
# which goes to age through a pipe only: never to a file or an argument.
# Fails, saying why on stderr, when the header is not taken, the payload
# does not open with IDENTITY, its first member is not manifest.env, or the
# manifest does not confirm the header (recovery_manifest_problem).
recovery_manifest() (
    set -o pipefail
    h=$(recovery_header_parse <"$2") || { echo "${h#PROBLEM=}" >&2; exit 1; }
    from=$(($(recovery_field LENGTH <<<"$h") + 1))
    members=$(tail -c +"$from" -- "$2" | age -d -i <(printf '%s\n' "$1") 2>/dev/null | tar -tf - 2>/dev/null) ||
        { echo "it does not open with the recovery key, or holds no tar stream" >&2; exit 1; }
    [ "${members%%$'\n'*}" = manifest.env ] || { echo "its first member is not manifest.env" >&2; exit 1; }
    manifest=$(tail -c +"$from" -- "$2" | age -d -i <(printf '%s\n' "$1") 2>/dev/null |
        tar -xOf - manifest.env 2>/dev/null | head -c "$((recovery_manifest_max + 1))") ||
        { echo "its manifest could not be read" >&2; exit 1; }
    problem=$(recovery_manifest_problem "$h" "$manifest")
    [ -z "$problem" ] || { echo "$problem" >&2; exit 1; }
    printf '%s\n' "$manifest"
)

# recovery_reheader FILE WRAPPED GENERATION IDENTITY: rewrites the header of
# the recovery file FILE with WRAPPED and GENERATION (a change of the
# passphrase, R9), every other field and the payload byte for byte as they
# were; checks before it replaces FILE that the new file reads back with
# them, its payload unchanged, and that IDENTITY, unwrapped from WRAPPED with
# the new passphrase, opens its manifest. As replace: FILE is the old or the
# new file. Fails, FILE unchanged, when anything does not hold.
recovery_reheader() (
    set -o pipefail
    umask 077
    f=$1
    h=$(recovery_header_parse <"$f") || exit 1
    len=$(recovery_field LENGTH <<<"$h")
    header=$(recovery_header_text "$(recovery_field KIND <<<"$h")" "$3" "$2" "$(recovery_field APPLIANCE_ID <<<"$h")" \
        "$(recovery_field CREATED <<<"$h")" "$(recovery_field BACKUP <<<"$h")" "$(recovery_field DATA_RELEASE <<<"$h")")
    copy_tmp=$(mktemp "$(dirname -- "$f")/.$(basename -- "$f").XXXXXX") || exit 1
    trap 'rm -f -- "$copy_tmp"' EXIT
    { printf '%s\n\n' "$header" && tail -c +"$((len + 1))" -- "$f"; } >"$copy_tmp" || exit 1
    again=$(recovery_header_parse <"$copy_tmp") || exit 1
    [ "$(recovery_field WRAPPED <<<"$again")" = "$2" ] && [ "$(recovery_field GENERATION <<<"$again")" = "$3" ] || exit 1
    cmp -s <(tail -c +"$((len + 1))" -- "$f") <(tail -c +"$(($(recovery_field LENGTH <<<"$again") + 1))" -- "$copy_tmp") || exit 1
    recovery_manifest "$4" "$copy_tmp" >/dev/null || exit 1
    sync "$copy_tmp" && mv -fT -- "$copy_tmp" "$f" && sync "$(dirname -- "$f")"
)

# recovery_hold BACKUPS: while a recovery passphrase is set, the backup that
# the cleanup keeps past its period (OQ-2 of the plan; spec/update-and-
# rollback/ D4): the newest one recorded in the directory BACKUPS (by TAKEN)
# on the backup disk, so that a recovery from the backup disk has a database
# to restore until a newer one is taken there. Empty without a passphrase,
# and when no backup is recorded on the backup disk.
recovery_hold() {
    local rec taken newest='' when=''
    recovery_ready || return 0
    for rec in "$1"/*; do
        [ -f "$rec" ] && [ ! -L "$rec" ] || continue
        backup_name_ok "${rec##*/}" || continue
        [ "$(record_field LOCATION "$rec")" = backup-disk ] || continue
        taken=$(record_field TAKEN "$rec")
        if [ -z "$newest" ] || [[ $taken > $when ]]; then newest=${rec##*/} when=$taken; fi
    done
    printf '%s' "$newest"
}

# ---------------------------------------------------------------------------
# The export and the check of a recovery file (spec/distribution-
# requirements/ E20a, project/requirements/data-disk-recovery.md R4, R10).
# An export is a recovery file of KIND export that `disks recovery export`
# writes to its standard output, never to a file on the appliance, so that it
# is kept off it: the header as above, its BACKUP the pre-update backup it
# holds; its payload manifest.env (with that backup's record, as a backup
# copy has it), etc/, pinned/, and backup/: everything in that backup (the
# volumes and data-disk-release), owners as numbers, with the extended
# attributes, the ACLs and the SELinux labels where tar carries them
# (recovery_payload). Only the manifest, which holds no secret, lies in a
# temporary directory (0700) while it is written. An export always holds a
# database: secrets restored without one lock a fresh database out (B5 and
# OQ-5 of the plan of #232).
#
# `disks recovery verify` checks a copy or an export end to end without
# changing anything: the identity wrapped in the file's own header, opened
# with the passphrase, decrypts its payload into a pipe only, and
# recovery-check.py beside this file reads the tar stream from that pipe and
# computes, as it passes, the checksums backup_checksums legacy computes over
# the trees it holds: CONFIG_SHA256 of etc/ and pinned/ (recovery_digest),
# and for an export the SHA256 its backup was recorded with
# (spec/update-and-rollback/ D10) over backup/. age authenticates the whole
# stream, so a file changed or cut short anywhere fails. The backup's
# SHA256_FULL also covers the extended attributes and the hard links, which
# only a tree on a disk shows: a recovery checks it once it unpacked the
# export, before anything is placed.

# recovery_export_write ID RELEASE SOURCE: writes an export to stdout: the
# header (KIND export, by this appliance's ID, BACKUP and DATA_RELEASE from
# SOURCE), then the age stream to the public key of recovery_record, its
# payload the manifest, etc/, pinned/ and the backup in SOURCE's DIR. SOURCE
# is what `kamerplanter-update export-source` prints: BACKUP, DIR,
# DATA_RELEASE, RELEASE and the lines of the backup's record. RELEASE is the
# release that writes it. Needs no passphrase; the public key goes to age
# through a pipe only. Fails, saying why on stderr, when anything cannot be
# read, encrypted or written: what reached stdout by then is of no use.
recovery_export_write() (
    set -o pipefail
    umask 077
    id=$1 release=$2 source=$3
    say() { echo "$*" >&2; exit 1; }
    [ -z "$(recovery_record_problem "$recovery_record")" ] || say "the recovery record cannot be used"
    recipient=$(record_field RECIPIENT "$recovery_record")
    wrapped=$(record_field WRAPPED "$recovery_record")
    generation=$(record_field GENERATION "$recovery_record")
    backup=$(recovery_field BACKUP <<<"$source")
    backup_dir=$(recovery_field DIR <<<"$source")
    [ -n "$backup_dir" ] && [ -d "$backup_dir" ] && [ ! -L "$backup_dir" ] || say "the pre-update backup ${backup_dir:-named} is not a directory"
    created=$(date -u +%FT%TZ)
    header=$(recovery_header_text export "$generation" "$wrapped" "$id" "$created" "$backup" \
        "$(recovery_field DATA_RELEASE <<<"$source")")
    parsed=$(recovery_header_parse <<<"$header"$'\n') || say "its header is not taken: ${parsed#PROBLEM=}"
    digest=$(recovery_digest) || say "the configuration in $recovery_etc or the pins in $recovery_pins could not be read"
    work=$(mktemp -d) || say "no temporary directory"
    trap 'rm -rf -- "$work"' EXIT
    {
        for k in "${recovery_manifest_keys[@]}"; do printf '%s=%s\n' "$k" "$(recovery_field "$k" <<<"$parsed")"; done
        printf 'CONFIG_SHA256=%s\nRELEASE=%s\n' "$digest" "$release"
        for k in BACKUP_LOCATION BACKUP_DISK_UUID BACKUP_SHA256 BACKUP_SHA256_FULL BACKUP_TAKEN BACKUP_TO VOLUMES; do
            printf '%s=%s\n' "$k" "$(recovery_field "$k" <<<"$source")"
        done
        printf 'WRITTEN_BY=export\n'
    } >"$work/manifest.env" || say "the manifest could not be written"
    printf '%s\n\n' "$header" || say "standard output cannot be written"
    # age's messages are dropped: one about its recipient might quote the
    # public key. tar's own messages (a file it could not read) stay.
    recovery_payload "$work" "$backup_dir" | age -e -R <(printf '%s\n' "$recipient") 2>/dev/null ||
        say "the export could not be read, encrypted or written whole"
)

# recovery_check_args KIND: the arguments of recovery-check.py for a
# recovery file of KIND, one per line: etc/ and pinned/ counted into the
# checksum "config" as recovery_digest counts /etc/kamerplanter and the
# pins, and for an export backup/ into "backup" as backup_checksums counts
# the directory of a backup (".": its content, not the directory itself).
recovery_check_args() {
    printf '%s\n' "config:etc=./${recovery_etc##*/}" "config:pinned=./${recovery_pins##*/}"
    if [ "$1" = export ]; then printf '%s\n' "backup:backup=."; fi
}

# recovery_check IDENTITY KIND: reads the age stream of a recovery file of
# KIND (what follows its header) from stdin, decrypts it with IDENTITY,
# which goes to age through a pipe only, into recovery-check.py, and prints
# what that reports (lines "M <line of the manifest>", "SUM <name> <hex>",
# "FILES <name> <count> <bytes>", "PROBLEM <why>"), then "AGE <status>" and
# "CHECK <status>". Writes nothing anywhere; recovery_check_problem decides.
recovery_check() (
    set +e
    mapfile -t args < <(recovery_check_args "$2")
    age -d -i <(printf '%s\n' "$1") 2>/dev/null | python3 -I "$recovery_check_helper" "${args[@]}"
    printf 'AGE %s\nCHECK %s\n' "${PIPESTATUS[0]}" "${PIPESTATUS[1]}"
)

# recovery_check_problem HEADER REPORT: why a recovery file whose header
# recovery_header_parse read as HEADER, and whose payload recovery_check
# reported as REPORT, does not hold what it says; empty when it does: age
# decrypted and authenticated the whole stream, recovery-check.py found the
# manifest first and only the members of the file's KIND, the manifest
# confirms the header (recovery_manifest_problem), and CONFIG_SHA256 and, for
# an export, the backup's SHA256 are what the content checks to. Pure.
recovery_check_problem() {
    local age_rc check_rc problem manifest want got
    age_rc=$(sed -n 's/^AGE //p' <<<"$2" | tail -n1)
    check_rc=$(sed -n 's/^CHECK //p' <<<"$2" | tail -n1)
    problem=$(sed -n 's/^PROBLEM //p' <<<"$2" | head -n1)
    # A check that stopped early leaves age writing into a closed pipe
    # (status 141); age failing on its own comes first.
    if [ -n "$problem" ] && { [ "$age_rc" = 0 ] || [ "$age_rc" = 141 ]; }; then
        echo "$problem"
        return
    fi
    if [ "$age_rc" != 0 ]; then
        echo "its encrypted part does not open with the key wrapped in its header, or was changed or cut short"
        return
    fi
    if [ "$check_rc" != 0 ] || [ -n "$problem" ]; then
        echo "${problem:-its content could not be checked}"
        return
    fi
    manifest=$(sed -n 's/^M //p' <<<"$2")
    problem=$(recovery_manifest_problem "$1" "$manifest")
    if [ -n "$problem" ]; then echo "$problem"; return; fi
    want=$(recovery_field CONFIG_SHA256 <<<"$manifest")
    got=$(sed -n 's/^SUM config //p' <<<"$2")
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
        echo "the configuration and the pins in it do not match the checksum its manifest records"
        return
    fi
    [ "$(recovery_field KIND <<<"$1")" = export ] || return 0
    want=$(recovery_field BACKUP_SHA256 <<<"$manifest")
    got=$(sed -n 's/^SUM backup //p' <<<"$2")
    if [ -z "$want" ] || [ "$want" != "$got" ]; then
        echo "the pre-update backup in it does not match the checksum recorded when it was taken"
    fi
}

# ---------------------------------------------------------------------------
# A recovery in place (spec/distribution-requirements/ E21, project/
# requirements/data-disk-recovery.md R5-R8): `disks recover` restores the
# configuration, the secrets, the pins and the database of a pre-update
# backup from a recovery copy on the backup disk or from an export, onto the
# appliance as it runs now: the system disk, or the data disk in place. The
# disk service (/usr/libexec/kamerplanter/disks, which explains the states)
# records it on the system disk. STATE is requested, placing, placed,
# verified, falling-back or failed; the recovery is unsettled from requested
# to falling-back, and the update tool neither fetches, applies, returns to
# a release nor cleans up meanwhile (E18), and the disk service starts no
# move, switch or other recovery.
data_disk_recover=/var/lib/kamerplanter/disks/recover.env

# recover_field KEY: the value of KEY in the recovery record; empty when
# there is none.
recover_field() { record_field "$1" "$data_disk_recover"; }

# recover_unsettled: whether a recovery is under way: its record says
# requested, placing, placed or falling-back.
recover_unsettled() {
    case $(recover_field STATE) in
        requested | placing | placed | falling-back) return 0 ;;
    esac
    return 1
}
