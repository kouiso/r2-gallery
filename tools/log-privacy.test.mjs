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

describe('記録の privacy', () => {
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

  it('アプリの debugPrint に写真の key・名前・URL・認証情報を直接埋め込まない', () => {
    const offenders = [];
    for (const file of sourceFiles('flutter/lib/src')) {
      const source = readFileSync(file, 'utf8');
      for (const call of callTexts(source, 'debugPrint')) {
        if (PRIVATE_TOKEN.test(call)) offenders.push(`${file}: ${call.split('\n')[0].trim()}`);
      }
    }
    expect(offenders).toEqual([]);
  });
});
