#!/usr/bin/env bash
# Measures, and does not judge, what backup_checksums full
# (image/rootfs/usr/lib/kamerplanter/env.sh) costs on a large tree (#99, item
# 4): a rollback computes it twice while the services are held, on the backup
# and on the restored copy (backup_problem and restore_data in
# image/rootfs/usr/bin/kamerplanter-update).
#
# The tree is synthetic: files in directories of 100, mostly a few bytes, one
# in a hundred 64 KiB and one in a thousand 4 MiB; every fiftieth directory
# once more as hard links (cp -al, its symbolic link too); an extended
# attribute on every directory but those copies and on every tenth file; a
# symbolic link in every tenth directory. The
# records the function builds in bash are one per file content, path,
# attribute and hard link, so their number, not the bytes, is what the tree
# scales. It is measured at 20000 files, then grown to 100000 and measured
# again, but only when the first measurements let the second ones finish in
# about 90 seconds (taken as linear; the time to grow the tree is not
# counted): a slow runner reports the smaller tree instead of holding the
# unit job. How many files the ArangoDB volume of a device holds
# is not measured here; RocksDB keeps its data in large files, so 100000 is
# meant as more than a device has.
#
# Prints, per size, the time of backup_checksums full and legacy, of the
# commands full runs besides its loops (the content: find | sort | xargs
# sha256sum; the find of the metadata; getfattr), and the remainder: the
# records built in bash, their sort and their hash. The page cache is warm:
# on a device, reading the data adds to the content part. No time is
# asserted; it fails only when backup_checksums fails or prints no digest. On
# GitHub the table goes to the step summary of the unit-tests job as well.
#
# Usage: tests/unit/checksum-timing.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)
# shellcheck source=image/rootfs/usr/lib/kamerplanter/env.sh
. "$root/image/rootfs/usr/lib/kamerplanter/env.sh"
# shellcheck source=tests/unit/lib/search.sh
. "$root/tests/unit/lib/search.sh"

command -v getfattr >/dev/null || { echo "FAIL  getfattr is missing (attr): backup_checksums full needs it"; exit 1; }
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/checksum-timing.XXXXXX") || exit 1
trap 'rm -rf -- "$work"' EXIT
tree=$work/arangodb_data
mkdir -p -- "$tree" || exit 1

files=0 dirs=0 hardlinked=0 attrs=0 symlinks=0 xattrs=yes

# grow TO: adds files to the tree until it holds TO (a multiple of 100).
grow() {
    local i d dir dump=$work/attrs.dump n=0
    : >"$dump" || return 1
    for ((i = files; i < $1; i++)); do
        d=$((i / 100))
        dir=$tree/d$d
        if ((i % 100 == 0)); then
            mkdir -- "$dir" || return 1
            dirs=$((dirs + 1))
            printf '# file: d%s\nuser.kamerplanter.timing="dir %s"\n\n' "$d" "$d" >>"$dump" || return 1
            n=$((n + 1))
            if ((d % 10 == 0)); then
                ln -s "f$i" "$dir/current" || return 1
                symlinks=$((symlinks + 1))
            fi
        fi
        if ((i % 1000 == 0)); then
            head -c 4194304 /dev/zero >"$dir/f$i" || return 1
        elif ((i % 100 == 0)); then
            head -c 65536 /dev/zero >"$dir/f$i" || return 1
        else
            printf 'file %s\n' "$i" >"$dir/f$i" || return 1
        fi
        if ((i % 10 == 0)); then
            printf '# file: d%s/f%s\nuser.kamerplanter.timing="file %s"\n\n' "$d" "$i" "$i" >>"$dump" || return 1
            n=$((n + 1))
        fi
        if ((i % 100 == 99 && d % 50 == 0)); then
            cp -al -- "$dir" "$tree/d$d.links" || return 1
            hardlinked=$((hardlinked + 100))
        fi
    done
    files=$1
    # One process for all attributes; the hard links share them.
    if [ "$xattrs" = yes ]; then
        if (cd -- "$tree" && setfattr --restore="$dump") 2>"$work/setfattr.err"; then
            attrs=$((attrs + n))
        else
            xattrs="no ($(head -n1 "$work/setfattr.err"))"
        fi
    fi
}

now_us() { local t=${EPOCHREALTIME/[.,]/}; printf '%s' "$((10#$t))"; }

# timed VAR OUT COMMAND...: runs COMMAND in the tree with its output in OUT and
# sets VAR to the microseconds it took; returns its status.
timed() {
    local var=$1 out=$2 start rc
    shift 2
    start=$(now_us)
    (cd -- "$tree" && "$@") >"$out"
    rc=$?
    printf -v "$var" '%s' "$(($(now_us) - start))"
    return "$rc"
}

# What backup_checksums full runs besides its loops, with its arguments for
# ROOT and ".", and its order (LC_ALL=C).
content() { find . -mindepth 1 -type f -print0 | LC_ALL=C sort -z | xargs -0r sha256sum --; }
metadata() { find . -mindepth 1 -printf '%y %m %U:%G %D:%i %n\0%p\0%l\0'; }
attributes() { find . -mindepth 1 -print0 | xargs -0r getfattr -h -d -m - -e hex --; }

secs() {
    local v=$1 sign=''
    if ((v < 0)); then sign=- v=$((-v)); fi
    printf '%s%d.%03d s' "$sign" $((v / 1000000)) $((v / 1000 % 1000))
}
share() { if (($2 > 0)); then printf '%d %%' $(($1 * 100 / $2)); else printf -- '-'; fi; }

summary() { [ -z "${GITHUB_STEP_SUMMARY-}" ] || printf '%s\n' "$@" >>"$GITHUB_STEP_SUMMARY"; }
summary "### backup_checksums full (#99, item 4)" "" \
    "| files | paths | attributes | MiB | full | legacy | content (sha256sum) | metadata find | getfattr | remainder (bash records, sort, hash) | outside sha256sum | a rollback (twice) |" \
    "| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |"

last_full=0 last_all=0
# measure: times the tree as it is and prints the result.
measure() {
    local t_full t_legacy t_content t_meta t_attrs rest mib paths
    if ! timed t_full "$work/full" backup_checksums full "$tree" . || ! [[ $(<"$work/full") =~ ^[0-9a-f]{64}$ ]]; then
        echo "FAIL  backup_checksums full on $files files: $(head -c 200 "$work/full")"
        return 1
    fi
    if ! timed t_legacy "$work/legacy" backup_checksums legacy "$tree" . || ! [[ $(<"$work/legacy") =~ ^[0-9a-f]{64}$ ]]; then
        echo "FAIL  backup_checksums legacy on $files files: $(head -c 200 "$work/legacy")"
        return 1
    fi
    timed t_content /dev/null content || { echo "FAIL  the content alone on $files files"; return 1; }
    timed t_meta /dev/null metadata || { echo "FAIL  the metadata find alone on $files files"; return 1; }
    timed t_attrs /dev/null attributes || { echo "FAIL  getfattr alone on $files files"; return 1; }
    last_full=$t_full last_all=$((t_full + t_legacy + t_content + t_meta + t_attrs))
    rest=$((t_full - t_legacy - t_meta - t_attrs))
    paths=$(search_count "$tree" -mindepth 1) || { echo "FAIL  the paths of $tree could not be counted: $paths"; return 1; }
    mib=$(du -s --apparent-size --block-size=1M -- "$tree" | cut -f1)
    printf 'timing  %s files, %s paths (%s directories, %s hard links, %s symbolic links), %s attributes, %s MiB\n' \
        "$files" "$paths" "$dirs" "$hardlinked" "$symlinks" "$attrs" "$mib"
    printf 'timing    backup_checksums full     %s\n' "$(secs "$t_full")"
    printf 'timing    backup_checksums legacy   %s\n' "$(secs "$t_legacy")"
    printf 'timing    content (sha256sum)       %s  (%s of full)\n' "$(secs "$t_content")" "$(share "$t_content" "$t_full")"
    printf 'timing    metadata find             %s\n' "$(secs "$t_meta")"
    printf 'timing    getfattr                  %s\n' "$(secs "$t_attrs")"
    printf 'timing    remainder: full - legacy - metadata - getfattr = %s  (%s of full)\n' "$(secs "$rest")" "$(share "$rest" "$t_full")"
    printf 'timing    outside the sha256sum of the content: %s; a rollback computes full twice: %s\n' \
        "$(share $((t_full - t_content)) "$t_full")" "$(secs $((2 * t_full)))"
    summary "| $files | $paths | $attrs | $mib | $(secs "$t_full") | $(secs "$t_legacy") | $(secs "$t_content") | $(secs "$t_meta") | $(secs "$t_attrs") | $(secs "$rest") ($(share "$rest" "$t_full")) | $(share $((t_full - t_content)) "$t_full") | $(secs $((2 * t_full))) |"
}

grow 20000 || { echo "FAIL  the tree of 20000 files could not be made"; exit 1; }
[ "$xattrs" = yes ] || echo "timing  extended attributes could not be set here: $xattrs; measured without them"
measure || exit 1
# The second tree has five times the files; 90 seconds is what its five
# measurements may take.
if ((last_all * 5 <= 90000000)); then
    grow 100000 || { echo "FAIL  the tree of 100000 files could not be made"; exit 1; }
    measure || exit 1
else
    echo "timing  100000 files not measured: the measurements took $(secs "$last_all") on 20000 (full $(secs "$last_full")), about $(secs $((last_all * 5))) expected"
    summary "" "100000 files not measured: the measurements took $(secs "$last_all") on 20000 (full $(secs "$last_full")), about $(secs $((last_all * 5))) expected."
fi
[ "$xattrs" = yes ] || summary "" "Extended attributes could not be set on the runner: $xattrs."
echo "all checks passed"
