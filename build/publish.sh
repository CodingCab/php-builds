#!/bin/bash
# Publish one build: the release php-X.Y.Z holds the package, its checksums, the build log and
# the notes; the release php-X.Y (one per line) holds LATEST, a small file naming the newest
# package of that line, which is what a server reads before it downloads.
#
#   build/publish.sh <line> <version> <asset>
set -euo pipefail
cd "$(dirname "$0")/.."

line="$1"
version="$2"
asset="$3"
tag="php-${version}"

if ! gh release view "$tag" >/dev/null 2>&1; then
  gh release create "$tag" --title "PHP ${version}" --notes-file dist/RELEASE.md
fi
gh release upload "$tag" "dist/${asset}" dist/SHA256SUMS dist/build.log --clobber

sha256=$(awk -v f="$asset" '$2 == f {print $1}' dist/SHA256SUMS)
printf 'version=%s\nasset=%s\nsha256=%s\nbuilt=%s\n' "$version" "$asset" "$sha256" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > dist/LATEST

pointer="php-${line}"
if ! gh release view "$pointer" >/dev/null 2>&1; then
  gh release create "$pointer" --title "PHP ${line}: the newest build of this line" \
    --notes "LATEST names the newest published build of PHP ${line}: version, package file name and sha256. Servers read this file, then download the package from the release named in it."
fi
gh release upload "$pointer" dist/LATEST --clobber
echo "published ${tag}; php-${line}/LATEST now points at ${asset}"
