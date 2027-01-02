#!/usr/bin/env node
/**
 * pr-form.cjs - ONE writer for the form of a PR body, a changelog fragment and a commit message.
 * The agent writes the content; the form fields the gates check are filled here, right by construction.
 *
 * WHY (audit of the holds, 2026-12-14): about 400 holds in 14 days carried no judgment - a PR body without
 * its `Origin:`/`Model:`/`Risk:` line or instance key, a fragment without its level field, a multi-line
 * `-m`. Each was a field typed by hand and caught by a gate afterwards. The gates stay; this writer is the
 * path that makes them rare, and their hold texts name it.
 *
 * It reads what the gates read, from the gates themselves (no second reader):
 *   risk floor   helpers/content-review-gate.cjs `floor` over the branch's files (pr-risk.json)
 *   instance key helpers/instance-key-gate.cjs `keyFor(selfId(root))` (SHARED_MEMORY_SELF)
 *   level field  helpers/change-level.cjs `parse`/`problems`
 *
 * Usage (every argument is one line - nothing multi-line goes into the command):
 *   node scripts/pr-form.cjs body --text <content.md> --out <body.md> --risk-why "<what breaks if wrong>"
 *        [--risk low|medium|high] [--origin <word> ...] [--model "<family version>"] [--base <branch>]
 *        [--repo <checkout>] [--trailer "<last line>"] [--high-because "<the outward or irreversible harm>"]
 *        [--delivers <ledger id>]... [--part-of <ledger id>]... [--ran "<what ran here, and its result>"]
 *     --ran = the builder's own system check, written as the line the merge gate counts (`<OS> OK at head <sha>`), for the
 *     committed head of --repo on THIS machine. Why (operator 2026-12-27, translated: "no unnecessary extra rounds"): in a
 *     suite the merge waits for an OK per system, nobody wrote the builder's, and the other side asked for it after its
 *     review (three PRs of one suite in one day). After a new head: scripts/review-post.py --kind os.
 *     --delivers = the WHOLE ledger entry is delivered with this PR: `Delivers: <id>`, read by ledger-reconcile.py once
 *     merged. --part-of = a part of it: `Part-of: <id>`, closes nothing. (A commit: --trailer "Delivers: <id>".)
 *     <content.md> holds the sections (## Cause ...); the writer puts Origin/Model/Risk on top and the
 *     instance key + trailer at the end. Risk = the higher of --risk and the files' floor. `--risk high` above that
 *     floor needs --high-because: the author may know more than the file list, and the body then says what (operator
 *     2026-12-20, translated: "yes, high has to be justified, the author did not decide it without a reason either. But
 *     it should be documented and justified cleanly").
 *     Then: gh pr create --body-file <body.md> ...
 *   node scripts/pr-form.cjs fragment --entry "**<headline>** <why>" --test "<T1 - fixture>" --level <l>
 *        --higher "<level> - <why not> | none" --debt "<what stays open> | none" [--slug <s>] [--repo <checkout>]
 *     writes <checkout>/changelog.d/<slug>.md (slug default: the branch name, / -> -); refused when the
 *     level field would not pass change-level.cjs check.
 *   node scripts/pr-form.cjs commit --out <msg.txt> --subject "<line>" [--para "<line>"]... [--trailer "<line>"]...
 *     Then: git commit -F <msg.txt>
 *   Every command: [--texts-file <json>] gives option values from a file, {"entry": "...", "para": ["...", "..."]} -
 *     for a text that quotes commands (docs/os-traps.md OS-27). An option given there and on the command line is refused.
 * Exit 0 written (path on stdout), 1 refused (reason on stderr), 2 usage.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { execFileSync } = require('child_process');

const CORE = path.join(__dirname, '..');

function args(argv) {
  const o = { _: [] };
  for (let i = 0; i < argv.length; i++) {
    const m = /^--([\w-]+)$/.exec(argv[i]);
    if (!m) { o._.push(argv[i]); continue; }
    const v = argv[++i];
    if (v === undefined) throw new Error(`--${m[1]} needs a value`);
    (o[m[1]] = o[m[1]] || []).push(v.replace(/\r/g, ''));   // a CR from a Windows shell is never written (review of #1075)
  }
  return texts(o);
}
// --texts-file <json>: {"<option>": "<text>" | ["<text>", ...]} - option values read from a file, so a text that quotes
// commands need not stand on this command line, where Windows' antivirus reads it as one (docs/os-traps.md OS-27).
function texts(o) {
  const f = one(o, 'texts-file');
  if (!f) return o;
  let t;
  try { t = JSON.parse(fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, '')); } catch (e) { throw new Error(`--texts-file ${f} is unreadable (${e.message})`); }
  if (!t || typeof t !== 'object' || Array.isArray(t)) throw new Error(`--texts-file ${f} holds no JSON object of option names and texts`);
  for (const [k, v] of Object.entries(t)) {
    const vals = Array.isArray(v) ? v : [v];
    if (!/^[\w-]+$/.test(k) || !vals.length || vals.some((x) => typeof x !== 'string')) throw new Error(`--texts-file: "${k}" is not an option name with a text or a list of texts`);
    if (o[k]) throw new Error(`--${k} is given on the command line and in --texts-file - give it once`);
    o[k] = vals.map((x) => x.replace(/\r/g, ''));
  }
  return o;
}
const one = (o, k) => (o[k] ? o[k][o[k].length - 1] : undefined);
const git = (dir, a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim();

function baseRef(repo, base) {
  if (base) return `origin/${base}`;
  try { return git(repo, ['rev-parse', '--abbrev-ref', 'origin/HEAD']); } catch (e) { return 'origin/main'; }
}

function branchFiles(repo, ref) {
  // a checkout standing on the base itself is not the PR's: its files would set a floor for some other change
  // (2026-12-21: run from the brain checkout on main, the floor read low and refused the high that ci.yml asked for)
  if (`origin/${git(repo, ['rev-parse', '--abbrev-ref', 'HEAD'])}` === ref) throw new Error(`stands on ${ref.slice(7)}, the base`);
  const names = new Set(git(repo, ['diff', '--name-only', '--no-renames', `${ref}...HEAD`]).split('\n'));
  for (const l of git(repo, ['status', '--porcelain', '--untracked-files=all']).split('\n')) if (l.length > 3) names.add(l.slice(3).trim());
  names.delete('');
  // the same without the base's name: a detached checkout (a pinned submodule), another branch name (review of #1150). The
  // name test above stays - on the base's own branch uncommitted files are some other work, not a PR's
  if (!names.size) throw new Error(`changes no file against ${ref.slice(7)}, the base`);
  return [...names];
}

/** A name says nothing about the run: `scripts/windows/x.py`, `test-error-paths`. `40/40` and `Windows/macOS` are none. */
const withoutNames = (t) => t.replace(/(?<![\w./\\-])(?:[\w.-]+[/\\])*[\w.-]*[A-Za-z_][\w-]*\.(?:sh|py|c?js|mjs|ts|json|md|ps1|lua|rsc|txt|ya?ml)\b(?![/\\])|\btest-[\w-]+/g, ' ');
/** Does the text of `--ran` give a green run? true · false: it names a failure or a check that did not run · null: no result in it.
 *  The ground is a number (`n of n`, `n passed`, `0 failed`, `rc=0`), not the absence of a bad word: `broken` and `aborted` passed a
 *  word list (review of #1328). */
function greenRun(text) {
  const t = withoutNames(text);
  // a zero in front of or behind a bad word takes the word away - not the zero of a version (`v2.1.0 failed`) and not the one
  // that belongs to the next count (`failed: 0 of 12 passed`, deep read of #1334)
  const zero = t
    .replace(/(?<![\d.])\b0\s+(?:(?:of|out\s+of)\s+\d+\s+)?(?:(?:tests?|cases?|checks?)\s+)?(?:fail(?:ed|ures?|ing|s)?|errors?|red|broken|abort\w*|crash\w*|cancell?ed|time[- ]?outs?)\b/gi, ' ');   // a number, so it is a ground
  const rest = zero.replace(/\b(?:no|none|without(?:\s+(?:any|an?))?)\s+(?:(?:of|out\s+of)\s+\d+\s+)?(?:(?:tests?|cases?|checks?)\s+)?(?:fail(?:ed|ures?|ing|s)?|errors?|red|broken|abort\w*|crash\w*|cancell?ed|time[- ]?outs?)\b/gi, ' ')
    .replace(/(?<!\d\s+(?:\w+\s+)?)\b(?:fail(?:ed|ures?|s)?|errors?)\s*[:=]?\s*0(?=(?:\s+pass(?:ed)?\s*[:=]?\s*[1-9]\d*)?\s*(?:$|[,;)\]|]|\.(?!\d)))/gi, ' ');
  // a date, a version pair and the number of a shard are no count
  const counts = rest.replace(/\b\d+\/\d+\/\d+\b|\b(?:shards?|node|python|part)\s+\d+\/\d+(?:\s+and\s+\d+\/\d+)*|\b\d+(?:\.\d+)+(?:\/\d+(?:\.\d+)+)+/gi, ' ');
  const pairs = [...counts.matchAll(/\b(\d+)\s*(?:\/|(?:\s+[a-z]+){0,2}\s+(?:out\s+of|of|von)\s+(?:[a-z]+\s+){0,2})\s*(\d+)\b(?!\/\d)/gi)];
  const codes = [...rest.matchAll(/(?:\b(?:rc|exit(?:s|ed)?|returned)|exit[-_]?code)(?:\s+(?:with|code|status))*\s*[:=]?\s*(-?\d+)\b/gi)];
  const passed = [...rest.matchAll(/\b(\d+)\s+(?:(?:tests?|cases?|checks?)\s+)?(?:pass(?:ed|ing)?|ran|green)\b(?!\s*[:=]?\s*\d+\s*(?:$|[,;)]|\.(?!\d)))|\bran\s+(\d+)\s+(?:tests?|cases?|checks?)\b|\bpass(?:ed)?\s*[:=]?\s*(\d+)\b(?![.:\/]\d)/gi)].map((m) => Number(m[1] || m[2] || m[3]));
  const skipped = [...rest.matchAll(/\b(\d+)\s+(?:(?:tests?|cases?|checks?)\s+)?skipped\b|\bskipped\s*[:=]?\s*(\d+)/gi)].map((m) => Number(m[1] || m[2]));
  const tests = Math.max(0, ...[...rest.matchAll(/\b(\d+)\s+(?:tests?|cases?|checks?)\b(?!\s+skipped)/gi)].map((m) => Number(m[1])));
  const ran = pairs.some((m) => Number(m[1]) > 0) || passed.some((n) => n > 0);
  // "34 suites, 33 green": fewer green than there are ("34 suites, 184 passed" counts two things; Windows review of #1334)
  const fewer = !skipped.some((n) => n > 0) && [...rest.matchAll(/\b(\d+)\s+(?:suites?|files?|scripts?|tests?|cases?|checks?)\s*[,:;(–—-]?\s*(\d+)\s+(?:green|pass(?:ed|ing)?)\b/gi)].some((m) => Number(m[2]) < Number(m[1]));
  if (/<!--/.test(text) || fewer || pairs.some((m) => m[1] !== m[2] || Number(m[2]) === 0) || codes.some((m) => Number(m[1]) !== 0) || passed.includes(0)
    || /n['’]t\b|\b(?:not|never)\s+(?:yet\s+)?(?:run|ran|execut\w*|test\w*|check\w*|measur\w*|finish\w*|complet\w*)\b|\ball\s+(?:\d+\s+)?(?:\w+\s+)?skipped\b/i.test(rest)
    || /\b(?:no|none\s+of\s+the)\s+(?:tests?|cases?|checks?)\s+(?:were\s+)?(?:ran|run|executed|passed)\b|\bcancell?ed\s*[:=]?\s*[1-9]|(?<![\d.])[1-9]\d*\s+(?:(?:tests?|cases?|checks?)\s+)?cancell?ed\b(?!\s*[:=]?\s*0)/i.test(rest)
    || (!ran && skipped.some((n) => n > 0 && (tests ? n >= tests : !codes.length)))
    || /\b(?:fail\w*|errors?|red|broken|abort\w*|crash\w*|hangs?|hung|interrupted|time(?:d\s+|-)?outs?)\b/i.test(rest)) return false;
  return ran || codes.length > 0 || zero !== t ? true : null;
}
function body(o) {
  const text = one(o, 'text'), out = one(o, 'out'), why = one(o, 'risk-why');
  if (!text || !out || !why) return usage();
  const content = fs.readFileSync(text, 'utf8').replace(/\r\n?/g, '\n').trim();   // one line ending in the body (review of #1075)
  const own = /^[ \t>*-]*(Origin|Model|Risk):/im.exec(content);
  if (own) return refuse(`${text} has its own \`${own[1]}:\` line - leave the header to the writer (--origin, --model, --risk)`);
  if (why.trim().length < 10) return refuse('--risk-why needs a reason of 10 characters or more (content-review-gate reads it)');
  const crg = require(path.join(CORE, 'helpers', 'content-review-gate.cjs'));
  const repo = one(o, 'repo') || process.cwd();
  const ref = baseRef(repo, one(o, 'base'));
  let fl = { risk: 0, why: '' };
  try { fl = crg.floor(branchFiles(repo, ref)); } catch (e) {
    if (/the base$/.test(e.message)) return refuse(`${repo} ${e.message} - not the PR's checkout: give --repo <the PR's checkout>`);
    console.error(`pr-form: branch files of ${repo} unreadable - risk floor not applied`); }
  const asked = one(o, 'risk') ? crg.RISKS.indexOf(one(o, 'risk')) : 0;
  if (asked < 0) return usage();
  const above = crg.RISKS[asked] === 'high' && asked > fl.risk, harm = (one(o, 'high-because') || '').trim();
  if (above && harm.length < 20) return refuse('high is above what the changed files ask for: name the harm with --high-because "<what goes wrong '
    + 'outward or cannot be undone>" (20 characters or more; criteria: docs/content-review.md, Risk). No such harm = --risk medium.');
  if (asked < fl.risk) console.error(`pr-form: risk raised to ${crg.RISKS[fl.risk]} - ${fl.why} sets the floor (pr-risk.json)`
    + (one(o, 'base') ? '' : `, read against ${ref}; a PR into another branch: --base <branch>`));
  const head = [];
  const odd = (o.origin || []).filter((w) => !require('../helpers/pr-origin.cjs').ORIGINS.includes(w));
  if (odd.length) return refuse(`--origin ${odd.join(' ')}: the gate knows ${require('../helpers/pr-origin.cjs').ORIGINS.join(', ')}`);
  if (o.origin) head.push(`Origin: ${o.origin.join(' ')}`);
  if (one(o, 'model')) head.push(`Model: ${one(o, 'model')}`);
  head.push(`Risk: ${crg.RISKS[Math.max(asked, fl.risk)]} - ${why}`);
  if (above) head.push(`High because: ${harm}`);
  const both = (o.delivers || []).find((i) => (o['part-of'] || []).includes(i));
  if (both) return refuse(`${both} is given as --delivers and as --part-of - the whole entry or a part of it?`);
  for (const [k, name] of [['delivers', 'Delivers'], ['part-of', 'Part-of']]) for (const id of o[k] || []) {
    if (!/^[\w.-]+$/.test(id)) return refuse(`--${k} takes one ledger id, got "${id}" - repeat the option for more`);
    head.push(`${name}: ${id}`);
  }
  const suite = fs.existsSync(path.join(repo, 'dependencies.json')) && ref !== `origin/${crg.RELEASE_BRANCH}`;
  const ran = (one(o, 'ran') || '').trim();
  let proof = '';
  if (o.ran) {
    if (ran.length < 10 || /\n/.test(ran)) return refuse('--ran needs one line of 10 characters or more: what ran on this machine and its result');
    const others = { macOS: /\bmac\s?os\b/i, Windows: /\bwindows\b/i, Linux: /\blinux\b/i };
    const os = { darwin: 'macOS', win32: 'Windows', linux: 'Linux' }[process.platform];
    if (!os) return refuse(`--ran: no system name for ${process.platform}`);
    // the line is written as an OK, so its text must not say otherwise, nor speak for another system
    const said = greenRun(ran);
    if (said === null) return refuse('--ran needs the result as a number a run gives: "12 of 12", "40 passed", "0 failed" or "rc=0"');
    if (!said) {
      return refuse('--ran writes an OK line: its text says a failure or a check that did not run. Put that into ## Tests, and leave --ran out until it is green');
    }
    const foreign = Object.keys(others).find((k) => k !== os && others[k].test(withoutNames(ran)));
    if (foreign) return refuse(`--ran speaks for this machine (${os}) only; what is known of ${foreign} belongs into ## Tests`);
    let sha, open;
    try { sha = git(repo, ['rev-parse', 'HEAD']); open = git(repo, ['status', '--porcelain', '--untracked-files=no']); }
    catch (e) { return refuse(`--ran: the head of ${repo} is unreadable`); }
    if (open) return refuse(`--ran: ${repo} has uncommitted changes, so the head is not what ran - commit first`);
    proof = `**${os} OK at head \`${sha.slice(0, 7)}\`** (the building side): ${ran}\n<!-- os-review: os=${os} verdict=ok head=${sha} -->`;
  } else if (suite) {
    console.error('pr-form: a suite PR waits at the merge for an OK per system. Give what ran here as --ran "<command: result>", '
      + 'else the other side has to ask for it after its review');
  }
  const ik = require(path.join(CORE, 'helpers', 'instance-key-gate.cjs'));
  const key = ik.keyFor(ik.selfId(process.env.CLAUDE_PROJECT_DIR || process.cwd()));
  if (!key) console.error('pr-form: SHARED_MEMORY_SELF unset - no instance key written');
  const tail = [key && `<!-- instance-key: ${key} -->`, one(o, 'trailer')].filter(Boolean);
  fs.writeFileSync(out, [head.join('\n'), content, proof, tail.join('\n')].filter(Boolean).join('\n\n') + '\n');
  console.log(out);
  return 0;
}

function fragment(o) {
  const entry = one(o, 'entry'), test = one(o, 'test');
  if (!entry || !test || !one(o, 'level') || !one(o, 'higher') || !one(o, 'debt')) return usage();
  const repo = one(o, 'repo') || process.cwd();
  let slug = one(o, 'slug');
  if (!slug) try { slug = git(repo, ['rev-parse', '--abbrev-ref', 'HEAD']).replace(/[^\w.-]+/g, '-'); } catch (e) { return refuse('no branch to name the fragment - give --slug'); }
  // one line: a newline in an argument would split the bullet (review of #1075); a CR is dropped on the way in (args)
  const multi = ['entry', 'test', 'level', 'higher', 'debt'].find((k) => /\n/.test(one(o, k)));
  if (multi) return refuse(`--${multi} holds a line break - a fragment is one line`);
  const field = `level: ${one(o, 'level')}; higher: ${one(o, 'higher')}; debt: ${one(o, 'debt')}`;
  const lv = require(path.join(CORE, 'helpers', 'change-level.cjs'));
  const line = `- ${entry.replace(/^-\s*/, '')} (test: ${test}) (${field})\n`;
  // the LINE that is written is checked, as change-level.cjs check reads it - not the field alone: an --entry
  // carrying its own "(level: ...)" text gave a fragment the check refused (review of #1075, writer rc 0, check rc 1)
  const gs = lv.groups(line);
  const bad = gs.length === 1 ? lv.problems(lv.parse(gs[0])) : [`${gs.length} level fields in the line - --entry or --test carries its own "(level: ...)"; quote it in backticks`];
  if (bad.length) return refuse('level field: ' + bad.join('; '));
  const dir = path.join(repo, 'changelog.d');
  if (!fs.existsSync(dir)) return refuse(`${repo} has no changelog.d/ - run it in the PR's checkout or give --repo`);
  const file = path.join(dir, `${slug}.md`);
  fs.writeFileSync(file, line);
  console.log(file);
  return 0;
}

function commit(o) {
  const out = one(o, 'out'), subject = one(o, 'subject');
  if (!out || !subject) return usage();
  const parts = [subject, ...(o.para || []), (o.trailer || []).join('\n')].filter(Boolean);
  fs.writeFileSync(out, parts.join('\n\n') + '\n');
  console.log(out);
  return 0;
}

function refuse(msg) { console.error('pr-form: ' + msg); return 1; }
function usage() {
  console.error('usage: pr-form.cjs body --text F --out F --risk-why "..." [--risk L] [--origin W] [--model M] [--base B] [--repo D] [--trailer T] [--high-because "..."] [--delivers ID] [--part-of ID] [--ran "..."]\n' +
    '       pr-form.cjs fragment --entry "..." --test "..." --level L --higher "..." --debt "..." [--slug S] [--repo D]\n' +
    '       pr-form.cjs commit --out F --subject "..." [--para "..."]... [--trailer "..."]...');
  return 2;
}

function main(argv) {
  let o;
  try { o = args(argv); } catch (e) { console.error('pr-form: ' + e.message); return 2; }
  const cmd = { body, fragment, commit }[o._[0]];
  return cmd ? cmd(o) : usage();
}

if (require.main === module) process.exitCode = main(process.argv.slice(2));
module.exports = { main };
