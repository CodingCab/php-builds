#!/bin/bash
# Install the package in a clean Ubuntu 24.04 container and prove it works there:
# the version, every extension, the ini files, FPM answering a request. Fails the build otherwise.
#
#   build/check.sh <line> <version> <path-to-deb>
set -euo pipefail
cd "$(dirname "$0")/.."

line="$1"
version="$2"
deb="$3"
name=$(basename "$deb")

docker run --rm \
  -v "$PWD/$deb:/pkg/$name:ro" \
  -v "$PWD/build/check-inside.sh:/check.sh:ro" \
  ubuntu:24.04 bash /check.sh "$line" "$version" "/pkg/$name"
