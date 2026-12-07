---
title: Data disk and backup disk
audience: [self-hoster]
content_mode: explanation
track: user-docs
last_updated: 2026-12-06
---

# Data disk and backup disk

By default the appliance keeps everything on one disk, the system disk. You can give it two more, both optional:

- a **data disk** with the label `kp-data`, which holds your configuration, the generated secrets, and the databases
- a **backup disk** with the label `kp-backup`, which receives the database copy taken before each update

With a data disk, the system and your data have separate lives: you can reinstall the system disk, or replace the whole machine, and carry on with the data disk. Without either disk nothing changes; the appliance runs exactly as described in [Updates and rollback](updates.md).

## What lives where

| Disk | Holds |
|---|---|
| System disk | The operating system; the update record and its state in `/var/lib/kamerplanter/update/`; the disk records and the stored keys in `/var/lib/kamerplanter/disks/`; once you set a [recovery passphrase](#recovering-after-a-lost-data-disk), its record `recovery.env` there: the public key and the private key locked with the passphrase, never the passphrase itself |
| Data disk `kp-data` | `/etc/kamerplanter/` (your file `kamerplanter.env` and `secrets.env`); the records in `/var/lib/kamerplanter/pinned/`; the ArangoDB and Valkey volumes; the release marker; after a move, the file `move-id`; pre-update backups when no backup disk takes them |
| Backup disk `kp-backup` | Pre-update backups in `update-backup/`; once you set a [recovery passphrase](#recovering-after-a-lost-data-disk), [recovery copies](#recovery-copies-on-the-backup-disk) in `recovery/` beside it: the configuration, the secrets, and the pins locked with the recovery key |

The paths stay the same with a data disk. The appliance mounts it at `/var/mnt/kamerplanter-data` and binds its directories onto `/etc/kamerplanter`, `/var/lib/kamerplanter/pinned`, and the two volumes, so you keep editing `/etc/kamerplanter/kamerplanter.env` as before. The backup disk is mounted at `/var/mnt/kamerplanter-backup`. Both are mounted `nosuid,nodev,noexec`, after a file system check, before any Kamerplanter service starts.

## Choosing a disk

Use a local disk: a second virtual disk, a second internal drive, a USB disk, or a USB stick. Network storage is refused, including network file systems, network block devices, and disks attached over iSCSI or Fibre Channel.

!!! warning "Removable media"
    The data disk carries the generated secrets and the whole database; a backup disk carries a full copy of the database. Whoever takes an unencrypted stick or disk away can read both. [Encrypt](#encryption) a disk that can leave the premises.

    A database writes constantly. A USB stick wears out under this and can lose data on a power cut; prefer a USB disk or SSD. For a hosted VM, a second disk is stored by the provider like the first.

## Setting up a disk

A disk is used only when you name it explicitly, by a path under `/dev/disk/by-id/` or `/dev/disk/by-uuid/`. Find the path with:

```bash
ls -l /dev/disk/by-id/
```

Name it in one of these ways:

- **On the system disk**, on an appliance that runs already, as root:

    ```bash
    /usr/libexec/kamerplanter/disks name data /dev/disk/by-id/usb-Example_Disk_0123456789-0:0
    /usr/libexec/kamerplanter/disks name backup /dev/disk/by-id/ata-Example_SSD_ABC123
    ```

    This writes `/var/lib/kamerplanter/disks/naming.env` (root, 0600), which you may also edit by hand as `DATA_DISK=…` and `BACKUP_DISK=…`. `disks name backup none` removes a naming; a backup disk set up already stays in use until you [retire it](#retiring-a-disk).

- **In your file** `/etc/kamerplanter/kamerplanter.env` as `DATA_DISK=…` or `BACKUP_DISK=…`, but only while no data disk is set up. Once one is, that file lies on the data disk, and anyone who has had the disk in their hands could have changed it. So the appliance then ignores `DATA_DISK`, `BACKUP_DISK`, and their `…_FORCE` in that file and says so in `systemctl status kamerplanter-data-disk`; name the backup disk with `disks name` instead. When the appliance copies your file onto the data disk, it comments these lines out there, and the configuration check doesn't check them in the file on the disk, so they never keep the services stopped.

- **As a system credential** `kamerplanter.data-disk` or `kamerplanter.backup-disk` from the provisioner, before the first boot. See [Provisioning](#provisioning).

When two of these name the data disk differently, the appliance uses none of them. One disk can't be named as data disk and as backup disk at once.

What happens to the named disk:

| The disk | Result |
|---|---|
| is blank | Formatted ext4 with the label `kp-data` or `kp-backup` |
| carries an ext4 file system with that label already | Used as it is |
| carries another file system or a partition table | Refused; the message names what it found. `disks name data PATH force` (in the naming file `DATA_DISK_FORCE=1` or `BACKUP_DISK_FORCE=1`; credential `kamerplanter.data-disk-force`, `kamerplanter.backup-disk-force`) formats it anyway, once per device: another path to the same disk doesn't format it again. The device is recorded by its WWN or serial number; a disk that reports neither is recorded by its device number, which can change after a reboot |
| holds the running system, is mounted or in use, or isn't a local disk | Always refused, also when forced |

A disk that something is built on is in use: the message names the holder, as in `… is in use by dm-3`. A reused disk that carries an LVM volume group can get one by itself, since the appliance's base system includes LVM, which activates a volume group once its disks are there. Release the holder and remove the old signatures as root, then name the disk again; `wipefs --all` destroys what the disk held:

```bash
lsblk /dev/disk/by-id/ata-Example_SSD_ABC123              # what is built on the disk
vgchange -an VOLUME_GROUP                                 # an LVM volume group
dmsetup remove NAME                                       # any other mapped device (/dev/mapper/NAME)
wipefs --all /dev/disk/by-id/ata-Example_SSD_ABC123-part1 # each partition first
wipefs --all /dev/disk/by-id/ata-Example_SSD_ABC123       # then the disk
```

Without the signatures, LVM doesn't activate the volume group again at the next boot. A RAID array (`md127`) is stopped with `mdadm --stop /dev/md127` where `mdadm` is installed; otherwise wipe the disk on another computer.

Before it wipes, encrypts, or formats, the appliance locks the disk and checks again that it's still the disk named and holds what it held. A card reader keeps its name, device number, and serial number when you swap its card, so the appliance tells two cards in it apart only by what they hold: don't swap the card while the disk is being set up. A forced format counts once per reader, not per card.

A disk that appears late, such as a USB disk, gets 30 seconds. Once set up, the disk is recorded in `/var/lib/kamerplanter/disks/` on the system disk together with its UUID. On every boot it's found by its label and accepted only under that UUID. A second device with the same label, for example a cloned stick, keeps the services stopped until you remove it.

A naming takes effect when the disk service starts: at the next boot, or at once with `systemctl restart kamerplanter-data-disk.service` for a data disk. For a data disk on an appliance that holds data already, read [Moving an appliance onto a data disk](#moving-an-appliance-onto-a-data-disk) first.

## Checking the disks

```bash
/usr/libexec/kamerplanter/disks status
```

```text
data disk: kp-data, UUID 0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10, mounted at /var/mnt/kamerplanter-data from /dev/sdb
  not encrypted
  release marker: 0.3.0
  /etc/kamerplanter: on the disk (etc)
  /var/lib/kamerplanter/pinned: on the disk (pinned)
  /var/lib/containers/storage/volumes/arangodb_data: on the disk (volumes/arangodb_data)
  /var/lib/containers/storage/volumes/valkey_data: on the disk (volumes/valkey_data)
backup disk: not set up
recovery: no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)
```

The last line says whether a [recovery passphrase](#recovering-after-a-lost-data-disk) is set. Once it is, it reads `recovery: passphrase set on` and the time, followed by the [recovery copies](#recovery-copies-on-the-backup-disk) on the backup disk:

```text
recovery: passphrase set on 2026-12-06T10:02:11Z
  key generation 1
  copies: in /var/mnt/kamerplanter-backup/recovery
  current.kpr: the configuration and pins, written 2026-12-06T10:02:14Z
```

After a [switch to another disk](#switching-the-data-disk), the data disk's entry also shows the state of the switch, its move ID, and each former disk:

```text
  switched onto /dev/disk/by-id/usb-SanDisk_Extreme_4C531001-0:0 on 2026-12-01T09:12:44Z, healthy from it since 2026-12-01T09:16:02Z; the old disk (0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10) is a former data disk
  switch move ID 5f0c2a1e-7b9d-4c3a-8e61-0d2f4b6a8c19 (in move-id at the top of the new disk)
  former data disk 0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10 since 2026-12-01T09:16:02Z
```

A former disk whose label could not be written yet, because it was not attached, is marked `its label is written once it is attached`.

`kamerplanter-update status` shows the data disk and its release marker, the state of a move or of a switch with the former disks (`dataDiskSwitch` in `--json`), where each pre-update backup is, and the same line about the recovery passphrase (`Recovery:`, `recovery` in `--json`). Every set-up, key operation, and step of a move or a switch is also recorded in `/var/lib/kamerplanter/disks/log.jsonl`. To recognise a disk on another machine, look for its label:

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL
```

## Moving an appliance onto a data disk

An appliance that already holds data on its system disk moves it onto a newly named data disk once:

1. Attach a blank disk. A disk that holds nothing but `lost+found` works as well, and so does the disk of an earlier move of this appliance that never completed (see below); any other disk that holds something is refused, since one of the two would be lost.
2. Name it with `/usr/libexec/kamerplanter/disks name data /dev/disk/by-id/…`, or in `/etc/kamerplanter/kamerplanter.env` as `DATA_DISK=…`.
3. Run:

    ```bash
    systemctl restart kamerplanter-data-disk.service
    ```

    This stops the services, copies the data, and starts them again from the disk. If a service stays stopped afterwards, run `systemctl start kamerplanter.target`. A reboot does the same. `systemctl restart kamerplanter.target` alone doesn't, because it doesn't restart the disk service.

The appliance copies `/etc/kamerplanter`, the records, and both volumes onto the disk, compares the copy, and syncs it before it uses the disk. Of the volumes it compares everything a pre-update backup is checked by (see [Updates and rollback](updates.md)): the content of every file, owners, modes, links, the extended attributes (the SELinux labels, the ACLs, and any other), and which files are hard links of one another; of `/etc/kamerplanter` and the records, the content of every file. A copy that differs is not used: the move is abandoned, and the services start from the system disk. The disk needs room for the data plus 10 % and 32 MiB; with less, the move is abandoned and the services start from the system disk. After a power cut during the copy, the appliance still runs from the system disk and copies again.

The services then have to pass the same health check as after an update. The copy on the system disk is kept until they have, and for `UPDATE_BACKUP_KEEP_DAYS` days after (at least 3); then it's deleted. If they fail the check, the appliance returns to the copy on the system disk and stops using the disk. It does the same when an update on the same boot fails and the appliance returns on its own to a release that doesn't know data disks; see [Updates and rollback](updates.md#returning-to-the-previous-release-yourself).

The record of the move has these states, shown by `/usr/libexec/kamerplanter/disks status` and `kamerplanter-update status`:

| State | Meaning |
|---|---|
| `copying` | The copy is being made; the system disk is still in use |
| `moved` | The copy is complete; the services run from the disk, and the health check is pending |
| `verified` | The services passed the health check from the disk; the copy on the system disk is deleted after the keeping period |
| `cleaned` | The copy on the system disk is deleted |
| `falling-back` | The services failed the health check; the appliance is returning to the copy on the system disk |
| `failed` | The data is on the system disk again; the disk isn't set up |

After a failed move the same naming is ignored, so the appliance doesn't try again on every boot. To try again, remove the naming, reboot once (or run `systemctl restart kamerplanter-data-disk.service`), then name the disk again.

### Which disks a move empties

Before it copies anything, the move empties the disk's top and writes the file `move-id` there (root, mode 0600). It holds the ID of this appliance, which the appliance keeps in `/var/lib/kamerplanter/disks/appliance-id`, and an ID of its own for this move, which `/usr/libexec/kamerplanter/disks status` shows. The file is neither bound nor copied anywhere, and releases that came before it ignore it. A disk that carries `kp-data` already is adopted rather than formatted, and emptied for a move only when one of these holds:

| The disk holds | Then |
|---|---|
| nothing but `lost+found` | It's used |
| the `move-id` of this appliance's last move, which is `copying` or `failed` (also after a return from a failed health check) | It's emptied and used: the copy on it never went into use |
| the `move-id` of an earlier move of this appliance that completed, or that a later move replaced | Refused: it's a former data disk and may hold a complete copy of your data |
| the `move-id` of another appliance, or one that can't be read | Refused |
| anything else | Refused; the message names what it found |

A refused disk is emptied anyway when you force it: `disks name data PATH force` (or `DATA_DISK_FORCE=1`, or the credential `kamerplanter.data-disk-force`), once per device, as for a format. Do this only when what the disk holds may be lost. A move that a release before this one began on a disk without `move-id` still finishes as before. The list of disks a move goes to, `/var/lib/kamerplanter/disks/move-targets`, holds a disk only until its move is `verified` or `failed`; the first start after the update removes the older entries and records that in `log.jsonl` (`move-targets-pruned`).

## Switching the data disk to another disk { #switching-the-data-disk }

To put the data onto a larger or newer disk, switch the data disk while the appliance runs. Attach the new disk, then run, as root:

```bash
/usr/libexec/kamerplanter/disks move data /dev/disk/by-id/…
```

The command checks everything first and changes nothing when it refuses. It shows what goes where, the size of the data and of the pre-update backups that go along, and the room on the new disk, and asks before it starts when it runs on a terminal. Then it stops the services, copies the data onto the new disk, compares the copy as a [move](#moving-an-appliance-onto-a-data-disk) does, and starts the services from the new disk. It exits with 0 once the services run from the new disk; the health check follows. Nothing of this happens on an appliance on which you never run the command.

- **Room:** the new disk needs room for the data and the pre-update backups on the data disk, plus 10 % and 32 MiB. For a blank disk the command estimates the room a file system leaves; the copy checks it again and is abandoned when it doesn't fit.
- **Encryption:** the new disk is encrypted with LUKS2 when you give a key: `--key-file FILE`, a file owned by root with mode 0600 and at least 32 bytes, as for [encryption](#encryption). The key is stored with the other keys; delete your file afterwards. From an encrypted data disk onto an unencrypted one only with `--unencrypted`, which says that you want that; while a key for the data disk is still supplied (a key file or a credential), an unencrypted new disk is refused.
- **Which disk:** a blank disk, one that holds nothing but `lost+found`, or the disk of an earlier switch or move of this appliance that never completed. Any other disk that holds something, a former data disk among them, is refused; `--force` empties it anyway, once per device. The command refuses the disk in use, the backup disk, a disk of the running system, a mounted disk, and a network disk.
- **The pre-update backups** on the data disk go along when they match their checksums; the copies are checked again, and their records then name the new disk, so a return to an earlier release still finds them. A backup that doesn't match is named before the switch starts and stays on the old disk, where it can no longer be restored.

The old disk stays as it is until the services have passed the same health check as after an update from the new disk. Then it's labelled `kp-data-former`, and its key, when it was encrypted, is deleted from the system disk: keep a copy if you need the old disk's content later. A disk labelled `kp-data-former` is never taken for the data disk; wipe it, or keep it as a copy of the data at the time of the switch. If the services fail the check, or the copy fails, the appliance returns to the old disk, and the new disk is labelled `kp-data-next`; you can switch onto it again without `--force`. While the switch isn't settled, both disks carry `kp-data`; the appliance doesn't count the other disk of the switch as a second data disk, but still refuses any third one. A new disk that stops answering before the check is no failed start: the services stay stopped until it is back, as with a [missing data disk](#when-the-data-disk-is-missing).

The command refuses while an update isn't decided, an update action runs, the [move onto a data disk](#moving-an-appliance-onto-a-data-disk) isn't `verified`, or another switch isn't settled, and while the data disk is missing. While a switch isn't settled, no update is applied and `kamerplanter-update rollback` is refused (see [Updates and rollback](updates.md#returning-to-the-previous-release-yourself)).

**Back onto the system disk.** `disks move data system` switches the data back onto the system disk, for example to [retire the data disk](#retiring-a-disk). It needs no new disk: the room is that of `/var` on the system disk, `--key-file` doesn't apply, and from an encrypted data disk it needs `--unencrypted`, since the data then lies unencrypted on the system disk. The paths of the data on the system disk are emptied first, what an earlier move left there included, and then filled from the data disk; the pre-update backups go to `/var/lib/kamerplanter/update/backup/`, and `/etc/kamerplanter` is also written into every other installed deployment, so that a return to an earlier release runs on the same secrets. A disk naming in the user file, which on the system disk would name a disk again, is commented out. Once the services run from the system disk, no data disk is set up: `data.env` and the disk's naming are gone, and the record of the earlier move is kept as `/var/lib/kamerplanter/disks/move-before-switch-<move ID>.env`. If the copy or the health check fails, the appliance returns to the old disk and deletes the copy on the system disk again. An earlier release that knows data disks but not this switch finds no data disk set up after it, and runs on the data on the system disk.

The record of the switch, `/var/lib/kamerplanter/disks/switch.env`, has these states:

| State | Meaning |
|---|---|
| `requested` | The checks passed; the copy runs when the disk service starts next |
| `copying` | The copy is being made; the old disk is still in use |
| `moved` | The new disk is the data disk; the health check from it is pending, the old disk is kept as it is |
| `verified` | The services passed the health check from the new disk; the old disk is a former data disk |
| `falling-back` | The services failed the health check; the appliance is returning to the old disk |
| `failed` | The data is on the old disk; the new disk is labelled `kp-data-next` |

After a power cut the appliance continues from the state recorded: before `moved` from the old disk, copying again; from `moved` on from the new disk. The former disks are listed in `/var/lib/kamerplanter/disks/former-disks`.

## A new system with an existing data disk

When you reinstall the system disk or replace the machine, attach the data disk and name it as a **credential** for the first boot. Your file `kamerplanter.env` lies on the data disk, so it can't name the disk to a fresh system. The fresh appliance then uses the configuration, secrets, and data from the disk and generates only secrets the disk doesn't hold yet; logins and encrypted fields keep working.

Name the disk before the first boot. Otherwise the first boot generates new secrets on the system disk, and the data disk is then refused because it holds data of its own. An unnamed disk is never used just because it carries the label `kp-data`.

## When the data disk is missing

When a data disk is set up but absent, the services stay stopped. The appliance generates no secrets and writes nothing to the system disk in its place. The same applies when the disk can't be unlocked, carries the label under another UUID, or shares its label with a second device.

The reason is on the console, above the login prompt, and in the journal:

```bash
systemctl status kamerplanter-data-disk.service
```

```text
data disk kp-data is missing
attach it (file system UUID 0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10), then run: systemctl restart kamerplanter.target
```

`kamerplanter-update status` reports the data disk as not in place. Plug the disk back in, then run `systemctl restart kamerplanter.target`, or reboot.

If the disk can't come back (it failed, or it's gone), the appliance stays stopped until you recover it: with a [recovery passphrase](#recovering-after-a-lost-data-disk) set, `disks recover … --onto` brings it back without that disk, onto the system disk or onto a new blank disk. See [When the data disk of this appliance is lost](#when-the-data-disk-of-this-appliance-is-lost).

A missing backup disk stops nothing: the pre-update backup goes to the next location.

## Recovering after a lost data disk

A data disk can fail or get lost. What it holds goes with it: your file `kamerplanter.env`, the generated secrets in `secrets.env`, and the records in `/var/lib/kamerplanter/pinned/`. The backup disk holds only the database copies taken before updates, and a database restored without its secrets is of little use: its encrypted fields stay unreadable. Without more, an appliance whose data disk is lost can't be brought back as it was.

A **recovery passphrase** changes that. It's the one secret that the appliance never keeps, and that a recovery needs. Once it's set, the appliance keeps [copies of the configuration, the secrets, and the pins](#recovery-copies-on-the-backup-disk) on the backup disk, locked so that the passphrase alone opens them. Without a backup disk, or in addition to it, you can [export](#exporting-a-recovery-file) a file to keep off the appliance. [`disks recover`](#recovering-an-appliance) restores an appliance from them. Until a passphrase is set, `disks status` and `kamerplanter-update status` show:

```text
recovery: no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)
```

and the console shows `recovery: no passphrase set (see: disks recovery set)` above the login prompt.

Nothing else depends on it: without a passphrase the appliance runs, checks, and updates exactly as before.

### Setting the recovery passphrase

As root, on the console or over SSH:

```bash
/usr/libexec/kamerplanter/disks recovery set
```

The command asks for the passphrase twice, without showing it. It needs at least 12 and at most 1024 characters and no control characters; use a long phrase of several words. Without a terminal, for example from a script, the command reads the passphrase as the first line of its standard input instead. Never put it on a command line or into an environment variable, where other programs and the shell history can read it; the command takes it from neither.

The appliance then creates a new key pair and locks the private key with your passphrase, in the standard format of the tool [age](https://age-encryption.org), so that `age -d` on any machine opens it with the passphrase alone. Before it keeps anything, it checks that the passphrase opens the key again and that the key matches. It keeps the public key and the locked private key in `/var/lib/kamerplanter/disks/recovery.env` on the system disk, readable by root only, and never the passphrase or the unlocked key. Locking and checking take a few seconds and about 256 MiB of memory.

With a backup disk set up, the command then writes the first [recovery copy](#recovery-copies-on-the-backup-disk), `current.kpr`. Without one, or with an unencrypted backup disk beside an encrypted data disk, it says that no copy goes onto a backup disk and recommends an [export](#exporting-a-recovery-file) kept off the appliance instead.

### Changing the passphrase

Run `disks recovery set` again. It first asks for the current passphrase:

- **You have it:** enter it, then the new one (twice on a terminal). The key pair stays the same; only its lock changes. The appliance rewrites the header of each of its recovery copies with the key locked by the new passphrase, leaves their content as it was, checks each one, and only then records the new passphrase. Afterwards every copy on the backup disk opens with the new passphrase and no longer with the old one.
- **You don't have it:** press Enter on the empty line. The command explains what follows and asks `Replace the recovery key? [y/N]`; answer `y`, then enter the new passphrase. The appliance creates a new key pair, deletes its recovery copies under the old key (copies another installation left on the disk stay), and writes a new `current.kpr`. The pre-update backups taken before lose their copy. A passphrase that doesn't open the key counts as not having it.

Without a terminal, give the lines on standard input in that order: the current passphrase (or an empty line), then `y` if you don't have it, then the new passphrase. Each change counts up the key generation in `disks status`, which from then on also says `exports made before … open with the earlier passphrase, set on …`: an [export](#exporting-a-recovery-file) keeps the lock it was written with. If the command can't rewrite or delete a copy, it names it and exits with status 1; the passphrase is changed all the same, and `disks status` marks that copy `opens with an earlier passphrase only`. If it stops before it recorded the new passphrase, the copies it rewrote already open only with the new one: run it again with the earlier passphrase as the current one.

### Recovery copies on the backup disk

While a recovery passphrase is set and a backup disk is set up, the backup disk holds, in `recovery/` at its top, beside `update-backup/`:

- `current.kpr`, the configuration in `/etc/kamerplanter/` (your file `kamerplanter.env` and `secrets.env`) and the records in `/var/lib/kamerplanter/pinned/` as they are now;
- one `<backup>.kpr` beside each pre-update backup on the disk, with the same as it was when the backup was taken, and the backup's record and checksums, which are otherwise kept only on the system disk. It's deleted with the backup.

Each copy is locked to the public key of the recovery passphrase and carries the private key locked with the passphrase, so that the passphrase alone opens it, also on another machine. It's a short text header (which appliance wrote it, when, beside which backup) followed by a file in the format of [age](https://age-encryption.org): the header's `WRAPPED` line holds the locked private key, which `age -d` opens with the passphrase, and that key opens the rest, a tar archive. The appliance never writes the contents of a copy to a file unlocked, and never shows or writes out the public key.

`current.kpr` is written by `disks recovery set`, each time the backup disk is started, and after each check of the configuration, also after `systemctl restart kamerplanter.target`, and each time only when the configuration or the pins changed, the backup disk is another one, or the passphrase changed. A copy is replaced in one step, never left half written. With an encrypted data disk, an unencrypted backup disk gets no copy, as it gets no backup. A copy that can't be written never stops a start or an update: `disks status` and `kamerplanter-update status` show when and why the last one failed, and which pre-update backup on the backup disk has no copy beside it.

While a passphrase is set, the newest pre-update backup on the backup disk is kept past the usual period until a newer one is taken there, so that a recovery has a database (see [Updates and rollback](updates.md#where-the-backup-goes)). Copies that another installation left on the disk are shown as such and never changed or deleted, nor is a backup beside one of them.

### Exporting a recovery file

An **export** is a recovery file to keep off the appliance: the configuration, the secrets, the pins, and the database of a pre-update backup, in one file locked like a recovery copy. Keep one when no backup disk holds recovery copies (`disks status` then recommends it), and as a second copy beside them otherwise. As root, send it straight to another machine; the command never writes it to a file on the appliance:

```bash
ssh root@APPLIANCE /usr/libexec/kamerplanter/disks recovery export > kamerplanter-2026-12-07.kpr
```

- **It needs a passphrase set, but doesn't ask for it.** The export is locked to the public key of the recovery passphrase, with the private key locked by the passphrase in its header, so that the passphrase alone opens it, also on another machine.
- **It holds only the database of the newest pre-update backup**, wherever it lies (backup disk, data disk, or system disk), of those whose checksums still match; a backup that doesn't is skipped and named. It isn't the database as it is now: what changed since that backup isn't in the export. Without any pre-update backup the command is refused, since secrets restored without their database lock a fresh one out; the next update takes a backup.
- **Its size** is about that of the backup, since nothing is compressed. The command says how many bytes it reads before it starts.
- **It writes only to standard output, never to a terminal.** Nothing of the configuration, the secrets, or the database lands in a file on the appliance, not even for a moment; only a small list of what the file holds, without secrets, lies in a temporary directory while it's written. On a terminal the command refuses and writes nothing.
- **The services keep running.** A pre-update backup doesn't change once it's taken. While the export runs, no update, cleanup, or switch of the data disk starts, and the export refuses to start while one runs.

If it fails part way, the command says so and exits with status 1: delete what it wrote. Afterwards `disks status` shows `exported:` with the time and the backup, and `kamerplanter-update status` the same (`exported` in `--json`). After a [change of the passphrase](#changing-the-passphrase) that line adds `opens with an earlier passphrase only`: an export keeps the lock it was written with.

**Where to keep it:** off the appliance and apart from the passphrase, for example on an encrypted drive or in storage you trust. Whoever has both has your secrets and your database. Keep the passphrase it was written with as long as you keep the export, or export again after a change.

### Checking a copy or an export

`disks recovery verify` checks that a recovery copy or an export opens with your passphrase and is whole, and changes nothing. Copy the file onto an appliance of this release or a later one; it needs no root:

```bash
/usr/libexec/kamerplanter/disks recovery verify kamerplanter-2026-12-07.kpr
```

It asks for the passphrase once, without showing it; without a terminal it reads it as the first line of standard input. It opens the key in the file's header with it, decrypts the rest into a pipe, and checks, as it streams past, that the file is whole and that what it holds matches the checksums recorded when it was written. Nothing is written to a file. It then says what kind of file it is, when and by which appliance it was written, the key generation, the release of its data and, for an export, the backup it holds. A wrong passphrase, a file changed or cut short anywhere, or content that doesn't match exits with status 1 and says why.

On the appliance's console, `disks recovery verify - < FILE` reads the file from standard input and asks for the passphrase on the terminal; without a terminal it is refused, so over SSH name the file instead. The check covers the content, type, mode, owner, and name of everything; the extended attributes and hard links of a backup are checked when it's restored.

### Recovering an appliance { #recovering-an-appliance }

`disks recover` puts a recovery copy or an export back onto an appliance, in place: the configuration, the secrets, the pins, and the database of the pre-update backup in it. Use it on a new appliance after the data disk was lost, or on the same one after its data went wrong. As root, on the console or over SSH:

```bash
# from the backup disk: the newest copy beside a pre-update backup, or the one you name
/usr/libexec/kamerplanter/disks recover --from-backup [--backup sha256:…]
# from an export copied onto the appliance
/usr/libexec/kamerplanter/disks recover --from-export kamerplanter-2026-12-07.kpr
```

**Before you start, on new hardware:** install the appliance as usual and let it boot once. If you use a data disk, name a new, blank one as in [Setting up a disk](#setting-up-a-disk); the recovery goes onto it, and onto the system disk when no data disk is set up. For `--from-backup`, name the old backup disk as well (`kamerplanter.backup-disk`, or `disks name backup …`), and give its key if it's [encrypted](#encryption). The new appliance doesn't need a passphrase of its own: the file opens with the one it was written under.

**What it checks before it changes anything:** it asks for the passphrase once, without showing it; without a terminal it reads it as the first line of standard input. It refuses, and changes nothing, while an update, a move or switch of the data disk, or another recovery isn't settled; when the passphrase doesn't open the file, the file is changed or cut short, or the configuration or the backup in it doesn't match its recorded checksum; when the file holds no database (a `current.kpr` alone); when its data is of a newer release than the one running, or of an unknown release without `--force`; and when the target lacks room for the database with 10 % and 512 MiB to spare. It unpacks only onto the target's own file system, in a directory only root can read, and deletes that again when it refuses or you cancel. From the backup disk it restores the configuration of `current.kpr` when that's newer than the copy beside the backup and checks, and otherwise the one beside the backup.

**An appliance that already holds data:** if this appliance's database holds an account other than the built-in system account, or a plant, the command refuses and names what it found; a database it can't ask counts as holding data. `--force` overwrites it, and then keeps what it replaced until the [keeping period](updates.md) `UPDATE_BACKUP_KEEP_DAYS` has passed.

**What is lost:** the command then says what it restores and asks `Continue? [y/N]`; without a terminal, give `yes` as the line after the passphrase. Read the line `lost`: the database is that of the pre-update backup, so **everything written after that backup was taken is not restored**, such as plants, readings, and accounts added since. The configuration and secrets are those of the copy, which is usually more recent. The recovery passphrase itself isn't restored (it lives on the system disk): [set it again](#setting-the-recovery-passphrase) afterwards. In your restored `kamerplanter.env`, lines that named disks of the old appliance are commented out.

**Placing it:** the services stop, the appliance moves what it restores into place, keeping what it replaces on the same disk, and starts the services on it. The same health check as after an update then decides: when it passes, the recovery is **verified** and what it replaced is deleted (or kept after `--force`, see above); when it fails, the appliance **returns to what it ran on before** and records the recovery as **failed**. A reset or power cut at any point continues or returns from where it stopped at the next boot. While a recovery isn't settled, no update is fetched or activated, a return to an earlier release is refused, also with `--force`, and the backups aren't cleaned up.

**Checking it:** `disks status` shows a line such as

```text
  recovered onto the data disk kp-data on 2026-12-07T10:02:11Z, from the pre-update backup of 5a5a5a5a5a5a taken 2026-12-01T03:00:12Z; healthy since 2026-12-07T10:06:40Z
```

and `kamerplanter-update status` the same (`dataRecovery` in `--json`). Then log in with an account you had, and open a record with an encrypted field: it reads only when the secrets match the database. If the recovery failed, the status says why; the appliance runs as before, and you can try again.

### When the data disk of this appliance is lost { #when-the-data-disk-of-this-appliance-is-lost }

When the appliance itself is fine but its data disk is [missing](#when-the-data-disk-is-missing) and won't come back, recover on the same appliance, without that disk. With the services stopped there's no database to ask, so the command needs to be told explicitly, with `--onto`:

```bash
# onto the system disk; no data disk is set up afterwards
/usr/libexec/kamerplanter/disks recover --from-export kamerplanter-2026-12-07.kpr --onto system
# onto the system disk first, then moved onto a new, blank disk
/usr/libexec/kamerplanter/disks recover --from-backup --onto /dev/disk/by-id/usb-NEW_DISK
```

Without `--onto` the command refuses before it asks for the passphrase, and says so. With it:

- **The lost disk is never written to.** The recovery goes onto the system disk, so the system disk needs room for the database with 10 % and 512 MiB to spare. While it's placed, the appliance records no data disk at all. When it's verified, the lost disk becomes a **former data disk**: should you attach it again, it's labelled `kp-data-former` and never taken for the data disk, so it doesn't count as a second `kp-data`. Nothing else on it is changed. When the recovery fails instead, the appliance records the lost disk as its data disk again and stays stopped, as before.
- **The database isn't asked** whether it holds accounts or plants: it lies on the lost disk. What lies on the system disk underneath (an old copy from before a [move](#moving-an-appliance-onto-a-data-disk)) is kept until the services passed the health check, and then deleted.
- **`--onto DISK`** names a blank disk by its `/dev/disk/by-id/` or `/dev/disk/by-uuid/` path. It must hold nothing at all (wipe it first with `wipefs -a`, if what it holds may go), have room for the data, and be neither the backup disk nor the lost disk. Once the recovery is verified, the appliance names that disk as data disk and [moves](#moving-an-appliance-onto-a-data-disk) the data onto it, with its own health check, as for any data disk named on an appliance with data on its system disk. To have it encrypted, supply its key as for any data disk ([Encryption](#encryption)) before you start.
- **An encrypted lost disk** needs `--unencrypted` as well: its data lands on the system disk unencrypted, and with `--onto DISK` stays there until the move's keeping period is over. The stored key of the lost disk is deleted once the recovery is verified; keep your own copy if you might want to read the disk again.
- **Nothing else may name a data disk** meanwhile: a credential `kamerplanter.data-disk` would set the lost disk, or the new one, up again in the middle of the recovery, so the command refuses until it's removed. `disks name` and `disks recovery export` are refused while a recovery isn't settled.

`disks status` shows the lost disk (`past the lost data disk …`) and, with `--onto DISK`, when that disk is named and the move's progress; `kamerplanter-update status --json` shows `lostDisk` and `onto` in `dataRecovery`.

### What to keep, and what is lost without it

Keep these off the appliance, for example in a password manager:

- **The recovery passphrase.** The appliance doesn't store it, and nobody can reset it. If you forget it, nothing locked with it can be opened again, and the appliance is in the same position as without a passphrase.
- **The key of an encrypted backup disk**, if you [encrypted](#encryption) one. The appliance keeps that key on the system disk; on new hardware the backup disk only opens with your own copy of it.
- **An [export](#exporting-a-recovery-file)**, apart from the passphrase, and especially when no backup disk holds recovery copies. Export again after each update, so that it holds a recent database.

Without a recovery passphrase, or without a backup disk that holds the [recovery copies](#recovery-copies-on-the-backup-disk) or an export kept off the appliance, a lost data disk takes the configuration, the secrets, and the pins with it. You keep only the database copies taken before updates, and their encrypted fields can't be read without the secrets.

## An older release on a newer data disk

The data disk carries a release marker: the highest release whose services passed the health check on it. A newer Kamerplanter may have migrated the data in a way an older one can't read. So an older release, and any development build, keeps the services stopped on a disk marked by a newer release. A marker that can't be read refuses every release. A rollback by the appliance isn't affected, since it restores the marker together with the data. A rollback to a release that doesn't know data disks at all is refused while a data disk is set up; see [Updates and rollback](updates.md#returning-to-the-previous-release-yourself).

The message names both releases, on the console, in `systemctl status kamerplanter-update-guard.service` and in the recent events of `kamerplanter-update status`. Return to the newer release, or restore a backup from before it. To run the older release on the disk all the same, at the risk of data the newer one has migrated, run as root:

```bash
kamerplanter-update allow-downgrade <disk release> <running release>
```

for example `kamerplanter-update allow-downgrade 0.3.0 0.2.0`. A development build shows a running release such as `dev`; copy both values from the message. On a terminal the command asks for confirmation. It holds only for that pair of releases, is recorded in the update record, and starts the services.

## Encryption

A data disk or backup disk can be encrypted with LUKS2 when it's formatted. Supply a key for a blank disk, or one formatted with `…_FORCE=1`. A disk set up unencrypted is never encrypted afterwards.

The key comes from you or your provisioner; the appliance never generates one, and there is no setting for it in `kamerplanter.env`, which lies on the data disk. Supply it as:

- the system credential `kamerplanter.data-disk-key` or `kamerplanter.backup-disk-key`, or
- the file of that name in `/var/lib/kamerplanter/disks/keys/`, owned by root with mode 0600.

Never pass a key on the kernel command line (`systemd.set_credential=kamerplanter.data-disk-key:…`): every user on the appliance can read the command line, and the journal records it at every boot. The appliance refuses such a key, doesn't store it, and keeps the services stopped until it's gone from the command line. Treat a key that was passed that way as known to others.

A key holds 32 to 8192 bytes and is taken byte for byte, a trailing line break included.

Once the disk is set up, the appliance keeps the key on the system disk in `/var/lib/kamerplanter/disks/keys/` (root, 0600, directory 0700) and opens the disk with it on every boot. It deletes the copies of that key it was given: the key file, the plain credential in `/etc/credstore/` or `/run/credstore/`, and the encrypted credential in `/etc/credstore.encrypted/` or `/run/credstore.encrypted/`, which it decrypts to compare. A copy that holds another key, or can't be decrypted, stays where it is, and the journal says so; delete it yourself. It can't delete a credential from the firmware, such as an SMBIOS string; see [Residual risks](#residual-risks). The key never appears in a message, the journal, or the update record. When the disk is no longer set up, the stored key is deleted.

The appliance encrypts with `aes-xts-plain64` and a 512-bit key and records both. Each time it opens the disk it checks that the container still encrypts that way; a container that doesn't, such as one prepared with `cipher_null`, which stores the data unencrypted, keeps the services stopped as a foreign disk would.

Keep a copy of the key off the appliance: a new system needs it to open the disk.

The services stay stopped when:

- a key is supplied for a disk set up unencrypted; remove the key
- an encrypted disk has no key, or no key that opens it
- two different keys are supplied for a disk that is to be formatted
- a backup disk is named without a key while the data disk is encrypted

Unlocking takes time: about 3 seconds on 2 virtual CPUs, longer on small hardware.

!!! warning "What encryption protects against"
    A key kept on the system disk protects against the loss of the data disk alone, not against the loss of the whole machine. With an encrypted data disk, a backup disk is used only when it's encrypted as well; an unencrypted one is skipped, and the backup goes to the next location.

## Where the pre-update backup goes

The backup goes to the backup disk, else to the data disk, else to the system disk. When a location is missing, too small, or not usable, the next one takes the backup, and the update record says which one and why. While a recovery passphrase is set, a backup on the backup disk gets a [recovery copy](#recovery-copies-on-the-backup-disk) beside it, and the newest one there is kept until a newer one is taken. See [Updates and rollback](updates.md#where-the-backup-goes).

## Provisioning

The disks are never named through cloud-init provisioning data; for settings and secrets from cloud-init, see [Provisioning](../references/provisioning.md).

A provisioner, such as a Terraform module, passes these as systemd credentials, for example as SMBIOS type 11 strings of a VM. Name the disks by a `/dev/disk/by-id/` or `/dev/disk/by-uuid/` path that's stable inside the guest:

| Credential | Value |
|---|---|
| `kamerplanter.data-disk` | Path of the data disk |
| `kamerplanter.data-disk-force` | `1` to format a data disk that carries other signatures, once |
| `kamerplanter.data-disk-key` | Key of the data disk, 32 to 8192 bytes; makes a blank disk encrypted |
| `kamerplanter.backup-disk` | Path of the backup disk |
| `kamerplanter.backup-disk-force` | `1` to format a backup disk that carries other signatures, once |
| `kamerplanter.backup-disk-key` | Key of the backup disk |

For QEMU, a data disk with the serial `kpdata` appears as `/dev/disk/by-id/virtio-kpdata`:

```bash
-drive if=none,id=data,file=data.qcow2,format=qcow2 \
-device virtio-blk-pci,drive=data,serial=kpdata \
-smbios type=11,value=io.systemd.credential:kamerplanter.data-disk=/dev/disk/by-id/virtio-kpdata
```

A binary key goes in base64 as `io.systemd.credential.binary:kamerplanter.data-disk-key=…`. Pass a key only this way, as an encrypted credential, or as a file; never on the kernel command line.

## Retiring a disk

Deleted files may remain readable on the medium, also the copy on the system disk after a move. Wipe or destroy a disk before it leaves your hands.

- **Backup disk:** run, as root:

    ```bash
    /usr/libexec/kamerplanter/disks retire backup
    ```

    This unmounts the backup disk (and closes it, when it's encrypted) while the services keep running, then deletes its naming in `/var/lib/kamerplanter/disks/naming.env`, its record `/var/lib/kamerplanter/disks/backup.env`, its stored key, and the update tool's records of the pre-update backups on it. With each of those records it also deletes a directory of the same name in `/var/lib/kamerplanter/update/backup/` on the system disk, an older copy that no record names any more: a return to that version, also by an older release, would otherwise restore that copy in place of the backup on the disk. The next pre-update backup goes to the next location that may take it (`kamerplanter-update status` shows which). The disk itself is left as it is, its [recovery copies](#recovery-copies-on-the-backup-disk) included, which open with your recovery passphrase; unplug it, or wipe it before it leaves your hands. Backups on that disk can no longer be restored, and `kamerplanter-update rollback` to a version whose backup was on it is refused afterwards.

    The command changes nothing and says why when:

    - the setting `BACKUP_DISK` in your file, or a credential `kamerplanter.backup-disk` still names the disk: in a credential store, from the firmware or the hypervisor, or set by `LoadCredential=` or `SetCredential=` (also their `…Encrypted=` forms) in a drop-in or unit file of `kamerplanter-backup-disk.service` or `kamerplanter-data-disk.service`. Remove that naming first (delete the drop-in; a `daemon-reload` isn't needed for the command to see it), else the next start would set the disk up again;
    - an update isn't decided yet (`kamerplanter-update status`), since its return would restore the backup taken before it, or another update action, the backup before an update, or its health check is running: try again once it's done;
    - the copy on the system disk of a backup on the disk isn't a directory of its own (a symbolic link, a file, or on another file system): the command never deletes through it, so remove it by hand;
    - the disk can't be unmounted because something uses it.

    If the disk is unmounted but its encrypted container can't be closed, the command says so and stops; until you run it again or reboot, the update tool treats the backup disk as missing. If it stops later, after it deleted the naming, it says so as well; run it again to complete it.

    **Key copies it leaves.** Copies of a key for the backup disk that the command can't or mustn't delete stay where they are, and it names each by its path (never its content): a key file `/var/lib/kamerplanter/disks/keys/kamerplanter.backup-disk-key` or a credential `kamerplanter.backup-disk-key` in `/etc/credstore*/`, `/run/credstore*/` or `/usr/local/lib/credstore*/` that differs from the stored key (it may be the key you staged for the next disk), and a credential in `/run/credentials/@system/`, which comes from the firmware or the hypervisor and goes only once the VM no longer passes it. A blank backup disk you name next is encrypted with such a key. Delete each one that isn't meant for the next disk. Copies equal to the stored key were deleted already when the disk was set up.

- **Data disk:** move the data back onto the system disk first, then retire the disk:

    1. Make sure the system disk has room for the data and the pre-update backups on the data disk, plus 10 % and 32 MiB; the command shows both figures and refuses when it doesn't fit.
    2. Remove every naming of the data disk other than the one in `/var/lib/kamerplanter/disks/naming.env`: a credential `kamerplanter.data-disk` or a drop-in that sets one (the command names each and refuses until it's gone).
    3. Run, as root:

        ```bash
        /usr/libexec/kamerplanter/disks move data system
        ```

        From an encrypted data disk add `--unencrypted`: the system disk isn't encrypted by the appliance, and the option says that you want the data there. This is a [switch of the data disk](#switching-the-data-disk) onto the system disk, with its checks, its statement and its states.
    4. Wait until `/usr/libexec/kamerplanter/disks status` says the switch is `verified` (`kamerplanter-update status` shows it as well). The old disk is labelled `kp-data-former` then, and no data disk is set up.
    5. Shut down, remove the disk, and wipe or destroy it before it leaves your hands. Until then it's never taken for the data disk again.

    Don't delete `/var/lib/kamerplanter/disks/data.env` while your data is on the disk: without it, the appliance no longer uses that disk, and starts on whatever the system disk holds.

## Residual risks

The appliance closes what it can, but some risks stay with the design or with the hardware. Know them before you choose a disk and a key.

**An unencrypted disk can be swapped for a forged one.** An unencrypted data disk or backup disk is recognised only by its label and its file system UUID. Both are plain values anyone can copy onto another stick. Whoever can swap the disk while the appliance is off can make it accept their own: a forged data disk brings their secrets and database, and a forged backup disk receives a full copy of your database with the next update. While checking and mounting such a disk, the kernel also parses a file system someone else prepared, as root. Only encryption ties a disk to you, since a LUKS2 container opens only with your key. **What to do:** [encrypt](#encryption) every disk that can be unplugged or leave the premises, and keep the machine where others can't reach its ports.

**A key from the firmware stays readable.** A key passed as an SMBIOS type 11 credential stays readable for root as long as the appliance runs, in the firmware tables under `/sys/firmware/dmi/` and in the system credentials under `/run/credentials/`. It's also stored in plain text in the hypervisor's VM configuration and in the provisioner's files, such as a Terraform configuration and its state. The appliance can't delete any of these copies. **What to do:** restrict who can read the VM configuration and the provisioner's state, and remove the credential from the VM once the disk is set up; the appliance keeps its own copy on the system disk.

**Deleted keys and copies may stay on flash.** The appliance overwrites the stored key, the provisioned copies of it, and the secrets and records of the system disk's copy of moved data before it deletes them; the rest of that copy, the databases, it only deletes. On an SSD, a USB stick, or a copy-on-write file system the old blocks may remain readable all the same, because the medium writes elsewhere and frees the old blocks only later. **What to do:** follow [Retiring a disk](#retiring-a-disk); wipe or destroy a medium before it leaves your hands, the system disk included.

**An old copy of the encrypted disk is accepted.** LUKS2 as the appliance sets it up encrypts, but doesn't detect when the content is replaced as a whole. Someone with physical access who copied the encrypted disk earlier can write that copy back. It opens with the stored key, under the same UUID, and the appliance uses the older database, secrets, and release marker it holds. **What to do:** keep the machine and its disks physically secure, and check the data after the appliance was out of your hands.

**A disk is recognised by a file on it.** Whether a disk is the target of this appliance's last move that never completed is read from the `move-id` on it. A disk that was such a target and was then used elsewhere without being formatted keeps that file, and is emptied when you name it here again. On an unencrypted disk anyone who knows both IDs can write the file. If `/var/lib/kamerplanter/disks/appliance-id` is lost, every earlier target counts as another appliance's, and only the force empties it. **What to do:** before you name a disk again after a failed move, check what it holds; format a disk before you use it elsewhere.

**Whoever has the system disk can forge a recovery copy.** A recovery copy is encrypted to a public key, and the appliance keeps that key, with the locked private key, on the system disk; age doesn't prove who wrote a file. Whoever can read the system disk can write a file that opens with your passphrase and holds their own configuration and secrets. **What to do:** restore only from copies on a backup disk and exports you kept secure, and look at what a copy holds before you use it. `disks recovery verify` shows that a file is whole and opens with your passphrase, not who wrote it.

**An export holds everything.** An export holds the secrets and a whole database, locked only by the passphrase. **What to do:** keep it apart from the passphrase, where only you can reach it, and delete an export you no longer need.

**The backup disk and the passphrase together open the secrets.** Anyone who has the backup disk and learns or guesses your passphrase can read the configuration and the secrets in its copies. The lock is slow to try passphrases against, but a short or common passphrase can still be guessed. **What to do:** use a long passphrase of several words that you use nowhere else, and [encrypt](#encryption) a backup disk that can leave the premises.

**A forgotten passphrase can't be recovered.** Nothing on the appliance or the backup disk opens a copy without it. **What to do:** keep it off the appliance, for example in a password manager. If it's lost, [change it without the current one](#changing-the-passphrase): the old copies are deleted and new ones written under a new key.

**The key lies on the system disk.** The appliance keeps the key of an encrypted disk in plain text on the system disk and doesn't seal it in the TPM, so whoever has the whole machine, or the system disk and the data disk, can open the data disk. See [What encryption protects against](#encryption). **What to do:** treat the system disk as holding the key; keep your own copy of the key off the appliance, and protect the machine as a whole.
