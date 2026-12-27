#!/usr/bin/env node
/**
 * The ONE reader of the review block - the machine-readable line scripts/review-post.py writes into every review
 * comment, read by content-review-gate.cjs, os-review.cjs and merge-request-gate.cjs:
 *
 *     <!-- review: kind=<content|os|content+os|release|deep> verdict=<approve|changes-requested> head=<40 hex>
 *                  model=<id> os=<macOS|Windows|Linux|-> findings=<n blocking open> members=<n:a,n:c,...|-> -->
 *
 * (one line). WHY (operator order 2026-12-11, translated: "the form of a review must not block all the time; often a
 * full content review and OK was there, the comment was not in exactly the required form, and everything blocked - a
 * safe way that opens no hole but works reliably"). Measured that night by the Windows instance: three clean reviews
 * held by prose readers (a PR number read as a finding count, "our two findings" read as open, a Cost line under 25
 * characters) and two holes (#970: request forms read as an OS OK; #979: "OK requested" read as an OK). Every narrowing
 * of a prose word list fixed the next wording; a field the writer checked at write time needs no wording at all.
 *
 * parse(text): the block of a text, or null. It counts only when it is the ONE review block of the text, stands on a
 * line of its own outside a code fence, the next non-blank line is the text's ONE `<!-- instance-key: <hex> -->`
 * line, and every field is present once and well formed. Two blocks, an unknown or a repeated field, a short head, an
 * approve with blocking findings, an os field that does not fit the kind, or members on a non-release kind: unread
 * (null), never "the first one wins".
 * trusted(text, ctx) / trustedIn(comment, pr): the block only when its key differs from the PR author's key (both
 * known), its head IS the PR's current head (40 hex, compared whole), AND the comment's GitHub login owns that key in
 * the parties registry (see registry() below). Anything else is read by the old prose path.
 * deepIn(comment, pr): a `deep` block - the building side's own deep read of a high-risk PR, by a fresh agent. The one kind
 * the author's key may post; it counts for merge-request-gate.cjs `deepOpen` alone, never as another side's review.
 * cutoff() / proseCounts(comment): `review_block_from` in pr-risk.json (null = both paths open). From that date on a
 * prose review only HOLDS (a negative verdict, a finding) and no longer counts as an OK; readers apply it.
 *
 * CLI (for the python writer, so the label rules have one source): `node helpers/review-block.cjs parse` reads a text
 * on stdin and prints the block as JSON (or `null`); `node helpers/review-block.cjs labels <kind>` reads a text on
 * stdin and prints the content labels content-review-gate.cjs `missing()` does not count, as a JSON list.
 * Stdlib only. Fixtures: scripts/test-review-block.sh, scripts/test-review-post.sh.
 */
const fs = require('fs');
const path = require('path');

const KINDS = ['content', 'os', 'content+os', 'release', 'deep'];
/** The kinds that are a content review (the four lines checked by the writer). */
const CONTENT_KINDS = ['content', 'content+os', 'release'];
/** The kinds whose four content lines the writer asks for. */
const LABEL_KINDS = [...CONTENT_KINDS, 'deep'];
const OSES = ['macOS', 'Windows', 'Linux'];
const FIELDS = ['kind', 'verdict', 'head', 'model', 'os', 'findings', 'members'];
const BLOCK_RX = /<!--\s*review:([^>]*?)-->/gi;
const BLOCK_LINE_RX = /^\s*<!--\s*review:([^>]*?)-->\s*$/i;
const KEY_ANY_RX = /<!--\s*instance-key:\s*[0-9a-f]{6,}\s*-->/gi;
const KEY_LINE_RX = /^\s*<!--\s*instance-key:\s*([0-9a-f]{6,})\s*-->\s*$/i;
const KEY_RX = /<!--\s*instance-key:\s*([0-9a-f]{6,})\s*-->/i;

/** The fields of a block's inside, or null when one is unknown, repeated or has no value. */
function fields(inside) {
  const f = {};
  for (const kv of String(inside).trim().split(/\s+/)) {
    const i = kv.indexOf('=');
    if (i <= 0) return null;
    const k = kv.slice(0, i).toLowerCase();
    if (!FIELDS.includes(k) || k in f || i === kv.length - 1) return null;
    f[k] = kv.slice(i + 1);
  }
  return FIELDS.every((k) => k in f) ? f : null;
}

/** The members field as { <n>: 'a'|'c' }, null for '-', undefined when malformed. */
function members(v) {
  if (v === '-') return null;
  const out = {};
  for (const m of v.split(',')) {
    const x = /^(\d+):([ac])$/.exec(m);
    if (!x || x[1] in out) return undefined;
    out[x[1]] = x[2];
  }
  return Object.keys(out).length ? out : undefined;
}

/** The text a reader sees as review prose: fenced lines and inline code spans dropped. A review that QUOTES the block
 *  form in backticks or a fence explains it; it does not post a second block (release review 2.1.14, #984: such a review
 *  lost its block and fell back to prose). Only the copies left here are counted - and the one that counts is still
 *  found by the line walk in parse(), outside every fence. */
function visible(t) {
  let fence = null;
  const out = [];
  for (const l of t.split(/\r?\n/)) {
    if (fence) {
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(l);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) fence = null;
      continue;
    }
    const o = /^\s*(`{3,}|~{3,})/.exec(l);
    if (o) { fence = o[1]; continue; }
    out.push(l.replace(/(`+)[^`]*?\1/g, ''));
  }
  return out.join('\n');
}

function parse(text) {
  const t = String(text || '');
  const v = visible(t);
  if ((v.match(BLOCK_RX) || []).length !== 1 || (v.match(KEY_ANY_RX) || []).length !== 1) return null;
  const lines = t.split(/\r?\n/);
  let fence = null, at = -1;
  for (let i = 0; i < lines.length; i++) {
    const l = lines[i];
    if (fence) {
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(l);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) fence = null;
      continue;
    }
    const o = /^\s*(`{3,}|~{3,})/.exec(l);
    if (o) { fence = o[1]; continue; }
    if (BLOCK_LINE_RX.test(l)) { at = i; break; }
  }
  if (at < 0) return null;
  let j = at + 1;
  while (j < lines.length && !lines[j].trim()) j++;
  const key = j < lines.length ? KEY_LINE_RX.exec(lines[j]) : null;
  if (!key) return null;
  const f = fields(BLOCK_LINE_RX.exec(lines[at])[1]);
  if (!f) return null;
  const kind = f.kind.toLowerCase(), verdict = f.verdict.toLowerCase(), head = f.head.toLowerCase();
  if (!KINDS.includes(kind) || !['approve', 'changes-requested'].includes(verdict)) return null;
  if (!/^[0-9a-f]{40}$/.test(head) || !/^[a-z0-9][\w.-]*$/i.test(f.model) || !/^\d+$/.test(f.findings)) return null;
  const os = f.os === '-' ? null : OSES.find((o) => o.toLowerCase() === f.os.toLowerCase());
  if (os === undefined || (kind.includes('os') !== !!os)) return null;
  const m = members(f.members);
  if (m === undefined || ((kind === 'release') !== !!m)) return null;
  const findings = Number(f.findings);
  if (verdict === 'approve' && (findings > 0 || (m && Object.values(m).includes('c')))) return null;
  return { kind, verdict, head, model: f.model, os, findings, members: m, key: key[1].toLowerCase() };
}

/** The PR author's instance key (the first key in the PR body), '' when it has none. */
const authorKey = (body) => ((KEY_RX.exec(String(body || '')) || [])[1] || '').toLowerCase();

/**
 * WHO POSTED IT (Windows review of #984, 2026-12-11): the key in a comment is a string anyone can type - on a public
 * repo any account could post a block with another instance's public key. So a block is bound to the comment's
 * GitHub author: the login must be a party of the shared memory's parties.json (`people.<p>.github`) and the block's key
 * one of THAT login's instance keys (`devices` + `legacy_ids`, key = sha256("instance-key:" + id)[:10], the
 * instance-key-gate's keyFor). Two machines of one person post under one login with two keys - both are that login's.
 * The registry path is the one the other helpers use ($SHARED_MEMORY_REPO, else ~/Projects/brain-shared-memory).
 * Registry unreadable (a fresh brain, CI): a floor - the comment's authorAssociation is OWNER, MEMBER or COLLABORATOR
 * and its login is not the PR author's; said once on stderr.
 * WHICH MACHINE (Windows review of #984 at f678beb4): an `os=X` block counts only when the device behind its key runs X
 * (`devices.<id>.os`, or a bare string there; case aside). A legacy id has no OS, so its key carries no OS verdict; nor
 * does a device whose OS is unknown. On the floor path no OS can be bound - said on stderr.
 */
let REG;   // undefined = not read yet; null = unreadable; else { <login>: Map<key, os|null> }
function registry() {
  if (REG !== undefined) return REG;
  const repo = process.env.SHARED_MEMORY_REPO || path.join(require('os').homedir(), 'Projects', 'brain-shared-memory');
  const { keyFor } = require('./instance-key-gate.cjs');
  try {
    const d = JSON.parse(fs.readFileSync(path.join(repo, 'parties.json'), 'utf8'));
    REG = {};
    for (const p of Object.values((d && d.people) || {})) {
      if (!p || typeof p !== 'object') continue;
      const osOf = (d) => { const o = typeof d === 'string' ? d : d && d.os; return typeof o === 'string' && o ? o.toLowerCase() : null; };
      const ids = [...Object.entries(p.devices || {}).map(([id, d]) => [id, osOf(d)]),
        ...(Array.isArray(p.legacy_ids) ? p.legacy_ids : []).map((id) => [id, null])];
      for (const login of [].concat(p.github || [])) {
        const map = REG[String(login).toLowerCase()] = REG[String(login).toLowerCase()] || new Map();
        for (const [id, os] of ids) {
          const k = keyFor(String(id).trim().toLowerCase());
          if (!map.has(k) || map.get(k) === null) map.set(k, os);   // a device entry beats a legacy id of the same name
        }
      }
    }
  } catch (e) {
    REG = null;  // CHECK-OK: no registry = the authorAssociation floor below, said on stderr; never "trusted by default"
    console.error('review-block: parties.json of the shared memory unreadable - a review block counts only from an '
      + 'OWNER/MEMBER/COLLABORATOR login other than the PR author\'s, and the OS of its os= field is not checked');
  }
  return REG;
}

/** ctx = { author (the PR author's key), authorLogin, head, login (the comment's), association (its authorAssociation) }. */
function trusted(text, ctx) {
  const b = parse(text);
  if (!b || !ctx) return null;
  const author = String(ctx.author || '').toLowerCase();
  const head = String(ctx.head || '').toLowerCase();
  const login = String(ctx.login || '').toLowerCase();
  if (!author || b.key === author || !login) return null;
  if (!/^[0-9a-f]{40}$/.test(head) || b.head !== head) return null;
  const reg = registry();
  if (reg) {
    if (!reg[login] || !reg[login].has(b.key)) return null;
    // an OS verdict only from a machine of that OS
    return !b.os || reg[login].get(b.key) === b.os.toLowerCase() ? b : null;
  }
  const prLogin = String(ctx.authorLogin || '').toLowerCase();
  const member = ['OWNER', 'MEMBER', 'COLLABORATOR'].includes(String(ctx.association || '').toUpperCase());
  return member && prLogin && login !== prLogin ? b : null;
}
/** The trust context of comment `c` (gh JSON: body, author.login, authorAssociation) in PR `pr` (body, author, headRefOid). */
const ctxOf = (c, pr) => ({ author: authorKey(pr && pr.body), authorLogin: pr && pr.author && pr.author.login,
  head: pr && pr.headRefOid, login: c && c.author && c.author.login, association: c && c.authorAssociation });
/** trusted() for a comment object of a PR object. */
const trustedIn = (c, pr) => trusted(String((c && c.body) || ''), ctxOf(c, pr));

/** Do two instance keys belong to one party? The same key, or two devices under one login of the registry: a brain moves its
 * work between its machines (Windows review of #1328). */
function sameParty(a, b) {
  const [x, y] = [a, b].map((k) => String(k || '').toLowerCase());
  return !!x && (x === y || Object.values(registry() || {}).some((keys) => keys.has(x) && keys.has(y)));
}

/** The deep read of comment `c` when the building side posted it: a `deep` block by a device of the PR author's party (of the
 * PR's login when the body carries no key), from the login that owns the key. Its head is the caller's to compare. */
function deepIn(c, pr) {
  const b = parse(c && c.body), ctx = ctxOf(c, pr);
  const login = String(ctx.login || '').toLowerCase();
  const own = login === String(ctx.authorLogin || '').toLowerCase();
  if (!b || b.kind !== 'deep' || !login || !(ctx.author ? sameParty(b.key, ctx.author) : own)) return null;
  const reg = registry();
  return (reg ? reg[login] && reg[login].has(b.key) : own) ? b : null;
}

const DATE_RX = /^\d{4}-\d{2}-\d{2}$/;
/** The cutoff date, or null. pr-risk.json `review_block_from`; REVIEW_BLOCK_FROM (fixture seam) can only set an
 * EARLIER date, never lift one. */
function cutoff() {
  let c = null;
  try { c = JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'pr-risk.json'), 'utf8')).review_block_from; }
  catch (e) { c = null; }  // CHECK-OK: an unreadable pr-risk.json reads as no cutoff: both paths open, today's behaviour
  const ok = (d) => typeof d === 'string' && DATE_RX.test(d);
  const env = process.env.REVIEW_BLOCK_FROM;
  const dates = [c, env].filter(ok).sort();
  return dates.length ? dates[0] : null;
}
/** Does a comment's prose still count as an OK (posted before the cutoff, or no cutoff)? An undated one after a set
 * cutoff does not (the strict side, as labelsAt reads an undated review as new). */
function proseCounts(c) {
  const cut = cutoff();
  if (!cut) return true;
  const when = String((c && (c.createdAt || c.submittedAt)) || '');
  return !!when && when < cut;
}

/** The text a reader of prose sees for a trusted block: the block's model as the first `Model:` line and its verdict
 * at its head as the last `Verdict:` line, so every string reader (modelLine, verdictLine, namesSha, negative) reads
 * the block's values and not the prose around them. */
function asProse(t, b) {
  const v = b.verdict === 'approve' ? 'approve' : 'changes requested';
  return `Model: ${b.model}\n${t}\nVerdict: ${v} at ${b.head}`;
}
/** The member verdicts of a release block in memberVerdicts()'s shape: { <n>: { ok, line } }. */
function memberVerdicts(b) {
  const out = {};
  for (const [n, v] of Object.entries((b && b.members) || {})) {
    out[n] = { ok: v === 'a', line: `#${n}: ${v === 'a' ? 'approve' : 'changes-requested'} (review block at ${b.head.slice(0, 7)})` };
  }
  return out;
}

if (require.main === module) {
  const [cmd, kind] = process.argv.slice(2);
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    if (cmd === 'parse') { process.stdout.write(JSON.stringify(parse(data)) + '\n'); return; }
    if (cmd === 'same-party') { process.stdout.write(JSON.stringify(sameParty(kind, process.argv[4])) + '\n'); return; }
    if (cmd === 'labels' && KINDS.includes(kind)) {
      const need = LABEL_KINDS.includes(kind) ? require('./content-review-gate.cjs').missing(data) : [];
      process.stdout.write(JSON.stringify(need) + '\n');
      return;
    }
    process.stderr.write('usage: review-block.cjs parse | same-party <key> <key> | labels <content|os|content+os|release|deep>   (text on stdin)\n');
    process.exitCode = 2;
  });
  process.stdin.resume();
}

module.exports = { parse, trusted, trustedIn, deepIn, sameParty, ctxOf, authorKey, cutoff, proseCounts, asProse, memberVerdicts, KINDS, CONTENT_KINDS, LABEL_KINDS, OSES };
