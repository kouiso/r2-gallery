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
  it('相互確認が両方使えない回は Approve の枝に入らず、must 0件と書かない', () => {
    const body = readFileSync('.agents/skills/review-pr/SKILL.md', 'utf8')
    const gate = body.slice(body.indexOf('#### Phase 3e'), body.indexOf('**UI unseen = Approve しない。**'))
    expect(gate).toContain('`Cross-review unavailable:` の回は 4b に入らない')
    expect(gate).toContain('「判定: must 0件」も「must 0 件」も書かない')
  })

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

  it('公開リポジトリでは別の AI の must 0件・反証役の異議なし・bot 指摘の解決をマージ条件にする', () => {
    const rule = section('### bot のレビューの扱い', '## 文句が出たら')
    expect(rule).toContain('Devin Review は起こさず、待たず、マージの条件にしない')
    expect(rule).toContain('反証役の異議が残っていない事が要る')
    expect(rule).toContain('異議が残った回（unresolved が1以上）は数えない')
    expect(rule).toContain('検査など、ほかの条件は変えない')
    expect(rule).toContain('作った AI とは別のレビュー役')
    expect(rule).toContain('反証役')
    expect(rule).toContain('重さを問わず全部')
    expect(rule).toContain('直した commit か直さない理由')
    expect(rule).toContain('解決してからマージする')
  })

  it('bot 指摘の取り直しは 2d を正本にし、Devin の API は呼ばない', () => {
    const cross = section('#### 2d', '#### 2e')
    expect(cross).toContain('bot の指摘の取り直しはこの節の手順だけを正本にする')
    expect(cross).toContain('Phase 3e の判定の直前')
    expect(cross).toContain('投稿の直前')
    expect(cross).toContain('`reviewThreads` を取り直す')
    expect(cross).not.toContain('api.devin.ai')
    expect(cross).toContain('`Cross-review skipped` の行は作らない')
  })

  it('投稿直前は新しく付いた bot の指摘を差し戻す', () => {
    const prePost = section('If SHA matches → proceed.', '**Step 1')
    expect(prePost).toContain('canonical procedure is in 2d')
    expect(prePost).toContain('a new `reviewThreads` thread')
  expect(prePost).toContain('re-run Phase 3e with the finding included')
    expect(prePost).not.toContain('re-run the same `reviewThreads` query used in 2d')
  })

  it('bot の指摘は理由の返信と resolve だけでは消えず、本文と会話欄の分も拾う', () => {
    const text = readFileSync('.agents/skills/review-pr/SKILL.md', 'utf8')
    const has = (phrase) => expect(text, phrase).toContain(phrase)
    has('ただし、今の head で成り立つ不具合とセキュリティの指摘は、直すまでマージしない')
    // 判定の後と投稿の直前に、行の指摘・レビュー本文・会話欄の3つを読む
    has('| 判定の後に bot の指摘が付いた')
    has('issues/<PR_NUMBER>/comments --jq \'.[] | select(.user.type == "Bot" and .user.login != "<REVIEWER_LOGIN>" and .updated_at > "<SUBMITTED_AT>")')
    has('2本目と3本目のコマンドも流す')
    has('`1970-01-01T00:00:00Z`')
    has('or a review body or conversation comment read as described in 2d')
    // 作者が自分で resolve した指摘と、誤検知の行き先
    has('resolve 済みでも Phase 4c の決め方で「未対応」になる bot のスレッド')
    has('every resolved bot thread, and every bot finding written only in a review body or a conversation comment')
    has('resolve 済みでも外さない')
    has('`resolvedBy` でなく記録の文で見分ける')
    has('指摘は「誤検知」とし、未対応から外す')
    has('/ 仕様確認のみ / 誤検知 / 直さない（理由を確認済み） |')
    has('不具合とセキュリティの指摘は直して「修正しました」と返信してください')
    has('（不具合とセキュリティの指摘は「bot のレビューの扱い」が先）')
    has('bot の指摘は作者の動きと分けて、表の2行目で見る')
    has('# 判定の後の bot の指摘（対象を選ぶために使う）')
    has('3本目は PR の会話欄の書き込み')
    has('3本目は updated_at で比べる')
    has('.in_reply_to_id == null and .created_at > "<SUBMITTED_AT>")')
    has('.body != "" and .submitted_at > "<SUBMITTED_AT>")')
    has('次の「仕様確認のみ」「誤検知」「直さない（理由を確認済み）」のどれかの条件を満たさない限り「未対応」')
    has('作者でないレビュー役が、仕様の根拠（Issue・設計・依頼者の決定）と、現物が返信どおり仕様であることを確かめた時だけ')
    // 不具合でない指摘の出口と、確かめの記録の置き場と書式
    has('作者でないレビュー役がその理由を読んで認めた時だけ「直さない（理由を確認済み）」とし、未対応から外す')
    has('確かめた記録（上の3つの判定のどれかと、その根拠）')
    has('無い指摘は PR の会話欄に元の書き込みの URL を付けて、`レビュー役の確かめ: <判定>／<根拠>／<見た head>` と書く')
    has('`レビュー役の確かめ:` の書き込み）を作者の動きに数えない')
    has('指摘が無い bot の書き込みは表に載せない')
    has('If a bot finding arrived after the last cross-review refresh')
    // 写しからだけ消えても落ちる
    expect(readFileSync('.claude/skills/review-pr/SKILL.md', 'utf8')).toBe(text)
  })

  it('4c は実害が無いという返信だけでは未対応から外さない', () => {
    const evidence = section('### Phase 4c', '止める仕組みを探す3手')
    expect(evidence).toContain('実害が無い・影響が小さいという理由だけでは未対応から外さない')
  expect(evidence).toContain('返信の有無だけでは未対応から外さない')
    expect(evidence).toContain('仕様の根拠')
    expect(evidence).toContain('現物が返信どおり仕様であること')
    expect(evidence).toContain('公開リポジトリの運用条件（「bot のレビューの扱い」の条件）')
    expect(evidence).toContain('GitHub が強制しなくてもマージ条件として残る')
  })

  it('レビューの対象から外すかは Approve でなく今の head への判定で決める', () => {
    const scope = section('#### 0.5a', '#### 0.5b')
    expect(scope).toContain('`reviewDecision` は問わない')
    expect(scope).not.toContain('`APPROVED` で、数えられる')
    expect(scope).toContain('`commit.oid` が今の `headRefOid` と同じ')
    const unverified = scope.indexOf('| `Cross-review unavailable:` か「反証役: 未実施」')
    const waiting = scope.indexOf('| 「判定: must N件」（N は1以上）か `レビュアー異議あり:`')
    const counted = scope.indexOf('| 「判定: must 0件」か、結論の行の「must 0 件」')
    // 上から順に当てる表なので、must 0件の行が先に来ると反証が未実施の判定まで外れる。
    expect(unverified).toBeGreaterThan(0)
    expect(waiting).toBeGreaterThan(unverified)
    expect(counted).toBeGreaterThan(waiting)
    expect(scope).toContain('同じ head に review を重ねず')
    expect(scope).toContain('まだ回せなくても、「判定: must N件」（N は1以上）が並んでいて、その review より後に作者の動きがあれば見る')
    expect(scope).toContain('作者の動きに数えない')
  })

  it('MUST が1件以上の回も、次の回が読める判定の行を書く', () => {
    expect(body).toContain('MUST が1件以上の時は、どの回でも本文に「判定: must N件」の1行を書く')
  })

  it('.claude 側の SKILL.md は正本と同じ', () => {
    expect(claudeBody).toBe(body)
  })
})
