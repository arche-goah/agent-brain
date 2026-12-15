#!/usr/bin/env node
/**
 * PreToolUse hook (operator decision 2026-10-28, ran as an instance alpha until this port): before
 * `gh pr create`, the open PRs of the target repo that change the same files are named — once.
 *
 * WHY (measured 2026-10-28 on the macOS instance): core PR #210 duplicated the parallel session's #194
 * (the same three files, #194 covering more); the open PRs touching those files were never read before
 * building. Second case of the class: 2026-10-11, #297 duplicated #294.
 * The lesson lived as prose for 17 days — core working rule #10: a promise without a mechanism does
 * not carry.
 *
 * Mechanics: on `gh pr create … --head <branch> -R|--repo <owner/repo>`, read the branch's changed files
 * (`gh api repos/<r>/compare/<base>...<head>`) and the open PRs with their files (`gh pr list --limit 100
 * --json number,title,headRefName,files`). An overlap with another PR's files = deny ONCE, naming the PRs and
 * files; since 2026-12-13 only where the hunks meet (`gh pr diff` of that PR) and never in an append-only list file. Pass: the same command with `# OVERLAP-OK: <why>` (read the other PR first), or no overlap.
 * Fails open: no repo/head in the command, network or parse error, no gh. Test fixture via
 * PR_OVERLAP_FIXTURE (JSON {files:[…], prs:[{number,title,headRefName,files:[{path}]}]}).
 * A PR whose BASE is the branch being proposed is no overlap (2026-12-09, release path train/next): it rides INSIDE
 * that branch - feature PRs into train/next share every file with the PR train/next -> main by construction, and the
 * release probe run held that PR three times (markers 4-6 of docs/research/release-weg-probelauf_v1.md). The mirror
 * holds too: an open PR whose HEAD is the base of the proposed one (the release PR, while feature PRs go into it).
 * Test: scripts/test-pr-overlap-gate.sh. Sibling of merge-request-gate.cjs; ran as an instance alpha
 * 2026-10-28 to 2026-11-17 (in use in 27 sessions) before this port.
 */
'use strict';
const { execFileSync } = require('child_process');
const path = require('path');
const { gitStarts } = require('./branch-start.cjs');
const { exit: hookExit } = require('./hook-exit.cjs');   // it reads the transcript now: process.exit hung at Node shutdown (2026-11-23)

function target(cmd) {
  if (!/(?:^|[\n;&|(]\s*)gh\s+pr\s+create\b/.test(cmd)) return null;
  const repo = /(?:-R|--repo)[=\s]+(\S+)/.exec(cmd);
  const head = /--head[=\s]+(\S+)/.exec(cmd);
  const base = /(?:-B|--base)[=\s]+(\S+)/.exec(cmd);
  if (!repo || !head) return null;
  return { repo: repo[1].replace(/^https:\/\/github\.com\//, ''), head: head[1], base: base ? base[1] : 'main' };
}

// Second hook point (2026-10-29, third case of the class): a branch START — `git [-C <dir>] worktree add
// … -b <branch>` or `git [-C <dir>] checkout|switch -b|-c <branch>` — names the repo's open PRs before
// anything is built. Measured: a translation for grandma3-suite was built from a ledger line ("next:
// mcp/REFERENCE.md") while the same AI's #232 of the evening before already carried it; the create-time
// check came after the work. Pass: a read of the repo's open PRs in this session within the hour (readInTranscript
// below), or `# PRS-READ: <which one is closest, or none>` for a read elsewhere.
// The start is read by the one shared reader (branch-start.cjs, also release-freeze-gate's); this file's own regex
// missed `switch --create`, a `-c` option before the subcommand and a quoted -C path with a space (#563 review).
function branchStart(cmd, ps, cwd) {
  const all = gitStarts(cmd, Boolean(ps), cwd || process.cwd());
  return all && all.length ? all[0] : null;
}

function repoOf(dir) {
  const url = execFileSync('git', ['-C', dir, 'remote', 'get-url', 'origin'], { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  const m = /github\.com[:/]([^/]+\/[^/.\s]+?)(?:\.git)?$/.exec(url);
  return m ? m[1] : null;
}

// The reading is measured, not claimed (release probe 2.1.14, docs of the operator's instance: four PRS-READ markers on
// the release path, three of them typed right after a `gh pr list -R <repo>` or `pr-diff-search.py -R <repo>` the same
// session had just run; the gate could not see the read it asked for). A read of THIS repo's open PRs by this session
// within READ_WINDOW_MS passes the start; the marker stays for a read outside the transcript. Text after a ` #` is a
// comment (a marker naming pr-diff-search is no read).
const READ_WINDOW_MS = 60 * 60 * 1000;
function readInTranscript(transcript, repo, now) {
  if (Array.isArray(transcript)) return transcript.some((t) => readInTranscript(t, repo, now));
  if (!transcript || !repo) return false;
  const esc = repo.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const rx = new RegExp(`(?:\\bgh\\s+pr\\s+list\\b|pr-diff-search\\.py\\b)[^\\n]*?(?:-R|--repo)[=\\s]+(?:https://github\\.com/)?${esc}(?![\\w.-])`, 'i');
  let lines;
  try { lines = require('./review-claim-gate.cjs').readTail(transcript); } catch (_) { return false; }
  const { isTranscriptRecord } = require('./turn-kind.cjs');
  for (let i = lines.length - 1; i >= 0; i--) {
    let d;
    try { d = JSON.parse(lines[i]); } catch (_) { continue; }
    const c = d && d.message && d.message.role === 'assistant' && Array.isArray(d.message.content) && d.message.content;
    if (!c || !isTranscriptRecord(d)) continue;
    const at = Date.parse(d.timestamp || '');
    if (!(now - at <= READ_WINDOW_MS)) { if (at) return false; continue; }
    for (const b of c) {
      const cmd = b && b.type === 'tool_use' && String((b.input && b.input.command) || '').replace(/(^|\s)#[^\n]*/g, '$1');
      if (cmd && rx.test(cmd)) return true;
    }
  }
  return false;
}

// A sub-agent's call carries the PARENT's transcript_path plus its agent_id; its own reads stand in
// `<session>/subagents/agent-<id>.jsonl` (path rule of content-review-gate.cjs callerTranscript). Audit-audit 2026-12-14
// (AA-14, "own read as foreign"), measured live the next day: a sub-agent ran pr-diff-search -R <repo> twice as the hold
// asked and was held both times - the gate read only the parent's file. Its own file counts, the parent's still does.
function readers(input) {
  const tp = input && input.transcript_path;
  const id = String((input && input.agent_id) || '');
  if (!tp || !/^[\w-]+$/.test(id)) return [tp];
  return [path.join(path.dirname(String(tp)), path.basename(String(tp), '.jsonl'), 'subagents', `agent-${id}.jsonl`), tp];
}

function judgeStart(cmd, ps, cwd, transcript) {
  if (/#\s*PRS-READ:\s*\S/.test(cmd)) return null;
  const s = branchStart(cmd, ps, cwd);
  if (!s) return null;
  let repo, prs;
  try {
    const fix = process.env.PR_OVERLAP_FIXTURE ? JSON.parse(process.env.PR_OVERLAP_FIXTURE) : null;
    repo = fix ? fix.repo : repoOf(s.dir);
    if (!repo || readInTranscript(transcript, repo, Number(process.env.PR_OVERLAP_NOW) || Date.now())) return null;
    prs = fix ? fix.prs : JSON.parse(gh(['pr', 'list', '-R', repo, '--state', 'open', '--limit', String(LIST_LIMIT), '--json', 'number,title,headRefName']));
  } catch (e) { notChecked = `PRS-FIRST: not checked - ${why(e)}`; return null; }
  if (!Array.isArray(prs) || !prs.length) return null;
  const same = prs.filter((p) => p.headRefName === s.branch);
  const list = prs.slice(0, 8).map((p) => `#${p.number} ${String(p.title).slice(0, 60)}`).join(' · ');
  return `PRS-FIRST: ${repo} has ${prs.length} open PR(s) — read them before building on a new branch: ${list}` +
    (prs.length > 8 ? ` · (+${prs.length - 8})` : '') +
    (same.length ? `. An open PR already uses the branch name ${s.branch}: #${same[0].number}.` : '.') +
    // A title does not say which lines a PR changes (2026-11-23: #645 fixed what the open #618 had fixed): the class
    // search runs over the open diffs too.
    ` Search their diffs for the pattern of the fix: \`python3 core/scripts/pr-diff-search.py '<regex>' -R ${repo}\` (or \`python\`).` +
    ' Third case of the class 2026-10-29 (#210/#194, #297/#294, grandma3 #232 rebuilt). Pass: run that search (or ' +
    `\`gh pr list -R ${repo} --limit ${LIST_LIMIT}\`), then the same command again - the read counts for an hour, no marker; ` +
    'for a read outside this session: `# PRS-READ: <the closest PR, or none>`.';
}

// Every open PR, not one page (2026-12-06, measured on a macOS instance: the branch-start list read 30 and said "30 open
// PR(s)" with 98 open; the overlap list read 100 of 109). gh pages up to this cap itself; 98 PRs with files took 3 s.
const LIST_LIMIT = 1000;

// A read that fails is said, never read as "no overlap" (Windows review of #923: the 20 s timeout turned into null,
// and the list now grows with every open PR). One line of context, no hold.
let notChecked = null;
function why(e) {
  if (e && (e.code === 'ETIMEDOUT' || e.signal === 'SIGTERM')) return 'gh timed out after 20 s';
  return `gh failed (${String((e && e.message) || e).split('\n')[0].slice(0, 120)})`;
}

function gh(args) {
  // fixture seam PR_OVERLAP_GH: a node script standing in for gh (same form as INSTANCE_KEY_GATE_GH; runs on Windows too)
  const fake = process.env.PR_OVERLAP_GH;
  return execFileSync(fake ? process.execPath : 'gh', fake ? [fake, ...args] : args,
    { encoding: 'utf8', timeout: 20000, stdio: ['ignore', 'pipe', 'ignore'] });
}

function read(t) {
  if (process.env.PR_OVERLAP_FIXTURE) return JSON.parse(process.env.PR_OVERLAP_FIXTURE);
  // the same compare call as before, now with each file's patch (absent for a binary or a too-large file)
  const files = gh(['api', `repos/${t.repo}/compare/${t.base}...${t.head}`, '--jq', '[.files[] | {filename, patch}]']);
  const prs = gh(['pr', 'list', '-R', t.repo, '--state', 'open', '--limit', String(LIST_LIMIT),
    '--json', 'number,title,headRefName,baseRefName,files']);
  return { files: JSON.parse(files), prs: JSON.parse(prs) };
}

// Lines, not files (macOS instance 2026-12-13: of 27 holds 3 were right, 16 were the same file in another hunk and 3 a
// list file every PR appends to). A hunk is its base-side range [start, end] (context lines included); a new file is
// [0, 0], so two PRs adding the same file still meet. Unknown hunks (no patch, unreadable diff) count as the whole file.
const LIST_FILES = new Set(['CHANGELOG.md', 'docs/os-traps.md']);
function ranges(patch) {
  const out = [];
  const rx = /^@@ -(\d+)(?:,(\d+))? \+/gm;
  for (let m; (m = rx.exec(String(patch)));) { const a = Number(m[1]); out.push([a, a + Math.max(m[2] === undefined ? 1 : Number(m[2]), 1) - 1]); }
  return out;
}
function diffRanges(diff) {   // unified diff of a whole PR -> { path: [[a, b], ...] }
  const out = {};
  let path = null;
  for (const l of String(diff).split(/\r?\n/)) {
    const h = /^diff --git a\/.* b\/(.*)$/.exec(l);
    if (h) { path = h[1]; out[path] = []; } else if (path && l.startsWith('@@ ')) out[path].push(...ranges(l));
  }
  return out;
}
const meets = (x, y) => x.some(([a, b]) => y.some(([c, d]) => a <= d && c <= b));
function prDiff(t, data, n) {
  if (process.env.PR_OVERLAP_FIXTURE) return data.diffs && data.diffs[n] !== undefined ? diffRanges(data.diffs[n]) : null;
  try { return diffRanges(gh(['pr', 'diff', String(n), '-R', t.repo])); } catch (_) { return null; }
}

function judge(input) {
  // PowerShell too (Windows review 2026-11-17): on Windows the same branch start or `gh pr create` runs through the
  // PowerShell tool, and a Bash-only gate let it pass unseen - the neighbours on this path are registered for both.
  if (!input || (input.tool_name !== 'Bash' && input.tool_name !== 'PowerShell')) return null;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  const start = judgeStart(cmd, input.tool_name === 'PowerShell', input.cwd, readers(input));
  if (start) return start;
  if (/#\s*OVERLAP-OK:\s*\S/.test(cmd)) return null;
  const t = target(cmd);
  if (!t) return null;
  let data;
  try { data = read(t); } catch (e) { notChecked = `PR-OVERLAP: not checked - ${why(e)}`; return null; }
  // path -> own hunks, or null = the whole file (a bare path in an older fixture, no patch from the compare)
  const mine = new Map((data.files || []).map((f) => (typeof f === 'string' ? [f, null]
    : [f.filename, typeof f.patch === 'string' ? ranges(f.patch) : null])).filter(([p]) => !LIST_FILES.has(p)));
  if (!mine.size) return null;
  // Short (operator 2026-10-31: as short and informative as possible): the PRs with the most shared files first,
  // at most 5, at most 3 files each - a stacked branch listed ~45 PRs with every file (~5000 characters).
  const found = [];
  for (const pr of data.prs || []) {
    if (pr.headRefName === t.head) continue;
    // it targets this branch, so it rides inside it (train/next -> main and the feature PRs into train/next)
    if (pr.baseRefName && pr.baseRefName === t.head) continue;
    // the mirror (N2, #914 review): the open PR IS the branch this one targets (the release PR train/next -> main while
    // a feature PR into train/next is opened) - this one will ride inside it
    if (pr.headRefName === t.base) continue;
    let shared = (pr.files || []).map((f) => f.path).filter((p) => mine.has(p));
    // one `gh pr diff` per PR that shares a file whose own hunks are known; none for the rest
    if (shared.some((p) => mine.get(p))) {
      const theirs = prDiff(t, data, pr.number);
      // a file with no hunk in their diff (binary, cut) stays whole
      if (theirs) shared = shared.filter((p) => !mine.get(p) || !(theirs[p] || []).length || meets(mine.get(p), theirs[p]));
    }
    if (shared.length) found.push({ pr, shared });
  }
  if (!found.length) return null;
  found.sort((a, b) => b.shared.length - a.shared.length || a.pr.number - b.pr.number);
  const hits = found.slice(0, 5).map(({ pr, shared }) => `#${pr.number} "${String(pr.title).slice(0, 60)}" (${shared.slice(0, 3).join(', ')}`
    + (shared.length > 3 ? ` +${shared.length - 3}` : '') + ')');
  const more = found.length > 5 ? `; +${found.length - 5} more PR(s)` : '';
  return `PR-OVERLAP: ${found.length} open PR(s) in ${t.repo} change the same lines of files of this branch:${hits.join('; ')}${more}. ` +
    'Read them first (diff, comments) — a duplicate costs a round and a cut comparison (2026-10-28: #210 duplicated #194). ' +
    'If yours is still needed, say why on the command: `# OVERLAP-OK: <why>`.';
}

module.exports = { judge, target, branchStart, notChecked: () => notChecked };

if (require.main === module) {
  let raw = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { raw += c; });
  process.stdin.on('end', () => {
    let reason = null;
    try { reason = judge(JSON.parse(raw)); } catch (e) { reason = null; }
    if (reason) {
      process.stdout.write(JSON.stringify({ hookSpecificOutput: {
        hookEventName: 'PreToolUse', permissionDecision: 'deny', permissionDecisionReason: reason } }));
    } else if (notChecked) {
      process.stdout.write(JSON.stringify({ hookSpecificOutput: {
        hookEventName: 'PreToolUse', additionalContext: notChecked } }));
    }
    hookExit(0);
  });
}
