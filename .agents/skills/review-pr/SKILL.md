---
name: review-pr
description: PR をレビューする時に使う。判定は AI がそのまま PR に投稿する（下書きにせず、承認も待たない）。投稿する内容はレビュー本文のコードブロックでも返す。
argument-hint: "<PR番号またはURL>"
---

# /review-pr — PR review

このファイルが `/review-pr` の唯一の正本。

作る側と共通の条件（証跡・点検表・承認・マージ）は skill `pr-rules` が正本で、レビューの前に必ず読む。レビュー観点の正本はこのファイル、共通条件の正本は `pr-rules`。

## 投稿

引数は PR の番号か URL だけ。判定は AI がそのまま PR に投稿する（持ち主 2026-12-05「今はもう全部AI任せなのでAIがやる」）。
下書き（pending review）にせず、人の承認も待たない。

- 投稿は Phase 4 で、確定した review として出す。`event` は Phase 3e の表で決める（正本はそこ1か所）。Phase 4a・4b・末尾の規則は、その決めに従って出すだけで、`event` を自分で選び直さない。
- 自分が作った PR は承認しない（`APPROVE` を出さない）。この時は `COMMENT` で出し、レビュー本文に「自分の PR のため承認は出さない」と1行書く。
- 投稿する名義は、そのリポジトリの決まりに従う。名義を skill の側で決めず、特定の個人の資格情報を指定もしない。
- 投稿できない時（権限・名義の制限など）は、理由を1行書き、レビュー本文のコードブロックだけを返す。
- 投稿する review は、実際に読んだ head（初回は Phase 1 で取った `headRefOid`。head が動いて読み直した時は、読み直した新しい head）を `commit_id` に付ける。付けないと GitHub は最新のコミットへ付けるので、読んでいない head への指摘や承認になる。
- マージはしない。

### 配布（このリポジトリに置く）

- 正本はこのリポジトリの `.claude/skills/review-pr/`（または `.agents/skills/review-pr/`）。直す時はこのリポジトリの PR で直す。
- Codex へ渡す時は、「## 投稿」の節を prompt に**そのまま貼る**（レビューは Devin へ渡さん、kouiso 2026-11-10）。
  Codex は `.claude/skills/` を自動で読まんので、貼らんと投稿の決まりが効かん。
  貼る範囲は「## 投稿」から「### 配布」の直前まで。

### bot のレビューの扱い

- **bot のレビューの扱い**: Devin Review は起こさず、待たず、マージの条件にしない。マージの前に、今の head への「判定: must 0件」が、作った AI とは別のレビュー役から出ていて、反証役の異議が残っていない事が要る。判定は COMMENT でもよい。Approve は付けられる時に付け、無くても止めない。検査など、ほかの条件は変えない。手順 2d の相互確認が反証役の確かめに当たる。`Cross-review unavailable:` の回と、異議が残った回（unresolved が1以上）は数えない。数える回の 4a の COMMENT で MUST が 0 件の時は、本文に「判定: must 0件」の1行を書く。4b の COMMENT は、結論の行の「must 0 件」がこれに当たる。MUST が1件以上の時は、どの回でも本文に「判定: must N件」の1行を書く。すでに付いている Devin Review と CodeRabbit の指摘は、重さを問わず全部に、直した commit か直さない理由を返信し、解決してからマージする。ただし、今の head で成り立つ不具合とセキュリティの指摘は、直すまでマージしない。理由の返信だけで閉じてよいのは、作者でないレビュー役が、誤検知か仕様どおりだと現物で確かめた時だけ。
- レビュー担当は bot の指摘を入力として読み、判断は自分で書く。

## 文句が出たら、その場でこのファイルを直す（/bad を待たへん）

WHEN `/review-pr` が走っとる最中に、持ち主が不満を示した — 次の語のどれかが来たら
そう判定する（意味を汲むんやのうて字面で判定する。判定に迷う余地を残さん）:

```
分かりづらい / 分かりずらい / 見づらい / 見ずらい / 読みづらい / 読みにくい
意味がわからん / 意味が分からない / 言ってる意味が / なんで / なんでやねん
めんどくさい / だるい / しんどい / イライラ / 疲れ / 無理
やめて / 止めて / そうじゃない / 違う / ちゃんとして / ポンコツ
😭 / 💦 / 💢 / 😡
```

THEN **同じターンの中で**、`/bad` を打たれるのを待たずに次を全部やる:

1. 今出した成果物を直す（説明を足すんやのうて、形を変える）
2. **このファイル（`.claude/skills/review-pr/SKILL.md`）に節を1つ足す。**
   `WHEN <字面で判定できる条件> THEN <やること>` ／ `Detection:` ／ `Origin: <日付> <持ち主の逐語>`
   の3点を必ず含める。逐語は言い換えん
3. このリポジトリの PR で直す（branch を切って commit し、PR を出す）
4. 報告は1行だけ: `同じミスを止める規則を SKILL.md に足した（<sha>）`

BECAUSE `/bad` を打つのは持ち主の手間や。打たれた時だけ直る仕組みは、打つ気力が無い時の
不満を全部取り落とす。2026-08-25 の実測で、1日に出た同種の不満8件のうち `/bad` が付いたのは
4件で、付かんかった4件は同じ形で再発した。

**この節を足したこと自体を、次の不満で消さへん。** 節は増える一方でええ。
30節を超えたら、同じクラスの節を統合して数を減らす（削るんやのうて畳む）。

Detection: `/review-pr` の最中に上の語が出た AND 同ターンで `SKILL.md` への commit が無い = VIOLATION。
Detection: 節を足したが `Origin:` に持ち主の逐語が無い（要約・言い換え）= VIOLATION。
Detection: 「次のセッションで直す」「後で足す」と書いた = VIOLATION（後回しは修復やない）。

Origin: 2026-08-25 持ち主「badとかのスキルが実行されなくても私から文句が来たら同じミスを
しないように常に自動で改善するようにして」「いちいち説明するのめんどくさいから自動でこの
スキルは成長して欲しい」。

## Pre-requisite

Before executing this command, read the following files:

- このリポジトリの `AGENTS.md` と `CLAUDE.md` にレビューの決まりがあれば先に読む。重大度の表と判定基準は、このファイルの「レビュー基準」節を使う。

## Trigger

User provides a PR number or URL and requests a review. The review is posted as-is (see 「## 投稿」).

## Core Principle: One-Shot Accuracy

**Reviewee burden is the top priority metric.** Every comment posted to GitHub must be accurate, complete, and actionable on first delivery. Post-hoc corrections (update/delete after posting) mean the process failed.

- Comments are "shipped products" — no drafts, no fixes after posting.
- **One PR gets one round of findings.** A finding surfaced in round 2 that was already findable in
  round 1 is a miss, not a bonus. Each extra round costs the reviewee a full fix-push-rereview
  cycle, so the count of rounds is the metric, not the count of findings. Enforcement is the
  round-2 audit in Phase 2e — run it before any post on a PR the posting account has already reviewed.
- Suggestion blocks are verified against actual file content BEFORE posting.
- The review text returned in chat is exactly the source of what gets posted, just not merged into one string: chat gets the full Step build-v code block, that same block's disclosure part becomes `body`, and only each finding's `投稿する文面` becomes `comments[]` (Phase 4a-post Step 1/2). The report-only fields around it stay in chat. Posted text is copied verbatim from its designated part, with zero re-interpretation.
- Catalog tag assignment is AI-mechanical — kouiso does not arbitrate `[MUST]` vs `[SHOULD]` vs `[SUGGEST]` classification.
- PR comment body MUST follow `ja-anti-ai-tone` (no `## [TAG]:` heading, no Kansai dialect in body, no AI-formal phrases).

---

## レビュー基準 — 判断の物差し（旧 skill `code-review-standards` を吸収）

**Confidence**: High

Read the actual diff yourself. Verify every finding against real code. Zero genuine findings is a valid and trustworthy result — never inflate.

### GATE 0 — 仕様の再帰取得（diff を読む前、所見を1件でも書く前）

これは `/review-pr` と打たれた時だけのルールやない。「このPRレビューして」と自然文で
頼まれた時も、どのアカウント・どの端末でも同じく先に通す。

1. レビューの**最初のコマンド**としてこれを走らせ、stdout をそのまま貼る。表を手で書くのは禁止。
   ```bash
   ${CLAUDE_SKILL_DIR}/assets/spec-fetch-coverage.sh <owner>/<repo> <pr-number>
   ```
   exit 0 = `ALL_FETCHED` / exit 3 = `GAPS_PRESENT`。
2. 再帰の対象は PR本文 / Issue本文 / 全コメント / 紐づく SBI / 親 PBI / 親 Issue /
   CodeRabbit スレッドとその返信、そこに出てくる URL と `repo/path/file.ts:42` 形式の
   パス参照。新しい URL・パスがゼロになるまで、最低2階層。
3. 仕様の正本は **PBI**。しかも PBI の本文やなく**コメント欄**で決まっとることが多い。
   実装者が書いた SBI 本文や PR 本文を仕様として採用したらアカン。
4. `GAPS_PRESENT` のまま subagent レビューへ進むな、投稿もするな。先に取り直す。
5. 免除は `closingIssuesReferences` が空 AND chore-only PR の時だけ。

Detection: このスクリプトの出力より前にレビュー所見を1件でも書いた = VIOLATION。
Detection: coverage の表が出てきたのに、その前にスクリプト実行が無い = VIOLATION。

Origin: 2026-08-10 kouiso 「情報を再帰的に取ってきてからレビューするというルールを
なかなか守ってくれません」。工程は review-pr.md にあったが、スラッシュ起動でしか
読み込まれず、自然文依頼では視界に入っていなかった。hook で注入する案は
「全ターンに税を払う」ため却下し、PRレビューで必ず起動するこの skill に載せた。

### Rules

<rules>
  <rule id="1" priority="P0">
    <trigger>IF outputting any review finding (MUST, SUGGEST, Q, IMO, NITS, or any severity)</trigger>
    <action>THEN execute a diff-reading tool call first: `get_pull_request_files`, `git diff`, or `Read` on changed files. Never output findings without having read the actual changed lines.</action>
    <reason>BECAUSE code review without reading code is theater. 15 findings can collapse to 0 after honest evaluation — reviewer credibility destruction if unverified.</reason>
  </rule>

  <rule id="2" priority="P0">
    <trigger>IF a subagent returns review findings</trigger>
    <action>THEN read the diff yourself and filter every finding against actual code before presenting to the user. Report: "I read the diff and confirmed these N issues:" — never copy-paste the subagent output unfiltered.</action>
    <reason>BECAUSE subagents optimize for "findings produced" not "findings that matter." Pass-through of subagent results without self-verification is intellectual dishonesty.</reason>
  </rule>

  <rule id="3" priority="P0">
    <trigger>IF other reviewers' findings (Devin, CodeRabbit, human) appear in a review context</trigger>
    <action>THEN treat them as supplementary input only. Read the source code yourself. Label other reviewers' findings explicitly: "CodeRabbit指摘の追認: ..." — separate from your own findings. Never present others' work as your review.</action>
    <reason>BECAUSE the user requested YOUR analysis. Summarizing Devin/CodeRabbit and calling it a review is substitution of another's work for your own.</reason>
  </rule>

  <rule id="4" priority="P0">
    <trigger>IF considering including a finding in a review</trigger>
    <action>THEN apply the Honesty Test: "If this were the only comment on the PR, would the author say 'good catch' or 'so what'?" — delete any finding that earns "so what." Zero findings is acceptable and honest.</action>
    <reason>BECAUSE inflated findings destroy reviewer credibility faster than missing a real bug. Padding to appear thorough is a violation of review integrity.</reason>
  </rule>

  <rule id="5" priority="P1">
    <trigger>IF starting a PR review on any example-org repository</trigger>
    <action>THEN read REVIEW.md and AGENTS.md before reading a single line of code: `cat $(git rev-parse --show-toplevel)/REVIEW.md && cat $(git rev-parse --show-toplevel)/AGENTS.md`. Extract instant-reject conditions (e.g., `as` ban, `any` ban, DRY mandatory) before reviewing.</action>
    <reason>BECAUSE project-specific rules override generic review instincts. Past incident: REVIEW.md violations (`as jest.Mock`, inline `typeof` guard, DRY) were missed entirely because REVIEW.md was not read first.</reason>
  </rule>

  <rule id="6" priority="P1">
    <trigger>IF responding to Devin/CodeRabbit/bot review icons</trigger>
    <action>THEN apply priority protocol: 🚩 (P0 Bug) → fix → commit → push → reply → resolve. 🟡 (P1 Warning) → fix OR reply with 3-argument reasoning → resolve（不具合とセキュリティの指摘は「bot のレビューの扱い」が先）. 📝 (P2 Info) → review → fix if quality improves. Never ignore. Never leave unresolved without explanation.</action>
    <reason>BECAUSE unresolved bot comments signal incomplete review cycles. Gate: IF unresolved comments remain → DO NOT report done.</reason>
  </rule>

  <rule id="7" priority="P1">
    <trigger>IF the PR diff is unavailable via `gh pr diff` due to size or API failure</trigger>
    <action>THEN use `git diff base...head` locally or read changed files directly from the filesystem. "Diff unavailable" is never an excuse to skip code reading.</action>
    <reason>BECAUSE unavailable diff via one method does not mean unavailable. Use alternative methods before claiming you cannot review.</reason>
  </rule>

  <rule id="8" priority="P1">
    <trigger>IF review findings reference files outside the PR diff</trigger>
    <action>THEN verify the file exists on the PR's head branch with `git show head-branch:path` before evaluating. If the file does not exist on either branch, the finding is a phantom — mark it invalid.</action>
    <reason>BECAUSE findings against non-existent files waste author time and destroy reviewer credibility. File name match is not file existence confirmation.</reason>
  </rule>
</rules>

### Required Pre-Read Checklist

Execute ALL before writing a single finding:

| # | Source | Method | What to Confirm |
|---|--------|--------|-----------------|
| 1 | PR body | `gh pr view {number}` | Overview, scope, intentional omissions |
| 2 | Author's self-comments | `gh api pulls/{number}/comments --jq 'select(.user.login=="AUTHOR")'` | Design decisions, "not fixing" rationale |
| 3 | Existing review comments + replies | `gh api pulls/{number}/comments` (all) | Already-resolved points, author rebuttals |
| 4 | Related Issue body + all comments | `gh issue view {number} --comments` | Spec, requirements, acceptance criteria |
| 5 | CI state | `gh pr checks {number}` | Must be green before flagging |
| 6 | Full diff | `gh pr diff {number}` or `git diff base...head` | Every changed file, every hunk |

### Severity Tags

| Tag | Criterion | Author Response |
|-----|-----------|-----------------|
| `[MUST]` | Any branch of the MUST tree below | Must fix before merge |
| `[SUGGEST]` | Real but non-blocking; passes the probe gate below | Strong recommendation |
| `[Q]` | Intent unclear, spec clarification needed | Confirm before deciding |
| `[IMO]` | Personal preference, equivalent alternatives | Author decides |
| `[NITS]` | Typo, formatting, trivial style | Fix if convenient |

### Severity Decision Tree (permanent axis — kouiso directive 2026-07-23)

**Step 0 — verify impact FIRST.** Severity comes from the VERIFIED impact of merging
this PR into production today, never from how alarming a finding's description sounds.
Cross-repo + spec cross-check is mandatory before assigning severity — a one-repo
reading gets impact wrong (real case: a "paywall defeated" MUST-tone finding was
cosmetic because the API already blurred server-side). NEVER inherit a bot's
(Devin/CodeRabbit) severity label or alarm language — bot findings are research input;
re-derive severity from verified impact. Bots miscalibrate in BOTH directions:
cosmetic issues written in MUST-tone AND real mischarge bugs tagged medium.

**MUST = any ONE of:**
- a. Money wrong NOW (mischarge, paid-but-not-delivered)
- b. Security / authorization / paywall breach
- c. Core feature broken in production
- d. Old-client breakage or rollout hazard
- e. PR-INTRODUCED structural damage: the NEW code breaks foundational design —
  layering violation, duplicated source of truth, wrong state ownership, objective
  perf anti-pattern on real data paths (N+1 query-in-loop, O(n²) nested loops on
  hot paths — these lose readability AND performance, so they are not taste).
  Pre-existing debt is NEVER MUST: propose separately as follow-up (§2.1).
- f. 画面・API・CLI・CI の設定など動きが変わる PR で、今の版（head）で撮った実機か実行の証拠が PR 本文かコメントに無い。証拠の形は、前後の動きは動画、静止点は注釈つきの画像、CLI・CI はログ。
- g. 使う人に見える物（画面・文言・リンク・通知・操作の手順・制限）か、後で手入れが要る物（設定項目・CI を止める検査・hook・決まり）を、出どころの無いまま足す・変える・外す。見方は Appendix A の「根拠の無い変更」。
- h. TypeScript の検査を切るコメント（`oxlint-disable`・`eslint-disable`・`biome-ignore`・`@ts-ignore`・`@ts-expect-error` など）を、差分で新しく足す。外すのは2つだけ。生成の道具が出すファイルの中の物と、規則が止める書き方そのものが仕様で要る所（制御文字を弾く正規表現など）で理由を同じ所のコメントに書いた物。`any`・非 null の `!`・型の検査を切るコメントは、理由があっても外さない。

**SUGGEST gate (kouiso 2026-07-23) — emit ONLY when ALL THREE hold:**
1. Introduced by THIS PR's diff (PR起因) — never pre-existing code
2. FAILURE-SCENARIO MANDATE: you can write ONE concrete sentence of the form
   "when X happens, Y breaks" (e.g. "サーバー側で価格を変えた瞬間、表示は5ptのまま
   別の額が引かれる"). If no such sentence exists, the finding is taste → SILENCE.
   The scenario sentence MUST appear in the comment body. UX-confusion without
   breakage does not qualify.
3. Small enough not to delay the release

The bar is IDENTICAL whether the PR has MUSTs or is clean — no piggyback leniency
(rejected by kouiso 2026-07-23: presence of other findings must never change what
qualifies as a finding).

**Out-of-scope-fix rejection**: even when the PROBLEM is PR-introduced, REJECT the
finding if the correct fix belongs to another responsibility boundary (another repo,
an API schema change, a design requirement the spec itself does not ask for).
Real case: "5pt" copy hardcoded by the PR, but the true fix (server-driven pricing)
is a cross-repo schema design change and the spec fixes the price at 5pt → rejected.
A finding whose fix cannot land in this PR is not a review comment on this PR.
この PR が既存の利用側を壊す指摘は、壊さない形に変える直しがこの PR でできるので、利用側が別の repo でも、この決まりでは落とさない。

**Pre-existing debt found during review: drop it entirely** — no comment, no issue,
no report section (kouiso 2026-07-23; within PR review this overrides the generic
scope-out-proposal habit). Review attention stays on this PR's diff.

**Author-independent bar**: same criteria whether the author is AI or human — judge
the content, never the author. AI-author nuance: author fatigue is NOT a cost, so
never soften a real finding for AI authors; but the scarce resource becomes review
round-trips and orchestrator attention — hence the piggyback rule in gate 3.

**Preference-level findings** (if-chain vs filter/map taste, naming taste, style with
no runtime or maintenance impact): do not emit at all — as nit-floods erode review
trust and bury the important findings.

**Suggestion-block mandate (kouiso 2026-07-23)**: every finding whose fix is
expressible as concrete replacement lines at the anchored location MUST carry a
GitHub ```suggestion block (anchor the thread across the full multi-line span with
startLine..line when the expression spans lines). Verify referenced fields/symbols
exist at runtime before suggesting (e.g. grep the mapping actually populates the
field). When the fix is NOT expressible (infra/config change, rollout process,
cross-component refactor), state the fix direction in prose and why no suggestion
block is attached.

### Examples

#### Correct

```
"I read the diff and confirmed 2 issues:

[MUST] src/auth/guard.ts:42 — JWT expiry not checked. Token validation passes for expired tokens.
Evidence: Line 42 calls `jwt.decode()` not `jwt.verify()`. Production impact: expired tokens authenticated.

[SUGGEST] src/user/service.ts:88 — N+1 query in loop. Prisma findUnique called per iteration.
Evidence: Line 88 inside forEach. Impact: O(n) DB calls for n users."
```

#### Prohibited

```
# Pass-through (banned)
"CodeRabbit found these 8 issues: [copy-paste of CodeRabbit output]"

# Inflation (banned)
"While not critical, you might consider renaming this variable for clarity."

# No diff read (banned)
"Based on my understanding of the codebase, this PR likely has type safety issues."

# Inflated severity (banned)
[MUST] for a style suggestion that has no runtime impact
```

### Forbidden

| Do NOT | Do Instead |
|--------|-----------|
| Present subagent findings without reading diff | Read diff → filter each finding → report verified subset |
| Include findings you cannot ground in a file line, or in the PR's own text / settings（本文・タイトル・証跡・紐づけ・milestone・担当者などの今の値） | Remove the finding |
| Use "so what" findings to appear thorough | Delete. 0 findings is trustworthy |
| Resolve review threads without reading the comment body | Read body → evaluate content → decide per-thread |
| Flag project-wide patterns as PR-specific bugs | Search codebase: if pattern appears 5+ times it is convention |
| Say "diff unavailable" and skip review | Use `git diff`, `git show`, or read files directly |

---

### CodeRabbit

CodeRabbit のスレッドに触る前に、必ず skill `coderabbit-review` を読んで従う。手順はあれが唯一の正本。

---

### [review-integrity — Origin Incident + a/b/c Deletion Test]

### Origin Incident (2026-03-27)

PR review delegated to subagent. 15 findings (MUST 8 + SUGGEST 7). After reading the actual code:
- Round 1: All MUSTs eliminated → 5 SUGGESTs remained.
- Round 2: All SUGGESTs eliminated → 0 findings.

Root causes: (1) subagent report accepted without reading diff, (2) "need to find something" bias, (3) verification disguised as "discussion."

### Three-Condition Deletion Test (from review-integrity)

NEVER include a finding WHEN it meets ANY of these three conditions:

(a) The finding has no measurable impact on correctness, security, or maintainability (author response = "so what?").
(b) The same pattern appears unmodified in 3 or more other files in the repo (consistent pattern, not a defect).
(c) The suggestion is a functionally equivalent alternative: not demonstrably safer, faster, or more readable by a concrete criterion.

IF any condition is true THEN delete the finding before output. Zero genuine findings is a valid and trustworthy review result.

**Detection Criterion**: Review finding included in output AND no diff-reading tool call (`get_pull_request_files`, `git diff`, `Read` on changed files) executed before outputting review results = VIOLATION.

---

## Workflow

Phase order: 0.5 → 1 → 1.5 → 2 → 3 → 4 → 5.

- **Phase 0.5**: Scope confirmation (related-PR detection + Issue status filter)
- **Phase 1**: Gather PR context + Coverage Report
- **Phase 1.5**: External resource fetch gate (self-fetch first, kouiso copy-paste fallback)
- **Phase 2**: Multi-perspective subagent review + Coverage Matrix gate + Codex adversarial cross-review (2d, Claude subagent fallback)
- **Phase 3**: Classification + filtering + summary (3a / 3b / 3b.5 / 3c-existing-posted / 3d / 3e)
- **Phase 4**: Per-finding build + posting (4a comments / 4b LGTM Approve)
- **Phase 5**: Self-review (post-post verification)

### Phase 0.5: Scope Confirmation (Mandatory before everything)

For each candidate PR, decide whether it enters the review scope.

#### 0.5a — Issue status filter (memory: レビュー scope 決定)

Before any review work, fetch each PR's linked Issue and exclude PRs that fail any of these:

| Filter | Exclude condition |
| --- | --- |
| PR `isDraft` | true → exclude (WIP) |
| 今の head への判定 | 下の「今の head への判定で外す」の表で決める（`reviewDecision` は問わない） |
| Linked Issue project status | NOT `Code Review` → exclude (not ready) |

Issue status fetch is a 2-step process: PR → linked Issue node ID → Issue's project items.

```bash
# Step 1: get PR metadata + linked Issue node IDs
gh pr view <PR_NUMBER> --repo <OWNER/REPO> --json isDraft,reviewDecision,closingIssuesReferences,headRefOid,reviews
# closingIssuesReferences gives Issue numbers; resolve to node IDs:
gh api graphql -f query='{
  repository(owner:"<OWNER>", name:"<REPO>") {
    issue(number: <ISSUE_NUMBER>) { id }
  }
}' --jq '.data.repository.issue.id'

# Step 2: query that Issue's project items for the Status field
gh api graphql -f query='{
  node(id: "<ISSUE_NODE_ID>") {
    ... on Issue {
      projectItems(first: 10) {
        nodes {
          fieldValueByName(name: "Status") {
            ... on ProjectV2ItemFieldSingleSelectValue { name }
          }
        }
      }
    }
  }
}'
```

**今の head への判定で外す**: 作った AI とは別のレビュー役が出した review のうち、`commit.oid` が今の `headRefOid` と同じで、`body` に下の印のどれかがある物を探し、一番新しい1つを見る。表は上から順に当て、最初に当てはまった行で決める。

| 一番新しい review の印 | 扱い |
| --- | --- |
| 無い（review が無い・古い head への判定だけ・Approve だけで判定の行が無い） | 見る |
| 判定の後に bot の指摘が付いた（下の「判定の後の bot の指摘」のコマンドで探す） | 判定済みの対象から外さず、もう一度見る |
| `Cross-review unavailable:` か「反証役: 未実施」のように、反証が未実施と書いてある（「判定: must 0件」が並んでいても、この行に当てる） | 外さない。2d を回せるようになっていれば、もう一度見る。まだ回せなくても、「判定: must N件」（N は1以上）が並んでいて、その review より後に作者の動きがあれば見る。どちらでもない時は同じ head に review を重ねず、「反証待ち」と報告する |
| 「判定: must N件」（N は1以上）か `レビュアー異議あり:` | その review より後に作者の動きがあれば見る。無ければ外し、「作者待ち」と報告する |
| 「判定: must 0件」か、結論の行の「must 0 件」 | 外す。マージの条件に数えられる判定が済んでいる |

- 作者の動きは、PR の作者の名義で付いたスレッドか PR への書き込みと、PR の本文の更新。新しい commit が来た時は head が変わるので、表の1行目に当たる。
- 作者とレビュー役が同じ名義の時は、レビュー役が出した物（review とそのインラインの指摘、出し直し、`@<author>` を付けた bot への返信、`レビュー役の確かめ:` の書き込み）を作者の動きに数えない。bot の書き込みと、bot による本文の更新も数えない。bot の指摘は作者の動きと分けて、表の2行目で見る。
- 今の判定がある事を分かったうえで、もう一度見るよう頼まれた PR は、この表では外さない。
- 外した PR と「反証待ち」の PR は、番号と理由を1行ずつ報告する。

```bash
# 作者の動き: 上の review の submittedAt より後の物だけを見る
gh api --paginate repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/comments --jq '.[] | [.user.login, .created_at, .pull_request_review_id, .in_reply_to_id, .body] | @json'
gh api --paginate repos/<OWNER>/<REPO>/issues/<PR_NUMBER>/comments --jq '.[] | [.user.login, .created_at, .body] | @json'
gh api graphql -f query='{ repository(owner:"<OWNER>", name:"<REPO>") { pullRequest(number: <PR_NUMBER>) { author { login } lastEditedAt editor { login } } } }'
# 判定の後の bot の指摘（対象を選ぶために使う）。<SUBMITTED_AT> と <REVIEWER_LOGIN> は、上の review の submitted_at と、reviews の API が返す user.login
# 1本目は行に付いた新しい指摘、2本目は本文のある review、3本目は PR の会話欄の書き込み。本文を読み、指摘が無い物は数えない
# bot は会話欄の同じ書き込みを後から書き換えるので、3本目は updated_at で比べる
gh api --paginate repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/comments --jq '.[] | select(.user.type == "Bot" and .user.login != "<REVIEWER_LOGIN>" and .in_reply_to_id == null and .created_at > "<SUBMITTED_AT>") | [.user.login, .created_at, .path, .body] | @json'
gh api --paginate repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/reviews --jq '.[] | select(.user.type == "Bot" and .user.login != "<REVIEWER_LOGIN>" and .body != "" and .submitted_at > "<SUBMITTED_AT>") | [.user.login, .submitted_at, .body] | @json'
gh api --paginate repos/<OWNER>/<REPO>/issues/<PR_NUMBER>/comments --jq '.[] | select(.user.type == "Bot" and .user.login != "<REVIEWER_LOGIN>" and .updated_at > "<SUBMITTED_AT>") | [.user.login, .updated_at, .body] | @json'
```

**Exception**: a related-PR pair (Phase 0.5b) may include a Draft side. Report to kouiso for judgment instead of auto-adding.

#### 0.5b — Related-PR autodetect (cross-repo)

For each surviving candidate PR's author, search all in-scope repos for paired/companion PRs. **NEVER wait for kouiso to ask "are there related PRs?".**

Cache by author to avoid duplicate calls:

```bash
gh pr list --repo example-org/<each_repo> --author <author> --state open --json number,title,headRefName,reviewDecision,updatedAt,isDraft
```

Repos in scope: pull them from the owner, do not hardcode a list.

```bash
gh repo list <owner> --limit 200 --json name,pushedAt
```

Use every repo pushed in the last 90 days. If the query fails, do NOT quietly fall back to a
narrower set — ask kouiso which repos to search.

Classify a found PR as a likely pair if ANY of:

- Branch name match (e.g., `feature/723_welcome-time-sale` across native + api)
- Same issue number `#NNN` in title/body
- Same parent epic via `closingIssuesReferences` chain

見つけた PR にも 0.5a の「今の head への判定で外す」を当てる。外れる PR はマージ順を見るためだけに表へ載せ、レビューはし直さない。

**Surface ALL detected pairs to kouiso at scope confirmation** with a table:

```
| candidate PR | detected related PR | pair signal | reviewDecision | isDraft |
```

The pair becomes a single bundle. Merge order decision goes to kouiso (typically backend → frontend, but feature-flag scenarios may invert). If any pair PR is DRAFT / unmerged / has conflict → flag as merge blocker for the bundle.

**Detection criterion (mechanical)**: for a candidate PR's author, `gh pr list --author <X> --state open` was not run against every repo the owner query returned, before scope confirmation → violation.

**Why**: 2026-05-24 incident — native#1494 / #1546 merged but api#1127 / #930 (same author, same branch) ignored. Half-deployment risk.

### Phase 1: Gather PR Context

**Step 0 — run this before anything else. It is the first command of the whole review:**

```bash
${CLAUDE_SKILL_DIR}/assets/spec-fetch-coverage.sh <owner>/<repo> <pr-number>
```

It performs steps 1, 2, 3 and 6 below in one call (metadata, diff, every comment surface, every
linked issue body + all its comments recursed 2 levels) and writes them under the `raw:` directory
it prints. Read them from there; do not re-fetch by hand. Its stdout is the Phase 1b coverage
report. Steps 1-6 below describe what it collects and where — they are not a second pass.

Detection: `gh pr view` / `gh pr diff` was called before this script = VIOLATION (ordering).

Then execute the remaining steps of the pre-read (Steps 1-6 below):

1. PR metadata including `headRefOid` (used by Phase 5 push-detection) — already in `raw:/pr.json`:
   ```bash
   gh pr view <PR_NUMBER> --repo <OWNER/REPO> --json title,body,headRefName,baseRefName,headRefOid,changedFiles,additions,deletions,author,closingIssuesReferences,isDraft,reviewDecision
   ```
2. Full diff: `gh pr diff <PR_NUMBER> --repo <OWNER/REPO>`
3. All existing review comments (human + bot + PR author self-comments + the reviewer's own past posted comments):
   ```bash
   gh api repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/comments
   ```
4. Existing submitted reviews (the reviewer's own past reviews on this PR, for Phase 2e):
   ```bash
   gh api repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/reviews
   ```
5. CodeRabbit and other bot reviews
6. Linked Issue body + comments, parent epic body + comments

#### 1a — Recursive spec fetch (memory: 仕様再帰の対象範囲)

Recurse into spec references until **no new URL or path appears**. Targets:

- URLs in PR body / Issue body / all comment bodies / linked SBI / PBI / parent issue / CodeRabbit threads + replies
- **Path references** in the form `<repo>/<dir>/.../file.ts:42` — fetch the file at the specified line
- Notion long-term plan migration: <Notion の仕様書の URL>

Recurse depth ≥ 2 levels. Stop only when a full pass yields zero new URLs / paths.

取得したものは1行ずつ `~/.claude/state/review-pr/<owner>__<repo>__<num>.fetched` へ append する。
参照側の一覧（PR本文・linked issue から拾った `#N` / Notion / Figma の URL）は同じ場所に
`.refs` として置く。取得漏れは `.refs` と `.fetched` の差分で見る。

**Exception**: `closingIssuesReferences` empty AND chore-only PR → recursion exempt.

### 指摘は裏を取ってから出す。判断は自分で決める

Every finding carries two more items.

- 裏取り — name at least two of: **履歴**（その値を誰がいつ入れたか。`git log -S` で読む）
  / **全件**（同じ書き方がリポジトリに何箇所あるか。N of N で数える）/ **代替**（他の直し方が
  在るか、無いことを確かめたか）。値を読んだだけの指摘は出さん。
- 判断 — 書き出しは `自分で決めた: …` か `持ち主判断が要る理由: …` のどちらか。
  後者は、自分が何を調べて何が決まらんかったかを書いた時だけ通る。

**時間をかければ決まることは、自分で決めて結論だけ出す。** ワシの1分は依頼者の30分に相当する。
聞く行為そのものが、この輪の中で一番足りてへん資源を使う。だから「AとBどっちにする？」は、
自分の時間を追加で使っても決まらんと分かった後の最後の手段や。

Detection: a finding was delivered AND its 裏取り names fewer than two kinds = VIOLATION。
Detection: a finding handed the decision over AND did not name what was already tried = VIOLATION。

Origin: 2026-08-25 — 1レビューで3件が外れた。ラベルを履歴を読まずに「漏れ」と呼び、
`refetchOnMount` の指摘を全件数えずに捏造し、通信量の筋を取り下げの勢いで一緒に捨てた。
どれも依頼者が1往復使って潰した。「私の1分に対してあなたの30分。私の判断能力思考能力を
それだけ差があっても使うべきでは無い」。

### 時間とキャッシュに触る差分は、待ちより通信が遅い場合を必ず書く

WHEN the diff contains any of `sleep` / `setTimeout` / `invalidateQueries` / `isFetching` /
`loading` / a minimum display duration
THEN the review must state these three, or it is not finished:

1. **待ちが終わった瞬間の画面状態。** ぐるぐるが見えたことは、その後の表示が正しいことを何も
   証明せん。0.4秒の待ちが明けた時点でデータが届いとるかを別に書く。
2. **通信が待ちより遅い場合。** 手元は速いので必ず通る。3G相当に絞って踏む（DevTools の
   throttling で足りる）。踏めん時は「速い経路だけ確認」と書く。速い経路の結果を全体の結論にせん。
3. **`invalidateQueries` だけの箇所は「再取得が終わるまで古い表示」と書く。** invalidate は
   再取得の発火であって完了やない。`setQueryData` で即時に書く手が在るかを併せて見る。

**`invalidateQueries` が在ることを「整合する」の証拠に使わへん。** 整合するかは「いつ」で決まる。

Detection: the diff touched any of the tokens above AND the review did not state the state at the
moment the wait ends = VIOLATION。
Detection: a hypothesis was refuted using the presence of `invalidateQueries` AND the timing was
never measured = VIOLATION。

Origin: 2026-08-25 — 最低表示時間を足した差分を「通信中表示が出る」で合格にした。実際は
`onSuccess` が invalidate だけで、再取得が待ちより遅い回線では、ぐるぐるが消えた直後に未登録
表示へ戻っとった。しかも同じファイルの invalidate 2行を根拠に、自分の仮説を棄却しとった。
別のエンジニアが3G相当で再現させ、`setQueryData` 1行で直した。

### 1件聞かれたら、その集合の全件を出す

WHEN the requester asks about one item — one file, one commit, one finding, one ticket — that
belongs to a set you can enumerate
THEN answer with **every member of that set and its state**, not just the one asked about.

BECAUSE 1件ずつ答えると、残りを引き出す質問が依頼者の側に積まれる。往復1回ごとに、この輪で
一番足りてへん資源が減る。判断の材料を揃えて出すのがワシの仕事で、質問して集めるのは依頼者の
仕事やない。

さらに、**レビュー中に自分が押した差分は台帳にして、聞かれる前に出す。** 対象ブランチごとに
`<commit> <一行説明> / 戻し方: git revert --no-edit <sha>` の形。1件でも黙っとったら、
次にそのファイルを開いた依頼者が「なにこれ」から始めることになる。

Detection: the requester asked about one member of an enumerable set AND the reply did not list the rest = VIOLATION。
Detection: a commit authored during the review sat on the requester's branch AND was not listed before they found it = VIOLATION。

Origin: 2026-08-25 — レビュー中に自分の判断で2本のコミットを依頼者のブランチへ押し、どちらも
申告せんかった。1本目を見つけられて「なにこれ」と聞かれた時も、その1本だけ答えて2本目を
出さんかった。同じ形で、ラベル・指摘・チケットの状態も1件ずつしか出しておらず、
「やっぱり私がちゃんと判断しないとダメだ。判断しやすいように情報を持ってこないのがいけない」
と言われた。

### 指摘は、今日この案件に入った人にも読めるように書く

用語は、指摘に出てくる専門語を**1行で開く**。
例: `invalidate = 再取得の号令。データが届くのはその後` / `楽観更新 = 通信の返事を待たずに先に画面を変える`。

**読み手は今日この案件に入ったエンジニア。** ファイル名を出す時は何をする所か1句添える
（`useSwipePostStream.ts`（横スワイプで次の投稿を出す時の一時保管））。番号だけの参照は禁止で、
`#21096`（プレイリストのリクエストを5分キャッシュで削った対応）のように毎回中身を添える。

Detection: a finding has no one-line gloss for its technical terms = VIOLATION。
Detection: an issue or PR number appears with no gloss of what it is = VIOLATION。

Origin: 2026-08-25 「今日参画してなんもわかってないエンジニアにする説明を徹底して」。

### 出す前に、受け取ってからの手数を数える

情報が揃っとることは合格条件やない。受け取った人が**何回手を動かすか**が合格条件や。
成果物を出す直前に3つ数えて、どれも最小になってから出す。

| 数えるもの | 最小の形 |
|---|---|
| 貼る回数 | **貼る先が1つなら1ファイル。** 参照する資料は付録として同じファイルに入れる。別添えにせん |
| 開く回数 | 1画面で読み切れるか。別ファイルへ「詳細はこちら」と飛ばさへん |
| 判断の数 | 調べれば決まることは自分で決める。残す判断は0を目指す |

**貼る先が複数なら、その数だけファイルを分ける**（例: 提出先が別ページのQA資料3本は3ファイルが正しい）。
分ける／まとめるは、内容の切れ目やのうて**貼る先の数**で決まる。

Detection: two or more files were sent AND they were meant to be pasted into one destination = VIOLATION。
Detection: a deliverable referenced a second file the receiver has to open = VIOLATION（付録として同梱する）。

Origin: 2026-08-25 — handoff と Notion 仕様書を2ファイルで送った。
「ほらそういう所からだよ、2枚なんてコピペしずらいに決まってるじゃん」。
同じ形で、1件ずつ答えて残りを質問で引き出させ、判断も回しとった。情報の完全さだけを見て、
受け取り側の手数を一度も数えてへんかった。

#### 1a-2 — Chain integrity, per SBI (not per PR)

For every SBI under the PBIs in scope, print one row before Phase 2:

```
#<sbi> <state>/<stateReason> parent=<pbi> PR=<closes-ref or NONE> Status=<project field or NONE>
```

Then check three things mechanically, one row at a time:

- **1 PR = 1 SBI.** Two SBIs whose work shipped in one PR means one of them is a redundant
  ticket, not a missing link. Say which one, and say it is redundant.
- **Every open SBI carries a PR reference and a project Status.** `NONE` in either column is a
  finding on its own — the board lies while it is empty.
- **Every closed SBI carries a comment saying why.** A close with no reason is unreadable a week
  later, whether the ticket was wrong or the work was done.

Reading the PR diff does not produce these rows. `closingIssuesReferences` is empty for a stacked
PR whose base is not the default branch, so an empty column is not proof of a missing `Closes` —
read the body before calling it missing.

Detection: a review reported findings AND the per-SBI rows above were never printed = VIOLATION.

Origin: 2026-08-25 — 4本のPRの中身とQA資料だけを見て、SBI↔PR の紐づけと Project Status を
1件ずつ見んかった。余分なSBI1本、紐づけ無し3本、Status未登録6本、Backlog のまま放置1本を
全部見落とし、指摘された。差分を読む工程と、台帳が正しいかを見る工程は別物や。

#### 1b — Coverage Report (the FIRST command of any review, before reading any diff)

Do not fetch specs by hand and do not write this table by hand. Run:

```bash
${CLAUDE_SKILL_DIR}/assets/spec-fetch-coverage.sh <owner>/<repo> <pr-number>
```

Its stdout **is** the coverage report — paste it verbatim. It resolves every linked issue
(closingIssuesReferences **plus** issue URLs found in the PR body and in every comment, recursed
2 levels), pulls each one's body and **all** its comments paginated, and lists every external URL
it saw as `❌ 未取得`. Exit 0 = `ALL_FETCHED`, exit 3 = `GAPS_PRESENT` → Phase 1.5 is required.

Writing the table by hand is banned: hand-fetching 13 linked issues is ~26 round trips, so under
time pressure the fetch gets trimmed and the table gets written from memory of what was probably
there. The script makes full fetch one call (~15s), so the cheap path and the correct path are the
same path. **`GAPS_PRESENT` → do NOT post; close the gaps in Phase 1.5 first.**

Detection: any review finding was stated before this script's output appeared = VIOLATION.
Detection: a coverage table appears in the output but no invocation of the script precedes it = VIOLATION.

Origin: 2026-08-09 kouiso 「さいきてきにみてくれなくてコレやり直し実はさん回目なんですけど」。
example-org/example-web#3193 で3セッション連続、Phase 1a の再帰を途中で止めたまま指摘を出し、
指摘されてから「考慮漏れでした」と後追いした。Phase 1a/1b はどちらも「手で書く宣言」やったので、
省いても何も検知されんかった。

コメント行が `✅` になるのは `R == N` の時だけ。数字なので、本文行の素の `✅` みたいに
流されへん。決定は本文やのうてコメント欄に載る。

**分母は手で数えへん。レビューの最初のツール呼び出しがこれ。** 差分を1行読む前に走らせ、
出力をそのままチャットへ出す。これが Coverage Report の `❌` 側の正体で、ここに出た `[ ]` が
埋まるまで approve / 指摘なし / マージ可否を1文字も言わへん。

```bash
${CLAUDE_SKILL_DIR}/assets/coverage-denominator.sh <owner/repo> <pr> [<pr> ...]
```

出るもの: レビュー/会話コメントの件数、PR本文の外部リンク(Figma/Slack/Notion)、
`closingIssuesReferences` **と PR本文の Closes/Refs 両方**から起こした紐づきIssue、その親Issue、
各Issueのコメント件数。`R/N` の N はここが出す。R は自分で埋める。

埋められへんものが1件でも残ったら、**その場で** Phase 1.5b の AskUserQuestion を出す。
黙って進んで後から白状するのは違反。

**決定的な事実を先に見つけても、この手順は消えへん。** 「変更要求のあとコミット0本」「CIが赤」
「まだDraft」は結論が何かを決めるだけで、仕様を読んだかは決めへん。速い答えを求められるほど
分母の要求は上がる。下がらへん。

Detection: approve / merge / 指摘の有無 の結論が kouiso に届いた AND 上のスクリプト出力が
先に出てへん = VIOLATION。
Detection: kouiso が結論の後に「仕様は見た？」「PBIは？」と聞く必要があった = VIOLATION。

Origin: 2026-08-10 kouiso 「いいえみてへんですじゃないだろ。」(#3193) → 同日 kouiso
「私の意図をちゃんと正確に汲み取らず自分ファーストな動きが多い」(#3317/#3320)。
1回目の修正はこの位置への**散文追記**やった。それが同じ日のうちに同じ形で破られた
(結論を2回出し、kouiso に「全部見たか」と聞かれて初めて Issue コメント・Figma・Slack の
未取得を白状した)。散文の義務は「読んだつもり」を止められへん。止まるのは、読むべきものの
総数が先に**数字で**出とる時だけ。だから2回目の修正は文章やのうてスクリプトにした。
手で数えた時に落ちたのは example-site#17954(Refsのみで未紐付け・コメント2件に決定ログ)、
example-site#20983(baseが別PRで未紐付け)、example-site#19344(親のブロッカー・コメント2件)、Figma2枚、Slack1本。

### Phase 1.5: External Resource Fetch Gate (Mandatory before Phase 2)

If Coverage Report has `❌` rows, resolve them before Phase 2. "External resource" covers ALL fetch-required sources: Slack, Google Docs, Confluence, internal wiki, images, videos, audio, embedded design previews, third-party dashboards, any URL or path whose content is not yet in parent context.

#### 1.5a — Self-fetch with trial-and-error (memory: 取得失敗 trial-and-error)

For each `❌`, try every applicable path before asking kouiso. Premise: "Failure = my approach is wrong", not "environment is broken".

Trial order:

1. **Enumerate the connected tools for that resource type FIRST, then try them all.** Run
   `ToolSearch` with the resource name (`figma`, `notion`, `slack`, `drive`) and count the servers
   it returns. Several distinct MCP servers can reach one vendor and they carry SEPARATE
   credentials — Figma alone is reachable via `mcp__figma__*`, `mcp__figdiff__*`
   (`inspect_node` / `list_figma_frames`, its own `FIGMA_TOKEN`), and `mcp__claude_ai_Figma__*`.
   One server's 403 says nothing about the others. The names in this file are an example list,
   never the ledger: the ledger is what `ToolSearch` returns in THIS session.
1b. **Figma は MCP が落ちとっても REST で取れる。** トークンの置き場は3つ: `~/.figdiff/credentials.json`
   （figdiff サーバの資格情報。2026-09-14 に有効やった）/ 1Password の `Figma` アイテム（2 vault）/
   `.mcp.json` の `FIGMA_API_KEY`（2026-09-14 時点で 403）。`X-Figma-Token` ヘッダで
   `GET /v1/files/<key>/nodes?ids=<node>` と `GET /v1/images/<key>?ids=<node>&format=png` を叩く。
   「MCP が繋がらん」「保存済みキーが 403」で止めるのは、この3つを試してへん限り VIOLATION。
2. URL format variations: re-parse URL, extract ID differently, try canonical form
3. `mcp__playwright__browser_navigate` for public pages, `gh api` for GitHub-hosted assets
4. `gh api` / `gh search code` for content embedded in repos
5. Kouiso-shared alternative URLs / migration destinations (e.g., Notion long-term plan link above)

Each PR's URL is attempted independently. If one PR's URL is stuck, move on to other PRs — do NOT block.

Detection: 「取得できへん」と報告した AND その資源種別について `ToolSearch` の全件列挙が無い = VIOLATION。
Detection: 1つのMCPサーバの 403/401 を、そのベンダー全体が取得不能である根拠に使った = VIOLATION。

Origin: 2026-08-27 — example-web#3539 のレビューで `mcp__figma__*` が 403、1Password CLI が
Service Account Deleted やったのを見て「Figma は取得不能」と報告した。同じセッションに
`mcp__figdiff__*` が別トークン付きで繋がっており、`inspect_node` で一発で取れた。
kouiso「FIgmaはあんたさすがにとれないの？」「figma のmcpつながってるんだからそれはいけるでしょ」。
「未着手の道があれば VIOLATION」の規則は既に在ったが、この trial order の例示リストを台帳として読んだせいで流れの外に落ちとった。

#### 1.5b — Structured failure report (only after all attempts exhausted)

When self-fetch fully fails for one or more URLs, print this report and ask kouiso for a decision:

```markdown
## 取得失敗報告

| # | PR | URL or path | source | tried tools | failure reason |
|---|---|---|---|---|---|
| 1 | <repo>#<num> | <full-url> | Notion | mcp__notion / playwright / gh api | 403 |
```

Then ask kouiso (single AskUserQuestion call with these options, in plain Japanese):

- A: kouiso が中身をコピペで渡す
- B: 取得不可のまま review 続行 (代替情報なしを明示)
- C: 代替 URL / path を kouiso が提示
- D: この PR を scope から外す

**リンクは選択肢より先に渡す。** AskUserQuestion の本文に、開けんかった URL を1行ずつそのまま
貼る。表を出したから本文では省略してええ、にはならん。kouiso が最初に要るのはリンクで、選択肢は
その後。詳細は skill `rule-state-why-before-asking`。

Detection: 取得失敗について AskUserQuestion を出した AND その本文に full URL が入ってへん = VIOLATION。
Detection: 取得失敗報告の表を出さずに AskUserQuestion へ進んだ = VIOLATION。

Origin: 2026-08-24 example-org/example-web #3465/#3466/#3471。Notion 仕様書と Slack スレッドが
ログイン壁で開けず、A/B/C/D は出したが URL を貼らんかった。kouiso 「/forge そういう時はリンクを頂戴。」

**Prohibited**:
- Self-marking `[fetched-by-user-override:]` (override is kouiso-only)
- Skipping Phase 1.5a and going straight to AskUserQuestion (zero-user-burden violation)
- Treating "external" as Notion / Figma only — the rule covers EVERY non-fetched reference

#### 1.5b-2 — 見た目だけの参照は、見た目を触らん差分を止めへん

WHEN `❌ 未取得` に残ったのが Figma / デザイン画像 だけ AND その差分に描画行（component / style / copy /
layout）の変更が1行も無い（判定条件・型・データの向き先だけ）
THEN AskUserQuestion は出さん。`.refs` の該当行を `# design-only: <URL> — diff touches no rendered line`
に書き換えて、レビュー本文の「どこまで調べたか」に URL・試した道・「見た目を変えん
差分なので照合対象外」を1行で残す。描画行が1行でも在るなら従来どおり 1.5b で聞く。

BECAUSE 「答えが結論を変えん質問」は、この輪で一番足りてへん資源を使うだけや。今回の質問は本文に
自分で「結論は Figma の中身で変わらん」と書いとった。書いた時点で、聞く理由が消えとる。

Detection: AskUserQuestion の本文に「結論は変わらん」「影響せん」と書いた AND それでも聞いた = VIOLATION。
Detection: Figma 未取得で聞いた AND 差分に描画行の変更が無い = VIOLATION。

Origin: 2026-09-14 判定条件3行だけの PR のレビュー。サブIssue の Figma 1枚が取れず、
「Confidence: 差分の結論は Figma の中身で変わらん。Recommendation: B」と書いた上で A/B/C/D を聞いた。
依頼者「なんで？」。

#### 1.5c — Unresolved blockers

While any URL from this Phase remains unresolved (kouiso has not yet given A/B/C/D), carry one line
for it in the review report's 「どこまで調べたか」: `<repo>#<num>: <full-url> — tried <tools>`. Drop the line the moment
kouiso decides. Do not repeat it as a banner on every progress report.

**Exception**: PR has zero external references → no gate, no line.

### Phase 2: Multi-Perspective Subagent Review

**Pre-condition**: Phase 1.5 verdict = `ALL_FETCHED` (all `❌` resolved).

#### 2.0 — Complexity gate (decide subagent count)

Compute PR scale from Phase 1 metadata:

| PR scale | Definition | Subagent strategy |
| --- | --- | --- |
| Trivial | `changedFiles ≤ 3` AND `additions + deletions ≤ 100` | **Parent reviews directly** — no subagent spawn. Save tokens. |
| Small | `changedFiles ≤ 10` AND `additions + deletions ≤ 500` | 2 subagents: (1) Rules + Bugs + Type-safety, (2) Better-way + Perf + BizLogic |
| Medium | `changedFiles ≤ 30` AND `additions + deletions ≤ 2000` | **6 subagents** — one per review dimension (default below) |
| Large | beyond Medium | 6 subagents × N file groups. Each group ≤ 30 files. |

For Trivial scale, parent performs the full review itself using the same catalog and Coverage Matrix gate — skip §2a / §2b / §2c subagent orchestration and produce Matrix + findings directly.

#### 2a — Subagent invocation template (mandatory shape for Small / Medium / Large)

Launch one subagent per review dimension (or merged dimension pair, for Small scale). Each subagent must receive the actual PR diff content, not just file names.

**Before calling Agent**, parent must:

1. Read the category-code table under Phase 3a Check 1 of this file (the single source of the catalog; the 「レビュー基準」 section has no category rows) and copy its `[MUST]` / `[SHOULD]` / `[SUGGEST]` rows as literal markdown strings (call them `MUST_CATALOG`, `SHOULD_CATALOG`, `SUGGEST_CATALOG`). Also copy the whole `**MUST = any ONE of:**` list (a–h, including every condition and exception written in each item) verbatim as `MUST_CRITERIA` — category codes alone do not carry what h covers
2. Capture `gh pr diff <PR_NUMBER>` output as `PR_DIFF` (the literal unified diff)
3. Capture author self-comments from Phase 1 as `AUTHOR_COMMENTS`
4. Build `SPEC_BASELINE` from the **PBI**, not the SBI: copy the parent PBI's `AC` / `TO-BE` /
   `対象外(やらないこと)` sections **verbatim**, then append the SBI's items marked as
   `SBI主張` — labelled, so the subagent can tell them apart.

   **The PBI body alone is not the spec — its comment thread is.** Fetch every comment
   (`gh api repos/<owner>/example-app/issues/<pbi>/comments --paginate`) and append a
   `DECISION_LOG` to `SPEC_BASELINE`: one line per comment that decides a value, an item
   list, an ordering, a gating tier, or an out-of-scope call, as
   `<date> <author>: <decision verbatim>`. Sort ascending. **The latest decision wins over
   both the body and any earlier comment**, because bodies are edited late and comments are
   where the product owner actually changes their mind.

   Then check each finding against the log: when the implementation matches a *superseded*
   decision, the finding is "spec changed on <date>, implementation still on the old one",
   not "the implementer got it wrong". Those are different comments to write, and only the
   first one is true.

   Detection: a `SPEC_BASELINE` was built AND the PBI has ≥1 comment AND no `DECISION_LOG`
     with dates reached a subagent = VIOLATION.
   Detection: a finding contradicts the PBI body AND the comment thread contains a later
     decision on that same value that was never quoted = VIOLATION.

   The PBI is the spec of record. The SBI and the PR body are written by whoever implemented the
   change, so reviewing against them can only confirm the implementer agreed with themselves.
   A requirement the PBI puts out of scope, or an AC the SBI silently dropped, is invisible to a
   subagent that was handed the SBI as its spec.

   Detection: a review subagent was invoked without a `SPEC_BASELINE` block = VIOLATION.
   Detection: `SPEC_BASELINE` was assembled from the SBI or the PR body while a parent PBI
     exists = VIOLATION.
   Detection: the PBI was fetched in Phase 1 but its `対象外` list never reached a subagent
     = VIOLATION (fetching is not using).

   Origin: 2026-07-31 kouiso 「レビューの時はまず先にPBIの仕様を確認しないとダメです」。
   example-org 4PR のレビューで PBI example-app#1187 / #1843 を Phase 1 で取得済みやったのに、
   subagent へ渡した仕様は実装者が書いた SBI 本文から作っており、PBI の AC と対象外
   （「メッセージの種類」を含めない・公式アカウントのみは対象外・項目構成はさがす画面と
   #914 に一致させる）が照合基準に入ってへんかった。取得と使用が別物やった。

Then invoke:

```
Agent({
  description: "<dimension> review for <file-group>",
  subagent_type: "general-purpose",
  prompt: `
    You are reviewing PR <PR_URL> for ONE dimension: <dimension>.
    
    Files to review: <file-list>
    PR diff base: <branch>@<headRefOid>
    
    === PR diff (unified, authoritative source for line numbers) ===
    ${PR_DIFF}
    
    === Author self-comments (read before critiquing) ===
    ${AUTHOR_COMMENTS}
    
    === MANDATORY: Spec baseline (PBI verbatim = spec of record; SBI claims are labelled) ===
    ${SPEC_BASELINE}
    Judge the diff against the PBI's AC and 対象外. When the SBI or the PR body contradicts the
    PBI, the PBI wins and the contradiction is itself a finding.
    
    === MANDATORY: Severity catalog (use these exact category codes) ===
    [MUST] criteria (a–h, verbatim):
    ${MUST_CRITERIA}
    [MUST] catalog:
    ${MUST_CATALOG}
    [SHOULD] catalog:
    ${SHOULD_CATALOG}
    [SUGGEST] catalog:
    ${SUGGEST_CATALOG}
    
    === Your review dimension ===
    <one of: Rule violations / Bug & regression risk / Breaking change impact /
             "Better way to write" / Performance / Business logic correctness>
    
    === Output format (strict) ===
    1. Findings list — each finding has:
         - finding-id: <dim>-<seq> (e.g., perf-1)
         - file path + line range (from the diff above, never invented。付ける行が差分に無い指摘は、行の代わりに `PR 本文` などの場所かファイル名。原因の行が差分にあれば、その行)
         - catalog category code (e.g., DESIGN-DEEP-NEST)
         - symbol(s) involved
         - 1-2 line why
         - proposed fix (suggestion block-ready when possible)
         - evidence quote from the diff（付ける行が差分に無い指摘は、PR の本文やそのファイルの今の記述から写す）
    2. Coverage Matrix row for each file × this dimension:
         OK / <finding-id> / N/A
    
    === Constraints ===
    - Use ONLY line numbers that appear in the diff above; do NOT infer or guess
    - Do NOT propose changes outside the PR diff (scope violation)。ただし、PR そのものへの指摘と、この PR が原因で差分の外が壊れる指摘は、差分の外の直し方を書いてよい
    - If a finding has no catalog match → drop it（PR そのものへの指摘（本文・タイトル・テンプレ・証跡・issue の紐づけ・milestone・Status・labels・担当者など）と、この PR が原因で差分の外が壊れる指摘は落とさない。場所の書き方は上の Output format のとおり）
    - For [MUST] catalog, check the Exception clauses before flagging
    - Author's self-comments may explain intent; read them before critiquing
  `
})
```

Dimensions (one subagent each):

1. **Rule violations**: type safety, banned patterns, project conventions
2. **Bug and regression risk**: edge cases, null handling, state management
3. **Breaking change impact**: search ALL callers of modified interfaces/components
4. **"Better way to write"** (mandatory per memory: 「もっと良い方法はないか？」):
   - Duplicate literals (3+) → extract to constants
   - Duplicate logic blocks → extract to custom hooks / utilities
   - Existing utilities/libraries replacing hand-rolled implementations
   - Verbose conditionals / template literals simplification
   - Design patterns improving readability / testability / maintainability
   - Props / interface design
5. **Performance**: unnecessary re-renders, memoization, StyleSheet, inline objects
6. **Business logic correctness**: implementation matches Issue requirements

#### 2b — Subagent failure handling

| Failure mode | Action |
| --- | --- |
| Subagent times out / crashes | Retry once with identical prompt |
| Retry fails | Parent reviews that dimension directly, marks Coverage Matrix cells from own review |
| Subagent output malformed (no Coverage Matrix) | Parent re-prompts with explicit schema reminder; if still bad, retry from scratch once |

#### 2c — Coverage Matrix gate (mandatory before Phase 3)

Parent merges all 6 subagent matrices into one unified matrix:

| File | Rules | Bugs | Breaking | Better Way | Perf | BizLogic |
|---|---|---|---|---|---|---|
| `<path1>` | OK | OK | OK | <finding-id> | OK | OK |
| `<path2>` | <finding-id> | OK | OK | OK | OK | OK |

Gate requirements:

1. Every changed file in the PR diff appears as a row
2. Every cell is filled (no blanks) — `OK` / `<finding-id>` / `N/A`
3. If any blank → re-invoke the responsible subagent for that file × dimension
4. Only when zero blanks → proceed to Phase 3

**Role separation**: Coverage Matrix proves "every file × dimension was checked". Phase 3a does "each finding's catalog classification". They are NOT redundant.

#### 2d — Codex adversarial cross-review (Claude subagent fallback) (mandatory — ALL scales, including Trivial)

公開リポジトリでも、この 2d は省略しない。

- Devin Review と CodeRabbit の指摘は、Phase 2 の候補と同じ扱いで読み、この 2d の相互確認にかける。Devin Review は入力であって、2d を走らせる engine でも、2d の代わりでもない。
- bot の指摘の取り直しはこの節の手順だけを正本にする。2d の手順 3 の前・Phase 3e の判定の直前・投稿の直前に、`gh api graphql` の query（mutation は使わない）で `reviewThreads` を取り直す。
- bot がレビュー本文か会話欄だけに書いた指摘は `reviewThreads` に出ない。2d の手順 3 の前・Phase 3e の判定の直前・投稿の直前に、0.5a の「判定の後の bot の指摘」の2本目と3本目のコマンドも流す。この時の `<SUBMITTED_AT>` は `1970-01-01T00:00:00Z`、`<REVIEWER_LOGIN>` は投稿に使う login にする。指摘があれば、2d にかけてから 3a に入れる。前に読んだ後で書き換わった書き込みは、読み直す。
- 数える対象は、head を問わず isResolved=false の全スレッドと、resolve 済みでも Phase 4c の決め方で「未対応」になる bot のスレッドで、isOutdated のものは別に数を書く。W は 2d の異議の数なので、bot のスレッド自体は W に入れない。bot の指摘への 2d の異議が R3 を通って残った時だけ、その異議を W に数える。
- 2d の開始後に届いた bot の指摘があれば、それを 2d の相互確認にかけてから 3a に戻してトリアージし直す。取り直したスレッドは、Phase 3b.5 の重複判定でも Phase 1 の取得結果に加えて照合する（同じ指摘を別スレッドの下書きにしない）。
- 2d を回せない時（Fallback の「両方使えない」）も、`reviewThreads` の取り直しと Phase 3e 用の未解決数の取得はする。2d の出力行は `Cross-review @<sha>` か `Cross-review unavailable:` のままで、`Cross-review skipped` の行は作らない。

After the unified Coverage Matrix exists (2c for Small/Medium/Large; the parent's directly-produced matrix for Trivial), cross-examine the candidate findings with Codex (a second, independent engine) BEFORE Phase 3 triage; if Codex is unavailable, a fresh read-only Claude subagent that has not seen this review runs the same rounds. Purpose: (1) refute Claude-side false positives, (2) surface misses that Claude's systematic blind spots hide. Never Devin or Grok (kouiso 2026-11-10: 「devinは点検であんまりやくにたたないから君たちのチームで動いたほうがいいよ」「1でありつつclaudeかcodex」).

Procedure:

1. **Availability probe**: `codex --version` bounded to ~10s, and confirm no other Codex session is running for this project. Binary absent / non-zero / cap reached → Fallback.
2. **Isolated checkout, not the live worktree**: `git fetch origin refs/pull/<N>/head:refs/pr/<N>` then `git worktree add --detach .claude/worktrees/pr-<N> refs/pr/<N>`. The run gets its own disposable tree, so uncommitted work in the real worktree is untouchable. Remove the worktree when the lane closes.
   **Never place a worktree under the session scratchpad or anywhere else in `/tmp`.** That directory is wiped independently of git, so a session that dies before its cleanup step leaves a dangling worktree ref pointing at a path that no longer exists. Those orphans accumulate silently in the repo's worktree list. A durable path under `.claude/worktrees/` keeps the ref valid, so an abandoned worktree stays a normal removable worktree instead of becoming corruption to triage by hand.
3. **Payload via a prompt file, not inline args**: write the review prompt to a file (candidate findings with finding-id / file / line / category / 1-line why, plus the linked Issue gist and author self-comments). The diff is not pasted — the prompt tells the reviewer to run `git diff origin/<base>...HEAD` in its own checkout.
4. **Round R1**: run it non-interactively from inside the disposable worktree:
   ```
   GH_CONFIG_DIR=<empty dir> GH_TOKEN= GITHUB_TOKEN= \
     codex exec --sandbox read-only -c approval_policy=never - < <file>
   ```
   Launch it through the Bash tool with `run_in_background: true` — a foreground `codex exec`
   stalls the session (R2/R3 too). Wait on the completion notification, then read its output.
   Step 2's throwaway tree and the empty `GH_CONFIG_DIR` leave `gh` unauthenticated so the run
   cannot post or push. Instruct the reviewer to read the payload file, then:
   - (a) try to REFUTE each finding (`AGREE` / `REFUTED(<reason>)`) — one verdict line per finding-id,
   - (b) list NEW findings Claude missed (same schema as 2a output),
   - (c) end with `=== FINAL VERDICT ===` + per-finding verdict lines + `NEW: <n>` + `CONSENSUS: YES|NO`.

   The prompt MUST carry the same two scope constraints the 2a subagent template carries, verbatim in intent:
   - Do NOT report problems that already existed outside the PR diff — pre-existing code is out of scope
     (mirrors Phase 3b `PR diff 外の既存コードにもとからある問題 → drop`). PR そのものへの指摘（本文・タイトル・テンプレ・証跡・issue の紐づけ・milestone・Status・labels・担当者など）と、この PR が原因で差分の外が壊れる指摘は出してよい。
   - Do NOT report cosmetic/preference items where nothing observably breaks; every NEW finding must
     name the behavior that is wrong, not the style that differs.

   BECAUSE the 2a template states these and the 2d template did not, 2d was the only lane that could
   feed out-of-scope candidates into Phase 3 — which happened on example-org/example-app-api#1523 (2026-07-27):
   a 2d NEW finding (then run on Devin) pointed at an unchanged line and consumed reviewer attention before being dropped.
5. **Output validation**: a round counts only if the FINAL VERDICT block parses with exactly one verdict per submitted finding-id AND `NEW: <n>` equals the number of parseable same-schema NEW findings in the output. Malformed → re-prompt once with a schema reminder; still malformed → treat as transport failure (Fallback rules below), carrying forward any verdicts already obtained.
6. **Debate loop (R2, R3)**: for each `REFUTED`, parent re-reads the actual diff lines and either concedes (drop/downgrade, record why) or rebuts with diff evidence. Re-submit ONLY contested items — but each round's prompt is self-contained: it re-references the payload files AND includes the prior round's verdict block + the parent's rebuttals (each `codex exec` run is stateless; never assume it remembers R1). R1 = initial pass; each re-submission increments R; validation re-prompts do not increment. Stop at `CONSENSUS: YES` or after R3 — surviving objections are recorded as unresolved.
7. **Cross-review NEW findings get no privilege**: they enter Phase 3 as ordinary candidates through the same catalog match + 3-axis AND filter. After Phase 3 triage completes, sync the Coverage Matrix: every cross-new finding that SURVIVED triage gets its finding-id written into its file × dimension cell (overwriting whatever the cell said — `OK` or `N/A`); cross-new findings dropped in triage leave the matrix unchanged.
8. **Record in Phase 3d summary** (mandatory line, citing the reviewed head SHA): `Cross-review @<headRefOid-short> (<codex|claude-subagent>): R<n> / agree X / refuted-dropped Y / cross-new Z / unresolved W` — or `Cross-review unavailable: <evidence>` when both Codex and the Claude subagent fail.
9. **Unresolved objections block the hand-off, not just Approve**: a parent-written rebuttal is a
   move in the debate, never its resolution — a finding stays contested until a later round returns
   `AGREE`, or R3 ends. Until the loop terminates, Phase 3e MUST NOT take the Approve branch (4b)
   AND MUST NOT post the finding set while a debate round is unfinished. Posting after R1 while any
   verdict is `REFUTED` posts a half-finished debate — run R2 first. If W ≥ 1 after R3, list each as
   `レビュアー異議あり: <finding-id> <1行>` in the Phase 3d summary and in the review text（位置は Step build-v の1）;
   post every finding, contested ones included, and do not Approve. 異議が残った指摘も落とさない。行に付けられる物は
   インラインで、無い物は本文に投稿し、文の最後に「別のレビュアーの異議: <1行>」を書く。重さと件数は、
   ほかの指摘と同じに数える（異議のある MUST も Phase 3e の MUST に入れる）。

Fallback: Codex unavailable (binary absent / auth failure / 429 / cap reached / 600s-bound expiry ×2 on the same round — after the first expiry, retry that round once before declaring unavailable) → run the same rounds on a fresh read-only Claude subagent (model set explicitly) and name it in the summary line. Both unavailable → proceed with the parent's review only, but state the fallback explicitly in the Phase 3d summary, retaining any verdicts/NEW findings already validated from completed rounds. Findings still contested at the moment of fallback count toward `unresolved W` — step 9's Approve block applies to them exactly as if R3 had ended contested. NEVER silently skip 2d.

**Detection heuristic (necessary, not sufficient)**: Phase 3d summary contains neither a `Cross-review @<sha>` line nor a `Cross-review unavailable:` line = violation. (The line does not prove the review was genuine — the parsed verdict blocks are the real evidence; keep them in session context.)

#### 2e — Round-2 miss audit (mandatory when this reviewer already reviewed this PR)

Trigger: `gh pr view --json reviews` shows a submitted review authored by the posting account, at an earlier head or the same head. The posting account is the one that actually posts under the 投稿 rule (find it with `gh api user --jq .login`); it is not always kouiso.
返信だけの review（`body` が空で、コメントが1件以上あり、その全部が `in_reply_to_id` を持つ物）と、作者が実装の説明を付けただけの review は数えない。投稿者と PR 作者が同じでも、`body` に結論の行がある review は数える。
This is round N≥2. Every finding you are about to raise gets one of two labels:

| label | test | consequence |
|---|---|---|
| `new-code` | the lines it points at were added or changed since the head the posting account reviewed | normal finding |
| `round-1-miss` | those lines were already present at the earlier head | a miss, not a discovery |

Get the earlier head from the review's `commit_id`, then `git diff <old-head>..<new-head> -- <path>`.
Phase 5 で貼り直しただけの review の `commit_id` は、全部読んだ head ではないので使わない。その前に出した、差分を全部読んだ review の `commit_id` を使う。

If any finding is `round-1-miss`, do not post the finding set yet. The presence of one miss means the
first sweep was incomplete, so re-run Phase 2 across **every** changed file × dimension at the current
head before posting, and post the whole set together. Posting the newly-found item
immediately just repeats the drip that made round 2 necessary.

State the split in the Phase 3d hand-off: `round: N / new-code M件 / round-1-miss K件`. When K ≥ 1,
say in the first line that the previous round missed them. Do not present a drip as thoroughness.
前の回に自分が投稿した指摘と、ほかの人や bot がもう書いた指摘は見落としではない。この2つのラベルを付けず、Phase 3b.5・3c・3e の扱いに従う（まだ直っていない MUST・SHOULD は 3e の件数に残す）。前の review の本文だけに書いてある指摘（自分の分も、ほかの人や bot の分も。自分の1回目のレビューでも行う）のうち、今の head でまだ当てはまり、差分の行に付けられるのに行のスレッドが無い物は、重さを問わずインラインで付け、今回新しく出す指摘に1回だけ数える。
round-1-miss も重さを問わず、今回の1つの review の `comments[]` にインラインで入れ、Phase 3e の件数にも数える。review の `body` に「見落とし N件」（round-1-miss の合計）と書く。
この2つのラベルは差分の行への指摘だけに付ける。行が無い指摘（PR の本文・タイトル・紐づけ・証跡など）は今の状態への指摘なので、いつ気付いても投稿し、Phase 3e の件数にも本文の件数にも入れる。
ただし、前の review の本文だけに書いてある、行が無い指摘は、書いたのが自分でもほかの人や bot でも、新しい指摘として書き直さない（3b.5 はファイルと行で照らすので、ここは中身が同じかで照らす。自分の1回目のレビューでも行う）。前の本文は `gh api --paginate repos/<O>/<R>/pulls/<N>/reviews` で読む。今の head でまだ当てはまると確かめた MUST・SHOULD は Phase 3e の件数に残し、今回の `body` に題と前の review の URL を1行で書く（今回新しく出す件数には入れない）。

### Phase 3: Classification, Filtering, Summary

Phase 3 produces a triaged finding list, not posted comments. Posting happens in Phase 4.

Sub-phase order: **3a → 3b → 3b.5 → 3c (existing posted comments) → 3d (summary) → 3e (gate ②)**.

#### Phase 3a — Catalog match + 3-axis AND filter

Phase 3a applies to every candidate finding regardless of origin — subagent output, parent-direct review (Trivial scale), or cross-review NEW findings from 2d.

For each candidate finding, run two checks:

**Check 1 — Catalog match** (parent overrides subagent severity if disagreement):

PR そのものへの指摘（本文・タイトル・テンプレ・証跡・issue の紐づけ・milestone・Status・labels・担当者など）は、この表に当てる前に重さを決める。MUST の条件に当たれば MUST、当たらなければ SHOULD。`[SUGGEST]`・`[Q]`・`[IMO]`・`[NITS]` にはしない。コードが無くても落とさない。1つでも残れば Approve しない。

| Try in order | Catalog source |
| --- | --- |
| `[MUST]` | BUG / SECURITY / TYPE-UNSAFE / TYPE-NONULL-ASSERT / TYPE-LOOSE / STYLE-ENUM / STYLE-NO-DESTRUCT / PERF-NAMED / DESIGN-DEEP-NEST / DESIGN-WRONG-CONTROL / DESIGN-WRONG-COLLECTION / DESIGN-DUPLICATION / MAINTAIN-MAGIC-NUM-5 / STYLE-RETURNVAL-MISUSE / CONFLICT-ARTIFACT / UNGROUNDED-CHANGE（MUST の g） / LINT-SUPPRESS（MUST の h） / EVIDENCE-MISSING（Severity Decision Tree の MUST の f。この一覧に無くても落とさない） |
| `[SHOULD]` | DESIGN-EXTRACT-FUNCTION / DESIGN-COMMON-EXTRACT-2 / PERF-OPTIONAL / NAMING-IMPROVEMENT / TEST-STANDARD（Appendix A の「テストを書く・直す・消す基準」に反する物） |
| `[SUGGEST]` | STYLE-HOIST-ARROW / MAINTAIN-MAGIC-NUM-2 / STATE-MGMT / CLEANUP-LEAK / CATCH-SWALLOW |
| `[Q]` | intent-unclear |
| `[IMO]` | alternative-style AND reviewee is education-target (account age < 6 months OR merged-PR count < 10 — `gh api .../users/<login>` + `gh search prs`) |
| `[NITS]` | trivial |
| no match | **drop** |

**Check 2 — 3-axis AND** (memory: Finding 採用基準):

A finding is **kept** only if all three hold:

- (A) Contributes to PR improvement (not a no-op observation)
- (B) Factually correct — re-read the actual diff line `git show origin/<branch>:<path>` and verify symbols / line numbers match
  （行が無い指摘は、PR 本文や証跡のその箇所を読み直して確かめる）
- (C) Not duplicate (deferred to Phase 3b.5)
- (D) **Reachable** — the surface the finding says breaks is actually live for the users it names

Drop if (A) fails, (B) fails (line drift), or (C) hits. Do NOT trust subagent line numbers without re-verification — subagent outputs frequently have line drift.

**(D) Reachability — a "this breaks X" claim needs X to be reachable.**

A finding whose impact clause names a user, a screen, a platform, or a client
(`web の男性ユーザーが`, `管理画面で`, `旧アプリでは`) is asserting that surface is live.
Before the finding keeps its severity, confirm that assertion. "The file exists" is not
"the screen is reachable" — a page can exist and still be dead behind any of these:

| What can close a surface | Where to look |
|---|---|
| feature flag / kill switch | `constants*`, `config*`, `settings*` for `ENABLE_` / `IS_*_STARTED` / `DISABLE_` |
| service wind-down / closing state | a `Closing`-like component, a date constant compared against `new Date()` |
| routing removed | the page's entry in nav / router, not just the file under `pages/` |
| gated by plan, gender, or role | the guard at the top of the component |
| the operation does not exist | the mutation/query the flow needs is absent from the client's generated ops |

Read the flag's **value**, not only its name. A flag named `ENABLE_WEB_FEATURES` proves nothing
until you have read `= true` or `= false` and any expression wrapping it.

Then set severity by what you found:
- live → keep the severity.
- closed permanently → drop the finding, or restate it as the real defect (e.g. "dead code").
- closed but temporarily open, or scheduled to change → keep it, but as a **timing question**,
  not a defect: name the flag, ask when it flips, and say the point disappears if it flips first.

Detection: a finding's impact clause names a platform / screen / user class AND no flag, route,
  or guard was read for it = VIOLATION.
Detection: a flag was named in the reasoning but its value was never read = VIOLATION.
Detection: a configuration value (a label, a base branch, a feature flag, a deploy target) was
  called a mistake, an omission, or a gap AND its change history was not read = VIOLATION.
  Reading the value tells you what it is; reading `gh api .../issues/<n>/events`, `git log`, or the
  audit trail tells you whether someone put it there on purpose. A value that has been flipped
  repeatedly by the owner is being managed, not forgotten — so the finding is not "you forgot",
  it is at most "why this way?", and often it is nothing at all. Ask before proposing a fix.
Detection: a finding kept `[MUST]` on a surface that is closed by default = VIOLATION.

Origin: 2026-07-30 kouiso 「webはいままいぺーじや課金管理以外のきのうはつかえなかったようなきが
します」→「私から指摘が出る時点で配慮が足りないです」。example-org/example-app-api#1483 で
「web の男性ユーザーが解除できないぼかしを踏む」を `[MUST]` として立てたが、example-app-web は
`IS_CLOSING_STARTED` でサービス終了に向けて閉じる作りで、検索画面は閉鎖案内に差し替わる。
`src/pages/search/index.tsx` と `UserCard.tsx` の存在だけを根拠にして、そのフラグを読まんかった。
実際は広告審査のため `ENABLE_WEB_FEATURES = true` で一時的に開いとっただけで、恒久的な欠陥やなく
リリースのタイミングの話やった。指摘の重さを1段間違え、kouiso に訂正させた。

#### Phase 3b — Context modifier

| Condition | Adjustment |
| --- | --- |
| `*.test.ts` / `__tests__/` / `cypress/` / `e2e/` | -1 step (MUST→SHOULD, SHOULD→SUGGEST, etc.)。TEST-STANDARD と LINT-SUPPRESS には当てない |
| generated / lockfile / `*.snap` / `*.lock` | -1 step |
| PR diff 外の既存コードにもとからある問題 | **drop** (scope violation) |
| domain core / shared util / shared schema | no adjustment |

#### Phase 3b.5 — Duplicate-indication filter (all reviewers + bots + self-comments)

Compare each finding against all existing review comments fetched in Phase 1.

**Match criterion (AI-runnable, all three must hold)**:

1. File path identical
2. Line range overlap (any intersection)
3. Symbol match: at least one identifier (variable / function / type name) appears in both the finding and the existing comment

前の review の本文だけに書いてある指摘（行のスレッドが無い物）は、下の表に当てない。差分の行に付けられる物は、書いたのが自分でもほかの人や bot でも、drop も返信も残置もせず、今回新しく出す指摘としてインラインで付け、1回だけ数える。行が無い物は中身で照らし、同じなら書き直さず、2e の最後の段落のとおりに扱う（Phase 3e では「前の review の本文だけに書いてある、行が無い分」として1回だけ数え、drop した分には入れない）。どちらも自分の1回目のレビューでも行う。

**Action map**:

| Existing comment source | Action |
| --- | --- |
| CodeRabbit / other bot, thread NOT resolved | Reserve as `reply` to existing thread. Reply body mentions PR author + adds the reviewer's perspective + reminds author to reply to the original bot comment。**元の指摘の重さのまま** Phase 3d・3e の `[MUST]`・`[SHOULD]` にも数える（Phase 3c の carry-over と同じ扱い。返信にとどめることと、判定から外すことは別） |
| CodeRabbit / other bot, thread resolved | Treat as new finding (resolved = the conversation is closed; raise fresh thread if still relevant) |
| Human reviewer (not the posting account) | Drop the finding from new comments. If the same defect is still verified at the current head, count it with its original severity in Phase 3d・3e even though it is not re-posted. Record `重複により drop: <reviewer> #thread <topic>` in summary |
| PR author's self-comment (reasoning explanation) | If parent needs to challenge → re-tag as `[Q]`. Otherwise drop |
| The reviewer's own past posted comment | Hand off to Phase 3c (existing posted comments) — do NOT drop here |
| Weak symbol match | Keep finding, annotate `重複候補あり: <reviewer> #thread` in summary; the AI decides in Phase 4 |

**Multi-file finding**: if one finding logically applies to multiple files, prefer keeping it as a single conceptual finding but post N threads (one per file, one line range each, cross-referencing the others by file name — 投稿前に URL は無い). Do NOT post a thread on file A that mentions file B's lines — GitHub line resolution requires the comment be on the actual line.

#### Phase 3c — Existing posted comments (自分が過去に投稿した物との照合)

下書き（pending review）は作らんので、書換・削除の対象は無い。投稿済みの comment は直さん（「投稿後は直さん」の規則）。
例外は Phase 5 だけ。head が動いて行が消えた時は、消えた物だけを消し、新しい head で指摘を見直して、まだ当てはまる物だけを貼り直す。
自分が過去に投稿した comment と今の指摘を照合して、重複を出さん。

| State | Action |
| --- | --- |
| Existing posted comment matches current finding (same issue, line still in the diff) | **Do not re-post.** 直っていなければスレッドに返信せず、レビュー本文の1行で「前回の指摘が未対応」と書く。ただし件数には元の重さのまま数え、Phase 3d・3e の `[MUST]`・`[SHOULD]` に入れる（再投稿しないことと、判定から外すことは別） |
| Existing posted comment's finding is fixed at the current head | 何もしない（解決の確認は著者のスレッド返信に任せる） |
| Current finding has no matching posted comment | 新しい指摘として Phase 4a で投稿する |

**Prohibited**:
- Posting a meta-comment ("line range drifted") on top of an existing posted comment
- Creating a new thread on the same line while the existing thread still covers the same issue

#### Phase 3d — Severity summary

Present remaining findings in chat, grouped by severity. Each entry:

```
[MUST] (DESIGN-DEEP-NEST) <repo>#<num>:<file>:L<n>-L<m>
  <1-line gist>
```

Summary table:

```
| severity | count | examples |
|---|---|---|
| [MUST] | N | ... |
| [SHOULD] | N | ... |
| [SUGGEST] | N | ... |
| [Q] | N | ... |
| [IMO] | N | ... |
| [NITS] | N | ... |

既存の自分の投稿: N 件が今も未対応（再投稿しない。重さ別の件数には入れる）
重複により drop / reply-reserved: N 件
重複候補あり (Phase 4 で判断): N 件
Cross-review @<headRefOid-short> (<codex|claude-subagent>): R<n> / agree X / refuted-dropped Y / cross-new Z / unresolved W
  - レビュアー異議あり: <finding-id> <1行>   (W ≥ 1 の場合のみ、W 行)
```

(Codex と Claude subagent の両方が使えん時は `Cross-review` 行の代わりに `Cross-review unavailable: <evidence>` を出す — 2d 参照。)

#### Phase 3e — Gate ② (posting / Approve decision)

Mechanical branch on counts (no AI judgment). 件数は、今回投稿する指摘に、Phase 3c で再投稿しないことにした「前回の指摘が未対応」、Phase 3b.5 で bot スレッドへの返信に予約した指摘、Phase 3b.5 で人の reviewer の未解決スレッドと重なって新規コメントから外したが現 head で確かめた指摘、前の review の本文だけに書いてある、行が無い指摘で、現 head でまだ当てはまると確かめた物（ほかの人や bot が書いた分も。2e）を、どれも元の重さのまま足した数:

| Condition | Branch |
| --- | --- |
| `[MUST] >= 1` | Phase 4a、`event: REQUEST_CHANGES` |
| `[MUST] = 0` AND `[SHOULD] >= 1` | Phase 4a、`event: COMMENT`（SHOULD 以下を投稿。**Approve しない**） |
| `[MUST] = 0` AND `[SHOULD] = 0` AND cross-review unresolved W = 0 AND Phase 3c の「前回の指摘が未対応」の開示が無い | Phase 4b、`event: APPROVE`。SUGGEST 以下が残っていれば、同じ review の `comments[]` に載せる。UI が未確認なら下の規則で Approve しない |
| `[MUST] = 0` AND `[SHOULD] = 0` AND cross-review unresolved W ≥ 1 AND Phase 3c の「前回の指摘が未対応」の開示が無い | Phase 4a、`event: COMMENT`。Approve しない。未解決の異議はレビュー本文に書く（2d step 9） |
| `[MUST] = 0` AND `[SHOULD] = 0` AND cross-review unresolved W = 0 AND Phase 3c の「前回の指摘が未対応」の開示が有る（画像だけの Approve body には書けない） | Phase 4a、`event: COMMENT`。Approve しない。「前回の指摘が未対応」の1行をレビュー本文に書く |
| `[MUST] = 0` AND `[SHOULD] = 0` AND cross-review unresolved W ≥ 1 AND Phase 3c の「前回の指摘が未対応」の開示が有る | Phase 4a、`event: COMMENT`。Approve しない。未解決の異議と「前回の指摘が未対応」の1行を両方レビュー本文に書く |

`Cross-review unavailable:` の回は 4b に入らない。4b に当たる回は 4a の `event: COMMENT` にする。どの event でも、本文にその `Cross-review unavailable:` の行を書き、「判定: must 0件」も「must 0 件」も書かない。異議が残った回（W ≥ 1）も、どちらも書かない。

**`event` の決め方はこの表が唯一の正本。** 次の3つだけがこの表を上書きして `COMMENT` に落とす:
- 上の `Cross-review unavailable:` の回。落とすのは表が 4b を選んだ時だけ。
- 自分が作った PR など、GitHub の仕様で `REQUEST_CHANGES` / `APPROVE` が使えない時。
- 上の「UI unseen」の時。落とすのは表が `APPROVE` を選んだ時だけ。表が `REQUEST_CHANGES` を選んだ時は、画面を見ていなくてもそのまま出す（コードで確かめた必須修正を `COMMENT` に弱めない）。

**UI unseen = Approve しない。** WHEN the diff touches anything rendered (component, style,
copy, layout) AND the changed screen has not been looked at on a device / dev env at this head
(実機込み確信度 < コードだけ確信度), THEN do not take the Approve branch (this applies only when the table above chose `APPROVE`; a `REQUEST_CHANGES` or `COMMENT` result stays as it is): post via Phase 4a with
`event: COMMENT`, say in one sentence that the screen is unseen, and name the exact route and its cost
(e.g. `dev-f release` label on the author's PR → deploy → 3 viewpoints).

Detection: Approve was posted AND the diff touches rendered UI AND the screen was unseen at this head = VIOLATION.
Detection: the review text says 「Approve を止める理由にはならん」 for an unseen UI change = VIOLATION.
Origin: 2026-09-04 example-web#3624 — 27-line profile-metric change, screen never seen, the review said
「Approve を止める理由にはならん」, question offered only Approve/skip. kouiso「必要ないのか
サボったのかどっち？」「だから俺が契約終了になるんだよ。なんでてめえはおなじみすばっかりするねん」.

### Phase 4: Per-Finding Build + Posting

Branch based on Phase 3e gate ②.

#### Phase 4a — Comment posting (Phase 3e が `REQUEST_CHANGES` か `COMMENT` を選んだ時)

Execution order within Phase 4a:

1. **First**: pre-post SHA drift check (Step 0 below)
2. **Then**: build every comment in catalog order (MUST → SHOULD → SUGGEST → Q → IMO → NITS), then post them all as one review, plus reply-reserved entries to bot threads.

全部の指摘の文を先に作り（4a-build）、作り終えてから1つの review にまとめて1回で投稿する（4a-post）。

##### 4a-build: Construct the posted-ready comment

For each finding:

###### Step build-0: Shape and hedge (run before writing any prose)

Every comment body is at most three blocks and fits the length limits unaided
(地の文 200 chars, longest sentence 80, 3 paragraphs). Sentences target under 40
chars per `ja-anti-ai-tone` の GitHub PR review comment 行。書けたら**投稿する前に**
自分で数える（見張りは 2026-11-17 に外した）。投稿の直前やない。下書きの段階で数えておく。

Detection: a comment was posted without its length counted on that exact text = VIOLATION.

Block 1: 何が起きるか（1行）。Block 2: なぜ（差分の該当箇所）。Block 3: どうする。
経緯、検討過程、他案の比較、確認依頼の定型句は入れない。

**確信度 90% 未満の指摘には、自分が外しとるかもしれん前提を1文で織り込む。** 逃げ道を後ろに
足すのやなく、**指摘の立て方そのものを「断定」から「こう読めたんやけど合ってますか」へ寄せる。**

置き方は3つ。同じ文を毎回使わず、その指摘の未確認点に合わせて選ぶ。

| 未確認なもの | 書き方 |
|---|---|
| 実機・実データで見てへん | `手元で動かせてないので外してたらすみません。〜になりませんか？` |
| 運用・意図を知らん | `〜という運用なら取り下げます。` |
| 経路を追い切れてへん | `読み違えてるかもしれないんですが、〜の経路だと〜になりそうに見えました。` |

やってはいけん形:
- 断定してから末尾に「間違ってたらすみません」を付ける — 本文が断定のままなので保険が効かん。
- 全部の指摘に付ける — 90% 以上にも付けると、どれが自信のある指摘か分からんくなる。
- 「念のため」「一応」で薄める — 何が不確かなのかが伝わらん。**何を確認してへんかを名指しする。**

90% 以上の指摘には添えん。そこは言い切る。

Detection: 確信度 90% 未満の finding の本文に、自分の不確かさを示す文が1つも無い = VIOLATION。
Detection: 本文が断定形のまま末尾にだけ謝辞を付けた = VIOLATION（保険が本文にかかってへん）。
Detection: 90% 以上の finding に保険文が付いとる = VIOLATION（信号が薄まる）。

###### Step build-h: 行に付ける指摘と、本文だけの指摘を分ける

差分の行に付けられる指摘は、重さを問わず全部インライン（`comments[]`）にする。直す場所が差分の外でも、原因の行が差分にあればその行に付ける。関係の薄い近くの行には付けない。文を書く前に、指摘ごとに path・開始行・終了行・side（追加行と文脈行は `RIGHT`、削除行は `LEFT`）を差分から決める。

この PR の欠陥なのに付ける行が差分に無い指摘（PR の本文・タイトル・紐づけ・証跡・差分に入っていないファイルなど）だけ、同じ review の `body` に1件2行までで書く。`comments[]` には入れない（差分外の行が1件でも混じると、422 で全部が投稿されない）。

リリース順・どの PR を先に出すか・仕様の相談は、この差分の欠陥ではないので投稿しない。返事の「投稿しなかった指摘」に、コードブロックの外で書く。

Origin: 2026-11-21 kouiso「指摘コメントはインラインコメントのみを原則として、ソースコード箇所以外の指摘コメント（PRがテンプレ通りではないなど）はsubmit時のコメントに入れるように」。2026-12-25 kouiso「レビューはちゃんとサブミットでインラインコメントでやらないとダメ」。

Exception: a single PR-level comment is allowed when kouiso explicitly asks for one this round.

Detection: 今回新しく出す指摘のうち、差分の行に付けられる物が `comments[]` に無い、または `body` にも書いてある = VIOLATION（前の回のインラインのスレッドが残っている指摘と、既存スレッドへの返信に回した指摘は除く。2e で行に付け直す指摘は除かない）。
Detection: この PR の欠陥で付ける行が無い指摘が `body` に無い = VIOLATION（前の review の本文にもう書いてある指摘は、ほかの人や bot が書いた分も除く。そのうちまだ直っていない MUST・SHOULD は、2e のとおり題と URL の1行を書く。SUGGEST 以下は書かない）。
Detection: a finding about release order, ship sequence, or spec choice appears in posted text
  (inline or review body) without kouiso asking for it this round = VIOLATION.
Detection: a body contains `相談させてください` / `別PRで先に入れるか` / `〜は出せない前提` = VIOLATION
  (these are unanchored coordination, not review of this diff).

###### Step build-i: Suggestion block — default yes, and say why when not

A suggestion block goes in **whenever a concrete fix fits a contiguous line range.** This is the
default, not an option. The author can apply it with one click; prose describing the same fix
costs them a translation step and invites a wrong guess.

When you omit the block, the body must carry the reason in one clause, e.g.
`直す場所が離れとるので差分だけ書きます` / `別ファイル側の対応なのでここには置けません`.
An omission with no stated reason is not allowed.

| Situation | Suggestion block |
| --- | --- |
| Concrete fix, contiguous lines | Required |
| Fix spans non-contiguous lines | Omit + state that in the body |
| Fix lives in another file or repo | Omit + name where it goes |
| Direction only, no settled code | Omit + say the shape is still open |

Detection: a finding with a contiguous concrete fix posted without a suggestion block = VIOLATION.
Detection: a comment with no suggestion block and no stated reason for its absence = VIOLATION.
Detection: the post set for one PR has zero suggestion blocks AND ≥1 finding whose fix is
  contiguous = VIOLATION.

Origin: 2026-07-30 kouiso 「フランクにするのと簡潔単純明快にするのと、suggestion 入れられる
ところにはsuggestion いれるのと、インラインコメントにできないやつは基本的にはupしないのと、
90%以下のときは保険にするって言うルール守ってなくない？」— 何度目かの同じ指摘。
example-org 6PR の下書き9件で、9件全部が `[MUST] (BUG)` を本文頭に出し、suggestion は 1/9、
リリース順の相談が2件（うち1件は PR 本文行き）混ざり、本文は断定のまま末尾に「〜と思います」を
足す形になっとった。原因はこのファイル自身にあった。build-iii の Required format が
`[<TAG>] (<CATEGORY>)` を**必須**にしており、rule 5 は `(CATEGORY)` だけ禁じて `[MUST]` を
明示的に許可していた。build-i は suggestion の有無を「判断」で済ませ、省いた理由を書かせず
Detection も無かった。inline にできん指摘を落とす手順は存在せんかった。brevity gate は
「投稿前」にだけ掛かり、kouiso が読む下書きは素通りしとった。
つまり守られてへんかったのは指示やなく、指示と逆を書いた手順書。

###### Step build-ii: Mandatory line-range re-read (for suggestion blocks)

```
For every suggestion block:
1. Read the file at the exact startLine-line range using `git show origin/<branch>:<path>`
2. List EVERY line in the range and what it contains
3. Verify: Does EVERY line in the range need to be replaced?
4. If ANY line should be preserved → adjust the range or split into multiple comments
5. Variable rename: expand the range to cover every reference in the same contiguous code
6. Non-contiguous deletions: describe them in prose — never stretch one suggestion across the gap
```

**Prohibited**: setting `startLine` / `line` from Phase 2 summaries without re-reading.

###### Step build-iii: Construct the body (memory: Review comment 文体ルール)

**Required format**:

```
<1 行で、何が起きるかを述べる>

<1-2 行で why + 修正方向>

```suggestion
<修正後の code>
```
```

**Strict rules**:

1. **No tag, no heading, no bracket prefix in the posted body.** Not `## [MUST]: タイトル`,
   and not an inline `[MUST]` either. The body opens with the plain sentence that says what
   breaks. `[MUST]` / `[SHOULD]` stay in the internal findings list and the review report only.
   Reason: the author reads a bracketed severity token as a machine grading them. The severity
   is already carried by what the sentence says — 「〜が開けなくなります」 outranks 「〜も検討できます」
   without a label. Rendering the label makes a colleague's note read like linter output.
   Detection: a posted body contains `[MUST]` / `[SHOULD]` / `[SUGGEST]` / `[Q]` / `[IMO]` /
   `[NITS]` anywhere = VIOLATION.
2. **PR コメント本体は標準語、ただし堅くせん** — Kansai dialect is banned, but standard Japanese
   here means *話し言葉に近い標準語*, not documentation prose. Write it the way you would say it
   to the person sitting next to you.
   - `〜になりませんか？` `〜な気がします` `〜したいなと思いました` `ここだけ気になりました`
   - avoid: `〜する必要があります` `〜すべきです` `〜が求められます` `本対応において`
   - one 🙏 or 🙇 is fine when asking for work; zero is also fine. Two or more is not.
   Detection: a body uses `〜すべき` / `〜する必要があります` / `本対応` = VIOLATION (too stiff).
3. **AI-formal 定型句 banned**: `ご対応のほど` / `ご確認のほど` / `していただけますと幸いです` / `〜してください` 連発
4. **Required 6 patterns** (memory):
   - Soft assertion: `〜したいかなと` / `〜の方が良さそう`
   - Light receipt: `助かりました` / `戻してもらえて〜`
   - Short sentence rhythm (avg 30-60 chars)
   - Restrained emoji: 🙏 max 1-2 per comment
   - Judgment-leaving phrase: `今回はやるか任せます`
   - Drop closing salutation
5. **No catalog code in the body either.** `(BUG)` `(SECURITY)` `(DESIGN-DEEP-NEST)` and every
   other category code stays out, same reasoning as rule 1. Tag and code are both triage tokens
   for the reviewer's own bookkeeping; the reviewee cannot look either one up.
   Keep both in the internal findings list; never in the posted text.
   Detection: a posted body contains `(` + UPPERCASE-with-hyphens + `)` = VIOLATION.
6. **Acknowledge author self-comments** if relevant

###### Step build-iv: Pre-post validation

| Check | Verification Method |
| --- | --- |
| Line range accuracy | Re-read `startLine` to `line`, confirm every line is intended for replacement |
| Replacement correctness | The suggestion text, when applied, produces valid code (syntax, imports, types) |
| No collateral damage | No unrelated code exists in the replacement range |
| No conflicts with other comments | Applying this suggestion does not break another suggestion |
| Consistent terminology | Variable names, type names match across all comments |
| No catalog code in body | No `(BUG)` / `(CATEGORY-CODE)` appears anywhere in the posted text |
| No tag in body | No `[MUST]` / `[SHOULD]` / `[SUGGEST]` / `[Q]` / `[IMO]` / `[NITS]` in the posted text |
| Inline-anchorable | The comment has `path` + `startLine`/`line`; 行が無い指摘は `comments[]` に無い（Step build-h のとおり `body` か返事へ） |
| Suggestion present or excused | Contiguous concrete fix → suggestion block; otherwise the body states why not |
| Hedge present when needed | Every finding under 90% code-confidence carries one own-fallibility sentence |
| Length limits met | Counted on this exact body (200 / 80 / 3), before posting |
| No Kansai dialect | All sentences in standard Japanese |
| No AI-formal phrases | None of `ご対応のほど` / `ご確認のほど` / `していただけますと幸いです` |
| ja-voice step 2 six patterns | At least 2 of the 6 patterns appear |

If ANY check fails → fix the comment before posting.

###### Step build-iv-a2: Name the total, never just the sites you happened to find

A finding that names one or more concrete locations (`getUser()`, `formatResponseUser`,
`foo.ts:42`) is an **enumeration claim**. The reviewee will fix exactly the locations named and
consider the thread closed — that is correct behaviour on their part. So the comment must carry
the denominator, not only the numerator.

Before the body is final, for every symbol / field / invariant the finding names:

1. Run a repo-wide search for it. Not the diff — the whole repo, plus any sibling repo that
   builds the same value (`grep -rn`, or the reviewed repo's own search).
2. Count the sites. Write the count into the body in one of these two forms, verbatim intent:
   - `この値を組み立てとる箇所は全部で N 箇所（<列挙>）。うち M 箇所が未対応です。`
   - `該当は1箇所だけで、他に同じ組み立てをしとる箇所は無いのを確認しました。`
3. If a site lives in another repo or outside the PR diff, still list it and mark it as such.
   A site you decline to include is still a site the reviewee needs to know exists.

**Do not name a subset without the total.** `getUser() と formatResponseUser が詰めてへん` reads
as "these are the two" — the reviewee has no way to know a third exists. Naming 2 of 3 does not
partially fix the bug; it produces a fix that looks complete and is not, and the next reviewer
re-opens the same defect one round later.

When the search is genuinely impossible in the moment (repo not cloned, tooling unavailable),
write `全件確認できてへんので、他に同じ組み立てをしとる箇所が無いか確認してもらえますか` and say
what blocked the search. Handing the enumeration over explicitly is acceptable; implying a
complete list is not.

Detection: a posted comment names ≥1 concrete location for a symbol AND states no total count
  AND does not state that the location is the only one = VIOLATION.
Detection: a follow-up round re-opens the same defect at a location the earlier comment did not
  name = VIOLATION of this step in the earlier round, recorded against that round.
Detection: the finding's own evidence lists more sites than the posted body does = VIOLATION.

Origin: 2026-07-30 kouiso 「レビュイーはその2箇所をきっちり直した。でも同じ値を組み立てる経路は
3箇所あって、チャット一覧の分が名指しから漏れとった。だから直らん。→ コレ最悪なので次絶対
起きないように防いで欲しいです」。example-org/example-app-api#1483 で `isPrivate` を詰めてへん箇所を
2つだけ名指しし、3箇所目（chat の生SQL経路）を列挙せんかった。レビュイーは名指しされた2箇所を
直し、3箇所目が残ってレビューが1往復増えた。§2a dimension 3 の "search ALL callers" は
指摘を**見つける**側にだけ在って、**投稿する本文**に総数を書かせる手順が無かった。

###### Step build-iv-b: Comment length ceiling (measurable)

One comment = 1 heading line + at most 2 body paragraphs + an optional suggestion block.
Each paragraph is at most 2 sentences. Nothing else goes in: no history of what was tried,
no restatement, no closing pleasantry, no second phrasing of the same point.

Write the fix direction as `〜したいです` / `〜に揃えたいです` and stop there. If a point needs
a third paragraph, it is two findings — split it, or drop the weaker half.

Detection: a posted comment has more than 2 body paragraphs, or any paragraph over 2 sentences = VIOLATION.
Detection: a comment restates a point already made in the same comment = VIOLATION.

###### Step build-iv-c: Name the PR, not just the number

Every user-facing report and chat summary about a review MUST identify each PR as
**repo + #number + PR title** on first mention, e.g.
`example-app-api#1483 — feat: 女性プロフィール写真の2枚目以降をポイント消費で閲覧可能にする`.
A bare `api#1483` or `#1483` is not enough: kouiso runs several PR reviews at once, and a number
alone forces a lookup to remember which feature it is.

Fetch the titles with `gh pr view <n> --repo <owner>/<repo> --json number,title` in Phase 1 and
carry them into every artifact. Same rule for the linked PBI/SBI.

Detection: a report/summary mentions a PR by number without its title on first mention = VIOLATION.

###### Step build-v: Review text (before posting)

返すのはコードブロック1つのレビュー本文だけ。チャットにはこのコードブロックをそのまま返す。4a では、この中身を2つに割って投稿する: 開示部分（結論1行・`owner/repo#N` の行（PR タイトルと head SHA も）・cross-review の未解決の異議・「前回の指摘が未対応」の1行・既存スレッドの未対応指摘の参照・UI 未確認時の画面と確認にかかる手間・自分の PR のため承認は出さない旨・件数（インライン N件・本文 N件）・見落としの件数（2e）・付ける行が無い指摘・Devin の PR の `@devin` などほかの決まりで書く行）だけを review の `body` に入れ、アンカー付きの指摘は各項目の `投稿する文面` だけを `comments[]` に載せて `body` には重ねない（二重に見える物を無くす）。丸番号・題・`どうなる`・`どうする`・確信度はチャットの報告だけに残し、inline comment へは入れない。4b では報告にコードブロック全体を使う（4b の Approve body は画像だけのまま。手順2の例外を除く）。ファイルや別ページは作らん。1つのレビューを複数の返事に割らん。

投稿しない物（リリース順・仕様の相談。Step build-h）は、コードブロックの外のチャットにだけ1行ずつ書く。コードブロックにも `body` にも入れない。

1. 結論1行（Approve するか、コメントを投稿するか）。続けて `owner/repo#N` + PR タイトル + 照合した head SHA。複数 PR の時は PBI ごとに並べ、推奨するマージ順を1行で書く。本文の先頭の並びは、`@devin`（Devin の PR だけ）→ 結論の行 → `レビュアー異議あり:`（1件1行。ある時だけ）→ `owner/repo#N` の行。Phase 3e で Approve の枝に入った時は、Phase 4b の手順2と手順3の並びに従う。
2. 指摘ごとに、丸番号 + 題、`どうなる`、`どうする`、確信度（コードを読んで言える NN% / 実機込み NN%）、`投稿する文面`。専門語は初めて出た所に括弧で訳す。丸番号は改版でも詰め直さない。
3. PR ごとのマージ可否: `はい` / `いいえ`（何が残るか）/ `はい（ただし<PR>のマージが先）`。赤い `reviewDecision`・失敗チェック・古い Approve だけを理由に `いいえ` と書かない（Phase 4c の3手で確かめる）。

`body` に入るのは 1 と 3（推奨するマージ順と「<PR>のマージが先」は除く。返事にだけ書く。「何が残るか」は件数だけ書く）、および前段の開示（結論1行・`owner/repo#N` の行（PR タイトルと head SHA も）・cross-review の未解決の異議・「前回の指摘が未対応」の1行・既存スレッドの未対応指摘の参照・UI 未確認時の画面と確認にかかる手間・自分の PR のため承認は出さない旨・件数（インライン N件・本文 N件）・見落としの件数（2e）・付ける行が無い指摘・Devin の PR の `@devin` などほかの決まりで書く行）だけ。2 のうち `投稿する文面` だけが `comments[]` 専用で、`body` には重ねて入れない。題・`どうなる`・`どうする`・確信度は `comments[]` にも入れない。付ける行が無い指摘は、`投稿する文面` を `body` に入れる。既存スレッドにだけある指摘は、開示部分に reviewer・thread URL・題を1行ずつ書き、`comments[]` には載せない。

Detection: `REQUEST_CHANGES` を出した AND 件数に入れた指摘が既存の未解決スレッドにだけある AND `body` にその reviewer・thread URL・題が無い = VIOLATION。
Detection: UI 未確認で `APPROVE` を見送った AND `body` に未確認の画面と確認にかかる手間が無い = VIOLATION。

**投稿規則の確認（各コメント）.** 投稿する各コメントに4つの規則を当てる: (1) 差分の行に付けられる指摘は全部インライン、付ける行が無い指摘は Step build-h のとおり,
(2) a single-location fix of ≤10 lines carries a `suggestion` block and the `修正案つき` tag
agrees with it, (3) a finding under 90% confidence carries fallible framing inside the body,
(4) prose stays under ~350 chars, casual standard Japanese, 🙏 at most once.

Origin: 2026-07-30 kouiso — 「フランクにするのと簡潔単純明快にするのと、suggestion入れられるところには
suggestionいれるのと、インラインコメントにできないやつは基本的にはupしないのと、90%以下のときは保険にする
って言うルール守ってなくない？」. 行が無い指摘の扱いは 2026-11-21 の指示で `body` 行きに変わった（Step build-h）。

##### 4a-post: Post

**Step 0 — Pre-post SHA drift check (mandatory)**:

```bash
gh pr view <PR_NUMBER> --repo <OWNER/REPO> --json headRefOid
```

Compare against the reviewed head SHA（初回は Phase 1 で取った `headRefOid`）。If different: the PR head moved while we were
building comments, so re-fetch the diff, re-run Phase 2 for the new or changed files, refresh the Coverage Matrix and 2d cross-review, then re-run Phase 3 + Phase 3e + 4a-build against it, replace the reviewed head SHA with the new head, and report in one
line — `head が <old>→<new> に動いたので作り直した`. The new Phase 3e result decides whether the flow goes to 4a or 4b; do not reuse the old gate result. Drop only the findings whose file the new diff no longer
contains, name them in that one-line report, and carry on with the rest. Do not stop the whole review for one dropped finding;
if none remain, the new Phase 3e table decides (no findings → the Approve branch).

If SHA matches → proceed.

Before posting, run the bot-finding refresh whose canonical procedure is in 2d. If a bot finding arrived after the last cross-review refresh (a new `reviewThreads` thread, or a review body or conversation comment read as described in 2d), do not post yet: send that finding back through 2d and Phase 3a, re-run Phase 3e with the finding included, then rebuild the affected comments.

**Step 1 — Return the review text.** Step build-v のコードブロックをそのまま返事に書く（開示部分も丸番号ごとの指摘もまとめて）。

**Step 2 — Post.**
- New threads: one `POST /repos/<O>/<R>/pulls/<N>/reviews` with `commit_id`（Step 0 で確かめたレビュー対象 head）, `body`（Step 1 のコードブロックのうち開示部分と付ける行が無い指摘だけ — インラインにした指摘の本文は入れない）, `comments[]` (path / line / side / body。body は Step 1 のコードブロックの該当する丸番号にある `投稿する文面` だけ。題・`どうなる`・`どうする`・確信度は入れない。複数行の指摘と suggestion は `start_line` と `start_side` も付ける。`line`・`side` は終了行、`start_line`・`start_side` は開始行で、Step build-ii で読み直した範囲から作る。`line` だけを送ると、複数行の suggestion が終了行1行だけを置き換える). `comments[]` には新規スレッドだけを載せる。`event` は Phase 3e の表で決めた値をそのまま使う（ここで選び直さん）。`REQUEST_CHANGES` が使えない時は `COMMENT`。pending にしない。
- Reply to an existing bot thread (from Phase 3b.5): REST `POST /repos/<O>/<R>/pulls/<N>/comments/<COMMENT_ID>/replies` with `@<author>` mention.
- 確かめの記録（Phase 4c の「仕様確認のみ」「誤検知」「直さない（理由を確認済み）」）: スレッドがある指摘はそのスレッドへの返信に、無い指摘は PR の会話欄に元の書き込みの URL を付けて、`レビュー役の確かめ: <判定>／<根拠>／<見た head>` と書く。

**Step 3 — Report.** `投稿済み: [<TAG>] <1 行 title> — <thread URL>` を1件ずつ。最後に件数と `投稿済み一覧:` の番号付き本文。

**Post-post verification**: 投稿した review を id で読み戻し、`state` が `PENDING` でない事と、「今回新しく出す指摘の件数 = インラインの件数（`GET /pulls/<N>/reviews/<REVIEW_ID>/comments?per_page=100` を `gh api --paginate` で全ページ取る）+ `body` だけの件数」になる事を確かめる。1つの指摘を別々のコメントで付けた時はコメントの数で数え（行の範囲に付けた1件は1件）、既存スレッドへの返信と前の review から残る指摘（ほかの人や bot が本文だけに書いた、行が無い分も。2e でインラインに付けた物は数える）は数えない（Phase 3c で新しく出し直した物は数える）。足りない分は1つの review にまとめて `event: COMMENT` で出し直す（最初の判定は残る。`commit_id` は最初の review と同じにする）。出し直した時は、両方の review の件数を足して比べる。`PENDING` なら `POST /pulls/<N>/reviews/<REVIEW_ID>/events` に `event` を渡して submit する。

#### Phase 4b — Approve sub-flow (when Phase 3e takes the Approve branch)

先に 4a の Step 0（head の再確認）を行う。head が動いていたら、Step 0 のとおり作り直し、新しい Phase 3e の結果で枝を選び直す。新しい差分を全部読み直していない head へ `APPROVE` は出さない。head が動いていない時だけ、Step build-v のレビュー本文を作り、返事へ返す（古い head の報告を返さん）。Approve の投稿 body は画像だけのままにする（手順2の例外を除く）。

1. **LGTM image fetch** (2-tier fallback):
   - Tier 1: `WebFetch(url="https://lgtmeow.com/", prompt="Extract one LGTM cat image URL in the form https://lgtm-images.lgtmeow.com/<date>/<uuid>.webp. Return only the URL, nothing else.")`
   - Tier 2: if Tier 1 returns no URL or returns prose instead, use `Bash`: `curl -sL https://lgtmeow.com/ | grep -oE 'https://lgtm-images\.lgtmeow\.com/[^"'\'']+\.(webp|png|jpg|gif)' | head -1`
   - If both fail, Approve without the image（本文は手順2の「判定: must 0件」の行と `@devin` の行と件数の行と付ける行が無い指摘と「見落とし N件」の行だけ）.

   Retry once on transient failure per tier.
2. **Approve body construction — image only, zero prose**:
   ```markdown
   ![LGTM](<image-url>)
   ```
   The body is exactly one image markdown line. No `LGTM 🙏`, no summary of what was
   verified, no follow-up request, no emoji line, no blank-line-separated sentence.
   Anything the reviewee must act on belongs in an inline comment or a separate issue,
   never in an Approve body.
   例外は、SUGGEST 以下の指摘を今回新しく出す時だけ。画像の下に「インライン N件・本文 N件」の1行を足し、付ける行が無い指摘はその下に1件2行までで足す（Step build-h）。今回新しく出す指摘が1件も無ければ（既存スレッドへの返信だけの時も）、件数の行は書かない。2e の見落としがある時は「見落とし N件」の1行も足す。
   Devin の PR の時は、本文の先頭に `@devin` の行も書く。
   `APPROVE` で出す時は、画像の下（画像が無い時は本文）に「判定: must 0件」の1行を必ず書く。マージできるかを見る AI は、この行で判定を見分ける。
3. **Post**: 冒頭の Step 0 で確かめた head を使う。`POST /repos/<O>/<R>/pulls/<N>/reviews` with `commit_id`（Step 0 で確かめたレビュー対象 head）, Phase 3e の表で決めた `event`（この枝では `APPROVE`） and `body: <approve_body>`. SUGGEST 以下の指摘が残っていれば、同じ呼び出しの `comments[]`（項目は 4a Step 2 と同じ。新規スレッドだけ）に載せる。Phase 3b.5 で予約した既存のボットスレッドへの返信は、review の投稿後に 4a Step 2 と同じ返信 API（`POST /repos/<O>/<R>/pulls/<N>/comments/<COMMENT_ID>/replies`、`@<author>` 付き）で出す。`APPROVE` が使えない時（自分の PR など）は `COMMENT`。この時だけ、画像のすぐ下に結論の行「must 0 件・should 0 件。自分の PR のため承認は出さない」を1行足す。
4. **Confirm**: 4a-post の Post-post verification を同じように行い、report the PR URL and re-display the body verbatim.

**Prohibited in 4b**:
- ANY non-image text in the Approve body — kudos, verification summary, follow-up
  request, `LGTM 🙏`. The Approve body is the image markdown line and nothing else.
  手順2の、「判定: must 0件」の行と `@devin` の行と件数の行と付ける行が無い指摘と「見落とし N件」の行のほかは、例外は `APPROVE` が使えず `COMMENT` で出す時だけで、その時は画像の下へ
  その結論の行を1行だけ足す。
  Check it yourself before posting (the hook was removed 2026-11-17).

### Phase 4c: Merge-readiness by evidence, never by flags

Whenever asked whether a PR can merge, or what still blocks it, the answer comes from the actual
state at the current head. `isResolved` is a button someone did or did not press, and an author's
「修正しました」 is a claim. Neither is evidence. Reporting a thread as blocking because its flag is
open is the same failure as reporting a PR as done because CI is green.

For every unresolved thread, every resolved bot thread, and every bot finding written only in a review body or a conversation comment (collect those with commands 2 and 3 of 0.5a 「判定の後の bot の指摘」, `<SUBMITTED_AT>` = `1970-01-01T00:00:00Z`), produce one row（指摘が無い bot の書き込みは表に載せない）:

| thread | 作者の返信 | head の現物 | 判定 |
|---|---|---|---|
| `<path>:<line>` 1行要約 | あり / なし | 確認したコマンドと結果 | 解消済み(resolve可) / 未対応 / 仕様確認のみ / 誤検知 / 直さない（理由を確認済み） |

- 返信で「直した」と言っている項目は、`git show <head>:<path>` か実行結果でその変更を目で見る。
  見ていない項目を「対応済み」と書かない。
- 現物が変わっていない項目は、次の「仕様確認のみ」「誤検知」「直さない（理由を確認済み）」のどれかの条件を満たさない限り「未対応」。返信の有無だけでは未対応から外さない。
- コード変更を伴わない返信は、作者でないレビュー役が、仕様の根拠（Issue・設計・依頼者の決定）と、現物が返信どおり仕様であることを確かめた時だけ「仕様確認のみ」とする。実害が無い・影響が小さいという理由だけでは未対応から外さない。
- 作者でないレビュー役が、現物で誤りだと確かめた指摘は「誤検知」とし、未対応から外す。
- 不具合でもセキュリティでもない指摘は、作者が直さない理由を返信していて、作者でないレビュー役がその理由を読んで認めた時だけ「直さない（理由を確認済み）」とし、未対応から外す。
- bot の指摘も同じ扱いで、resolve 済みでも外さない。現物が変わっていないのに、作者でないレビュー役が確かめた記録（上の3つの判定のどれかと、その根拠）が無ければ「未対応」。作者とレビュー役は login が同じ事があるので、`resolvedBy` でなく記録の文で見分ける（書式は 4a の Step 2）。bot が古い head を見て出した指摘は、現在の head で再確認して落とす。
- マージ可否は `mergeable` の一語で答えない。GitHub の値とローカルの `git merge-tree` を両方見て、
  食い違ったらその食い違いを報告する。GitHub 側の計算は stale になる。

**赤い表示は状態であって、止める仕組みやない。** `reviewDecision: CHANGES_REQUESTED`、
赤いチェック、`mergeStateStatus: UNSTABLE`、head より古い Approve — どれも値であって、
マージを止める条件かどうかは別に確かめて初めて分かる。値を見て「通らん」と書くのは、
`isResolved` を見て「未対応」と書くのと同じ誤りや。確かめる前に「詰まり」「ブロッカー」
「マージへの一手」と呼ぶな。

公開リポジトリの運用条件（「bot のレビューの扱い」の条件）は、GitHub が強制しなくてもマージ条件として残る。下の3手は GitHub 側の強制を調べる手順なので、この運用条件を消さず、可否欄では両方を分けて書く。

止める仕組みを探す3手（3つとも走らせてから可否を言う）:

```bash
gh api repos/<O>/<R>/rulesets                                    # 空なら1本も無い
gh api "repos/<O>/<R>/branches/<base をURLエンコード>/protection"    # 404 なら保護なし
gh pr list --repo <O>/<R> --state merged --limit 5 --json number,reviewDecision,baseRefName
```

3手目が要る理由: 設定が権限で 404 になる場合でも、同じ base へ `CHANGES_REQUESTED` の
ままマージされた実例が1件あれば、それが止めてへん証拠になる。`mergeable_state` は
`blocked` だけが「押せん」で、`unstable` は赤いチェックがあるだけの警告や。

報告では**この2つを別の節に置く**。混ぜると読み手は赤い行を全部ブロッカーと読む。

| 置き場所 | 何を入れるか |
|---|---|
| 「止める仕組みを探した結果」 | 上の3手の出力。無ければ「無い」と先に書く |
| 「赤いけど止めてへん状態」 | CHANGES_REQUESTED / 赤いチェック / UNSTABLE / 古い Approve。赤く塗らん |

Detection: マージ可否を答えた AND 上の3手の出力が報告に無い = VIOLATION。
Detection: `reviewDecision` か失敗チェックを「詰まり」「ブロッカー」「必要」と書いた
  AND それが必須設定であることを示してへん = VIOLATION。
Detection: 報告で赤いけど止めてへん状態を、止める仕組みと同じ節に並べた = VIOLATION。

Origin: 2026-08-25 example-org/example-web#3471。`CHANGES_REQUESTED` と赤い Vercel を
「詰まり2つ」として報告の1つの表に赤字で並べ、結論に「マージは今まだ通らん」、
マージ可否に「いいえ」と書いた。実際は rulesets が空・保護が 404・直近の #3498 が
CHANGES_REQUESTED のままマージ済みで、何も止めてへんかった。Phase 4c はこの時すでに
存在して「フラグやのうて現物」と書いてあり、スレッドの解消判定には当てたのに
`reviewDecision` とチェックには当てんかった。条文が無かったんやのうて、適用範囲が
スレッドだけに読めた。kouiso「そういう意味だとさっきの資料の書き方はすごく紛らわしい」。

### Phase 5: Post-post drift check

After all comments / Approve body are posted:

1. **Head SHA drift check**: re-fetch `headRefOid` and compare to the reviewed head SHA used in `commit_id`. If different, the
   PR head moved AFTER posting: re-fetch the diff, rebuild the affected comments, re-evaluate each finding against the new head (the author may have fixed it), delete the posted
   ones that no longer land on an existing line and re-post only the ones whose defect still applies (new `REVIEW_ID`, so step 2 below tracks both `REVIEW_ID`s), and report in one line
   `head が <old>→<new> に動いたので <N> 件を貼り直した（直っていた <M> 件は貼らなかった）`. Stop and report only when the new diff no
   longer contains the file at all. この手は inline comment の貼り直しだけで、Phase 4 で投稿した `event`（submitted review の状態）は選び直さん — Phase 4 の「ここで選び直さん」規則どおり。貼り直しの review は必ず `event: COMMENT` にする。貼り直しの review の `body` には「head が <old>→<new> に動いたので貼り直した」の1行を書く。新しい差分を全部読み直していない head へ `APPROVE` を付け直さない。`REQUEST_CHANGES` の後の貼り直しでも、元の変更依頼は残るので COMMENT で弱くはならない。その head での判定自体は、次にこの PR をレビューする回が新しい head で Phase 3e を回してその回の `event` を出す。それまでは直前の `event`（例: `REQUEST_CHANGES`）の表示が、MUST が無くなった後も残る——これは仕様で、放置ではない。
2. **Posted-count check**: re-fetch the posted review via `gh api --paginate repos/<O>/<R>/pulls/<N>/reviews/<REVIEW_ID>/comments` and confirm the count with the 4a-post Post-post verification formula, and that no thread duplicates an earlier posted comment (Phase 3c). 1 で消した物がある時、または新しい review が増えた時は、最初の回と新しい review を分けて比べる（消しただけで新しい review が無い時も同じ）。元の `REVIEW_ID` と新しい `REVIEW_ID` の両方を fetch する。最初の回は、4a-post で不足分を出し直した review も足して1つに数え、「投稿直後に確かめた件数 − 1 で消した件数」と比べる。新しい review は、投稿の前に決めた件数（貼り直すと決めた指摘）と比べ、`PENDING` でない事も確かめる。それぞれ「今のインラインの件数 + `body` だけの件数」と合えばよい。消した件数は「消してから貼り直した件数 + 直っていて、行も無くなったので消しただけの件数」と合わせる。直っていても行が残っていて消さなかった指摘は、この式に入れず、そのまま残す。直っていた指摘は不足に数えず、出し直さない。

Fix any issues immediately (投稿済みの comment は直さず、必要なら新しい review で訂正を1件出す。例外は head のずれで行が消えた時だけで、その物だけを消し、新しい head で指摘を見直して、まだ当てはまる時だけ貼り直す).

---

投稿本文の規約は Step build-iii が唯一の正本。タグもカテゴリコードも本文に出さん。

---

## API Reference

Posting uses `gh api`:

- Checking existing submitted reviews: `GET /repos/<O>/<R>/pulls/<N>/reviews`
- Posting a review with inline comments: `POST /repos/<O>/<R>/pulls/<N>/reviews` (`event`, `comments[]`)
- Replying to existing threads with REST `/pulls/<N>/comments/<COMMENT_ID>/replies`
- 投稿済みの comment は更新しない。削除は Phase 5 で head が動いて行が消えた時だけ: `deletePullRequestReviewComment`

---

## CodeRabbit & Bot Thread Handling

Phase 3b.5 generalizes the duplicate filter to **all bots and human reviewers**. The CodeRabbit-specific rules below remain as a concrete template:

### 1. Reply to existing bot threads

When CodeRabbit (or any review bot) has posted unresolved inline comments overlapping with your finding, reply to that thread instead of creating a new one.

- Fetch all comments in Phase 1
- Identify bot comments by author login (`coderabbitai[bot]`, `github-actions[bot]`, etc.)
- Skip resolved threads (treat as new finding instead)
- Reply via REST: `gh api -X POST /repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/comments/<COMMENT_ID>/replies -f body="..."`

### 2. Mention the PR author in the reply

`@username` so they receive a notification.

### 3. Remind the author to reply to the bot

If the bot thread has no reply from the PR author yet:

> CodeRabbit のコメントも人間のレビュワーと同じように、スレッドで返信いただけると助かります。不具合とセキュリティの指摘は直して「修正しました」と返信してください。誤検知か仕様どおりだと思う時は、理由を返信してください。レビュー役が現物で確かめます。ほかの指摘は、直すか、直さない理由を返信してください。

### 4. Summarize the bot's point

Include a brief summary so the author does not need to re-read the original comment.

---

## Appendix A — 観点ごとの具体チェックリスト（旧 /review-pr のチェックリストを吸収）

Phase 2 の6観点は、このリストを当てて具体化する。観点名だけでは何を見るか決まらんので、
subagent へ渡す prompt にはこの節を貼る。

### コード品質・アンチパターン

### アンチパターン検出

以下のアンチパターンを発見したら**必ず指摘**：

1. **TypeScript/JavaScript**
   - TypeScript の検査を切るコメントの追加（MUST の h）。外すのは、生成の道具が出すファイルの中の物と、規則が止める書き方そのものが仕様で要る所で理由を同じ所に書いた物だけ。`any`・非 null の `!`・型の検査を切る物は、理由があっても外さない
   - `as`による型アサーション（型ユーティリティで解決すべき）
   - ネストが深すぎる条件分岐（早期リターンで解決）
   - マジックナンバー・マジックストリング（定数化すべき）
   - 同じ処理の重複（共通化・抽象化すべき）

2. **React/React Native**
   - 不要な再レンダリングを引き起こす実装
   - useEffect内での依存配列の不備
   - 状態管理の不適切な設計（props drilling等）
   - インラインスタイルの乱用

3. **バックエンド（NestJS/Prisma）**
   - N+1クエリ（`include`や`select`で解決）
   - トランザクション漏れ（複数DB操作の整合性）
   - エラーハンドリングの不備（握り潰し等）
   - 環境変数の直接参照（DIやConfigServiceを使うべき）

4. **セキュリティ**
   - 機密情報のハードコーディング
   - 入力値のバリデーション不足
   - SQLインジェクション・XSSの脆弱性
   - 認証・認可チェックの漏れ

### 後方互換・リリース順チェック（旧クライアント影響）

サーバー側の契約変更を含む差分では**必ず**確認：

1. **旧クライアント破壊の検知** - GraphQLフィールド/enum の削除・リネーム、既存フィールドの挙動変更、RESTレスポンスキーの削除、必須化・バリデーション強化が、まだ更新していない既リリースアプリを壊さないか
2. **該当シグナルがあれば** skill `old-client-impact-merge-guard` を読み込んで判定する（MUST級。このファイルの「レビュー基準 — 判断の物差し」節、MUST の d 項に対応）
3. **リリース順の指摘** - API先行デプロイで旧アプリの体験が壊れる場合は、`@deprecated`+安全な値の維持、クライアントバージョン出し分け、強制update後の有効化などの代替をコメントで提案する

### より良い実装の提案

1. **可読性向上**: 命名改善、処理分割、早期リターン
2. **パフォーマンス向上**: 不要計算削除、メモ化、クエリ最適化
3. **保守性向上**: テスト容易性、拡張性、既存パターン準拠

### コメント・差分の品質

### コメント粒度チェック

PRの差分に含まれるコメントを全てチェックし、以下に該当するものは**削除を提案**：

1. **自明なコメント（What）** - 関数名・変数名で自明な処理の説明
2. **削除対象の判断基準** - 「このコメントを消したら、コードの意図が分からなくなるか？」 → NOなら削除
3. **残すべきコメント** - 非自明な意図・理由（Why）の説明、外部要因による制約の説明、警告・注意事項

### 不必要な差分チェック

1. **スコープ外の変更** - Issue/PRの目的と関係ない変更
2. **余計なフォーマット変更** - 目的と無関係なインデント変更
3. **不要なコードの追加** - 使われていないimport、変数、console.log

### 根拠の無い変更

書いた人が良かれと思って足した制限・確認画面・注意書き・検査は、本人には気づきにくい。印象で決めず、出どころをたどって決める。

1. 差分が足す・変える・外す物のうち、使う人に見える物と、後で手入れが要る仕組みだけを書き出す。単体試験・E2E・コメント・動きの変わらない内部の直しは書き出さない。頼まれた物を動かすのに欠かせない部品（読み込み中と失敗の表示など）は、頼まれた物に含める。
2. 物ごとに出どころを1つ探す。探すのは PR と、紐づく Issue と、親 PBI の本文・コメント・レビューまで。出どころになるのは、人の言葉（リンクか日付つきの引用）、実害の証拠、法令やストア規約の条文、測った数字。AI が自分の考えで書いた文は、投稿者の名義が人でも出どころにしない。
3. 条文や規約が理由なら原文を開く。求めている範囲を超えて足した分は、出どころが無い物として扱う。
4. 理由が「念のため」「一般的に」「利用者は〜のはず」の類なら、出どころを必ず開く。
5. 決まった事だけが書かれ、人の言葉の引用が無い物は、MUST にせず `[Q]` で原文と日付を求める。

出どころが無ければ MUST（g）。指摘には、外す行と、探した場所と、「出どころを PR 本文に写せば取り下げる」を書く。コードか再現で実在を示せる認証・権限・個人情報・課金・データ消失の穴の直しは、この節の対象にしない。

### テストを書く・直す・消す基準

テストは、決めた振る舞いが壊れた時に落ちるために書く。カバレッジの数字は、守られていない振る舞いを探す手がかりにだけ使う。「テストが無い」で終えず、足す入力を具体的に書く。

- 本番コードの振る舞いを変えたら、同じ PR でテストを足すか直す。要らない時は、理由を PR 本文に書く。
- 期待値は仕様・Issue から取る。実装を動かして出た値を写さない。
- 入力は同値クラスごとに代表1件と、結果が変わる境界（下限の外・下限・上限・上限の外）を取る。失敗の経路（無効な入力・権限なし・外部の失敗）も書く。
- その直しを守るために足したテストは、直した行を戻すと落ちることを確かめる。落ちないなら何も守っていないので、書き直すか消す。
- mock の呼ばれ方だけを確かめず、観測できる結果を確かめる。外への送信そのものが振る舞いである所は、送った内容を確かめる。
- 仕様が変わって守る物が無くなったテストは、理由を PR 本文に書いてから消す。
- 落ちるテストや不安定なテストを、消す・`skip`・期待値を弱めるで緑にしない。

### 証跡の監査

PR 本文とコメントの証跡（動画・画像・ログ）を、差分と突き合わせて見る。証跡の決まりの正本は skill `pr-rules`。

- 差分で変わった振る舞いが写っているか。別の画面・今の head より前の版・別の環境やデータの物は、証跡が無い物として扱う（MUST の f）。
- 変わった経路の前後が欠けていれば不足。同じ画面の重複や無関係な画面の大量添付は `[SHOULD]`。
- 点検表の印と実態が合っているか。見ていない画面や動かしていない挙動を、承認の根拠にしない。

## Inline posting is mandatory (kouiso personal, every repo)
Every reviewer round has a poster step: findings are posted to the PR's Files changed as inline comments (`POST /pulls/{n}/reviews`, `comments[]` with path/line, `event` は Phase 3e の表で決めた値, one call per round; findings with no line in the diff go in the review body (Step build-h); one out-of-range entry in comments[] makes the whole call fail with 422), as a human reviewer would. A reviewer that only returns findings (JSON) to an orchestrator is not a review unless the caller posts them inline. Fixes are answered in the inline threads, never silently. This applies to every PR review, hand-written Workflows included, not only when this skill or a repo code-review skill runs. A script or prompt must contain `POST /pulls/{n}/reviews` with `comments`, or the literal line `inline-post: caller`. Check it yourself before launch (the hook was removed 2026-11-17). Origin: 2026-10-28 kouiso, a Workflow posted only a final LGTM.
