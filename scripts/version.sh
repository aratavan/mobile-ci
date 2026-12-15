#!/usr/bin/env bash
# Works out the version for a CI run and exports BUILD_NAME / BUILD_NUMBER.
#   Tag v1.4.0          -> BUILD_NAME=1.4.0
#   Manual run (no tag) -> BUILD_NAME taken from pubspec.yaml
#   BUILD_NUMBER        -> GitHub run number + offset (always increasing)
# Usage: version.sh <app_dir> [offset]
set -euo pipefail

app_dir="$1"
offset="${2:-0}"

if [[ "${GITHUB_REF_TYPE:-}" == "tag" ]]; then
  name="${GITHUB_REF_NAME#v}"
else
  name="$(sed -nE 's/^version:[[:space:]]*([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' "$app_dir/pubspec.yaml" | head -n 1)"
fi

if [[ ! "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::Version '$name' must look like 1.2.3 (push a tag such as v1.2.3)"
  exit 1
fi

number=$(( ${GITHUB_RUN_NUMBER:-0} + offset ))

if [[ -n "${GITHUB_ENV:-}" ]]; then
  echo "BUILD_NAME=$name" >> "$GITHUB_ENV"
  echo "BUILD_NUMBER=$number" >> "$GITHUB_ENV"
fi
echo "Version: $name (build $number)"
