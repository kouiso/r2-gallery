import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'

const body = readFileSync('.agents/skills/review-pr/SKILL.md', 'utf8')

// レビュー投稿は、読んだ head と必要な開示を必ず PR へ結び付ける。
// head drift の修復で本文だけ新しくなり、投稿が古い head や空の body へ行く事故を防ぐ。
describe('review-pr skill の投稿契約', () => {
  it('head drift 後は Phase 2 からやり直し、新しい head と gate を使う', () => {
    expect(body).toContain('re-run Phase 2 for the new or changed files')
    expect(body).toContain('replace the reviewed head SHA with the new head')
    expect(body).toContain('The new Phase 3e result decides whether the flow goes to 4a or 4b')
  })

  it('4a の投稿は commit_id と review body を付ける', () => {
    const line = body.split('\n').find((entry) => entry.startsWith('- New threads:'))
    expect(line).toContain('`commit_id`')
    expect(line).toContain('`body`')
    expect(line).toContain('Step 0 で確かめたレビュー対象 head')
  })

  it('4b も投稿前に head を確かめ commit_id を付ける', () => {
    const approve = body.slice(body.indexOf('#### Phase 4b'), body.indexOf('### Phase 4c'))
    expect(approve).toContain('Step 0')
    expect(approve).toContain('`commit_id`')
  })

  it('4b でも build-v のレビュー本文を返事へ返す', () => {
    const approve = body.slice(body.indexOf('#### Phase 4b'), body.indexOf('### Phase 4c'))
    expect(approve).toContain('Step build-v のレビュー本文を作り、返事へ返す')
  })
})
