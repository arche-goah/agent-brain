#!/usr/bin/env node
/**
 * check-scope.cjs - a domain check runs in a session only where the session did something in its domain.
 *
 * WHY (operator 2026-12-05, translated: "the TD stop check should not land in this session at all, should it? look at
 * how this can be solved differently and safely, so that not every random gate fires in every session, but only where
 * it is needed"). Measured that day on a macOS instance: turn-end checks read text and run in every session; a domain
 * check (a TouchDesigner, bench or purchase check) fired in sessions that never touched the domain.
 *
 * A check may declare `"scope": {"tools": "<regex of tool names>", "paths": ["<dir>", ...]}`. It runs when the session
 * or one of its sub-agents (their transcripts under `<session>/subagents/*.jsonl`)
 * - called a tool whose name matches `tools`, or
 * - wrote into one of `paths` (Write/Edit/MultiEdit/NotebookEdit file_path, or a shell write target read by
 *   shell-segments writeTargets).
 * SAFETY: evidence decides, never a label - a session that used the domain gets the check whatever it is called.
 * In doubt the check runs: no scope, an unreadable scope (bad regex, `tools` not a non-empty string, `paths` not a
 * list), no transcript or a read error all mean "runs". Words in the text are no evidence on purpose: talking about a
 * domain does not pull its checks in.
 * KNOWN SIT-OUT PATHS (a scoped check sits out although the domain was touched): a shell write (`cp`, `>`, PowerShell
 * `Set-Content`) counts only once shell-segments exports `writeTargets` (the shell-write-targets PR), and PowerShell
 * writes only as far as that parser reads them; a write through any other tool (an MCP server writing a file) is not
 * read. Scope `tools` for such a domain.
 * COST: a scoped check reads the WHOLE transcript (and its sub-agent transcripts) once per turn end - the dispatcher
 * is a new process each turn, so the cache holds for one run only (measured on a Windows instance: 177 MB in 279 ms).
 * An unscoped check reads nothing.
 * Paths compare through pathInside(), the one folder test the dispatcher uses as well: on win32 case-folded, `\` and
 * the Git Bash `/d/...` form read as `d:/...`.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');

const EDIT = new Set(['Write', 'Edit', 'MultiEdit', 'NotebookEdit']);
const SHELL = new Set(['Bash', 'PowerShell']);

/** true when file `a` is `b` or lies under it. `platform` only for fixtures. */
function pathInside(a, b, platform = process.platform) {
  const win = platform === 'win32';
  const P = win ? path.win32 : path.posix;
  const norm = (p) => {
    let s = String(p).replace(/^~(?=[\\/]|$)/, os.homedir());
    if (win) s = s.replace(/^\/([a-zA-Z])(?=\/|$)/, '$1:');                   // Git Bash /d/... = d:/...
    s = P.resolve(s).replace(/\\/g, '/').replace(/\/+$/, '');
    return win ? s.toLowerCase() : s;
  };
  const f = norm(a);
  const d = norm(b);
  return f === d || f.startsWith(d + '/');
}

/** The session's tool calls, its sub-agents' included: [{name, input, cwd}] - parsed once per transcript. */
const cache = new Map();
function calls(transcriptPath) {
  if (cache.has(transcriptPath)) return cache.get(transcriptPath);
  const files = [transcriptPath];
  const subDir = path.join(transcriptPath.replace(/\.jsonl$/, ''), 'subagents');
  try { for (const f of fs.readdirSync(subDir)) if (f.endsWith('.jsonl')) files.push(path.join(subDir, f)); } catch (e) { /* none */ }   // CHECK-OK: a transcript without a subagents folder has no sub-agent files; the main transcript is read alone
  const out = [];
  for (const file of files) {
    for (const line of fs.readFileSync(file, 'utf8').split('\n')) {
      if (!line.includes('"tool_use"')) continue;
      let r; try { r = JSON.parse(line); } catch (e) { continue; }
      for (const b of (r.message && r.message.content) || []) {
        if (b && b.type === 'tool_use') out.push({ name: String(b.name || ''), input: b.input || {}, cwd: r.cwd || '' });
      }
    }
  }
  cache.set(transcriptPath, out);
  return out;
}

/** true = the check runs here. */
function inScope(scope, transcriptPath, root) {
  try {
    if (scope === undefined || scope === null) return true;
    if (typeof scope !== 'object' || Array.isArray(scope)) return true;          // unreadable: runs
    if (scope.tools !== undefined && (typeof scope.tools !== 'string' || !scope.tools.trim())) return true;
    const tools = scope.tools === undefined ? null : new RegExp(`^(?:${scope.tools})$`);
    if (scope.paths !== undefined && !Array.isArray(scope.paths)) return true;
    const dirs = (scope.paths || []).map((p) => (path.isAbsolute(String(p).replace(/^~/, '/')) ? String(p) : path.join(root || '.', String(p))));
    if (!tools && !dirs.length) return true;                                     // a scope that names nothing: runs
    if (!transcriptPath || !fs.existsSync(transcriptPath)) return true;
    const { writeTargets } = require('./shell-segments.cjs');
    for (const c of calls(transcriptPath)) {
      if (tools && tools.test(c.name)) return true;
      if (!dirs.length) continue;
      let targets = [];
      if (EDIT.has(c.name)) targets = [c.input.file_path || c.input.notebook_path].filter(Boolean);
      else if (SHELL.has(c.name) && typeof writeTargets === 'function') targets = writeTargets(String(c.input.command || ''), c.cwd || root);
      const base = c.cwd || root || '.';
      if (targets.some((t) => dirs.some((d) => pathInside(path.isAbsolute(t) || /^\/[a-zA-Z]\//.test(t) ? t : path.join(base, t), d)))) return true;
    }
    return false;
  } catch (e) { return true; }   // CHECK-OK: a scope reader that cannot judge says "runs" - an error never makes a check sit out (the safe direction)
}

module.exports = { inScope, pathInside };
