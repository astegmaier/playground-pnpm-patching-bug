# pnpm install silently ignores `patches/*.patch` edits when `node_modules` is already populated

A minimal reproduction of [pnpm/pnpm#11604](https://github.com/pnpm/pnpm/issues/11604)
*"`optimisticRepeatInstall` skips `pnpm-lock.yaml` conflict resolution for
patch-only changes"*, fixed in [PR #11605](https://github.com/pnpm/pnpm/pull/11605)
([commit `180aee9b`](https://github.com/pnpm/pnpm/commit/180aee9ba5bf425ede41ce36a947ea1b9c789a06)),
released in pnpm `11.1.2`.

The bug: on pnpm `≤ 11.1.1`, if you hand-edit a checked-in `patches/*.patch`
file and run `pnpm install` with `node_modules/` already populated, pnpm prints
`Already up to date` while neither reinstalling the package nor refreshing the
hash recorded in `pnpm-lock.yaml`. Recovery requires `rm -rf node_modules`.
The fix reorders `checkDepsStatus` so patch-state is checked before the "no
manifests changed" early-return.

## Repo layout

```
package.json               # is-odd@3.0.1 dep, packageManager: pnpm@11.1.3
pnpm-workspace.yaml        # declares patchedDependencies
pnpm-lock.yaml             # records patch_hash=34776e39…
patches/is-odd@3.0.1.patch # appends `module.exports.PATCHED_V1 = 'hello';`
tweak-patch.sh             # rewrites the patch to add PATCHED_V2='world' instead
```

`tweak-patch.sh` modifies *only* `patches/is-odd@3.0.1.patch`. It does not
touch `pnpm-lock.yaml`. The whole point is to see whether the next
`pnpm install` notices.

## Run

```bash
pnpm install
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
# → hello undefined

./tweak-patch.sh

pnpm install
node -e "console.log(require('is-odd').PATCHED_V1, require('is-odd').PATCHED_V2)"
```

### On the pinned `pnpm@11.1.3` (fixed)

```text
Progress: resolved 2, reused 2, downloaded 0, added 1, done
Done in … using pnpm v11.1.3
→ undefined world          ✅ patch reapplied
                           ✅ pnpm-lock.yaml hash rewritten to match
```

### On `pnpm@11.1.1` (broken)

Edit `package.json` to set `"packageManager": "pnpm@11.1.1"`, then
`rm -rf node_modules`, `git checkout -- patches/ pnpm-lock.yaml`, and rerun:

```text
Already up to date
Done in … using pnpm v11.1.1
→ hello undefined          ❌ patch NOT reapplied
                           ❌ pnpm-lock.yaml hash unchanged
                           ❌ node_modules/.pnpm/is-odd@3.0.1_patch_hash=34776e39… still has V1 bytes
```

On `11.1.1`, neither `pnpm install --force` nor surgically removing the
`.pnpm/…patch_hash=…/` directory recovers — they all report `Already up to
date`. Only `rm -rf node_modules && pnpm install` does, and that silently
rewrites `pnpm-lock.yaml` to a new hash.

## Reset

```bash
rm -rf node_modules
git checkout -- patches/ pnpm-lock.yaml package.json
```

## Notes

- Reproduced with Node `v24` on macOS. The bug is in pnpm's install
  decision logic and is not OS-specific.
- On `11.1.1`, the same short-circuit also breaks the *initial*
  `pnpm patch-commit` flow when `node_modules` is already populated; #11605
  closes both paths.
