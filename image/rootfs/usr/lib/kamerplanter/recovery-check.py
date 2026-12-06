# Checks the payload of a recovery file as it streams past, for
# `disks recovery verify` (spec/distribution-requirements/ E20a; called
# through recovery_check in /usr/lib/kamerplanter/env.sh):
#
#   age -d -i IDENTITY | python3 -I /usr/lib/kamerplanter/recovery-check.py SUM:MEMBER=PATH...
#
# Standard input is the decrypted payload, a tar stream. Nothing of it is
# written anywhere: each file's content is hashed as it passes and dropped.
# Each argument maps the top-level member MEMBER (etc, pinned, backup) to
# PATH, the name backup_checksums in env.sh gives that tree ("./kamerplanter",
# "./pinned", or "." for the content of a backup without the directory
# itself), and names the checksum SUM it counts into (config, backup). The
# first member must be manifest.env, a regular file of at most 64 KiB; every
# other member must be MEMBER or lie below one, its name relative, without
# "." or ".." components, and without a backslash, a line feed or a carriage
# return, which the checksum would escape.
#
# For each SUM it computes the legacy checksum of backup_checksums
# (spec/update-and-rollback/ D10) byte for byte as find, sort and sha256sum
# give it: every member as "TYPE MODE UID:GID PATH -> LINK", the lines
# sorted, then "SHA256  PATH" of every file (a hard link counted as the file
# it links to), sorted by PATH for each MEMBER in the order of the
# arguments, all of it hashed with SHA-256.
#
# Prints, on standard output:
#   M <line>                 each line of manifest.env
#   SUM <sum> <hex>          the checksum of each SUM, in the order named
#   FILES <sum> <n> <bytes>  the files counted into it, and their bytes
# and exits 0; or, as soon as something does not hold, PROBLEM <why> (a name
# in it with every character outside printable ASCII shown as ?) and exits 1.
# Reads its input to the end in any case, so that age authenticates the
# whole stream. Exits 2 on wrong arguments.
import hashlib
import sys
import tarfile

MANIFEST = "manifest.env"
MANIFEST_MAX = 65536
CHUNK = 1 << 20
# What sha256sum would escape in a name, and so the checksum cannot hold.
UNSAFE = ("\\", "\n", "\r")


def shown(name):
    """NAME for a message: printable ASCII only, at most 200 characters."""
    text = "".join(c if " " <= c <= "~" else "?" for c in name)
    return text if len(text) <= 200 else text[:200] + "..."


def drain():
    """Reads standard input to its end, so that the writer, age, sees all of
    it consumed and checks the authentication of the last chunk too."""
    try:
        while sys.stdin.buffer.read(CHUNK):
            pass
    except OSError:
        pass


def problem(why):
    drain()
    sys.stdout.buffer.write(("PROBLEM %s\n" % why).encode("ascii", "replace"))
    sys.stdout.buffer.flush()
    sys.exit(1)


def arguments(argv):
    """[(sum, member, path)] from SUM:MEMBER=PATH; exits 2 when one is not."""
    groups = []
    for arg in argv:
        name, colon, rest = arg.partition(":")
        member, equals, path = rest.partition("=")
        if not (colon and equals and name and member and path) or "/" in member or "/" in name:
            sys.stderr.write("recovery-check: usage: recovery-check.py SUM:MEMBER=PATH...\n")
            sys.exit(2)
        groups.append((name, member, path))
    if not groups:
        sys.stderr.write("recovery-check: usage: recovery-check.py SUM:MEMBER=PATH...\n")
        sys.exit(2)
    return groups


def where(name, groups):
    """(index of the group, path as backup_checksums names it) for the
    member NAME; (index, None) for the directory of a "." group itself,
    which the checksum does not count; None outside every group."""
    for index, (_, member, path) in enumerate(groups):
        if name == member:
            return index, (None if path == "." else path)
        if name.startswith(member + "/"):
            rest = name[len(member) + 1:]
            return index, ("./" + rest if path == "." else path + "/" + rest)
    return None


def checked_name(raw):
    """The member name without a trailing slash; a PROBLEM when it is not
    one the check takes."""
    name = raw.rstrip("/")
    if not name or raw.startswith("/"):
        problem("a member has an absolute or empty name: %s" % shown(raw))
    if any(c in name for c in UNSAFE):
        problem("a member's name holds a character the checksum cannot hold: %s" % shown(raw))
    if any(part in ("", ".", "..") for part in name.split("/")):
        problem("a member's name holds an empty, . or .. component: %s" % shown(raw))
    return name


def encoded(text):
    return text.encode("utf-8", "surrogateescape")


def main():
    groups = arguments(sys.argv[1:])
    lines = {}
    sums = [[] for _ in groups]
    counts = {}
    for name, _, _ in groups:
        lines.setdefault(name, [])
        counts.setdefault(name, [0, 0])
    digests = {}
    first = True
    try:
        archive = tarfile.open(fileobj=sys.stdin.buffer, mode="r|", encoding="utf-8", errors="surrogateescape")
        for info in archive:
            name = checked_name(info.name)
            if first:
                first = False
                if name != MANIFEST or not info.isreg() or info.size > MANIFEST_MAX:
                    problem("its first member is not %s of at most %d bytes" % (MANIFEST, MANIFEST_MAX))
                data = archive.extractfile(info).read()
                if data.endswith(b"\n"):
                    data = data[:-1]
                out = sys.stdout.buffer
                for line in data.split(b"\n"):
                    out.write(b"M " + line + b"\n")
                continue
            if name == MANIFEST:
                problem("it holds %s twice" % MANIFEST)
            found = where(name, groups)
            if found is None:
                problem("it holds a member its kind does not: %s" % shown(name))
            index, path = found
            sum_name = groups[index][0]
            if info.isreg():
                kind = "f"
                digest = hashlib.sha256()
                size = 0
                stream = archive.extractfile(info)
                while True:
                    chunk = stream.read(CHUNK)
                    if not chunk:
                        break
                    digest.update(chunk)
                    size += len(chunk)
                if size != info.size:
                    problem("the content of a member is cut short: %s" % shown(name))
                hexdigest = digest.hexdigest()
                digests[name] = hexdigest
                counts[sum_name][1] += size
            elif info.islnk():
                kind = "f"
                target = info.linkname.rstrip("/")
                if target not in digests:
                    problem("a hard link points to no file before it: %s" % shown(name))
                hexdigest = digests[target]
                digests[name] = hexdigest
            elif info.isdir():
                kind = "d"
            elif info.issym():
                kind = "l"
            elif info.ischr():
                kind = "c"
            elif info.isblk():
                kind = "b"
            elif info.isfifo():
                kind = "p"
            else:
                problem("a member is of a type the checksum does not know: %s" % shown(name))
            if path is None:
                continue
            if any(c in info.linkname for c in UNSAFE):
                problem("a link target holds a character the checksum cannot hold: %s" % shown(name))
            link = info.linkname if kind == "l" else ""
            lines[sum_name].append(b"%s %o %d:%d %s -> %s" % (
                kind.encode(), info.mode & 0o7777, info.uid, info.gid, encoded(path), encoded(link)))
            if kind == "f":
                sums[index].append((encoded(path), hexdigest))
                counts[sum_name][0] += 1
    except (tarfile.TarError, EOFError, OSError, UnicodeError):
        problem("its tar stream is damaged or cut short")
    if first:
        problem("its tar stream is empty")
    drain()
    out = sys.stdout.buffer
    for name in lines:
        digest = hashlib.sha256()
        # find's lines, sorted as sort does in the C locale: by their bytes.
        for line in sorted(lines[name]):
            digest.update(line + b"\n")
        for index, (sum_name, _, _) in enumerate(groups):
            if sum_name != name:
                continue
            # sha256sum's lines, the names sorted as sort -z does.
            for path, hexdigest in sorted(sums[index]):
                digest.update(hexdigest.encode() + b"  " + path + b"\n")
        out.write(("SUM %s %s\n" % (name, digest.hexdigest())).encode("ascii", "replace"))
        out.write(("FILES %s %d %d\n" % (name, counts[name][0], counts[name][1])).encode("ascii", "replace"))
    out.flush()


if __name__ == "__main__":
    main()
