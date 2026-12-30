---
title: Configuration
audience: [self-hoster]
content_mode: reference
track: user-docs
last_updated: 2026-11-21
---

# Configuration

The Kamerplanter settings come from four layers. A value in a later layer wins over the same key in an earlier one.

| Layer | File | Who writes it |
|---|---|---|
| Defaults | `/usr/share/kamerplanter/kamerplanter.env` | The image; replaced by every update |
| [Provisioning](provisioning.md) | `/var/lib/kamerplanter/provisioning/provisioning.env`, then `/var/lib/kamerplanter/provisioning/settings.env` | cloud-init, from the provisioning data; empty without it |
| Secrets | `/etc/kamerplanter/secrets.env` | The appliance, once per key: generated or provisioned |
| Your own values | `/etc/kamerplanter/kamerplanter.env` | You; kept across updates and rollbacks |

With a [data disk](../getting-started/data-disk.md), `/etc/kamerplanter/` and `/var/lib/kamerplanter/pinned/` lie on that disk; the paths stay the same. The provisioning layer stays on the system disk.

Each line is `KEY=VALUE`, taken literally: quotes are not removed, leading whitespace and lines starting with `#` are skipped. On every boot the appliance merges and checks the layers and writes the result to `/run/kamerplanter/`; the services read only that result. Apply a change with:

```bash
systemctl restart kamerplanter.target
```

## Reaching the appliance by its address

`CORS_ORIGINS` lists the origins the web UI may call the API from, `FRONTEND_URL` is the address of the web UI in links, for example in e-mails. When no layer sets them, the appliance derives them on every boot, and on every `systemctl restart kamerplanter.target`, from its static host name (`/etc/hostname`, as provisioning or you set it) and its addresses at that moment, after the network is up:

| Setting | Derived value |
|---|---|
| `FRONTEND_URL` | `http://<host name>:8080` when the host name has a dot, such as `kamerplanter.example.org`, and does not end in `.localdomain`, `.novalocal` or `.localhost`, which clients do not resolve, nor in `.local` without the appliance announcing it (see below; such a `.local` one counts as no host name); otherwise `http://<first IPv4 address>:8080`; without an IPv4 address `http://<host name>:8080`; without either `http://localhost:8080` |
| `CORS_ORIGINS` | the origin of the `FRONTEND_URL` in effect, also of one you set, `http://<host name>:8080` (for a host name ending in `.local` only when the appliance announces it, for one without a dot or ending in `.localdomain`, `.novalocal` or `.localhost` with a warning, see below), `http://<host name>.local:8080` for a host name without a dot when an mDNS responder on the appliance announces that name (see below), `http://<address>:8080` for every global IPv4 and IPv6 address, and `http://localhost:8080` |

A `CORS_ORIGINS` you set lists each origin in full. `"*"` is not allowed: the backend refuses to start with it, because the API sends credentials. The services then stay stopped, and `journalctl -b -u kamerplanter-config` names the setting. Releases with Kamerplanter 0.5.0 or older accepted `"*"`: replace it, or remove the setting, before you update, or the update is rolled back.

A host name of `localhost` or `localhost.localdomain`, or one that is not a valid DNS name, such as one with white space inside, counts as none; white space around it is ignored. The transient host name that NetworkManager takes from DHCP when no static one is set is never used, so a DHCP server cannot choose the address in the links. Left out are the addresses of the container networks and temporary, deprecated, or tentative IPv6 addresses, and those that failed duplicate address detection. `journalctl -b -u kamerplanter-config` names the derived values, and, when `CORS_ORIGINS` is derived, warns when a `FRONTEND_URL` you set has no origin it can add: one that is not `http[s]://host[:port][/...]` with a valid DNS name, an IPv4 address or a bracketed IPv6 address and a port up to 65535. An IP address is added in the form a browser sends: an IPv6 address shortened as a browser shortens it, such as `[2001:db8::1]`, an IPv4 address as four decimal numbers also when written in hexadecimal, octal or with fewer parts; one a browser refuses, such as `999.1.1.1`, gives no origin. Such a `FRONTEND_URL` is still passed on as you set it, and the services start. A derived value follows the device: a new host name or address applies at the next boot or `systemctl restart kamerplanter.target`. An address that arrives after the network is up, such as an IPv6 address still being checked or a new DHCP lease, is no origin until then; set `CORS_ORIGINS` yourself if the web UI is reached by such an address.

`http://<host name>.local:8080` is derived only when an mDNS responder on the appliance itself, Avahi, announces exactly that name at that moment. The image comes without Avahi, so by default this origin is not derived: any other device on the network could claim the name, and a page it serves must not call the API. With Avahi the check sees only that moment: when the appliance loses the name to another device later, the origin stays until the next boot or `systemctl restart kamerplanter.target`, and mDNS itself does not prove who answers for a name; set `CORS_ORIGINS` yourself on a network you do not trust. The mDNS of systemd-resolved is not recognised, since it does not show which name it announces. When the origin is left out, `journalctl -b -u kamerplanter-config` carries a warning, and the services start as before. An installation whose browsers open the web UI at `http://<host name>.local:8080` and that relied on the derived value must set `CORS_ORIGINS` itself after the update, listing every other origin in use as well, because a value you set replaces the whole derived list:

```ini
CORS_ORIGINS=["http://kamerplanter.local:8080"]
```

A static host name that itself ends in `.local`, such as `kamerplanter.local`, is held to the same check: it becomes `FRONTEND_URL` and an origin only when Avahi on the appliance announces exactly that name. Otherwise it counts as no host name: `FRONTEND_URL` is `http://<first IPv4 address>:8080`, or `http://localhost:8080` without one, the name gives no origin, `journalctl -b -u kamerplanter-config` carries a warning, and the services start. An installation with such a host name and without Avahi whose browsers open the web UI at `http://kamerplanter.local:8080` sets `FRONTEND_URL` and `CORS_ORIGINS` itself after the update:

```ini
FRONTEND_URL=http://kamerplanter.local:8080
CORS_ORIGINS=["http://kamerplanter.local:8080"]
```

The origin `http://<host name>:8080` of a host name without a dot, such as `kamerplanter`, is a known limit. Not the appliance but the network of the browser answers for such a name: the DNS of a router, often fed with the host names of its DHCP clients, LLMNR, or NetBIOS. Another device that gets the name answered for itself can serve a page at an origin the API allows. The origin stays, so that browsers that open the web UI by that name keep working, and `journalctl -b -u kamerplanter-config` warns about it whenever `CORS_ORIGINS` is derived. The same holds for a host name ending in `.localdomain`, `.novalocal` or `.localhost`, such as `kamerplanter.localdomain`: browsers resolve it through their own network, or a `.localhost` one to their own device, never through the appliance, so its origin stays and the journal warns about it in the same way. To leave it out, set `CORS_ORIGINS` yourself, for example to the addresses you use:

```ini
CORS_ORIGINS=["http://192.168.1.20:8080","http://localhost:8080"]
```

Without a network link the configuration check, and with it the services, start only after the wait for the network ends, by default up to about a minute, the limit of `NetworkManager-wait-online.service`. That wait is over before the health check of an update begins, so it takes nothing from `UPDATE_HEALTH_TIMEOUT`.

To fix a value, for example a name behind a reverse proxy, set it in your file; a value that any layer sets, also an empty one, is used as it is and nothing is derived for that key:

```ini
CORS_ORIGINS=["https://kamerplanter.example.org"]
FRONTEND_URL=https://kamerplanter.example.org
```

## Generated secrets

On every boot the appliance generates each required secret that is still missing: `ARANGODB_PASSWORD`, `JWT_SECRET_KEY`, `FERNET_KEY`, `ERASURE_TOMBSTONE_SALT`, and `LOG_PSEUDONYM_SALT`. A secret that a later release newly requires is generated on that release's first boot. The exception are the three values under [Values that must not change](#values-that-must-not-change): once a service has started with one of them, it is not generated again but has to come back from a backup. A new `JWT_SECRET_KEY` only ends all sessions, a new `LOG_PSEUDONYM_SALT` only breaks the correlation with older log lines.

To use your own value instead, put it into `/etc/kamerplanter/kamerplanter.env`, ideally before the first start. To supply it before the first boot, use the provisioning data (`kamerplanter:` → `secrets:`) or the system credential `kamerplanter.secret.<KEY>`; see [Provisioning](provisioning.md#secrets).

## Updates

`UPDATE_WINDOW`, `UPDATE_HEALTH_TIMEOUT`, and `UPDATE_BACKUP_KEEP_DAYS` control when updates are activated and how they are checked; see [Updates and rollback](../getting-started/updates.md#settings). The configuration check rejects a window that is not `HH:MM` and a timeout or keeping period that is not a whole number, a timeout above 9999 minutes, or a keeping period of more than six digits.

## Data disk and backup disk

| Setting | Default | Meaning |
|---|---|---|
| `DATA_DISK` | empty | The data disk, as a `/dev/disk/by-id/` or `/dev/disk/by-uuid/` path; empty: none |
| `DATA_DISK_FORCE` | `0` | `1` formats a named data disk that carries another file system or partition table, once per device |
| `BACKUP_DISK` | empty | The backup disk, named the same way |
| `BACKUP_DISK_FORCE` | `0` | `1` formats a named backup disk that carries another file system or partition table, once per device |

These four settings count in your own file only while no data disk is set up. Once one is, that file lies on the data disk, so the appliance ignores them there and says so in `systemctl status kamerplanter-data-disk`. In the [provisioning layer](provisioning.md#lifecycle-of-the-settings) they're always ignored. Set them on the system disk instead, as root:

```bash
/usr/libexec/kamerplanter/disks name backup /dev/disk/by-id/ata-Example_SSD_ABC123
```

The command writes `/var/lib/kamerplanter/disks/naming.env`; add `force` after the path to format the disk once although it carries other signatures, or give `none` instead of a path to remove the naming.

A provisioner passes the same as the system credentials `kamerplanter.data-disk`, `kamerplanter.data-disk-force`, `kamerplanter.backup-disk`, and `kamerplanter.backup-disk-force`. The key of an encrypted disk is never a setting here, since this file lies on the data disk: it comes as the credential `kamerplanter.data-disk-key` or `kamerplanter.backup-disk-key`, or as the file of that name in `/var/lib/kamerplanter/disks/keys/`. The configuration check rejects a disk named by any other kind of path. See [Data disk and backup disk](../getting-started/data-disk.md).

## Checks before the services start

The services stay stopped, with a message in `systemctl status kamerplanter-config`, when:

- `FERNET_KEY` is not a valid Fernet key (44 characters, URL-safe base64)
- `ERASURE_TOMBSTONE_SALT`, `LOG_PSEUDONYM_SALT`, or a set `TENANT_EXPORT_SIGNING_SECRET` is shorter than 32 characters
- `JWT_SECRET_KEY` or the database password is empty or a known default
- a [provisioned](provisioning.md) `JWT_SECRET_KEY` is shorter than 32 characters or a provisioned database password shorter than 16 characters, before the services first started; set in your file, kept in `secrets.env`, or provisioned to an installation that has already started, such a short value only causes a warning that names the key, so an existing installation keeps starting; replace it with a longer one (for the database password, change it in the database first, then remove its pin as the warning says)
- `ARANGODB_USERNAME` is set to anything other than `root`: the database image creates only its root user, and `ARANGO_ROOT_PASSWORD` is always taken from `ARANGODB_PASSWORD`
- a line in one of the files is not `KEY=VALUE`
- one of the values below changed or went missing after a service started with it

## Values that must not change

| Value | Why |
|---|---|
| `ERASURE_TOMBSTONE_SALT` | Keys the records of deleted accounts; must never change |
| `FERNET_KEY` | Stored credentials are encrypted with it and become unreadable |
| `ARANGODB_PASSWORD` | The database keeps the password it was created with |

Right before a service starts with one of them for the first time, a record derived from it with scrypt is kept under `/var/lib/kamerplanter/pinned/`, in `ARANGODB_PASSWORD.kdf` and so on: the database password before ArangoDB starts, the other two before the API starts. The derivation is salted with a key that is generated once per device and lies beside the records, in `/var/lib/kamerplanter/pinned/.key`; never delete it, and include it when you copy the directory (a `pinned/*` glob skips it), since without it no record can be checked and the services stay stopped. Because the key moves with the records, a [data disk](../getting-started/data-disk.md) adopted on another device keeps working. A value missing from `secrets.env` after that is not generated again; restore it from your backup. To change one deliberately, first do what its reason requires, for the database password: change it in the database, then set `ARANGODB_PASSWORD` in your file, then delete `/var/lib/kamerplanter/pinned/ARANGODB_PASSWORD.kdf` and restart. The message of a changed value names the files to delete. A record that decides the check and is a symbolic link leading nowhere counts as one that does not match: the services stay stopped, and the message names it.

Each record holds the cost it was derived with (scrypt with N = 2^15, r = 8, p = 1: 32 MiB of memory and a few tenths of a second on a small device) and is checked at that cost, so a later release can raise it. The check at each start derives one record per value, about a second in all on a small device. Whoever reads the records without the key learns nothing from them. Whoever can read the whole directory, for example on an unplugged unencrypted data disk, has the key too, and pays that cost for every value tried against a record; long generated values stay out of reach, but a short password you chose yourself can still be found by trying. Use long values, and an [encrypted data disk](../getting-started/data-disk.md#encryption) where the disk can leave the device.

Earlier releases kept other records: an unkeyed digest (SHA-256) in `/var/lib/kamerplanter/pinned/ARANGODB_PASSWORD` and so on, and after them a keyed digest (HMAC-SHA256) in `ARANGODB_PASSWORD.hmac`. On an updated appliance such a record is checked as before, and the scrypt record is written beside it, without stopping the services. The older records are deleted at the first start after the update has passed its health check, so that the release an automatic rollback returns to still finds them; a run that is cut short leaves records that the next start checks and finishes. Where an older record is present, the oldest one decides: a value changed on a release before after a rollback (as its documentation describes) is accepted on the way back, and the newer records are written anew. If the scrypt record cannot be derived during that migration, the start warns and keeps the older record; once the scrypt record decides, a value that cannot be checked keeps the services stopped with a message that says so.

Once the older records are deleted, a release before would no longer stop a missing value from being generated anew, since it checks only the records it knows. So `kamerplanter-update rollback` refuses to return to such a release while a value has no record it reads (an unkeyed one for a release before keyed records, an unkeyed or HMAC one for a release before scrypt records), and `kamerplanter-update status` warns about it in the line `Warning:` (`rollbackRisk` in `--json`). The same holds when the previous release cannot be checked, or the records cannot be, as with a data disk that is not in place. Make sure `secrets.env` holds every value, then return with `kamerplanter-update rollback --force`; once there, that release records its own digests anew when its services start, and the next update checks and migrates them again.

!!! warning "Backups"
    Back up `/etc/kamerplanter/secrets.env` together with your data. Data restored without the matching `FERNET_KEY` and `ERASURE_TOMBSTONE_SALT` loses its encrypted fields and deletion records. With a data disk, both lie on that disk; the disk itself is no backup, and the pre-update backup on a backup disk holds the databases only, not the secrets. The key of an encrypted disk is kept on the system disk; keep a copy of it as well.
