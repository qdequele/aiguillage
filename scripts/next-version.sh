#!/bin/bash
# Prints the next release tag: the highest vMAJOR.MINOR.PATCH tag with its patch number raised by
# one (v0.1.4 -> v0.1.5). For a minor or major version, push that tag by hand; the count goes on
# from there.
set -euo pipefail

latest="$(git tag --list 'v*' --sort=-v:refname | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sed -n '1p' || true)"
if [ -z "$latest" ]; then
  echo "v0.1.0"
  exit 0
fi
IFS=. read -r major minor patch <<<"${latest#v}"
echo "v$major.$minor.$((patch + 1))"
