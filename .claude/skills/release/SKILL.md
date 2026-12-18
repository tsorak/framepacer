---
name: release
description: Cut a new framepacer release - bump the version in build.zig.zon, commit, create a vX.Y.Z tag and push it so GitHub Actions publishes the release with Linux and Windows packages.
argument-hint: "[major|minor|patch|X.Y.Z[-pre]]"
disable-model-invocation: true
---

# Release framepacer

Pushing a `vX.Y.Z` tag runs `.github/workflows/build.yml`, which tests, packages
(`scripts/package.sh`) and publishes a GitHub release. The workflow fails if the
tag does not match `.version` in `build.zig.zon`, so both must change together.
The skill does not build or test locally; CI does that on the pushed tag.

The argument is `$ARGUMENTS`: `major`, `minor`, `patch`, or an explicit version
such as `0.3.0` or `0.3.0-rc.1`. If it is empty, propose a bump from the changes
(step 2) and ask.

## 1. Preconditions — stop and report if any fails

- `git remote get-url origin` works and points at GitHub.
- The current branch is `main`, and `git status --porcelain` is empty.
- `git fetch origin --tags` then `git status -sb` shows `main` is not behind
  `origin/main`.
- `gh auth status` succeeds.

## 2. Pick the version

- Current version: `sed -n 's/^ *\.version = "\(.*\)",$/\1/p' build.zig.zon`.
- Latest tag: `git describe --tags --abbrev=0 --match 'v*'` (may not exist yet).
- Changes since then: `git log --oneline <latest-tag>..HEAD` (or all commits).
- Apply the bump to the current version (semver; while major is 0, breaking
  changes bump minor). If the current version has never been tagged and no
  bump was given, offer releasing it as-is.
- Refuse if `v<new>` already exists locally or on origin
  (`git ls-remote --tags origin "v<new>"`).

## 3. Bump, commit, tag (local only)

- If the version changes, set `.version = "<new>",` in `build.zig.zon` and
  commit only that file: `Release v<new>`, ending with the attribution lines
  from the session's system reminder.
- `git tag -a v<new> -m "framepacer v<new>"`

## 4. Confirm, then push

Show the user: the version, the commits going into the release, and that pushing
publishes a public GitHub release. Ask: "Push main and tag v<new> to origin?"
Push only after a yes:

    git push origin main
    git push origin v<new>

If the user declines, leave the commit and tag local and say how to undo:
`git tag -d v<new>` and `git reset --hard HEAD~1` (only if the bump commit was made).

## 5. Follow the release

- Find the run: `gh run list --workflow build.yml --branch v<new> --limit 1`.
- `gh run watch <id> --exit-status`.
- On success: `gh release view v<new>` and give the user the release URL and
  asset list.
- On failure: show the failing job's log (`gh run view <id> --log-failed`).
  Do not delete or move the pushed tag on your own; explain the options
  (fix and release a new patch version, or delete the tag and release on origin)
  and let the user choose.
