#!/usr/bin/env node
/**
 * foreign-entry-gate.cjs — PreToolUse(Bash): a path commit of a shared append file does not carry
 * another session's entries along.
 *
 * WHY (measured 2026-11-05 on the macOS instance): every session appends to the same protocol and
 * register files. `git commit -- <file>` commits the WHOLE working file, so one session's commit
 * carried another session's uncommitted register entry along, and a close commit carried the main
 * session's session-log lines. Working rule #12 says a session commits only its own paths; here the
 * path was shared and the entry was not - shared-working-copy-guard works on whole files and cannot
 * see it. Test phase in that brain 2026-11-05..19: refusals in 26 sessions, about eight distinct real
 * foreign entries (another session's, the owner asked, written on a peer's request).
 *
 * WHAT: on a Bash `git ... commit` that names a watched file, every id the file ADDS against HEAD must
 * appear in THIS session's transcript (the session wrote or read it). An id the transcript never saw
 * is another session's entry: deny, naming it. A line added INSIDE an entry that stood at HEAD counts as this
 * session's only if its text (or every word of five or more letters in it) is in the transcript. Escape `# FOREIGN-ENTRY-OK: <why>` in the command.
 * Data: <project>/.claude/rules/foreign-entry.json (template: templates/rules-instance/foreign-entry.json)
 *   files          watched paths, repo-relative, forward slashes
 *   id_pattern     regex, first group = the id (default `^id:\s*(\S+)`)
 *   file_patterns  per-file regex for files whose entries carry another id (e.g. a session id)
 * No data file or an empty `files` list: inert. Fails open on unreadable input.
 * Known limit: an entry written in the SAME reply as the commit is not in the transcript yet - the
 * refusal says to commit it in the next call.
 */
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list
const { execFileSync } = require('child_process');

function cfg(project) {
  try {
    return JSON.parse(fs.readFileSync(path.join(project, '.claude', 'rules', 'foreign-entry.json'), 'utf8'));
  } catch (e) { return null; }
}

// A command typed in Git Bash carries MSYS paths (`git -C /c/work/repo`); node would resolve `/c/...` against
// the cwd's drive. Same translation as shared-working-copy-guard.cjs (fromShellPath).
function fromShellPath(p) {
  if (process.platform !== 'win32') return p;
  const m = /^\/([a-zA-Z])(\/.*)?$/.exec(p);
  return m ? `${m[1].toUpperCase()}:${m[2] || '/'}` : p;
}

// The repo the commit acts on: `git -C <path>` (quoted or not) when the command names one, else the cwd.
// Windows review of #620 (2026-11-20): with the cwd outside the repo, the diff threw and the commit passed silently.
// Windows re-check of #620 (2026-11-20): the -C is read in the SAME segment as `commit` (not the first one of a
// chain), after any `-c key=val`; a leading `~` is the home folder; a target that is no folder (an MSYS mount such as
// /tmp, a typo) falls back to the cwd, so the gate never judges a non-repo and passes silently.
function commitRepo(cmd, cwd) {
  for (const seg of cmd.split(/&&|\|\||[;|\n]/)) {
    if (!/\bgit\b/.test(seg) || !/\bcommit\b/.test(seg)) continue;
    const c = /\bgit\b(?:\s+-c\s*\S+)*\s+-C\s*("[^"]+"|'[^']+'|\S+)/.exec(seg);
    if (!c) return cwd;
    let raw = c[1].replace(/^(["'])(.*)\1$/, '$2');
    if (raw === '~' || raw.startsWith('~/')) raw = path.join(os.homedir(), raw.slice(1));
    const dir = path.resolve(cwd, fromShellPath(raw));
    try { if (fs.statSync(dir).isDirectory()) return dir; } catch (e) { /* not a folder: the cwd */ }
    return cwd;
  }
  return cwd;
}

function addedIds(cwd, file, rx) {
  let diff = '';
  try {
    // `:/<file>`: the watched path is repo-relative, whichever folder of the repo `-C` names
    diff = execFileSync('git', ['-C', cwd, 'diff', 'HEAD', '--', ':/' + file], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
  } catch (e) { return []; }
  const out = [];
  for (const line of diff.split('\n')) {
    if (!line.startsWith('+') || line.startsWith('+++')) continue;
    const m = rx.exec(line.slice(1));
    if (m) out.push(m[1]);
  }
  return out;
}

/** Lines the diff adds INSIDE an entry that already stood at HEAD (2026-11-28, measured on the macOS instance: one
 *  session added a "repeat ..." line under an old register id with the Edit tool, another session's close commit
 *  carried it along - only added id lines were checked, and the old id sits in both transcripts). Returns
 *  [{ id, text }] for every non-blank added line whose nearest id above, in the working file, was not added itself. */
function linesInOldEntries(cwd, file, rx) {
  let diff = '', body = '';
  try {
    diff = execFileSync('git', ['-C', cwd, 'diff', '-U0', 'HEAD', '--', ':/' + file], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] });
    const top = execFileSync('git', ['-C', cwd, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();
    body = fs.readFileSync(path.join(top, file), 'utf8');
  } catch (e) { return []; }  // CHECK-OK: no HEAD (a fresh repo) or no git: no entry stood at HEAD to add lines inside - an untracked file does not throw, its diff is empty; added ids are checked apart, by addedIds
  const added = new Set();
  for (const m of diff.matchAll(/^@@ -\d+,0 \+(\d+)(?:,(\d+))? @@/gm)) {
    const start = Number(m[1]), n = m[2] === undefined ? 1 : Number(m[2]);
    for (let i = start; i < start + n; i++) added.add(i);
  }
  const lines = body.split('\n');
  const out = [];
  let id = null, idAdded = false;
  lines.forEach((line, i) => {
    const m = rx.exec(line);
    if (m) { id = m[1]; idAdded = added.has(i + 1); return; }
    // a heading opens the next entry: the lines between it and its id belong to no old entry
    if (/^#{1,6}\s/.test(line)) { id = null; return; }
    if (!added.has(i + 1) || !line.trim() || id === null || idAdded) return;
    out.push({ id, text: line.trim() });
  });
  return out;
}

/** This session wrote or read the line: its text, its JSON-escaped text, or every distinctive word of it is in the
 *  transcript (a line built by a script from its arguments carries their words). No distinctive word: not judged. */
function seen(transcript, text) {
  if (transcript.includes(text) || transcript.includes(JSON.stringify(text).slice(1, -1))) return true;
  const words = text.match(/[\p{L}\p{N}][\p{L}\p{N}_-]{4,}/gu) || [];
  return words.every((w) => transcript.includes(w));
}

/** The session's own sub-agents write entries too (2026-12-05, macOS instance: 1 of 4 sampled refusals held replay
 *  lines a sub-agent of the committing session had written - the gate read the main transcript only). Their
 *  transcripts lie in <session>/subagents/agent-<id>.jsonl (same path rule as skill-gate.cjs). */
function subagentText(tp) {
  const dir = path.join(path.dirname(String(tp)), path.basename(String(tp), '.jsonl'), 'subagents');
  let out = '';
  try {
    for (const f of fs.readdirSync(dir)) {
      if (f.endsWith('.jsonl')) { try { out += '\n' + fs.readFileSync(path.join(dir, f), 'utf8'); } catch (e) { /* skip one */ } }  // CHECK-OK: sub-agent text only widens the evidence; an unreadable one leaves the gate stricter, never looser
    }
  } catch (e) { /* no sub-agents */ }  // CHECK-OK: no sub-agent folder is the normal case; the main transcript still judges alone (stricter)
  return out;
}

function main(raw) {
  let input;
  try { input = JSON.parse(raw); } catch (e) { return ''; }
  if (!isShell(input.tool_name)) return '';
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  if (!/\bgit\b[^\n]*\bcommit\b/.test(cmd) || /#\s*FOREIGN-ENTRY-OK:\s*\S/.test(cmd)) return '';
  const cwd = commitRepo(cmd, input.cwd || process.env.CLAUDE_PROJECT_DIR || '.');
  const c = cfg(process.env.CLAUDE_PROJECT_DIR || cwd);
  if (!c || !Array.isArray(c.files) || !c.files.length) return '';
  let idRx;
  try { idRx = new RegExp(c.id_pattern || '^id:\\s*(\\S+)'); } catch (e) { return ''; }
  let transcript = '';
  try { transcript = fs.readFileSync(input.transcript_path, 'utf8'); } catch (e) { return ''; }
  transcript += subagentText(input.transcript_path);
  const patterns = c.file_patterns || {};
  const foreign = [];
  for (const file of c.files) {
    if (!cmd.includes(file)) continue;
    let rx = idRx;
    if (patterns[file]) { try { rx = new RegExp(patterns[file]); } catch (e) { rx = idRx; } }
    for (const id of addedIds(cwd, file, rx)) {
      if (!transcript.includes(id)) foreign.push(`${file}: ${id}`);
    }
    // file_patterns files carry their id on every line; the line check is for entry files with an id header only
    if (patterns[file]) continue;
    for (const l of linesInOldEntries(cwd, file, rx)) {
      if (!seen(transcript, l.text)) foreign.push(`${file}: a line added inside ${l.id} ("${l.text.slice(0, 60)}")`);
    }
  }
  if (!foreign.length) return '';
  const reason = 'FOREIGN-ENTRY: this commit would carry entries this session never wrote or read: '
    + foreign.join(', ') + '. Another session appended them and has not committed yet - commit only your own '
    + 'entries (leave the file to the last committer, or ask that session), or add "# FOREIGN-ENTRY-OK: <why>". '
    + 'An entry written in the SAME reply as this commit is not in the transcript yet - commit it in the next call.';
  return JSON.stringify({ hookSpecificOutput: { hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } });
}

if (require.main === module) {
  let raw = '';
  process.stdin.on('data', (d) => { raw += d; });
  process.stdin.on('end', () => { const out = main(raw); if (out) process.stdout.write(out); });
}
module.exports = { main };
