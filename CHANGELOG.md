# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

> **Scope of this CHANGELOG.** `keen-releases` ships two distinct artifacts:
>
> 1. The **per-version GitHub Release pages** (`v0.X.Y` tags) — those carry
>    the user-visible release notes for the desktop app. Those notes live on
>    the GitHub Releases UI and inside `latest.json`'s `notes` field. **They
>    do NOT belong in this CHANGELOG.**
> 2. The **release-pipeline tooling** itself (`scripts/publish-release.sh`,
>    `scripts/push-fly-registry.sh`, `.github/workflows/validate-manifest.yml`,
>    `latest.json` schema changes, runbook updates). Changes to that pipeline
>    DO belong in this CHANGELOG, because they affect every future release
>    and aren't versioned per-tag.
>
> When unsure: ask "would a future release author / operator need to know
> this?" If yes → CHANGELOG. If it's just "what changed in 0.12.4 for end
> users" → GitHub Release notes only.

## [Unreleased]

### Added

- **The update manifest now says the minimum macOS each build states** (B-1731).
  `publish-release.sh --publish-manifest` downloads the two updater tarballs
  from the release, reads `LSMinimumSystemVersion` from the Info.plist of the
  app inside each, and writes it as `minimum_macos` under that chip's platform
  entry in `latest.json` (for example `"darwin-x86_64": { …, "minimum_macos":
  "13.0" }`). Nobody types it. When a tarball is missing from the release, holds
  no app Info.plist or more than one, has no `LSMinimumSystemVersion`, or has a
  value that is not a version, the script refuses to publish and says which
  build. The confirmation prompt shows both minimums. Keen 0.39.0 and later read
  the field and, on a Mac below it, say the update needs a newer macOS instead
  of installing it; Keen 0.38.0 and older ignore it
  (tauri-plugin-updater 2.10.0 and 2.10.1 read only `url` and `signature` from
  a platform entry).
- **The README names the macOS each build needs** (B-1307): macOS 15 on Apple
  chips, macOS 13 on Intel. And `scripts/check-minimum-macos.sh` no longer
  passes a version that ends in a line break, which Keen doesn't read as one.
- **`scripts/check-minimum-macos.sh`**: checks every platform's `minimum_macos`
  in a manifest. `validate-manifest.yml` runs it (a manifest with no field
  passes); the publish step runs it with `--require` on the manifest it is about
  to write.
- **`scripts/publish-release.test.sh`**: drives the publish step against stubs
  (a fake `gh` serving fixture tarballs, a `git` that only records its
  arguments): a good Info.plist in each build with the two chips differing, a
  missing Info.plist, a missing key, values that are not versions, a missing
  tarball, two apps in one tarball and a nested helper's Info.plist; and the
  check script's cases. `validate-manifest.yml` runs it, and now also runs on
  changes to these scripts. The repo's instructions (`.cursor/rules/package-overview.mdc`
  and its copy in `.github/copilot-instructions.md`) describe the test script, the
  tarball download and the paths CI runs on.

### CI

- **The half-hourly look at Keen Cloud also fails when Keen Cloud's own mail
  isn't going out** (B-041). The public status page says `mail_failing` when
  that happens (live since 2026-12-31), before any code this look passes, and
  GitHub's email is then the only one that can still arrive. `scripts/check-keen-cloud.sh` treated every code but one as
  "new servers are not on offer" and passed.
- **Keen Cloud is looked at from outside every half hour** (B-1274).
  `.github/workflows/keen-cloud-check.yml` runs `scripts/check-keen-cloud.sh`,
  which opens Keen Cloud's public status page (`/readyz`). When the page gives
  no answer or an error, or says the five-minute check is out of date, four
  times a minute apart, the run fails and GitHub emails the person who last
  changed the schedule. Keen Cloud mails by itself when its check stops, but it
  can't when its service or its database is down. "New servers are not on offer"
  passes; any other answer fails. Started by hand with `fail_on_purpose`, it fails to show that the email
  arrives. `scripts/check-keen-cloud.test.sh` tests it against a local server,
  and `validate-manifest.yml` runs that. GitHub turns a schedule off after 60
  days with no activity in the repository, so look at the Actions page if no
  release has gone out for that long.
- **The manifest validation states its own permissions** (B-695).
  `.github/workflows/validate-manifest.yml` says `permissions: contents: read`
  instead of leaving it to the repository's default, which a setting can widen
  without a commit. Publishing is unchanged.
- **Superseded pull-request runs of the manifest validation are cancelled**
  (`.github/workflows/validate-manifest.yml`). `pull_request` events share a
  per-ref `concurrency` group with `cancel-in-progress`; every other event
  gets a unique group (`run_id`), matching the workspace-wide CI hygiene
  change, so pushes to `main` are never deduplicated while pending nor
  cancelled while running.

### Changed

- **Copilot code review now loads a repo-wide instructions file** (`.github/copilot-instructions.md`, generated from `.cursor/rules/package-overview.mdc` by the workspace sync script). The previous `.github/instructions/copilot-instructions.md` was never read — GitHub only loads `*.instructions.md` there, and its `applyTo: 'keen-releases/**'` was workspace-relative — so it is deleted. Because this repo is public, the source rule was scrubbed before projecting: the operator's signing-key file location is no longer named (only the `TAURI_SIGNING_PRIVATE_KEY` env var), two pointers into private sibling repos are now name-only skill references, `pnpm` is corrected to `npm run … -- <ver>` in `keen-provisioning` (in the rule and in the Step A next-steps text that `scripts/publish-release.sh` prints — keen-provisioning CI runs `npm ci` against its tracked `package-lock.json`; note its operator scripts still call `pnpm` internally, so pnpm must be installed either way), the sign-alone fallback is spelled out as `npm run bump-provisioning-tag -- <ver>`, and the `latest.json` example uses `<X.Y.Z>` placeholders instead of a stale real version.

## [0.30.0] - 2026-08-24

**Joint release with keen-frontend / keen-backend 0.30.0.** Pipeline changes this cycle close the release-notes leak class end to end: the `.release-notes-<version>.md` convention is now auto-consumed by both publish steps, a placeholder guard refuses to ship operator text to end users, the legacy `--push-fly-registry` path is retired, and the new `app-bug-report.yml` issue form becomes the destination for the desktop app's Report-a-problem flow.

### Added

- **`app-bug-report.yml` issue form — the destination for the Keen app's "Report a problem" flow** (`.github/ISSUE_TEMPLATE/`, replacing the stock browser/smartphone `bug_report.md` boilerplate). This repo is the workspace's one public repo, so it is where users can actually file issues. The form's field `id`s (`version`, `where`, `mode`, plus free-text `what-happened` / `steps` / `expected`) are a contract with keen-frontend's Help dialog, which deep-links here with those ids as URL query parameters — renaming an id silently breaks the prefill, so change both ends together (the header comment in the form says the same). GitHub pre-fills **text fields only**, so `version` and `where` arrive filled while the `mode` dropdown is user-selected (its `required` validation guarantees an answer); the app still sends the `mode` param, harmlessly ignored today, in case GitHub ever adds dropdown prefill (community discussion #5288 — agent-review finding, confirmed independently by two reviewers). Labels applied: `bug` + the new `user-report` (created on the repo), so app-filed reports are triageable as a class. The free-text prompt explicitly asks users to *describe* private task/note content rather than paste it.

- **`publish-release.sh` now auto-consumes the `.release-notes-<version>.md` authoring convention, so real user-facing notes flow into `latest.json` without a manual copy step** (`scripts/publish-release.sh` Step A + `--publish-manifest`; `.gitignore`). The operator has been authoring per-release notes into `keen-releases/.release-notes-<version>.md` (present for 0.20.0 / 0.21.0 / 0.22.0 / 0.22.1) but nothing in the pipeline read them, so they never reached the manifest. Both Step A (create GitHub Release) and `--publish-manifest` (write `latest.json`) now resolve notes by precedence: explicit `--notes "<string>"` / positional arg → `--notes-file <path>` → `.release-notes-<version>.md` (auto) → the GitHub Release body → placeholder-guard abort. Added `--notes-file` / `--notes` overrides to `--publish-manifest` for the cases where the convention file isn't used. The `.release-notes-*.md` files are now git-ignored (this repo is public; the published copy lives on the GitHub Release page + `latest.json`, so the drafts stay local scratch).

### Fixed

- **`publish-release.sh --publish-manifest` now refuses to ship placeholder / empty release notes into `latest.json`, closing the 0.21.0 / 0.22.1 leak where the in-app updater showed build-pipeline instructions to end users** (`scripts/publish-release.sh` new `notes_are_placeholder` guard). `latest.json`'s `notes` field is rendered verbatim in the desktop updater dialog, and `--publish-manifest` fetched it straight from the GitHub Release body. The keen-frontend CI `publish-draft` job seeds every draft release body with an operator placeholder (`"Draft release built by keen-frontend release workflow. Operator: review artifacts, then run Step B … Step C …"`); when the operator promoted the draft to public without editing that body, the placeholder flowed verbatim into `latest.json` — so 0.21.0 and 0.22.1 users literally saw `publish-release.sh --push-fly-registry` / `--publish-manifest` operator instructions as the release note. The guard aborts (with a fix-it message pointing at the release-body edit URL, `--notes-file`, and `--notes`) when the resolved notes are empty, equal the trivial `Release vX.Y.Z` default, or still contain the CI placeholder marker (`<!-- keen:release-notes-placeholder -->`) or the legacy operator text. Pairs with the keen-frontend `release.yml` change that swaps the draft body from operator instructions to a detectable placeholder (operator steps moved to the workflow run's job summary).

### Changed

- **`publish-release.sh` — retire misleading `--push-fly-registry` as the managed-hosting path.** Step B is now `--publish-manifest` (desktop `latest.json` only). `--push-fly-registry` errors by default with pointers to `managed-backend-release` (GHCR → `sign-and-publish-manifest` → `KEEN_IMAGE_TAG` → `flyctl machine update`); the legacy `push-fly-registry.sh` docker mirror requires `KEEN_ALLOW_LEGACY_FLY_REGISTRY_PUSH=1`. Post–Step A "Next steps" no longer sends operators at a local Docker daemon for Fly releases. `copilot-instructions.md` table aligned to the same step letters.
