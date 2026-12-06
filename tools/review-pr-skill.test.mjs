import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'

const body = readFileSync('.agents/skills/review-pr/SKILL.md', 'utf8')
const claudeBody = readFileSync('.claude/skills/review-pr/SKILL.md', 'utf8')

const section = (startMarker, endMarker) => {
  const start = body.indexOf(startMarker)
  expect(start, `${startMarker} がある`).toBeGreaterThanOrEqual(0)
  const end = body.indexOf(endMarker, start)
  expect(end, `${endMarker} がある`).toBeGreaterThanOrEqual(0)
  return body.slice(start, end)
}

// レビュー投稿は、読んだ head と必要な開示を必ず PR へ結び付ける。
// head drift の修復で本文だけ新しくなり、投稿が古い head や空の body へ行く事故を防ぐ。
describe('review-pr skill の投稿契約', () => {
  it('head drift 後は Phase 2 からやり直し、新しい head と gate を使う', () => {
    expect(body).toContain('re-run Phase 2 for the new or changed files')
    expect(body).toContain('replace the reviewed head SHA with the new head')
    expect(body).toContain('The new Phase 3e result decides whether the flow goes to 4a or 4b')
  })

  it('event は Phase 3e の表で決まり、4a・4b は選び直さない', () => {
    const gate = section('#### Phase 3e', '**UI unseen = Approve しない。**')
    expect(gate).toContain('`[MUST] >= 1` | Phase 4a、`event: REQUEST_CHANGES`')
    expect(gate).toContain('`[MUST] = 0` AND `[SHOULD] >= 1` | Phase 4a、`event: COMMENT`')
    expect(gate).toContain('cross-review unresolved W = 0 | Phase 4b、`event: APPROVE`')
    expect(gate).toContain('cross-review unresolved W ≥ 1 | Phase 4a、`event: COMMENT`')
    expect(gate).toContain('自分が作った PR など、GitHub の仕様で `REQUEST_CHANGES` / `APPROVE` が使えない時')

    const posting = section('## 投稿', '### 配布')
    expect(posting).toContain('自分が作った PR は承認しない（`APPROVE` を出さない）')
    expect(posting).toContain('この時は `COMMENT` で出し')

    const line4a = body.split('\n').find((entry) => entry.startsWith('- New threads:'))
    expect(line4a).toContain('`event` は Phase 3e の表で決めた値をそのまま使う')
    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve).toContain('Phase 3e の表で決めた `event`')
  })

  it('APPROVE を COMMENT へ落とす時だけ、自分の PR である断りを画像の下へ足す', () => {
    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve).toContain('この時だけ、画像の下に「自分の PR のため承認は出さない」と1行足す')
    expect(approve).toContain('例外は `APPROVE` が使えず `COMMENT` で出す時だけ')
  })

  it('4a の投稿は commit_id と review body を付ける', () => {
    const line = body.split('\n').find((entry) => entry.startsWith('- New threads:'))
    expect(line).toContain('`commit_id`')
    expect(line).toContain('`body`')
    expect(line).toContain('Step 0 で確かめたレビュー対象 head')
  })

  it('4b も投稿前に head を確かめ commit_id を付ける', () => {
    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve).toContain('Step 0')
    expect(approve).toContain('`commit_id`')
  })

  it('4b でも build-v のレビュー本文を返事へ返す', () => {
    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve).toContain('Step build-v のレビュー本文を作り、返事へ返す')
  })

  it('投稿済み comment の例外は head ずれで行が消えた時だけと各所で同じ', () => {
    const phase3c = section('#### Phase 3c', '| Existing posted comment matches current finding')
    expect(phase3c).toContain('例外は Phase 5 だけ')
    expect(phase3c).toContain('head が動いて行が消えた時')
    const phase5 = section('### Phase 5', '---')
    expect(phase5).toContain('例外は head のずれで行が消えた時だけ')
    expect(body).toContain('削除は Phase 5 で head が動いて行が消えた時だけ')
  })

  it('.claude 側の SKILL.md は正本と同じ', () => {
    expect(claudeBody).toBe(body)
  })
})
