#!/bin/sh
# passwall-sentinel - Local release builder (no GitHub Actions needed)
#
#   sh scripts/release.sh
#
# Builds passwall-sentinel-<VERSION>.tar.gz from the v<VERSION> tag plus its
# .sha256, then publishes a GitHub Release with both assets via `gh`.
# No billing/payment method is involved: this runs entirely on your machine
# and only needs an authenticated `gh` (or push the tag yourself and upload
# the two files on the Releases page).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

VERSION=$(tr -d '[:space:]' < VERSION)
TAG="v${VERSION}"
TARBALL="passwall-sentinel-${VERSION}.tar.gz"

if [ -n "$(git status --porcelain)" ]; then
    echo "error: working tree is dirty - commit or stash first." >&2
    exit 1
fi

if git rev-parse -q --verify "refs/tags/${TAG}" >/dev/null 2>&1; then
    echo "tag ${TAG} already exists"
else
    git tag "${TAG}"
    echo "created tag ${TAG}"
    git push origin "${TAG}" || echo "warning: tag created locally but not pushed; run: git push origin ${TAG}"
fi

git archive --format=tar.gz --output="${TARBALL}" "${TAG}"
if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${TARBALL}" > "${TARBALL}.sha256"
elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "${TARBALL}" > "${TARBALL}.sha256"
else
    echo "error: neither sha256sum nor shasum found." >&2
    exit 1
fi
echo "built ${TARBALL} (+ .sha256)"

if command -v gh >/dev/null 2>&1; then
    if gh release view "${TAG}" >/dev/null 2>&1; then
        echo "release ${TAG} already exists on GitHub; uploading assets..."
        gh release upload "${TAG}" "${TARBALL}" "${TARBALL}.sha256" --clobber
    else
        gh release create "${TAG}" "${TARBALL}" "${TARBALL}.sha256" \
            --title "passwall-sentinel ${TAG}" --generate-notes
    fi
    echo "release published: ${TAG}"
else
    echo "gh not found - push the tag and upload manually:"
    echo "  git push origin ${TAG}"
    echo "  then attach ${TARBALL} and ${TARBALL}.sha256 to the release page."
fi
