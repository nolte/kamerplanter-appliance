---
title: Datenträger und Sicherungs-Datenträger
audience: [self-hoster]
content_mode: explanation
track: user-docs
last_updated: 2026-12-06
---

# Datenträger und Sicherungs-Datenträger

Standardmäßig hält die Appliance alles auf einer Platte, der Systemplatte. Du kannst ihr zwei weitere geben, beide optional:

- einen **Datenträger** mit dem Label `kp-data`, der deine Konfiguration, die erzeugten Secrets und die Datenbanken aufnimmt
- einen **Sicherungs-Datenträger** mit dem Label `kp-backup`, der die Datenbank-Kopie vor jedem Update aufnimmt

Mit einem Datenträger haben System und Daten getrennte Lebenszyklen: Du kannst die Systemplatte neu installieren oder die ganze Maschine ersetzen und mit dem Datenträger weitermachen. Ohne einen der beiden ändert sich nichts; die Appliance läuft genau wie unter [Updates und Rollback](updates.md) beschrieben.

## Was wo liegt

| Platte | Enthält |
|---|---|
| Systemplatte | Das Betriebssystem; das Update-Protokoll und seinen Zustand in `/var/lib/kamerplanter/update/`; die Datenträger-Aufzeichnungen und die gespeicherten Schlüssel in `/var/lib/kamerplanter/disks/`; sobald du eine [Wiederherstellungs-Passphrase](#recovering-after-a-lost-data-disk) setzt, dort ihre Aufzeichnung `recovery.env`: der öffentliche Schlüssel und der mit der Passphrase verschlossene private Schlüssel, nie die Passphrase selbst |
| Datenträger `kp-data` | `/etc/kamerplanter/` (deine Datei `kamerplanter.env` und `secrets.env`); die Aufzeichnungen in `/var/lib/kamerplanter/pinned/`; die Volumes von ArangoDB und Valkey; die Release-Markierung; nach einem Umzug die Datei `move-id`; Datenbank-Kopien vor Updates, wenn kein Sicherungs-Datenträger sie aufnimmt |
| Sicherungs-Datenträger `kp-backup` | Datenbank-Kopien vor Updates in `update-backup/`; sobald du eine [Wiederherstellungs-Passphrase](#recovering-after-a-lost-data-disk) setzt, daneben [Wiederherstellungskopien](#recovery-copies-on-the-backup-disk) in `recovery/`: die Konfiguration, die Secrets und die Aufzeichnungen, verschlossen mit dem Wiederherstellungsschlüssel |

Die Pfade bleiben mit einem Datenträger dieselben. Die Appliance hängt ihn unter `/var/mnt/kamerplanter-data` ein und bindet seine Verzeichnisse auf `/etc/kamerplanter`, `/var/lib/kamerplanter/pinned` und die beiden Volumes, sodass du `/etc/kamerplanter/kamerplanter.env` wie bisher bearbeitest. Der Sicherungs-Datenträger wird unter `/var/mnt/kamerplanter-backup` eingehängt. Beide werden nach einer Dateisystemprüfung mit `nosuid,nodev,noexec` eingehängt, bevor ein Kamerplanter-Dienst startet.

## Eine Platte wählen

Nimm eine lokale Platte: eine zweite virtuelle Platte, ein zweites internes Laufwerk, eine USB-Platte oder einen USB-Stick. Netzwerkspeicher wird abgelehnt, auch Netzwerk-Dateisysteme, Netzwerk-Blockgeräte und Platten, die über iSCSI oder Fibre Channel angebunden sind.

!!! warning "Wechselmedien"
    Der Datenträger trägt die erzeugten Secrets und die ganze Datenbank; ein Sicherungs-Datenträger trägt eine vollständige Kopie der Datenbank. Wer einen unverschlüsselten Stick oder eine unverschlüsselte Platte mitnimmt, kann beides lesen. [Verschlüssele](#encryption) eine Platte, die das Haus verlassen kann.

    Eine Datenbank schreibt ständig. Ein USB-Stick nutzt sich dabei ab und kann bei einem Stromausfall Daten verlieren; nimm lieber eine USB-Platte oder SSD. Bei einer gehosteten VM speichert der Anbieter eine zweite Platte genauso wie die erste.

## Eine Platte einrichten { #setting-up-a-disk }

Eine Platte wird nur verwendet, wenn du sie ausdrücklich benennst, über einen Pfad unter `/dev/disk/by-id/` oder `/dev/disk/by-uuid/`. Den Pfad findest du mit:

```bash
ls -l /dev/disk/by-id/
```

Benenne sie auf einem dieser Wege:

- **Auf der Systemplatte**, auf einer Appliance, die bereits läuft, als root:

    ```bash
    /usr/libexec/kamerplanter/disks name data /dev/disk/by-id/usb-Example_Disk_0123456789-0:0
    /usr/libexec/kamerplanter/disks name backup /dev/disk/by-id/ata-Example_SSD_ABC123
    ```

    Das schreibt `/var/lib/kamerplanter/disks/naming.env` (root, 0600), die du auch von Hand als `DATA_DISK=…` und `BACKUP_DISK=…` bearbeiten kannst. `disks name backup none` entfernt eine Benennung; ein schon eingerichteter Sicherungs-Datenträger bleibt in Gebrauch, bis du [ihn außer Dienst stellst](#retiring-a-disk).

- **In deiner Datei** `/etc/kamerplanter/kamerplanter.env` als `DATA_DISK=…` oder `BACKUP_DISK=…`, aber nur, solange kein Datenträger eingerichtet ist. Ist einer eingerichtet, liegt diese Datei auf dem Datenträger, und wer die Platte in den Händen hatte, kann sie geändert haben. Deshalb ignoriert die Appliance dann `DATA_DISK`, `BACKUP_DISK` und ihre `…_FORCE` in dieser Datei und sagt das in `systemctl status kamerplanter-data-disk`; benenne den Sicherungs-Datenträger dann mit `disks name`. Kopiert die Appliance deine Datei auf den Datenträger, kommentiert sie diese Zeilen dort aus, und die Konfigurationsprüfung prüft sie in der Datei auf dem Datenträger nicht, sodass sie die Dienste nie angehalten lassen.

- **Als System-Credential** `kamerplanter.data-disk` oder `kamerplanter.backup-disk` vom Provisioner, vor dem ersten Start. Siehe [Provisionierung](#provisioning).

Benennen zwei dieser Wege den Datenträger unterschiedlich, verwendet die Appliance keinen davon. Eine Platte kann nicht zugleich als Datenträger und als Sicherungs-Datenträger benannt werden.

Was mit der benannten Platte geschieht:

| Die Platte | Ergebnis |
|---|---|
| ist leer | Wird als ext4 mit dem Label `kp-data` oder `kp-backup` formatiert |
| trägt bereits ein ext4-Dateisystem mit diesem Label | Wird verwendet, wie sie ist |
| trägt ein anderes Dateisystem oder eine Partitionstabelle | Wird abgelehnt; die Meldung nennt, was gefunden wurde. `disks name data PFAD force` (in der Benennungsdatei `DATA_DISK_FORCE=1` oder `BACKUP_DISK_FORCE=1`; Credential `kamerplanter.data-disk-force`, `kamerplanter.backup-disk-force`) formatiert sie trotzdem, einmal je Gerät: Ein anderer Pfad zur selben Platte formatiert sie nicht erneut. Das Gerät wird über seine WWN oder Seriennummer vermerkt; eine Platte, die keins von beidem meldet, über ihre Gerätenummer, die sich nach einem Neustart ändern kann |
| trägt das laufende System, ist eingehängt oder in Gebrauch, oder ist keine lokale Platte | Wird immer abgelehnt, auch erzwungen |

Eine Platte, auf der etwas aufgebaut ist, ist in Gebrauch: Die Meldung nennt, was sie hält, etwa `… is in use by dm-3`. Eine wiederverwendete Platte mit einer LVM-Volume-Group kann das von selbst bekommen, denn das Basissystem der Appliance enthält LVM, das eine Volume Group aktiviert, sobald ihre Platten da sind. Gib das Gerät, das sie hält, als root frei und entferne die alten Signaturen, dann benenne die Platte erneut; `wipefs --all` vernichtet, was die Platte hielt:

```bash
lsblk /dev/disk/by-id/ata-Example_SSD_ABC123              # was auf der Platte aufgebaut ist
vgchange -an VOLUME_GROUP                                 # eine LVM-Volume-Group
dmsetup remove NAME                                       # jedes andere Mapped Device (/dev/mapper/NAME)
wipefs --all /dev/disk/by-id/ata-Example_SSD_ABC123-part1 # zuerst jede Partition
wipefs --all /dev/disk/by-id/ata-Example_SSD_ABC123       # dann die Platte
```

Ohne die Signaturen aktiviert LVM die Volume Group beim nächsten Start nicht wieder. Ein RAID-Verbund (`md127`) wird mit `mdadm --stop /dev/md127` gestoppt, wo `mdadm` installiert ist; sonst lösche die Platte an einem anderen Rechner.

Bevor sie löscht, verschlüsselt oder formatiert, sperrt die Appliance die Platte und prüft erneut, dass es noch die benannte Platte ist und sie hält, was sie hielt. Ein Kartenleser behält Namen, Gerätenummer und Seriennummer, wenn du seine Karte tauschst; zwei Karten darin unterscheidet die Appliance daher nur an dem, was sie halten: Tausche die Karte nicht, während der Datenträger eingerichtet wird. Ein erzwungenes Formatieren gilt einmal je Kartenleser, nicht je Karte.

Eine Platte, die spät erscheint, etwa eine USB-Platte, bekommt 30 Sekunden. Einmal eingerichtet, wird die Platte samt ihrer UUID in `/var/lib/kamerplanter/disks/` auf der Systemplatte vermerkt. Bei jedem Start wird sie über ihr Label gefunden und nur unter dieser UUID angenommen. Ein zweites Gerät mit demselben Label, zum Beispiel ein geklonter Stick, hält die Dienste angehalten, bis du es entfernst.

Eine Benennung wirkt, wenn der Datenträger-Dienst startet: beim nächsten Start oder für einen Datenträger sofort mit `systemctl restart kamerplanter-data-disk.service`. Für einen Datenträger auf einer Appliance, die bereits Daten hält, lies zuerst [Eine Appliance auf einen Datenträger umziehen](#moving-an-appliance-onto-a-data-disk).

## Die Platten prüfen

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

Die letzte Zeile sagt, ob eine [Wiederherstellungs-Passphrase](#recovering-after-a-lost-data-disk) gesetzt ist. Ist sie es, lautet sie `recovery: passphrase set on` mit der Zeit, gefolgt von den [Wiederherstellungskopien](#recovery-copies-on-the-backup-disk) auf dem Sicherungs-Datenträger:

```text
recovery: passphrase set on 2026-12-06T10:02:11Z
  key generation 1
  copies: in /var/mnt/kamerplanter-backup/recovery
  current.kpr: the configuration and pins, written 2026-12-06T10:02:14Z
```

Nach einem [Wechsel auf eine andere Platte](#switching-the-data-disk) zeigt der Eintrag des Datenträgers auch den Stand des Wechsels, seine Umzugs-ID und jede ehemalige Platte:

```text
  switched onto /dev/disk/by-id/usb-SanDisk_Extreme_4C531001-0:0 on 2026-12-01T09:12:44Z, healthy from it since 2026-12-01T09:16:02Z; the old disk (0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10) is a former data disk
  switch move ID 5f0c2a1e-7b9d-4c3a-8e61-0d2f4b6a8c19 (in move-id at the top of the new disk)
  former data disk 0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10 since 2026-12-01T09:16:02Z
```

Eine ehemalige Platte, deren Label noch nicht geschrieben werden konnte, weil sie nicht angeschlossen war, ist mit `its label is written once it is attached` vermerkt.

`kamerplanter-update status` zeigt den Datenträger und seine Release-Markierung, den Stand eines Umzugs oder eines Wechsels mit den ehemaligen Platten (`dataDiskSwitch` in `--json`), wo jede Datenbank-Kopie vor einem Update liegt, und dieselbe Zeile zur Wiederherstellungs-Passphrase (`Recovery:`, `recovery` in `--json`). Jede Einrichtung, jeder Schritt mit einem Schlüssel und jeder Schritt eines Umzugs oder Wechsels wird außerdem in `/var/lib/kamerplanter/disks/log.jsonl` festgehalten. Um eine Platte an einer anderen Maschine wiederzuerkennen, sieh nach ihrem Label:

```bash
lsblk -o NAME,SIZE,FSTYPE,LABEL
```

## Eine Appliance auf einen Datenträger umziehen { #moving-an-appliance-onto-a-data-disk }

Eine Appliance, die bereits Daten auf ihrer Systemplatte hält, zieht sie einmalig auf einen neu benannten Datenträger um:

1. Schließe eine leere Platte an. Eine Platte, die nichts als `lost+found` hält, geht ebenso, und auch die Platte eines früheren Umzugs dieser Appliance, der nie abgeschlossen wurde (siehe unten); jede andere Platte, die etwas hält, wird abgelehnt, da eins von beidem verloren ginge.
2. Benenne sie mit `/usr/libexec/kamerplanter/disks name data /dev/disk/by-id/…` oder in `/etc/kamerplanter/kamerplanter.env` als `DATA_DISK=…`.
3. Führe aus:

    ```bash
    systemctl restart kamerplanter-data-disk.service
    ```

    Das hält die Dienste an, kopiert die Daten und startet die Dienste vom Datenträger aus wieder. Bleibt danach ein Dienst angehalten, führe `systemctl start kamerplanter.target` aus. Ein Neustart der Maschine bewirkt dasselbe. `systemctl restart kamerplanter.target` allein genügt nicht, weil es den Datenträger-Dienst nicht neu startet.

Die Appliance kopiert `/etc/kamerplanter`, die Aufzeichnungen und beide Volumes auf den Datenträger, vergleicht die Kopie und schreibt sie fest, bevor sie den Datenträger verwendet. Bei den Volumes vergleicht sie alles, womit auch eine Datenbank-Kopie vor einem Update geprüft wird (siehe [Updates und Rollback](updates.md)): den Inhalt jeder Datei, Eigentümer, Rechte, Links, die erweiterten Attribute (die SELinux-Labels, die ACLs und alle anderen) und welche Dateien Hardlinks voneinander sind; bei `/etc/kamerplanter` und den Aufzeichnungen den Inhalt jeder Datei. Eine Kopie, die abweicht, wird nicht verwendet: Der Umzug wird abgebrochen, und die Dienste starten von der Systemplatte. Der Datenträger braucht Platz für die Daten plus 10 % und 32 MiB; mit weniger wird der Umzug abgebrochen, und die Dienste starten von der Systemplatte. Nach einem Stromausfall während des Kopierens läuft die Appliance weiter von der Systemplatte und kopiert erneut.

Danach müssen die Dienste dieselbe Gesundheitsprüfung bestehen wie nach einem Update. Die Kopie auf der Systemplatte bleibt, bis sie bestanden ist, und danach noch `UPDATE_BACKUP_KEEP_DAYS` Tage (mindestens 3); dann wird sie gelöscht. Fallen die Dienste durch die Prüfung, kehrt die Appliance zur Kopie auf der Systemplatte zurück und verwendet den Datenträger nicht mehr. Dasselbe tut sie, wenn im selben Start ein Update scheitert und die Appliance selbst zu einem Release zurückkehrt, das keine Datenträger kennt; siehe [Updates und Rollback](updates.md#returning-to-the-previous-release-yourself).

Die Aufzeichnung des Umzugs hat diese Zustände, angezeigt von `/usr/libexec/kamerplanter/disks status` und `kamerplanter-update status`:

| Zustand | Bedeutung |
|---|---|
| `copying` | Die Kopie wird angelegt; die Systemplatte ist noch in Gebrauch |
| `moved` | Die Kopie ist vollständig; die Dienste laufen vom Datenträger, die Gesundheitsprüfung steht aus |
| `verified` | Die Dienste haben die Gesundheitsprüfung vom Datenträger aus bestanden; die Kopie auf der Systemplatte wird nach der Aufbewahrungsfrist gelöscht |
| `cleaned` | Die Kopie auf der Systemplatte ist gelöscht |
| `falling-back` | Die Dienste sind durch die Gesundheitsprüfung gefallen; die Appliance kehrt zur Kopie auf der Systemplatte zurück |
| `failed` | Die Daten liegen wieder auf der Systemplatte; der Datenträger ist nicht eingerichtet |

Nach einem gescheiterten Umzug wird dieselbe Benennung übergangen, damit die Appliance es nicht bei jedem Start erneut versucht. Für einen neuen Versuch entferne die Benennung, starte einmal neu (oder führe `systemctl restart kamerplanter-data-disk.service` aus) und benenne die Platte dann erneut.

### Welche Platten ein Umzug leert { #which-disks-a-move-empties }

Bevor er etwas kopiert, leert der Umzug die oberste Ebene der Platte und schreibt dort die Datei `move-id` (root, Rechte 0600). Sie hält die ID dieser Appliance, die die Appliance in `/var/lib/kamerplanter/disks/appliance-id` aufbewahrt, und eine eigene ID dieses Umzugs, die `/usr/libexec/kamerplanter/disks status` anzeigt. Die Datei wird nirgends eingebunden oder hinkopiert, und Releases, die vor ihr erschienen sind, übergehen sie. Eine Platte, die `kp-data` bereits trägt, wird übernommen statt formatiert und für einen Umzug nur geleert, wenn eins hiervon zutrifft:

| Die Platte hält | Dann |
|---|---|
| nichts als `lost+found` | Sie wird verwendet |
| die `move-id` des letzten Umzugs dieser Appliance, der `copying` oder `failed` ist (auch nach einer Rückkehr nach nicht bestandener Gesundheitsprüfung) | Sie wird geleert und verwendet: Die Kopie darauf war nie in Gebrauch |
| die `move-id` eines früheren Umzugs dieser Appliance, der abgeschlossen wurde oder den ein späterer Umzug abgelöst hat | Abgelehnt: Sie ist ein ehemaliger Datenträger und kann eine vollständige Kopie deiner Daten halten |
| die `move-id` einer anderen Appliance oder eine, die sich nicht lesen lässt | Abgelehnt |
| etwas anderes | Abgelehnt; die Meldung nennt, was sie gefunden hat |

Eine abgelehnte Platte wird trotzdem geleert, wenn du es erzwingst: `disks name data PATH force` (oder `DATA_DISK_FORCE=1`, oder das Credential `kamerplanter.data-disk-force`), einmal je Gerät, wie bei einer Formatierung. Tu das nur, wenn verloren gehen darf, was die Platte hält. Ein Umzug, den ein Release vor diesem auf einer Platte ohne `move-id` begonnen hat, wird weiter wie bisher abgeschlossen. Die Liste der Platten, auf die ein Umzug geht, `/var/lib/kamerplanter/disks/move-targets`, hält eine Platte nur, bis ihr Umzug `verified` oder `failed` ist; der erste Start nach dem Update entfernt die älteren Einträge und vermerkt das in `log.jsonl` (`move-targets-pruned`).

## Den Datenträger auf eine andere Platte wechseln { #switching-the-data-disk }

Um die Daten auf eine größere oder neuere Platte zu bringen, wechselst du den Datenträger, während die Appliance läuft. Schließe die neue Platte an und führe als root aus:

```bash
/usr/libexec/kamerplanter/disks move data /dev/disk/by-id/…
```

Das Kommando prüft zuerst alles und ändert nichts, wenn es ablehnt. Es zeigt, was wohin geht, die Größe der Daten und der Datenbank-Kopien vor Updates, die mitgehen, und den Platz auf der neuen Platte, und fragt vor dem Beginn nach, wenn es an einem Terminal läuft. Dann hält es die Dienste an, kopiert die Daten auf die neue Platte, vergleicht die Kopie wie ein [Umzug](#moving-an-appliance-onto-a-data-disk) und startet die Dienste von der neuen Platte. Es endet mit 0, sobald die Dienste von der neuen Platte laufen; die Gesundheitsprüfung folgt. Auf einer Appliance, auf der du das Kommando nie ausführst, geschieht nichts davon.

- **Platz:** Die neue Platte braucht Platz für die Daten und die Datenbank-Kopien vor Updates auf dem Datenträger, plus 10 % und 32 MiB. Bei einer leeren Platte schätzt das Kommando den Platz, den ein Dateisystem lässt; das Kopieren prüft ihn erneut und wird abgebrochen, wenn es nicht passt.
- **Verschlüsselung:** Die neue Platte wird mit LUKS2 verschlüsselt, wenn du einen Schlüssel angibst: `--key-file DATEI`, eine Datei von root mit Rechten 0600 und mindestens 32 Bytes, wie bei der [Verschlüsselung](#encryption). Der Schlüssel wird bei den anderen Schlüsseln gespeichert; lösche deine Datei danach. Von einem verschlüsselten Datenträger auf einen unverschlüsselten nur mit `--unencrypted`, womit du sagst, dass du das willst; solange ein Schlüssel für den Datenträger noch bereitgestellt wird (eine Schlüsseldatei oder ein Credential), wird eine unverschlüsselte neue Platte abgelehnt.
- **Welche Platte:** eine leere Platte, eine, die nichts als `lost+found` hält, oder die Platte eines früheren Wechsels oder Umzugs dieser Appliance, der nie abgeschlossen wurde. Jede andere Platte, die etwas hält, auch ein ehemaliger Datenträger, wird abgelehnt; `--force` leert sie trotzdem, einmal je Gerät. Das Kommando lehnt die genutzte Platte, den Sicherungs-Datenträger, eine Platte des laufenden Systems, eine eingehängte Platte und eine Netzwerkplatte ab.
- **Die Datenbank-Kopien vor Updates** auf dem Datenträger gehen mit, wenn sie zu ihren Prüfsummen passen; die Kopien werden erneut geprüft, und ihre Vermerke nennen danach die neue Platte, sodass eine Rückkehr zu einem früheren Release sie weiter findet. Eine Kopie, die nicht passt, wird vor Beginn des Wechsels genannt und bleibt auf der alten Platte, wo sie sich nicht mehr wiederherstellen lässt.

Die alte Platte bleibt, wie sie ist, bis die Dienste von der neuen Platte aus dieselbe Gesundheitsprüfung wie nach einem Update bestanden haben. Dann erhält sie das Label `kp-data-former`, und ihr Schlüssel wird, wenn sie verschlüsselt war, von der Systemplatte gelöscht: Bewahre eine Kopie auf, wenn du den Inhalt der alten Platte später brauchst. Eine Platte mit `kp-data-former` wird nie als Datenträger genommen; lösche sie, oder bewahre sie als Kopie der Daten zum Zeitpunkt des Wechsels auf. Fallen die Dienste durch die Prüfung oder scheitert das Kopieren, kehrt die Appliance zur alten Platte zurück, und die neue Platte erhält das Label `kp-data-next`; auf sie kannst du ohne `--force` erneut wechseln. Solange der Wechsel nicht abgeschlossen ist, tragen beide Platten `kp-data`; die Appliance zählt die andere Platte des Wechsels nicht als zweiten Datenträger, lehnt aber jede dritte weiterhin ab. Eine neue Platte, die vor der Prüfung nicht mehr antwortet, ist kein gescheiterter Start: Die Dienste bleiben angehalten, bis sie zurück ist, wie bei einem [fehlenden Datenträger](#when-the-data-disk-is-missing).

Das Kommando lehnt ab, solange ein Update nicht entschieden ist, eine Update-Aktion läuft, der [Umzug auf einen Datenträger](#moving-an-appliance-onto-a-data-disk) nicht `verified` ist oder ein anderer Wechsel nicht abgeschlossen ist, und solange der Datenträger fehlt. Solange ein Wechsel nicht abgeschlossen ist, wird kein Update angewendet, und `kamerplanter-update rollback` wird abgelehnt (siehe [Updates und Rollback](updates.md#returning-to-the-previous-release-yourself)).

**Zurück auf die Systemplatte.** `disks move data system` wechselt die Daten zurück auf die Systemplatte, etwa um den [Datenträger außer Dienst zu stellen](#retiring-a-disk). Es braucht keine neue Platte: Der Platz ist der von `/var` auf der Systemplatte, `--key-file` gilt nicht, und von einem verschlüsselten Datenträger braucht es `--unencrypted`, da die Daten dann unverschlüsselt auf der Systemplatte liegen. Die Pfade der Daten auf der Systemplatte werden zuerst geleert, auch was ein früherer Umzug dort ließ, und dann vom Datenträger gefüllt; die Datenbank-Kopien vor Updates gehen nach `/var/lib/kamerplanter/update/backup/`, und `/etc/kamerplanter` wird auch in jedes andere installierte Deployment geschrieben, damit eine Rückkehr zu einem früheren Release mit denselben Geheimnissen läuft. Eine Benennung von Platten in der Benutzerdatei, die auf der Systemplatte wieder eine Platte benennen würde, wird auskommentiert. Sobald die Dienste von der Systemplatte laufen, ist kein Datenträger eingerichtet: `data.env` und die Benennung der Platte sind weg, und der Vermerk des früheren Umzugs bleibt als `/var/lib/kamerplanter/disks/move-before-switch-<Umzugs-ID>.env` erhalten. Scheitert das Kopieren oder die Gesundheitsprüfung, kehrt die Appliance zur alten Platte zurück und löscht die Kopie auf der Systemplatte wieder. Ein früheres Release, das Datenträger kennt, diesen Wechsel aber nicht, findet danach keinen Datenträger eingerichtet und läuft mit den Daten auf der Systemplatte.

Die Aufzeichnung des Wechsels, `/var/lib/kamerplanter/disks/switch.env`, hat diese Zustände:

| Zustand | Bedeutung |
|---|---|
| `requested` | Die Prüfungen sind bestanden; das Kopieren läuft, wenn der Datenträger-Dienst das nächste Mal startet |
| `copying` | Die Kopie wird angelegt; die alte Platte ist noch in Gebrauch |
| `moved` | Die neue Platte ist der Datenträger; die Gesundheitsprüfung von ihr aus steht aus, die alte Platte bleibt, wie sie ist |
| `verified` | Die Dienste haben die Gesundheitsprüfung von der neuen Platte aus bestanden; die alte Platte ist ein ehemaliger Datenträger |
| `falling-back` | Die Dienste sind durch die Gesundheitsprüfung gefallen; die Appliance kehrt zur alten Platte zurück |
| `failed` | Die Daten liegen auf der alten Platte; die neue Platte trägt das Label `kp-data-next` |

Nach einem Stromausfall macht die Appliance mit dem vermerkten Zustand weiter: vor `moved` von der alten Platte, mit erneutem Kopieren; ab `moved` von der neuen Platte. Die ehemaligen Platten stehen in `/var/lib/kamerplanter/disks/former-disks`.

## Ein neues System mit einem vorhandenen Datenträger

Installierst du die Systemplatte neu oder ersetzt die Maschine, schließe den Datenträger an und benenne ihn für den ersten Start als **Credential**. Deine Datei `kamerplanter.env` liegt auf dem Datenträger und kann ihn einem frischen System daher nicht nennen. Die frische Appliance verwendet dann Konfiguration, Secrets und Daten vom Datenträger und erzeugt nur Secrets, die der Datenträger noch nicht hält; Anmeldungen und verschlüsselte Felder funktionieren weiter.

Benenne den Datenträger vor dem ersten Start. Sonst erzeugt der erste Start neue Secrets auf der Systemplatte, und der Datenträger wird danach abgelehnt, weil er eigene Daten hält. Eine unbenannte Platte wird nie verwendet, nur weil sie das Label `kp-data` trägt.

## Wenn der Datenträger fehlt { #when-the-data-disk-is-missing }

Ist ein Datenträger eingerichtet, aber nicht vorhanden, bleiben die Dienste angehalten. Die Appliance erzeugt keine Secrets und schreibt an seiner Stelle nichts auf die Systemplatte. Dasselbe gilt, wenn sich der Datenträger nicht entsperren lässt, das Label unter einer anderen UUID trägt oder sein Label mit einem zweiten Gerät teilt.

Der Grund steht auf der Konsole über der Anmeldung und im Journal:

```bash
systemctl status kamerplanter-data-disk.service
```

```text
data disk kp-data is missing
attach it (file system UUID 0b9e6a52-4c1d-4f3e-9a57-2d1c8e7f6a10), then run: systemctl restart kamerplanter.target
```

`kamerplanter-update status` meldet den Datenträger als nicht eingehängt (`not in place`). Stecke die Platte wieder an und führe dann `systemctl restart kamerplanter.target` aus, oder starte neu.

Kann die Platte nicht zurückkommen (sie ist defekt oder weg), bleibt die Appliance angehalten, bis du sie wiederherstellst: Ist eine [Wiederherstellungs-Passphrase](#recovering-after-a-lost-data-disk) gesetzt, holt `disks recover … --onto` sie ohne diese Platte zurück, auf die Systemplatte oder auf eine neue, leere Platte. Siehe [Wenn der Datenträger dieser Appliance verloren ist](#when-the-data-disk-of-this-appliance-is-lost).

Ein fehlender Sicherungs-Datenträger hält nichts an: Die Datenbank-Kopie vor einem Update geht an den nächsten Ort.

## Nach einem verlorenen Datenträger wiederherstellen { #recovering-after-a-lost-data-disk }

Ein Datenträger kann ausfallen oder verloren gehen. Was er hält, geht mit ihm: deine Datei `kamerplanter.env`, die erzeugten Secrets in `secrets.env` und die Aufzeichnungen in `/var/lib/kamerplanter/pinned/`. Der Sicherungs-Datenträger hält nur die Datenbank-Kopien vor Updates, und eine Datenbank, die ohne ihre Secrets zurückgespielt wird, nützt wenig: Ihre verschlüsselten Felder bleiben unlesbar. Ohne Weiteres lässt sich eine Appliance, deren Datenträger verloren ist, daher nicht wieder so herstellen, wie sie war.

Eine **Wiederherstellungs-Passphrase** ändert das. Sie ist das eine Secret, das die Appliance nie aufbewahrt und das eine Wiederherstellung braucht. Sobald sie gesetzt ist, hält die Appliance [Kopien der Konfiguration, der Secrets und der Aufzeichnungen](#recovery-copies-on-the-backup-disk) auf dem Sicherungs-Datenträger, so verschlossen, dass die Passphrase allein sie öffnet. Ohne Sicherungs-Datenträger, oder zusätzlich, kannst du eine Datei zum Aufbewahren außerhalb der Appliance [exportieren](#exporting-a-recovery-file). [`disks recover`](#recovering-an-appliance) stellt eine Appliance daraus wieder her. Solange keine Passphrase gesetzt ist, zeigen `disks status` und `kamerplanter-update status`:

```text
recovery: no passphrase set; the configuration, secrets and pins cannot be recovered when the data disk is lost (set one: disks recovery set)
```

und die Konsole zeigt `recovery: no passphrase set (see: disks recovery set)` über der Anmeldung.

Sonst hängt nichts davon ab: Ohne Passphrase läuft, prüft und aktualisiert sich die Appliance genau wie bisher.

### Die Wiederherstellungs-Passphrase setzen

Als root, auf der Konsole oder über SSH:

```bash
/usr/libexec/kamerplanter/disks recovery set
```

Der Befehl fragt zweimal nach der Passphrase, ohne sie anzuzeigen. Sie braucht mindestens 12 und höchstens 1024 Zeichen und keine Steuerzeichen; nimm einen langen Satz aus mehreren Wörtern. Ohne Terminal, etwa aus einem Skript, liest der Befehl die Passphrase stattdessen als erste Zeile seiner Standardeingabe. Schreibe sie nie in eine Befehlszeile oder in eine Umgebungsvariable, wo andere Programme und die Shell-History sie lesen können; der Befehl nimmt sie aus keinem von beiden.

Die Appliance erzeugt dann ein neues Schlüsselpaar und verschließt den privaten Schlüssel mit deiner Passphrase, im Standardformat des Werkzeugs [age](https://age-encryption.org), sodass `age -d` auf jeder Maschine ihn allein mit der Passphrase öffnet. Bevor sie etwas aufbewahrt, prüft sie, dass die Passphrase den Schlüssel wieder öffnet und dass der Schlüssel passt. Sie bewahrt den öffentlichen Schlüssel und den verschlossenen privaten Schlüssel in `/var/lib/kamerplanter/disks/recovery.env` auf der Systemplatte auf, nur für root lesbar, und nie die Passphrase oder den geöffneten Schlüssel. Verschließen und Prüfen dauern ein paar Sekunden und brauchen etwa 256 MiB Arbeitsspeicher.

Ist ein Sicherungs-Datenträger eingerichtet, schreibt der Befehl danach die erste [Wiederherstellungskopie](#recovery-copies-on-the-backup-disk), `current.kpr`. Ohne einen, oder mit einem unverschlüsselten Sicherungs-Datenträger neben einem verschlüsselten Datenträger, sagt er, dass keine Kopie auf einen Sicherungs-Datenträger geht, und empfiehlt stattdessen einen außerhalb der Appliance aufbewahrten [Export](#exporting-a-recovery-file).

### Die Passphrase ändern { #changing-the-passphrase }

Führe `disks recovery set` noch einmal aus. Es fragt zuerst nach der aktuellen Passphrase:

- **Du hast sie:** Gib sie ein, dann die neue (auf einem Terminal zweimal). Das Schlüsselpaar bleibt dasselbe; nur sein Verschluss ändert sich. Die Appliance schreibt den Kopf jeder ihrer Wiederherstellungskopien mit dem Schlüssel neu, den die neue Passphrase verschließt, lässt ihren Inhalt, wie er war, prüft jede und vermerkt erst dann die neue Passphrase. Danach öffnet sich jede Kopie auf dem Sicherungs-Datenträger mit der neuen Passphrase und nicht mehr mit der alten.
- **Du hast sie nicht:** Drücke Enter auf der leeren Zeile. Der Befehl erklärt, was folgt, und fragt `Replace the recovery key? [y/N]`; antworte `y` und gib dann die neue Passphrase ein. Die Appliance erzeugt ein neues Schlüsselpaar, löscht ihre Wiederherstellungskopien unter dem alten Schlüssel (Kopien, die eine andere Installation auf der Platte hinterlassen hat, bleiben) und schreibt eine neue `current.kpr`. Die vorher angelegten Datenbank-Kopien verlieren ihre Wiederherstellungskopie. Eine Passphrase, die den Schlüssel nicht öffnet, zählt, als hättest du sie nicht.

Ohne Terminal gib die Zeilen in dieser Reihenfolge über die Standardeingabe: die aktuelle Passphrase (oder eine leere Zeile), dann `y`, wenn du sie nicht hast, dann die neue Passphrase. Jede Änderung zählt die Schlüsselgeneration in `disks status` hoch, das von da an auch `exports made before … open with the earlier passphrase, set on …` sagt: Ein [Export](#exporting-a-recovery-file) behält den Verschluss, mit dem er geschrieben wurde. Kann der Befehl eine Kopie nicht neu schreiben oder löschen, nennt er sie und endet mit Status 1; die Passphrase ist trotzdem geändert, und `disks status` kennzeichnet diese Kopie mit `opens with an earlier passphrase only`. Bricht er ab, bevor er die neue Passphrase vermerkt hat, öffnen sich die Kopien, die er schon neu geschrieben hat, nur noch mit der neuen: Führe ihn noch einmal aus, mit der früheren Passphrase als der aktuellen.

### Wiederherstellungskopien auf dem Sicherungs-Datenträger { #recovery-copies-on-the-backup-disk }

Solange eine Wiederherstellungs-Passphrase gesetzt und ein Sicherungs-Datenträger eingerichtet ist, hält der Sicherungs-Datenträger in `recovery/` oben auf der Platte, neben `update-backup/`:

- `current.kpr`, die Konfiguration in `/etc/kamerplanter/` (deine Datei `kamerplanter.env` und `secrets.env`) und die Aufzeichnungen in `/var/lib/kamerplanter/pinned/`, wie sie jetzt sind;
- eine `<Kopie>.kpr` neben jeder Datenbank-Kopie vor einem Update auf der Platte, mit demselben, wie es beim Anlegen der Kopie war, und dem Eintrag der Kopie mit ihren Prüfsummen, der sonst nur auf der Systemplatte liegt. Sie wird mit der Datenbank-Kopie gelöscht.

Jede Wiederherstellungskopie ist an den öffentlichen Schlüssel der Wiederherstellungs-Passphrase verschlossen und trägt den mit der Passphrase verschlossenen privaten Schlüssel, sodass die Passphrase allein sie öffnet, auch auf einer anderen Maschine. Sie besteht aus einem kurzen Textkopf (welche Appliance sie wann geschrieben hat, neben welcher Datenbank-Kopie) und einer Datei im Format von [age](https://age-encryption.org) danach: Die Zeile `WRAPPED` des Kopfs hält den verschlossenen privaten Schlüssel, den `age -d` mit der Passphrase öffnet, und dieser Schlüssel öffnet den Rest, ein tar-Archiv. Die Appliance schreibt den Inhalt einer Kopie nie unverschlossen in eine Datei und zeigt oder schreibt den öffentlichen Schlüssel nie aus.

`current.kpr` schreiben `disks recovery set`, jeder Start des Sicherungs-Datenträgers und jede Prüfung der Konfiguration, auch nach `systemctl restart kamerplanter.target`, jeweils nur, wenn sich die Konfiguration oder die Aufzeichnungen geändert haben, der Sicherungs-Datenträger ein anderer ist oder die Passphrase geändert wurde. Eine Kopie wird in einem Schritt ersetzt, nie halb geschrieben zurückgelassen. Mit einem verschlüsselten Datenträger bekommt ein unverschlüsselter Sicherungs-Datenträger keine Wiederherstellungskopie, wie er keine Datenbank-Kopie bekommt. Eine Kopie, die sich nicht schreiben lässt, hält nie einen Start oder ein Update auf: `disks status` und `kamerplanter-update status` zeigen, wann und warum die letzte fehlschlug und welche Datenbank-Kopie auf dem Sicherungs-Datenträger keine Wiederherstellungskopie daneben hat.

Solange eine Passphrase gesetzt ist, bleibt die neueste Datenbank-Kopie auf dem Sicherungs-Datenträger über die übliche Frist hinaus erhalten, bis dort eine neuere angelegt wird, damit eine Wiederherstellung eine Datenbank hat (siehe [Updates und Rollback](updates.md#where-the-backup-goes)). Kopien, die eine andere Installation auf der Platte hinterlassen hat, werden als solche gezeigt und nie geändert oder gelöscht, ebenso wenig eine Datenbank-Kopie neben einer davon.

### Eine Wiederherstellungsdatei exportieren { #exporting-a-recovery-file }

Ein **Export** ist eine Wiederherstellungsdatei zum Aufbewahren außerhalb der Appliance: die Konfiguration, die Secrets, die Aufzeichnungen und die Datenbank einer Datenbank-Kopie vor einem Update, in einer Datei, verschlossen wie eine Wiederherstellungskopie. Bewahre einen auf, wenn kein Sicherungs-Datenträger Wiederherstellungskopien hält (`disks status` empfiehlt ihn dann), und sonst als zweite Kopie neben ihnen. Schicke ihn als root direkt auf eine andere Maschine; der Befehl schreibt ihn nie in eine Datei auf der Appliance:

```bash
ssh root@APPLIANCE /usr/libexec/kamerplanter/disks recovery export > kamerplanter-2026-12-07.kpr
```

- **Er braucht eine gesetzte Passphrase, fragt aber nicht nach ihr.** Der Export ist an den öffentlichen Schlüssel der Wiederherstellungs-Passphrase verschlossen, mit dem von der Passphrase verschlossenen privaten Schlüssel in seinem Kopf, sodass die Passphrase allein ihn öffnet, auch auf einer anderen Maschine.
- **Er hält nur die Datenbank der neuesten Datenbank-Kopie vor einem Update**, wo immer sie liegt (Sicherungs-Datenträger, Datenträger oder Systemplatte), unter denen, deren Prüfsummen noch stimmen; eine, bei der sie nicht stimmen, wird übersprungen und genannt. Es ist nicht die Datenbank, wie sie jetzt ist: Was sich seit dieser Kopie geändert hat, steht nicht im Export. Ohne jede Datenbank-Kopie wird der Befehl abgelehnt, denn Secrets, die ohne ihre Datenbank wiederhergestellt werden, sperren eine frische Datenbank aus; das nächste Update legt eine Kopie an.
- **Seine Größe** ist etwa die der Datenbank-Kopie, denn nichts wird komprimiert. Der Befehl sagt, wie viele Bytes er liest, bevor er beginnt.
- **Er schreibt nur auf die Standardausgabe, nie auf ein Terminal.** Nichts von der Konfiguration, den Secrets oder der Datenbank landet in einer Datei auf der Appliance, auch nicht kurz; nur eine kleine Liste dessen, was die Datei hält, ohne Secrets, liegt in einem temporären Verzeichnis, solange sie geschrieben wird. Auf einem Terminal lehnt der Befehl ab und schreibt nichts.
- **Die Dienste laufen weiter.** Eine Datenbank-Kopie vor einem Update ändert sich nicht mehr, sobald sie angelegt ist. Solange der Export läuft, beginnt kein Update, keine Aufräumung und kein Wechsel des Datenträgers, und der Export beginnt nicht, solange eines davon läuft.

Scheitert er unterwegs, sagt der Befehl das und endet mit Status 1: Lösche, was er geschrieben hat. Danach zeigt `disks status` `exported:` mit der Zeit und der Datenbank-Kopie, und `kamerplanter-update status` dasselbe (`exported` in `--json`). Nach einer [Änderung der Passphrase](#changing-the-passphrase) ergänzt diese Zeile `opens with an earlier passphrase only`: Ein Export behält den Verschluss, mit dem er geschrieben wurde.

**Wo du ihn aufbewahrst:** außerhalb der Appliance und getrennt von der Passphrase, etwa auf einem verschlüsselten Laufwerk oder in einem Speicher, dem du vertraust. Wer beides hat, hat deine Secrets und deine Datenbank. Bewahre die Passphrase, mit der er geschrieben wurde, so lange auf wie den Export, oder exportiere nach einer Änderung neu.

### Eine Kopie oder einen Export prüfen { #checking-a-copy-or-an-export }

`disks recovery verify` prüft, dass sich eine Wiederherstellungskopie oder ein Export mit deiner Passphrase öffnet und vollständig ist, und ändert nichts. Kopiere die Datei auf eine Appliance dieses oder eines späteren Release; root braucht es nicht:

```bash
/usr/libexec/kamerplanter/disks recovery verify kamerplanter-2026-12-07.kpr
```

Es fragt einmal nach der Passphrase, ohne sie anzuzeigen; ohne Terminal liest es sie als erste Zeile der Standardeingabe. Es öffnet damit den Schlüssel im Kopf der Datei, entschlüsselt den Rest in eine Pipe und prüft im Vorbeifließen, dass die Datei vollständig ist und dass ihr Inhalt zu den Prüfsummen passt, die beim Schreiben vermerkt wurden. Nichts wird in eine Datei geschrieben. Danach sagt es, welche Art Datei es ist, wann und von welcher Appliance sie geschrieben wurde, die Schlüsselgeneration, das Release ihrer Daten und, bei einem Export, die Datenbank-Kopie darin. Eine falsche Passphrase, eine irgendwo geänderte oder abgeschnittene Datei oder ein Inhalt, der nicht passt, endet mit Status 1 und sagt, warum.

Auf der Konsole der Appliance liest `disks recovery verify - < DATEI` die Datei von der Standardeingabe und fragt auf dem Terminal nach der Passphrase; ohne Terminal wird das abgelehnt, nenne über SSH also die Datei. Die Prüfung erfasst Inhalt, Typ, Rechte, Eigentümer und Namen von allem; die erweiterten Attribute und die harten Links einer Datenbank-Kopie werden beim Wiederherstellen geprüft.

### Eine Appliance wiederherstellen { #recovering-an-appliance }

`disks recover` setzt eine Wiederherstellungskopie oder einen Export an Ort und Stelle wieder ein: die Konfiguration, die Secrets, die Aufzeichnungen und die Datenbank der Datenbank-Kopie vor einem Update darin. Nutze es auf einer neuen Appliance, nachdem der Datenträger verloren ging, oder auf derselben, nachdem ihre Daten kaputt gingen. Als root, auf der Konsole oder über SSH:

```bash
# vom Sicherungs-Datenträger: die neueste Kopie neben einer Datenbank-Kopie, oder die genannte
/usr/libexec/kamerplanter/disks recover --from-backup [--backup sha256:…]
# aus einem Export, der auf die Appliance kopiert wurde
/usr/libexec/kamerplanter/disks recover --from-export kamerplanter-2026-12-07.kpr
```

**Bevor du beginnst, auf neuer Hardware:** Installiere die Appliance wie gewohnt und lass sie einmal starten. Nutzt du einen Datenträger, benenne einen neuen, leeren wie unter [Eine Platte einrichten](#setting-up-a-disk); die Wiederherstellung geht auf ihn, und auf die Systemplatte, wenn kein Datenträger eingerichtet ist. Für `--from-backup` benenne auch den alten Sicherungs-Datenträger (`kamerplanter.backup-disk` oder `disks name backup …`) und gib seinen Schlüssel mit, wenn er [verschlüsselt](#encryption) ist. Die neue Appliance braucht keine eigene Passphrase: Die Datei öffnet sich mit der, unter der sie geschrieben wurde.

**Was er prüft, bevor er etwas ändert:** Er fragt einmal nach der Passphrase, ohne sie anzuzeigen; ohne Terminal liest er sie als erste Zeile der Standardeingabe. Er lehnt ab und ändert nichts, solange ein Update, ein Umzug oder Wechsel des Datenträgers oder eine andere Wiederherstellung nicht abgeschlossen ist; wenn die Passphrase die Datei nicht öffnet, die Datei geändert oder abgeschnitten ist oder die Konfiguration oder die Datenbank-Kopie darin nicht zu ihrer vermerkten Prüfsumme passt; wenn die Datei keine Datenbank hält (ein `current.kpr` allein); wenn ihre Daten von einem neueren Release als dem laufenden sind, oder ohne `--force` von einem unbekannten; und wenn das Ziel keinen Platz für die Datenbank mit 10 % und 512 MiB Reserve hat. Er entpackt nur auf das eigene Dateisystem des Ziels, in ein Verzeichnis, das nur root lesen kann, und löscht es wieder, wenn er ablehnt oder du abbrichst. Vom Sicherungs-Datenträger stellt er die Konfiguration aus `current.kpr` wieder her, wenn sie neuer ist als die Kopie neben der Datenbank-Kopie und die Prüfung besteht, sonst die daneben.

**Eine Appliance, die schon Daten hält:** Hält die Datenbank dieser Appliance ein anderes Konto als das eingebaute Systemkonto oder eine Pflanze, lehnt der Befehl ab und nennt, was er fand; eine Datenbank, die er nicht fragen kann, gilt als eine mit Daten. `--force` überschreibt sie und behält dann das Ersetzte, bis die [Aufbewahrungsfrist](updates.md) `UPDATE_BACKUP_KEEP_DAYS` abgelaufen ist.

**Was verloren geht:** Der Befehl sagt dann, was er wiederherstellt, und fragt `Continue? [y/N]`; ohne Terminal gib `yes` als Zeile nach der Passphrase. Lies die Zeile `lost`: Die Datenbank ist die der Datenbank-Kopie vor einem Update, also **wird alles, was nach dem Nehmen dieser Kopie geschrieben wurde, nicht wiederhergestellt**, etwa seitdem angelegte Pflanzen, Messwerte und Konten. Konfiguration und Secrets sind die der Kopie, die meist neuer ist. Die Wiederherstellungs-Passphrase selbst wird nicht wiederhergestellt (sie liegt auf der Systemplatte): [Setze sie danach neu](#die-wiederherstellungs-passphrase-setzen). In deiner wiederhergestellten `kamerplanter.env` sind Zeilen, die Platten der alten Appliance benannten, auskommentiert.

**Das Einsetzen:** Die Dienste halten an, die Appliance setzt das Wiederhergestellte ein, behält das Ersetzte auf derselben Platte und startet die Dienste darauf. Dann entscheidet dieselbe Gesundheitsprüfung wie nach einem Update: Besteht sie, ist die Wiederherstellung **bestätigt** (`verified`) und das Ersetzte wird gelöscht (oder nach `--force` behalten, siehe oben); fällt sie durch, **kehrt die Appliance zu dem zurück, worauf sie vorher lief**, und vermerkt die Wiederherstellung als **fehlgeschlagen** (`failed`). Ein Reset oder Stromausfall an jeder Stelle setzt beim nächsten Start dort fort oder kehrt von dort zurück. Solange eine Wiederherstellung nicht abgeschlossen ist, wird kein Update geholt oder aktiviert, eine Rückkehr zu einem früheren Release abgelehnt, auch mit `--force`, und die Datenbank-Kopien werden nicht aufgeräumt.

**Sie prüfen:** `disks status` zeigt eine Zeile wie

```text
  recovered onto the data disk kp-data on 2026-12-07T10:02:11Z, from the pre-update backup of 5a5a5a5a5a5a taken 2026-12-01T03:00:12Z; healthy since 2026-12-07T10:06:40Z
```

und `kamerplanter-update status` dasselbe (`dataRecovery` in `--json`). Melde dich dann mit einem Konto an, das du hattest, und öffne einen Datensatz mit einem verschlüsselten Feld: Er lässt sich nur lesen, wenn die Secrets zur Datenbank passen. Ist die Wiederherstellung fehlgeschlagen, sagt der Status warum; die Appliance läuft wie zuvor, und du kannst es erneut versuchen.

### Wenn der Datenträger dieser Appliance verloren ist { #when-the-data-disk-of-this-appliance-is-lost }

Ist die Appliance selbst in Ordnung, ihr Datenträger aber [fehlt](#when-the-data-disk-is-missing) und kommt nicht zurück, stellst du auf derselben Appliance wieder her, ohne diese Platte. Bei angehaltenen Diensten gibt es keine Datenbank, die sich fragen ließe, deshalb muss es dem Befehl ausdrücklich gesagt werden, mit `--onto`:

```bash
# auf die Systemplatte; danach ist kein Datenträger eingerichtet
/usr/libexec/kamerplanter/disks recover --from-export kamerplanter-2026-12-07.kpr --onto system
# erst auf die Systemplatte, dann auf eine neue, leere Platte umgezogen
/usr/libexec/kamerplanter/disks recover --from-backup --onto /dev/disk/by-id/usb-NEW_DISK
```

Ohne `--onto` lehnt der Befehl ab, bevor er nach der Passphrase fragt, und sagt das. Mit `--onto`:

- **Auf die verlorene Platte wird nie geschrieben.** Die Wiederherstellung geht auf die Systemplatte, also braucht die Systemplatte Platz für die Datenbank mit 10 % und 512 MiB Reserve. Während sie eingesetzt wird, vermerkt die Appliance gar keinen Datenträger. Ist sie bestätigt, wird die verlorene Platte zu einem **ehemaligen Datenträger**: Schließt du sie wieder an, bekommt sie das Label `kp-data-former` und wird nie als Datenträger genommen, zählt also nicht als zweites `kp-data`. Sonst wird nichts auf ihr geändert. Schlägt die Wiederherstellung stattdessen fehl, vermerkt die Appliance die verlorene Platte wieder als ihren Datenträger und bleibt angehalten, wie zuvor.
- **Die Datenbank wird nicht gefragt**, ob sie Konten oder Pflanzen hält: Sie liegt auf der verlorenen Platte. Was darunter auf der Systemplatte liegt (eine alte Kopie aus der Zeit vor einem [Umzug](#moving-an-appliance-onto-a-data-disk)), wird behalten, bis die Dienste die Gesundheitsprüfung bestanden haben, und dann gelöscht.
- **`--onto PLATTE`** nennt eine leere Platte über ihren Pfad unter `/dev/disk/by-id/` oder `/dev/disk/by-uuid/`. Sie darf gar nichts halten (lösche sie vorher mit `wipefs -a`, wenn das, was sie hält, weg darf), muss Platz für die Daten haben und darf weder der Sicherungs-Datenträger noch die verlorene Platte sein. Ist die Wiederherstellung bestätigt, benennt die Appliance diese Platte als Datenträger und [zieht](#moving-an-appliance-onto-a-data-disk) die Daten auf sie um, mit eigener Gesundheitsprüfung, wie bei jedem Datenträger, der auf einer Appliance mit Daten auf der Systemplatte benannt wird. Soll sie verschlüsselt werden, gib ihren Schlüssel wie bei jedem Datenträger mit ([Verschlüsselung](#encryption)), bevor du beginnst.
- **Eine verschlüsselte verlorene Platte** braucht zusätzlich `--unencrypted`: Ihre Daten landen unverschlüsselt auf der Systemplatte und bleiben mit `--onto PLATTE` dort, bis die Aufbewahrungsfrist des Umzugs abgelaufen ist. Der gespeicherte Schlüssel der verlorenen Platte wird gelöscht, sobald die Wiederherstellung bestätigt ist; behalte eine eigene Kopie, falls du die Platte noch einmal lesen willst.
- **Nichts anderes darf** währenddessen **einen Datenträger benennen**: Ein Credential `kamerplanter.data-disk` würde die verlorene oder die neue Platte mitten in der Wiederherstellung wieder einrichten, deshalb lehnt der Befehl ab, bis es entfernt ist. `disks name` und `disks recovery export` werden abgelehnt, solange eine Wiederherstellung nicht abgeschlossen ist.

`disks status` zeigt die verlorene Platte (`past the lost data disk …`) und mit `--onto PLATTE`, wann diese Platte benannt ist und wie weit der Umzug ist; `kamerplanter-update status --json` zeigt `lostDisk` und `onto` in `dataRecovery`.

### Was du aufbewahrst, und was ohne es verloren ist

Bewahre dies außerhalb der Appliance auf, etwa in einem Passwort-Manager:

- **Die Wiederherstellungs-Passphrase.** Die Appliance speichert sie nicht, und niemand kann sie zurücksetzen. Vergisst du sie, lässt sich nichts mehr öffnen, was mit ihr verschlossen ist, und die Appliance steht da wie ohne Passphrase.
- **Den Schlüssel eines verschlüsselten Sicherungs-Datenträgers**, falls du einen [verschlüsselt](#encryption) hast. Die Appliance bewahrt diesen Schlüssel auf der Systemplatte auf; auf neuer Hardware öffnet sich der Sicherungs-Datenträger nur mit deiner eigenen Kopie davon.
- **Einen [Export](#exporting-a-recovery-file)**, getrennt von der Passphrase, und vor allem, wenn kein Sicherungs-Datenträger Wiederherstellungskopien hält. Exportiere nach jedem Update neu, damit er eine aktuelle Datenbank hält.

Ohne Wiederherstellungs-Passphrase oder ohne einen Sicherungs-Datenträger, der die [Wiederherstellungskopien](#recovery-copies-on-the-backup-disk) hält, oder einen außerhalb der Appliance aufbewahrten Export, nimmt ein verlorener Datenträger die Konfiguration, die Secrets und die Aufzeichnungen mit. Dir bleiben nur die Datenbank-Kopien vor Updates, und deren verschlüsselte Felder lassen sich ohne die Secrets nicht lesen.

## Ein älteres Release auf einem neueren Datenträger

Der Datenträger trägt eine Release-Markierung: das höchste Release, dessen Dienste auf ihm die Gesundheitsprüfung bestanden haben. Ein neueres Kamerplanter kann die Daten so migriert haben, dass ein älteres sie nicht lesen kann. Deshalb hält ein älteres Release, und jeder Entwicklungs-Build, die Dienste auf einem Datenträger angehalten, den ein neueres Release markiert hat. Eine Markierung, die sich nicht lesen lässt, lehnt jedes Release ab. Ein Rollback durch die Appliance ist davon nicht betroffen, denn er stellt die Markierung zusammen mit den Daten wieder her. Ein Rollback zu einem Release, das überhaupt keine Datenträger kennt, wird abgelehnt, solange ein Datenträger eingerichtet ist; siehe [Updates und Rollback](updates.md#returning-to-the-previous-release-yourself).

Die Meldung nennt beide Releases, auf der Konsole, in `systemctl status kamerplanter-update-guard.service` und in den letzten Ereignissen von `kamerplanter-update status`. Kehre zum neueren Release zurück oder stelle eine Sicherung von davor wieder her. Um das ältere Release trotzdem auf dem Datenträger zu betreiben, auf das Risiko von Daten hin, die das neuere migriert hat, führe als root aus:

```bash
kamerplanter-update allow-downgrade <disk release> <running release>
```

zum Beispiel `kamerplanter-update allow-downgrade 0.3.0 0.2.0`. Ein Entwicklungs-Build zeigt ein laufendes Release wie `dev`; übernimm beide Werte aus der Meldung. Im Terminal fragt das Kommando nach einer Bestätigung. Es gilt nur für dieses Paar von Releases, wird im Update-Protokoll festgehalten und startet die Dienste.

## Verschlüsselung { #encryption }

Ein Datenträger oder Sicherungs-Datenträger lässt sich beim Formatieren mit LUKS2 verschlüsseln. Gib einen Schlüssel für eine leere Platte mit, oder für eine, die mit `…_FORCE=1` formatiert wird. Eine unverschlüsselt eingerichtete Platte wird nachträglich nie verschlüsselt.

Der Schlüssel kommt von dir oder deinem Provisioner; die Appliance erzeugt nie einen, und in `kamerplanter.env`, die auf dem Datenträger liegt, gibt es keine Einstellung dafür. Gib ihn mit als:

- System-Credential `kamerplanter.data-disk-key` oder `kamerplanter.backup-disk-key`, oder
- Datei dieses Namens in `/var/lib/kamerplanter/disks/keys/`, im Besitz von root mit Modus 0600.

Übergib einen Schlüssel nie auf der Kernel-Kommandozeile (`systemd.set_credential=kamerplanter.data-disk-key:…`): Jeder Benutzer der Appliance kann die Kommandozeile lesen, und das Journal hält sie bei jedem Start fest. Die Appliance lehnt einen solchen Schlüssel ab, speichert ihn nicht und hält die Dienste angehalten, bis er von der Kommandozeile entfernt ist. Betrachte einen Schlüssel, der so übergeben wurde, als anderen bekannt.

Ein Schlüssel hat 32 bis 8192 Bytes und wird Byte für Byte übernommen, einschließlich eines abschließenden Zeilenumbruchs.

Ist die Platte eingerichtet, behält die Appliance den Schlüssel auf der Systemplatte in `/var/lib/kamerplanter/disks/keys/` (root, 0600, Verzeichnis 0700) und öffnet die Platte damit bei jedem Start. Die Kopien dieses Schlüssels, die sie bekommen hat, löscht sie: die Schlüsseldatei, das unverschlüsselte Credential in `/etc/credstore/` oder `/run/credstore/` und das verschlüsselte Credential in `/etc/credstore.encrypted/` oder `/run/credstore.encrypted/`, das sie zum Vergleich entschlüsselt. Eine Kopie, die einen anderen Schlüssel hält oder sich nicht entschlüsseln lässt, bleibt liegen, und das Journal sagt das; lösche sie selbst. Ein Credential aus der Firmware, etwa eine SMBIOS-Zeichenkette, kann sie nicht löschen; siehe [Verbleibende Risiken](#residual-risks). Der Schlüssel erscheint nie in einer Meldung, im Journal oder im Update-Protokoll. Ist die Platte nicht mehr eingerichtet, wird der gespeicherte Schlüssel gelöscht.

Die Appliance verschlüsselt mit `aes-xts-plain64` und einem 512-Bit-Schlüssel und vermerkt beides. Bei jedem Öffnen prüft sie, dass der Container noch so verschlüsselt; ein Container, der das nicht tut, etwa einer, der mit `cipher_null` vorbereitet wurde und die Daten unverschlüsselt ablegt, hält die Dienste angehalten wie eine fremde Platte.

Bewahre eine Kopie des Schlüssels außerhalb der Appliance auf: Ein neues System braucht ihn, um die Platte zu öffnen.

Die Dienste bleiben angehalten, wenn:

- ein Schlüssel für eine unverschlüsselt eingerichtete Platte mitgegeben wird; entferne den Schlüssel
- eine verschlüsselte Platte keinen Schlüssel hat oder keinen, der sie öffnet
- für eine Platte, die formatiert werden soll, zwei verschiedene Schlüssel mitgegeben werden
- ein Sicherungs-Datenträger ohne Schlüssel benannt wird, während der Datenträger verschlüsselt ist

Das Entsperren braucht Zeit: etwa 3 Sekunden auf 2 virtuellen CPUs, länger auf kleiner Hardware.

!!! warning "Wovor Verschlüsselung schützt"
    Ein Schlüssel auf der Systemplatte schützt gegen den Verlust des Datenträgers allein, nicht gegen den Verlust der ganzen Maschine. Mit einem verschlüsselten Datenträger wird ein Sicherungs-Datenträger nur verwendet, wenn er ebenfalls verschlüsselt ist; ein unverschlüsselter wird übergangen, und die Datenbank-Kopie geht an den nächsten Ort.

## Wohin die Datenbank-Kopie vor einem Update geht

Die Kopie geht auf den Sicherungs-Datenträger, sonst auf den Datenträger, sonst auf die Systemplatte. Fehlt ein Ort, ist er zu klein oder nicht verwendbar, nimmt der nächste die Kopie auf, und das Update-Protokoll nennt welchen und warum. Solange eine Wiederherstellungs-Passphrase gesetzt ist, bekommt eine Kopie auf dem Sicherungs-Datenträger eine [Wiederherstellungskopie](#recovery-copies-on-the-backup-disk) daneben, und die neueste dort bleibt erhalten, bis eine neuere angelegt wird. Siehe [Updates und Rollback](updates.md#where-the-backup-goes).

## Provisionierung { #provisioning }

Die Platten werden nie über Provisionierungsdaten von cloud-init benannt; für Einstellungen und Secrets aus cloud-init siehe [Provisionierung](../references/provisioning.md).

Ein Provisioner, etwa ein Terraform-Modul, übergibt diese Werte als systemd-Credentials, zum Beispiel als SMBIOS-Typ-11-Zeichenketten einer VM. Benenne die Platten über einen Pfad unter `/dev/disk/by-id/` oder `/dev/disk/by-uuid/`, der im Gast stabil ist:

| Credential | Wert |
|---|---|
| `kamerplanter.data-disk` | Pfad des Datenträgers |
| `kamerplanter.data-disk-force` | `1`, um einen Datenträger mit anderen Signaturen einmalig zu formatieren |
| `kamerplanter.data-disk-key` | Schlüssel des Datenträgers, 32 bis 8192 Bytes; macht eine leere Platte verschlüsselt |
| `kamerplanter.backup-disk` | Pfad des Sicherungs-Datenträgers |
| `kamerplanter.backup-disk-force` | `1`, um einen Sicherungs-Datenträger mit anderen Signaturen einmalig zu formatieren |
| `kamerplanter.backup-disk-key` | Schlüssel des Sicherungs-Datenträgers |

Unter QEMU erscheint ein Datenträger mit der Seriennummer `kpdata` als `/dev/disk/by-id/virtio-kpdata`:

```bash
-drive if=none,id=data,file=data.qcow2,format=qcow2 \
-device virtio-blk-pci,drive=data,serial=kpdata \
-smbios type=11,value=io.systemd.credential:kamerplanter.data-disk=/dev/disk/by-id/virtio-kpdata
```

Ein binärer Schlüssel geht base64-kodiert als `io.systemd.credential.binary:kamerplanter.data-disk-key=…` mit. Übergib einen Schlüssel nur so, als verschlüsseltes Credential oder als Datei; nie auf der Kernel-Kommandozeile.

## Eine Platte außer Dienst stellen { #retiring-a-disk }

Gelöschte Dateien können auf dem Medium lesbar bleiben, auch die Kopie auf der Systemplatte nach einem Umzug. Lösche eine Platte sicher oder zerstöre sie, bevor sie aus der Hand gegeben wird.

- **Sicherungs-Datenträger:** Führe als root aus:

    ```bash
    /usr/libexec/kamerplanter/disks retire backup
    ```

    Das hängt den Sicherungs-Datenträger aus (und schließt ihn, wenn er verschlüsselt ist), während die Dienste weiterlaufen, und löscht dann seine Benennung in `/var/lib/kamerplanter/disks/naming.env`, seinen Eintrag `/var/lib/kamerplanter/disks/backup.env`, seinen gespeicherten Schlüssel und die Einträge des Update-Werkzeugs zu den Sicherungen vor einem Update, die auf ihm liegen. Mit jedem dieser Einträge löscht er auch ein Verzeichnis gleichen Namens in `/var/lib/kamerplanter/update/backup/` auf der Systemplatte, eine ältere Kopie, die dann kein Eintrag mehr nennt: Eine Rückkehr zu dieser Version, auch durch ein älteres Release, würde sonst diese Kopie anstelle der Sicherung auf der Platte wiederherstellen. Die nächste Sicherung vor einem Update geht an den nächsten Ort, der sie aufnehmen darf (`kamerplanter-update status` zeigt, welcher). Die Platte selbst bleibt, wie sie ist, ihre [Wiederherstellungskopien](#recovery-copies-on-the-backup-disk) eingeschlossen, die sich mit deiner Wiederherstellungs-Passphrase öffnen; zieh sie ab oder lösche sie sicher, bevor sie aus der Hand gegeben wird. Sicherungen auf dieser Platte lassen sich nicht mehr wiederherstellen, und `kamerplanter-update rollback` zu einer Version, deren Sicherung auf ihr lag, wird danach abgelehnt.

    Der Befehl ändert nichts und sagt, warum, wenn:

    - die Einstellung `BACKUP_DISK` in deiner Datei oder ein Credential `kamerplanter.backup-disk` die Platte noch benennt: in einem Credential-Speicher, aus der Firmware oder vom Hypervisor, oder gesetzt durch `LoadCredential=` oder `SetCredential=` (auch ihre Formen `…Encrypted=`) in einem Drop-in oder einer Unit-Datei von `kamerplanter-backup-disk.service` oder `kamerplanter-data-disk.service`. Entferne diese Benennung zuerst (lösche das Drop-in; damit der Befehl es sieht, ist kein `daemon-reload` nötig), sonst richtet der nächste Start die Platte wieder ein;
    - ein Update noch nicht entschieden ist (`kamerplanter-update status`), da seine Rückkehr die Sicherung von davor wiederherstellen würde, oder eine andere Update-Aktion, die Sicherung vor einem Update oder ihre Gesundheitsprüfung läuft: Versuche es wieder, wenn sie fertig ist;
    - die Kopie einer Sicherung der Platte auf der Systemplatte kein eigenes Verzeichnis ist (ein symbolischer Link, eine Datei oder auf einem anderen Dateisystem): Durch sie hindurch löscht der Befehl nie, entferne sie also von Hand;
    - die Platte sich nicht aushängen lässt, weil etwas sie verwendet.

    Ist die Platte ausgehängt, lässt sich ihr verschlüsselter Container aber nicht schließen, sagt der Befehl das und bricht ab; bis du ihn erneut ausführst oder neu startest, behandelt das Update-Werkzeug den Sicherungs-Datenträger als fehlend. Bricht er später ab, nachdem er die Benennung gelöscht hat, sagt er das ebenfalls; führe ihn erneut aus, um ihn abzuschließen.

    **Schlüsselkopien, die er zurücklässt.** Kopien eines Schlüssels für den Sicherungs-Datenträger, die der Befehl nicht löschen kann oder darf, bleiben, wo sie sind, und er nennt jede mit ihrem Pfad (nie mit ihrem Inhalt): eine Schlüsseldatei `/var/lib/kamerplanter/disks/keys/kamerplanter.backup-disk-key` oder ein Credential `kamerplanter.backup-disk-key` in `/etc/credstore*/`, `/run/credstore*/` oder `/usr/local/lib/credstore*/`, die sich vom gespeicherten Schlüssel unterscheiden (es kann der Schlüssel sein, den du für die nächste Platte bereitgelegt hast), und ein Credential in `/run/credentials/@system/`, das aus der Firmware oder vom Hypervisor kommt und erst verschwindet, wenn die VM es nicht mehr übergibt. Ein leerer Sicherungs-Datenträger, den du als Nächstes benennst, wird mit einem solchen Schlüssel verschlüsselt. Lösche jede, die nicht für die nächste Platte gedacht ist. Kopien, die dem gespeicherten Schlüssel gleichen, wurden schon beim Einrichten der Platte gelöscht.

- **Datenträger:** Bringe die Daten zuerst auf die Systemplatte zurück, dann stelle die Platte außer Dienst:

    1. Stelle sicher, dass die Systemplatte Platz für die Daten und die Datenbank-Kopien vor Updates auf dem Datenträger hat, plus 10 % und 32 MiB; das Kommando zeigt beide Werte und lehnt ab, wenn es nicht passt.
    2. Entferne jede Benennung des Datenträgers außer der in `/var/lib/kamerplanter/disks/naming.env`: ein Credential `kamerplanter.data-disk` oder ein Drop-in, das eines setzt (das Kommando nennt jede und lehnt ab, bis sie weg ist).
    3. Führe als root aus:

        ```bash
        /usr/libexec/kamerplanter/disks move data system
        ```

        Von einem verschlüsselten Datenträger füge `--unencrypted` hinzu: Die Systemplatte wird von der Appliance nicht verschlüsselt, und die Option sagt, dass du die Daten dort haben willst. Das ist ein [Wechsel des Datenträgers](#switching-the-data-disk) auf die Systemplatte, mit seinen Prüfungen, seiner Übersicht und seinen Zuständen.
    4. Warte, bis `/usr/libexec/kamerplanter/disks status` den Wechsel als `verified` zeigt (`kamerplanter-update status` zeigt ihn ebenfalls). Die alte Platte trägt dann das Label `kp-data-former`, und kein Datenträger ist eingerichtet.
    5. Fahre herunter, entferne die Platte und lösche sie sicher oder zerstöre sie, bevor sie aus der Hand gegeben wird. Bis dahin wird sie nie wieder als Datenträger genommen.

    Lösche `/var/lib/kamerplanter/disks/data.env` nicht, solange deine Daten auf der Platte liegen: Ohne diese Datei verwendet die Appliance die Platte nicht mehr und startet mit dem, was die Systemplatte hält.

## Verbleibende Risiken { #residual-risks }

Die Appliance schließt, was sie kann, aber einige Risiken bleiben mit dem Entwurf oder mit der Hardware. Kenne sie, bevor du eine Platte und einen Schlüssel wählst.

**Eine unverschlüsselte Platte lässt sich gegen eine gefälschte tauschen.** Ein unverschlüsselter Datenträger oder Sicherungs-Datenträger wird nur an seinem Label und an der UUID seines Dateisystems erkannt. Beides sind einfache Werte, die jeder auf einen anderen Stick übertragen kann. Wer die Platte tauschen kann, während die Appliance aus ist, kann sie dazu bringen, seine eigene anzunehmen: Ein gefälschter Datenträger bringt dessen Secrets und Datenbank mit, und ein gefälschter Sicherungs-Datenträger erhält mit dem nächsten Update eine vollständige Kopie deiner Datenbank. Beim Prüfen und Einhängen einer solchen Platte liest der Kernel außerdem als root ein Dateisystem, das jemand anderes vorbereitet hat. Nur Verschlüsselung bindet eine Platte an dich, denn ein LUKS2-Container öffnet sich nur mit deinem Schlüssel. **Was zu tun ist:** [Verschlüssele](#encryption) jede Platte, die sich abziehen lässt oder das Gelände verlassen kann, und stelle die Maschine so auf, dass andere nicht an ihre Anschlüsse kommen.

**Ein Schlüssel aus der Firmware bleibt lesbar.** Ein Schlüssel, der als SMBIOS-Typ-11-Credential übergeben wird, bleibt für root lesbar, solange die Appliance läuft, in den Firmware-Tabellen unter `/sys/firmware/dmi/` und in den System-Credentials unter `/run/credentials/`. Er liegt außerdem im Klartext in der VM-Konfiguration des Hypervisors und in den Dateien des Provisioners, etwa einer Terraform-Konfiguration und ihrem State. Keine dieser Kopien kann die Appliance löschen. **Was zu tun ist:** Beschränke, wer die VM-Konfiguration und den State des Provisioners lesen kann, und entferne das Credential aus der VM, sobald die Platte eingerichtet ist; die Appliance behält ihre eigene Kopie auf der Systemplatte.

**Gelöschte Schlüssel und Kopien können auf Flash-Speicher bleiben.** Die Appliance überschreibt den gespeicherten Schlüssel, die mitgegebenen Kopien davon sowie die Secrets und Aufzeichnungen der Kopie umgezogener Daten auf der Systemplatte, bevor sie sie löscht; den Rest dieser Kopie, die Datenbanken, löscht sie nur. Auf einer SSD, einem USB-Stick oder einem Copy-on-Write-Dateisystem können die alten Blöcke trotzdem lesbar bleiben, weil das Medium an anderer Stelle schreibt und die alten Blöcke erst später freigibt. **Was zu tun ist:** Folge [Eine Platte außer Dienst stellen](#retiring-a-disk); lösche ein Medium sicher oder zerstöre es, bevor es aus der Hand gegeben wird, die Systemplatte eingeschlossen.

**Eine alte Kopie der verschlüsselten Platte wird angenommen.** LUKS2, wie die Appliance es einrichtet, verschlüsselt, erkennt aber nicht, wenn der Inhalt als Ganzes ersetzt wird. Wer mit Zugang zur Hardware die verschlüsselte Platte früher kopiert hat, kann diese Kopie zurückschreiben. Sie öffnet sich mit dem gespeicherten Schlüssel, unter derselben UUID, und die Appliance verwendet die ältere Datenbank, die älteren Secrets und die ältere Release-Markierung darauf. **Was zu tun ist:** Halte die Maschine und ihre Platten unter Verschluss, und prüfe die Daten, nachdem die Appliance aus deinen Händen war.

**Eine Platte wird an einer Datei auf ihr erkannt.** Ob eine Platte das Ziel des letzten, nie abgeschlossenen Umzugs dieser Appliance ist, liest die Appliance aus der `move-id` darauf. Eine Platte, die ein solches Ziel war und danach anderswo verwendet wurde, ohne formatiert zu werden, behält diese Datei und wird geleert, wenn du sie hier erneut benennst. Auf einer unverschlüsselten Platte kann jeder, der beide IDs kennt, die Datei schreiben. Geht `/var/lib/kamerplanter/disks/appliance-id` verloren, gilt jedes frühere Ziel als das einer anderen Appliance, und nur das Erzwingen leert es. **Was zu tun ist:** Prüfe, was eine Platte hält, bevor du sie nach einem gescheiterten Umzug erneut benennst; formatiere eine Platte, bevor du sie anderswo verwendest.

**Wer die Systemplatte hat, kann eine Wiederherstellungskopie fälschen.** Eine Wiederherstellungskopie ist an einen öffentlichen Schlüssel verschlüsselt, und die Appliance hält diesen Schlüssel mit dem verschlossenen privaten Schlüssel auf der Systemplatte; age weist nicht nach, wer eine Datei geschrieben hat. Wer die Systemplatte lesen kann, kann eine Datei schreiben, die sich mit deiner Passphrase öffnet und seine eigene Konfiguration und seine Secrets hält. **Was zu tun ist:** Stelle nur aus Kopien auf einem Sicherungs-Datenträger und aus Exporten wieder her, die du sicher verwahrt hast, und sieh dir an, was eine Kopie hält, bevor du sie verwendest. `disks recovery verify` zeigt, dass eine Datei vollständig ist und sich mit deiner Passphrase öffnet, nicht, wer sie geschrieben hat.

**Ein Export hält alles.** Ein Export hält die Secrets und eine ganze Datenbank, verschlossen nur mit der Passphrase. **Was zu tun ist:** Bewahre ihn getrennt von der Passphrase auf, wo nur du ihn erreichst, und lösche einen Export, den du nicht mehr brauchst.

**Sicherungs-Datenträger und Passphrase zusammen öffnen die Secrets.** Wer den Sicherungs-Datenträger hat und deine Passphrase erfährt oder errät, kann die Konfiguration und die Secrets in seinen Kopien lesen. Der Verschluss macht das Durchprobieren von Passphrasen langsam, aber eine kurze oder verbreitete Passphrase lässt sich trotzdem erraten. **Was zu tun ist:** Nimm eine lange Passphrase aus mehreren Wörtern, die du nirgends sonst verwendest, und [verschlüssele](#encryption) einen Sicherungs-Datenträger, der das Gelände verlassen kann.

**Eine vergessene Passphrase lässt sich nicht wiederherstellen.** Nichts auf der Appliance oder dem Sicherungs-Datenträger öffnet eine Kopie ohne sie. **Was zu tun ist:** Bewahre sie außerhalb der Appliance auf, etwa in einem Passwort-Manager. Ist sie verloren, [ändere sie ohne die aktuelle](#changing-the-passphrase): Die alten Kopien werden gelöscht und neue unter einem neuen Schlüssel geschrieben.

**Der Schlüssel liegt auf der Systemplatte.** Die Appliance hält den Schlüssel einer verschlüsselten Platte im Klartext auf der Systemplatte und bindet ihn nicht an das TPM; wer die ganze Maschine hat, oder die Systemplatte und den Datenträger, kann den Datenträger öffnen. Siehe [Wovor Verschlüsselung schützt](#encryption). **Was zu tun ist:** Betrachte die Systemplatte als Trägerin des Schlüssels; bewahre deine eigene Kopie des Schlüssels außerhalb der Appliance auf, und schütze die Maschine als Ganzes.
