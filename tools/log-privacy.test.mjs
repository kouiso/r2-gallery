import { readdirSync, readFileSync, statSync } from 'node:fs';
import { extname, join } from 'node:path';
import { describe, expect, it } from 'vitest';

function sourceFiles(dir) {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return sourceFiles(path);
    return ['.ts', '.dart'].includes(extname(path)) && !path.endsWith('.test.ts') ? [path] : [];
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
  /\b(?:debugPrint|debugPrintSynchronously|debugPrintStack|print|stdout\.\w+|stderr\.\w+|developer\.log)\b/g;

// 呼び出しの形でない所（`catch(console.error)` のように関数ごと渡す形）も、中身を確かめられないので返す
function logCalls(source, marker) {
  return [...source.matchAll(marker)]
    .filter((m) => !/^\s*(?:\/\/|\*|\/\*|import\b)/.test(source.slice(source.lastIndexOf('\n', m.index) + 1)))
    .map((m) => {
      const after = m.index + m[0].length;
      const open = after + /^\s*/.exec(source.slice(after))[0].length;
      if (source[open] !== '(') return { call: m[0], args: null };
      const end = closeAt(source, open);
      return { call: source.slice(m.index, end + 1), args: source.slice(open + 1, end) };
    });
}

// 写真人の key・表示名・ゴミ箱 key・認証情報は公開ログへ出さない。エラー名と件数だけで追える形に保つ。
const PRIVATE_TOKEN = /\b(key|trashKey|title|url|path|secret|token)\b/;

// 例外の文字列には写真のパスや署名つき URL がそのまま入る。出してよい式を並べて、それ以外は全部落とす
const SAFE_DART_VALUE =
  /^([\w.]+\.runtimeType|errorLabel\([\w.]+\)|e\.code|batch\.length|thumbBackfillFailures|method|jsonEncode\((payload|line)\))$/;

function unsafeDartValues({ call, args }) {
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
        if (!SAFE_DART_VALUE.test(value)) bad.push(value);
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
  /^(\w+) instanceof Error \? \1\.name : "error"$/,
  /^errorLabel\(\w+\)$/,
  /^(lib|lib\.id|fromLib|id|keys\.length|res\.status|attempt|tries|removed|c\.get\("trace"\))$/,
  /^`r2g\.trace \$\{JSON\.stringify\(\{ v: 1, src: "worker", ev, at: Date\.now\(\), \.\.\.fields, \}\)\}`$/,
];

function unsafeWorkerValues({ call, args }) {
  if (args === null) return [call];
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
  return values.filter((v) => v !== '' && !SAFE_WORKER_VALUE.some((re) => re.test(v)));
}

const inDart = (source) => logCalls(source, DART_LOG).flatMap(unsafeDartValues);
const inWorker = (source) => logCalls(source, WORKER_LOG).flatMap(unsafeWorkerValues);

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
  ])('Worker: %s は落ちる', (bad) => {
    expect(inWorker(bad)).not.toEqual([]);
  });

  it('型名・番号・種別は通る', () => {
    expect(inDart("debugPrint('error a: ${out.error.runtimeType} ${e.code}');")).toEqual([]);
    expect(inDart("debugPrint('a: ${errorLabel(err)}');")).toEqual([]);
    expect(inWorker('console.error("a", lib, errorLabel(e));')).toEqual([]);
    expect(
      inWorker('console.error(\n  "a",\n  d instanceof Error ? d.name : "error",\n);'),
    ).toEqual([]);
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
