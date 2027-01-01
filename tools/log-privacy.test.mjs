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

function callTexts(source, marker) {
  const out = [];
  let at = 0;
  while ((at = source.indexOf(`${marker}(`, at)) !== -1) {
    const start = at + marker.length;
    let depth = 0;
    let quote = null;
    let escaped = false;
    let end = source.length;
    for (let i = start; i < source.length; i++) {
      const ch = source[i];
      if (quote) {
        if (escaped) {
          escaped = false;
        } else if (ch === '\\') {
          escaped = true;
        } else if (ch === quote) {
          quote = null;
        }
        continue;
      }
      if (ch === "'" || ch === '"' || ch === '`') {
        quote = ch;
      } else if (ch === '(') {
        depth++;
      } else if (ch === ')') {
        depth--;
        if (depth === 0) {
          end = i + 1;
          break;
        }
      }
    }
    out.push(source.slice(at, end));
    at = end;
  }
  return out;
}

// 写真人の key・表示名・ゴミ箱 key・認証情報は公開ログへ出さない。エラー名と件数だけで追える形に保つ。
const PRIVATE_TOKEN = /\b(key|trashKey|title|url|path|secret|token)\b/;

// 例外の文字列には写真のパスや署名つき URL がそのまま入る。補間してよい式を並べて、それ以外は全部落とす
const SAFE_DART_VALUE =
  /^([\w.]+\.runtimeType|e\.code|batch\.length|thumbBackfillFailures|method|jsonEncode\((payload|line)\))$/;

function unsafeDartValues(call) {
  const args = call.slice('debugPrint('.length).trim();
  // 文字列以外を直接渡すと中身が分からないので落とす
  if (!/^['"]/.test(args)) return [args];
  return [...args.matchAll(/\$\{([^{}]*)\}|\$([A-Za-z_]\w*)/g)]
    .map((m) => m[1] ?? m[2])
    .filter((value) => !SAFE_DART_VALUE.test(value));
}

// Worker は例外を丸ごと渡すと message まで記録されるので、型名だけを許す
const RAW_ERROR = /\b(e|err|error)\b(?!\s+instanceof\b|\.name\b)/;

function passesRawError(call) {
  const args = call.slice('console.error'.length).replace(/"[^"]*"|'[^']*'/g, '""');
  return RAW_ERROR.test(args);
}

describe('記録の privacy', () => {
  it('例外の文字列を出す形は落ち、型名と種別は通る', () => {
    for (const bad of [
      "debugPrint('a: $e')",
      "debugPrint('a: $err')",
      "debugPrint('a: ${e.message}')",
      "debugPrint('a: ${out.error}')",
      'debugPrint(e.toString())',
    ]) {
      expect(unsafeDartValues(bad), bad).not.toEqual([]);
    }
    expect(unsafeDartValues("debugPrint('error a: ${out.error.runtimeType} ${e.code}')")).toEqual([]);
    expect(passesRawError('console.error("a", lib, e)')).toBe(true);
    expect(passesRawError('console.error("a", e.message)')).toBe(true);
    expect(passesRawError('console.error("a", e instanceof Error ? e.name : "error")')).toBe(false);
  });

  it('複数行の呼び出しも検査できる', () => {
    const calls = callTexts("console.error(\n  'x',\n  key,\n);\nafter();", 'console.error');
    expect(calls).toHaveLength(1);
    expect(calls[0]).toContain('key');
  });

  it('Worker の console.error に写真の key・名前・認証情報を直接渡さない', () => {
    const offenders = [];
    for (const file of sourceFiles('worker/src')) {
      const source = readFileSync(file, 'utf8');
      for (const call of callTexts(source, 'console.error')) {
        if (PRIVATE_TOKEN.test(call)) offenders.push(`${file}: ${call.split('\n')[0].trim()}`);
      }
    }
    expect(offenders).toEqual([]);
  });

  it('Worker の console.error に例外を丸ごと渡さない', () => {
    const offenders = [];
    for (const file of sourceFiles('worker/src')) {
      for (const call of callTexts(readFileSync(file, 'utf8'), 'console.error')) {
        if (passesRawError(call)) offenders.push(`${file}: ${call.split('\n')[0].trim()}`);
      }
    }
    expect(offenders).toEqual([]);
  });

  it('アプリの debugPrint に例外の文字列を出さない', () => {
    const offenders = [];
    for (const file of sourceFiles('flutter/lib')) {
      for (const call of callTexts(readFileSync(file, 'utf8'), 'debugPrint')) {
        for (const value of unsafeDartValues(call)) offenders.push(`${file}: ${value}`);
      }
    }
    expect(offenders).toEqual([]);
  });

  it('アプリの debugPrint に写真の key・名前・URL・認証情報を直接埋め込まない', () => {
    const offenders = [];
    for (const file of sourceFiles('flutter/lib')) {
      const source = readFileSync(file, 'utf8');
      for (const call of callTexts(source, 'debugPrint')) {
        if (PRIVATE_TOKEN.test(call)) offenders.push(`${file}: ${call.split('\n')[0].trim()}`);
      }
    }
    expect(offenders).toEqual([]);
  });
});
