# Requirements — Recovering the appliance when the data disk can no longer be read

<!--
Produced via the `requirements-elicit` skill, following
spec/project/requirements-elicitation/.
Do not record a requirement before declaring the bounded context below.
`c_d` is an uncertainty proxy (self-consistency-derived), not a calibrated
probability. A requirement is `confirmed` only after an explicit teach-back.
-->

Source: nolte/kamerplanter-appliance#232 (split out of the interview for #22/#21, `project/requirements/data-disk-switch.md`). Interview held 2026-12-06 in German with the maintainer (12 questions and a full teach-back, confirmed: "ok"); answers below are translated. Builds on `project/requirements/data-disk.md` (#15), the backup disk and the pre-update backups as they ship at `develop` e6da0c6 (`docs/{en,de}/getting-started/data-disk.md`, `updates.md`; `image/rootfs/usr/libexec/kamerplanter/disks`, `image/rootfs/usr/bin/kamerplanter-update`).

## Bounded context

- **What:** when the data disk can no longer be read, or the whole appliance is lost, the operator can bring the appliance back with its configuration, its secrets and its pins, and with the database of the newest pre-update backup. Today that is impossible: a pre-update backup holds only the database, while `/etc/kamerplanter/secrets.env` (FERNET_KEY, ERASURE_TOMBSTONE_SALT and the other values that must not change), `kamerplanter.env` and the pins in `/var/lib/kamerplanter/pinned/` lie only on the data disk; a database restored without its FERNET_KEY has unreadable encrypted fields.
- **For whom:** self-hosters operating the appliance as root on its console or over SSH; on new hardware, the same operator installing the image afresh.
- **Out of scope:**
  - Regular backups of the database between updates (its own issue): the recovered database is that of the newest pre-update backup.
  - Switching and moving a readable data disk (#22, done).
  - Recovery of a system disk alone while the data disk is readable (the data disk is set up again on a fresh system disk as today).

## Understanding KPI

- Thresholds: `τ_low = 0.4`, `τ_high = 0.8`, self-consistency `k = 2`, question budget = `14`
- `U_gate = min_d c_d` over required dimensions = **0.8**
- Termination: `saturation` (12 of 14 questions; the final turn was a full teach-back the maintainer confirmed, the two additions marked as assumptions in it included)

### Gap matrix

| Dimension | Applicable | `c_d` | Uncertainty source | Evidence event |
|---|---|---|---|---|
| `functional` | yes | 0.85 | specification | Q2, Q3, Q7, Q8; teach-back confirmed |
| `non_functional` | yes | 0.8 | interpretation | Q5 (nothing changes without a passphrase), teach-back |
| `constraints` | yes | 0.85 | specification | Q4 (passphrase), Q12 (public key only), Q10 (release) |
| `domain_objects` | yes | 0.85 | interpretation | recovery copy, export, passphrase, key pair, pre-update backup; teach-back |
| `actors` | yes | 0.9 | specification | root operator; on new hardware the same operator |
| `acceptance_criteria` | yes | 0.8 | interpretation | A2 (VM tests, EN/DE docs) by precedent of #22; teach-back |
| `edge_cases` | yes | 0.8 | specification | Q9 (target with data), Q10 (release), Q11 (passphrase change); k=2 sketches diverged on re-encryption without the old passphrase until Q12 |
| `scope_boundaries` | yes | 0.9 | specification | Q1 (three failures), Q6 (database state) |

## Requirements

- **R1** — WHEN the operator sets a recovery passphrase by a command as root, the appliance SHALL derive a key pair from it, keep only the public key, and SHALL never store the passphrase or the private key.
  - _dimension_: `constraints` · _status_: `confirmed` · _source_: Q4 "Recovery passphrase", Q12 "Only a public key"
- **R2** — WHILE no recovery passphrase is set (every existing installation after the update included), the appliance SHALL copy nothing, and `disks status`, `kamerplanter-update status` and the console SHALL say that the secrets cannot be recovered until a passphrase is set; nothing else SHALL change, and no update SHALL fail for it.
  - _dimension_: `non_functional` · _status_: `confirmed` · _source_: Q5 "No copy, but a notice"
- **R3** — WHILE a passphrase is set and a backup disk is set up, the appliance SHALL keep on the backup disk a copy of `/etc/kamerplanter` (`secrets.env`, `kamerplanter.env`) and of the pins, encrypted to the public key; it SHALL write it when the passphrase is set, at each start of the disk units when any of them changed, and beside each pre-update backup (its state at that backup), and SHALL prune a copy with its backup.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q2 "On the backup disk", Q8 "On change and with every backup"
- **R4** — WHILE no backup disk is set up, the appliance SHALL offer an export: a file encrypted to the public key that the operator keeps off the appliance, holding the configuration, the secrets, the pins and the newest pre-update backup of the database.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q3 "Then an export"; the database in it added in the teach-back (⚠ item, confirmed)
- **R5** — A recovery SHALL restore the database of the newest pre-update backup the copy or the export holds; what was written after it is lost, and the docs SHALL say so.
  - _dimension_: `scope_boundaries` · _status_: `confirmed` · _source_: Q6 "The newest pre-update backup is enough"
- **R6** — WHEN the operator runs `disks recover --from-backup` or `disks recover --from-export <file>` as root, the appliance SHALL ask for the passphrase interactively, restore onto a newly named blank data disk or onto the system disk, check the checksums before anything is placed, start the services only after that, and run the health check of an update; WHEN the recovery fails, the target SHALL stay unused and the appliance SHALL run on as before.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q7 "Explicit command"; the failure path added in the teach-back (⚠ item, confirmed)
- **R7** — WITHOUT `--force` the recovery SHALL proceed only onto an appliance without user data of its own (no account or plant created); otherwise it SHALL refuse with the reason, and WITH `--force` SHALL save what it overwrites before it overwrites it.
  - _dimension_: `edge_cases` · _status_: `confirmed` · _source_: Q9 "Only fresh, otherwise --force"
- **R8** — The recovery SHALL accept a backup onto the same or a newer release, which migrates it on start as an update does, and SHALL refuse a release older than the backup's.
  - _dimension_: `edge_cases` · _status_: `confirmed` · _source_: Q10 "Same or newer"
- **R9** — WHEN the passphrase is changed and the old one is given, the appliance SHALL re-encrypt every copy on the backup disk to the new key; WITHOUT the old one it SHALL replace the old copies by a new one from the current data (older backup states lose their copy). An export made before SHALL stay readable with the old passphrase, and the status SHALL say so.
  - _dimension_: `edge_cases` · _status_: `confirmed` · _source_: Q11 "Re-encrypt all copies", Q12 consequence
- **R10** — The user documentation (EN and DE) SHALL say what the operator keeps where (the passphrase; the export when there is no backup disk), what is lost without a passphrase or without a backup disk and export, and how a recovery is started and checked.
  - _dimension_: `acceptance_criteria` · _status_: `confirmed` · _source_: issue text "what the docs tell an operator today"; teach-back item R10

## Surviving assumptions / open risks

- **A1 (assumed)** — The key pair and the encryption use a tool already in the image (e.g. `age` if shipped, otherwise `openssl` with X25519 or a scrypt-derived key); the choice belongs to the plan. Verify what the image ships before planning.
- **A2 (assumed)** — Acceptance as for #22: unit cases for the pure logic, VM boot tests for a recovery from the backup disk onto a fresh appliance and from an export, EN/DE docs; nothing runs locally (CLAUDE.md).
- **A3 (assumed)** — "Without user data of its own" (R7) is decided from the database (no account) rather than from disk state; the plan names the check.
- **Risk** — An operator who forgets the passphrase and loses the data disk has no recovery; this is by design (R1) and the docs must say it plainly.
- **Risk** — An unencrypted backup disk now carries encrypted secrets; whoever has the backup disk and the passphrase has the secrets.
