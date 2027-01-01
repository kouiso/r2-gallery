<!-- AUTO-GENERATED from AGENTS.md / .agents/skills by tools/sync-ai-rules.mjs — DO NOT EDIT DIRECTLY -->

# r2-gallery

Private media viewer: a Cloudflare Worker fronts R2 buckets with short-lived signed URLs. The client is a single **Flutter app (`flutter/`)** that ships to Android (FAD release APK), and to Cloudflare Pages as a Flutter web build (upload confirmation + playback check only).

> ⚠️ `CLAUDE.md`, `GEMINI.md`, `.github/copilot-instructions.md`, `.cursor/rules/r2-gallery.mdc`
> and the stubs under `.claude/skills/` are auto-generated from this file and `.agents/skills/`
> by `tools/sync-ai-rules.mjs`. Do NOT edit them directly — run `node tools/sync-ai-rules.mjs`.

## Tech Stack

| Category | Technology |
|---|---|
| App (mobile + web) | Flutter / Dart (`flutter/`) — Android APK + `flutter build web` |
| Backend | Cloudflare Worker + Hono (`worker/`), R2 + D1 |
| Package manager | pnpm (worker/tools only), flutter pub (client) |
| Tests | Vitest (worker + tools), flutter test (client) |

## Layout

```
flutter/    Flutter client — Android APK (FAD) and web build (Pages)
worker/     Worker API: upload, folders, ops/trash, signed URLs, albums.json in META
tools/      ops scripts (index-upload, app-distribute)
.agents/skills/  canonical shared skills — adapters live under .claude/skills/
```

## Commands

```bash
pnpm install
pnpm test                 # vitest (tools) + worker (miniflare)
pnpm test:worker          # worker tests only
pnpm lint                 # oxlint + oxfmt --check (TypeScript only)
cd flutter && flutter pub get && flutter analyze && flutter test  # SDK 版は flutter/.flutter-version に固定（README・CI・Devin 設定はそこを指す）
cd flutter && flutter build apk --release  # FAD artifact (AOT; never ship a debug/JIT build)
cd flutter && flutter build web --release  # Pages artifact
pnpm exec wrangler dev --local --port 8787 --config worker/wrangler.test.toml --persist-to worker/.wrangler/state   # local API (miniflare R2/D1, token test-access-token); app side: README "手元で動かす"
```

## Coding Rules

- Comments: Japanese, explain *why* only. Commit subjects: English Conventional Commits. PR titles: Japanese.
- No secrets in the repo: worker `wrangler.toml`, `.dev.vars`, keystores, tokens stay git-ignored or in GitHub secrets / 1Password.
- Worker deploys are operational (Cloudflare account `6e206506efda3871a2d6e81da38b4b0b`, worker `r2-gallery`) — never commit credentials for them.
- Media keys must keep a media extension: files uploaded without an extension upload fine but never appear in listings.
- FAD distribution ships the **Flutter release APK** (`app-release.apk`, applicationId `com.r2gallery.app`, signed with the pinned debug key) automatically after a merge to `main` — see `.agents/skills/fad-distribute`. Never ship a debug APK: Flutter debug builds run JIT with asserts and are several times slower than the KMP client was.
- Web hosting: the `pages-dist` branch is the Pages production branch (no build, output = repo root). The Pages project is connected to this repository `kouiso/r2-gallery` directly, so `.github/workflows/web-deploy.yml` builds `flutter/build/web` on every push to `main` and pushes the dist commit to this repository's `pages-dist` (that push triggers the Pages deployment) — never edit `pages-dist` by hand. (Old path: it relayed the same dist to `kouiso/r2-gallery-archive`'s `pages-dist` with `PAGES_DEPLOY_KEY` because the project was bound to the archive repo by id; retired in PR #18 once the new project took over; issue #10 is still open.)
- `ci.yml` runs `check` / `test` / `secrets-scan` on every push to `main` and every non-draft PR. Before pushing, run `node .github/ci/run.mjs fast` locally; the operator-managed `r2-flutter-build` lane (separate build repository) covers `flutter pub get` / `flutter test` / `flutter build apk --release` / `flutter build web`.
- `.github/workflows/issue-heading-fix.yml` normalizes issue-form headings once when an issue opens; do not undo that normalization by hand.
- `.github/workflows/pr-housekeeping.yml` assigns the PR author and adds labels without removing existing labels; do not make assignment failure stop label handling.
- Pull requests use `.github/pull_request_template.md`; keep the required headings and checklist intact when editing the template.
- `.github/dependabot.yml` covers npm, pub, and GitHub Actions with a monthly limit of two PRs per ecosystem; do not drop an ecosystem or change that design without updating the tests.
- `node tools/sync-ai-rules.mjs --check` must stay green.
- Versioning: the user-facing version is the part of `flutter/pubspec.yaml` `version:` before `+`, changed only in a release PR the owner approves (keep root `package.json` `version` equal). The build number is `<base after +> + git rev-list --count --first-parent HEAD`, printed by `node tools/build-number.mjs`; every build that ships (web-deploy, r2-flutter-build) passes it as `--build-number`. The same commit always gets the same number (redistributing an unchanged commit is allowed as an exception); `--resolve <n>` maps a number back to its commit. iOS is not distributed, so it is out of scope.
- Never drop a user-facing feature. A rewrite or client replacement ships only after every feature of the old client is listed in `doc/feature-parity.md` and confirmed present in the new one; removing a feature needs the owner's explicit OK first. (The KMP→Flutter replacement in #138 silently lost "今すぐロック"/device lock and the in-app web downloader.)

## Shared skills

Canonical skills live in `.agents/skills/<name>/SKILL.md`:

- `fad-distribute` — merging to `main` ships the APK to Firebase App Distribution automatically (operator-managed `r2-flutter-build` lane); confirm or force a release.
- `fad-invite` — FAD のテスター追加・削除: `fad-invite`. Run it before adding or removing any tester (one person at a time: env, project, OS, person).
- `worker-deploy` — deploy `worker/` to the `r2-gallery` Cloudflare Worker without local CF credentials.
- `review-pr` — review a PR (the verdict is posted to the PR as-is and also returned as one review text block). Mirrored in full (with `assets/`) under `.claude/skills/`, not as a stub.
- `self-review` — run the review-and-fix loop on your own PR before marking it ready. A copy of our shared procedure; do not edit it here.
- `pr-self-comment` — leave one-line reasons on hard-to-read diff lines before review. Copied the same way.

Claude Code resolves the generated stubs under `.claude/skills/` which point at the canonical files (skills that ship `assets/`, such as `review-pr`, are mirrored verbatim instead); other agents read `.agents/skills/` directly.

## 共通 skill の読み替え

- レビューの手順: `.agents/skills/review-pr/SKILL.md`
- 手元の検査: `node .github/ci/run.mjs fast`
- PR の base: `main`
- `self-review` と `pr-self-comment` は、社内の共通の手順の写し。ここでは直さない

## GitHub Project での作業管理

- この repo のボードの設定は `.github/scrum-board.yml` にある
- 手順は global skill `scrum-board` に従う

## PR の共通ルール

PR の共通ルール（証跡・点検表・承認・マージの条件）は `.agents/skills/pr-rules/SKILL.md` が正本。PR を作る時・レビューする時は、まず pr-rules を読む。
