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
    expect(gate).toContain('前回の指摘が未対応」の開示が無い | Phase 4b、`event: APPROVE`')
    expect(gate).toContain('cross-review unresolved W ≥ 1 AND Phase 3c の「前回の指摘が未対応」の開示が無い | Phase 4a、`event: COMMENT`')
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
    expect(approve).toContain('この時だけ、画像のすぐ下に結論の行「must 0 件・should 0 件。自分の PR のため承認は出さない」を1行足す')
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

  it('画面未確認で落とすのは APPROVE だけで、REQUEST_CHANGES は弱めない', () => {
    const gate = section('#### Phase 3e', '**UI unseen = Approve しない。**')
    expect(gate).toContain('落とすのは表が `APPROVE` を選んだ時だけ')
    expect(gate).toContain('`COMMENT` に弱めない')
  })

  it('前回の未対応の指摘は再投稿しなくても重さ別の件数に入れる', () => {
    const phase3c = section('#### Phase 3c', '| Existing posted comment matches current finding')
    const row = body.split('\n').find((entry) => entry.startsWith('| Existing posted comment matches current finding'))
    expect(phase3c).toContain('例外は Phase 5 だけ')
    expect(row).toContain('件数には元の重さのまま数え')
    expect(section('#### Phase 3e', '| Condition')).toContain('元の重さのまま足した数')
  })

  it('複数行の指摘は start_line と start_side も送る', () => {
    const line = body.split('\n').find((entry) => entry.startsWith('- New threads:'))
    expect(line).toContain('`start_line` と `start_side`')
    expect(line).toContain('side')
  })

  it('仕様の相談などは投稿せず、付ける行が無い指摘は body に入れる', () => {
    const buildV = section('###### Step build-v', '##### 4a-post')
    expect(buildV).toContain('コードブロックにも `body` にも入れない')
    expect(buildV).toContain('付ける行が無い指摘は、`投稿する文面` を `body` に入れる')
    const buildH = section('###### Step build-h', '###### Step build-i')
    expect(buildH).toContain('重さを問わず全部インライン')
    expect(buildH).toContain('この PR の欠陥で付ける行が無い指摘が `body` に無い = VIOLATION')
  })

  it('投稿後に submit 済みと件数を読み戻す', () => {
    const post = section('##### 4a-post', '#### Phase 4b')
    expect(post).toContain('`PENDING` でない事')
    expect(post).toMatch(/今回新しく出す指摘の件数 = インラインの件数（[^）]*）\+ `body` だけの件数/)
    expect(post).toContain('`gh api --paginate` で全ページ')
  })

  it('head drift で落とすのは該当の指摘だけで、全体を止めない', () => {
    expect(body).toContain('Drop only the findings whose file the new diff no longer')
    expect(body).toContain('Do not stop the whole review for one dropped finding')
  })

  it('4b は head を確かめてから報告を返し、ボットスレッドへの返信も出す', () => {
    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve.indexOf('4a の Step 0')).toBeLessThan(approve.indexOf('Step build-v のレビュー本文を作り'))
    expect(approve).toContain('既存のボットスレッドへの返信')
    expect(approve).toContain('/comments/<COMMENT_ID>/replies')
  })

  it('貼り直す前に新しい head で指摘を見直す', () => {
    const phase5 = section('### Phase 5', '---')
    expect(phase5).toContain('re-evaluate each finding against the new head')
    expect(phase5).toContain('新しい head で指摘を見直して')
    expect(body).toContain('まだ当てはまる物だけを貼り直す')
  })

  it('人の reviewer と重なっても現 head で確かめた指摘は重さを件数に入れる', () => {
    const duplicate = section('#### Phase 3b.5', '#### Phase 3c')
    expect(duplicate).toContain('count it with its original severity in Phase 3d・3e')
    expect(section('#### Phase 3e', '| Condition')).toContain('人の reviewer の未解決スレッド')
  })

  it('gate 表では未解決の異議と前回未対応の開示の有無が重ならない', () => {
    const gate = section('| Condition | Branch |', '**`event` の決め方はこの表が唯一の正本。**')
    expect(gate).toContain('cross-review unresolved W ≥ 1 AND Phase 3c の「前回の指摘が未対応」の開示が無い')
    expect(gate).toContain('cross-review unresolved W = 0 AND Phase 3c の「前回の指摘が未対応」の開示が有る')
    expect(gate).toContain('cross-review unresolved W ≥ 1 AND Phase 3c の「前回の指摘が未対応」の開示が有る')
  })

  it('inline comment には投稿する文面だけを入れ、報告項目は chat に残す', () => {
    const buildV = section('###### Step build-v', '##### 4a-post')
    expect(buildV).toContain('各項目の `投稿する文面` だけを `comments[]` に載せて')
    expect(buildV).toContain('題・`どうなる`・`どうする`・確信度は `comments[]` にも入れない')
    expect(body).toContain("only each finding's `投稿する文面` becomes `comments[]`")

    const line = body.split('\n').find((entry) => entry.startsWith('- New threads:'))
    expect(line).toContain('`投稿する文面` だけ')
    expect(line).toContain('題・`どうなる`・`どうする`・確信度は入れない')
  })

  it('既存スレッドだけの必須指摘は変更依頼の body で参照できる', () => {
    const buildV = section('###### Step build-v', '##### 4a-post')
    expect(buildV).toContain('既存スレッドの未対応指摘の参照')
    expect(buildV).toContain('reviewer・thread URL・題')
    expect(buildV).toContain('既存スレッドにだけある指摘は、開示部分に')
    expect(buildV).toContain('`comments[]` には載せない')
    expect(buildV).toContain('件数に入れた指摘が既存の未解決スレッドにだけある')
  })

  it('UI 未確認で承認を見送る時は画面と確認の手間を body へ書く', () => {
    const buildV = section('###### Step build-v', '##### 4a-post')
    expect(buildV).toContain('UI 未確認時の画面と確認にかかる手間')
    expect(buildV).toContain('UI 未確認で `APPROVE` を見送った')
    expect(buildV).toContain('未確認の画面と確認にかかる手間が無い')
  })

  it('head drift の貼り直し review は COMMENT で、未確認の head を再承認しない', () => {
    const phase5 = section('### Phase 5', '---')
    expect(phase5).toContain('貼り直しの review は必ず `event: COMMENT`')
    expect(phase5).toContain('`APPROVE` を付け直さない')
    expect(phase5).toContain('元の `REVIEW_ID` と新しい `REVIEW_ID` の両方')

    const approve = section('#### Phase 4b', '### Phase 4c')
    expect(approve).toContain('新しい差分を全部読み直していない head へ `APPROVE` は出さない')
  })

  it('再レビュー監査の起動は、実際に投稿する名義で見る', () => {
    const audit = section('#### 2e', '### Phase 3:')
    expect(audit).toContain('authored by the posting account')
    expect(audit).toContain('gh api user --jq .login')
  })

  it('公開リポジトリでは現 head の Devin Review 完了と bot 指摘の解決をマージ条件にする', () => {
    const rule = section('### 公開リポジトリの Devin Review', '## 文句が出たら')
    expect(rule).toContain('`PUBLIC` かで決める')
    expect(rule).toContain('GET https://api.devin.ai/pr-review/jobs?pr_path=')
    expect(rule).toContain('`commit_sha` が今の head')
    expect(rule).toContain('`status` が `completed`')
    expect(rule).toContain('`metadata.is_finished` が true')
    expect(rule).toContain('配列の件数だけで判定せず')
    expect(rule).toContain('理由を帳票へ1行ずつ残して残存 bug から外す')
    expect(rule).toContain('CodeRabbit が出ている PR は、その指摘も Devin Review と同じく今の head で解決済みであることをマージ条件にする')
    expect(rule).toContain('`trial_expired_no_balance`')
    expect(rule).toContain('severity を問わず全部')
    expect(rule).toContain('修正を入れた後はその修正後の head')
    expect(rule).toContain('直した commit か直さない理由')
    expect(rule).toContain('「実施したテスト」に1行書く')
    expect(rule).not.toContain('「マージ前の確かめ」に1行書く')
    expect(rule).toContain('元の条件に戻す')
    expect(rule).toContain('起動 API の呼び出しもしない')
    expect(rule).toContain('状態や job-result の読み取りは 2d・4c の手順で行う')
  })

  it('bot 指摘の取り直しは 2d を正本にし、Devin API は公開リポジトリだけに使う', () => {
    const cross = section('#### 2d', '#### 2e')
    expect(cross).toContain('bot の指摘の取り直しはこの節の手順だけを正本にする')
    expect(cross).toContain('Phase 3e の判定の直前')
    expect(cross).toContain('投稿の直前')
    expect(cross).toContain('jobs と最終 version の job-result を取り直す')
    expect(cross).toContain('visibility が `PUBLIC` の時だけ')
    expect(cross).toContain('`Cross-review skipped` の行は作らない')
  })

  it('投稿直前は GitHub に無い Devin job-result の指摘も差し戻す', () => {
    const prePost = section('If SHA matches → proceed.', '**Step 1')
    expect(prePost).toContain('canonical procedure is in 2d')
    expect(prePost).toContain('no GitHub thread carries yet')
  expect(prePost).toContain('re-run Phase 3e with the finding included')
    expect(prePost).not.toContain('re-run the same `reviewThreads` query used in 2d')
  })

  it('4c は実害が無いという返信だけでは未対応から外さない', () => {
    const evidence = section('### Phase 4c', '止める仕組みを探す3手')
    expect(evidence).toContain('実害が無い・影響が小さいという理由だけでは未対応から外さない')
  expect(evidence).toContain('返信の有無だけでは未対応から外さない')
    expect(evidence).toContain('仕様の根拠')
    expect(evidence).toContain('現物が返信どおり仕様であること')
    expect(evidence).toContain('現 head の Devin Review の完了と、Devin Review・CodeRabbit の指摘の解決')
    expect(evidence).toContain('GitHub が強制しなくてもマージ条件として残る')
  })

  it('.claude 側の SKILL.md は正本と同じ', () => {
    expect(claudeBody).toBe(body)
  })
})
