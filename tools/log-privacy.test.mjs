import { readdirSync, readFileSync, statSync } from 'node:fs';
import { extname, join } from 'node:path';
import { describe, expect, it } from 'vitest';

// この検査は文字の形だけを見る。次は見ていない。
// - 分割代入、関数の引数、別の名前の変数を経た値（`trace` を引数で受ける所を含む）
// - 型に `{}`・`()`・`,` を含む宣言
// - `new Response(body)` のように変数で渡す本文（写真そのものを返す所と形が同じ）
// - `json({ ...x })` の展開で入る `error`
// - iOS の Swift の記録
function sourceFiles(dir, exts = ['.ts', '.dart']) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return sourceFiles(path, exts);
    return exts.includes(extname(path)) && !path.endsWith('.test.ts') ? [path] : [];
  });
}

// 閉じ括弧の位置を返す。文字列の中と、補間の中にある括弧・引用符は数えない
function closeAt(source, open) {
  const pairs = { '(': ')', '[': ']', '{': '}' };
  const stack = [pairs[source[open]]];
  for (let i = open + 1; i < source.length; i++) {
    const ch = source[i];
    const top = stack.at(-1);
    if (top === "'" || top === '"' || top === '`') {
      if (ch === '\\') i++;
      else if (ch === top) stack.pop();
      else if (ch === '$' && source[i + 1] === '{') {
        stack.push('}');
        i++;
      }
      continue;
    }
    if (ch === '/' && source[i + 1] === '/') {
      while (i < source.length && source[i] !== '\n') i++;
      continue;
    }
    if (ch === '/' && source[i + 1] === '*') {
      const end = source.indexOf('*/', i + 2);
      i = end < 0 ? source.length : end + 1;
      continue;
    }
    if (ch === "'" || ch === '"' || ch === '`') stack.push(ch);
    else if (pairs[ch]) stack.push(pairs[ch]);
    else if (ch === top) {
      stack.pop();
      if (stack.length === 0) return i;
    }
  }
  return source.length;
}

const WORKER_LOG = /\bconsole\b(?:\.\w+\b)?/g;
const DART_LOG =
  /\b(?:debugPrint|debugPrintSynchronously|debugPrintStack|print|stdout\.\w+|stderr\.\w+|stdout|stderr|developer\.log|FlutterError\.(?:reportError|presentError|dumpErrorToConsole))\b|(?<![\w.])log(?=\s*\()/g;

// 行の頭が `/* */` で閉じた注釈なら、その後ろの呼び出しは動くので検査から外さない
function isCommented(head) {
  const code = head.replace(/^(?:\s*\/\*.*?\*\/)+/, '');
  return /^\s*(?:\/\/|\*(?!\/)|\/\*|import\b)/.test(code);
}

// 呼び出しの形でない所（`catch(console.error)` のように関数ごと渡す形）も、中身を確かめられないので返す
function logCalls(source, marker) {
  return [...source.matchAll(marker)]
    .filter((m) => !isCommented(source.slice(source.lastIndexOf('\n', m.index) + 1, m.index)))
    .map((m) => {
      const after = m.index + m[0].length;
      const open = after + /^\s*/.exec(source.slice(after))[0].length;
      if (source[open] !== '(') return { call: m[0], args: null };
      const end = closeAt(source, open);
      return {
        call: source.slice(m.index, end + 1),
        args: source.slice(open + 1, end),
        before: source.slice(0, m.index),
      };
    });
}

// 写真人の key・表示名・ゴミ箱 key・認証情報は公開ログへ出さない。エラー名と件数だけで追える形に保つ。
const PRIVATE_TOKEN = /\b(key|trashKey|title|url|path|secret|token)\b/;

// 例外の文字列には写真のパスや署名つき URL がそのまま入る。出してよい式を並べて、それ以外は全部落とす
const SAFE_DART_VALUE =
  /^([\w.]+\.runtimeType|errorLabel\([\w.]+\)|batch\.length|thumbBackfillFailures|method|jsonEncode\((payload|line)\))$/;

// `code` は例外の型で中身が変わる。ApiError の code は key を含みうるので、自前の channel が決めた物だけを通す
function isPlatformCode(value, before) {
  const caught = [...before.matchAll(/\b(?:on\s+([\w.]+)\s+)?catch\s*\(\s*(\w+)[^)]*\)\s*\{/g)].at(-1);
  if (caught?.[1] !== 'PlatformException' || value !== `${caught[2]}.code`) return false;
  // 閉じた catch の外では、同じ名前の変数が別の例外を指しうる
  return closeAt(before, caught.index + caught[0].length - 1) === before.length;
}

// 記録へ渡す前に変数へ入れた値も見る。名前だけで通すと、例外の文字列を入れた変数が素通りする
function looseAssigns(source, name, safe) {
  return [...source.matchAll(new RegExp(`(?<![\\w.])${name}(?:\\s*:\\s*[\\w<>|. ]+)?\\s*(?:\\?\\?|\\|\\||\\+)?=(?![=>])\\s*([^;]*);`, 'g'))]
    .filter((m) => !safe.test(m[1].replace(/\s+/g, ' ')))
    .map((m) => m[0]);
}

function unsafeDartValues({ call, args, before }) {
  if (args === null) return [call];
  const bad = [];
  let rest = '';
  for (let i = 0; i < args.length; i++) {
    const quote = args[i];
    if (quote !== "'" && quote !== '"') {
      rest += quote;
      continue;
    }
    for (i++; i < args.length && args[i] !== quote; i++) {
      if (args[i] === '\\') {
        i++;
      } else if (args[i] === '$') {
        let value;
        if (args[i + 1] === '{') {
          const end = closeAt(args, i + 1);
          value = args.slice(i + 2, end);
          i = end;
        } else {
          value = /^\w*/.exec(args.slice(i + 1))[0];
          i += value.length;
        }
        if (!SAFE_DART_VALUE.test(value) && !isPlatformCode(value, before)) bad.push(value);
      }
    }
  }
  // 文字列の外に何か残るのは、連結や変数の直渡し。中身が分からないので落とす
  if (/[^\s,]/.test(rest)) bad.push(rest.trim());
  return bad;
}

// Worker は例外を丸ごと渡すと message まで記録される。変数名では見分けられないので、出してよい式だけを通す
const SAFE_WORKER_VALUE = [
  /^"[^"]*"$/,
  /^errorLabel\(\w+\)$/,
  /^(lib|lib\.id|fromLib|libId|keys\.length|res\.status|attempt|tries|removed|c\.get\("trace"\))$/,
  /^`r2g\.trace \$\{JSON\.stringify\(\{ v: 1, src: "worker", ev, at: Date\.now\(\), \.\.\.fields, \}\)\}`$/,
];

function splitArgs(args) {
  const values = [];
  let start = 0;
  for (let i = 0; i <= args.length; i++) {
    if (i === args.length || args[i] === ',') {
      values.push(args.slice(start, i).replace(/\s+/g, ' ').trim());
      start = i + 1;
    } else if (/[([{]/.test(args[i])) {
      i = closeAt(args, i);
    } else if (/['"`]/.test(args[i])) {
      // 引用符の終わりは、括弧の中に置いた時と同じ数え方で探す
      const quote = args[i];
      for (i++; i < args.length && args[i] !== quote; i++) {
        if (args[i] === '\\') i++;
        else if (args[i] === '$' && args[i + 1] === '{') i = closeAt(args, i + 1);
      }
    }
  }
  return values.filter((v) => v !== '');
}

function unsafeWorkerValues({ call, args }) {
  if (args === null) return [call];
  return splitArgs(args).filter((v) => !SAFE_WORKER_VALUE.some((re) => re.test(v)));
}

// 項目をまとめて渡す記録は、項目ごとに出してよい値だけを通す。まとまりごと変数で渡す形も落とす
function unsafeFields({ call, args }, safeName, safeField) {
  if (args === null) return [call];
  const [name, fields, ...more] = splitArgs(args);
  const bad = [...more];
  if (!safeName.test(name ?? '')) bad.push(name ?? call);
  if (fields === undefined) return bad;
  if (!/^\{.*\}$/.test(fields)) return [...bad, fields];
  return [...bad, ...splitArgs(fields.slice(1, -1)).filter((v) => !safeField.test(v))];
}

const PERF_MARK = /\bPerfLog\.mark\b/g;
const SAFE_MARK_FIELD =
  /^'\w+': \??(?:[\w.]+\.length(?: - before)?|\w+\.elapsedMilliseconds|DateTime\.now\(\)\.millisecondsSinceEpoch - started|options\.method|safeTracePath\(options\.uri\.path\)|trace|status|kind|code|awayMs|locked|remaining|pages|before)$/;
const unsafeMark = (call) => unsafeFields(call, /^(?:'[\w.]+'|ev)$/, SAFE_MARK_FIELD);

// `_mark` は受け取った値をそのまま記録へ流すので、渡す側の値も見る
const looseMarkArgs = (source) =>
  logCalls(source, /(?<!void )(?<![\w.])_mark\b/g).flatMap(({ args }) =>
    splitArgs(args ?? '').filter(
      (v) =>
        (/^kind:/.test(v) && !/^kind: dioErrorKind\(\w+\)$/.test(v)) ||
        (/^code:/.test(v) &&
          !/^code: body is Map && body\['error'\] is String \? safeTraceErrorCode\(body\['error'\] as String\) : null$/.test(v)),
    ),
  );

const TRACE_LOG = /(?<!function )\btraceLog\b/g;
const SAFE_TRACE_FIELD =
  /^(?:trace|status|error|ok: (?:true|false)|method: c\.req\.method|path: tracePath\(new URL\(c\.req\.url\)\.pathname\)|ms: Date\.now\(\) - started|\.\.\.\(error \? \{ error \} : \{\}\)|error: e instanceof HttpError \? traceErrorCode\(e\.code\) : "internal")$/;
const unsafeTrace = (call) => unsafeFields(call, /^"[\w.]+"$/, SAFE_TRACE_FIELD);
const SAFE_TRACE_ERROR =
  /^(?:undefined|traceErrorCode\([\w.]+\)|e instanceof HttpError \? traceErrorCode\(e\.code\) : "internal")$/;
// 別名で読み込むと、記録の呼び出しを名前で探せない
const renamedLogs = (source) =>
  [...source.matchAll(/\b(?:traceLog|HttpError|StoreError)\s+as\s+\w+/g)].map((m) => m[0]);
const withoutImports = (source) => source.replace(/^import\b[^;]*;/gm, '');

// dart:developer は別名を付けると `log` の名前で探せなくなるので、読み込む所で落とす
const developerImports = (source) =>
  [...source.matchAll(/^\s*import\s+['"]dart:developer['"].*$/gm)].map((m) => m[0].trim());

const inDart = (source) => [
  ...developerImports(source),
  ...logCalls(source, DART_LOG).flatMap(unsafeDartValues),
  ...logCalls(source, PERF_MARK).flatMap(unsafeMark),
  ...(source.includes('PerfLog.mark(')
    ? [
        // 同じ名前でも、記録へ省略形（`?kind`）で渡さない変数は関係しない
        ...(/'code': \?code\b/.test(source) ? looseAssigns(source, 'code', /^safeTraceErrorCode\(.*\)$/) : []),
        ...(/'kind': \?kind\b/.test(source) ? looseAssigns(source, 'kind', /^dioErrorKind\(\w+\)$/) : []),
        ...looseMarkArgs(source),
      ]
    : []),
];
const inWorker = (source) => [
  ...logCalls(source, WORKER_LOG).flatMap(unsafeWorkerValues),
  ...logCalls(withoutImports(source), TRACE_LOG).flatMap(unsafeTrace),
  ...(/\btraceLog\(/.test(source)
    ? [
        ...looseAssigns(source, 'error', SAFE_TRACE_ERROR),
        // 省略形で渡す `trace` と `status` も、名前だけで通さない
        ...looseAssigns(source, 'trace', /^traceIdFrom\(c\.req\.raw\)$/),
        ...looseAssigns(source, 'status', /^(?:c\.res\.status|e instanceof HttpError \? e\.status : 500)$/),
      ]
    : []),
  ...renamedLogs(source),
  ...looseErrorBodies(source),
  ...looseResponses(source),
];

// `json` を通さずに組み立てる本文は error の検査を受けない。`JSON.stringify(body)` は json 自身の形
const looseResponses = (source) =>
  logCalls(source, /\bnew Response\b/g).flatMap(({ call, args }) => {
    const body = splitArgs(args ?? '')[0] ?? '';
    const own = body === 'JSON.stringify(body)' && source.includes('export const json = ');
    return !own && /JSON\.stringify\(|\$\{/.test(body) ? [call] : [];
  });

// 応答の error は index.ts がそのまま traceErrorCode へ渡す。固定の文字か HttpError の code だけにする
const looseErrorBodies = (source) =>
  logCalls(source, /(?<!function )\bjson\b(?=\s*\()/g).flatMap(({ args }) => {
    const body = splitArgs(args ?? '')[0] ?? '';
    // 変数で渡す本文は中身が分からないので落とす。引数の無い `.json()` は読む側
    if (!/^\{.*\}$/.test(body)) return body === '' ? [] : [body];
    return splitArgs(body.slice(1, -1)).filter(
      (v) => /^error\b/.test(v) && !/^error: (?:"[a-z0-9_]+(?::[^"]*)?"|e\.code)$/.test(v),
    );
  });

// Android の記録は第3引数の例外が message と stack を全部出す。文と例外の種類だけを通す
const KOTLIN_LOG = /\bLog\.(?:v|d|i|w|e|wtf)\b|\bprintln\b|\bprintStackTrace\b/g;
const SAFE_KOTLIN_VALUE = /^(?:\w+|"(?:[^"$\\]|\$\{\w+\.javaClass\.simpleName\})*")$/;
const inKotlin = (source) =>
  logCalls(source, KOTLIN_LOG).flatMap(({ call, args }) => {
    if (args === null || !call.startsWith('Log.')) return [call];
    const [tag, text, ...more] = splitArgs(args);
    const bad = [...more];
    if (!SAFE_KOTLIN_VALUE.test(tag ?? '')) bad.push(tag ?? call);
    if (!text?.startsWith('"') || !SAFE_KOTLIN_VALUE.test(text)) bad.push(text ?? call);
    return bad;
  });

// traceErrorCode は英小文字と数字だけの値をそのまま残す。素の key が code になると素通りするので、
// code の先頭を必ず固定の文字にする
const FIXED_CODE = /^(?:"[a-z0-9_]+(?::[^"]*)?"|`[a-z0-9_]+: .*`|`upstream_\$\{res\.status\}`)$/;
function looseErrorCodes(source) {
  return [
    ...logCalls(source, /\bnew HttpError\b/g).map(({ call, args }) => [call, splitArgs(args ?? '')[1]]),
    ...logCalls(source, /\bnew StoreError\b/g).map(({ call, args }) => [call, splitArgs(args ?? '')[0]]),
  ]
    .filter(([, code]) => !FIXED_CODE.test(code ?? ''))
    .map(([call]) => call);
}

// 型名だけでは HTTP の番号と失敗の種別が残らず、原因を見分けられない記録
const LABELED_FAILURES = [
  ['ui/viewer_screen.dart', 'meta failed'],
  ['ui/viewer_screen.dart', 'trash failed'],
  ['ui/album_picker.dart', 'albums load failed'],
  ['ui/album_picker.dart', 'album add failed'],
  ['transfer/upload_confirm.dart', 'album create failed'],
  ['transfer/transfer_queue.dart', 'multipart not aborted'],
  ['webdl/web_transfer.dart', 'duplicate check skipped'],
  ['webdl/web_transfer.dart', 'web multipart not aborted'],
  ['webdl/web_transfer.dart', 'web thumb skipped'],
];

function offenders(dir, scan) {
  return sourceFiles(dir).flatMap((file) =>
    scan(readFileSync(file, 'utf8')).map((value) => `${file}: ${value}`),
  );
}

const privateTokens = (marker) => (source) =>
  logCalls(source, marker)
    .filter(({ call }) => PRIVATE_TOKEN.test(call))
    .map(({ call }) => call.split('\n')[0].trim());

describe('記録の privacy', () => {
  it.each([
    "debugPrint('a: $e')",
    "debugPrint('a: $err')",
    "debugPrint('a: ${e.message}')",
    "debugPrint('a: ${out.error}')",
    "debugPrint('a: ${m['x']}')",
    'debugPrint(e.toString())',
    "debugPrint('a' + e.toString())",
    "debugPrint('a' 'b: $d')",
    "debugPrint('a', wrapWidth: e.hashCode)",
    'future.catchError(debugPrint)',
    "print('a: $e')",
    'print(e)',
    "stderr.writeln('a: $e')",
    "developer.log('a', error: e)",
    "log('a', error: e)",
    "import 'dart:developer' as dev;",
    'FlutterError.reportError(FlutterErrorDetails(exception: e))',
    "PerfLog.mark('a', {'m': e.toString()})",
    "PerfLog.mark('a', {'m': '$e'})",
    "PerfLog.mark('a', fields)",
    "PerfLog.mark('a $e')",
    "debugPrint('a: ${e.code}')",
    "try {} on ApiError catch (e) { debugPrint('a: ${e.code}'); }",
    "try {} on PlatformException catch (e) {} void f(ApiError e) { debugPrint('a: ${e.code}'); }",
    "/* 注釈 */ debugPrint('a: $e')",
    "debugPrint('a' /* ) */, e)",
    "stderr..writeln(e)",
    "final code = e.toString(); PerfLog.mark('a', {'code': ?code});",
    "PerfLog.mark('a', {}); _mark('a', o, kind: e.toString());",
    "PerfLog.mark('a', {'path': options.uri.path})",
  ])('アプリ: %s は落ちる', (bad) => {
    expect(inDart(bad)).not.toEqual([]);
  });

  it.each([
    'console.error("a", lib, e)',
    'console.error("a", d)',
    'console.error("a", cause)',
    'console.error("a", e.message)',
    'console.error("a", String(d))',
    'console.error("a" + d)',
    'console.error(`a ${d}`)',
    'console.error("a", d instanceof Error ? d.message : "error")',
    'console.error("a", d instanceof Error ? e.name : "error")',
    'console.log("a", d)',
    'console.warn("a", d)',
    'console.info("a", d)',
    'console["error"](d)',
    'p.catch(console.error)',
    'console.error("a", e instanceof Error ? e.name : "error")',
    'console.error("a", e.name)',
    'traceLog("http", { detail: String(e) })',
    'traceLog("http", { trace, error: e.message })',
    'traceLog("http", { ...e })',
    'traceLog("http", fields)',
    'const error = String(e); traceLog("http", { trace, error });',
    'let error: string = String(e); traceLog("http", { trace, error });',
    'error ??= e.message; traceLog("http", { trace, error });',
    'const trace = url.pathname; traceLog("http", { trace });',
    'status = String(e); traceLog("http", { status });',
    'const body = { error: key }; return json(body, 404);',
    'return new Response(JSON.stringify({ error: key }), { status: 404 });',
    'return new Response(`bad ${key}`, { status: 404 });',
    'import { traceLog as t } from "./lib/trace";',
    '/* 注釈 */ console.error(e)',
    'console.error("a" /* ) */, e)',
    'return json({ error: key }, 404);',
    'return json({ error: `bad ${key}` }, 404);',
  ])('Worker: %s は落ちる', (bad) => {
    expect(inWorker(bad)).not.toEqual([]);
  });

  it('型名・番号・種別は通る', () => {
    expect(inDart("debugPrint('error a: ${out.error.runtimeType}');")).toEqual([]);
    expect(
      inDart("try {} on PlatformException catch (e) { debugPrint('a: ${e.code}'); }"),
    ).toEqual([]);
    expect(inDart("PerfLog.mark('a', {'n': items.length, 'status': ?status});")).toEqual([]);
    expect(inDart("debugPrint('a: ${errorLabel(err)}');")).toEqual([]);
    expect(inWorker('console.error("a", lib, errorLabel(e));')).toEqual([]);
    expect(inWorker('console.error(\n  "a",\n  errorLabel(d),\n);')).toEqual([]);
    expect(inWorker('traceLog("http", { trace, ok: true, ms: Date.now() - started });')).toEqual([]);
  });

  it.each([
    'Log.w("a", "b", e)',
    'Log.w("a", "b: $e")',
    'Log.w("a", "b: ${e.message}")',
    'Log.e("a", e.toString())',
    'println(e)',
    'e.printStackTrace()',
  ])('Android: %s は落ちる', (bad) => {
    expect(inKotlin(bad)).not.toEqual([]);
  });

  it('Android の記録に、例外の種類のほかを出さない', () => {
    expect(inKotlin('Log.w("a", "b: ${e.javaClass.simpleName}")')).toEqual([]);
    const files = sourceFiles('flutter/android/app/src/main/kotlin', ['.kt']);
    expect(files.length).toBeGreaterThan(0);
    expect(files.flatMap((file) => inKotlin(readFileSync(file, 'utf8')))).toEqual([]);
  });

  it.each([
    'new HttpError(404, key)',
    'new HttpError(404, `${key}`)',
    'new HttpError(404, `missing_${key}`)',
    'new StoreError(key)',
  ])('失敗の code: %s は落ちる', (bad) => {
    expect(looseErrorCodes(bad)).not.toEqual([]);
  });

  it('Worker の失敗の code は固定の文字で始まる', () => {
    expect(offenders('worker/src', looseErrorCodes)).toEqual([]);
  });

  it('Worker の応答に例外の message を返さない', () => {
    expect(readFileSync('worker/src/index.ts', 'utf8')).toContain(
      '{ error: "internal", detail: errorLabel(e) }',
    );
  });

  it('索引とアルバムの保存の失敗は、原因を見分けられる型で投げる', () => {
    const plain = (source) => source.match(/new Error\(/g) ?? [];
    expect(offenders('worker/src', plain)).toEqual([]);
  });

  it.each(LABELED_FAILURES)('%s の「%s」は HTTP の番号と種別も残す', (file, name) => {
    const source = readFileSync(join('flutter/lib/src', file), 'utf8');
    const values = [...source.matchAll(new RegExp(`'${name}: \\$\\{([^}]*)\\}`, 'g'))];
    expect(values.map((m) => m[1])).toEqual([expect.stringMatching(/^errorLabel\(\w+\)$/)]);
  });

  it('複数行の呼び出しも検査できる', () => {
    const calls = logCalls("console.error(\n  'x',\n  key,\n);\nafter();", WORKER_LOG);
    expect(calls).toHaveLength(1);
    expect(calls[0].call).toContain('key');
    expect(calls[0].call).not.toContain('after');
  });

  it('Worker の記録に、例外や中身の分からない値を渡さない', () => {
    expect(offenders('worker/src', inWorker)).toEqual([]);
  });

  it('Worker の記録に写真の key・名前・認証情報を直接渡さない', () => {
    expect(offenders('worker/src', privateTokens(WORKER_LOG))).toEqual([]);
  });

  it('アプリの記録に、例外の文字列や中身の分からない値を出さない', () => {
    expect(offenders('flutter/lib', inDart)).toEqual([]);
  });

  it('アプリの記録に写真の key・名前・URL・認証情報を直接埋め込まない', () => {
    expect(offenders('flutter/lib', privateTokens(DART_LOG))).toEqual([]);
  });
});
