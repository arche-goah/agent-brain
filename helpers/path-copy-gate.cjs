#!/usr/bin/env node
/**
 * Stop check: every path in the reply to the operator can be copied in one piece.
 *
 * Why (operator order 2026-12-09, Windows instance, "hardskill bis in den Kern"): paths and links must always be
 * copyable - a whole absolute path alone on its own line or in a code block, never in a table cell (the terminal wraps
 * the cell, the copy breaks), never shortened with "..." and never relative (read against an unknown working
 * directory it leads nowhere).
 *
 * Read: the text of every reply part since the operator's last real message (a Stop feedback starts a new count),
 * without fenced code blocks (a path there is copyable as a block). Three findings:
 *   table     a Markdown table row (a line that starts with `|`) holding an absolute path or a URL
 *   shortened an absolute path with a "..." or "…" segment (`D:\Projects\...\file.txt`, `~/…/x`)
 *   relative  an inline-code token that is a file path with a slash and an extension but no root
 *             (`scripts/x.py`); a repo slug (`owner/repo`), a branch (`fix/x`) or a URL path carries no extension
 * Modes: Stop hook (stdin = hook input) · `--record` (writes to .claude-state/path-copy.jsonl, never blocks) ·
 * `--replay <transcript dir>` (counts every main-thread reply and prints the flagged ones, so a brain measures its
 * false alarms before it switches the check on) · `--selftest`.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { exit } = require('./hook-exit.cjs');
const { operatorPrompt } = require('./turn-kind.cjs');

const ABS = /(?:[A-Za-z]:[\\/]|~[\\/]|\\\\[\w.-]+\\|\/(?:Users|home|mnt|opt|var|etc|tmp|private|Volumes|[a-z])\/)[^\s|`'"<>)]*/;
const URL = /https?:\/\/\S+/;
const SHORT = /(?:[A-Za-z]:|~)?[\\/][^\s`'"|]*?(?:\.\.\.|…)[\\/]/;
const REL = /`((?![A-Za-z]:[\\/]|~|\/|\\\\|https?:)[\w.@~+-]+(?:[\\/][\w.@~+ -]+)+\.[A-Za-z0-9]{1,6})`/g;

function stopFeedback(e) {
  const c = e && e.message && e.message.content;
  const t = typeof c === 'string' ? c : Array.isArray(c) ? c.map((b) => (b && b.text) || '').join('') : '';
  return e && e.type === 'user' && /^Stop hook feedback/.test(t);
}

function textOf(e) {
  const c = e.message && e.message.content;
  if (typeof c === 'string') return [c];
  return (Array.isArray(c) ? c : []).filter((b) => b && b.type === 'text').map((b) => b.text || '');
}

function replyText(lines) {
  const parts = [];
  for (let i = lines.length - 1; i >= 0; i--) {
    let e;
    try { e = JSON.parse(lines[i]); } catch (err) { continue; }
    if (operatorPrompt(e) || stopFeedback(e)) break;
    if (e.type === 'assistant' && !e.isSidechain) parts.unshift(...textOf(e));
  }
  return parts.join('\n');
}

function judge(text) {
  const clean = String(text).replace(/```[\s\S]*?```/g, ' ');
  const found = [];
  for (const line of clean.split('\n')) {
    if (/^\s*\|/.test(line) && !/^\s*\|[\s:|-]+\|?\s*$/.test(line)) {
      const m = ABS.exec(line) || URL.exec(line);
      if (m) found.push({ kind: 'table', what: m[0].slice(0, 80) });
    }
    const s = SHORT.exec(line);
    if (s) found.push({ kind: 'shortened', what: s[0].slice(0, 80) });
    for (const r of line.matchAll(REL)) found.push({ kind: 'relative', what: r[1].slice(0, 80) });
  }
  return found;
}

function replay(dir) {
  let replies = 0;
  const hits = [];
  for (const f of fs.readdirSync(dir).filter((n) => n.endsWith('.jsonl'))) {
    let cur = [];
    const flush = () => {
      if (cur.length) {
        replies++;
        const r = judge(cur.join('\n'));
        if (r.length) hits.push(`${f.slice(0, 8)} | ${r.map((x) => `${x.kind}: ${x.what}`).join(' ; ').slice(0, 200)}`);
      }
      cur = [];
    };
    for (const line of fs.readFileSync(path.join(dir, f), 'utf8').split('\n')) {
      let e;
      try { e = JSON.parse(line); } catch (err) { continue; }
      if (operatorPrompt(e) || stopFeedback(e)) flush();
      else if (e.type === 'assistant' && !e.isSidechain) cur.push(...textOf(e));
    }
    flush();
  }
  const kinds = {};
  for (const h of hits) for (const k of ['table', 'shortened', 'relative']) if (h.includes(`${k}:`)) kinds[k] = (kinds[k] || 0) + 1;
  console.log(`path-copy replay: ${replies} replies, ${hits.length} flagged ${JSON.stringify(kinds)}`);
  for (const h of hits) console.log('  ' + h);
}

function selftest() {
  const assert = require('assert');
  const k = (t) => judge(t).map((x) => x.kind).join(',');
  assert.strictEqual(k('| File | Where |\n|---|---|\n| run | C:\\Users\\x\\run.log |'), 'table', 'a Windows path in a table cell');
  assert.strictEqual(k('| a | /opt/app/run.log |'), 'table', 'a POSIX absolute path in a table cell');
  assert.strictEqual(k('| PR | https://github.com/o/r/pull/1 |'), 'table', 'a URL in a table cell');
  assert.strictEqual(k('| File | Lines |\n|---|---|\n| run.log | 12 |'), '', 'a table without paths passes');
  assert.strictEqual(k('Log:\nC:\\Users\\x\\run.log'), '', 'a path on its own line passes');
  assert.strictEqual(k('```\n| x | C:\\a\\b.txt |\n```'), '', 'a code block is copyable');
  assert.strictEqual(k('File D:\\Projects\\...\\driver.py changed'), 'shortened', 'a "..." segment');
  assert.strictEqual(k('see ~/…/notes.md'), 'shortened', 'a "…" segment');
  assert.strictEqual(k('changed: `scripts/run-keeper.py`'), 'relative', 'a relative file path in code');
  assert.strictEqual(k('PR in `arche-goah/agent-brain`, Branch `fix/x`'), '', 'repo slug and branch pass');
  assert.strictEqual(k('changed: `D:\\Projects\\scripts\\x.py`'), '', 'an absolute path in code passes');
  assert.strictEqual(k('Version `2.1.8`, file `README.md`'), '', 'no slash, no path');
  const lines = [JSON.stringify({ type: 'user', message: { content: 'question' } }),
    JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: '| a | C:\\x\\y.txt |' }] } }),
    JSON.stringify({ type: 'user', message: { content: 'Stop hook feedback: PATH' } }),
    JSON.stringify({ type: 'assistant', message: { content: [{ type: 'text', text: 'C:\\x\\y.txt' }] } })];
  assert.strictEqual(judge(replyText(lines)).length, 0, 'a Stop feedback starts a new count');
  console.log('path-copy-gate selftest: 13 ok');
}

if (require.main === module) {
  const args = process.argv.slice(2);
  if (args.includes('--selftest')) { selftest(); exit(0); }
  if (args[0] === '--replay') { replay(args[1]); exit(0); }
  const root = process.env.CLAUDE_PROJECT_DIR || process.cwd();
  let raw = '';
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let input = {};
    try { input = JSON.parse(raw || '{}'); } catch (e) { exit(0); }
    if (!input.transcript_path || !fs.existsSync(input.transcript_path)) exit(0);
    const r = judge(replyText(fs.readFileSync(input.transcript_path, 'utf8').split('\n').filter(Boolean)));
    if (args.includes('--record')) {
      try {
        const dir = path.join(root, '.claude-state');
        fs.mkdirSync(dir, { recursive: true });
        fs.appendFileSync(path.join(dir, 'path-copy.jsonl'), JSON.stringify({ at: new Date().toISOString(), found: r }) + '\n');
      } catch (e) { /* a recorder never fails the turn */ }  // CHECK-OK: a record that cannot be written changes no verdict
      exit(0);
    }
    if (r.length) {
      const list = r.slice(0, 4).map((x) => `${x.kind}: ${x.what}`).join('; ');
      console.log(JSON.stringify({ decision: 'block', reason: `PATH-COPY-GATE: a path in the reply cannot be copied in one piece (${list}). `
        + 'Write every path whole and absolute, alone on its own line or in a code block - never in a table cell, never '
        + 'shortened with "...", never relative. Re-issue the whole reply.' }));
    }
    exit(0);
  });
}
module.exports = { judge };
