#!/usr/bin/env bash
# Verifies the files of a release in the current directory the way a user
# does (docs/en/references/verify.md), against the identity of this
# repository's release workflow on develop: SHA256SUMS against its files, the
# keyless cosign signature of the disk images and of SHA256SUMS, and the
# keyless signature of the system image.
#
# release-publish.yml calls it before it attaches freshly built files and
# before it reuses files a draft already carries, so both paths pass the same
# checks.
#
# The signer identity comes from release-signer-identity.txt next to this
# script, the one place it is kept (#2): docs/{en,de}/references/verify.md
# include the same file. Every check pins the signer to that exact identity
# with --certificate-identity, which compares the certificate's whole
# SubjectAlternativeName (workflow path and ref), and to GitHub's token
# issuer. File arguments follow `--`, so a file name cannot be read as an
# option.
#
# Usage: verify-release-assets.sh <system-image-ref@sha256:digest>
# tests/unit/release-assets.sh runs it on every pull request, with cosign
# replaced by a stub.
set -euo pipefail

if [ $# -ne 1 ]; then
  echo "usage: $0 <system-image-ref>" >&2
  exit 2
fi
image_ref=$1

identity_file=$(dirname -- "${BASH_SOURCE[0]}")/release-signer-identity.txt
identity=$(cat -- "$identity_file") || { echo "::error::cannot read $identity_file"; exit 1; }
if [[ ! $identity =~ ^https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/\.github/workflows/[A-Za-z0-9_.-]+\.ya?ml@refs/heads/[A-Za-z0-9_./-]+$ ]]; then
  printf '::error::%s does not hold one workflow identity: %q\n' "$identity_file" "$identity"
  exit 1
fi
issuer=https://token.actions.githubusercontent.com

cosign verify --certificate-identity "$identity" \
  --certificate-oidc-issuer "$issuer" -- "$image_ref" >/dev/null
shopt -s nullglob
disks=(*.raw.xz)
if [ ${#disks[@]} -eq 0 ]; then
  echo "::error::no disk image (*.raw.xz) in $PWD"
  exit 1
fi
for file in "${disks[@]}" SHA256SUMS; do
  cosign verify-blob --bundle "$file.sigstore.json" \
    --certificate-identity "$identity" \
    --certificate-oidc-issuer "$issuer" \
    -- "$file"
done
# Only now that SHA256SUMS is known to be this workflow's own.
sha256sum --check -- SHA256SUMS
