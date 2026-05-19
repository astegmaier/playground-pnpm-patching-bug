#!/usr/bin/env bash
# Simulates a developer hand-editing the existing patch file
# (e.g. tweaking the patched diff, resolving a merge conflict, or rewriting it
# during a migration script). The lockfile is left untouched on purpose —
# that's exactly what happens in the real world; the dev expects the next
# `pnpm install` to notice and update everything.
set -euo pipefail
cd "$(dirname "$0")"

PATCH=patches/is-odd@3.0.1.patch
if ! grep -q "PATCHED_V1 = 'hello'" "$PATCH"; then
  echo "Patch file is not in the expected baseline state. Aborting."
  exit 1
fi

sed -i.bak "s/PATCHED_V1 = 'hello'/PATCHED_V2 = 'world'/" "$PATCH"
rm "$PATCH.bak"

echo "Patched: $PATCH now adds PATCHED_V2='world' instead of PATCHED_V1='hello'."
echo "pnpm-lock.yaml was intentionally NOT modified — that's the point of the repro."
