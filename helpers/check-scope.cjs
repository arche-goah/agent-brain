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
 * - called a tool whose name matches `tools`, or
 * - wrote into one of `paths` (Write/Edit/MultiEdit/NotebookEdit file_path, or a shell write target read by
 *   shell-segments writeTargets).
 * SAFETY: evidence decides, never a label - a session that used the domain gets the check whatever it is called.
 * In doubt the check runs: no scope, an unreadable scope (bad regex, wrong type), no transcript or a read error all
 * mean "runs". Words in the text are no evidence on purpose: talking about a domain does not pull its checks in.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');

const EDIT = new Set(['Write', 'Edit', 'MultiEdit', 'NotebookEdit']);
const SHELL = new Set(['Bash', 'PowerShell']);
const norm = (p) => path.resolve(String(p).replace(/^~(?=\/|$)/, os.homedir())).replace(/\\/g, '/').replace(/\/+$/, '');
const inside = (a, b) => a === b || a.startsWith(b + '/');

/** The session's tool calls: [{name, input, cwd}] - parsed once per transcript. */
const cache = new Map();
function calls(transcriptPath) {
  if (cache.has(transcriptPath)) return cache.get(transcriptPath);
  const out = [];
  for (const line of fs.readFileSync(transcriptPath, 'utf8').split('\n')) {
    if (!line.includes('"tool_use"')) continue;
    let r; try { r = JSON.parse(line); } catch (e) { continue; }
    for (const b of (r.message && r.message.content) || []) {
      if (b && b.type === 'tool_use') out.push({ name: String(b.name || ''), input: b.input || {}, cwd: r.cwd || '' });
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
    const tools = scope.tools === undefined ? null : new RegExp(`^(?:${scope.tools})$`);
    if (scope.paths !== undefined && !Array.isArray(scope.paths)) return true;
    const dirs = (scope.paths || []).map((p) => norm(path.isAbsolute(String(p).replace(/^~/, '/')) ? p : path.join(root || '.', p)));
    if (!tools && !dirs.length) return true;                                     // a scope that names nothing: runs
    if (!transcriptPath || !fs.existsSync(transcriptPath)) return true;
    const { writeTargets } = require('./shell-segments.cjs');
    for (const c of calls(transcriptPath)) {
      if (tools && tools.test(c.name)) return true;
      if (!dirs.length) continue;
      let targets = [];
      if (EDIT.has(c.name)) targets = [c.input.file_path || c.input.notebook_path].filter(Boolean);
      else if (SHELL.has(c.name) && typeof writeTargets === 'function') targets = writeTargets(String(c.input.command || ''), c.cwd || root);
      if (targets.some((t) => dirs.some((d) => inside(norm(path.isAbsolute(t) ? t : path.join(c.cwd || root || '.', t)), d)))) return true;
    }
    return false;
  } catch (e) { return true; }                                                   // any error: runs
}

module.exports = { inScope };
