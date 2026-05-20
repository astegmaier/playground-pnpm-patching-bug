# pnpm `patchedDependencies` trust-bug reproduction

## TL;DR

> **Status: fixed in pnpm `11.1.2`** (commit
> [`180aee9b`](https://github.com/pnpm/pnpm/commit/180aee9ba5bf425ede41ce36a947ea1b9c789a06),
> PR [#11605](https://github.com/pnpm/pnpm/pull/11605), tracked in issue
> [#11604](https://github.com/pnpm/pnpm/issues/11604)).
> This repo pins `packageManager: pnpm@11.1.3` and therefore **does not
> reproduce the bug by default** — `pnpm install` correctly detects the
> patch-file change and reinstalls. To reproduce, downgrade the
> `packageManager` field to `pnpm@11.1.1`; see "Reproducing on the broken
> version" below.

The bug: when `node_modules/` already exists, pnpm `≤ 11.1.1` treats the
existence of a `node_modules/.pnpm/<pkg>@<ver>_patch_hash=<hash>/` directory as
proof that the package is correctly patched — **without checking whether the
on-disk patch file under `patches/` still matches that hash**.

The consequence: a developer who hand-edits a checked-in `patches/*.patch` file
(during a refactor, a merge-conflict resolution, a migration script, etc.) and
then runs `pnpm install` gets **"Already up to date"** while the installed
bytes still reflect the *old* patch and `pnpm-lock.yaml` is left unchanged.
Committing the lockfile and the edited patch then propagates the stale-hash
state to every teammate. Neither `pnpm install` nor `pnpm install --force`
recovers; only `rm -rf node_modules && pnpm install` does.

pnpm `11.1.2` shipped a fix in
[PR #11605](https://github.com/pnpm/pnpm/pull/11605) /
[commit `180aee9b`](https://github.com/pnpm/pnpm/commit/180aee9ba5bf425ede41ce36a947ea1b9c789a06)
(tracked in [issue #11604](https://github.com/pnpm/pnpm/issues/11604)). The
changeset is titled *"Fixed `optimisticRepeatInstall` skipping
`pnpm-lock.yaml` merge conflict resolution when the existing `node_modules`
state appears up to date"*, but the PR body and the actual diff also list a
second, separately-targeted change: *"check modified patch/pnpmfile state
before the workspace 'no manifests changed' shortcut"*. That reorder is
what fixes the case demonstrated in this repo:

- Before #11605, `checkDepsStatus` short-circuited with `upToDate: true` as
  soon as it saw no `package.json` mtimes had changed since the last
  validation — never reaching the `patchesOrHooksAreModified` check.
- After #11605, the patch-state check runs *first*, so editing a
  `patches/*.patch` file properly invalidates the cache and triggers a
  reinstall + lockfile rewrite even when no `package.json` was touched.

Note that on pnpm `11.1.1` the bug surface is broader than this single repro
shows — the same short-circuit also breaks the initial `pnpm patch-commit`
flow when `node_modules` is already populated. The fix in #11605 closes both
paths.

## Repo layout

A single branch, a single tiny dependency (`is-odd@3.0.1`, ~30 lines), and a
single committed patch:

```
package.json               # dependency: is-odd@3.0.1, packageManager: pnpm@11.1.3
pnpm-workspace.yaml        # declares patchedDependencies
pnpm-lock.yaml             # records patch_hash=34776e39…
patches/is-odd@3.0.1.patch # appends `module.exports.PATCHED_V1 = 'hello';`
tweak-patch.sh             # simulates the dev hand-editing the patch
```

`tweak-patch.sh` rewrites the patch file to add `PATCHED_V2 = 'world'` instead
of `PATCHED_V1 = 'hello'`. It does **not** touch `pnpm-lock.yaml`, because the
whole point of the repro is to see whether the next `pnpm install` notices.

## Demonstrating the fix (on the pinned pnpm@11.1.3)

```bash
git clone <this-repo> playground-pnpm-patching-bug
cd playground-pnpm-patching-bug

# 1. Initial install — patch applies normally.
pnpm install
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → hello undefined                                   ✅ patched as expected

# 2. Developer edits the checked-in patch file.
./tweak-patch.sh
grep '^+module' patches/is-odd@3.0.1.patch
# → +module.exports.PATCHED_V2 = 'world';             (patch file now demands V2)

# 3. Run pnpm install again.
pnpm install

# 4. On pnpm 11.1.2+, pnpm notices the patch changed and reinstalls correctly.
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → undefined world                                   ✅ fixed
grep -A1 patchedDep pnpm-lock.yaml
# → patchedDependencies:
# →   is-odd@3.0.1: 09c2a1cf…                         ✅ lockfile re-hashed
```

## Reproducing on the broken version (pnpm 11.1.1)

```bash
# 0. Edit package.json:  "packageManager": "pnpm@11.1.1"
# 1. Reset & reinstall.
rm -rf node_modules
git checkout -- patches/ pnpm-lock.yaml
pnpm install
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → hello undefined                                   ✅

# 2. Tweak the patch.
./tweak-patch.sh

# 3. Reinstall.
pnpm install
# → Already up to date                                ⚠️ pnpm thinks nothing changed

# 4. Observe the bug.
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → hello undefined                                   ❌ BUG — expected `undefined world`
grep -A1 patchedDep pnpm-lock.yaml
# → patchedDependencies:
# →   is-odd@3.0.1: 34776e39…                         ❌ unchanged
ls node_modules/.pnpm | grep is-odd
# → is-odd@3.0.1
# → is-odd@3.0.1_patch_hash=34776e39…                 ❌ old hash, old contents
```

### Things that do NOT recover on 11.1.1

```bash
pnpm install --force
# → "Already up to date"  (still the V1 bytes)

rm -rf node_modules/.pnpm/is-odd@3.0.1_patch_hash=*
pnpm install
# → "Already up to date"  — and is-odd is now MISSING from node_modules entirely
node -e "require('is-odd')"
# → Error: Cannot find module 'is-odd'
```

### What does recover on 11.1.1

Only a full `node_modules` wipe forces pnpm to re-read the patch file:

```bash
rm -rf node_modules
pnpm install
# pnpm now silently rewrites pnpm-lock.yaml to a hash that does not match
# what was previously committed.
```

## Reset and run again

```bash
rm -rf node_modules
git checkout -- patches/ pnpm-lock.yaml
# Then repeat the steps above.
```

You do **not** need to clear the global pnpm content-addressable store
(`pnpm store path`). The bug is purely in pnpm's project-local "is
`node_modules` up to date" decision logic.

## Why this matters

Hand-editing a patch file is a totally reasonable thing for a developer to do —
especially during a migration, when resolving a merge conflict, or when a
script rewrites everything under `patches/` in bulk. On pnpm `11.1.1` and
earlier, pnpm gives no warning, no error, and no diff when this happens. The
mis-installed state persists silently until someone does a full `rm -rf
node_modules`.

This is exactly what happened in the Microsoft Loop monorepo
(`office-bohemia`) during the yarn → pnpm migration, while it was pinned to
pnpm `11.1.1`: two clones of the same branch at the same commit, with
identical `pnpm-lock.yaml` and identical `patches/`, had differently-patched
bytes inside `.pnpm/<pkg>@<ver>_patch_hash=<h>/` depending on the history of
`pnpm install` invocations on each clone. The clone that had at some point run
`pnpm scrub` (full wipe) was correct; the clone that had only ever
incrementally `pnpm install`ed was silently broken, and the TypeScript build
for `@bebopjs/bebop` failed with a confusing TS2883 error that referenced a
non-portable `.pnpm/…patch_hash=…/` path.

**The actionable conclusion for any monorepo still on pnpm `≤ 11.1.1`: bump
`packageManager` to `pnpm@11.1.2` or later.**

## Suggested mitigations (defense in depth, even after the bump)

1. **Always do clean installs in CI.** Never run `pnpm install` over a
   pre-existing `node_modules` checked out from a different ref.
2. **Treat patch edits as full-reinstall events** during code review.
3. **Prefer `pnpm patch` / `pnpm patch-commit`** over hand-editing patch
   files.
4. **Add a `postinstall` content-hash check** for each patched package: rehash
   the contents of the package's `.pnpm/<pkg>@<ver>_patch_hash=<h>/` directory
   and verify it matches what the patch should produce. Fail loudly on
   divergence — this catches not just this specific bug, but any future
   regression in the same trust-without-verify class.

## Versions used in this reproduction

- Bug observed on pnpm `11.1.1`.
- Fix shipped in pnpm `11.1.2` — commit
  [`180aee9b`](https://github.com/pnpm/pnpm/commit/180aee9ba5bf425ede41ce36a947ea1b9c789a06),
  [PR #11605](https://github.com/pnpm/pnpm/pull/11605),
  [issue #11604](https://github.com/pnpm/pnpm/issues/11604).
- Verified fixed on pnpm `11.1.3`, which is what `packageManager` pins here.
- Node `v24`, macOS / APFS. The bug is not specific to APFS; it lives in
  pnpm's install decision logic, not in the underlying file-cloning
  mechanism.

