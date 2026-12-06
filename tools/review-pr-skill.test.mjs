import { readFileSync } from 'node:fs'
import { describe, expect, it } from 'vitest'

const body = readFileSync('.agents/skills/review-pr/SKILL.md', 'utf8')

// bot の指摘はレビュー構築の途中でも増える。投稿・引き継ぎの直前に読み直さないと、
// 未確認の指摘が人の submit へ流れる。
describe('review-pr skill の公開レビュー条件', () => {
  it('投稿と Phase 6 引き継ぎの前に bot スレッドを読み直す', () => {
    expect(body).toContain('Before posting or handing off, re-run the same `reviewThreads` query')
    expect(body).toContain('Run this check again immediately before the Phase 6 handoff')
  })

  it('公開リポジトリのマージ条件に CodeRabbit 解決を含める', () => {
    expect(body).toContain('CodeRabbit が出ている PR は、その指摘も Devin Review と同じく今の head で解決済みであることをマージ条件にする')
  })
})
