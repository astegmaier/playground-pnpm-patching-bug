# pnpm `patchedDependencies` trust-bug reproduction

## TL;DR

When `node_modules/` already exists, pnpm treats the existence of a
`node_modules/.pnpm/<pkg>@<ver>_patch_hash=<hash>/` directory as proof that the
package is correctly patched — **without checking whether the on-disk patch
file under `patches/` still matches that hash**.

The consequence: if a developer hand-edits a checked-in `patches/*.patch` file
(during a refactor, a merge-conflict resolution, a migration script, etc.) and
then runs `pnpm install`, pnpm reports **"Already up to date"** while the
installed bytes still reflect the *old* patch and `pnpm-lock.yaml` is left
unchanged. Committing the lockfile and the edited patch then propagates the
stale-hash state to every teammate.

Neither `pnpm install` nor `pnpm install --force` recovers from this; only
`rm -rf node_modules && pnpm install` does (and in that case pnpm silently
rewrites the lockfile to a hash that doesn't match what the developer
previously committed).

## Repo layout

A single branch, a single tiny dependency (`is-odd@3.0.1`, ~30 lines), and a
single committed patch:

```
package.json               # dependency: is-odd@3.0.1
pnpm-workspace.yaml        # declares patchedDependencies
pnpm-lock.yaml             # records patch_hash=34776e39…
patches/is-odd@3.0.1.patch # appends `module.exports.PATCHED_V1 = 'hello';`
tweak-patch.sh             # simulates the dev hand-editing the patch
```

`tweak-patch.sh` rewrites the patch file to add `PATCHED_V2 = 'world'` instead
of `PATCHED_V1 = 'hello'`. It does **not** touch `pnpm-lock.yaml`, because the
whole point of the repro is to see whether the next `pnpm install` notices.

## Reproduce the bug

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

# 3. Run pnpm install again, as the developer would.
pnpm install
# → Already up to date                                ⚠️ pnpm thinks nothing changed

# 4. Observe: the installed bytes did not change, and the lockfile is stale.
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → hello undefined                                   ❌ BUG — expected `undefined world`

grep -A1 patchedDep pnpm-lock.yaml
# → patchedDependencies:
# →   is-odd@3.0.1: 34776e39…                         ❌ unchanged from step 1

ls node_modules/.pnpm | grep is-odd
# → is-odd@3.0.1
# → is-odd@3.0.1_patch_hash=34776e39…                 ❌ old hash, old contents
```

That is the entire bug, in four commands.

## Things that do NOT recover

```bash
pnpm install --force
# → "Already up to date"                              (still the V1 bytes)

rm -rf node_modules/.pnpm/is-odd@3.0.1_patch_hash=*
pnpm install
# → "Already up to date"  — and is-odd is now MISSING from node_modules
node -e "require('is-odd')"
# → Error: Cannot find module 'is-odd'
```

## What does recover

Only a full `node_modules` wipe forces pnpm to re-read the patch file, recompute
the hash, and reinstall the package:

```bash
rm -rf node_modules
pnpm install
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → undefined world                                   ✅ correct

# Note: pnpm silently rewrites the lockfile to a NEW hash that does not match
# what was previously committed.
grep -A1 patchedDep pnpm-lock.yaml
# → patchedDependencies:
# →   is-odd@3.0.1: <new hash, NOT 34776e39…>
```

## Reset and run it again

```bash
rm -rf node_modules
git checkout -- patches/ pnpm-lock.yaml
# Then repeat the four steps above.
```

You do **not** need to clear the global pnpm content-addressable store
(`pnpm store path`). The bug is purely in pnpm's project-local "is
node_modules up to date" decision logic.

## Why this matters

The safe authoring workflow is `pnpm patch` / `pnpm patch-commit`, which
rebuild the package from the registry tarball, capture the new diff, and update
the lockfile atomically. But hand-editing a patch file is a totally reasonable
thing for a developer to do — especially during a migration, when resolving a
merge conflict, or when a script rewrites everything under `patches/` in bulk.
pnpm gives no warning, no error, and no diff when this happens. The
mis-installed state persists silently until someone does a full `rm -rf
node_modules`.

This is exactly what happened in the Microsoft Loop monorepo
(`office-bohemia`) during the yarn → pnpm migration: two clones of the same
branch at the same commit, with identical `pnpm-lock.yaml` and identical
`patches/`, had differently-patched bytes inside `.pnpm/<pkg>@<ver>_patch_hash=<h>/`
depending on the history of `pnpm install` invocations on each clone. The
clone that had at some point run `pnpm scrub` (full wipe) was correct; the
clone that had only ever incrementally `pnpm install`ed was silently broken,
and the TypeScript build for `@bebopjs/bebop` failed with a confusing TS2883
error that referenced a non-portable `.pnpm/…patch_hash=…/` path.

## Suggested mitigations (for migration playbooks / CI)

1. **Always do clean installs in CI.** Never run `pnpm install` over a
   pre-existing `node_modules` checked out from a different ref.
2. **Treat patch edits as full-reinstall events.** Document that any change to
   `patches/` requires `rm -rf node_modules` (or at least `rm -rf
   node_modules/.pnpm/<pkg>@<ver>_patch_hash=*`) before reinstalling.
3. **Prefer `pnpm patch` / `pnpm patch-commit`** over hand-editing patch
   files. Linting could enforce this by failing if `pnpm-lock.yaml`'s recorded
   hash doesn't match the SHA of the patch file on disk.
4. **Add a `postinstall` content-hash check** for each patched package: rehash
   the contents of the package's `.pnpm/<pkg>@<ver>_patch_hash=<h>/` directory
   and verify it matches what the patch should produce. Fail loudly on
   divergence.

## Versions used in this reproduction

Reproduced on pnpm `11.1.1`, Node `v24`, macOS / APFS. The bug is not specific
to APFS; it lives in pnpm's install decision logic, not in the underlying
file-cloning mechanism.
