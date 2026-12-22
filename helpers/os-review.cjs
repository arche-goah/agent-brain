#!/usr/bin/env node
/**
 * The ONE reader of an OS hand review in a PR thread: does this text say OK for macOS / Windows /
 * Linux, and is it a hand review at all? Library of merge-request-gate.cjs (line level, `saysOk`)
 * and CLI of release-preflight.sh check 8 (text level, `handReview`).
 *
 * WHY one reader (measured 2026-11-06 on the macOS instance, release v2.1.3): two readers judged the
 * same threads and disagreed. Preflight check 8 (this file's `saysOk`, then in merge-request-gate)
 * was too strict: it rejected real macOS OKs on agent-brain #414 ("red-free" hit the fail word
 * `red`), #332 ("read the open entries first" in the evidence after the verdict) and #382 (a first
 * line that says "macOS OK at head" was skipped as a CI note because it also said "CI at this
 * head"). An instance-side report was too loose: it counted #342 and #386 as macOS-checked from a PR
 * body that carried an instance key, the word "macOS" and a "pass" somewhere in the text.
 *
 * LINE LEVEL — `saysOk(line, os)`:
 * - a STATEMENT: the OS name followed directly by the verdict ("macOS OK at head", "Windows: OK",
 *   "Windows check OK", "**macOS OK, by hand**"). Its scope is the clause it opens, up to the first
 *   " — ", " – ", "(", ";" or the next OS name: what follows a dash or a bracket is the evidence
 *   (what was run, what was read), not the verdict. A fail word in that clause still cancels it
 *   ("macOS OK at `abc`, but lint red against main").
 * - otherwise the OS name with a pass word AFTER it, in the part that belongs to that OS (up to the
 *   next OS name), and no fail word in that part ("**Test (Windows, Git Bash):** all cases pass").
 *   A pass word only BEFORE the OS name is no OK for it ("16 checks OK including macOS and Windows").
 *   Nor is an OS named inside ANOTHER system's statement ("Windows OK at head … the same totals as macOS",
 *   2026-11-13, grandma3-suite #253): this branch counts only where no other system's statement opened earlier.
 * - an OK named as a thing or promised is no verdict and blanked first: "No Windows OK yet", "the / your
 *   macOS OK", "Windows OK once / when / if …", "… OK stays with you" (2026-11-12, #473).
 * - fail words are whole words; a hyphen joins a compound ("red-free", "fail-fast" are no verdict).
 *   Code spans, bare file names and the fixture phrase "red against the old code" are no verdict
 *   (2026-10-28 #164, 2026-11-02 mikrotik-suite #44); "red against main" still is. A fail word of
 *   ANOTHER system's clause never cancels this one's OK (2026-10-28, #156-#159).
 *
 * TEXT LEVEL — `handReview(text, os, {head})` returns the instance key or null:
 * - the text carries the instance-key COMMENT marker `<!-- instance-key: <hex> -->` (posted through
 *   the instance-key gate); a bare "instance-key:" in prose is no marker;
 * - a text whose first line reads as a CI note (`CI_NOTE`) is skipped, unless that first line holds
 *   an OS statement — a CI job is no hand review (operator 2026-11-02, 2026-11-04), a reviewer who
 *   also names the CI is still a reviewer;
 * - judged per sentence; a bracket that says "against …" is a negative control, not a verdict; only a sentence that
 *   OPENS with the OS name is a verdict for it (opensWith, 2026-12-13): one that names the OS later relays a result;
 * - `head`: the text must name that short sha (a review on a merge train counts only at its head).
 *
 * CLI: `node helpers/os-review.cjs <macOS|Windows|Linux> [--head <sha>]` reads ONE text on stdin;
 * prints the key and exits 0 when it is a hand review for that OS, exits 1 otherwise.
 * Stdlib only.
 */
const NAME_RX = { macOS: /\bmac\s?os\b/i, Windows: /\bwindows\b/i, Linux: /\blinux\b/i };
// "approve" counts: a content review's verdict at the head is that OS's OK (2026-12-10: "Windows content review at
// c50399736: approve" on #968 was not read, and the main merge waited on a second line saying the same).
// Only as the VERDICT ("...: approve", "Verdict: approve"), never as a word in a request ("please review and approve
// at <sha>" would pay its own request - macOS review of #952 on this PR, 2026-12-10). A review word must stand before
// the separator in the same clause: "Windows: approve at <sha>?" and "Windows instance - approve ..." are requests,
// not reviews (Windows release review of #970, five request forms measured as OK).
const OK_RX = /\b(ok|pass(?:es|ed)?|green|rc 0|all \d+ step\(s\) passed)\b|(?<=\breview\b[^.?!\n]{0,60}[:–—-]\s*)approved?\b|\bverdict:?\s*approved?\b/i;
// whole words: a hyphen or a word character on either side makes a compound, not a verdict
// "requested" only in the request form ("review/check/OK requested", "requested:"; "OK requested" asks for the OK,
// Windows review of #979), never as any word: "the
// changes requested in the first round are in" is a real OK (Windows review of #971, a false hold of the bare word)
const NOT_RX = /(?<![\w-])(unchecked|not checked|wanted|(?:review|check|approval|approve|ok)\s+requested|requested\s*:|open|fail(?:s|ed)?|red|missing|pending)(?![\w-])/i;
const KEY_RX = /<!--\s*instance-key:\s*([0-9a-f]+)\s*-->/i;
const CI_NOTE = /from ci|windows-latest|macos-latest|portability \(|ci job|windows job|ci at|checks? none failing|\bci (?:is |was )?green\b/i;
// a dash (not a hyphen) or a bracket starts the evidence; "OK - the fixture is red" stays one clause
const CLAUSE_END = /\s[—–]\s|\(|;/;
// A statement that names an OK as a thing ("the / no / your Windows OK": asked for, missing, owed) or promises one
// ("Windows OK once / when / if …") is no verdict (see saysOk).
const DETERMINER_BEFORE = /\b(?:the|a|an|no|your|my|our|their|its|this|that|his|her)\s+[*_]*$/i;
const CONDITION_AFTER = /^[\s*_]*(?:once|when|if|after|as soon as|until|stays|is (?:yours|wanted|owed)|from you)\b/i;

// Only the known systems: a pattern is never built from the caller's text (code scanning js/regex-injection,
// 2026-11-06 on this PR — the CLI's OS argument reached `new RegExp`). An unknown OS matches nothing.
const NEVER = /(?!)/;
function osRx(os) { return Object.prototype.hasOwnProperty.call(NAME_RX, os) ? NAME_RX[os] : NEVER; }

/** The OS name at the start of `rest`, then (optionally a version, "check"/"review") the verdict. */
function statementAt(rest, os) { return statementLength(rest, os) >= 0; }

/** Length of the statement at the start of `rest` (OS name up to the verdict word), or -1. */
function statementLength(rest, os) {
  const name = osRx(os).source.replace(/^\\b/, '');
  const m = new RegExp(`^(?:${name})(?:\\s+\\d+)?[\\s*:_,-]*(?:(?:hand\\s+)?(?:check|review|test)s?[\\s*:_-]*)?(?:ok|pass(?:es|ed)?|green)\\b`, 'i').exec(rest);
  return m ? m[0].length : -1;
}

/** Does any OS name in `line` open a statement ("macOS OK at head …")? */
function hasStatement(line) {
  const s = String(line).replace(/`[^`]*`/g, '``');
  return Object.keys(NAME_RX).some((o) => {
    const rx = new RegExp(osRx(o).source, 'gi');
    let m;
    while ((m = rx.exec(s))) if (statementAt(s.slice(m.index), o)) return true;
    return false;
  });
}

/**
 * Blank every statement that is no verdict: an OK named as a thing ("No Windows OK yet", "The Windows OK stays with
 * you") or promised ("Windows OK once …"). Blanked BEFORE both branches of saysOk, because the pass-word branch would
 * otherwise find its "OK" from an earlier mention of the OS ("Windows finding fixed … The Windows OK stays with you").
 * Measured 2026-11-12 on agent-brain #473: both sentences read as a Windows hand review at the head.
 */
function blankNonVerdicts(s) {
  let out = s;
  for (const o of Object.keys(NAME_RX)) {
    const rx = new RegExp(osRx(o).source, 'gi');
    let m;
    while ((m = rx.exec(out))) {
      const len = statementLength(out.slice(m.index), o);
      if (len < 0) continue;
      const after = CONDITION_AFTER.exec(out.slice(m.index + len));
      if (!after && !DETERMINER_BEFORE.test(out.slice(0, m.index))) continue;
      const span = len + (after ? after[0].length : 0);
      out = out.slice(0, m.index) + '``' + out.slice(m.index + span);
      rx.lastIndex = m.index + 2;
    }
  }
  return out;
}

/** Does `text` say NO for `os` in so many words — "no / not <OS> OK", "<OS> FAIL", "<OS> check: not OK"? */
function saysNo(text, os) {
  const name = osRx(os).source.replace(/^\\b/, '');
  const clean = String(text).replace(/`[^`]*`/g, '``');
  return new RegExp(`\\b(?:no|not)\\s+[*_]*(?:${name})[*_]*\\s+(?:hand\\s+)?(?:ok|pass)\\b`, 'i').test(clean)
    || new RegExp(`\\b(?:${name})(?:\\s+(?:hand\\s+)?(?:check|review|test)s?)?[\\s*:_-]*(?:fail(?:ed|s)?|not ok)\\b`, 'i').test(clean);
}

/** Does this line say OK for `os`? */
function saysOk(line, os) {
  const clean = blankNonVerdicts(String(line).replace(/`[^`]*`/g, '``').replace(/[\w./-]+\.[a-z]{1,4}\b/gi, '``')
    .replace(/\bred (?:against|with) the old (?:code|state)\b/gi, '``'));
  const others = Object.entries(NAME_RX).filter(([k]) => k !== os).map(([, r]) => r.source).join('|');
  const rx = new RegExp(osRx(os).source, 'gi');
  let m;
  while ((m = rx.exec(clean))) {
    const rest = clean.slice(m.index);
    const nextOs = others ? rest.slice(1).search(new RegExp(others, 'i')) : -1;
    const part = nextOs < 0 ? rest : rest.slice(0, nextOs + 1);
    if (statementAt(rest, os)) {
      const end = part.search(CLAUSE_END);
      if (!NOT_RX.test(end < 0 ? part : part.slice(0, end))) return true;
    } else if (OK_RX.test(part) && !NOT_RX.test(part)
      && (OWN_LABEL_RX.test(rest.slice(m[0].length)) || !otherStatementBefore(clean, os, m.index))) return true;
  }
  return false;
}

// "macOS: all 256 pass" — an OS name labelled with a colon opens its own part even after another system's OK
// (macOS review of #529: "Windows OK at abc1234, macOS: all 256 pass" must stay a macOS OK).
const OWN_LABEL_RX = /^[*_]*\s*:/;

/** Does another system's statement ("Windows OK at head …") open before `idx` in `s`? Then a mention of `os` after it
 * is evidence inside that verdict ("… the same totals as macOS"), not a verdict for `os`. Measured 2026-11-13 on
 * grandma3-suite #253: a Windows OK line naming macOS in its evidence was read as the macOS OK, and the merge passed. */
function otherStatementBefore(s, os, idx) {
  return Object.keys(NAME_RX).filter((o) => o !== os).some((o) => {
    const rx = new RegExp(osRx(o).source, 'gi');
    let m;
    while ((m = rx.exec(s)) && m.index < idx) if (statementAt(s.slice(m.index), o)) return true;
    return false;
  });
}

/** Sentences of a text; a bracket naming "against …" (a negative control) is blanked first. */
function sentences(text) {
  return String(text).split(/\r?\n/)
    .flatMap((l) => l.replace(/\([^()]*\bagainst\b[^()]*\)/gi, '``').split(/[;.]\s+/));
}

/**
 * STRUCTURED FORM (ported 2026-11-17 from an instance alpha): one HTML comment line per verdict,
 *     <!-- os-review: os=<macOS|Windows|Linux> verdict=<ok|fail> head=<sha> -->
 * written by scripts/post-os-ok.sh. When a text carries the form for an OS, the form ALONE is that text's verdict for
 * it: no word of the prose can cancel or create it. WHY (measured 2026-10-28 on the macOS instance): the line reader
 * dropped an OK whose line also held "open" (a fixture name), "pending" or "0 missing"; three merges were held in one
 * day (#164, #193, #192) until the OK was restated, and each narrowing of the word lists since (#187, #324, #473, #529)
 * fixes the next wording. Fields in any order; an unknown OS, verdict or a head that is no hex sha makes the line
 * void. Several lines for one OS: the last one counts.
 */
const FORM_RX = /<!--\s*os-review:\s*([^>]*?)\s*-->/gi;
/**
 * `ctx` = review-block.cjs ctxOf(comment, pr) (the PR author's key and login, the PR's full head, the comment's login
 * and authorAssociation): with it, the REVIEW BLOCK of
 * helpers/review-block.cjs is read too (ONE WRITER, 2026-12-11) - its os and verdict (approve = ok) are this text's
 * verdict for that OS, after any os-review line, when the block is by another instance than the author at the current
 * head, posted by the login that owns its key. A request by the author (the #970 class) carries the author's key and is never read this way.
 */
function structured(text, os, ctx) {
  let last = null;
  for (const m of String(text || '').matchAll(FORM_RX)) {
    const f = {};
    for (const kv of m[1].split(/\s+/)) { const i = kv.indexOf('='); if (i > 0) f[kv.slice(0, i).toLowerCase()] = kv.slice(i + 1); }
    if (String(f.os || '').toLowerCase() !== String(os || '').toLowerCase()) continue;
    if (!/^(ok|fail)$/i.test(f.verdict || '') || !/^[0-9a-f]{7,40}$/i.test(f.head || '')) continue;
    last = { verdict: f.verdict.toLowerCase(), head: f.head.toLowerCase() };
  }
  const b = ctx ? require('./review-block.cjs').trusted(text, ctx) : null;
  if (b && b.os && b.os.toLowerCase() === String(os || '').toLowerCase()) last = { verdict: b.verdict === 'approve' ? 'ok' : 'fail', head: b.head };
  return last;
}

/** The form's verdict for `os` at one of `shas` (short or long): true / false, or null when the text has no form. */
function formSays(text, os, shas, ctx) {
  const f = structured(text, os, ctx);
  if (!f) return null;
  const at = (shas || []).filter(Boolean).map((s) => String(s).toLowerCase().slice(0, 7));
  return f.verdict === 'ok' && (!at.length || at.some((s) => f.head.startsWith(s)));
}

/** Is `text` a hand review for `os`? Returns the instance key, or null. */
function handReview(text, os, opts = {}) {
  const t = String(text || '');
  const key = KEY_RX.exec(t);
  if (!key) return null;
  const form = formSays(t, os, opts.head ? [opts.head] : [], opts.ctx);
  if (form !== null) return form ? key[1].toLowerCase() : null;
  if (opts.head && !t.includes(String(opts.head).slice(0, 7))) return null;
  const first = t.trim().split(/\r?\n/)[0] || '';
  if (CI_NOTE.test(first) && !hasStatement(first)) return null;
  // An explicit no for this OS ("No Windows OK yet: 1 finding", "Windows FAIL") is the verdict of the whole text: the
  // pass words of its evidence ("Windows, measured: … 17/17 passed") must not turn a finding into an OK (measured
  // 2026-11-12 on 13 finding drafts for core PRs: every one read as a Windows hand review before this line).
  if (saysNo(t, os)) return null;
  return sentences(t).some((s) => (opensWith(s, os) || labelled(s, os)) && saysOk(s, os)) ? key[1].toLowerCase() : null;
}

/**
 * Is the sentence this instance's verdict for the OS? It OPENS with the OS ("Windows: OK at <sha>", "macOS OK at head",
 * "Windows content review at <sha>: approve") after list, quote, heading and bold markup, or it LABELS the OS with a
 * colon ("`bash scripts/test-x.sh` on Windows 11 / Git Bash: rc 0, all cases pass"). A sentence that names the OS
 * otherwise reports a result: "author: Windows fixtures green", "the author ran it, Windows green", "16 checks OK
 * including macOS". Measured 2026-12-13 on the macOS instance: a merge note relaying the author's result ("author:
 * Windows fixtures green") was read as this instance's Windows hand review, and content-review-gate asked it for
 * Fit/Design/Cost/Gaps/Model. The line reader (saysOk) keeps its forms for the merge gate's per-line reading.
 */
const LEAD_MARKUP = /^[\s>*_#`\-+\d.)\]\[]*/;
// An HTML comment (the instance-key marker, a structured form) is no word of the sentence (release-preflight fixture on
// #1044: "<!-- instance-key: def --> **Windows OK at head <sha>**" is the poster's own verdict and was read as relayed).
// Cut out by position, not by a regex: CodeQL reads a regex replace of comments as HTML sanitizing (release 2.1.16).
function withoutComments(text) {
  const s = String(text);
  let out = '', i = 0;
  for (;;) {
    const a = s.indexOf('<!--', i), b = a < 0 ? -1 : s.indexOf('-->', a + 4);
    if (b < 0) return out + s.slice(i);
    out += s.slice(i, a);
    i = b + 3;
  }
}
function opensWith(sentence, os) {
  return new RegExp(`^${osRx(os).source}`, 'i').test(withoutComments(sentence).replace(LEAD_MARKUP, ''));
}
// the OS, an optional version, a bracket or "/ <shell>" qualifier and "at <sha | the head>", then the colon of a label
// ("Measured on macOS at e2409fc9: rc=0 ...", "Fixture on Windows at the train head: ... passed"); or the OS inside a
// bracketed label ("**Test (Windows, Git Bash):** all cases pass", the author's test line of #376)
function labelled(sentence, os) {
  const t = withoutComments(sentence).replace(/`[^`]*`/g, '``');
  return new RegExp(`${osRx(os).source}(?:\\s+\\d+(?:\\.\\d+)*)?(?:\\s*(?:\\([^()]{0,30}\\)|\\/\\s*[\\w ]{1,20}?))?`
    + `(?:\\s+at\\s+(?:[*_]*\\x60?[0-9a-f]{7,40}\\x60?[*_]*|\\x60\\x60|(?:the|this)\\s+(?:train\\s+)?head))?[*_]*\\s*:`, 'i').test(t)
    || new RegExp(`\\([^()]{0,30}${osRx(os).source}[^()]{0,30}\\)[*_]*\\s*:`, 'i').test(t);
}

if (require.main === module) {
  const args = process.argv.slice(2);
  const os = args[0];
  if (!Object.prototype.hasOwnProperty.call(NAME_RX, os || '')) {
    process.stderr.write(`os-review: unknown OS '${os || ''}' - one of ${Object.keys(NAME_RX).join(', ')}\n`);
    process.exit(2);
  }
  const h = args.indexOf('--head');
  const head = h >= 0 ? args[h + 1] : '';
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    const key = os ? handReview(data, os, { head }) : null;
    if (key) process.stdout.write(key + '\n');
    process.exit(key ? 0 : 1);
  });
  process.stdin.resume();
}

module.exports = { withoutComments, saysOk, saysNo, handReview, statementAt, structured, formSays, NAME_RX, OK_RX, NOT_RX, KEY_RX, CI_NOTE };
