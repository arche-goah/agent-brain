#!/usr/bin/env node
/**
 * Stop hook: an ABSENCE claim is a claim about every source, so it needs a search
 * over every source.
 *
 * The class (operator-approved 2026-10-05): "X is documented nowhere", "never
 * measured", "there is no record of it" are statements about the WHOLE knowledge
 * base, but they get made after searching one corner of it. Incident: "the desk's
 * send rate is documented nowhere" was stated after searching only the shared-memory
 * repo — while a manual excerpt sat in a tool suite and a wire measurement sat in a
 * testbench runlog. A wrong absence claim is worse than a wrong presence claim: it
 * ends the search, and the next step is to re-measure what was already measured.
 *
 * The second shape of the class (operator order 2026-10-11, "find the origin of the
 * fallacy"): "there is no way to do X from the engine", "GUI-only", "not possible
 * programmatically" is an absence claim about a system's CAPABILITY — made after one
 * API level was tried while another was, in the author's own words, "untested". Incident:
 * a desk feature was declared unreachable "architecturally" on 2026-09-04 and stayed
 * parked for five weeks; the Lua API that reaches it sat in the same instance's own
 * skill. The documentation gate above never fired, because the sentence said "no way",
 * not "nowhere documented". Same remedy: search every registered source (API lists,
 * manuals, measured runlogs) before saying a capability does not exist, or scope the
 * claim visibly. Epistemic phrases ("no way to know yet") are not capability claims and
 * stay free.
 *
 * What fires: BOTH conditions in the same turn.
 *   (a) an absence claim in the assistant's own prose — documentation absence or
 *       capability absence (built-in English patterns, other languages are instance
 *       data — see below);
 *   (b) at least one registered source root that no search of THIS turn covered.
 *       A search covers a root when it ran on the root, inside it, or on a parent of
 *       it. Search calls: Grep and Glob (their `path`, default the project root),
 *       Read (its `file_path`), Bash with grep / rg / find / ag / ack / fd / git grep
 *       (the path arguments of the command, relative ones against the project root or
 *       a leading `cd`).
 * A deliberately narrower search is legitimate — it just has to be visible. A line
 * `⚙ scope: <what was searched, and why only that>` in the reply lets the claim pass.
 *
 * The third shape (operator decision 2026-11-06): "nothing found" is not "could not look".
 * Incident on the macOS instance: `ls -d ~/.Trash/<name>*` answered zsh's `no matches found`
 * because macOS privacy protection does not let the process read ~/.Trash (find there prints
 * `Operation not permitted`), and the folder was reported gone — it sat in the Trash. Each Bash
 * listing or search (the search commands plus ls, stat, test -e/-d/-f) is paired with its
 * tool_result; output with `Operation not permitted`, `Permission denied` or `no matches found:`
 * marks the path it names (else the command's own paths) UNREADABLE. Any absence claim in the
 * same turn — the patterns above, or a local one like "the folder is gone" — then blocks with the
 * path named, whether the roots are covered or not, with or without a scope line, and in a brain
 * without a roots file too (this half needs no instance data). Instance data may add
 * `unreadable_markers` and `gone_patterns` (regexes, extending the built-ins).
 *
 * Source roots are INSTANCE DATA: `.claude/rules/absence-sources.json`
 *   {"roots": ["docs/", "~/some/other/repo"], "claim_patterns": [...],
 *    "scope_markers": [...]}
 * Roots are relative to the project root, absolute, or start with `~`. A brain without
 * that file (or with an empty list) has nothing to check against and the roots half stays
 * silent — the template under `templates/rules-instance/` ships empty on purpose.
 * INERT-WITHOUT: .claude/rules/absence-sources.json roots
 *   (read by scripts/hook-coverage.py: registered with no file or no roots = reported, unless
 *   the file says why in `"inert_ok": "<reason>"`)
 * `claim_patterns` and `scope_markers` EXTEND the English built-ins (the layering
 * contract of the premise and promise gates: engine English, languages are data, a
 * class fix lands in the built-ins first).
 *
 * Known blind spot, recorded rather than guessed: a search delegated to a subagent
 * (Agent/Task tool) is invisible here — the parent transcript holds the prompt, not
 * the calls. Record rows carry `delegated` so the precision measurement can see it.
 *
 * Mechanics kept from the sibling gates (proven there): transcript is the source;
 * stdin read to 'end', never on a timer; cooldown of 2 operator turns, read from the
 * gate's own replayed echo; quoted text and code are stripped before matching (talk
 * ABOUT a claim quotes it); `--record` never blocks and prints {record:[...]} for the
 * stop-dispatcher, which appends to `.claude-state/absence-gate.jsonl` — measure, then
 * arm.
 */
const fs = require('fs');
const { exit: hookExit } = require('./hook-exit.cjs');   // not process.exit: it hung at Node shutdown (2026-11-23)
const os = require('os');
const path = require('path');
const { isShell } = require('./shell-tools.cjs');   // Bash AND PowerShell, one list
const { segments } = require('./shell-segments.cjs');
// A harness notification (task done, watcher event) is not an operator turn — it must not
// count down this gate's cooldown (2026-10-07; one definition: turn-kind.cjs).
const { isNotification, isAgentOrigin, isTranscriptRecord, questionAnswers, isTurnEnd, turnWindows } = require('./turn-kind.cjs');
const { ownEcho, declare } = require('./stop-echo.cjs');

let data = '';
process.stdin.setEncoding('utf8');
process.stdin.on('data', (c) => { data += c; });

const RECORD = process.argv.includes('--record');
function allow() { hookExit(0); }

const HOOK_ECHO = /^Stop hook feedback:/;
let OWN_ECHO = /ABSENCE-GATE/;
const COOLDOWN_TURNS = 2;
const TAIL_BYTES = 4 * 1024 * 1024;
const WIN = process.platform === 'win32';

// The claim FORM: a statement about the whole record, not about one place. "not in
// this file" is a local observation and stays free; "documented nowhere" is not.
const BUILTIN_CLAIM = [
  '\\b(documented|mentioned|described|recorded|measured|specified|written\\s+down|found)\\s+nowhere\\b',
  '\\bnowhere\\s+(documented|mentioned|described|recorded|measured|specified|written|to\\s+be\\s+found)\\b',
  '\\b(has|have|was|were|is|are)\\s+never\\s+(been\\s+)?(documented|measured|recorded|described|written\\s+down|specified)\\b',
  '\\bnever\\s+(been\\s+)?(documented|measured|recorded)\\s+(anywhere|before|so\\s+far)\\b',
  '\\bnot\\s+(documented|measured|recorded|mentioned|described)\\s+anywhere\\b',
  '\\b(there\\s+is|there\'s|there\\s+are)\\s+no\\s+(documentation|record|records|measurement|measurements|mention|reference|source|data)\\s+(of|for|on|about|anywhere)\\b',
  '\\b(does\\s+not|doesn\'t|do\\s+not|don\'t)\\s+exist\\s+anywhere\\b',
  '\\bexists?\\s+nowhere\\b',
  // Capability absence (2026-10-11): "no way / no API / GUI-only / not possible from the
  // engine". "no way to know|tell|say" is epistemic, not a capability claim, and stays free.
  '\\b(there\\s+is|there\'s|there\\s+are)\\s+no\\s+(way|api|hook|verb|command|interface|mechanism|path|route)\\s+(to(?!\\s+(know|tell|say|be\\s+sure))|for|from|via|into|around)\\b',
  '\\bno\\s+(api|hook|verb|command|interface|mechanism)\\s+(exists|is\\s+available|is\\s+exposed|is\\s+documented)\\b',
  '\\bno\\s+(programmatic|scripted|scriptable|engine|api|lua|osc)\\s+(way|path|access|route|handle)\\b',
  '\\b(not|never)\\s+(possible|scriptable|automatable|reachable|controllable|addressable|readable|settable|exposed|accessible)\\s+(from|via|through|by|over|programmatically|in\\s+lua|in\\s+code|without\\s+(a\\s+)?(hand|mouse|click))\\b',
  '\\bimpossible\\s+(to|from|via|through|by|programmatically)\\b',
  '\\b(cannot|can\'t|can\\s+not)\\s+be\\s+(done|driven|controlled|read|set|triggered|reached|automated|scripted|opened|closed|confirmed|operated)\\s+(from|via|through|by|over|programmatically|without\\s+(a\\s+)?(hand|mouse|click))\\b',
  '\\b(gui|ui|mouse|hand|click)[- ]only\\b',
  '\\bonly\\s+(by|via|through|with)\\s+(hand|mouse|a\\s+click|clicking|the\\s+gui|the\\s+ui|the\\s+desk\\s+surface)\\b',
  '\\barchitecturally\\s+(impossible|not\\s+possible|out\\s+of\\s+reach|unreachable)\\b',
];

const BUILTIN_SCOPE_MARKER = ['⚙\\s*scope\\s*:'];

const SEARCH_BASH = /(^|[\s;&|(])(grep|egrep|fgrep|rg|find|ag|ack|fd|git\s+grep)\b/;
// Commands whose output can say "I could not look" (2026-11-06): the searches plus plain listings.
const LIST_BASH = /(^|[\s;&|(])(grep|egrep|fgrep|rg|find|ag|ack|fd|git\s+grep|ls|stat|test\s+-[edf]|\[\s+-[edf])\b/;
// The instrument could not read the place — no evidence either way. zsh's "no matches found:" is
// in the set because it is what a glob prints when the directory itself is unreadable (macOS
// privacy protection on ~/.Trash, ~/Downloads); it prints the same for a readable empty match.
const BUILTIN_UNREADABLE = ['Operation not permitted', 'Permission denied', 'no matches found:'];
// "The folder is gone" — a claim about one place, not about the record. It only counts against an
// unreadable path; the roots check below stays on the record-wide claim patterns.
const BUILTIN_GONE = [
  '\\b(is|are|was|were)\\s+(gone|deleted|removed|missing)\\b',
  '\\b(no\\s+longer|not)\\s+(exists?|there|present)\\b',
  '\\b(does\\s+not|doesn\'t|do\\s+not|don\'t|did\\s+not)\\s+exist\\b',
  '\\bnothing\\s+(found|there|left)\\b',
];

function loadConfig(cwd) {
  let cfg = {};
  try {
    cfg = JSON.parse(fs.readFileSync(path.join(cwd, '.claude', 'rules', 'absence-sources.json'), 'utf8'));
  } catch (e) { /* no instance file — nothing to check against */ }
  const merge = (builtins, extra, flags = 'giu') => {
    const out = [...builtins];
    if (Array.isArray(extra)) {
      for (const s of extra) {
        try { new RegExp(s); out.push(s); } catch (e) { /* skip broken regex */ }
      }
    }
    return new RegExp(out.join('|'), flags);
  };
  const roots = (Array.isArray(cfg.roots) ? cfg.roots : [])
    .filter((r) => typeof r === 'string' && r.trim())
    .map((r) => ({ label: r, abs: resolveFrom(cwd, r) }));
  return {
    roots,
    claim: merge(BUILTIN_CLAIM, cfg.claim_patterns),
    scope: merge(BUILTIN_SCOPE_MARKER, cfg.scope_markers),
    gone: merge(BUILTIN_GONE, cfg.gone_patterns),
    unreadable: merge(BUILTIN_UNREADABLE, cfg.unreadable_markers, 'iu'),
  };
}

/** The text of a tool_result block: a string, or text parts. */
function resultText(b) {
  if (typeof b.content === 'string') return b.content;
  if (Array.isArray(b.content)) return b.content.map((p) => (p && p.text) || '').join('\n');
  return '';
}

/** Paths a "could not read" result names; the command's own paths when it names none. */
function unreadablePaths(text, cmd, cwd) {
  const out = [];
  const add = (p) => { if (p && /[\\/~]/.test(p) && !out.includes(p)) out.push(p); };
  for (const m of text.matchAll(/no matches found:\s*(\S+)/gi)) add(m[1]);
  for (const m of text.matchAll(/['"‘]?((?:[A-Za-z]:)?[^\s'"‘’:]+)['"’]?:\s*(?:Operation not permitted|Permission denied)/gi)) add(m[1]);
  if (out.length === 0) for (const p of bashPaths(cmd, cwd, LIST_BASH)) add(p);
  return out;
}

/** One comparable form: forward slashes, no trailing slash, Git Bash drive mapped. */
function norm(p) {
  let s = String(p).replace(/\\/g, '/');
  if (WIN) {
    const m = /^\/([a-zA-Z])(\/|$)/.exec(s); // Git Bash /c/... -> C:/...
    if (m) s = `${m[1].toUpperCase()}:/${s.slice(3)}`;
  }
  s = path.resolve(s).replace(/\\/g, '/');
  if (s.length > 1 && s.endsWith('/') && !/^[A-Za-z]:\/$/.test(s)) s = s.slice(0, -1);
  return WIN ? s.toLowerCase() : s;
}

function resolveFrom(base, p) {
  let s = String(p).trim().replace(/^["']|["']$/g, '');
  if (s === '~' || s.startsWith('~/') || s.startsWith('~\\')) s = path.join(os.homedir(), s.slice(1));
  else if (s.startsWith('$HOME/')) s = path.join(os.homedir(), s.slice(5));
  const abs = /^([A-Za-z]:[\\/]|\/)/.test(s) ? s : path.join(base, s);
  return norm(abs);
}

/** a covers b: same path, or b lies inside a. */
function covers(a, b) {
  return a === b || b.startsWith(a.endsWith('/') ? a : `${a}/`);
}

/** Paths a Bash search command looks at. Rough by design — record mode measures it. */
function bashPaths(cmd, cwd, which = SEARCH_BASH) {
  let base = cwd;
  const cd = /(?:^|[;&|]\s*)cd\s+("[^"]+"|'[^']+'|\S+)/.exec(cmd);
  if (cd) base = resolveFrom(cwd, cd[1]);
  const out = [];
  // Only the segments that actually search; `cd x && grep -r foo .` -> the grep part.
  for (const seg of segments(cmd)) {   // outside quotes only: `grep -E "a|b" dir` is one segment
    if (!which.test(seg)) continue;
    const toks = seg.match(/"[^"]*"|'[^']*'|\S+/g) || [];
    let pathish = 0;
    for (const t0 of toks) {
      const t = t0.replace(/^["']|["']$/g, '');
      if (t.startsWith('-')) {
        const m = /^-C(.+)$/.exec(t); // git -C<dir> written joined
        if (m) out.push(resolveFrom(base, m[1]));
        continue;
      }
      if (t === '.' || t === '..' || t.startsWith('~') || t.startsWith('$HOME/')
          || /^([A-Za-z]:[\\/]|\/|\.\.?[\\/])/.test(t)
          || /^[\w.-]+[\\/]/.test(t)) {
        out.push(resolveFrom(base, t)); pathish += 1;
      }
    }
    // A search with no path argument runs where the shell stands.
    if (pathish === 0) out.push(norm(base));
  }
  return out;
}

function stripQuoted(text) {
  return text
    .replace(/```[\s\S]*?```/g, ' ')
    .replace(/`[^`\n]*`/g, ' ')
    .replace(/„[^“”"\n]*[“”"]/g, ' ')
    .replace(/“[^”]*”/g, ' ')
    .replace(/"[^"\n]*"/g, ' ')
    .replace(/‹[^›]*›|«[^»]*»/g, ' ')
    .replace(/^\s*>.*$/gm, ' ');
}

function readTail(file) {
  const size = fs.statSync(file).size;
  const start = Math.max(0, size - TAIL_BYTES);
  const fd = fs.openSync(file, 'r');
  try {
    const buf = Buffer.alloc(size - start);
    fs.readSync(fd, buf, 0, buf.length, start);
    const lines = buf.toString('utf8').split('\n');
    if (start > 0) lines.shift();
    return lines;
  } finally {
    fs.closeSync(fd);
  }
}

/** Texts and searched paths of the running turn, plus cooldown state. */
function analyze(transcriptPath, cwd, unreadableRx) {
  const events = [];
  const listing = new Map();   // tool_use_id -> command of a Bash listing/search, until its result

  const questionAnswered = questionAnswers();   // the operator's question-tool answer ends the window too
  for (const line of readTail(transcriptPath)) {
    if (!line.trim()) continue;
    let d;
    try { d = JSON.parse(line); } catch (e) { continue; }
    if (isTurnEnd(d)) { events.push({ turnEnd: true }); continue; }
    const msg = d.message;
    if (!msg || !isTranscriptRecord(d)) continue;
    if (questionAnswered(d)) { events.push({ boundary: true, byAnswer: true }); continue; }
    if (msg.role === 'user' && typeof msg.content === 'string') {
      if (HOOK_ECHO.test(msg.content)) {
        if (OWN_ECHO.test(msg.content)) events.push({ gate: true });
        continue;
      }
      if (!isNotification(msg.content) && !isAgentOrigin(d)) events.push({ boundary: true });
      continue;
    }
    if (msg.role === 'user' && Array.isArray(msg.content)) {
      for (const b of msg.content) {
        if (!b || b.type !== 'tool_result' || !listing.has(b.tool_use_id)) continue;
        const text = resultText(b);
        if (unreadableRx && unreadableRx.test(text)) {
          events.push({ unreadable: unreadablePaths(text, listing.get(b.tool_use_id), cwd) });
        }
        listing.delete(b.tool_use_id);
      }
      continue;
    }
    if (msg.role !== 'assistant' || !Array.isArray(msg.content)) continue;
    for (const b of msg.content) {
      if (b.type === 'text' && b.text) { events.push({ text: b.text }); continue; }
      if (b.type !== 'tool_use' || !b.name) continue;
      const inp = b.input || {};
      if (isShell(b.name) && typeof inp.command === 'string' && LIST_BASH.test(inp.command)) {
        listing.set(b.id, inp.command);
      }
      if (b.name === 'Grep' || b.name === 'Glob') {
        events.push({ searched: [inp.path ? resolveFrom(cwd, inp.path) : norm(cwd)] });
      } else if (b.name === 'Read' && inp.file_path) {
        events.push({ searched: [resolveFrom(cwd, inp.file_path)] });
      } else if (isShell(b.name) && typeof inp.command === 'string' && SEARCH_BASH.test(inp.command)) {
        events.push({ searched: bashPaths(inp.command, cwd) });
      } else if (b.name === 'Agent' || b.name === 'Task') {
        events.push({ delegated: true });
      }
    }
  }

  // the absence claims and the reads that back them, both from the start of the turn (turnWindows); no turn start
  // in the tail = from the newest operator word, no boundary at all = the whole tail, as before
  const win = turnWindows(events);
  const start = Math.max(win.start < 0 ? win.words : win.start, 0);
  const texts = [];
  const searched = [];
  const unreadable = [];
  let delegated = 0;
  for (let i = start; i < events.length; i++) {
    if (events[i].text) texts.push(events[i].text);
    if (events[i].searched) searched.push(...events[i].searched);
    for (const p of events[i].unreadable || []) if (!unreadable.includes(p)) unreadable.push(p);
    if (events[i].delegated) delegated += 1;
  }

  let lastGate = -1;
  for (let i = events.length - 1; i >= 0; i--) {
    if (events[i].gate) { lastGate = i; break; }
  }
  let turnsSinceGate = Infinity;
  if (lastGate >= 0) {
    turnsSinceGate = 0;
    // an answer is no turn (turnWindows): it does not end the cooldown (Windows review of #676, probe F4)
    for (let i = lastGate + 1; i < events.length; i++) if (events[i].boundary && !events[i].byAnswer) turnsSinceGate++;
  }
  return { texts, searched, unreadable, delegated, quiet: turnsSinceGate < COOLDOWN_TURNS };
}

process.stdin.on('end', () => {
  let input = {};
  try { input = JSON.parse(data); } catch (e) { return allow(); }
  OWN_ECHO = ownEcho(input, OWN_ECHO);
  if (input.stop_hook_active) return allow();
  if (!input.transcript_path) return allow();

  const cwd = input.cwd || process.env.CLAUDE_PROJECT_DIR || process.cwd();
  let claims = [];
  let missing = [];
  let scoped = false;
  let seen;
  let cfg;
  let gone = [];
  let blind = [];
  try {
    cfg = loadConfig(cwd);
    seen = analyze(input.transcript_path, cwd, cfg.unreadable);
    // The roots half needs instance data; the unreadable half needs none (2026-11-06).
    if (cfg.roots.length === 0 && seen.unreadable.length === 0) return allow();
    const raw = seen.texts.join('\n');
    const clean = stripQuoted(raw);
    const found = (rx) => [...new Set((clean.match(rx) || [])
      .map((h) => h.toLowerCase().replace(/\s+/g, ' ').trim()))];
    claims = found(cfg.claim);
    // A path the instrument could not read backs no absence claim at all — not even "it is gone".
    if (seen.unreadable.length > 0) {
      gone = found(cfg.gone).filter((g) => !claims.includes(g));
      if (claims.length > 0 || gone.length > 0) blind = seen.unreadable;
    }
    if (claims.length === 0 && blind.length === 0) return allow();
    scoped = cfg.scope.test(raw); // the marker may sit in code formatting — read raw
    if (claims.length > 0) {
      missing = cfg.roots
        // on the root, on a parent of it, or inside it — a look into the root counts
        .filter((r) => !seen.searched.some((s) => covers(s, r.abs) || covers(r.abs, s)))
        .map((r) => r.label);
    }
  } catch (e) {
    return allow(); // transcript unreadable — never block because of that
  }

  // A visible scope marker narrows a search; it does not make an unreadable path readable.
  const rootsDue = missing.length > 0 && !scoped;
  const due = rootsDue || blind.length > 0;
  if (RECORD) {
    console.log(JSON.stringify({ record: [{
      claims: [...claims, ...gone].slice(0, 4), roots: cfg.roots.length, unsearched: missing,
      unreadable: blind, searches: seen.searched.length, delegated: seen.delegated, scoped,
      would_block: due && !seen.quiet,
    }] }));
    return allow();
  }
  if (!due || seen.quiet) return allow();

  const parts = [];
  if (blind.length > 0) {
    parts.push('ABSENCE-GATE — an absence claim rests on a path this turn could not read.',
      `Absence wording: ${[...claims, ...gone].slice(0, 3).join(' · ')}`,
      `Path not readable: ${blind.slice(0, 5).join(', ')}`,
      'The instrument could not read it (permission, privacy protection, or a shell glob that ' +
      'printed "no matches found") — that is no evidence of absence. Ask the operator, or use ' +
      'another source (the transcript, a log, a listing the operator runs), before saying it is gone.');
  }
  if (rootsDue) {
    parts.push('ABSENCE-GATE — an absence claim (documented nowhere / no way to do it) ' +
      'covers every source, but this turn searched only some of them.',
      `Absence wording: ${claims.slice(0, 3).join(' · ')}`,
      `Unsearched roots: ${missing.join(', ')}`,
      'Search those before saying it exists nowhere. A narrower search on purpose is ' +
      'fine when it is visible: add a line "⚙ scope: <what was searched, and why only ' +
      'that>" and re-issue.');
  }
  const reason = parts.join('\n');
  console.log(JSON.stringify(declare({ decision: 'block', reason }, input)));
  hookExit(0);
});

process.stdin.resume();
