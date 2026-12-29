#!/bin/bash
# Which versions need building: for every line in versions.json, the newest release php.net
# announces, unless this repository already publishes that exact package.
#
#   build/plan.sh [line] [force]
#
# Writes "matrix" (a JSON list of {line, version, sha256, asset}) and "any" (true/false) to
# $GITHUB_OUTPUT, and prints the same for a person reading the log.
set -euo pipefail
cd "$(dirname "$0")/.."

only="${1:-}"
force="${2:-false}"
revision=$(jq -r '.revision' versions.json)
items=()

for line in $(jq -r '.lines[]' versions.json); do
  if [ -n "$only" ] && [ "$only" != "$line" ]; then
    continue
  fi
  json=$(curl -fsSL --retry 3 "https://www.php.net/releases/index.php?json&version=${line}")
  version=$(jq -r '.version' <<<"$json")
  sha256=$(jq -r --arg f "php-${version}.tar.xz" '.source[] | select(.filename == $f) | .sha256' <<<"$json")
  if [[ ! "$version" =~ ^${line//./\\.}\.[0-9]+$ ]]; then
    echo "php.net answered '${version}' for line ${line}; not a version of that line" >&2
    exit 1
  fi
  if [[ ! "$sha256" =~ ^[0-9a-f]{64}$ ]]; then
    echo "php.net gives no sha256 for php-${version}.tar.xz" >&2
    exit 1
  fi
  asset="codingcab-php${line}_${version}-${revision}_amd64.deb"
  if [ "$force" != "true" ] && gh release view "php-${version}" --json assets -q '.assets[].name' 2>/dev/null | grep -qx "$asset"; then
    echo "PHP ${version}: ${asset} is already published"
    continue
  fi
  echo "PHP ${version}: to build (${asset})"
  items+=("{\"line\":\"${line}\",\"version\":\"${version}\",\"sha256\":\"${sha256}\",\"asset\":\"${asset}\"}")
done

matrix=$(printf '%s\n' "${items[@]+"${items[@]}"}" | grep . | jq -sc '.' || echo '[]')
[ -n "$matrix" ] || matrix='[]'
echo "matrix=${matrix}"
{
  echo "matrix=${matrix}"
  if [ "$matrix" != "[]" ]; then echo "any=true"; else echo "any=false"; fi
} >> "${GITHUB_OUTPUT:-/dev/null}"
