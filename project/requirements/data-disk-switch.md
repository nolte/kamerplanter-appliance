# Requirements — Switching the data disk: to another disk, back to the system disk, and safe reuse of former targets

<!--
Produced via the `requirements-elicit` skill, following
spec/project/requirements-elicitation/.
Do not record a requirement before declaring the bounded context below.
`c_d` is an uncertainty proxy (self-consistency-derived), not a calibrated
probability. A requirement is `confirmed` only after an explicit teach-back.
-->

Source: nolte/kamerplanter-appliance#22 (items B and C) and #21 (finding 2). Interview held 2026-12-06 in German with the maintainer (8 questions and a full teach-back, confirmed: "passt"); answers below are translated. Builds on `project/requirements/data-disk.md` (#15) and the move onto a data disk as it ships at `develop` cd46a80 (`image/rootfs/usr/libexec/kamerplanter/disks`: `move_in`, `move_target`, `cmd_retire`; `docs/{en,de}/getting-started/data-disk.md`).

## Bounded context

- **What:** an appliance whose data lies on a data disk can switch it: move the data onto another data disk (replace a disk that is too small, ageing or failing while still readable), or move it back onto the system disk (give up the separate disk). A disk an earlier move of this appliance went to is recognised by an identity written onto it, not by its file-system UUID alone.
- **For whom:** self-hosters operating the appliance as root on its console or over SSH.
- **Out of scope:**
  - Recovery from a data disk that can no longer be read. A pre-update backup holds only the database; `secrets.env`, `kamerplanter.env` and the pins live only on the data disk, so recovery needs a backup concept for them first. Filed as its own issue.
  - Retiring the backup disk (done in #59).
  - The first move from the system disk onto a data disk, which stays as it is except for R8.

## Understanding KPI

- Thresholds: `τ_low = 0.4`, `τ_high = 0.8`, self-consistency `k = 2`, question budget = `12` (spec defaults; the budget is an engineering value for an issue of this size)
- `U_gate = min_d c_d` over required dimensions = **0.8**
- Termination: `saturation` (8 of 12 questions; the final turn was a full teach-back the maintainer confirmed)

### Gap matrix

| Dimension | Applicable | `c_d` | Uncertainty source | Evidence event |
|---|---|---|---|---|
| `functional` | yes | 0.85 | specification | Q1, Q3, Q4, Q7; teach-back confirmed |
| `non_functional` | yes | 0.8 | interpretation | A2 (downtime as in the first move) confirmed in teach-back |
| `constraints` | yes | 0.8 | interpretation | Q6 (encryption), A1 (older releases) confirmed in teach-back |
| `domain_objects` | yes | 0.85 | interpretation | move record states, appliance ID, move ID, move-targets; teach-back |
| `actors` | yes | 0.9 | specification | root operator, Q3 |
| `acceptance_criteria` | yes | 0.8 | specification | A3 (VM boot tests, EN/DE docs) confirmed in teach-back |
| `edge_cases` | yes | 0.8 | specification | Q5 (reuse), Q8 (refusals); k=2 sketches diverged on reuse of a complete former disk until Q5 |
| `scope_boundaries` | yes | 0.9 | specification | Q1, Q2 (failed disk out of scope) |

## Requirements

- **R1** — WHEN the operator runs `disks move data <disk>` or `disks move data system` as root, the appliance SHALL start a switch of the data disk to that disk or back to the system disk; a changed naming alone SHALL never move data that already lies on a data disk.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q3 "Explicit command"
- **R2** — BEFORE it stops any service, the command SHALL check every precondition and state what it will do, and SHALL refuse with the reason WHEN an update is undecided or any update action (the pre-update backup, the health check included) runs; WHEN the current data disk's move record is not `verified` or `cleaned`; WHEN a naming the command cannot change itself (a credential) names a disk other than the target; or WHEN the target lacks room for the data, the pre-update backups it takes (R6) and the first move's margin (10 % and 32 MiB).
  - _dimension_: `edge_cases` · _status_: `confirmed` · _source_: Q8 (all four answers)
- **R3** — WHILE switching, the appliance SHALL stop the services, copy `/etc/kamerplanter`, the records, the pins and both volumes onto the target, compare the copy as the first move does (content, owners, modes, links, extended attributes and ACLs, hard links), switch to the target, start the services and run the health check of an update.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q4 "Like the first move"; teach-back item 3
- **R4** — UNTIL the services pass the health check from the target, the appliance SHALL leave the old data disk attached and unchanged; WHEN the health check fails, it SHALL return to the old disk.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q4
- **R5** — AFTER the health check passed, the appliance SHALL no longer use the old disk, SHALL record it as a former disk, and SHALL delete nothing on it.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q4
- **R6** — WHEN pre-update backups lie on the old data disk, the switch SHALL copy and check them with the data, so that a manual rollback works as before; WHEN the target is the system disk, they SHALL go to the system disk's backup place.
  - _dimension_: `functional` · _status_: `confirmed` · _source_: Q7 "Move them along"
- **R7** — The target SHALL be set up like any blank disk: encrypted WHEN a key is supplied for it. WHEN the old disk is encrypted and the target is not (the system disk included), the command SHALL require an explicit confirmation.
  - _dimension_: `constraints` · _status_: `confirmed` · _source_: Q6 "New disk decides"
- **R8** — Every move target (first move and switch) SHALL carry an appliance ID and a move ID written by the move. WITHOUT `…_FORCE`, the appliance SHALL empty only a disk carrying this appliance's ID whose move never completed (`copying`, `failed`, returned after a failed health check); a former data disk that held a complete copy SHALL need `…_FORCE`. The entry in `move-targets` SHALL be removed once its move is `verified` or `failed`.
  - _dimension_: `edge_cases` · _status_: `confirmed` · _source_: Q5 "Only unfinished"; #21 finding 2

## Surviving assumptions / open risks

- **A1 (confirmed in teach-back, not measured):** releases that know data disks but not the switch keep working after one, since `data.env` keeps its format and the IDs are additional files on the disk. If implementation shows otherwise, a feature line is added and a manual rollback to such a release is refused, as with `keyed-pins` (#104).
- **A2 (confirmed in teach-back):** the services are stopped for the duration of the copy, as in the first move.
- **A3 (confirmed in teach-back):** acceptance is shown by VM boot tests for a switch to another disk, a switch back to the system disk, the return to the old disk after a failed health check, and the reuse cases of R8, and by the EN/DE documentation (`data-disk.md` "Retiring a disk" and "Moving an appliance onto a data disk"; spec `deployment-targets` D9).
- **Risk:** the move code (`move_in`) is written for the system disk as source; generalising the source is the largest part of the work and may change the first move's code paths, which existing installations run (CLAUDE.md "Existing installations").
