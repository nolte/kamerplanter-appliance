#!/usr/bin/env bash
# Checks the decisions of the disk service (image/rootfs/usr/libexec/kamerplanter/disks),
# its key checks (E14), the decisions and the record of a move onto a data disk (E11),
# and the naming and placement checks, the release comparison and the release
# marker decisions of the shared parser (image/rootfs/usr/lib/kamerplanter/env.sh)
# on fake input and in temporary directories. Needs no root, no disk and no VM.
#
# Usage: tests/unit/disks.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=image/rootfs/usr/libexec/kamerplanter/disks
. "$root/image/rootfs/usr/libexec/kamerplanter/disks"
# shellcheck source=tests/unit/lib/search.sh
. "$root/tests/unit/lib/search.sh"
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
accepts() { if disk_path_ok "$2"; then expect "$1" yes yes; else expect "$1" yes no; fi; }
rejects() { if disk_path_ok "$2"; then expect "$1" no yes; else expect "$1" no no; fi; }

# --- naming (E7) ---
accepts "by-id path" /dev/disk/by-id/usb-SanDisk_Cruzer_Blade_4C530001-0:0
accepts "by-id path of a partition" /dev/disk/by-id/ata-Samsung_SSD_860_EVO_500GB_S3Z1NB0K-part1
accepts "by-id virtio path" /dev/disk/by-id/virtio-kp-data
accepts "by-uuid path" /dev/disk/by-uuid/0d8b7c52-6f3e-4b1a-9a8e-3c1f2b4d5e6f
rejects "device name" /dev/sdb
rejects "by-label path" /dev/disk/by-label/kp-data
rejects "by-path path" /dev/disk/by-path/pci-0000:00:05.0
rejects "by-id directory itself" /dev/disk/by-id/
rejects "parent directory" /dev/disk/by-id/..
rejects "path traversal" /dev/disk/by-id/../../sda
rejects "trailing component" /dev/disk/by-id/usb-x/y
rejects "space" "/dev/disk/by-id/usb x"
rejects "newline" $'/dev/disk/by-id/usb-x\n/dev/sda'
rejects "relative path" dev/disk/by-id/usb-x
rejects "empty" ""

# --- finding a set-up disk by label under its UUID (E8, E12) ---
uuid=0d8b7c52-6f3e-4b1a-9a8e-3c1f2b4d5e6f
system=$'DEVNAME=/dev/vda3\nLABEL=root\nUUID=11111111-2222-3333-4444-555555555555\nBLOCK_SIZE=4096\nTYPE=ext4\n'
data=$'DEVNAME=/dev/vdb\nLABEL=kp-data\nUUID='$uuid$'\nBLOCK_SIZE=4096\nTYPE=ext4\n'
clone=$'DEVNAME=/dev/sdc\nLABEL=kp-data\nUUID=99999999-8888-7777-6666-555555555555\nTYPE=ext4\n'
partlabel=$'DEVNAME=/dev/sdd1\nPARTLABEL=kp-data\nPARTUUID=abcd\n'
backup=$'DEVNAME=/dev/sde\nLABEL=kp-backup\nUUID=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\nTYPE=ext4\n'

expect "set-up disk present" "ok /dev/vdb" "$(printf '%s\n%s' "$system" "$data" | classify kp-data "$uuid")"
expect "UUID compares case-blind" "ok /dev/vdb" "$(printf '%s\n%s' "$system" "$data" | classify kp-data "${uuid^^}")"
expect "last device without a blank line after it" "ok /dev/vdb" "$(printf '%s\n%s' "$system" "${data%$'\n'}" | classify kp-data "$uuid")"
expect "set-up disk missing" missing "$(printf '%s\n' "$system" | classify kp-data "$uuid")"
expect "no devices at all" missing "$(printf '' | classify kp-data "$uuid")"
expect "label only under another UUID" "foreign /dev/sdc 99999999-8888-7777-6666-555555555555" \
    "$(printf '%s\n%s' "$system" "$clone" | classify kp-data "$uuid")"
expect "label on two devices" "duplicate /dev/vdb /dev/sdc" \
    "$(printf '%s\n%s\n%s' "$system" "$data" "$clone" | classify kp-data "$uuid")"
expect "label on two devices, both under the recorded UUID" "duplicate /dev/vdb /dev/sdc" \
    "$(printf '%s\n%s\n%s' "$data" "$system" "${data/vdb/sdc}" | classify kp-data "$uuid")"
expect "partition name does not count as label" missing "$(printf '%s\n%s' "$system" "$partlabel" | classify kp-data "$uuid")"
expect "other role's label does not count" missing "$(printf '%s\n%s' "$system" "$backup" | classify kp-data "$uuid")"
expect "backup disk found by its own label" "ok /dev/sde" \
    "$(printf '%s\n%s\n%s' "$system" "$data" "$backup" | classify kp-backup aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee)"
expect "label without UUID" "foreign /dev/sdf none" "$(printf 'DEVNAME=/dev/sdf\nLABEL=kp-data\n' | classify kp-data "$uuid")"

# --- set-up of a named disk (E7, E10) ---
expect "blank disk is formatted" format "$(setup_action kp-data '' '' '' 0 0 0)"
expect "blank disk, forced, is formatted" format "$(setup_action kp-data '' '' '' 1 0 0)"
expect "own label on ext4 is adopted" adopt "$(setup_action kp-data ext4 kp-data 'it carries the label kp-data on ext4' 0 0 0 ext4)"
expect "own label on ext4 is adopted, also when forced" adopt "$(setup_action kp-data ext4 kp-data 'it carries the label kp-data on ext4' 1 0 0 ext4)"
expect "foreign file system is refused, naming it" \
    "refuse it carries xfs; it is formatted only when the naming forces it" \
    "$(setup_action kp-data xfs '' '' 0 0 0 xfs)"
expect "partition table is refused, naming every signature" \
    "refuse it carries gpt, PMBR, ntfs on /dev/sdb1; it is formatted only when the naming forces it" \
    "$(setup_action kp-data '' '' '' 0 0 0 gpt PMBR 'ntfs on /dev/sdb1')"
expect "foreign file system, forced, is wiped" wipe "$(setup_action kp-data xfs '' '' 1 0 0 xfs)"
expect "a force applies once to its path" \
    "refuse it carries vfat, and the forced format of this device was used already" \
    "$(setup_action kp-data vfat '' '' 1 1 0 vfat)"
expect "the other label is never formatted, even forced" \
    "refuse it carries the label kp-backup on ext4, and is never formatted again" \
    "$(setup_action kp-data ext4 kp-backup 'it carries the label kp-backup on ext4' 1 0 0 ext4)"
expect "own label on another file system is never formatted" \
    "refuse it carries the label kp-data on xfs, and is never formatted again" \
    "$(setup_action kp-data xfs kp-data 'it carries the label kp-data on xfs' 1 0 0 xfs)"
expect "a partition with the label is never formatted, even forced" \
    "refuse its partition /dev/sdb1 carries the label kp-data, and is never formatted again" \
    "$(setup_action kp-data '' '' 'its partition /dev/sdb1 carries the label kp-data' 1 0 0 gpt PMBR 'ext4 on /dev/sdb1')"
expect "backup disk adopts kp-backup" adopt "$(setup_action kp-backup ext4 kp-backup 'it carries the label kp-backup on ext4' 0 0 0 ext4)"

# --- encryption (E14, E16) ---
luks=$'DEVNAME=/dev/sdb\nVERSION=2\nUUID=dd9c4f97-77b2-4ef6-8266-7607ede0420e\nLABEL=kp-data\nTYPE=crypto_LUKS\nUSAGE=crypto\n'
inner=$'DEVNAME=/dev/mapper/kamerplanter-data\nLABEL=kp-data\nUUID=4d0441f2-c494-4652-b5ca-7ac746f1efcb\nBLOCK_SIZE=4096\nTYPE=ext4\n'
luks_id=dd9c4f97-77b2-4ef6-8266-7607ede0420e
expect "encrypted disk found by its header label" "ok /dev/sdb" "$(printf '%s\n%s' "$system" "$luks" | classify kp-data "$luks_id")"
expect "opened container skipped: header label counts once" "ok /dev/sdb" \
    "$(printf '%s\n%s\n%s' "$system" "$luks" "$inner" | classify kp-data "$luks_id" /dev/mapper/kamerplanter-data /dev/dm-0)"
expect "opened container skipped by its kernel name too" "ok /dev/sdb" \
    "$(printf '%s\n%s\n%s' "$system" "$luks" "${inner/mapper\/kamerplanter-data/dm-0}" | classify kp-data "$luks_id" /dev/mapper/kamerplanter-data /dev/dm-0)"
expect "opened container not skipped: duplicate" "duplicate /dev/sdb /dev/mapper/kamerplanter-data" \
    "$(printf '%s\n%s\n%s' "$system" "$luks" "$inner" | classify kp-data "$luks_id")"
expect "skipping the container does not hide an unencrypted clone" "duplicate /dev/sdb /dev/sdc" \
    "$(printf '%s\n%s\n%s\n%s' "$system" "$luks" "$inner" "$clone" | classify kp-data "$luks_id" /dev/mapper/kamerplanter-data)"
expect "set up encrypted, only an unencrypted disk present" "foreign /dev/sdc 99999999-8888-7777-6666-555555555555" \
    "$(printf '%s\n%s' "$system" "$clone" | classify kp-data "$luks_id" /dev/mapper/kamerplanter-data)"
expect "skip list matches whole device names only" "duplicate /dev/sdb /dev/mapper/kamerplanter-data" \
    "$(printf '%s\n%s\n%s' "$system" "$luks" "$inner" | classify kp-data "$luks_id" /dev/mapper/kamerplanter)"

expect "blank disk with a key is formatted (encrypted)" format "$(setup_action kp-data '' '' '' 0 0 1)"
expect "foreign file system with a key, forced, is wiped (then encrypted)" wipe "$(setup_action kp-data xfs '' '' 1 0 1 xfs)"
expect "foreign file system with a key, not forced, is refused" \
    "refuse it carries xfs; it is formatted only when the naming forces it" "$(setup_action kp-data xfs '' '' 0 0 1 xfs)"
expect "a key for a disk set up unencrypted is refused" \
    "refuse it carries kp-data unencrypted, and a key is supplied for it: a disk is encrypted only when it is formatted" \
    "$(setup_action kp-data ext4 kp-data 'it carries the label kp-data on ext4' 0 0 1 ext4)"
expect "a key for a disk set up unencrypted is refused, also when forced" \
    "refuse it carries kp-data unencrypted, and a key is supplied for it: a disk is encrypted only when it is formatted" \
    "$(setup_action kp-data ext4 kp-data 'it carries the label kp-data on ext4' 1 0 1 ext4)"
expect "encrypted disk with a key is unlocked and adopted" unlock \
    "$(setup_action kp-data crypto_LUKS kp-data 'it carries the label kp-data on crypto_LUKS' 0 0 1 crypto_LUKS)"
expect "encrypted disk without a key is refused" \
    "refuse it carries kp-data encrypted (LUKS), and no key is supplied for it" \
    "$(setup_action kp-data crypto_LUKS kp-data 'it carries the label kp-data on crypto_LUKS' 1 0 0 crypto_LUKS)"
expect "encrypted disk of the other role is never formatted" \
    "refuse it carries the label kp-backup on crypto_LUKS, and is never formatted again" \
    "$(setup_action kp-data crypto_LUKS kp-backup 'it carries the label kp-backup on crypto_LUKS' 1 0 1 crypto_LUKS)"
expect "unlabelled LUKS container is foreign" \
    "refuse it carries crypto_LUKS; it is formatted only when the naming forces it" \
    "$(setup_action kp-data crypto_LUKS '' '' 0 0 1 crypto_LUKS)"

expect "key of 31 bytes refused" "it is shorter than 32 bytes" "$(key_size_problem 31)"
expect "key of 32 bytes accepted" "" "$(key_size_problem 32)"
expect "key of 8192 bytes accepted" "" "$(key_size_problem 8192)"
expect "key of 8193 bytes refused" "it is longer than 8192 bytes" "$(key_size_problem 8193)"
expect "empty key refused" "it is shorter than 32 bytes" "$(key_size_problem 0)"

expect "LUKS2 UUID from the mapping" dd9c4f97-77b2-4ef6-8266-7607ede0420e \
    "$(luks_uuid CRYPT-LUKS2-dd9c4f9777b24ef682667607ede0420e-kamerplanter-data)"
expect "LUKS2 UUID compares lower-case" dd9c4f97-77b2-4ef6-8266-7607ede0420e \
    "$(luks_uuid CRYPT-LUKS2-DD9C4F9777B24EF682667607EDE0420E-kamerplanter-data)"
expect "LUKS1 mapping is no LUKS2 container" "" "$(luks_uuid CRYPT-LUKS1-dd9c4f9777b24ef682667607ede0420e-x)"
expect "plain dm-crypt mapping is none" "" "$(luks_uuid CRYPT-PLAIN-kamerplanter-data)"
expect "LVM mapping is none" "" "$(luks_uuid LVM-abcdef)"
expect "no mapping is none" "" "$(luks_uuid '')"

# --- local disks only (E15) ---
expect "virtio disk is local" "" "$(remote_kind vdb '' /sys/devices/pci0000:00/0000:00:05.0/virtio2/block/vdb)"
expect "USB disk is local" "" "$(remote_kind sdb usb /sys/devices/pci0000:00/0000:00:14.0/usb2/2-1/2-1:1.0/host6/target6:0:0/6:0:0:0/block/sdb)"
expect "NVMe disk is local" "" "$(remote_kind nvme0n1 nvme /sys/devices/pci0000:00/0000:00:1d.0/0000:3d:00.0/nvme/nvme0/nvme0n1)"
expect "SATA partition is local" "" "$(remote_kind sda1 '' /sys/devices/pci0000:00/0000:00:17.0/ata1/host0/target0:0:0/0:0:0:0/block/sda/sda1)"
expect "iSCSI by transport" "sdc is attached over the network (iscsi)" "$(remote_kind sdc iscsi /sys/devices/platform/host3/session1/target3:0:0/3:0:0:1/block/sdc)"
expect "iSCSI by session" "sdc is attached over the network" "$(remote_kind sdc '' /sys/devices/platform/host3/session1/target3:0:0/3:0:0:1/block/sdc)"
expect "NVMe over TCP" "nvme1n1 is attached over the network (tcp)" "$(remote_kind nvme1n1 tcp /sys/devices/virtual/nvme-fabrics/ctl/nvme1/nvme1n1)"
expect "NBD" "nbd0 is a network block device" "$(remote_kind nbd0 '' /sys/devices/virtual/block/nbd0)"
expect "Ceph RBD" "rbd0 is a network block device" "$(remote_kind rbd0 '' /sys/devices/virtual/block/rbd0)"
expect "loop device" "loop0 is not a disk" "$(remote_kind loop0 '' /sys/devices/virtual/block/loop0)"

# --- content of the data disk (E9, E10, E12) ---
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
problem() {  # problem NAME EXPECTED SETUP: layout_problem of a fresh tree after SETUP
    local d
    d=$(mktemp -d "$work/disk.XXXXXX")
    (cd "$d" && eval "$3")
    expect "$1" "$2" "$(layout_problem "$d")"
}
full='mkdir -p etc pinned volumes/arangodb_data/_data volumes/valkey_data/_data && touch etc/kamerplanter.env etc/secrets.env pinned/FERNET_KEY'
problem "blank disk: every location is created" "" ":"
problem "complete layout is used" "" "$full"
problem "layout with volumes not yet created by Podman" "" "mkdir -p etc pinned volumes/arangodb_data"
problem "lost+found and other entries at the top are ignored" "" "$full && mkdir lost+found && touch notes"
problem "etc as symbolic link" "etc is a symbolic link" "ln -s /etc etc"
problem "etc as file" "etc is not a directory" "touch etc"
problem "volumes as symbolic link" "volumes is a symbolic link" "mkdir -p etc pinned && ln -s / volumes"
problem "volume as symbolic link" "volumes/valkey_data is a symbolic link" "mkdir -p volumes/arangodb_data && ln -s /var volumes/valkey_data"
problem "_data as symbolic link" "volumes/arangodb_data/_data is a symbolic link" "mkdir -p volumes/arangodb_data && ln -s /etc volumes/arangodb_data/_data"
problem "_data as file" "volumes/arangodb_data/_data is not a directory" "mkdir -p volumes/arangodb_data && touch volumes/arangodb_data/_data"
problem "secrets as symbolic link" "etc/secrets.env is a symbolic link" "$full && rm etc/secrets.env && ln -s /etc/shadow etc/secrets.env"
problem "dangling symbolic link in pinned" "pinned/FERNET_KEY is a symbolic link" "$full && rm pinned/FERNET_KEY && ln -s /nowhere pinned/FERNET_KEY"
problem "secrets hard-linked into a volume" "etc/secrets.env has 2 hard links" "$full && ln etc/secrets.env volumes/arangodb_data/_data/s"
problem "pin hard-linked into the top of the disk" "pinned/FERNET_KEY has 2 hard links" "$full && ln pinned/FERNET_KEY copy"
problem "keyed pins and their key are used" "" "$full && touch pinned/.key pinned/FERNET_KEY.hmac"
problem "the key of the pins hard-linked elsewhere" "pinned/.key has 2 hard links" "$full && touch pinned/.key && ln pinned/.key copy"
problem "FIFO in etc" "etc/pipe is a device or other special file" "$full && mkfifo etc/pipe"
problem "directory in etc" "etc/sub is a directory" "$full && mkdir etc/sub"
problem "unprintable name is shown masked" "etc/a?b is a symbolic link" "$full && ln -s x etc/a\$'\\n'b"
problem "files in a volume are the database's own" "" "$full && ln -s / volumes/valkey_data/_data/link && mkfifo volumes/valkey_data/_data/fifo"
# The top of the disk, where the update tool writes and deletes as root (W1).
D=sha256:$(printf '%064d' 1)
victim=$(mktemp -d "$work/victim.XXXXXX")
problem "backups and the marker at the top are used" "" "$full && mkdir -p update-backup/$D && echo 1.0 >release"
problem "update-backup as symbolic link" "update-backup is a symbolic link" "$full && ln -s $victim update-backup"
problem "a backup as symbolic link" "update-backup/$D is a symbolic link" "$full && mkdir update-backup && ln -s $victim update-backup/$D"
problem "any entry as symbolic link" "update-backup/x is a symbolic link" "$full && mkdir update-backup && ln -s $victim update-backup/x"
problem "update-backup as file" "update-backup is not a directory" "$full && touch update-backup"
problem "a file in update-backup" "update-backup/f is not a directory" "$full && mkdir update-backup && touch update-backup/f"
problem "release marker as symbolic link" "release is a symbolic link" "$full && ln -s $victim/m release"
problem "release marker as directory" "release is not a regular file" "$full && mkdir release"
# U6: the move-id of a move (R8) lies at the top beside the marker; it is
# neither a location nor refused, also by a release before it.
problem "move-id at the top is used" "" "$full && mkdir -p update-backup/$D && echo 1.0 >release && printf 'APPLIANCE_ID=x\n' >move-id"
problem "move-id alone on a blank disk is used" "" "printf 'APPLIANCE_ID=x\n' >move-id"
b=$(mktemp -d "$work/backup.XXXXXX")
expect "backup disk: an empty top is fine" "" "$(top_problem "$b")"
touch "$b/move-id"
expect "top: a move-id is fine" "" "$(top_problem "$b")"
rm "$b/move-id"
mkdir "$b/update-backup"; ln -s "$victim" "$b/update-backup/$D"
expect "backup disk: a backup as symbolic link is refused" "update-backup/$D is a symbolic link" "$(top_problem "$b")"
rm -r "$b/update-backup"; ln -s "$victim" "$b/update-backup"
expect "backup disk: update-backup as symbolic link is refused" "update-backup is a symbolic link" "$(top_problem "$b")"
expect "the victim is untouched by the checks" "" "$(ls -A "$victim")"

# A directory that cannot be read is not taken for an empty one (#149): find
# fails on it, and its exit status is read (list). Root reads every
# directory, so these run as another user only.
got=()
expect "list: the output of a command that succeeds" "0|2|a b|c" \
    "$(list got printf 'a b\0c\0'; echo "$?|${#got[@]}|${got[0]}|${got[1]}")"
expect "list: a command that fails after its output fails" "7|1" \
    "$(list got bash -c 'printf "a\0"; exit 7'; echo "$?|${#got[@]}")"
if [ "$(id -u)" != 0 ]; then
    locked() {  # locked NAME EXPECTED SETUP DIR: layout_problem of a fresh tree after SETUP, DIR unreadable
        local d
        d=$(mktemp -d "$work/disk.XXXXXX")
        (cd "$d" && eval "$3")
        chmod 0000 "$d/$4"
        expect "$1" "$2" "$(layout_problem "$d" 2>/dev/null)"
        chmod 0700 "$d/$4"
    }
    locked "etc that cannot be read is refused" "etc could not be read (find's message is in the journal)" "$full" etc
    locked "pinned that cannot be read is refused" "pinned could not be read (find's message is in the journal)" "$full" pinned
    locked "update-backup that cannot be read is refused" "update-backup could not be read (find's message is in the journal)" "$full && mkdir update-backup" update-backup
    b=$(mktemp -d "$work/backup.XXXXXX")
    mkdir "$b/update-backup"; chmod 0000 "$b/update-backup"
    expect "backup disk: update-backup that cannot be read is refused" "update-backup could not be read (find's message is in the journal)" "$(top_problem "$b" 2>/dev/null)"
    chmod 0700 "$b/update-backup"
    expect "backup disk: readable again, it is fine" "" "$(top_problem "$b")"
fi

held() {  # held NAME EXPECTED SETUP: system_data of a fresh root after SETUP
    local d
    d=$(mktemp -d "$work/root.XXXXXX")
    (cd "$d" && eval "$3")
    expect "$1" "$2" "$(system_data "$d")"
}
vol=var/lib/containers/storage/volumes
held "fresh appliance holds nothing" "" ":"
held "the shipped user file does not count" "" "mkdir -p etc/kamerplanter && touch etc/kamerplanter/kamerplanter.env"
held "empty pins and bind targets do not count" "" "mkdir -p var/lib/kamerplanter/pinned $vol/arangodb_data $vol/valkey_data/_data"
held "secrets on the system disk" "/etc/kamerplanter/secrets.env" "mkdir -p etc/kamerplanter && touch etc/kamerplanter/secrets.env"
held "pins on the system disk" "pins in /var/lib/kamerplanter/pinned" "mkdir -p var/lib/kamerplanter/pinned && touch var/lib/kamerplanter/pinned/FERNET_KEY"
held "the key of the pins counts like a pin, so a data disk receives it with them" "pins in /var/lib/kamerplanter/pinned" \
    "mkdir -p var/lib/kamerplanter/pinned && touch var/lib/kamerplanter/pinned/.key"
held "database data on the system disk" "data in /var/lib/containers/storage/volumes/arangodb_data" \
    "mkdir -p $vol/arangodb_data/_data && touch $vol/arangodb_data/_data/ENGINE"
held "everything listed" $'/etc/kamerplanter/secrets.env\npins in /var/lib/kamerplanter/pinned\ndata in /var/lib/containers/storage/volumes/valkey_data' \
    "mkdir -p etc/kamerplanter var/lib/kamerplanter/pinned $vol/valkey_data/_data && touch etc/kamerplanter/secrets.env var/lib/kamerplanter/pinned/X $vol/valkey_data/_data/dump.rdb"

# A directory that cannot be read is not an empty one (#169): filled tells
# the three apart, where a test whether the output of find in a command
# substitution is empty took a failed search for an empty directory. A missing directory fails find the same way as one that
# cannot be read, so these run as root too; the cases with a directory
# without permissions run as another user only (root reads every directory).
fd=$(mktemp -d "$work/filled.XXXXXX")
mkdir "$fd/empty" "$fd/some" "$fd/hidden"
touch "$fd/some/a" "$fd/some/b" "$fd/hidden/.key"
filled_rc() { filled "$1" 2>/dev/null; echo "$?"; }
expect "filled: a directory with entries" 0 "$(filled_rc "$fd/some")"
expect "filled: a hidden entry counts" 0 "$(filled_rc "$fd/hidden")"
expect "filled: an empty directory" 1 "$(filled_rc "$fd/empty")"
expect "filled: a search that fails is neither" 2 "$(filled_rc "$fd/none")"
# clean_filled, the step of clean-underneath: empties what holds something,
# and ends the command on a directory it could not read, instead of counting
# it as empty and reporting that nothing was left.
cleaned() {  # cleaned DIR: exit status, what was emptied, and the last line said
    local out rc
    out=$( (emptied=(); clean_filled "$1"; printf '%s' "${emptied[*]}") 2>&1 ); rc=$?
    printf '%s|%s' "$rc" "${out##*$'\n'}"
}
expect "clean-underneath: a directory that holds something is emptied and listed" "0|$fd/some|" "$(cleaned "$fd/some")|$(ls -A "$fd/some")"
expect "clean-underneath: an empty directory is not listed" "0|" "$(cleaned "$fd/empty")"
expect "clean-underneath: a search that fails ends the command" "1|$fd/none could not be read" "$(cleaned "$fd/none")"
if [ "$(id -u)" != 0 ]; then
    chmod 0000 "$fd/hidden"
    expect "filled: a directory that cannot be read is not empty" 2 "$(filled_rc "$fd/hidden")"
    expect "clean-underneath: a directory that cannot be read ends the command" "1|$fd/hidden could not be read" "$(cleaned "$fd/hidden")"
    chmod 0700 "$fd/hidden"
    expect "clean-underneath: what could not be read is still there" ".key" "$(ls -A "$fd/hidden")"
    locked_held() {  # locked_held NAME SETUP DIR: system_data of a fresh root after SETUP, DIR unreadable
        local d out rc
        d=$(mktemp -d "$work/root.XXXXXX")
        (cd "$d" && eval "$2")
        chmod 0000 "$d/$3"
        out=$(system_data "$d" 2>"$d.err"); rc=$?
        chmod 0700 "$d/$3"
        expect "$1" "|1|$d/$3 could not be read" "$out|$rc|$(tail -n1 "$d.err")"
    }
    locked_held "pins that cannot be read are not taken for none" "mkdir -p var/lib/kamerplanter/pinned && touch var/lib/kamerplanter/pinned/FERNET_KEY" var/lib/kamerplanter/pinned
    locked_held "database data that cannot be read is not taken for none" "mkdir -p $vol/arangodb_data/_data && touch $vol/arangodb_data/_data/ENGINE" "$vol/arangodb_data/_data"
fi

# present tells "absent" from "cannot be told" (#194): [ -e ] and [ -d ] are
# false also behind a directory that cannot be searched. The cases with a
# parent without search permission (x) run as another user only (root
# searches every directory).
pd=$(mktemp -d "$work/present.XXXXXX")
mkdir "$pd/dir"; touch "$pd/dir/f" "$pd/file"; ln -s gone "$pd/dangling"
present_rc() { present "$1"; echo "$?"; }
expect "present: a file that is there" 0 "$(present_rc "$pd/dir/f")"
expect "present: a directory that is there" 0 "$(present_rc "$pd/dir")"
expect "present: absent in a directory that can be searched" 1 "$(present_rc "$pd/dir/none")"
expect "present: absent below a directory that is absent" 1 "$(present_rc "$pd/none/deeper/f")"
expect "present: absent below a file" 1 "$(present_rc "$pd/file/f")"
expect "present: a link to nothing is absent, as for [ -e ]" 1 "$(present_rc "$pd/dangling")"
# A directory that is made while present asks is not one that cannot be
# searched (the suspected cause of #261: at first boot other units fill /var
# while the disk service runs). The [ of the subshell makes the directory (and, for the second
# case, the file in it) right after its "." was found absent, which is the
# moment between the two answers.
present_while_made() {  # present_while_made PATH [FILE]: the result of present PATH, the directory of PATH made (with FILE in it) once its "." was tried
    (
        # shellcheck disable=SC2034 # read by the [ defined below
        kp_late=${1%/*} kp_file=${2-} kp_made=
        # Defined through eval: shellcheck does not parse a function named [.
        eval '[() {
            local kp_rc=0
            builtin [ "$@" || kp_rc=$?
            if builtin [ -z "$kp_made" ] && builtin [ "$#" = 4 ] && builtin [ "$1 $2 $3" = "! -d $kp_late/." ]; then
                kp_made=1
                mkdir "$kp_late"
                if builtin [ -n "$kp_file" ]; then touch "$kp_late/$kp_file"; fi
            fi
            return "$kp_rc"
        }'
        present "$1"
        echo "$?"
    )
}
expect "present: absent in a directory made while it is asked" 1 "$(present_while_made "$pd/late1/f")"
expect "present: there in a directory made with it while it is asked" 0 "$(present_while_made "$pd/late2/f" f)"
expect "present: the directories were made by the test's [, so the cases above ran the race" "yes yes" \
    "$([ -d "$pd/late1" ] && echo yes) $([ -f "$pd/late2/f" ] && echo yes)"
if [ "$(id -u)" != 0 ]; then
    chmod 0600 "$pd/dir"
    expect "present: behind a parent without search permission it cannot be told" "2|2" \
        "$(present_rc "$pd/dir/f")|$(present_rc "$pd/dir/none")"
    expect "present: below that, it cannot be told either" 2 "$(present_rc "$pd/dir/sub/f")"
    chmod 0700 "$pd/dir"
    unsearchable_held() {  # unsearchable_held NAME SETUP DIR WHAT: system_data of a fresh root after SETUP, DIR without x
        local d out rc
        d=$(mktemp -d "$work/root.XXXXXX")
        (cd "$d" && eval "$2")
        chmod 0600 "$d/$3"
        out=$(system_data "$d" 2>"$d.err"); rc=$?
        chmod 0700 "$d/$3"
        expect "$1" "|1|whether $d/$4 is there could not be told (a directory above it cannot be searched)" "$out|$rc|$(tail -n1 "$d.err")"
    }
    unsearchable_held "secrets behind a parent without search permission are not taken for none" \
        "mkdir -p etc/kamerplanter && touch etc/kamerplanter/secrets.env" etc/kamerplanter etc/kamerplanter/secrets.env
    unsearchable_held "pins behind a parent without search permission are not taken for none" \
        "mkdir -p var/lib/kamerplanter/pinned && touch var/lib/kamerplanter/pinned/FERNET_KEY" var/lib/kamerplanter var/lib/kamerplanter/pinned
    unsearchable_held "database data behind a parent without search permission is not taken for none" \
        "mkdir -p $vol/arangodb_data/_data && touch $vol/arangodb_data/_data/ENGINE" "$vol/arangodb_data" "$vol/arangodb_data/_data"
fi
# in_use and roots read sysfs by the kernel name (#185). The lsblk stub
# answers as lsblk does: paths for a listing with paths (-nrpo NAME, -nrspo
# NAME), where the kernel name would be a path as well, and the bare kernel
# name for one device asked without paths (-nrdo KNAME, what kname asks); the
# chain that not_local reads (-nrso KNAME,TRAN) is given as ROWS as well.
# sysfs is a directory here: a disk, a partition on it, a mapped device built
# on the partition, and another disk; /dev/kp-none is listed but not there,
# and /dev/kp-gone has no kernel name any more, nor has a name that lsblk -r
# escapes (\x20), which names no device.
blk=$(mktemp -d "$work/sys-block.XXXXXX")
mkdir -p "$blk/kp-disk/holders" "$blk/kp-disk/slaves" "$blk/kp-disk1/holders" \
    "$blk/kp-dm/holders" "$blk/kp-dm/slaves" "$blk/kp-other/holders" "$blk/kp-other/slaves"
touch "$blk/kp-disk1/partition" "$blk/kp-dm/slaves/kp-disk1"
echo "Filename Type Size Used Priority" >"$blk/swaps"
with_devices() {  # with_devices FUNCTION ROWS [MOUNTED]: FUNCTION of /dev/kp-disk, with lsblk listing ROWS (failing without any), sysfs and the swap areas in $blk, MOUNTED mounted at /mnt, and the running system on /dev/kp-disk. The names kp_* differ from the locals of the functions under test.
    (
        kp_rows=$2 kp_mounted=${3-}
        # shellcheck disable=SC2034 # read by the function under test
        sys_block=$blk swaps=$blk/swaps
        # shellcheck disable=SC2329 # called by the function under test
        lsblk() {
            local kp_dev=${*: -1}
            case $1 in
                -nrdo) case $kp_dev in /dev/kp-gone | *\\*) return 32 ;; esac; echo "${kp_dev##*/}" ;;
                -nrpo | -nrspo | -nrso) [ -n "$kp_rows" ] || return 32; printf '%s\n' "$kp_rows" ;;
                *) return 1 ;;
            esac
        }
        # shellcheck disable=SC2329 # called by the function under test
        findmnt() { if [ -n "$kp_mounted" ] && [ "${*: -1}" = "$kp_mounted" ]; then echo /mnt; fi; }
        # shellcheck disable=SC2329 # called by the function under test
        system_disks() { echo /dev/kp-disk; }
        out=$("$1" /dev/kp-disk 2>/dev/null); rc=$?
        printf '%s|%s' "$out" "$rc"
    )
}
on_disk=$'/dev/kp-disk\n/dev/kp-disk1'
expect "in_use: a disk and its partition that nothing holds are not in use" "|1" "$(with_devices in_use "$on_disk")"
touch "$blk/kp-disk1/holders/kp-dm"
expect "in_use: a partition held by a mapped device is in use" "/dev/kp-disk1 is in use by kp-dm|0" "$(with_devices in_use "$on_disk")"
expect "in_use: a held device whose holder is mounted is reported by the mount" "/dev/mapper/kp-dm is mounted at /mnt|0" \
    "$(with_devices in_use "$on_disk"$'\n/dev/mapper/kp-dm' /dev/mapper/kp-dm)"
rm "$blk/kp-disk1/holders/kp-dm"
expect "in_use: once the mapped device is closed, the partition is not in use" "|1" "$(with_devices in_use "$on_disk")"
echo "/dev/kp-disk1 partition 1024 0 -2" >>"$blk/swaps"
expect "in_use: a partition used as swap is in use" "/dev/kp-disk1 is used as swap|0" "$(with_devices in_use "$on_disk")"
echo "Filename Type Size Used Priority" >"$blk/swaps"
# /proc/swaps names a mapped device by its kernel name, lsblk by its mapper
# name (#200): the swap area is reported, not only the holder below it.
touch "$blk/kp-disk1/holders/kp-dm"
echo "/dev/kp-dm partition 1024 0 -2" >>"$blk/swaps"
expect "in_use: a mapped device used as swap under its kernel name is in use as swap" "/dev/mapper/kp-dm is used as swap|0" \
    "$(with_devices in_use "$on_disk"$'\n/dev/mapper/kp-dm')"
echo "Filename Type Size Used Priority" >"$blk/swaps"
# A name lsblk -r escapes has no kernel name; the partition below it, listed
# first, is reported by its holder (#200).
expect "in_use: below a device whose name lsblk escapes, its holder is reported first" "/dev/kp-disk1 is in use by kp-dm|0" \
    "$(with_devices in_use "$on_disk"$'\n/dev/mapper/kp\\x20dm')"
rm "$blk/kp-disk1/holders/kp-dm"
expect "in_use: holders that cannot be read count as in use" \
    "whether anything holds /dev/kp-none cannot be read ($blk/kp-none/holders)|0" \
    "$(with_devices in_use "$on_disk"$'\n/dev/kp-none')"
expect "in_use: a device without a kernel name counts as in use" \
    "whether anything holds /dev/kp-gone cannot be read: it has no kernel name|0" \
    "$(with_devices in_use "$on_disk"$'\n/dev/kp-gone')"
expect "in_use: devices that cannot be listed count as in use" \
    "the devices on /dev/kp-disk cannot be listed, so whether it is in use is not known|0" "$(with_devices in_use "")"
below=$'/dev/mapper/kp-dm\n/dev/kp-disk1\n/dev/kp-disk'
expect "roots: of a mapped device on a partition, only the whole disk" "/dev/kp-disk|0" "$(with_devices roots "$below")"
expect "roots: a device whose slaves cannot be read is printed as well" $'/dev/kp-disk\n/dev/kp-none|0' \
    "$(with_devices roots "$below"$'\n/dev/kp-none')"
expect "roots: a device without a kernel name is printed as well" $'/dev/kp-disk\n/dev/kp-gone|0' \
    "$(with_devices roots "$below"$'\n/dev/kp-gone')"
expect "roots: a device whose name lsblk escapes is printed with its whole disk" $'/dev/kp-disk\n/dev/mapper/kp\\x20dm|0' \
    "$(with_devices roots $'/dev/mapper/kp\\x20dm\n/dev/kp-disk1\n/dev/kp-disk')"
# not_local reads its listing before it decides (#200): one that fails is not
# a local disk.
expect "not_local: a local disk and its partition" "|1" "$(with_devices not_local $'kp-disk1 \nkp-disk usb')"
expect "not_local: a device built on a network block device" "nbd0 is a network block device|0" \
    "$(with_devices not_local $'kp-dm \nnbd0 ')"
expect "not_local: devices that cannot be listed are not taken for a local disk" \
    "the devices /dev/kp-disk is built on cannot be listed|0" "$(with_devices not_local "")"
# kept reads its listing before it looks for a label (#215): one that fails
# is not taken for a disk without kp-data or kp-backup.
expect "kept: a disk and its partition without either label" "|0" "$(with_devices kept "$on_disk")"
expect "kept: devices that cannot be listed are not taken for a disk without the labels" "|1" "$(with_devices kept "")"
expect "system_device: a device built on the disk of the running system belongs to it" \
    "it is on /dev/kp-disk, the disk holding the running system|0" "$(with_devices system_device "$below")"
expect "system_device: another whole disk does not" "|1" "$(with_devices system_device /dev/kp-other)"
expect "system_device: a disk whose devices cannot be listed counts as the system" \
    "the disk it lies on cannot be determined|0" "$(with_devices system_device "")"
expect "roots: devices that cannot be listed are not taken for no disk" "|1" "$(with_devices roots "")"
# system_disks reads the listing below each source of the running system
# before it compares (#224): read through a process substitution, a listing
# that failed dropped that system disk, and a device on it was not taken for
# the system. The running system: / on the partition /dev/kp-disk1, /var on
# the partition /dev/kp-other1 of another disk; with kp_fail=SOURCE the
# listing below SOURCE fails.
mkdir -p "$blk/kp-other1/holders" "$blk/kp-other1/slaves"
touch "$blk/kp-other1/partition"
with_system() {  # with_system FUNCTION [DEVICE]: FUNCTION of DEVICE, with the running system on /dev/kp-disk1 and /dev/kp-other1
    (
        # shellcheck disable=SC2034 # read by the function under test
        sys_block=$blk swaps=$blk/swaps
        # Every source is a block device; every other test runs as usual
        # (defined through eval: shellcheck cannot parse a function named [).
        eval '[() { case "$1 ${2-}" in "-b /dev/kp-"*) return 0 ;; esac; builtin [ "$@"; }'
        # shellcheck disable=SC2329 # called by the function under test
        findmnt() {
            case ${*: -1} in
                /) echo /dev/kp-disk1 ;;
                /var) echo /dev/kp-other1 ;;
                *) return 1 ;;
            esac
        }
        # shellcheck disable=SC2329 # called by the function under test
        lsblk() {
            local kp_dev=${*: -1}
            case $1 in
                -nrdo) echo "${kp_dev##*/}" ;;
                -nrspo)
                    [ "$kp_dev" != "${kp_fail-}" ] || return 32
                    case $kp_dev in
                        /dev/kp-disk1) printf '/dev/kp-disk1\n/dev/kp-disk\n' ;;
                        /dev/kp-other1) printf '/dev/kp-other1\n/dev/kp-other\n' ;;
                        *) echo "$kp_dev" ;;
                    esac
                    ;;
                *) return 1 ;;
            esac
        }
        out=$("$@" 2>/dev/null); rc=$?
        printf '%s|%s' "$out" "$rc"
    )
}
expect "system_disks: the whole disks below every system file system" $'/dev/kp-disk\n/dev/kp-other|0' "$(with_system system_disks)"
expect "system_disks: a source whose devices cannot be listed is named, and the disks are not known" \
    "/dev/kp-other1|1" "$(kp_fail=/dev/kp-other1 with_system system_disks)"
expect "system_device: a disk of the running system belongs to it" \
    "it is on /dev/kp-other, the disk holding the running system|0" "$(with_system system_device /dev/kp-other)"
expect "system_device: a disk that holds no system file system does not" "|1" "$(with_system system_device /dev/kp-third)"
expect "system_device: a disk of the running system whose listing failed counts as the system" \
    "the devices below /dev/kp-other1 cannot be listed, so the disks holding the running system are not known|0" \
    "$(kp_fail=/dev/kp-other1 with_system system_device /dev/kp-other)"
expect "system_device: so does any other disk, while a system disk is not known" \
    "the devices below /dev/kp-other1 cannot be listed, so the disks holding the running system are not known|0" \
    "$(kp_fail=/dev/kp-other1 with_system system_device /dev/kp-third)"

# Key files (E14): metadata only; owned by root and readable by root only.
keydir=$(mktemp -d "$work/keys.XXXXXX")
head -c 48 /dev/zero >"$keydir/ok"; chmod 0600 "$keydir/ok"
if [ "$(id -u)" = 0 ]; then
    expect "key file of root, 0600" "" "$(key_file_problem "$keydir/ok")"
    chmod 0400 "$keydir/ok"
    expect "key file of root, 0400 (a credential)" "" "$(key_file_problem "$keydir/ok")"
    chmod 0640 "$keydir/ok"
    expect "key file readable by its group" "its mode 640 lets others than root read it" "$(key_file_problem "$keydir/ok")"
else
    expect "key file not owned by root" "it is not owned by root" "$(key_file_problem "$keydir/ok")"
fi
ln -s "$keydir/ok" "$keydir/link"
expect "key file as symbolic link" "it is not a regular file" "$(key_file_problem "$keydir/link")"
mkdir "$keydir/dir"
expect "key file as directory" "it is not a regular file" "$(key_file_problem "$keydir/dir")"
expect "key file missing" "it is not a regular file" "$(key_file_problem "$keydir/none")"
printf 'LABEL=kp-data\nTYPE=ext4\nUUID=x\nENCRYPTION=luks2\n' >"$keydir/enc.env"
printf 'LABEL=kp-data\nTYPE=ext4\nUUID=x\nENCRYPTION=none\n' >"$keydir/plain.env"
printf 'LABEL=kp-data\nTYPE=ext4\nUUID=x\n' >"$keydir/p3.env"
yesno_enc() { if encrypted "$1"; then echo yes; else echo no; fi; }
expect "record of an encrypted disk" yes "$(yesno_enc "$keydir/enc.env")"
expect "record of an unencrypted disk" no "$(yesno_enc "$keydir/plain.env")"
expect "record written before encryption existed" no "$(yesno_enc "$keydir/p3.env")"
expect "no record" no "$(yesno_enc "$keydir/none.env")"

# The maintenance window: reloaded only when the disk's user file changes it.
window_generator=$work/generator
window_conf=$work/run/kamerplanter-update-apply.timer.d/50-window.conf
mkdir -p "${window_conf%/*}"
printf '[Timer]\nOnCalendar=*-*-* 03:00:00\n' >"$window_conf"
gen() {  # gen WINDOW [COMMAND]: a generator that runs COMMAND, then writes WINDOW
    cat >"$window_generator" <<EOF
#!/usr/bin/bash
${2-}
mkdir -p "\$1/kamerplanter-update-apply.timer.d"
printf '[Timer]\\nOnCalendar=*-*-* $1:00\\n' >"\$1/kamerplanter-update-apply.timer.d/50-window.conf"
EOF
    chmod +x "$window_generator"
}
stale() { if window_stale; then echo stale; else echo current; fi; }
gen 03:00; expect "same window: no reload" current "$(stale)"
gen 05:17; expect "window from the disk differs: reload" stale "$(stale)"
gen 05:17 'exit 1'; expect "generator fails: no reload" current "$(stale)"
gen 05:17; rm "$window_conf"; expect "no drop-in written at boot: reload" stale "$(stale)"

# SELinux labels by the bound paths.
calls=$work/restorecon.calls
selinuxenabled() { return 0; }
restorecon() { echo "restorecon $*" >>"$calls"; }
mnt=/var/mnt/kamerplanter-data new_dirs=()
: >"$calls"; first_use=1; relabel
expect "new disk: volumes relabelled throughout" \
    "restorecon /var/mnt/kamerplanter-data|restorecon -R /etc/kamerplanter /var/lib/kamerplanter/pinned /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data" \
    "$(paste -sd'|' "$calls")"
: >"$calls"; first_use=0; new_dirs=(/var/lib/containers/storage/volumes/x /var/lib/containers); relabel
expect "known disk: volume directories only, plus new system directories" \
    "restorecon /var/mnt/kamerplanter-data /var/lib/containers/storage/volumes/arangodb_data /var/lib/containers/storage/volumes/valkey_data /var/lib/containers/storage/volumes/x /var/lib/containers|restorecon -R /etc/kamerplanter /var/lib/kamerplanter/pinned" \
    "$(paste -sd'|' "$calls")"
selinuxenabled() { return 1; }
: >"$calls"; first_use=1; new_dirs=(); relabel
expect "SELinux disabled: nothing relabelled" "" "$(cat "$calls")"
unset -f selinuxenabled restorecon

# --- naming only from the system side (W2) ---
nrec=$(mktemp -d "$work/naming.XXXXXX")
cred_dir=$nrec/creds
mkdir -p "$cred_dir"
names() {  # names: name|force|other_name|conflict, and what naming says
    (
        records=$nrec naming_file=$nrec/naming.env user=$nrec/user.env CREDENTIALS_DIRECTORY=$cred_dir
        owner_problem() { :; }
        mountpoint() { return 1; }
        die() { echo "DIE: $1"; exit 1; }
        role_vars "${1:-data}"
        naming 2>"$nrec/err"
        printf '%s|%s|%s|%s' "$name" "$force" "$other_name" "$conflict"
        if [ -s "$nrec/err" ]; then printf ' [%s]' "$(cat "$nrec/err")"; fi
    )
}
A=/dev/disk/by-id/virtio-a B=/dev/disk/by-id/virtio-b C=/dev/disk/by-id/virtio-c
printf 'DATA_DISK=%s\nDATA_DISK_FORCE=1\nBACKUP_DISK=%s\n' "$A" "$B" >"$nrec/user.env"
expect "naming: no data disk: the user file lies on the system disk and names disks" "$A|1|$B|" "$(names)"
touch "$nrec/data.env"
expect "naming: data disk set up: the user file is ignored, and that is said" \
    "|0|| [$nrec/user.env sets DATA_DISK DATA_DISK_FORCE, which is ignored there: that file lies on the data disk; name the data disk with: /usr/libexec/kamerplanter/disks name data PATH [force] (in $nrec/naming.env), or as the credential kamerplanter.data-disk]" \
    "$(names)"
expect "naming: data disk set up: BACKUP_DISK of the user file is ignored" "|0|| [$nrec/user.env sets BACKUP_DISK, which is ignored there: that file lies on the data disk; name the backup disk with: /usr/libexec/kamerplanter/disks name backup PATH [force] (in $nrec/naming.env), or as the credential kamerplanter.backup-disk]" \
    "$(names backup)"
printf 'DATA_DISK=\nDATA_DISK_FORCE=0\n' >"$nrec/user.env"
expect "naming: empty settings in the user file are nothing to ignore" "|0||" "$(names)"
printf 'DATA_DISK=%s\nBACKUP_DISK=%s\nBACKUP_DISK_FORCE=1\n' "$C" "$B" >"$nrec/naming.env"
expect "naming: the naming file on the system disk names disks" "$C|0|$B|" "$(names)"
expect "naming: and forces a format" "$B|1|$C|" "$(names backup)"
printf '%s\n' "$A" >"$cred_dir/kamerplanter.data-disk"
expect "naming: credential and naming file differ: a conflict" \
    "$A|0|$B|the credential kamerplanter.data-disk=$A and DATA_DISK in $nrec/naming.env=$C name different disks" "$(names)"
printf 'DATA_DISK=%s\n' "$A" >"$nrec/naming.env"
expect "naming: credential and naming file agree" "$A|0||" "$(names)"
rm "$nrec/data.env"; printf 'DATA_DISK=%s\n' "$B" >"$nrec/user.env"
expect "naming: no data disk: a differing user file is a conflict as before" \
    "$A|0||the credential kamerplanter.data-disk=$A and the setting DATA_DISK=$B name different disks" "$(names)"
rm "$cred_dir/kamerplanter.data-disk"
printf 'DATA_DISK=%s\n' "$(printf '/dev/disk/by-id/x\033[2J')" >"$nrec/naming.env"
expect "naming: a conflict is shown without control characters" \
    "DATA_DISK in $nrec/naming.env=/dev/disk/by-id/x?[2J and the setting DATA_DISK=$B name different disks" "$(names | cut -d'|' -f4)"
# A console message cannot start an agetty escape (#117).
expect "console message: backslashes doubled, control characters masked" \
    'kp\\e{red}x\\\\y?z' "$(issue_text 'kp\e{red}x\\y'$'\033''z')"
# report writes it so, the hint as well, readable to agetty, through a
# temporary file it leaves nothing of.
report_dir=$work/report/issue.d
expect "console message: report doubles the backslashes and masks the control characters of message and hint" \
    "0|Kamerplanter: kp\\\\e{red}x\\\\\\\\y?z|  hint\\\\e{red}a\\\\\\\\b?c|  details: systemctl status kamerplanter-data-disk.service||644|40-kamerplanter-data-disk.issue" \
    "$(
        issue=$report_dir/40-kamerplanter-data-disk.issue unit=kamerplanter-data-disk.service
        # shellcheck disable=SC2329 # called by report
        agetty() { :; }
        report 'kp\e{red}x\\y'$'\033''z' 'hint\e{red}a\\b'$'\033''c'
        echo "$?"
    )|$(paste -sd'|' "$report_dir/40-kamerplanter-data-disk.issue")|$(stat -c %a "$report_dir/40-kamerplanter-data-disk.issue")|$(searched "$report_dir" -mindepth 1 -printf "%f\n" | sort | paste -sd,)"
rm "$nrec/naming.env" "$nrec/user.env"
expect "naming: nothing named" "|0||" "$(names)"

naming_owner=$(mktemp "$work/naming.XXXXXX")
expect "naming file: missing is fine" "" "$(owner_problem "$work/none" "the naming file")"
if [ "$(id -u)" = 0 ]; then
    chmod 0600 "$naming_owner"
    expect "naming file: root, 0600" "" "$(owner_problem "$naming_owner" "the naming file")"
    chmod 0664 "$naming_owner"
    expect "naming file: writable by its group" "the naming file $naming_owner has the mode 664, which lets others than root change it" "$(owner_problem "$naming_owner" "the naming file")"
else
    expect "naming file: not owned by root" "the naming file $naming_owner is not owned by root" "$(owner_problem "$naming_owner" "the naming file")"
fi
ln -s "$naming_owner" "$work/naming.link"
expect "naming file: a link is refused" "the naming file $work/naming.link is not a regular file" "$(owner_problem "$work/naming.link" "the naming file")"

# --- a force is used once per device, not per path (S7) ---
expect "identity: the WWN" "wwn:0x5000c500a1b2c3d4" "$(device_identity 0x5000c500a1b2c3d4 S3Z1NB0K '' 8:16)"
expect "identity: the serial without a WWN" "serial:kpdata" "$(device_identity '' kpdata '' 252:16)"
expect "identity: a partition by its number" "serial:S3Z1NB0K:part2" "$(device_identity '' S3Z1NB0K 2 8:18)"
expect "identity: the device number without either" "devno:7:3" "$(device_identity '' '' '' 7:3)"
expect "identity: unprintable characters replaced" "serial:a?b" "$(device_identity '' $'a\nb' '' 8:0)"

# --- the disk selected is checked again, locked, before it is wiped or formatted ---
expect "same disk: nothing changed" "" "$(identity_problem /dev/sdb 8:16 serial:A /dev/sdb 8:16 serial:A)"
expect "same disk: the naming leads elsewhere" "it leads to /dev/sdc now, not to /dev/sdb" \
    "$(identity_problem /dev/sdb 8:16 serial:A /dev/sdc 8:32 serial:B)"
expect "same disk: the naming leads nowhere" "it leads to no device now, not to /dev/sdb" \
    "$(identity_problem /dev/sdb 8:16 serial:A '' '' '')"
expect "same disk: renumbered" "/dev/sdb has the device number 8:32 now, not 8:16" \
    "$(identity_problem /dev/sdb 8:16 serial:A /dev/sdb 8:32 serial:A)"
expect "same disk: gone" "/dev/sdb has the device number none now, not 8:16" \
    "$(identity_problem /dev/sdb 8:16 serial:A /dev/sdb '' devno:)"
expect "same disk: another disk under the same name and number" "/dev/sdb is serial:B now, not serial:A" \
    "$(identity_problem /dev/sdb 8:16 serial:A /dev/sdb 8:16 serial:B)"
expect "same disk: a partition of another disk" "/dev/sdb1 is wwn:0x2:part1 now, not wwn:0x1:part1" \
    "$(identity_problem /dev/sdb1 8:17 wwn:0x1:part1 /dev/sdb1 8:17 wwn:0x2:part1)"
same_disk_with() {  # same_disk_with NOW_DEV NOW_DEVNO NOW_IDENT NOW_NODE [named]: same_disk on /dev/sdb 8:16 serial:A node 5:100, with the naming, lsblk, sysfs and the node faked
    (
        name=/dev/disk/by-id/usb-a now_dev=$1 now_devno=$2 now_ident=$3 now_node=$4
        unset disk_lock
        readlink() { printf '%s\n' "$now_dev"; }
        lsblk_field() { printf '%s' "$now_devno"; }
        identity_of() { printf '%s' "$now_ident"; }
        device_node() { printf '%s' "$now_node"; }
        die() { echo "die: $1"; exit 1; }
        same_disk /dev/sdb 8:16 serial:A 5:100 "${5-}"
        echo written
    )
}
expect "same disk: the write goes ahead" written "$(same_disk_with /dev/sdb 8:16 serial:A 5:100)"
expect "same disk: another disk stops the start before the write" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb) is not formatted, as it is no longer the disk selected: /dev/sdb is serial:B now, not serial:A; nothing is written to it" \
    "$(same_disk_with /dev/sdb 8:16 serial:B 5:100)"
expect "same disk: a disk without serial replaced under the same number stops the start" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb) is not formatted, as it is no longer the disk selected: /dev/sdb is another device node now: a disk replaced it; nothing is written to it" \
    "$(same_disk_with /dev/sdb 8:16 serial:A 5:200)"
expect "same disk: a naming that leads elsewhere stops the start before the write" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb) is not formatted, as it is no longer the disk selected: it leads to /dev/sdc now, not to /dev/sdb; nothing is written to it" \
    "$(same_disk_with /dev/sdc 8:16 serial:A 5:100 named)"
expect "same disk: after the first write the naming is not looked at again" written "$(same_disk_with /dev/sdc 8:16 serial:A 5:100)"
expect "same disk: once a write has begun, the message says so instead of nothing written (#112)" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb) is not formatted, as it is no longer the disk selected: /dev/sdb is serial:B now, not serial:A; the forced wipe of its signatures has begun; nothing more is written to it" \
    "$(
        disk_written='the forced wipe of its signatures has begun'
        same_disk_with /dev/sdb 8:16 serial:B 5:100
    )"
expect "same disk: nothing recorded to compare with stops the start" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb) cannot be identified: it had no device number or node when it was selected; nothing is written to it" \
    "$(
        (
            name=/dev/disk/by-id/usb-a
            unset disk_lock
            die() { echo "die: $1"; exit 1; }
            same_disk /dev/sdb 8:16 serial:A ''
            echo written
        )
    )"
expect "same disk: the locked whole disk replaced stops the start" \
    "die: /dev/disk/by-id/usb-a (/dev/sdb1) is not formatted, as it is no longer the disk selected: /dev/sdb, which is locked, is another device node now: a disk replaced it; nothing is written to it" \
    "$(
        (
            name=/dev/disk/by-id/usb-a disk_lock=9 disk_lock_whole=/dev/sdb disk_lock_node=5:100
            lsblk_field() { printf 8:17; }
            identity_of() { printf serial:A:part1; }
            device_node() { if [ "$1" = /dev/sdb ]; then printf 5:200; else printf 5:101; fi; }
            die() { echo "die: $1"; exit 1; }
            same_disk /dev/sdb1 8:17 serial:A:part1 5:101
            echo written
        )
    )"
lockee=$work/disk.img
: >"$lockee"
locked_by_other() { if flock -n -x "$lockee" true; then echo free; else echo locked; fi; }
expect "lock: taken on the device, released by unlock_disk" "locked|free" "$(
    (
        lsblk_field() { :; }
        die() { echo "die: $1"; exit 1; }
        lock_disk "$lockee"
        printf '%s|' "$(locked_by_other)"
        unlock_disk
        locked_by_other
    )
)"
expect "lock: held by another program, the start stops without writing" \
    "die: $lockee, holding /dev/disk/by-id/usb-a, is locked by another program; it is not formatted; nothing is written to it" "$(
    (
        exec 8<"$lockee"
        flock -x 8
        name=/dev/disk/by-id/usb-a wait_seconds=0
        lsblk_field() { :; }
        die() { echo "die: $1"; exit 1; }
        lock_disk "$lockee"
        echo written
    )
)"

expect "lock: a partition whose disk cannot be found stops the start" \
    "die: /dev/sdb1, holding /dev/disk/by-id/usb-a, is a partition whose disk cannot be found to lock it; it is not formatted; nothing is written to it" "$(
    (
        name=/dev/disk/by-id/usb-a
        lsblk_field() { if [ "$2" = TYPE ]; then printf part; fi; }
        kname() { printf sdb1; }
        die() { echo "die: $1"; exit 1; }
        lock_disk /dev/sdb1
        echo written
    )
)"

# The order of the steps in set_up that destroy what a disk holds (#96): the
# lock is taken, the disk and its content are checked again under it, the
# force is recorded before the wipe, each write follows a same_disk, and the
# lock is let go only once the raw device is written; a file system inside a
# container is made under the lock as well, also in an empty container found
# at the start (#112). Everything that reaches
# the disk or the system is a function here that writes its step to
# setup_calls; set_up itself, role_vars, disk_path_ok and kept run as they
# ship. tree lists /dev/sdb and its partition, counting its calls; with
# kp_tree_fail=N its Nth call fails (#215): in_use lists first (call 1), kept
# next (2), in_use again under the lock (3), then the forced wipe (4).
setup_calls=$work/setup-calls
set_up_order() {  # set_up_order ACTION [keyed|forced-dir]: the steps set_up takes for the decision ACTION (wipe, format or unlock) on /dev/sdb, comma-separated
    : >"$setup_calls"
    (
        sb=$(mktemp -d "$work/setup.XXXXXX")
        records=$sb/records keys=$sb/keys setup_state=$sb/state setup_decision=$1
        role_vars data
        name=/dev/disk/by-id/virtio-a conflict='' other_name='' force=1 wait_seconds=0 supplied=()
        if [ "${2-}" = keyed ]; then echo k >"$sb/key"; supplied=("$sb/key"); fi
        # unlock: the disk carries a LUKS2 container with nothing inside yet.
        if [ "$1" = unlock ]; then echo luks >"$setup_state"; fi
        step() { echo "$*" >>"$setup_calls"; }
        # The named disk exists and is a block device; every other test runs
        # as usual. Defined through eval: shellcheck cannot parse a function
        # named [.
        eval '[() { case "$1 ${2-}" in "-e $name" | "-b /dev/sdb") return 0 ;; esac; builtin [ "$@"; }'
        readlink() { echo /dev/sdb; }
        udevadm() { step settle; }
        system_data() { :; }
        lsblk_field() { printf 8:16; }
        device_node() { printf 5:100; }
        identity_of() { printf serial:A; }
        not_local() { return 1; }
        # kp_system_fail: the devices below /dev/vda3, a file system of the
        # running system, cannot be listed; system_device runs as it ships.
        if [ -n "${kp_system_fail-}" ]; then
            system_disks() { echo /dev/vda3; return 1; }
        else
            system_device() { return 1; }
        fi
        mapping_on() { return 1; }
        tree() {
            local kp_n
            kp_n=$(($(cat "$sb/tree-calls" 2>/dev/null || echo 0) + 1))
            echo "$kp_n" >"$sb/tree-calls"
            [ "$kp_n" != "${kp_tree_fail-}" ] || return 32
            printf '/dev/sdb\n/dev/sdb1\n'
        }
        in_use() {
            step in_use
            tree "$1" >/dev/null || { echo "the devices on $1 cannot be listed"; return 0; }
            return 1
        }
        probe() {
            case $1/$(cat "$setup_state" 2>/dev/null) in
                /dev/mapper/*/luks) fs_type='' fs_label='' fs_uuid='' ;;
                */luks) fs_type=crypto_LUKS fs_label=$label fs_uuid=L ;;
                */ext4) fs_type=ext4 fs_label=$label fs_uuid=U ;;
                *) fs_type=xfs fs_label='' fs_uuid=X ;;
            esac
        }
        signatures() { step signatures; echo xfs; }
        setup_action() { echo "$setup_decision"; }
        lock_disk() { step lock; }
        unlock_disk() { step unlock; }
        same_disk() { step "same_disk${5:+ $5}"; }
        wipefs() { step "wipefs ${!#}"; }
        cryptsetup() { step "cryptsetup $1"; echo luks >"$setup_state"; }
        open_disk() { step open; }
        mkfs.ext4() { step "mkfs ${!#}"; echo ext4 >"$setup_state"; }
        eval "shipped_replace() $(declare -f replace | tail -n +2)"
        replace() { step "replace ${1##*/}"; cat >"$1"; }
        # forced-dir: the record of the forced formats is a directory, and
        # replace runs as it ships.
        if [ "${2-}" = forced-dir ]; then
            mkdir -p "$records/forced"
            replace() { shipped_replace "$@"; }
        fi
        log_event() { :; }
        keep_key() { step keep_key; }
        mount_disk() { step "mount $1"; }
        die() { step "die: $1"; exit 1; }
        set_up >/dev/null 2>&1
    )
    paste -sd, "$setup_calls"
}
expect "set_up order: a forced wipe is checked again under the lock, recorded first, and each write follows a same_disk" \
    "settle,in_use,signatures,lock,same_disk named,in_use,signatures,replace forced,same_disk,wipefs /dev/sdb1,same_disk,wipefs /dev/sdb,same_disk,mkfs /dev/sdb,unlock,settle,replace data.env,mount /dev/sdb" \
    "$(set_up_order wipe)"
expect "set_up order: an encrypted format writes the container under the lock, and formats inside it under the lock again" \
    "settle,in_use,signatures,lock,same_disk named,in_use,signatures,same_disk,cryptsetup luksFormat,unlock,settle,open,lock,same_disk,mkfs /dev/mapper/kamerplanter-data,unlock,settle,replace data.env,keep_key,mount /dev/mapper/kamerplanter-data" \
    "$(set_up_order format keyed)"
expect "set_up order: an empty container is looked into and formatted under the lock, the disk checked again, naming included (#112)" \
    "settle,in_use,signatures,open,lock,wipefs /dev/mapper/kamerplanter-data,same_disk named,mkfs /dev/mapper/kamerplanter-data,unlock,settle,replace data.env,keep_key,mount /dev/mapper/kamerplanter-data" \
    "$(set_up_order unlock keyed)"
# Without -T the rename moved the record into a directory in its place and
# succeeded: the force was never recorded, and applied again (#162).
expect "set_up order: a force that cannot be recorded (a directory in the record's place) stops before the wipe" \
    "settle,in_use,signatures,lock,same_disk named,in_use,signatures,die: /dev/disk/by-id/virtio-a (/dev/sdb) is not formatted: the forced format could not be recorded in SB/records/forced; nothing is written to it" \
    "$(set_up_order wipe forced-dir | sed "s|$work/setup\.[[:alnum:]]*|SB|g")"
# kept and the forced wipe read their listing before they act on it (#215):
# a listing that fails only there, after in_use listed the same disk, stops
# set_up. Read through a process substitution, the failure went unseen: kept
# saw no label, and the wipe left the devices it did not read.
expect "set_up: a listing that fails only for kept stops set_up before the signatures are read" \
    "settle,in_use,die: /dev/disk/by-id/virtio-a (/dev/sdb) is not used as data disk: the devices on it cannot be listed, so whether it carries kp-data or kp-backup is not known; nothing is written to it" \
    "$(kp_tree_fail=2 set_up_order wipe)"
expect "set_up: a listing that fails only for the forced wipe stops it before the force is recorded and before any write" \
    "settle,in_use,signatures,lock,same_disk named,in_use,signatures,die: /dev/disk/by-id/virtio-a (/dev/sdb) is not formatted: the devices on it cannot be listed again under the lock; nothing is written to it" \
    "$(kp_tree_fail=4 set_up_order wipe)"
expect "set_up: a listing that fails only for in_use under the lock stops the format (unchanged)" \
    "settle,in_use,signatures,lock,same_disk named,in_use,die: /dev/disk/by-id/virtio-a (/dev/sdb) is not formatted: the devices on /dev/sdb cannot be listed" \
    "$(kp_tree_fail=3 set_up_order wipe)"
# system_device counts a disk as the system while the devices below a system
# file system cannot be listed (#224): set_up stops before it looks at what
# the disk holds.
expect "set_up: a system file system whose devices cannot be listed stops set_up before anything is looked at" \
    "settle,die: /dev/disk/by-id/virtio-a (/dev/sdb) is not used as data disk: the devices below /dev/vda3 cannot be listed, so the disks holding the running system are not known" \
    "$(kp_system_fail=1 set_up_order wipe)"

# A disk set up already is found by label and UUID and checked on every
# start (find_and_mount). While the devices below a system file system
# cannot be listed it is not mounted, and the services stay stopped (die),
# as when the disk of the running system cannot be determined at all (#224):
# before, that system disk dropped out unseen, the disk was compared with
# the other system disks only, and mounted.
mount_found() {  # mount_found [SOURCE]: what find_and_mount does with the data disk /dev/vdb, the running system on /dev/vda3 (/) and /dev/vdc1 (/var), the listing below SOURCE failing
    (
        mb=$(mktemp -d "$work/mount.XXXXXX")
        records=$mb/records keys=$mb/keys
        role_vars data
        mkdir -p "$records" "$mb/sys/vda3" "$mb/sys/vda/slaves" "$mb/sys/vdb/slaves" "$mb/sys/vdc1" "$mb/sys/vdc/slaves"
        touch "$mb/sys/vda3/partition" "$mb/sys/vdc1/partition"
        printf 'UUID=%s\nTYPE=ext4\n' "$uuid" >"$record"
        # shellcheck disable=SC2034 # read by the function under test
        sys_block=$mb/sys swaps=$mb/swaps name='' supplied=() wait_seconds=0
        echo "Filename Type Size Used Priority" >"$swaps"
        kp_fail=${1-}
        udevadm() { :; }
        blkid() { printf 'DEVNAME=/dev/vdb\nLABEL=kp-data\nUUID=%s\nTYPE=ext4\n' "$uuid"; }
        eval '[() { case "$1 ${2-}" in "-b /dev/vd"*) return 0 ;; esac; builtin [ "$@"; }'
        findmnt() {
            case ${*: -1} in
                /) echo /dev/vda3 ;;
                /var) echo /dev/vdc1 ;;
            esac
        }
        lsblk() {
            local kp_dev=${*: -1}
            case $1 in
                -nrdo) echo "${kp_dev##*/}" ;;
                -nrspo)
                    [ "$kp_dev" != "$kp_fail" ] || return 32
                    case $kp_dev in
                        /dev/vda3) printf '/dev/vda3\n/dev/vda\n' ;;
                        /dev/vdc1) printf '/dev/vdc1\n/dev/vdc\n' ;;
                        *) echo "$kp_dev" ;;
                    esac
                    ;;
                *) return 1 ;;
            esac
        }
        not_local() { return 1; }
        probe() { fs_type=ext4 fs_label=kp-data fs_uuid=$uuid; }
        mount_disk() { echo "mount $1"; }
        die() { echo "die: $1"; exit 1; }
        find_and_mount 2>/dev/null
    )
}
expect "find_and_mount: a set-up data disk beside the system disk is mounted" "mount /dev/vdb" "$(mount_found)"
expect "find_and_mount: a system file system whose devices cannot be listed stops the mount" \
    "die: the kp-data disk /dev/vdb is not used: the devices below /dev/vdc1 cannot be listed, so the disks holding the running system are not known" \
    "$(mount_found /dev/vdc1)"

# --- no key on the kernel command line (W5) ---
cmd=$work/cmdline
on_cmdline() { printf '%s\n' "$1" >"$cmd"; if cmdline_key "$cmd" "$2"; then echo refused; else echo fine; fi; }
expect "cmdline: a key credential for the data disk" refused "$(on_cmdline 'BOOT_IMAGE=/vmlinuz ro systemd.set_credential=kamerplanter.data-disk-key:secret quiet' data)"
expect "cmdline: a binary key credential" refused "$(on_cmdline 'ro systemd.set_credential_binary=kamerplanter.backup-disk-key:c2VjcmV0' backup)"
expect "cmdline: at the start, quoted" refused "$(on_cmdline '"systemd.set_credential=kamerplanter.data-disk-key:a b"' data)"
expect "cmdline: for the initrd" refused "$(on_cmdline 'rd.systemd.set_credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: the other disk's key does not count" fine "$(on_cmdline 'systemd.set_credential=kamerplanter.backup-disk-key:x' data)"
expect "cmdline: the disk naming may come this way" fine "$(on_cmdline 'systemd.set_credential=kamerplanter.data-disk:/dev/disk/by-id/x' data)"
expect "cmdline: a similar parameter" fine "$(on_cmdline 'xsystemd.set_credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: dashes for underscores in the parameter" refused "$(on_cmdline 'ro systemd.set-credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: binary with a dash" refused "$(on_cmdline 'systemd.set-credential-binary=kamerplanter.data-disk-key:eA==' data)"
expect "cmdline: binary mixed" refused "$(on_cmdline 'systemd.set_credential-binary=kamerplanter.data-disk-key:eA==' data)"
expect "cmdline: initrd with dashes" refused "$(on_cmdline 'rd.systemd.set-credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: quoted value" refused "$(on_cmdline 'systemd.set_credential="kamerplanter.data-disk-key:a b" quiet' data)"
expect "cmdline: quotes inside the credential name" refused "$(on_cmdline 'systemd.set_credential=kamerplanter."data"-disk-key:x' data)"
expect "cmdline: quotes inside the parameter name" refused "$(on_cmdline 'sys"temd".set_credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: tab before it" refused "$(on_cmdline $'ro\tsystemd.set_credential=kamerplanter.data-disk-key:x' data)"
expect "cmdline: dash and underscore are not the same in the credential name" fine "$(on_cmdline 'systemd.set_credential=kamerplanter.data_disk_key:x' data)"
expect "cmdline: an unrelated credential" fine "$(on_cmdline 'systemd.set-credential=io.systemd.firstboot.locale:de_DE systemd.set_credential=kamerplanter.data-disk-keyring:x' data)"
expect "cmdline: the name inside a quoted value of another parameter" fine "$(on_cmdline 'foo="systemd.set_credential=kamerplanter.data-disk-key:x"' data)"
expect "cmdline: no command line" fine "$(if cmdline_key "$work/none" data; then echo refused; else echo fine; fi)"

# --- the data of an opened container must be encrypted as set up ---
status_ok=$'/dev/mapper/kamerplanter-data is active.\n  type:    LUKS2\n  cipher:  aes-xts-plain64\n  keysize: 512 [bits]\n  key location: keyring\n  device:  /dev/vdb'
expect "cipher: as set up" "" "$(cipher_problem "$status_ok" aes-xts-plain64 512)"
expect "cipher: older cryptsetup says bits without brackets" "" "$(cipher_problem "${status_ok/512 \[bits\]/512 bits}" aes-xts-plain64 512)"
expect "cipher: cipher_null is refused" "its data is not encrypted (cipher_null)" \
    "$(cipher_problem "${status_ok/aes-xts-plain64/cipher_null-ecb}" aes-xts-plain64 512)"
expect "cipher: another cipher" "its data is encrypted with aes-cbc-essiv:sha256 and a key of 512 bits, not with aes-xts-plain64 and 512 bits as it was set up" \
    "$(cipher_problem "${status_ok/aes-xts-plain64/aes-cbc-essiv:sha256}" aes-xts-plain64 512)"
expect "cipher: a shorter key" "its data is encrypted with aes-xts-plain64 and a key of 256 bits, not with aes-xts-plain64 and 512 bits as it was set up" \
    "$(cipher_problem "${status_ok/512/256}" aes-xts-plain64 512)"
expect "cipher: nothing known about it" "its data is encrypted with an unknown cipher and a key of unknown bits, not with aes-xts-plain64 and 512 bits as it was set up" \
    "$(cipher_problem "/dev/mapper/kamerplanter-data is inactive." aes-xts-plain64 512)"
expect "cipher: the set-up uses what is checked" "aes-xts-plain64 512" "$luks_cipher $luks_key_bits"

# --- the system disk's copy is deleted only in a namespace of its own (S6) ---
out=$( (cmd_clean_underneath) 2>&1 ); rc=$?
expect "clean-underneath: refused in the system's mount namespace" "1|clean-underneath runs only in a mount namespace of its own (disks cleanup)" "$rc|$out"

# The writers' check (configure, the update guard).
placed() { if data_disk_placed; then echo placed; else echo "not placed"; fi; }
data_disk_record=$work/none.env
expect "no data disk set up: the system disk is used" placed "$(placed)"
data_disk_record=$work/data.env data_disk_mount=$work/mnt
touch "$data_disk_record"; mkdir -p "$data_disk_mount"
expect "data disk set up, not mounted: nothing is written" "not placed" "$(placed)"

# --- release comparison and marker (spec/update-and-rollback/ A4, A7; E13) ---
yesno() { if "$@"; then echo yes; else echo no; fi; }
expect "forward: newer release follows" yes "$(yesno forward 1.3 1.2)"
expect "forward: patch release follows" yes "$(yesno forward 1.2.1 1.2)"
expect "forward: v prefix is the same release" no "$(yesno forward v1.2 1.2)"
expect "forward: same release does not follow" no "$(yesno forward 1.2 1.2)"
expect "forward: older release does not follow" no "$(yesno forward 1.10 1.11)"
expect "forward: numeric, not lexical order" yes "$(yesno forward 1.10 1.9)"
expect "forward: development build never follows a release" no "$(yesno forward dev 1.2)"
expect "forward: anything follows a development build" yes "$(yesno forward 0.1 dev)"

expect "no marker: no release refused" no "$(yesno marker_refuses '' 1.2)"
expect "no marker: development build runs" no "$(yesno marker_refuses '' dev)"
expect "marker of a newer release refuses" yes "$(yesno marker_refuses 1.3 1.2)"
expect "marker of a newer patch release refuses" yes "$(yesno marker_refuses 1.2.1 1.2)"
expect "marker of the same release does not refuse" no "$(yesno marker_refuses 1.2 1.2)"
expect "marker of the same release with v does not refuse" no "$(yesno marker_refuses 1.2 v1.2)"
expect "marker of an older release does not refuse" no "$(yesno marker_refuses 1.2 1.3)"
expect "development build refused on a disk of the oldest release" yes "$(yesno marker_refuses 0.1 dev)"
expect "unversioned build refused on a marked disk" yes "$(yesno marker_refuses 1.0 unversioned)"
expect "unreadable marker refuses a release" yes "$(yesno marker_refuses unreadable 9.9)"
expect "unreadable marker refuses a development build" yes "$(yesno marker_refuses unreadable dev)"

expect "release marks an unmarked disk" yes "$(yesno marker_raises 1.2 '')"
expect "newer release raises the marker" yes "$(yesno marker_raises 1.3 1.2)"
expect "same release leaves the marker" no "$(yesno marker_raises 1.2 1.2)"
expect "older release (allowed by override) never lowers the marker" no "$(yesno marker_raises 1.2 1.3)"
expect "release replaces an unreadable marker" yes "$(yesno marker_raises 1.2 unreadable)"
expect "development build never raises a release's marker" no "$(yesno marker_raises dev 0.1)"
expect "development build leaves an unmarked disk unmarked" no "$(yesno marker_raises dev '')"

overrides=$work/downgrades
printf '1.4 1.3 2026-11-14T10:00:00Z\nunreadable 1.2 2026-11-14T11:00:00Z\n1.4 dev 2026-11-14T12:00:00Z\n' >"$overrides"
expect "override holds for its pair" yes "$(yesno downgrade_allowed 1.4 1.3 "$overrides")"
expect "override not for another running release" no "$(yesno downgrade_allowed 1.4 1.2 "$overrides")"
expect "override not for another disk release" no "$(yesno downgrade_allowed 1.5 1.3 "$overrides")"
expect "override not for the reversed pair" no "$(yesno downgrade_allowed 1.3 1.4 "$overrides")"
expect "override no prefix match" no "$(yesno downgrade_allowed 1.4 1.3.1 "$overrides")"
expect "override of an unreadable marker" yes "$(yesno downgrade_allowed unreadable 1.2 "$overrides")"
expect "override for a development build" yes "$(yesno downgrade_allowed 1.4 dev "$overrides")"
expect "no overrides recorded" no "$(yesno downgrade_allowed 1.4 1.3 "$work/none")"

# Reading the marker: only from a set-up, mounted disk; only a release.
mountpoint() { [ "${!#}" = "$data_disk_mount" ] && [ -e "$data_disk_mount/.mounted" ]; }
data_disk_marker=$data_disk_mount/release
marker() { data_disk_release; echo "|$?"; }
data_disk_record=$work/none.env
expect "marker: no data disk set up" "|0" "$(marker)"
data_disk_record=$work/data.env
expect "marker: disk set up, not mounted" "|0" "$(marker)"
touch "$data_disk_mount/.mounted"
expect "marker: mounted disk without marker" "|0" "$(marker)"
printf '1.4\n' >"$data_disk_marker"
expect "marker: release" "1.4|0" "$(marker)"
printf 'v1.4.2' >"$data_disk_marker"
expect "marker: v prefix and no line break" "1.4.2|0" "$(marker)"
printf '1.4\nsomething else\n' >"$data_disk_marker"
expect "marker: first line only" "1.4|0" "$(marker)"
printf 'dev\n' >"$data_disk_marker"
expect "marker: no release is unreadable" "unreadable|0" "$(marker)"
: >"$data_disk_marker"
expect "marker: empty is unreadable" "unreadable|0" "$(marker)"
head -c 200 /dev/zero | tr '\0' 1 >"$data_disk_marker"
expect "marker: overlong is unreadable" "unreadable|0" "$(marker)"
rm "$data_disk_marker"; printf '1.4\n' >"$work/elsewhere"; ln -s "$work/elsewhere" "$data_disk_marker"
expect "marker: symbolic link is unreadable" "unreadable|0" "$(marker)"
rm "$data_disk_marker"; ln -s "$work/nowhere" "$data_disk_marker"
expect "marker: dangling symbolic link is unreadable" "unreadable|0" "$(marker)"
rm "$data_disk_marker"; mkdir "$data_disk_marker"
expect "marker: directory is unreadable" "unreadable|0" "$(marker)"
unset -f mountpoint

# --- moving the system disk's data onto a data disk (E11) ---
tr_() { local n; n=$(move_transition "$1" "$2"); echo "${n:-refused}"; }
expect "move: begins without a record" copying "$(tr_ none start)"
expect "move: an interrupted copy starts over" copying "$(tr_ copying start)"
expect "move: a failed move starts again once named anew" copying "$(tr_ failed start)"
expect "move: complete copy is moved" moved "$(tr_ copying copied)"
expect "move: a copy that cannot be made is abandoned" failed "$(tr_ copying abandon)"
expect "move: healthy from the disk" verified "$(tr_ moved healthy)"
expect "move: unhealthy from the disk falls back" falling-back "$(tr_ moved unhealthy)"
expect "move: back on the system copy" failed "$(tr_ falling-back returned)"
expect "move: system copy deleted after verification" cleaned "$(tr_ verified cleaned)"
expect "move: no deletion before the health check" refused "$(tr_ moved cleaned)"
expect "move: no deletion while copying" refused "$(tr_ copying cleaned)"
expect "move: no deletion after a fallback" refused "$(tr_ failed cleaned)"
expect "move: no new move over a disk in use" refused "$(tr_ moved start)"
expect "move: no new move over a verified one" refused "$(tr_ verified start)"
expect "move: no new move over a cleaned one" refused "$(tr_ cleaned start)"
expect "move: no health result while copying" refused "$(tr_ copying healthy)"
expect "move: no fallback once verified" refused "$(tr_ verified unhealthy)"
expect "move: no fallback once cleaned" refused "$(tr_ cleaned unhealthy)"
expect "move: nothing returns without a fallback" refused "$(tr_ moved returned)"
expect "move: unknown state" refused "$(tr_ bogus start)"

# U1: the whole table of move_transition, so that a change to the first move
# shows here (R8 leaves it as it is).
golden=''
for st in none copying moved verified cleaned falling-back failed; do
    for ev in start copied abandon healthy unhealthy returned cleaned; do
        n=$(move_transition "$st" "$ev")
        if [ -n "$n" ]; then golden+="$st/$ev=$n "; fi
    done
done
expect "move: the whole table of the first move" \
    "none/start=copying copying/start=copying copying/copied=moved copying/abandon=failed moved/healthy=verified moved/unhealthy=falling-back verified/cleaned=cleaned falling-back/returned=failed failed/start=copying " \
    "$golden"
# U2: the fields of move.env, MOVE_ID last, so that a record of an older
# release, which lacks it, reads the same.
expect "move: the fields of the record, MOVE_ID last" \
    "STATE UUID NAMED STARTED MOVED VERIFIED CLEANED FAILED REASON IGNORED_NAME MOVE_ID" "${move_fields[*]}"

# U3: whether an adopted disk may be emptied for a move (R8). Arguments:
# UUID KNOWN OURS DISK_APPLIANCE DISK_MOVE REUSABLE FORCE ENTRY...
ours=aaaaaaaa-1111-4222-8333-444444444444
other=bbbbbbbb-1111-4222-8333-444444444444
mid=cccccccc-1111-4222-8333-444444444444
mid_old=dddddddd-1111-4222-8333-444444444444
former="refuse it is a former disk of this appliance: a move onto it is over (it completed, or a later move began), so it may hold a complete copy of the data"
expect "move target: blank file system" ok "$(move_target "$uuid" '' "$ours" '' '' '' 0)"
expect "move target: blank file system, no appliance ID yet" ok "$(move_target "$uuid" '' '' '' '' '' 0)"
expect "move target: a move of this appliance that never completed" ok \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid" "$mid" 0 etc move-id volumes)"
expect "move target: IDs compare case-blind" ok \
    "$(move_target "${uuid^^}" '' "${ours^^}" "$ours" "${mid^^}" "$mid" 0 move-id)"
expect "move target: a former data disk needs the force" "$former" \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid_old" "$mid" 0 etc move-id release volumes)"
expect "move target: a former data disk, no move unfinished" "$former" \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid" '' 0 etc move-id)"
expect "move target: a former data disk, forced" force \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid_old" "$mid" 1 etc move-id)"
expect "move target: another appliance's move" "refuse it holds data that another appliance moved onto it" \
    "$(move_target "$uuid" '' "$ours" "$other" "$mid" "$mid" 0 move-id)"
expect "move target: another appliance's move, forced" force \
    "$(move_target "$uuid" '' "$ours" "$other" "$mid" "$mid" 1 move-id)"
expect "move target: another appliance's move under a listed UUID" "refuse it holds data that another appliance moved onto it" \
    "$(move_target "$uuid" "$uuid" "$ours" "$other" "$mid" '' 0 etc move-id)"
expect "move target: a lost appliance ID makes every disk foreign" "refuse it holds data that another appliance moved onto it" \
    "$(move_target "$uuid" '' '' "$ours" "$mid" "$mid" 0 move-id)"
expect "move target: a malformed move-id is refused" "refuse it carries a move-id that cannot be read" \
    "$(move_target "$uuid" '' "$ours" unreadable unreadable "$mid" 0 move-id)"
expect "move target: a malformed move-id under a listed UUID is refused" "refuse it carries a move-id that cannot be read" \
    "$(move_target "$uuid" "$uuid" "$ours" unreadable unreadable '' 0 etc move-id)"
expect "move target: a malformed move-id, forced" force \
    "$(move_target "$uuid" '' "$ours" unreadable unreadable '' 1 move-id)"
expect "move target: an appliance ID that is no UUID never matches" "refuse it carries a move-id that cannot be read" \
    "$(move_target "$uuid" '' unreadable unreadable unreadable unreadable 0 move-id)"
expect "move target: without move-id, a move an older release began" ok "$(move_target "$uuid" "$uuid" "$ours" '' '' '' 0 etc volumes)"
expect "move target: without move-id, UUID case-blind" ok "$(move_target "${uuid^^}" "$uuid" "$ours" '' '' '' 0 etc)"
expect "move target: foreign data refused, entries named" "refuse it holds data of its own (etc, release, volumes)" \
    "$(move_target "$uuid" '' "$ours" '' '' '' 0 etc release volumes)"
expect "move target: foreign data, forced" force "$(move_target "$uuid" '' "$ours" '' '' '' 1 etc)"
expect "move target: another disk's earlier move does not count" "refuse it holds data of its own (notes)" \
    "$(move_target "$uuid" 99999999-8888-7777-6666-555555555555 "$ours" '' '' '' 0 notes)"
expect "move target: any listed disk counts" ok \
    "$(move_target "$uuid" $'99999999-8888-7777-6666-555555555555\n'"$uuid" "$ours" '' '' '' 0 etc)"
expect "move target: no prefix match" "refuse it holds data of its own (etc)" "$(move_target "${uuid:0:8}" "$uuid" "$ours" '' '' '' 0 etc)"
expect "move target: no identity, no match" "refuse it holds data of its own (etc)" "$(move_target '' "$uuid" "$ours" '' '' '' 0 etc)"
expect "move target: no prefix match of a move ID" "$former" \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid" "${mid:0:8}" 0 move-id)"
expect "move target: an unfinished move among others" ok \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid" $'eeeeeeee-1111-4222-8333-444444444444\n'"$mid" 0 move-id)"
expect "move target: a force not needed is not used" ok \
    "$(move_target "$uuid" '' "$ours" "$ours" "$mid" "$mid" 1 etc move-id)"
# One name per argument: a name with a newline is one name in the message,
# its newline replaced, not two names (#176).
expect "move target: a name with a newline is shown as one name" "refuse it holds data of its own (a?lost+found, etc)" \
    "$(move_target "$uuid" '' "$ours" '' '' '' 0 $'a\nlost+found' etc)"

# U4: move-targets keeps the disk of a move that is not over, nothing else.
expect "targets: a verified move's disk goes" "" "$(targets_migrate verified "$uuid" <<<"$uuid")"
expect "targets: a cleaned move's disk goes" "" "$(targets_migrate cleaned "$uuid" <<<"$uuid")"
expect "targets: a failed move's disk goes" "" "$(targets_migrate failed "$uuid" <<<"$uuid")"
expect "targets: no record, nothing kept" "" "$(targets_migrate none '' <<<"$uuid")"
expect "targets: a copying move's disk stays, the stale ones go" "$uuid" \
    "$(targets_migrate copying "$uuid" <<<$'99999999-8888-7777-6666-555555555555\n'"$uuid"$'\n11111111-2222-3333-4444-555555555555')"
expect "targets: a moved move's disk stays" "$uuid" "$(targets_migrate moved "$uuid" <<<"$uuid")"
expect "targets: a falling-back move's disk stays" "$uuid" "$(targets_migrate falling-back "$uuid" <<<"$uuid")"
expect "targets: the line kept as written, once, compared case-blind" "${uuid^^}" \
    "$(targets_migrate copying "$uuid" <<<"${uuid^^}"$'\n'"$uuid")"
expect "targets: no line without a newline at its end is lost" "$uuid" "$(printf '%s' "$uuid" | targets_migrate moved "$uuid")"
expect "targets: no prefix match" "" "$(targets_migrate copying "${uuid:0:8}" <<<"$uuid")"
expect "targets: an empty file stays empty" "" "$(targets_migrate copying "$uuid" </dev/null)"

# U5: the move-id at the top of a disk, read only as a small regular file
# holding two UUIDs.
mi=$(mktemp -d "$work/move-id.XXXXXX")
expect "move-id: none" none "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s\nMOVE_ID=%s\nWRITTEN=2026-12-06T10:00:00Z\n' "${ours^^}" "$mid" >"$mi/move-id"
expect "move-id: read, in lower case" "$ours $mid" "$(move_id_of "$mi")"
printf 'MOVE_ID=%s\nAPPLIANCE_ID=%s' "$mid" "$ours" >"$mi/move-id"
expect "move-id: any order, no newline at the end" "$ours $mid" "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s\n' "$ours" >"$mi/move-id"
expect "move-id: a field missing" unreadable "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s\nMOVE_ID=%s\nMOVE_ID=%s\n' "$ours" "$mid" "$mid_old" >"$mi/move-id"
expect "move-id: a field twice" unreadable "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s\nMOVE_ID=%s\n' "$ours" "${mid:0:8}" >"$mi/move-id"
expect "move-id: a value that is no UUID" unreadable "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s x\nMOVE_ID=%s\n' "$ours" "$mid" >"$mi/move-id"
expect "move-id: a value with more after it" unreadable "$(move_id_of "$mi")"
printf 'APPLIANCE_ID=%s\nMOVE_ID=%s\n%0300d\n' "$ours" "$mid" 0 >"$mi/move-id"
expect "move-id: larger than 256 bytes" unreadable "$(move_id_of "$mi")"
rm "$mi/move-id"; printf 'APPLIANCE_ID=%s\nMOVE_ID=%s\n' "$ours" "$mid" >"$work/elsewhere-id"
ln -s "$work/elsewhere-id" "$mi/move-id"
expect "move-id: a symbolic link is not followed" unreadable "$(move_id_of "$mi")"
rm "$mi/move-id"; ln -s "$work/nowhere" "$mi/move-id"
expect "move-id: a dangling symbolic link" unreadable "$(move_id_of "$mi")"
rm "$mi/move-id"; mkdir "$mi/move-id"
expect "move-id: a directory" unreadable "$(move_id_of "$mi")"
rmdir "$mi/move-id"; mkfifo "$mi/move-id"
expect "move-id: a FIFO is not opened" unreadable "$(move_id_of "$mi")"
rm "$mi/move-id"
expect "uuid: accepted" yes "$(if uuid_ok "$ours"; then echo yes; else echo no; fi)"
expect "uuid: upper case accepted" yes "$(if uuid_ok "${ours^^}"; then echo yes; else echo no; fi)"
expect "uuid: a newline after it refused" no "$(if uuid_ok "$ours"$'\n'; then echo yes; else echo no; fi)"
expect "uuid: braces refused" no "$(if uuid_ok "{$ours}"; then echo yes; else echo no; fi)"

ign() { if naming_ignored "$@"; then echo ignored; else echo used; fi; }
expect "naming: the naming of a failed move is ignored" ignored "$(ign failed /dev/disk/by-id/a /dev/disk/by-id/a)"
expect "naming: another naming is a new one" used "$(ign failed /dev/disk/by-id/a /dev/disk/by-id/b)"
expect "naming: after the naming was withdrawn, the same one is new" used "$(ign failed '' /dev/disk/by-id/a)"
expect "naming: only after a failed move" used "$(ign verified /dev/disk/by-id/a /dev/disk/by-id/a)"

due() { if cleanup_due "$@"; then echo due; else echo kept; fi; }
expect "cleanup: kept within the period" kept "$(due 1000000 7 $((1000000 + 7 * 86400 - 1)))"
expect "cleanup: due when the period is over" due "$(due 1000000 7 $((1000000 + 7 * 86400)))"
expect "cleanup: due later" due "$(due 1000000 1 2000000)"
expect "cleanup: no verification time is never due" kept "$(due '' 7 2000000)"
expect "cleanup: a damaged time is never due" kept "$(due 'x' 7 2000000)"
expect "cleanup: no period is never due" kept "$(due 1000000 '' 2000000)"

# The names at the top of a disk are read as top_entries prints them, each
# ended by a NUL, into an array through list (as move_in and set_up read
# them): tops prints them between brackets, so a name with a newline shows
# as one name.
tops() {  # tops ROOT: the names top_entries prints for ROOT, each in brackets, or "failed"
    local names=() n
    if list names top_entries "$1" 2>/dev/null; then
        for n in ${names[@]+"${names[@]}"}; do printf '[%s]' "$n"; done
    else
        echo failed
    fi
}
t=$(mktemp -d "$work/top.XXXXXX")
expect "top entries: lost+found alone counts as empty" "" "$(mkdir "$t/lost+found"; tops "$t")"
expect "top entries: everything else, sorted" "[etc][release]" "$(touch "$t/release"; mkdir "$t/etc"; tops "$t")"
expect "top entries: a name with a newline is one name, and lost+found stays left out (#176)" $'[a\nlost+found][etc][release]' \
    "$(mkdir "$t/"$'a\nlost+found'; tops "$t")"
rmdir "$t/"$'a\nlost+found'
# same_tree compares the checksums of backup_checksums full (#79), whose
# records it writes below the records of the disk service and removes: here
# below $work/tree-records, which must be empty after every comparison.
tree() {  # tree A B: whether same_tree holds for A and B
    (
        records=$work/tree-records
        mkdir -p "$records"
        if same_tree "$1" "$2" 2>/dev/null; then echo same; else echo differs; fi
    )
}
a=$(mktemp -d "$work/tree.XXXXXX"); b=$(mktemp -d "$work/tree.XXXXXX")
mkdir -p "$a/_data/sub"; printf 'x' >"$a/_data/sub/f"; ln -s target "$a/_data/l"; chmod 0750 "$a/_data"
cp -a "$a/." "$b/"
expect "same tree: a copy is the same" same "$(tree "$a" "$b")"
chmod 0700 "$b/_data"
expect "same tree: another mode differs" differs "$(tree "$a" "$b")"
chmod 0750 "$b/_data"; printf 'xy' >"$b/_data/sub/f"
expect "same tree: other content of another size differs" differs "$(tree "$a" "$b")"
printf 'x' >"$b/_data/sub/f"; rm "$b/_data/l"; ln -s elsewhere "$b/_data/l"
expect "same tree: another link target differs" differs "$(tree "$a" "$b")"
# Listed one line each and sorted, these two link targets gave the same
# lines ("l 5 ./_data/l -> x", "p", "q"); a record ended by a NUL keeps each
# target whole (#176).
rm "$a/_data/l" "$b/_data/l"; ln -s $'x\np\nq' "$a/_data/l"; ln -s $'x\nq\np' "$b/_data/l"
expect "same tree: link targets with the same lines in another order differ (#176)" differs "$(tree "$a" "$b")"
rm "$b/_data/l"; ln -s $'x\np\nq' "$b/_data/l"; mkdir "$a/_data/"$'d\ne'; mkdir "$b/_data/"$'d\ne'
expect "same tree: a copy with newlines in a name and a link target is the same" same "$(tree "$a" "$b")"
expect "same tree: a directory that is missing is not the same" differs "$(tree "$a" "$work/no-such-tree")"
e1=$(mktemp -d "$work/tree.XXXXXX"); e2=$(mktemp -d "$work/tree.XXXXXX")
expect "same tree: two empty directories are the same" same "$(tree "$e1" "$e2")"
# A record of the search for types, modes and owners must not pass for one of
# the search for sizes and targets: without the letter each record begins
# with, "f 600 UID:GID a -> " is the mode of the file "a -> " in one tree and
# the size of the file "UID:GID a" in the other, and the two trees listed the
# same.
p1=$(mktemp -d "$work/tree.XXXXXX"); p2=$(mktemp -d "$work/tree.XXXXXX")
own="$(id -u):$(id -g)"
head -c 600 /dev/zero >"$p1/$own a"; : >"$p1/a -> "; chmod 0640 "$p1/$own a"; chmod 0644 "$p1/a -> "
head -c 644 /dev/zero >"$p2/$own a"; : >"$p2/a -> "; chmod 0640 "$p2/$own a"; chmod 0600 "$p2/a -> "
expect "same tree: a size in one tree that reads like a mode in the other differs" differs "$(tree "$p1" "$p2")"
# What cp -a carries besides bytes, modes and owners: extended attributes,
# ACLs and hard links. A copy that lost one, or gained one, is not the same
# (#79).
x1=$(mktemp -d "$work/tree.XXXXXX"); x2=$(mktemp -d "$work/tree.XXXXXX")
mkdir -p "$x1/_data/sub"; printf 'db' >"$x1/_data/f"; ln "$x1/_data/f" "$x1/_data/f-link"
printf 'same' >"$x1/_data/s1"; printf 'same' >"$x1/_data/s2"
setfattr -n user.kamerplanter -v x "$x1/_data/f"
setfattr -n user.kamerplanter -v d "$x1/_data/sub"
setfacl -m u:0:r "$x1/_data/f"
setfacl -d -m u:0:rx "$x1/_data/sub"
xcopy() { rm -rf -- "$x2" && cp -a "$x1" "$x2"; }
expect "same tree: a cp -a copy with attributes, ACLs and hard links is the same" same "$(xcopy; tree "$x1" "$x2")"
expect "same tree: a dropped attribute of a file differs" differs "$(xcopy; setfattr -x user.kamerplanter "$x2/_data/f"; tree "$x1" "$x2")"
expect "same tree: a dropped attribute of a directory differs" differs "$(xcopy; setfattr -x user.kamerplanter "$x2/_data/sub"; tree "$x1" "$x2")"
expect "same tree: another attribute value differs" differs "$(xcopy; setfattr -n user.kamerplanter -v y "$x2/_data/f"; tree "$x1" "$x2")"
expect "same tree: an attribute the copy gained differs" differs "$(xcopy; setfattr -n user.extra -v z "$x2/_data/f-link"; tree "$x1" "$x2")"
expect "same tree: a dropped ACL differs" differs "$(xcopy; setfacl -b "$x2/_data/f"; tree "$x1" "$x2")"
expect "same tree: a dropped default ACL differs" differs "$(xcopy; setfacl -k "$x2/_data/sub"; tree "$x1" "$x2")"
expect "same tree: hard links split into copies differ" differs \
    "$(xcopy; rm "$x2/_data/f-link"; cp -p --preserve=xattr "$x2/_data/f" "$x2/_data/f-link"; tree "$x1" "$x2")"
expect "same tree: copies joined into a hard link differ" differs "$(xcopy; ln -f "$x2/_data/s1" "$x2/_data/s2"; tree "$x1" "$x2")"
expect "same tree: nothing stays behind, whatever the result" "" "$(searched "$work/tree-records" -mindepth 1 -printf '%P\n')"
expect "same tree: records that cannot be written are not the same" differs \
    "$(records=$work/no-such-records; if same_tree "$e1" "$e2" 2>/dev/null; then echo same; else echo differs; fi)"
mkdir -p "$work/tree-records/.tree.stale"; touch "$work/tree-records/.tree.stale/a"
expect "same tree: what a run left when it was killed goes at the next comparison" "same|" \
    "$(tree "$e1" "$e2")|$(searched "$work/tree-records" -mindepth 1 -printf '%P\n')"
# What copy_place does not move from etc or pinned is named whole, on one
# line, the name shown (#176).
notice=$(
    mnt=$work/notice
    mkdir -p "$mnt" "$work/notice-sys/etc/"$'sub\ndir'
    echo x >"$work/notice-sys/etc/f"
    copy_place etc "$work/notice-sys/etc" "$mnt/etc" 2>&1 >/dev/null
)
expect "copy place: an entry of etc that is no regular file is named on one line, and the files are copied" \
    "$work/notice-sys/etc/sub?dir is not a regular file and is not moved|x" "$notice|$(cat "$work/notice/etc/f" 2>/dev/null)"

# The comparison after the copy of a move (same_place): what could not be
# searched through was not compared, so it is not the same (#149).
same() {  # same DIRECTORY PATH: whether same_place holds, with the disk at $work/moved
    (
        mnt=$work/moved records=$work/tree-records
        if same_place "$1" "$2" "$mnt/$1" 2>/dev/null; then echo same; else echo differs; fi
    )
}
sys=$(mktemp -d "$work/sys.XXXXXX")
mkdir -p "$sys/etc" "$sys/vol/_data/sub" "$work/moved/volumes"
echo one >"$sys/etc/kamerplanter.env"; echo two >"$sys/etc/secrets.env"; echo db >"$sys/vol/_data/sub/f"
cp -a "$sys/etc" "$work/moved/etc"; cp -a "$sys/vol" "$work/moved/volumes/vol"
expect "same place: the copied files of etc" same "$(same etc "$sys/etc")"
expect "same place: a copied volume" same "$(same volumes/vol "$sys/vol")"
expect "same place: a location the system disk lacks" same "$(same pinned "$sys/pinned")"
echo changed >"$work/moved/etc/secrets.env"
expect "same place: other bytes in a file of etc differ" differs "$(same etc "$sys/etc")"
echo two >"$work/moved/etc/secrets.env"
echo dx >"$work/moved/volumes/vol/_data/sub/f"
expect "same place: other bytes of the same size in a volume differ" differs "$(same volumes/vol "$sys/vol")"
echo db >"$work/moved/volumes/vol/_data/sub/f"
expect "same place: restored, both are the same again" "same|same" "$(same etc "$sys/etc")|$(same volumes/vol "$sys/vol")"
if [ "$(id -u)" != 0 ]; then
    chmod 0000 "$sys/etc"
    expect "same place: etc that cannot be read is not the same" differs "$(same etc "$sys/etc")"
    chmod 0700 "$sys/etc"
    # Unreadable on both sides: what both listings hold agrees, and neither
    # is whole.
    chmod 0000 "$sys/vol/_data/sub" "$work/moved/volumes/vol/_data/sub"
    expect "same place: a volume that cannot be searched through is not the same" differs "$(same volumes/vol "$sys/vol")"
    chmod 0700 "$sys/vol/_data/sub" "$work/moved/volumes/vol/_data/sub"
    chmod 0000 "$t"
    expect "top entries: a top that cannot be read fails" failed "$(if top_entries "$t" >/dev/null 2>&1; then echo listed; else echo failed; fi)"
    chmod 0700 "$t"
fi

# The endpoints of a copy (move_endpoints, #22): the first move copies each
# location from its path on the system disk to its directory on the disk; a
# copy from one data disk to another from directory to directory; one back
# onto the system disk from the directory to the path. Every location of
# data_disk_places, each kind.
ends_all() {  # ends_all KIND SRC_MNT DST_MNT: "SRC DST" of every location, joined by ","
    local place dir path ends_out=()
    for place in "${data_disk_places[@]}"; do
        read -r dir path <<<"$place"
        ends_out+=("$(move_endpoints "$1" "$dir" "$path" "$2" "$3" || echo refused)")
    done
    (IFS=,; echo "${ends_out[*]}")
}
d=/var/mnt/kamerplanter-data n=/run/kamerplanter-switch
expect "endpoints: system to disk, every location" \
    "/etc/kamerplanter $d/etc,/var/lib/kamerplanter/pinned $d/pinned,/var/lib/containers/storage/volumes/arangodb_data $d/volumes/arangodb_data,/var/lib/containers/storage/volumes/valkey_data $d/volumes/valkey_data" \
    "$(ends_all system-to-disk "" "$d")"
expect "endpoints: disk to disk, every location" \
    "$d/etc $n/etc,$d/pinned $n/pinned,$d/volumes/arangodb_data $n/volumes/arangodb_data,$d/volumes/valkey_data $n/volumes/valkey_data" \
    "$(ends_all disk-to-disk "$d" "$n")"
expect "endpoints: disk to system, every location" \
    "$d/etc /etc/kamerplanter,$d/pinned /var/lib/kamerplanter/pinned,$d/volumes/arangodb_data /var/lib/containers/storage/volumes/arangodb_data,$d/volumes/valkey_data /var/lib/containers/storage/volumes/valkey_data" \
    "$(ends_all disk-to-system "$d" "")"
expect "endpoints: the system side below a root of its own" "/sysroot/etc/kamerplanter $d/etc" \
    "$(move_endpoints system-to-disk etc /etc/kamerplanter /sysroot "$d")"
expect "endpoints: another kind is refused" refused "$(move_endpoints system-to-system etc /etc/kamerplanter "" "" || echo refused)"
expect "endpoints: a disk side without its mount is refused (it would be below /)" "refused|refused|refused|refused" \
    "$(move_endpoints system-to-disk etc /etc/kamerplanter "" "" || echo refused)|$(move_endpoints disk-to-disk etc /etc/kamerplanter "" "$n" || echo refused)|$(move_endpoints disk-to-disk etc /etc/kamerplanter "$d" "" || echo refused)|$(move_endpoints disk-to-system etc /etc/kamerplanter "" "" || echo refused)"
expect "endpoints: an endpoint with a blank is refused" "refused|refused" \
    "$(move_endpoints disk-to-disk etc /etc/kamerplanter "$d" $'/run/a b' || echo refused)|$(move_endpoints disk-to-disk etc /etc/kamerplanter $'/run/a\nb' "$n" || echo refused)"
mc=$( (move_copy system-to-system "" "") 2>&1); rc=$?
expect "move copy: a copy of another kind is not made, nothing is run" \
    "1|move_copy: a copy of kind system-to-system is not made here" "$rc|$mc"

# The first move runs the commands it ran before move_copy took endpoints:
# the trace of move_in (tests/unit/lib/move-trace.sh), every case of a copy
# that succeeds, fails or is abandoned, is that of 51840d4
# (tests/unit/fixtures/move-copy.trace).
trace_diff=$(diff -u "$root/tests/unit/fixtures/move-copy.trace" \
    <(bash "$root/tests/unit/lib/move-trace.sh" "$root/image/rootfs/usr/libexec/kamerplanter/disks" 2>&1))
expect "move copy: the trace of the first move is that of 51840d4" "" "$trace_diff"

# copy_place and same_place between endpoints that are not the system disk's
# paths (#22): from one data disk to another, and from a data disk to the
# system disk (here below a root of its own). A volume keeps its extended
# attributes, ACLs and hard links; a name with a newline is copied and
# compared whole, in a volume and in etc; what is not a regular file in etc
# is named and not copied; a location the source lacks is not created.
u9_src=$(mktemp -d "$work/u9.XXXXXX")
mkdir -p "$u9_src/etc/sub" "$u9_src/volumes/arangodb_data/_data/dir" "$u9_src/volumes/valkey_data/_data"
echo one >"$u9_src/etc/kamerplanter.env"; echo two >"$u9_src/etc/"$'new\nline.env'
v=$u9_src/volumes/arangodb_data/_data
printf 'db' >"$v/f"; ln "$v/f" "$v/f-link"; printf 'nl' >"$v/dir/"$'a\nb'
setfattr -n user.kamerplanter -v x "$v/f"
setfacl -m u:0:r "$v/dir"
echo v >"$u9_src/volumes/valkey_data/_data/dump.rdb"
u9() {  # u9 KIND DST_MNT: copies and compares every location of the disk at $u9_src; prints what holds
    (
        records=$work/tree-records
        local place dir path ends src dst u9_out=()
        for place in "${data_disk_places[@]}"; do
            read -r dir path <<<"$place"
            ends=$(move_endpoints "$1" "$dir" "$path" "$u9_src" "$2") || { echo "no endpoints"; return; }
            read -r src dst <<<"$ends"
            copy_place "$dir" "$src" "$dst" 2>>"$work/u9-notice" || u9_out+=("$dir not copied")
            if same_place "$dir" "$src" "$dst" 2>/dev/null; then u9_out+=("$dir same"); else u9_out+=("$dir differs"); fi
        done
        (IFS=,; echo "${u9_out[*]}")
    )
}
u9_check() {  # u9_check ETC VOLUME: what the copy at ETC and VOLUME (arangodb_data) kept
    local w=$2/_data
    printf '%s|' "$(cat "$1/"$'new\nline.env' 2>/dev/null)"
    if [ -e "$1/sub" ]; then printf 'sub copied|'; else printf 'sub not copied|'; fi
    printf '%s|' "$(getfattr -h --only-values -n user.kamerplanter -- "$w/f" 2>/dev/null)"
    printf '%s|' "$(getfacl -cpn -- "$w/dir" 2>/dev/null | grep -c '^user:0:r--')"
    if [ "$(command stat -c %i -- "$w/f" 2>/dev/null)" = "$(command stat -c %i -- "$w/f-link" 2>/dev/null)" ]; then
        printf 'linked|'
    else
        printf 'split|'
    fi
    cat "$w/dir/"$'a\nb' 2>/dev/null
}
all_same="etc same,pinned same,volumes/arangodb_data same,volumes/valkey_data same"
dd=$(mktemp -d "$work/u9-disk.XXXXXX")
: >"$work/u9-notice"
expect "copy place: disk to disk, every location copied and the same" "$all_same" "$(u9 disk-to-disk "$dd")"
expect "copy place: disk to disk keeps a newline name, attributes, ACLs and hard links; names what is not a file" \
    "two|sub not copied|x|1|linked|nl|$u9_src/etc/sub is not a regular file and is not moved" \
    "$(u9_check "$dd/etc" "$dd/volumes/arangodb_data")|$(cat "$work/u9-notice")"
expect "copy place: disk to disk, a location the source lacks is not created" absent \
    "$(if [ -e "$dd/pinned" ]; then echo created; else echo absent; fi)"
echo changed >"$dd/etc/"$'new\nline.env'; printf 'xx' >"$dd/volumes/arangodb_data/_data/dir/"$'a\nb'
expect "same place: disk to disk, other bytes behind a newline name differ" "differs|differs" \
    "$(same_place etc "$u9_src/etc" "$dd/etc" && echo same || echo differs)|$(records=$work/tree-records; same_place volumes/arangodb_data "$u9_src/volumes/arangodb_data" "$dd/volumes/arangodb_data" && echo same || echo differs)"
sr=$(mktemp -d "$work/u9-sysroot.XXXXXX")
: >"$work/u9-notice"
expect "copy place: disk to system, every location copied and the same" "$all_same" "$(u9 disk-to-system "$sr")"
expect "copy place: disk to system keeps a newline name, attributes, ACLs and hard links; names what is not a file" \
    "two|sub not copied|x|1|linked|nl|$u9_src/etc/sub is not a regular file and is not moved" \
    "$(u9_check "$sr/etc/kamerplanter" "$sr/var/lib/containers/storage/volumes/arangodb_data")|$(cat "$work/u9-notice")"
setfattr -x user.kamerplanter "$sr/var/lib/containers/storage/volumes/arangodb_data/_data/f"
expect "same place: disk to system, a dropped attribute differs" differs \
    "$(records=$work/tree-records; same_place volumes/arangodb_data "$u9_src/volumes/arangodb_data" "$sr/var/lib/containers/storage/volumes/arangodb_data" && echo same || echo differs)"
# A switch onto the system disk (#22 item B) empties the four paths there
# (system_places_empty) and copies into them: a volume into its directory,
# which Podman's record points to, the directory itself given exactly the
# attributes of the source (xattrs_like).
u9_places() {  # u9_places ROOT: data_disk_places below ROOT, as on the system disk
    data_disk_places=("etc $1/etc/kamerplanter" "pinned $1/var/lib/kamerplanter/pinned"
        "volumes/arangodb_data $1/var/lib/containers/storage/volumes/arangodb_data"
        "volumes/valkey_data $1/var/lib/containers/storage/volumes/valkey_data")
}
ss=$(mktemp -d "$work/u9-system.XXXXXX")
mkdir -p "$ss/etc/kamerplanter" "$ss/var/lib/containers/storage/volumes/arangodb_data/_data/old" \
    "$ss/var/lib/containers/storage/volumes/valkey_data"
echo stale >"$ss/etc/kamerplanter/secrets.env"
echo stale >"$ss/var/lib/containers/storage/volumes/arangodb_data/_data/old/f"
setfattr -n user.stale -v y "$ss/var/lib/containers/storage/volumes/arangodb_data"
setfattr -n user.dir -v z "$u9_src/volumes/arangodb_data"
expect "system places: emptied, the directories kept, a missing one left to the copy" "0|||yes|absent" \
    "$( (u9_places "$ss"; why=; system_places_empty; echo "$?|$why|$(ls -A "$ss/etc/kamerplanter")|$([ -d "$ss/var/lib/containers/storage/volumes/arangodb_data" ] && echo yes)|$([ -e "$ss/var/lib/kamerplanter/pinned" ] && echo created || echo absent)") )"
expect "copy place: disk to system into the emptied paths, every location the same" "$all_same" \
    "$( (u9_places "$ss"; u9 disk-to-system "") )"
expect "copy place: a volume copied into its directory: its data, and exactly the attributes of the source" "db|z|" \
    "$(cat "$ss/var/lib/containers/storage/volumes/arangodb_data/_data/f")|$(getfattr -h --only-values -n user.dir -- "$ss/var/lib/containers/storage/volumes/arangodb_data" 2>/dev/null)|$(getfattr -h --only-values -n user.stale -- "$ss/var/lib/containers/storage/volumes/arangodb_data" 2>/dev/null)"
setfattr -x user.dir "$u9_src/volumes/arangodb_data"
sl=$(mktemp -d "$work/u9-link.XXXXXX")
mkdir -p "$sl/elsewhere" "$sl/var/lib/kamerplanter"
ln -s "$sl/elsewhere" "$sl/var/lib/kamerplanter/pinned"
mkdir -p "$sl/etc"; echo f >"$sl/etc/kamerplanter"
expect "system places: a path that is a file is refused, nothing after it emptied" "1|$sl/etc/kamerplanter is not a directory" \
    "$( (u9_places "$sl"; why=; system_places_empty; echo "$?|$why") )"
rm "$sl/etc/kamerplanter"
echo keep >"$sl/elsewhere/f"
expect "system places: a symbolic link is refused and not followed" "1|$sl/var/lib/kamerplanter/pinned is a symbolic link|keep" \
    "$( (u9_places "$sl"; why=; system_places_empty; echo "$?|$why|$(cat "$sl/elsewhere/f")") )"

# The move record: written whole and durably, one line per value.
records=$work/records data_disk_move=$work/records/move.env
mkdir -p "$records"
move_write --new STATE=copying UUID="$uuid" NAMED=/dev/disk/by-id/a STARTED=2026-11-14T10:00:00Z
expect "record: a field is read back" copying "$(move_get STATE)"
expect "record: no file, no field" "" "$(data_disk_move_field STATE "$work/none.env")"
move_advance copied MOVED=2026-11-14T10:05:00Z
expect "record: advanced, other fields kept" "moved|$uuid|2026-11-14T10:00:00Z|2026-11-14T10:05:00Z" \
    "$(move_get STATE)|$(move_get UUID)|$(move_get STARTED)|$(move_get MOVED)"
move_advance cleaned 2>/dev/null; rc=$?
expect "record: a step that cannot happen is refused, the record kept" "1|moved" "$rc|$(move_get STATE)"
move_advance unhealthy REASON=$'container arangodb is unhealthy\nsecond line'
expect "record: a reason stays on one line" "container arangodb is unhealthy?second line" "$(move_get REASON)"
expect "record: one line per field, comments aside" 6 "$(grep -vc '^#' "$data_disk_move")"
move_write IGNORED_NAME=
expect "record: an emptied field is dropped" "" "$(grep '^IGNORED_NAME' "$data_disk_move")"
move_write --new STATE=copying
expect "record: a new move starts from an empty record" "copying||" "$(move_get STATE)|$(move_get UUID)|$(move_get REASON)"
move_write --new STATE=copying UUID="$uuid" MOVE_ID="$mid"
expect "record: MOVE_ID is the last line" "MOVE_ID=$mid" "$(tail -n1 "$data_disk_move")"

# prune_targets rewrites move-targets with what targets_migrate keeps, and
# logs what went; a file that already holds only that stays untouched.
prune() {  # prune STATE LINES: move-targets after prune_targets with move.env at STATE for $uuid, and what was logged
    (
        sb=$(mktemp -d "$work/prune.XXXXXX")
        records=$sb data_disk_move=$sb/move.env
        log_event() { echo "logged $1: $2"; }
        move_write --new STATE="$1" UUID="$uuid"
        printf '%s' "$2" >"$sb/move-targets"
        before=$(stat -c %i "$sb/move-targets")
        pruned=$(prune_targets 2>&1)
        printf '%s|%s|%s' "$(paste -sd, "$sb/move-targets")" "$pruned" \
            "$(if [ "$(stat -c %i "$sb/move-targets")" = "$before" ]; then echo kept; else echo rewritten; fi)"
    )
}
expect "prune: a verified move's disk goes, logged" \
    "|logged move-targets-pruned: the disks of moves that are over count as former disks now, recognised by their move-id: $uuid|rewritten" \
    "$(prune verified "$uuid"$'\n')"
expect "prune: a stale UUID beside a copying move goes, the move's stays" \
    "$uuid|logged move-targets-pruned: the disks of moves that are over count as former disks now, recognised by their move-id: 99999999-8888-7777-6666-555555555555|rewritten" \
    "$(prune copying $'99999999-8888-7777-6666-555555555555\n'"$uuid"$'\n')"
expect "prune: nothing to prune, the file stays untouched" "$uuid||kept" "$(prune moved "$uuid"$'\n')"
expect "prune: no file, nothing written or logged" "" \
    "$(records=$work/no-targets; mkdir -p "$records"; prune_targets 2>&1; ls -A "$records")"

# replace is checked step by step: in a condition, where set -e does not
# apply, a file it cannot write is a failure, and the file stays as it was.
if [ "$(id -u)" != 0 ]; then
    ro=$(mktemp -d "$work/ro.XXXXXX")
    echo old >"$ro/f"
    chmod 0500 "$ro"
    expect "replace: a file that cannot be replaced fails, also in a condition" "failed|old" \
        "$(if echo new | replace "$ro/f" 2>/dev/null; then echo replaced; else echo failed; fi)|$(cat "$ro/f")"
    chmod 0700 "$ro"
fi
# A directory in the file's place: a rename without -T moves the new content
# into it and succeeds. replace fails, moves nothing into the directory, and
# leaves no temporary file beside it (#162).
indir=$(mktemp -d "$work/indir.XXXXXX")
mkdir "$indir/f"
expect "replace: a directory in the file's place fails, nothing is moved into it, no temporary file stays" "failed|f" \
    "$(if echo new | replace "$indir/f" 2>/dev/null; then echo replaced; else echo failed; fi)|$(searched "$indir" -mindepth 1 -printf '%P\n' | paste -sd,)"
# Its caller ends the command: a move whose record cannot be written is not
# begun (the disk would be bound, empty, over the data, the record never
# saying copying).
move_unrecorded() {  # move_unrecorded: move_begin with a directory in the place of move.env: what die says, what lies in the directory, and the exit status
    (
        sb=$(mktemp -d "$work/unrecorded.XXXXXX")
        records=$sb/records data_disk_move=$sb/records/move.env
        mkdir -p "$data_disk_move"
        name=/dev/disk/by-id/virtio-a held=etc
        log_event() { echo "logged: $1"; }
        die() { printf 'die: %s' "${1//$sb/SB}"; exit 1; }
        move_begin u 2>/dev/null
        printf 'went on'
    )
    printf '|%s|%s' "$?" "$(searched "$work"/unrecorded.*/records/move.env -mindepth 1 -printf '%P\n' | paste -sd,)"
    rm -rf "$work"/unrecorded.*
}
expect "move: a record that cannot be written (a directory in its place) ends the start before the move begins" \
    "die: the move onto /dev/disk/by-id/virtio-a could not be recorded in SB/records/move.env; nothing is written to it, and nothing is moved|1|" \
    "$(move_unrecorded)"

# The user file copied onto the data disk names no disk there: its naming is
# commented out, so the disk service has nothing to report as ignored.
user_on_disk() {  # user_on_disk: the user file lay_out puts on a new disk, as load reads it, and its comments
    (
        sb=$(mktemp -d "$work/layout.XXXXXX")
        mnt=$sb/disk
        mkdir -p "$mnt" "$sb/sys/etc" "$sb/sys/pinned" "$sb/bin"
        data_disk_places=("etc $sb/sys/etc" "pinned $sb/sys/pinned")
        printf 'DATA_DISK=/dev/disk/by-id/virtio-a\nDATA_DISK_FORCE=1\n  BACKUP_DISK=/dev/disk/by-id/virtio-b\r\nBACKUP_DISK_FORCE=0\nUPDATE_WINDOW=04:00\n' \
            >"$sb/sys/etc/kamerplanter.env"
        # Owner root is what lay_out enforces; as any user it is left out.
        printf '#!/bin/sh\nexit 0\n' >"$sb/bin/chown"
        chmod 0755 "$sb/bin/chown"
        PATH=$sb/bin:$PATH
        install() {
            local args=()
            while [ $# -gt 0 ]; do case $1 in -o | -g) shift 2 ;; *) args+=("$1"); shift ;; esac; done
            command install "${args[@]}"
        }
        mountpoint() { return 1; }
        lay_out || echo "lay_out failed"
        load "$mnt/etc/kamerplanter.env"
        printf '%s|%s|%s|%s|%s|%s' "$(get DATA_DISK)" "$(get DATA_DISK_FORCE)" "$(get BACKUP_DISK)" "$(get BACKUP_DISK_FORCE)" \
            "$(get UPDATE_WINDOW)" "$(grep -c '^# .*_DISK' "$mnt/etc/kamerplanter.env")"
    )
}
expect "lay_out: the user file on a new disk names no disk, the rest is kept" "||||04:00|4" "$(user_on_disk)"
nfile=$(mktemp "$work/user.XXXXXX")
printf 'UPDATE_WINDOW=04:00\n' >"$nfile"
before=$(stat -c %i "$nfile")
unname_user_file "$nfile"
expect "unname: a file without disk naming is not rewritten" "$before|UPDATE_WINDOW=04:00" "$(stat -c %i "$nfile")|$(cat "$nfile")"

# A move binds the disk only once its record says moved. move_in runs with
# set -e in effect, so a record that cannot be written stops the start before
# anything is bound (it ran in a condition before, and went on to place).
start_calls=$work/start-calls
start_move() {  # start_move CASE: cmd_start data on a disk receiving a move: the steps after the copy (start_calls), the record, the naming left in the copied user file, and the exit status
    : >"$start_calls"
    (
        set -e
        sb=$(mktemp -d "$work/start.XXXXXX")
        records=$sb/records data_disk_move=$sb/records/move.env lock=$sb/lock
        mkdir -p "$records" "$sb/sys/etc" "$sb/sys/pinned" "$sb/disk"
        printf 'DATA_DISK=/dev/disk/by-id/virtio-a\nUPDATE_WINDOW=04:00\n' >"$sb/sys/etc/kamerplanter.env"
        echo s >"$sb/sys/etc/secrets.env"
        data_disk_places=("etc $sb/sys/etc" "pinned $sb/sys/pinned")
        touch "$records/data.env"
        move_write --new STATE=copying UUID=u NAMED=/dev/disk/by-id/virtio-a
        # cmd_start sources /usr/lib/kamerplanter/env.sh, sourced here already.
        .() { :; }
        eval "real_role_vars() $(declare -f role_vars | tail -n +2)"
        eval "real_replace() $(declare -f replace | tail -n +2)"
        role_vars() { real_role_vars "$@"; mnt=$sb/disk; }
        naming() { name='' conflict='' other_name='' force=0; }
        forget_key() { :; }
        supplied_keys() { supplied=(); }
        find_and_mount() { :; }
        services_running() { :; }
        mountpoint() { return 1; }
        log_event() { :; }
        report() { :; }
        undo() { :; }
        die() { echo "die: $1"; exit 1; }
        place() { echo placed >>"$start_calls"; }
        refresh_window() { :; }
        request_check() { echo check >>"$start_calls"; }
        case $1 in
            record-fails)
                # shellcheck disable=SC2329 # called by move_write
                replace() { if [ "$1" = "$data_disk_move" ]; then cat >/dev/null; return 1; fi; real_replace "$@"; }
                ;;
            no-space) stat() { if [ "$1" = -f ]; then echo '1 * 1'; else command stat "$@"; fi; } ;;
            top-fails)
                # shellcheck disable=SC2329 # called by move_in, through list
                top_entries() { return 1; }
                # shellcheck disable=SC2329 # called by move_failed: the disk still answers
                data_disk_present() { return 0; }
                ;;
            with-id | no-space-id)
                # A move begun by this release (R8): the disk receives its
                # move-id before anything is copied, and keeps it when the
                # move is abandoned.
                move_write MOVE_ID="$mid"
                printf '%s\n' "$ours" >"$records/appliance-id"
                if [ "$1" = no-space-id ]; then
                    stat() { if [ "$1" = -f ]; then echo '1 * 1'; else command stat "$@"; fi; }
                fi
                ;;
            leftover)
                # What an earlier move left at the top of the disk, one name
                # with a newline in it. Read line by line, that name deleted
                # lost+found, which is never part of the copy, and stayed
                # itself (#176).
                mkdir -p "$sb/disk/lost+found" "$sb/disk/old/sub" "$sb/disk/"$'a\nlost+found'
                touch "$sb/disk/lost+found/kept" "$sb/disk/"$'a\nlost+found/f'
                ;;
        esac
        cmd_start data >/dev/null 2>&1
        case $1 in
            with-id | no-space-id | legacy)
                echo "move-id $(move_id_of "$sb/disk") $(command stat -c %a "$sb/disk/move-id" 2>/dev/null)" >>"$start_calls"
                ;;
        esac
        if [ "$1" = leftover ]; then
            {
                if [ -e "$sb/disk/lost+found/kept" ]; then echo "lost+found kept"; else echo "lost+found gone"; fi
                if [ -e "$sb/disk/"$'a\nlost+found' ]; then echo "newline name left"; else echo "newline name gone"; fi
                if [ -e "$sb/disk/old" ]; then echo "old left"; else echo "old gone"; fi
            } >>"$start_calls"
        fi
        printf '%s|%s' "$(move_get STATE)" "$(grep -c '^DATA_DISK=' "$sb/disk/etc/kamerplanter.env" 2>/dev/null)"
    )
    printf '|%s|%s' "$?" "$(paste -sd, "$start_calls")"
}
expect "move: copied and recorded as moved, then placed and checked; the copied user file names no disk" \
    "moved|0|0|placed,check" "$(start_move ok)"
expect "move: the record cannot say moved: the start fails, nothing is placed" "|1|" "$(start_move record-fails)"
expect "move: abandoned for lack of space: the services start, nothing is placed" "failed||0|" "$(start_move no-space)"
expect "move: the top of the disk cannot be listed: abandoned, nothing is copied or placed (#149)" "failed||0|" "$(start_move top-fails)"
expect "move: a move of this release writes its move-id onto the disk, 0600" \
    "moved|0|0|placed,check,move-id $ours $mid 600" "$(start_move with-id)"
expect "move: abandoned for lack of space: the move-id stays on the disk" \
    "failed||0|move-id $ours $mid 600" "$(start_move no-space-id)"
expect "move: a move an older release began (no MOVE_ID) writes no move-id" \
    "moved|0|0|placed,check,move-id none " "$(start_move legacy)"
expect "move: what an earlier move left is removed whole, also a name with a newline; lost+found stays (#176)" \
    "moved|0|0|placed,check,lost+found kept,newline name gone,old gone" "$(start_move leftover)"

# Retiring the backup disk: refused with nothing changed while an update is
# not decided or something other than the naming file names the disk; else
# the naming of the backup disk, the update tool's records of the backups on
# it, the system disk's copies of those backups, its record and its key go,
# and the data disk's naming and records stay.
# Names of backups (backup_name_ok): only these have a copy on the system disk
# that a rollback restores; d1 and d2 below are records under other names.
digest_a=sha256:$(printf 'a%.0s' {1..64})
digest_b=sha256:$(printf 'b%.0s' {1..64})
digest_c=sha256:$(printf 'c%.0s' {1..64})
retire_with() {  # retire_with CASE [ROLE]: exit status|naming file|records|update records|keys|last line of the output[|what the case shows]
    (
        sb=$(mktemp -d "$work/retire.XXXXXX")
        records=$sb/disks naming_file=$sb/disks/naming.env user=$sb/user.env keys=$sb/disks/keys lock=$sb/lock
        update_state=$sb/update update_backups=$sb/update/backups system_backup_base=$sb/update/backup
        credstores=("$sb/credstore") credstores_encrypted=("$sb/credstore.encrypted") retire_credstores=()
        system_credentials=$sb/system-credentials unit_dirs=("$sb/units")
        mkdir -p "$records/keys" "$update_backups" "$sb/credstore" "$sb/system-credentials" "$sb/units"
        printf 'DATA_DISK=/dev/disk/by-id/virtio-a\nBACKUP_DISK=/dev/disk/by-id/virtio-b\nBACKUP_DISK_FORCE=1\n' >"$naming_file"
        touch "$records/data.env" "$records/backup.env" "$records/keys/backup.key" "$records/keys/data.key"
        printf 'LOCATION=backup-disk\n' >"$update_backups/d1"
        printf 'LOCATION=data-disk\n' >"$update_backups/d2"
        printf 'UPDATE_WINDOW=04:00\n' >"$user"
        # cmd_retire sources /usr/lib/kamerplanter/env.sh, sourced here already.
        .() { :; }
        id() { echo 0; }
        owner_problem() { :; }
        mountpoint() { return 1; }
        clear_report() { :; }
        log_event() { :; }
        # Idle: the guard stays active once done, the health check is inactive.
        systemctl() { case $4 in kamerplanter-update-health.service) echo inactive ;; *) echo active ;; esac; }
        eval "real_role_vars() $(declare -f role_vars | tail -n +2)"
        role_vars() { real_role_vars "$@" && mapper=$sb/mapper; }
        # The system disk's copies: of the backup on the backup disk (a), of
        # the backup on the data disk (b), and one no record names (c). With
        # link, the copy of a is a symbolic link to a directory elsewhere.
        # What a case shows (case_shows) ends the line of retire_with.
        system_copies() {
            printf 'LOCATION=backup-disk\n' >"$update_backups/$digest_a"
            printf 'LOCATION=data-disk\n' >"$update_backups/$digest_b"
            mkdir -p "$system_backup_base/$digest_b" "$system_backup_base/$digest_c"
            if [ "${1-}" = link ]; then
                mkdir -p "$sb/elsewhere/volumes"
                touch "$sb/elsewhere/volumes/db"
                ln -s "$sb/elsewhere" "$system_backup_base/$digest_a"
            else
                mkdir -p "$system_backup_base/$digest_a/volumes"
                touch "$system_backup_base/$digest_a/volumes/db"
            fi
            case_shows() { find "$system_backup_base" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort; }
        }
        # The encrypted disk: its container is open until cryptsetup closes it.
        encrypted_disk() {
            printf 'ENCRYPTION=luks2\n' >"$records/backup.env"
            touch "$sb/mapper-open"
            mapper_open() { [ -e "$sb/mapper-open" ]; }
            findmnt() { :; }
            cryptsetup() { echo "$*" >>"$sb/cryptsetup"; [ "$*" != "close kamerplanter-backup" ] || rm -f "$sb/mapper-open"; }
            case_shows() {
                if [ -e "$sb/cryptsetup" ]; then cat "$sb/cryptsetup"; fi
                if mapper_open; then echo open; else echo closed; fi
            }
        }
        case $1 in
            pending) echo 'a b checking' >"$update_state/pending" ;;
            blank-pending) printf ' \n' >"$update_state/pending" ;;
            unreadable-pending) ln -s "$sb/nowhere" "$update_state/pending" ;;
            credential) echo /dev/disk/by-id/virtio-b >"$system_credentials/kamerplanter.backup-disk" ;;
            stored-credential) echo /dev/disk/by-id/virtio-b >"$sb/credstore/kamerplanter.backup-disk" ;;
            user-file) rm "$records/data.env"; echo BACKUP_DISK=/dev/disk/by-id/virtio-b >"$user" ;;
            twice) (cmd_retire backup) >/dev/null 2>&1 ;;
            # Another program holds the lock of the update actions: a lock
            # belongs to the open file, so descriptor 7 refuses cmd_retire's 8.
            update-running) exec 7>"$update_state/.lock"; flock -n 7 ;;
            # Read line by line, this name would delete d2, the record of the
            # backup on the data disk, and leave the record itself (#168).
            newline-name) printf 'LOCATION=backup-disk\n' >"$update_backups/"$'d3\nd2' ;;
            guard) systemctl() { echo activating; } ;;
            health) systemctl() { echo active; } ;;
            left-mounted)
                # The record, naming, key and update record deleted by hand, not rebooted yet.
                rm "$records/backup.env" "$records/keys/backup.key" "$update_backups/d1"
                printf 'DATA_DISK=/dev/disk/by-id/virtio-a\n' >"$naming_file"
                mountpoint() { [ ! -e "$sb/unmounted" ]; }
                umount() { touch "$sb/unmounted"; }
                ;;
            system-copy) system_copies ;;
            # A copy that is a link is never deleted through it: the run is
            # refused before anything changes; what it points to stays.
            system-copy-link)
                system_copies link
                case_shows() { find "$sb/elsewhere" -type f -printf '%P\n'; }
                ;;
            # The deletion fails: the run stops before that record goes, and says so.
            system-copy-fails)
                system_copies
                # shellcheck disable=SC2329 # called by cmd_retire
                backup_delete() { return 1; }
                ;;
            # Interrupted after the copy of a went, and after the record of d1
            # went: run again, the retire completes as in one run.
            interrupted-copy | interrupted-record)
                system_copies
                if [ "$1" = interrupted-copy ]; then stop_at='backup-copy-deleted'; else stop_at='backup-forgotten'; fi
                if (
                    log_event() { if [ "$1" = "$stop_at" ]; then exit 9; fi; }
                    cmd_retire backup
                ) >/dev/null 2>&1; then
                    case_shows() { echo not interrupted; }
                fi
                ;;
            encrypted) encrypted_disk ;;
            encrypted-mounted) encrypted_disk; findmnt() { echo /var/mnt/elsewhere; } ;;
            encrypted-close-fails) encrypted_disk; cryptsetup() { return 1; } ;;
            key-copies)
                retire_credstores=("$sb/local-credstore")
                mkdir -p "$sb/local-credstore"
                for f in "$keys/kamerplanter.backup-disk-key" "$sb/credstore/kamerplanter.backup-disk-key" \
                    "$sb/local-credstore/kamerplanter.backup-disk-key" "$sb/system-credentials/kamerplanter.backup-disk-key"; do
                    printf 'the next key, never shown\n' >"$f"
                done
                # How many of the four are left, and whether any output shows a key.
                case_shows() {
                    cat "$keys/kamerplanter.backup-disk-key" "$sb/credstore/kamerplanter.backup-disk-key" \
                        "$sb/local-credstore/kamerplanter.backup-disk-key" "$sb/system-credentials/kamerplanter.backup-disk-key" | wc -l
                    if grep -qF "never shown" <<<"$out"; then echo shown; fi
                }
                ;;
            dropin)
                mkdir -p "$sb/units/kamerplanter-backup-disk.service.d"
                printf '[Service]\nSetCredential=kamerplanter.backup-disk:/dev/disk/by-id/virtio-b\n' \
                    >"$sb/units/kamerplanter-backup-disk.service.d/naming.conf"
                ;;
            # A drop-in both disk units read, quoted and spaced.
            dropin-prefix)
                mkdir -p "$sb/units/kamerplanter-.service.d"
                printf '[Service]\nLoadCredential = "kamerplanter.backup-disk:/etc/kp-backup-name"\n' \
                    >"$sb/units/kamerplanter-.service.d/naming.conf"
                ;;
            # The data disk unit's own file in a unit directory, which imports
            # the backup disk's naming as well.
            dropin-data-unit)
                printf '[Service]\nLoadCredentialEncrypted=kamerplanter.backup-disk\n' >"$sb/units/kamerplanter-data-disk.service"
                ;;
            # Another credential, the naming one in a comment, and an import
            # (from the stores checked above) name nothing here.
            dropin-other)
                mkdir -p "$sb/units/kamerplanter-backup-disk.service.d"
                printf '[Service]\nSetCredential=kamerplanter.backup-disk-key:x\n#SetCredential=kamerplanter.backup-disk:/dev/disk/by-id/virtio-b\nImportCredential=kamerplanter.backup-disk\n' \
                    >"$sb/units/kamerplanter-backup-disk.service.d/other.conf"
                ;;
        esac
        out=$(cmd_retire "${2:-backup}" 2>&1)
        rc=$?
        out=${out//$sb/SB}
        printf '%s|%s|%s|%s|%s|%s' "$rc" "$(grep -v '^#' "$naming_file" | paste -sd,)" \
            "$(searched "$records" -maxdepth 1 -name '*.env' ! -name naming.env -printf '%f\n' | sort | paste -sd,)" \
            "$(searched "$update_backups" -mindepth 1 -printf '%f\n' | sort | paste -sd,)" \
            "$(searched "$keys" -mindepth 1 -printf '%f\n' | sort | paste -sd,)" "${out##*$'\n'}"
        if declare -F case_shows >/dev/null; then printf '|%s' "$(case_shows | paste -sd,)"; fi
    )
}
expect "retire: the backup disk's naming, backup records, record and key go; the data disk's stay" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|the next pre-update backup goes to the next location that may take it (see: kamerplanter-update status)" \
    "$(retire_with ok)"
expect "retire: run again, there is nothing left to retire" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|no backup disk is set up or named; nothing to retire" \
    "$(retire_with twice)"
expect "retire: a backup record whose name holds a newline goes as one record; the data disk's stays (#168)" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|the next pre-update backup goes to the next location that may take it (see: kamerplanter-update status)" \
    "$(retire_with newline-name)"
unchanged="DATA_DISK=/dev/disk/by-id/virtio-a,BACKUP_DISK=/dev/disk/by-id/virtio-b,BACKUP_DISK_FORCE=1|backup.env,data.env|d1,d2|backup.key,data.key"
expect "retire: refused while an update action holds its lock, nothing changed" \
    "1|$unchanged|an update action is running; retire the backup disk once it is done" \
    "$(retire_with update-running)"
expect "retire: refused while an update is not decided, nothing changed" \
    "1|$unchanged|an update is not decided yet (see: kamerplanter-update status), and its return would restore the backup taken before it; retire the backup disk once it is decided" \
    "$(retire_with pending)"
expect "retire: a record of the update being checked of whitespace only is none, as for kamerplanter-update" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|the next pre-update backup goes to the next location that may take it (see: kamerplanter-update status)" \
    "$(retire_with blank-pending)"
expect "retire: a record of the update being checked that cannot be read counts as one: refused, nothing changed" \
    "1|$unchanged|an update is not decided yet (see: kamerplanter-update status), and its return would restore the backup taken before it; retire the backup disk once it is decided" \
    "$(retire_with unreadable-pending)"
expect "retire: refused while the guard runs, nothing changed" \
    "1|$unchanged|kamerplanter-update-guard.service is running; retire the backup disk once it is done" \
    "$(retire_with guard)"
expect "retire: refused while the health check runs (Type=exec: active), nothing changed" \
    "1|$unchanged|kamerplanter-update-health.service is running; retire the backup disk once it is done" \
    "$(retire_with health)"
expect "retire: a disk retired by hand but still mounted is unmounted, not reported as nothing to retire" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|the next pre-update backup goes to the next location that may take it (see: kamerplanter-update status)" \
    "$(retire_with left-mounted)"
expect "retire: refused while a credential from the firmware names the disk, nothing changed" \
    "1|$unchanged|the backup disk is still named by the credential kamerplanter.backup-disk in SB/system-credentials/kamerplanter.backup-disk, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with credential)"
expect "retire: refused while a credential store names the disk, nothing changed" \
    "1|$unchanged|the backup disk is still named by the credential kamerplanter.backup-disk in SB/credstore/kamerplanter.backup-disk, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with stored-credential)"
expect "retire: refused while the user file on the system disk names the disk, nothing changed" \
    "1|DATA_DISK=/dev/disk/by-id/virtio-a,BACKUP_DISK=/dev/disk/by-id/virtio-b,BACKUP_DISK_FORCE=1|backup.env|d1,d2|backup.key,data.key|the backup disk is still named by the setting BACKUP_DISK in SB/user.env, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with user-file)"
expect "retire: the data disk is never retired" "2" "$(retire_with ok data | cut -d'|' -f1)"
done_line="the next pre-update backup goes to the next location that may take it (see: kamerplanter-update status)"
retired="0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2,$digest_b|data.key|$done_line|$digest_b,$digest_c"
expect "retire: the system disk's copy of a backup on the disk goes with its record; the data disk's backup and a copy no record names stay (#102)" \
    "$retired" "$(retire_with system-copy)"
with_copies="DATA_DISK=/dev/disk/by-id/virtio-a,BACKUP_DISK=/dev/disk/by-id/virtio-b,BACKUP_DISK_FORCE=1|backup.env,data.env|d1,d2,$digest_a,$digest_b|backup.key,data.key"
expect "retire: refused while that copy is a symbolic link; nothing changed, nothing deleted through it (#102)" \
    "1|$with_copies|the copy on the system disk of a pre-update backup on the backup disk cannot be deleted: SB/update/backup/$digest_a is a symbolic link; a return to that version may restore it in place of the backup on the disk; remove it by hand first; nothing is changed|volumes/db" \
    "$(retire_with system-copy-link)"
expect "retire: a copy that cannot be deleted stops the run before its record goes, and is said (#102)" \
    "1|DATA_DISK=/dev/disk/by-id/virtio-a|backup.env,data.env|d2,$digest_a,$digest_b|backup.key,data.key|the copy SB/update/backup/$digest_a on the system disk of the pre-update backup on the backup disk could not be deleted; the disk is unmounted, its container closed and its naming deleted, and it is still set up: run this again; nothing else is changed|$digest_a,$digest_b,$digest_c" \
    "$(retire_with system-copy-fails)"
expect "retire: interrupted after a copy went, before its record: run again, it completes (#102)" \
    "$retired" "$(retire_with interrupted-copy)"
expect "retire: interrupted after a backup record went: run again, it completes (#102)" \
    "$retired" "$(retire_with interrupted-record)"
expect "retire: an encrypted disk's container is closed and its stored key deleted (#102)" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|$done_line|close kamerplanter-backup,closed" \
    "$(retire_with encrypted)"
expect "retire: an encrypted disk whose container is still mounted elsewhere: stopped, naming, records and key kept (#102)" \
    "1|$unchanged|SB/mapper is still mounted at /var/mnt/elsewhere; nothing else is changed|open" \
    "$(retire_with encrypted-mounted)"
expect "retire: an encrypted disk whose container cannot be closed: stopped, naming, records and key kept (#102)" \
    "1|$unchanged|SB/mapper could not be closed; the disk is unmounted, and until this is run again or the appliance is rebooted the update tool treats the backup disk as missing; nothing else is changed|open" \
    "$(retire_with encrypted-close-fails)"
expect "retire: the copies of a key it cannot delete are named, by path only, and left (#102)" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key,kamerplanter.backup-disk-key|copies of a key for the backup disk are left in SB/disks/keys/kamerplanter.backup-disk-key, SB/credstore/kamerplanter.backup-disk-key, SB/local-credstore/kamerplanter.backup-disk-key, SB/system-credentials/kamerplanter.backup-disk-key: a blank backup disk named next is encrypted with the key found there, so delete each one that is not the key meant for it; a credential in SB/system-credentials comes from the firmware or the hypervisor and goes only once it is no longer passed|4" \
    "$(retire_with key-copies)"
expect "retire: refused while a drop-in sets the naming credential, nothing changed (#102)" \
    "1|$unchanged|the backup disk is still named by the credential kamerplanter.backup-disk set in SB/units/kamerplanter-backup-disk.service.d/naming.conf, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with dropin)"
expect "retire: refused while a prefix drop-in both disk units read loads it, named once (#102)" \
    "1|$unchanged|the backup disk is still named by the credential kamerplanter.backup-disk set in SB/units/kamerplanter-.service.d/naming.conf, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with dropin-prefix)"
expect "retire: refused while the data disk unit's own file loads it, nothing changed (#102)" \
    "1|$unchanged|the backup disk is still named by the credential kamerplanter.backup-disk set in SB/units/kamerplanter-data-disk.service, which would set it up again at the next start; remove that naming first; nothing is changed" \
    "$(retire_with dropin-data-unit)"
expect "retire: another credential, a comment and an import in a drop-in do not refuse it (#102)" \
    "0|DATA_DISK=/dev/disk/by-id/virtio-a|data.env|d2|data.key|$done_line" \
    "$(retire_with dropin-other)"

# The configuration check checks the disk naming of the user file only where
# the disk service reads it: not on the data disk.
# shellcheck source=tests/unit/lib/sandbox.sh
. "$root/tests/unit/lib/sandbox.sh"
configure_with() {  # configure_with DATA_DISK_SET_UP USER_FILE: the exit status of configure in a sandbox
    (
        sb=$(mktemp -d "$work/configure.XXXXXX")
        sandbox_install "$sb" "$root/image/rootfs" /usr/libexec/kamerplanter/configure /usr/lib/kamerplanter/env.sh
        mkdir -p "$sb/usr/share/kamerplanter" "$sb/etc/kamerplanter" "$sb/var/lib/kamerplanter/disks" \
            "$sb/var/lib/kamerplanter/pinned" "$sb/var/mnt/kamerplanter-data" \
            "$sb/var/lib/containers/storage/volumes/arangodb_data" "$sb/var/lib/containers/storage/volumes/valkey_data"
        cp "$root/image/rootfs/usr/share/kamerplanter/kamerplanter.env" "$sb/usr/share/kamerplanter/"
        printf '%s\n' "$2" >"$sb/etc/kamerplanter/kamerplanter.env"
        MOUNTED=
        if [ "$1" = yes ]; then touch "$sb/var/lib/kamerplanter/disks/data.env"; MOUNTED=1; fi
        sandbox_mounts
        bash "$sb/usr/libexec/kamerplanter/configure" >"$sb/out" 2>&1
        echo "$?"
    )
}
bad=$'DATA_DISK=/dev/sdb\nDATA_DISK_FORCE=yes\nBACKUP_DISK=/dev/sdc'
expect "configure: no data disk, a valid naming passes" 0 "$(configure_with no 'DATA_DISK=/dev/disk/by-id/virtio-a')"
expect "configure: no data disk, an invalid naming keeps the services stopped" 1 "$(configure_with no "$bad")"
expect "configure: user file on the data disk, its naming is not checked" 0 "$(configure_with yes "$bad")"
expect "configure: user file on the data disk, other settings are still checked" 1 "$(configure_with yes 'UPDATE_WINDOW=25:00')"

# --- switching the data disk to another disk (E17) ---
# U10: the whole table of switch_transition: every state and event, what
# follows or nothing.
table=''
for s in none requested copying moved verified falling-back failed; do
    for e in request start refuse copied abandon healthy unhealthy missing returned; do
        n=$(switch_transition "$s" "$e")
        if [ -n "$n" ]; then table+="$s/$e=$n "; fi
    done
done
expect "switch: the transitions" \
    "none/request=requested requested/start=copying requested/refuse=failed copying/start=copying copying/copied=moved copying/abandon=failed moved/healthy=verified moved/unhealthy=falling-back moved/missing=moved verified/request=requested falling-back/returned=failed failed/request=requested " \
    "$table"
expect "switch: the fields of switch.env, STATE first" \
    "STATE MOVE_ID TARGET TO_UUID TO_ENCRYPTION FROM_UUID FROM_ENCRYPTION FROM_NAMING UNENCRYPTED FORCED REUSE_ID BACKUPS REQUESTED STARTED MOVED VERIFIED FAILED REASON" \
    "${switch_fields[*]}"

# U11: why the command refuses before it looks at the disk (R2, R7).
# Arguments: TARGET PENDING MOVE SWITCH DATA FROM_ENCRYPTION KEYED UNENCRYPTED.
new=/dev/disk/by-id/virtio-new
expect "switch: onto the system disk from an unencrypted disk" "" "$(switch_refusal system 1 '' '' ok none 0 0)"
expect "switch refused (R7): onto the system disk from an encrypted disk without --unencrypted" \
    "the data disk is encrypted, and the system disk is not: confirm that the data goes onto the unencrypted system disk with --unencrypted" \
    "$(switch_refusal system 1 '' '' ok luks2 0 0)"
expect "switch (R7): onto the system disk from an encrypted disk, confirmed" "" "$(switch_refusal system 1 '' '' ok luks2 0 1)"
expect "switch refused: onto the system disk with --key-file" \
    "the system disk is not encrypted by the appliance, so --key-file does not apply to it" \
    "$(switch_refusal system 1 '' '' ok none 1 0)"
expect "switch refused: onto the system disk, the checks before it as for a disk" \
    "an update is not decided yet (see: kamerplanter-update status); switch the data disk once it is decided|the move from the system disk onto the data disk is copying, not verified yet (see: disks status)|a switch of the data disk is moved already (see: disks status)|no data disk is set up; name one with: disks name data PATH" \
    "$(switch_refusal system 0 '' '' ok none 0 0)|$(switch_refusal system 1 copying '' ok none 0 0)|$(switch_refusal system 1 '' moved ok none 0 0)|$(switch_refusal system 1 '' '' not-set-up none 0 0)"
expect "switch refused: an update undecided" \
    "an update is not decided yet (see: kamerplanter-update status); switch the data disk once it is decided" \
    "$(switch_refusal "$new" 0 '' '' ok none 0 0)"
expect "switch refused: an unreadable pending record counts as one" \
    "an update is not decided yet (see: kamerplanter-update status); switch the data disk once it is decided" \
    "$(switch_refusal "$new" 2 '' '' ok none 0 0)"
for m in copying moved falling-back failed; do
    expect "switch refused: the first move is $m" \
        "the move from the system disk onto the data disk is $m, not verified yet (see: disks status)" \
        "$(switch_refusal "$new" 1 "$m" '' ok none 0 0)"
done
for m in '' verified cleaned; do
    expect "switch: a first move ${m:-never made} does not refuse (OQ-7)" "" "$(switch_refusal "$new" 1 "$m" '' ok none 0 0)"
done
for w in requested copying moved falling-back; do
    expect "switch refused: another switch is $w" "a switch of the data disk is $w already (see: disks status)" \
        "$(switch_refusal "$new" 1 verified "$w" ok none 0 0)"
done
for w in verified failed; do
    expect "switch: an earlier switch $w does not refuse" "" "$(switch_refusal "$new" 1 verified "$w" ok none 0 0)"
done
expect "switch refused: no data disk set up" "no data disk is set up; name one with: disks name data PATH" \
    "$(switch_refusal "$new" 1 '' '' not-set-up none 0 0)"
expect "switch refused: the data disk missing" \
    "the data disk is missing or not in place (see: systemctl status kamerplanter-data-disk.service)" \
    "$(switch_refusal "$new" 1 '' '' missing none 0 0)"
expect "switch refused: the data disk under another identity" \
    "the data disk is mounted under another identity than the one it was set up with" \
    "$(switch_refusal "$new" 1 '' '' foreign none 0 0)"
expect "switch refused (R7): encrypted onto unencrypted without --unencrypted" \
    "the data disk is encrypted, and no key is given for the new disk: give one with --key-file FILE, or confirm that the data goes onto an unencrypted disk with --unencrypted" \
    "$(switch_refusal "$new" 1 '' '' ok luks2 0 0)"
expect "switch (R7): encrypted onto unencrypted, confirmed" "" "$(switch_refusal "$new" 1 '' '' ok luks2 0 1)"
expect "switch (R7): encrypted onto encrypted" "" "$(switch_refusal "$new" 1 '' '' ok luks2 1 0)"
expect "switch: unencrypted onto encrypted" "" "$(switch_refusal "$new" 1 '' '' ok none 1 0)"
expect "switch: unencrypted onto unencrypted" "" "$(switch_refusal "$new" 1 '' '' ok none 0 0)"
expect "switch refused: --key-file with --unencrypted" "--key-file and --unencrypted exclude each other" \
    "$(switch_refusal "$new" 1 '' '' ok luks2 1 1)"

# U12: the room a switch needs, and what a blank disk is expected to offer.
expect "switch need: data, 10 % and 32 MiB" 33555532 "$(switch_need 1000 0)"
expect "switch need: the backups count as data" 33555532 "$(switch_need 100 900)"
expect "switch need: the first move's margin, unchanged" $((1000000000 * 11 / 10 + 33554432)) "$(switch_need 1000000000 0)"
expect "blank room: 8 GiB" 7921530307 "$(switch_blank_room 8589934592 0)"
expect "blank room: 8 GiB inside LUKS2" 7904753091 "$(switch_blank_room 8589934592 1)"
expect "blank room: 20 GiB, a 128 MiB journal" 19837380199 "$(switch_blank_room 21474836480 0)"
expect "blank room: 200 GiB, a 1 GiB journal" 198642237440 "$(switch_blank_room 214748364800 0)"
expect "blank room: a tiny disk offers nothing" 0 "$(switch_blank_room 10485760 0)"

# U13: classify does not count the other disk of a switch, never selects it,
# and still counts every other disk that carries kp-data.
from_id=aaaaaaaa-1111-4111-8111-111111111111
to_id=bbbbbbbb-2222-4222-8222-222222222222
old_dev=$'DEVNAME=/dev/vdb\nLABEL=kp-data\nUUID='"$from_id"$'\nTYPE=ext4\n'
new_dev=$'DEVNAME=/dev/vdc\nLABEL=kp-data\nUUID='"$to_id"$'\nTYPE=ext4\n'
stray=$'DEVNAME=/dev/vdd\nLABEL=kp-data\nUUID=cccccccc-3333-4333-8333-333333333333\nTYPE=ext4\n'
expect "tolerance: without it, two disks with kp-data are a duplicate" "duplicate /dev/vdb /dev/vdc" \
    "$(printf '%s\n%s' "$old_dev" "$new_dev" | classify kp-data "$to_id")"
expect "tolerance: the old disk is not counted beside the new one" "ok /dev/vdc" \
    "$(printf '%s\n%s' "$old_dev" "$new_dev" | classify kp-data "$to_id" "uuid:$from_id")"
expect "tolerance: the new disk is not counted beside the old one" "ok /dev/vdb" \
    "$(printf '%s\n%s' "$old_dev" "$new_dev" | classify kp-data "$from_id" "uuid:$to_id")"
expect "tolerance: never selected: the disk recorded missing is missing" missing \
    "$(printf '%s\n' "$old_dev" | classify kp-data "$to_id" "uuid:$from_id")"
expect "tolerance: the disk recorded is never left out" "ok /dev/vdc" \
    "$(printf '%s\n%s' "$old_dev" "$new_dev" | classify kp-data "$to_id" "uuid:$from_id" "uuid:$to_id")"
expect "tolerance: any other disk with kp-data still counts" "duplicate /dev/vdc /dev/vdd" \
    "$(printf '%s\n%s\n%s' "$old_dev" "$new_dev" "$stray" | classify kp-data "$to_id" "uuid:$from_id")"
expect "tolerance: an unknown disk alone is still foreign" "foreign /dev/vdd cccccccc-3333-4333-8333-333333333333" \
    "$(printf '%s\n%s' "$old_dev" "$stray" | classify kp-data "$to_id" "uuid:$from_id")"
formers=$'aaaaaaaa-1111-4111-8111-111111111111 former m 2026-01-01T00:00:00Z pending\ncccccccc-3333-4333-8333-333333333333 target m 2026-01-01T00:00:00Z done\nnot-a-uuid former m t pending'
for w in copying moved falling-back; do
    expect "tolerated: both disks while the switch is $w" "uuid:$from_id uuid:$to_id" \
        "$(former_tolerated "$w" "${from_id^^}" "$to_id" </dev/null | paste -sd' ')"
done
for w in '' requested verified failed; do
    expect "tolerated: neither disk while the switch is ${w:-not recorded}" "" \
        "$(former_tolerated "$w" "$from_id" "$to_id" </dev/null)"
done
expect "tolerated: a former disk only while its label is pending" "uuid:$from_id" \
    "$(former_tolerated verified "$from_id" "$to_id" <<<"$formers")"
blk=$(printf '%s\n%s' "$old_dev" "$new_dev")
expect "uuid_device: the device of a UUID, case-blind" /dev/vdc "$(uuid_device "${to_id^^}" <<<"$blk")"
expect "uuid_device: none" "" "$(uuid_device cccccccc-3333-4333-8333-333333333333 <<<"$blk")"
expect "uuid_device: two devices with one UUID give none" "" "$(printf '%s\n%s' "$old_dev" "${old_dev/vdb/vde}" | uuid_device "$from_id")"

# U14: the disk the records name in each state, and the records brought there.
reconciled=''
for w in none requested copying moved verified falling-back failed; do reconciled+="$w=$(switch_reconcile "$w") "; done
expect "reconcile: which disk the records name" \
    "none= requested=from copying=from moved=to verified=to falling-back=to failed=from " "$reconciled"
# switch_case FROM_ENC TO_ENC [FILES...]: a sandbox of the disk records with
# the keys given as NAME=CONTENT in keys/; prints nothing.
switch_case() {
    sb=$(mktemp -d "$work/switch.XXXXXX")
    records=$sb keys=$sb/keys data_disk_switch=$sb/switch.env switch_from=$sb/switch-from.env
    switch_target=$sb/switch-target.env update_backups=$sb/backups naming_file=$sb/naming.env record=$sb/data.env
    mkdir -p "$keys" "$update_backups"
    switch_write --new STATE=moved TARGET=/dev/disk/by-id/virtio-new TO_UUID="$to_id" FROM_UUID="$from_id" \
        FROM_NAMING=/dev/disk/by-id/virtio-old TO_ENCRYPTION="$2" FROM_ENCRYPTION="$1" BACKUPS="$digest_a $digest_b"
    shift 2
    local f
    for f in "$@"; do printf '%s' "${f#*=}" >"$keys/${f%%=*}"; done
}
key_state() {  # the keys in keys/, NAME=CONTENT, sorted
    local f out=()
    for f in "$keys"/*; do [ -e "$f" ] && out+=("${f##*/}=$(cat "$f")"); done
    echo "${out[*]}"
}
digest_a=sha256:$(printf 'a%.0s' {1..64})
digest_b=sha256:$(printf 'b%.0s' {1..64})
expect "keys: both encrypted, to the new disk and back" "data.key=new switch-from.key=old|data.key=old switch.key=new" \
    "$({ switch_case luks2 luks2 data.key=old switch.key=new; switch_keys to; key_state; switch_keys from; key_state; } | paste -sd'|')"
expect "keys: once there, again changes nothing" "data.key=new switch-from.key=old" \
    "$(switch_case luks2 luks2 data.key=old switch.key=new; switch_keys to; switch_keys to; key_state)"
expect "keys: a reset between the two moves, completed either way" "data.key=new switch-from.key=old|data.key=old switch.key=new" \
    "$({
        switch_case luks2 luks2 switch-from.key=old switch.key=new; switch_keys to; key_state
        switch_case luks2 luks2 switch-from.key=old switch.key=new; switch_keys from; key_state
    } | paste -sd'|')"
expect "keys: unencrypted onto encrypted" "data.key=new|switch.key=new" \
    "$({ switch_case none luks2 switch.key=new; switch_keys to; key_state; switch_keys from; key_state; } | paste -sd'|')"
expect "keys: encrypted onto unencrypted" "switch-from.key=old|data.key=old" \
    "$({ switch_case luks2 none data.key=old; switch_keys to; key_state; switch_keys from; key_state; } | paste -sd'|')"
expect "keys: after a return, the old key stays where it is" "data.key=old" \
    "$(switch_case luks2 luks2 data.key=old; switch_keys from; key_state)"
# switch_records: data.env, the naming and the records of the backups taken
# along name the disk of the state; the checksums of a backup stay (R6).
records_case() {
    switch_case none none
    printf 'LABEL=kp-data\nTYPE=ext4\nUUID=%s\nENCRYPTION=none\nNAMED=/dev/disk/by-id/virtio-old\n' "$from_id" >"$record"
    cp "$record" "$switch_from"
    printf 'LABEL=kp-data-next\nTYPE=ext4\nUUID=%s\nENCRYPTION=none\n' "$to_id" >"$switch_target"
    printf 'DATA_DISK=/dev/disk/by-id/virtio-old\nDATA_DISK_FORCE=1\nBACKUP_DISK=/dev/disk/by-id/virtio-b\n' >"$naming_file"
    printf 'LOCATION=data-disk\nUUID=%s\nSHA256=s\nSHA256_FULL=f\nTAKEN=t\nTO=x\n' "$from_id" >"$update_backups/$digest_a"
    printf 'LOCATION=backup-disk\nUUID=%s\nSHA256=s\n' "$from_id" >"$update_backups/$digest_b"
    printf 'LOCATION=data-disk\nUUID=%s\nSHA256=s\n' "$from_id" >"$update_backups/$digest_c"
}
digest_c=sha256:$(printf 'c%.0s' {1..64})
records_seen() {  # records_seen RC: what the records say after switch_records, and its status RC
    printf '%s|%s|%s|%s|%s|%s' "$(grep -E '^(LABEL|UUID|NAMED)=' "$record" | paste -sd,)" "$(grep -v '^#' "$naming_file" | paste -sd,)" \
        "$(paste -sd, "$update_backups/$digest_a")" "$(record_field UUID "$update_backups/$digest_b")" \
        "$(record_field UUID "$update_backups/$digest_c")" "$1"
}
expect "records: to the new disk" \
    "LABEL=kp-data,UUID=$to_id,NAMED=/dev/disk/by-id/virtio-new|DATA_DISK=/dev/disk/by-id/virtio-new,BACKUP_DISK=/dev/disk/by-id/virtio-b|LOCATION=data-disk,SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,UUID=$to_id|$from_id|$from_id|0" \
    "$(records_case; switch_records to; records_seen "$?")"
expect "records: to the new disk twice is once" \
    "LABEL=kp-data,UUID=$to_id,NAMED=/dev/disk/by-id/virtio-new|DATA_DISK=/dev/disk/by-id/virtio-new,BACKUP_DISK=/dev/disk/by-id/virtio-b|LOCATION=data-disk,SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,UUID=$to_id|$from_id|$from_id|0" \
    "$(records_case; switch_records to; switch_records to; records_seen "$?")"
expect "records: back to the old disk: its record, its naming, the backups' UUID" \
    "LABEL=kp-data,UUID=$from_id,NAMED=/dev/disk/by-id/virtio-old|DATA_DISK=/dev/disk/by-id/virtio-old,BACKUP_DISK=/dev/disk/by-id/virtio-b|LOCATION=data-disk,SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,UUID=$from_id|$from_id|$from_id|0" \
    "$(records_case; switch_records to; switch_records from; records_seen "$?")"
expect "records: before the commit, back to the old disk changes nothing but a forced naming stays" \
    "LABEL=kp-data,UUID=$from_id,NAMED=/dev/disk/by-id/virtio-old|DATA_DISK=/dev/disk/by-id/virtio-old,DATA_DISK_FORCE=1,BACKUP_DISK=/dev/disk/by-id/virtio-b|LOCATION=data-disk,UUID=$from_id,SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x|$from_id|$from_id|0" \
    "$(records_case; switch_records from; records_seen "$?")"
expect "records: the move-targets keep the new disk while the switch is not over" "$to_id" \
    "$(switch_case none none; switch_write STATE=copying; log_event() { :; }; printf '%s\n' "$to_id" >"$records/move-targets"; prune_targets; cat "$records/move-targets")"
expect "records: and drop it once it failed" "" \
    "$(switch_case none none; switch_write STATE=failed; log_event() { :; }; printf '%s\n' "$to_id" >"$records/move-targets"; prune_targets; cat "$records/move-targets")"
expect "former-disks: a line per disk, replaced, its label marked" \
    "$to_id target m done|$from_id former m pending" \
    "$(switch_case none none; data_disk_former=$sb/former-disks; now() { echo T; }
       former_add "$from_id" former m pending; former_add "$to_id" target m pending; former_add "${from_id^^}" former m pending
       former_mark "$to_id" "done"; awk '{print $1, $2, $3, $5}' "$data_disk_former" | paste -sd'|')"
expect "former-disks: the disk of a failed switch switched onto is dropped, the others kept" "$from_id former|" \
    "$(switch_case none none; data_disk_former=$sb/former-disks; now() { echo T; }
       former_add "$from_id" former m pending; former_add "$to_id" target m "done"; former_drop "${to_id^^}"
       kept=$(awk '{print $1, $2}' "$data_disk_former"); former_drop "$from_id"; printf '%s|%s' "$kept" "$(cat "$data_disk_former")")"

# U14 (system disk, #22 item B): a switch onto the system disk names no
# disk: data.env goes (switch-from.env keeps it), DATA_DISK and its force
# leave the naming, move.env is kept apart under the switch's move ID, and
# the backups taken along say LOCATION=system-disk; back from it, each is
# undone. Only the backups the switch took along change.
sw=dddddddd-4444-4444-8444-444444444444
names_in() {  # names_in DIR [PATTERN]: the names in DIR that match PATTERN (default *), sorted, on one line
    local f out=()
    for f in "$1"/${2:-*}; do if [ -e "$f" ]; then out+=("${f##*/}"); fi; done
    echo "${out[*]}"
}
system_case() {
    records_case
    data_disk_move=$sb/move.env
    printf 'STATE=verified\nMOVE_ID=m\n' >"$data_disk_move"
    switch_write TARGET=system TO_UUID= MOVE_ID="$sw"
}
system_seen() {  # system_seen RC: what the records say after switch_records, and its status RC
    printf '%s|%s|%s|%s|%s|%s|%s|%s' "$(if [ -e "$record" ]; then grep -E '^UUID=' "$record"; else echo none; fi)" \
        "$(grep -v '^#' "$naming_file" | paste -sd,)" "$(paste -sd, "$update_backups/$digest_a")" \
        "$(record_field LOCATION "$update_backups/$digest_b")" "$(record_field LOCATION "$update_backups/$digest_c")" \
        "$(record_field STATE "$data_disk_move")" "$(record_field STATE "$sb/move-before-switch-$sw.env")" "$1"
}
expect "records: to the system disk" \
    "none|BACKUP_DISK=/dev/disk/by-id/virtio-b|SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,LOCATION=system-disk,UUID=|backup-disk|data-disk||verified|0" \
    "$(system_case; switch_records to; system_seen "$?")"
expect "records: to the system disk twice is once" \
    "none|BACKUP_DISK=/dev/disk/by-id/virtio-b|SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,LOCATION=system-disk,UUID=|backup-disk|data-disk||verified|0" \
    "$(system_case; switch_records to; switch_records to; system_seen "$?")"
expect "records: back from the system disk to the old disk" \
    "UUID=$from_id|DATA_DISK=/dev/disk/by-id/virtio-old,BACKUP_DISK=/dev/disk/by-id/virtio-b|SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x,LOCATION=data-disk,UUID=$from_id|backup-disk|data-disk|verified||0" \
    "$(system_case; switch_records to; switch_records from; system_seen "$?")"
expect "records: before the commit, back from the system disk changes nothing but a forced naming stays" \
    "UUID=$from_id|DATA_DISK=/dev/disk/by-id/virtio-old,DATA_DISK_FORCE=1,BACKUP_DISK=/dev/disk/by-id/virtio-b|LOCATION=data-disk,UUID=$from_id,SHA256=s,SHA256_FULL=f,TAKEN=t,TO=x|backup-disk|data-disk|verified||0" \
    "$(system_case; switch_records from; system_seen "$?")"
expect "records: without the kept record of the old disk, data.env is not deleted" "UUID=$from_id|1" \
    "$(system_case; rm -f "$switch_from"; switch_records to; rc=$?; printf '%s|%s' "$(grep -E '^UUID=' "$record")" "$rc")"
expect "records: a data disk without a move record keeps none (OQ-7)" "0|0" \
    "$(system_case; rm -f "$data_disk_move"; switch_records to && switch_records from; rc=$?; printf '%s|%s' "$(names_in "$sb" 'move*' | wc -w)" "$rc")"
expect "switch shown: the system disk, or the path" "the system disk|/dev/disk/by-id/virtio-new" \
    "$(switch_case none none; switch_write TARGET=system; switch_shown)|$(switch_case none none; switch_shown)"

# U17: a switch onto the system disk comments out the disk naming in the
# copied user file, where it would name disks again, and writes
# /etc/kamerplanter into every other installed deployment (deploy-etc).
uf=$(mktemp "$work/u17-user.XXXXXX")
printf 'UPDATE_WINDOW=03:00\nDATA_DISK=/dev/disk/by-id/virtio-old\n BACKUP_DISK_FORCE=1\n' >"$uf"
unname_user_file "$uf" "copied from the data disk"
expect "user file: the naming commented out with the note given, the rest kept" \
    "UPDATE_WINDOW=03:00|# copied from the data disk|# DATA_DISK=/dev/disk/by-id/virtio-old|#  BACKUP_DISK_FORCE=1" "$(paste -sd'|' "$uf")"
printf 'DATA_DISK=x\n' >"$uf"
unname_user_file "$uf"
expect "user file: without a note, the note of the data disk" \
    "# This file lies on the data disk, where it names no disk; name disks on the system disk: /usr/libexec/kamerplanter/disks name ROLE PATH [force]" \
    "$(head -n1 "$uf")"
dp=$(mktemp -d "$work/u17-deploy.XXXXXX")
mkdir -p "$dp/os/deploy/a.0/etc/kamerplanter" "$dp/os/deploy/b.0/etc" "$dp/os/deploy/c.0/etc/kamerplanter" "$dp/os/deploy/d.0" "$dp/live"
echo stale >"$dp/os/deploy/c.0/etc/kamerplanter/secrets.env"
echo stale >"$dp/os/deploy/c.0/etc/kamerplanter/gone.env"
expect "deployments: every other deployment's /etc/kamerplanter, the booted one left out, one without etc too" \
    "$dp/os/deploy/b.0/etc/kamerplanter|$dp/os/deploy/c.0/etc/kamerplanter" \
    "$(deployments=$dp; deploy_etc_dirs "$dp/os/deploy/a.0/etc/kamerplanter" | paste -sd'|')"
ln -s "$dp/live" "$dp/os/deploy/e.0" 2>/dev/null
mkdir -p "$dp/os/deploy/f.0/etc" && ln -s "$dp/live" "$dp/os/deploy/f.0/etc/kamerplanter"
expect "deployments: a /etc/kamerplanter that is a symbolic link fails, named" "1|$dp/os/deploy/f.0/etc/kamerplanter is not a directory" \
    "$(said=$(deployments=$dp; deploy_etc_dirs "$dp/os/deploy/a.0/etc/kamerplanter" 2>&1 >/dev/null); echo "$?|$said")"
rm "$dp/os/deploy/f.0/etc/kamerplanter"
src=$dp/os/deploy/a.0/etc/kamerplanter
printf 'FERNET_KEY=k\n' >"$src/secrets.env"; printf 'A=1\n' >"$src/kamerplanter.env"
chmod 0600 "$src/secrets.env"; chmod 0700 "$src"
for t in b.0 c.0; do deploy_etc_fill "$src" "$dp/os/deploy/$t/etc/kamerplanter" || echo "fill $t failed"; done
expect "deployments: written as a copy of the one in use, what was there before gone, modes kept" \
    "kamerplanter.env secrets.env|kamerplanter.env secrets.env|FERNET_KEY=k|600|700" \
    "$(names_in "$dp/os/deploy/b.0/etc/kamerplanter")|$(names_in "$dp/os/deploy/c.0/etc/kamerplanter")|$(cat "$dp/os/deploy/c.0/etc/kamerplanter/secrets.env")|$(stat -c %a "$dp/os/deploy/b.0/etc/kamerplanter/secrets.env")|$(stat -c %a "$dp/os/deploy/b.0/etc/kamerplanter")"
expect "deploy-etc: only in a mount namespace of its own" "1|deploy-etc runs only in a mount namespace of its own (disks move data system)" \
    "$(said=$( (own_namespace deploy-etc "disks move data system") 2>&1); echo "$?|$said")"

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
