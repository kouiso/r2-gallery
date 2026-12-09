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

// 公開 PR のマージ判定は、表示や件数ではなく現 head の job-result と現行 diff へ結び付ける。
// 文言だけの検査では意味の後退を掴めないため、節ごとの構造と写しの一致を見る。
describe('review-pr skill の公開レビュー条件', () => {
  it('完了判定は jobs API と job-result API で行い、GitHub check に依存しない', () => {
    const mergeRule = section('- マージの条件:', '- 位置づけ:')
    expect(mergeRule).toContain('GET https://api.devin.ai/pr-review/jobs?pr_path=')
    expect(mergeRule).toContain('curl --compressed')
    expect(mergeRule).toContain('https://api.devin.ai/pr-review/job-result/<job_id>/<version_id>')
    expect(mergeRule).toContain('`commit_sha` が今の head')
    expect(mergeRule).toContain('`status` が `completed`')
    expect(mergeRule).toContain('`metadata.is_finished` が true')
    expect(mergeRule).toContain('GitHub check の `status: COMPLETED` は実行が止まった意味')
  })

  it('公開の判定・CodeRabbit の解決・取得できない間のマージ停止を条件に持つ', () => {
    const rule = section('- **公開リポジトリの Devin Review**:', '- 位置づけ:')
    expect(rule).toContain('`PUBLIC` かで決める')
    expect(rule).toContain('CodeRabbit が出ている PR は、その指摘も Devin Review と同じく今の head で解決済みであることをマージ条件にする')
    expect(rule).toContain('job が無い、別の head のものだけがある、`completed` でない、最終 version が unfinished、または結果を取れない間は未実施・実行中としてマージしない')
  })

  it('Devin Review が残高切れで走らない間は、監督の must 0件で代える出口が全箇所にある', () => {
    const rule = section('- マージの条件:', '- 位置づけ:')
    expect(rule).toContain('`trial_expired_no_balance`')
    expect(rule).toContain('今の head の監督の「判定: must 0件」')
    expect(rule).toContain('severity を問わず全部')
    expect(rule).toContain('直した commit か直さない理由')
    expect(rule).toContain('「実施したテスト」に1行書く')
    expect(rule).not.toContain('「マージ前の確かめ」に1行書く')
    expect(rule).toContain('元の条件に戻す')
    const gate = section('#### Phase 3e', '**UI unseen')
    expect(gate).toContain('残高切れで走らない間は')
    const readiness = section('**Merge-readiness per PR is mandatory', '`いいえ` is for reasons')
    expect(readiness).toContain('残高切れで走らない間は、今の head の監督の must 0件で代えられる')
    expect(readiness).toContain('「実施したテスト」に1行書く')
    expect(readiness).not.toContain('「マージ前の確かめ」に1行書く')
    const probes = section('公開リポジトリの運用条件', '止める仕組みを探す3手')
    expect(probes).toContain('今の head の監督の must 0件')
  })

  it('bug は配列の件数ではなく現 head で成り立つかで仕分ける', () => {
    const mergeRule = section('- マージの条件:', '- 位置づけ:')
    expect(mergeRule).toContain('今の head で成り立つ bug 指摘が0件')
    expect(mergeRule).toContain('配列の件数だけで判定せず')
    expect(mergeRule).toContain('`resolved_by_devin` が true')
    expect(mergeRule).toContain('現在の head で直っているもの')
    expect(mergeRule).toContain('誤検知と分かったもの')
    expect(mergeRule).toContain('理由を帳票へ1行ずつ残して残存 bug から外す')
  })

  it('bot は補助で、レビュー担当の代わりにはならないが公開条件は満たす', () => {
    const position = section('- 位置づけ:', 'Origin:')
    expect(position).toContain('2つは補助で、マージに要る別のレビュー担当のレビューの代わりにはならない')
    expect(position).toContain('ただし上の公開リポジトリの完了条件は満たす')
  })

  it('bot 指摘の取り直し手順は 2d を正本にして jobs と job-result まで読む', () => {
    const cross = section('公開リポジトリでも、この 2d は省略しない。', 'After the unified Coverage Matrix exists')
    expect(cross).toContain('bot の指摘の取り直しはこの節の手順だけを正本にする')
    expect(cross).toContain('Phase 3e の投稿判断の直前')
    expect(cross).toContain('投稿または Phase 6 引き継ぎの直前')
    expect(cross).toContain('jobs と最終 version の job-result を取り直す')
    expect(cross).toContain('visibility が `PUBLIC` の時だけ')
    expect(cross).toContain('`Cross-review skipped` の行は作らない')

    const prePost = section('If SHA matches → proceed.', '**Step 0.5')
    expect(prePost).toContain('canonical procedure is in 2d')
    expect(prePost).toContain('no GitHub thread carries yet')
    expect(prePost).not.toContain('re-run the same `reviewThreads` query used in 2d')
  })

  it('3e は現物の判定だけで、返信は Phase 4・resolve は skill の外へ分ける', () => {
    const gate = section('#### Phase 3e', '**UI unseen')
    expect(gate).toContain('直っているものは「直っている」と帳票へ書くだけ')
    expect(gate).toContain('この 3e では返信も resolve もしない')
    expect(gate).toContain('返信が要るものは Phase 4 の承認経路へ載せ')
    expect(gate).toContain('resolve は skill の外で作成者か監督が行う')
    expect(gate).toContain('返信済みでも「未対応」に数える')
    expect(gate).toContain('仕様どおりと分かるものだけ')
    expect(gate).not.toContain('直っているものは返信して resolve し')
  })

  it('4c は実害が無いという返信だけでは未対応から外さない', () => {
    const evidence = section('### Phase 4c', '止める仕組みを探す3手')
    expect(evidence).toContain('実害が無い・影響が小さいという理由だけでは未対応から外さない')
    expect(evidence).toContain('仕様の根拠')
    expect(evidence).toContain('現物が返信どおり仕様であること')
  })

  it('マージ可否表と運用条件も現 head で成り立つ bug 0件を使う', () => {
    const readiness = section('**Merge-readiness per PR is mandatory', '`いいえ` is for reasons')
    expect(readiness).toContain('今の head で成り立つ bug 指摘が0件')
    const probes = section('公開リポジトリの運用条件', '止める仕組みを探す3手')
    expect(probes).toContain('現 head の Devin Review の完了と指摘の解決')
  })

  it('.claude 側の SKILL.md は正本と同じ', () => {
    expect(claudeBody).toBe(body)
  })
})
