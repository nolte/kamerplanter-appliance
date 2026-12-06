#!/usr/bin/env bash
# Checks .github/scripts/verify-release-assets.sh, which release-publish.yml
# runs before it attaches freshly built files and before it reuses files a
# draft already carries (#113): it verifies the system image, and every disk
# image and SHA256SUMS by their cosign signature, against the exact identity
# in release-signer-identity.txt, passes every file after `--`, checks
# SHA256SUMS last, and fails on the first check that fails. It also checks
# that the identity file is the one source of the signer identity (#2): it
# names release-publish.yml and the branch that workflow is dispatched on, and
# the verification pages include it instead of repeating it. cosign and gh are
# stubs that log their arguments and fail on request; sha256sum is the real
# one. Needs no network, no token and no release.
#
# Usage: tests/unit/release-assets.sh
set -uo pipefail

root=$(cd "$(dirname "$0")/../.." && pwd)

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The script reads the identity file next to it; a copy of it beside a test
# identity keeps the cases below independent of the real one.
mkdir -p "$work/scripts"
cp "$root/.github/scripts/verify-release-assets.sh" "$work/scripts/"
script=$work/scripts/verify-release-assets.sh

failures=0
expect() {  # expect NAME EXPECTED ACTUAL
    if [ "$2" = "$3" ]; then
        printf 'ok    %s\n' "$1"
    else
        printf 'FAIL  %s\n      expected: %s\n      actual:   %s\n' "$1" "$2" "$3"
        failures=$((failures + 1))
    fi
}
has() { case $2 in *"$1"*) echo yes ;; *) echo no ;; esac; }  # has NEEDLE HAYSTACK

repo=example/appliance
identity="https://github.com/$repo/.github/workflows/release-publish.yml@refs/heads/develop"
issuer=https://token.actions.githubusercontent.com
printf '%s\n' "$identity" >"$work/scripts/release-signer-identity.txt"
image="ghcr.io/$repo@sha256:$(printf '0%.0s' {1..64})"

# --- the stubs: one line per call in $STUB_LOG; a call exits 1 when
# $STUB_FAIL is the tool's name with its first or its last argument ---
mkdir -p "$work/bin"
for tool in cosign gh; do
    cat >"$work/bin/$tool" <<EOF
#!/usr/bin/env bash
printf '%s' "$tool" >>"\$STUB_LOG"
printf ' %s' "\$@" >>"\$STUB_LOG"
printf '\n' >>"\$STUB_LOG"
if [ "$tool \$1" = "\${STUB_FAIL-}" ] || [ "$tool \${!#}" = "\${STUB_FAIL-}" ]; then
    exit 1
fi
EOF
    chmod 0755 "$work/bin/$tool"
done

# new_release DIR FILE...: DIR holds the disk images FILE..., each with a
# bundle, and SHA256SUMS over them with its bundle.
new_release() {
    local dir=$1 file
    shift
    mkdir -p "$dir"
    for file in "$@"; do
        printf 'disk %s\n' "$file" >"$dir/$file"
        : >"$dir/$file.sigstore.json"
    done
    (cd "$dir" && { [ $# -eq 0 ] || sha256sum -- "$@"; } >SHA256SUMS)
    : >"$dir/SHA256SUMS.sigstore.json"
}

# run DIR [ARG...]: runs the script in DIR; sets status, out and log.
run() {
    local dir=$1
    shift
    export STUB_LOG=$work/log
    : >"$STUB_LOG"
    out=$(cd "$dir" && STUB_FAIL=${STUB_FAIL-} PATH="$work/bin:$PATH" \
        bash "$script" "$@" 2>&1)
    status=$?
    log=$(cat "$STUB_LOG")
}

# --- a complete release verifies ---
new_release "$work/good" kamerplanter-appliance-v1.0.0-x86_64.raw.xz
run "$work/good" "$image"
expect "a complete release verifies" 0 "$status"
expect "the system image is verified against the exact identity" yes \
    "$(has "cosign verify --certificate-identity $identity --certificate-oidc-issuer $issuer -- $image" "$log")"
for file in kamerplanter-appliance-v1.0.0-x86_64.raw.xz SHA256SUMS; do
    expect "$file: its signature bundle is verified, the file after --" yes \
        "$(has "cosign verify-blob --bundle $file.sigstore.json --certificate-identity $identity --certificate-oidc-issuer $issuer -- $file" "$log")"
done
# One Sigstore mechanism (#2): the cosign bundles, no GitHub attestation.
expect "no GitHub attestation is looked at" no "$(has "gh " "$log")"
expect "the checksums are checked" yes "$(has ": OK" "$out")"

# --- a file whose name starts with a dash is a file, not an option ---
new_release "$work/dash" -n.raw.xz
run "$work/dash" "$image"
expect "a disk image named -n.raw.xz verifies" 0 "$status"
expect "-n.raw.xz is passed after --" yes "$(has "-- -n.raw.xz" "$log")"

# --- every failing check fails the run, before the checksums are trusted ---
STUB_FAIL="cosign verify" run "$work/good" "$image"
expect "a system image without this workflow's signature fails" 1 "$status"
expect "  and nothing else is verified after it" 1 "$(grep -c . <<<"$log")"

STUB_FAIL="cosign kamerplanter-appliance-v1.0.0-x86_64.raw.xz" run "$work/good" "$image"
expect "a disk image whose signature does not verify fails" 1 "$status"
expect "  and SHA256SUMS is not looked at" no "$(has "SHA256SUMS.sigstore.json" "$log")"

new_release "$work/unsigned" a.raw.xz
STUB_FAIL="cosign SHA256SUMS" run "$work/unsigned" "$image"
expect "SHA256SUMS whose signature does not verify fails" 1 "$status"
expect "  and the checksums are not checked" no "$(has ": OK" "$out")"

# --- the checksums are checked against the files ---
new_release "$work/changed" a.raw.xz b.raw.xz
printf 'changed\n' >"$work/changed/b.raw.xz"
run "$work/changed" "$image"
expect "a disk image that differs from SHA256SUMS fails" 1 "$status"
expect "  and names the file" yes "$(has "b.raw.xz: FAILED" "$out")"

# --- what is not a release ---
new_release "$work/empty"
run "$work/empty" "$image"
expect "a directory without a disk image fails" 1 "$status"
expect "  and says so" yes "$(has "no disk image" "$out")"

run "$work/good"
expect "a call without the system image reference is refused" 2 "$status"

# --- the identity file ---
for bad in '' "$identity"$'\n'"$identity" "https://github.com/$repo/.github/workflows/release-publish.yml" \
    "$identity extra" "https://example.com/$repo/.github/workflows/release-publish.yml@refs/heads/develop"; do
    printf '%s\n' "$bad" >"$work/scripts/release-signer-identity.txt"
    run "$work/good" "$image"
    expect "an identity file holding $(printf '%q' "$bad") is refused" 1 "$status"
    expect "  before anything is verified" "" "$log"
done
rm "$work/scripts/release-signer-identity.txt"
run "$work/good" "$image"
expect "a missing identity file is refused" 1 "$status"
expect "  before anything is verified" "" "$log"
printf '%s\n' "$identity" >"$work/scripts/release-signer-identity.txt"

# --- the real identity file is the one source of the signer identity ---
real=$(cat "$root/.github/scripts/release-signer-identity.txt")
workflow=${real#https://github.com/*/*/}
workflow=${workflow%@*}
branch=${real##*@}
expect "the identity names the release workflow" .github/workflows/release-publish.yml "$workflow"
expect "  which exists" yes "$([ -f "$root/$workflow" ] && echo yes || echo no)"
expect "  and is dispatched on the identity's branch" yes \
    "$(grep -Fq "[ \"\$REF\" != $branch ]" "$root/$workflow" && echo yes || echo no)"
for lang in en de; do
    page=$root/docs/$lang/references/verify.md
    expect "docs/$lang/references/verify.md does not repeat the identity" 0 "$(grep -cF -- "$real" "$page")"
    expect "  but includes the identity file" yes \
        "$(grep -Fq -- '{% include "../../../.github/scripts/release-signer-identity.txt" trailing-newlines=false %}' "$page" && echo yes || echo no)"
    expect "  and no GitHub attestation" 0 "$(grep -c 'gh attestation' "$page")"
done

if [ "$failures" -gt 0 ]; then
    echo "$failures check(s) failed"
    exit 1
fi
echo "all checks passed"
