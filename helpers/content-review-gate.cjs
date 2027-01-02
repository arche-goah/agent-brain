#!/usr/bin/env node
/**
 * PreToolUse Hook (Bash, PowerShell): a PR is built and reviewed at the intelligence its risk needs, and
 * approved and merged only on a CONTENT review — how the change is built and how it fits the whole —
 * not on a function or OS check alone.
 *
 * WHY (operator orders 2026-11-10, the macOS instance; wording translated in docs/rule-history.md,
 * "Model Routing"). First, after three collaborator PRs were approved on green fixtures and an OS run:
 * review PRs for content, not only OS compatibility — how things are built and how they fit the big
 * picture — so the coherence scan and the full audit have less to find; anchored in a mechanism. Measured
 * the same day: review-claim-gate asks whether the diff was read, merge-request-gate whether each OS said
 * OK; nothing asked for a verdict on the design, and one of the three approved PRs re-implemented a
 * dispatcher rule in a second language. Second: judge a PR by reach, complexity and risk, and set the model
 * that builds and reviews it — nothing critical built with a smaller model, at the build and at the review.
 *
 * RISK: the higher of the body's `Risk: low|medium|high — <why>` line and the FLOOR the changed files
 * give (`pr-risk.json` at the core root, `floors`). The author cannot declare below the floor.
 * MODEL: measured, never claimed — the last assistant record's `message.model` of a known family (`pr-risk.json`
 * tiers) in the caller's transcript (`transcript_path`, a sub-agent's own file when `agent_id` is set), read only
 * when a check needs it; `<synthetic>` or an unknown family = not measured.
 *
 * CHECK 1 — `gh pr create`: the body carries a `Risk:` line at or above the floor of the branch's files
 *   (`git diff --name-only origin/<base>...HEAD` in the call's directory: `env -C <dir>`, `cd <dir>`, else the
 *   hook's cwd, resolved by helpers/pr-repo.cjs `prCalls`; <base> = the create invocation's own `--base`/`-B`, else
 *   the default branch, and the default branch again - said on stderr - when that base gives no readable or no
 *   changed files), and the session's model is at least `minimum.<risk>.build`.
 * CHECK 1b — `gh pr create` in a brain with `.claude/rules/ai-prs.json`: the body says who wanted the change and which
 *   model wrote it, and an AI-autonomous PR obeys that file's switch (helpers/pr-origin.cjs). The override below does
 *   not lift it: a missing second reviewer says nothing about who wanted the change.
 * GAPS (operator order 2026-11-15, the macOS instance): a review also says what it tried in order to BREAK the
 *   change — the inputs it fed, the result. Measured that day on agent-brain #533: fixtures green on two OS, the
 *   three content lines answerable, and twelve write forms of a pin rule probed by hand, six of them newly passing.
 *   Fit/Design/Cost ask whether a change is the right one; none asked to attack it. A review dated before
 *   GAPS_FROM still counts without the line, so the open PRs keep their reviews.
 * CHECK 2 — `gh pr review --approve` (or `-a`): the text carries `Fit:`, `Design:`, `Cost:`, `Gaps:` (each a real
 *   answer, MIN_ANSWER characters, not "ok"/"n/a") and a `Model:` line naming the measured model, which is
 *   at least `minimum.<risk>.review` of the PR (risk from its body and its files).
 * CHECK 3 — any `gh pr comment|review` with a `Model:` line: the line names the measured model (a review
 *   cannot claim a stronger model than it ran on).
 * CHECK 3b — `gh pr comment|review` (not an approval) whose text is an OS hand review (`os-review.cjs`
 *   `handReview`) by an instance other than the PR author's: it carries `Fit:` / `Design:` / `Cost:` / `Gaps:` / `Model:`
 *   in the form CHECK 4 counts, held when posted — not first at the merge.
 * CHECK 4 — `gh pr merge`: the thread (comments and review bodies) holds a content review by an instance
 *   OTHER than the author's (key in the body; a body without a key accepts any keyed review) whose `Model:`
 *   is at least the review minimum. A merge train PR (body opens with `## Merge train`) is checked per
 *   member listed as `- #<n>`. VERDICT (2026-11-27, the macOS instance): per reviewing key the latest content review
 *   decides, and one whose `Verdict:` line says not OK / changes needed / blocked / request changes does not count
 *   (two open PRs carried such a verdict at their heads and would have passed). No Verdict line = counts as before.
 *   Round three (2026-11-28, the Windows instance): the LAST verdict line outside fences and quotes is read, the
 *   negative words widened (changes requested/required, not okay, not-OK), and across keys the newer side wins.
 *   TRAIN HEAD (2026-11-29, see `uncovered()`): a train member whose counting reviews do not name its head sha moved
 *   after its review; it counts only when one content review on the TRAIN PR by another instance names the current
 *   train head sha with a verdict that is not negative, and the member's head is in that train head. A single PR
 *   outside a train is read as before.
 *   ONE REVIEW ROUND (2026-12-10, see checkRelease()): a PR whose base is RELEASE_BRANCH needs no review of its own;
 *   the release PR RELEASE_BRANCH -> main needs one review at its head with a verdict line per member.
 * ONE WRITER (operator 2026-12-11): a comment carrying a review block (scripts/review-post.py, read by
 *   helpers/review-block.cjs) by an instance other than the PR author, at the PR's current head, is read by its fields
 *   alone - a content review with its verdict, model and member verdicts; CHECK 2/3b/3c pass a text with a valid block.
 *   Every other comment is read by the prose path above; from `review_block_from` (pr-risk.json) on its OK no longer counts.
 * Override, said in the call: `# CONTENT-REVIEW-OK: <why>` (a repo with no second reviewer, a pure data
 * PR) — it goes to the change log like every marker.
 *
 * Unreadable PR, transcript or diff = that part is not checked, said on stderr. Fixture seams only:
 * CONTENT_REVIEW_GATE_GH (a node script standing in for gh), CONTENT_REVIEW_GATE_FILES (newline list of
 * the branch's files). Exit 2 = block. INPUT IS READ TO ITS END, never on a timer (see file-guard.cjs).
 */
const fs = require('fs');
const path = require('path');
const { execFileSync, spawnSync } = require('child_process');
const { invocations, publishedText, nativePath } = require('./published-text.cjs');
const RB = require('./review-block.cjs');
const PO = require('./pr-origin.cjs');

const LABELS = ['Fit', 'Design', 'Cost', 'Gaps'];
const GAPS_FROM = '2026-11-16';   // a review posted before this day counts without `Gaps:` (see GAPS above)
const MIN_ANSWER = 25;
const EMPTY_RX = /^(?:n\/?a|none|ok(?:ay)?|fine|lgtm|looks good|-+|—|yes|no)\.?$/i;
const KEY_RX = /<!--\s*instance-key:\s*([0-9a-f]{6,})\s*-->/i;
const ESCAPE = /#\s*CONTENT-REVIEW-OK:\s*\S/;
const DOC = 'docs/content-review.md';
const RISKS = ['low', 'medium', 'high'];

function config() {
  try { return JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'pr-risk.json'), 'utf8')); }
  catch (e) { return { tiers: ['haiku', 'sonnet', 'opus', 'fable'], floors: [], minimum: {} }; }
}
const CFG = config();

/** Tier index of a model name ("claude-opus-5-5" -> opus), -1 when unknown. */
function tier(name) {
  const s = String(name || '').toLowerCase();
  return CFG.tiers.findIndex((t) => s.includes(t));
}
const need = (risk, step) => tier(((CFG.minimum || {})[risk] || {})[step]);

/** The risk floor the files give: the highest `floors` entry one of them matches. */
function floor(files) {
  const rx = (g) => new RegExp('^' + g.replace(/[.+^${}()|[\]\\]/g, '\\$&').replace(/\*/g, '.*') + '$');
  let best = 0, why = '';
  for (const f of CFG.floors || []) {
    const r = RISKS.indexOf(f.risk);
    const skip = f.risk === 'high' ? CFG.inward || [] : []; // no outward effect: falls through to the medium floor
    const hit = files.find((x) => (f.paths || []).some((g) => rx(g).test(x)) && !skip.some((g) => rx(g).test(x)));
    if (hit && r > best) { best = r; why = hit; }
  }
  return { risk: best, why };
}

/** Declared risk index from a body's `Risk:` line, -1 when there is none with a reason. */
function declared(body) {
  // the HIGHEST readable line: a quoted or fenced low example above the real high line read as low (review of #1194)
  const rx = /^\s*(?:[-*>]\s*)*(?:\*\*)?risk(?:\*\*)?\s*:\s*(?:\*\*)?\s*(low|medium|high)\b\W*(.*)$/gim;
  return Math.max(-1, ...[...String(body || '').matchAll(rx)].filter((m) => m[2].trim().length >= 10).map((m) => RISKS.indexOf(m[1].toLowerCase())));
}

const norm = (s) => s.toLowerCase().replace(/[^a-z0-9]+/g, ' ').trim();
/** The labels of the block that are missing or carry no real answer in `text`. [] = a content review. */
function missing(text, labels = LABELS) {
  const got = {};
  for (const line of String(text || '').split(/\r?\n/)) {
    const m = /^\s*(?:[-*>]\s*)*(?:\*\*)?(fit|design|cost|gaps)(?:\*\*)?(?:\s*\([^)\n]*\))?(?:\*\*)?\s*:\s*(?:\*\*)?\s*(.*)$/i.exec(line);
    if (!m) continue;
    const label = m[1][0].toUpperCase() + m[1].slice(1).toLowerCase();
    const answer = m[2].replace(/\*\*/g, '').trim();
    if (EMPTY_RX.test(answer)) continue;
    // A no WITH its reason is an answer, however short: "None at run time." for Cost (2026-12-05, macOS instance: 15 of
    // 422 reviews failed the length alone, 5 of them this form - #573, #574, #601, #635, #660). A bare "None." stays
    // empty (EMPTY_RX); the no needs at least two more words.
    const reasonedNo = /^(?:none|no|nothing|zero|0)\b[\s,:;-]*(?:\S+\s+){1,}\S+/i.test(answer);
    if (answer.length >= MIN_ANSWER || reasonedNo) (got[label] = got[label] || []).push(norm(answer));
  }
  // One filler line pasted under every label is no answer to any of them (weak-checks run 2026-11-29, G19: four
  // identical 25-character lines counted as a review). An answer that matches, case and punctuation aside, an answer
  // given under ANOTHER label does not count for either.
  const shared = (l, a) => Object.keys(got).some((o) => o !== l && got[o].includes(a));
  return labels.filter((l) => !(got[l] || []).some((a) => !shared(l, a)));
}
/** The labels a posted review must carry: without `Gaps` when it is dated before GAPS_FROM. */
const labelsAt = (c) => (String((c && (c.createdAt || c.submittedAt)) || '9') < GAPS_FROM ? LABELS.filter((l) => l !== 'Gaps') : LABELS);
/** The model a `Model:` line names: the first word of a known family on the line ("Model: reviewed by Opus 5.5" names
 * opus - Windows review of #478 read "reviewed"), else its first word (an unknown name stays unknown, tier -1). */
function modelLine(text) {
  const rest = (/^\s*(?:[-*>]\s*)*(?:\*\*)?model(?:\*\*)?(?:[ \t]*\([^)\n]*\))?(?:\*\*)?\s*:\s*(?:\*\*)?([^\n]*)/im.exec(String(text || '')) || [])[1];
  if (rest === undefined) return undefined;
  const words = require('./os-review.cjs').withoutComments(rest).replace(/[*`]/g, ' ').split(/\s+/).filter(Boolean);
  return words.find((w) => tier(w) >= 0) || words[0];
}

/** Risk index of a PR: its declaration and its files' floor, the higher. */
function prRisk(pr) {
  const files = (pr.files || []).map((f) => f.path);
  // gh returns at most one page of files: when the list is shorter than the PR's own count, a hidden file may carry a
  // higher floor, so the PR counts at the top risk.
  if (typeof pr.changedFiles === 'number' && pr.changedFiles > files.length) return RISKS.length - 1;
  return Math.max(declared(pr.body), floor(files).risk, 0);
}

/** A review's `Verdict:` line (trimmed), or null when it has none. The LAST such line outside fenced code blocks and
 * outside `>` quotes: the form puts the verdict at the end, and a quoted earlier verdict, a probe input listed in Gaps
 * or a form template in a fence above it is not this review's conclusion (Windows review of #697, 2026-11-28: the
 * first match held an OK review on a quoted `> Verdict: changes needed` and passed a not OK under a fenced template).
 * `Verdict - not OK` (a dash for the colon) counts as a verdict line too. */
function verdictLine(text) {
  const isVerdict = (raw) => /^\s*(?:(?:[-*]|\d+[.)])\s*)*(?:\*\*)?verdict(?:\*\*)?\s*(?::|\s[-–—])/i.test(raw);
  let fence = null, last = null, inFence = null;
  for (const raw of String(text || '').split(/\r?\n/)) {
    if (fence) {
      // CommonMark: a fence closes on the same character, at least as long, with only blanks after it
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(raw);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) { fence = null; inFence = null; continue; }
      if (isVerdict(raw)) inFence = raw.trim();
      continue;
    }
    // CommonMark: a backtick fence's info string holds no backtick, so a line opening with ```x``` is an inline span
    const o = /^\s*(?:(`{3,})(?!.*`)|(~{3,}))/.exec(raw);
    if (o) { fence = o[1] || o[2]; continue; }
    if (isVerdict(raw)) last = raw.trim();
  }
  // a fence left open to the end is likelier a typo than a template: its verdict line counts, so the error holds
  // (Windows review of #697, round four: an unclosed fence hid the final not OK and the merge passed)
  return fence && inFence ? inFence : last;
}
/** A verdict that holds the merge: `not ok(ay)` / `not-ok`, `changes needed|requested|required`, `request(ed) changes`,
 * `blocked` - right after `Verdict:`, non-letters (marks, an emoji) allowed in between. The two words (not/ok too) may be joined by
 * a hyphen or an underscore too (`changes-requested`, GitHub's `CHANGES_REQUESTED`; `_` is stripped below): 2026-12-08,
 * Windows instance, 23 posted reviews with `Verdict: changes-requested` counted as positive. */
const negative = (line) => /verdict\s*(?::|\s[-–—])[^\w\n]*(?:not[\s-]*ok(?:ay)?|changes[\s-]*(?:needed|requested|required)|request(?:ed)?[\s-]*changes|blocked)\b/i
  .test(String(line || '').replace(/[*`_]/g, ''));

/** Does the PR thread hold a content review by another instance, on a model the risk allows, whose verdict is not
 * negative? Per reviewing key the LATEST content review decides (a later OK supersedes an earlier not OK; measured
 * 2026-11-27 on the macOS instance: #654 "Verdict: not OK as is" and #662 "Verdict: changes needed" would have merged).
 * A review without a Verdict line counts as before. ACROSS keys the newer side wins (Windows review of #697,
 * 2026-11-28: key B OK at 10:00, key C not OK at 11:00 merged): a negative latest review that is newer than the newest
 * counting positive one holds; a positive one posted after it lifts it. Returns { ok, held: [{ key, line }] } - `held`
 * names the negative latest reviews newer than the newest positive one, for the deny text. */
/** When a comment or a review was posted (ISO text, '' when unknown). */
const when = (c) => String((c && (c.createdAt || c.submittedAt)) || '');
/** The latest content review (Fit / Design / Cost / Gaps answered) per instance key of a thread, in time order:
 * { <key>: { t, pos, c } }, `pos` = its place in that order, `c` = the comment. One reader for a PR and for a train PR. */
function latestByKey(pr) {
  const latest = {}, full = {};
  [...(pr.comments || []), ...(pr.reviews || [])].map((c, i) => ({ c, i }))
    .sort((a, b) => (when(a.c) < when(b.c) ? -1 : when(a.c) > when(b.c) ? 1 : a.i - b.i))
    .forEach(({ c }, pos) => {
      const t = String((c && c.body) || '');
      const k = (KEY_RX.exec(t) || [])[1];
      if (!k) return;
      const key = k.toLowerCase();
      // ONE WRITER (operator 2026-12-11): a review block by another instance at this PR's head is a full content review
      // with its own verdict and model - the writer checked the four lines; no prose around it is read (helpers/review-block.cjs).
      // the builder's own deep read, from whichever of its devices, is no review by another side - nor is its prose
      if (RB.deepIn(c, pr)) return;
      const b = RB.trustedIn(c, pr);   // the comment object: its login must own the key (registry)
      if (b && RB.CONTENT_KINDS.includes(b.kind)) { full[key] = true; latest[key] = { t: RB.asProse(t, b), pos, c, block: b }; return; }
      // From `review_block_from` on, a prose review only holds: its negative verdict still counts, its OK no longer does.
      if (!RB.proseCounts(c) && !negative(verdictLine(t))) return;
      // A DELTA review counts on the reviewer's earlier full review (2026-12-10, #935: the Windows delta review at the
      // fixed head carried Fit/Design/Cost/Model and a Verdict but no Gaps line - the reviewer's first review had all
      // four and had found the bug the delta checked; the merge was held on the missing label, not on missing content.
      // The operator: "a gate checks something unnecessary too strictly - examine purpose and implementation"). The
      // labels' purpose - one full content review with probes per reviewer - is met once; a later review by the same
      // key needs only its Verdict line.
      if (missing(t, labelsAt(c)).length === 0) { full[key] = true; latest[key] = { t, pos, c }; }
      // ... and the delta names the head it covers (Windows review of #938, N5: without it a verdict-only approve counted
      // for whatever the PR had grown into since the full review)
      else if (full[key] && /\b[0-9a-f]{7,40}\b/i.test(verdictLine(t) || '')) latest[key] = { t, pos, c };
    });
  return latest;
}

function reviewed(pr) {
  const author = (KEY_RX.exec(String(pr.body || '')) || [])[1];
  const least = need(RISKS[prRisk(pr)], 'review');
  const latest = latestByKey(pr);
  if (author) delete latest[author.toLowerCase()];
  const neg = [], okBy = [];
  let lastOk = -1;
  for (const [key, { t, pos, c }] of Object.entries(latest)) {
    const line = verdictLine(t);
    if (negative(line)) neg.push({ key, line, pos, t, c });
    else if (tier(modelLine(t)) >= least) { lastOk = Math.max(lastOk, pos); okBy.push({ key, t, c }); }
  }
  const held = neg.filter((h) => h.pos > lastOk).map(({ key, line, t, c }) => ({ key, line, t, c }));
  // `oks`: the counting reviews' texts - CHECK 4 reads in them whether a train member was reviewed at its own head;
  // `okBy`: the same with their key and comment (answeredBy())
  return { ok: lastOk >= 0 && !held.length, held, oks: okBy.map((o) => o.t), okBy };
}

/**
 * TRAIN HEAD (2026-11-29; design agreed with the Windows instance in shared memory
 * core/reply-train-head-review-design-yes-but-name-the-train-he-2026-11-29). Measured 2026-11-28 on the macOS instance:
 * every fix after a member review moved the member's head, and "reviewed = head" asked for a re-review per member (23
 * and 20 requests in two rounds of one train) - while CHECK 4 never compared a review with the head, so a member that
 * moved after its review merged on the stale one. Now a train member counts at its own head when one of its counting
 * reviews names its head sha; otherwise when ONE content review on the TRAIN PR, by an instance other than the member's
 * author, names the current train head sha (7+ hex, resolved among the train branch's commits, an ambiguous prefix not
 * read), its verdict is not negative, its model meets the member's minimum, and the member's head is an ancestor of
 * that head (`git merge-base --is-ancestor`, read for all members at once as one `git rev-list <train head>`). A sha,
 * never a clock: a rebased or cherry-picked fix keeps an old author date, machine clocks differ, and a push time needs
 * a second reader of GitHub state.
 */
const HEX_RX = /\b[0-9a-f]{7,40}\b/gi;
/** A line that says which head the review read: "Train head reviewed: <sha>", "Reviewed at <sha>", "Content review at". */
const HEAD_LINE_RX = /\b(?:head\s+(?:reviewed|read|checked)|reviewed\s+(?:at|head)|review\s+(?:at|of))\b/i;
/** A line that names a sha the reviewer says it did NOT read ("moved to <sha> since, which I have not read"). */
const UNREAD_RX = /\bnot\s+(?:yet\s+)?(?:read|reviewed|checked|looked\s+at)\b|\bunread\b/i;
/** The review's lines outside fenced code blocks, indented (four-space or tab) code blocks and `>` quotes (the prose the
 * reviewer signs). An indented block starts only after a blank line, as in Markdown, where it cannot interrupt a
 * paragraph (Windows review of #713: a head sha in an indented block counted as signed). */
function proseLines(text) {
  const out = [];
  let fence = null;
  let blank = true;
  let indented = false;
  for (const raw of String(text || '').split(/\r?\n/)) {
    if (fence) {
      const c = /^\s*(`{3,}|~{3,})\s*$/.exec(raw);
      if (c && c[1][0] === fence[0] && c[1].length >= fence.length) fence = null;
      continue;
    }
    if (!raw.trim()) { blank = true; continue; }
    const code = /^(?: {4}|\t)/.test(raw) && (blank || indented);
    blank = false;
    indented = code;
    if (code) continue;
    const o = /^\s*(?:(`{3,})(?!.*`)|(~{3,}))/.exec(raw);
    if (o) { fence = o[1] || o[2]; continue; }
    if (!/^\s*>/.test(raw)) out.push(raw);
  }
  return out;
}
/** A range `<old>..<head>` (or `...`): it signs its RIGHT end (Windows review of #713: "Verdict: OK for the delta
 * <old>..<head>" signed the old end and held the train). */
const RANGE_RX = /\b([0-9a-f]{7,40})\.{2,3}([0-9a-f]{7,40})\b/gi;
const rightEnds = (line) => String(line || '').replace(RANGE_RX, '$2');
/** The sha(s) a review signs (lowercase hex tokens), read in this order (Windows train review at d06e26e, 2026-11-29:
 * a sha anywhere - in a fence, in "moved to <sha> since, not read" - counted as "reviewed at"): (1) the first sha on the
 * `Verdict:` line; (2) else the first sha on each head line ("Train head reviewed: <sha>", "Reviewed at <sha>"); (3) else
 * every sha in the prose outside fences and quotes, except on a line that says the sha was not read. A range reads as
 * its right end everywhere. */
function signedShas(text) {
  const first = (line) => ((rightEnds(line).match(HEX_RX) || [])[0] || '').toLowerCase();
  const v = first(verdictLine(text));
  if (v) return [v];
  const lines = proseLines(text);
  const heads = lines.filter((l) => HEAD_LINE_RX.test(l)).map(first).filter(Boolean);
  if (heads.length) return [...new Set(heads)];
  return [...new Set(lines.filter((l) => !UNREAD_RX.test(l)).flatMap((l) => (rightEnds(l).match(HEX_RX) || []).map((x) => x.toLowerCase())))];
}
/** Does `text` sign `sha` (a 7-40 hex prefix of it, as a word, read by signedShas())? */
const namesSha = (text, sha) => !!sha && signedShas(text).some((x) => sha.startsWith(x));
/** A hex token resolved among the train branch's commits: { sha } for one match, { ambiguous: n } for more, {} for none. */
function resolveSha(token, commits) {
  const t = String(token).toLowerCase();
  const hits = commits.filter((s) => s.startsWith(t));
  return hits.length === 1 ? { sha: hits[0] } : hits.length > 1 ? { ambiguous: hits.length } : {};
}
/** Every commit reachable from the train head, read in the merge call's directory; null when that clone cannot. */
function trainCommits(dir, head) {
  try {
    return execFileSync('git', ['-C', dir, 'rev-list', head], { encoding: 'utf8', timeout: 10000, maxBuffer: 256 * 1024 * 1024,
      stdio: ['ignore', 'pipe', 'ignore'] }).split('\n').filter(Boolean);
  } catch (e) { return null; }
}
/** The train PR's latest content review per key: whether it names the train head, its verdict, ambiguous tokens. */
function trainReviews(train, head, commits) {
  return Object.entries(latestByKey(train)).map(([key, { t, pos, block }]) => {
    const amb = [];
    let atHead = false;
    for (const x of signedShas(t)) {
      const r = resolveSha(x, commits);
      if (r.sha === head) atHead = true;
      else if (r.ambiguous) amb.push(`${x} (${r.ambiguous} commits)`);
    }
    return { key, t, pos, block, line: verdictLine(t), head: atHead, amb };
  });
}
/** Why the train head does not cover member `p`, '' when it does. ctx = { head, dir, commits, reviews }. */
function uncovered(p, ctx, none) {
  const mHead = String(p.headRefOid || '').toLowerCase();
  const what = none ? `no review of its own (head ${mHead.slice(0, 7)})` : `head ${mHead.slice(0, 7)} moved after its review`;
  if (!mHead) return 'its head is unreadable';
  if (!ctx.head) return 'the train head is unreadable';
  if (!ctx.commits) return `the train head ${ctx.head.slice(0, 7)} is not readable in ${ctx.dir} (fetch the train branch there)`;
  if (!ctx.commits.includes(mHead)) return `its head ${mHead.slice(0, 7)} is not in the train head ${ctx.head.slice(0, 7)} - rebuild the train`;
  const author = ((KEY_RX.exec(String(p.body || '')) || [])[1] || '').toLowerCase();
  const least = need(RISKS[prRisk(p)], 'review');
  // the newer side wins across keys, as reviewed() reads a single PR (Windows train review at d06e26e, B3: a positive
  // review at the head by key B passed although key C said "changes requested" at the same head an hour later)
  const at = ctx.reviews.filter((r) => r.key !== author && r.head);
  const lastOk = Math.max(-1, ...at.filter((r) => !negative(r.line) && tier(modelLine(r.t)) >= least).map((r) => r.pos));
  const neg = at.filter((r) => negative(r.line) && r.pos > lastOk).sort((a, b) => b.pos - a.pos)[0];
  if (lastOk >= 0 && !neg) return '';
  if (neg) return `${what}; the review at the train head by ${neg.key} says "${neg.line}"`;
  if (at.length) return `${what}; the review at the train head runs below ${CFG.tiers[least]}`;
  return `${what}; no content review by another instance names the train head ${ctx.head.slice(0, 7)}`;
}

/** The caller's model, measured: the last assistant record's `message.model` of a known family. null when unreadable. */
function sessionModel(p) {
  try {
    const st = fs.statSync(p);
    const n = Math.min(st.size, 4 * 1024 * 1024);
    const fd = fs.openSync(p, 'r');
    const buf = Buffer.alloc(n);
    fs.readSync(fd, buf, 0, n, st.size - n);
    fs.closeSync(fd);
    // the last model of a KNOWN family: Claude Code writes `"model":"<synthetic>"` for synthetic assistant
    // entries (measured on the Windows instance 2026-11-10, a resumed session), and a new family is not yet in
    // `tiers` - neither is the smallest model, both are "not measured" (review of #478). Only the model of an
    // ASSISTANT record counts: the same key stands in an Agent call's override and in printed JSON (counter-check
    // of #478, macOS instance); the first line of the tail may be cut and is skipped by the parse.
    const all = [];
    for (const line of buf.toString('utf8').split('\n')) {
      let r; try { r = JSON.parse(line); } catch (e) { continue; }
      const m = r && r.type === 'assistant' && r.message && r.message.model;
      if (m && tier(m) >= 0) all.push(m);
    }
    if (!all.length) { console.error('content-review-gate: no model of a known family in the transcript (pr-risk.json tiers), model not checked'); return null; }
    return all[all.length - 1];
  } catch (e) { return null; }
}

/** The transcript of the CALLER: a sub-agent's call carries `agent_id`, and its model is the one in
 * `<session>/subagents/agent-<id>.jsonl` (same path rule as skill-gate.cjs `transcripts()`; a shared helper is
 * the open debt), never the parent's - Windows review of #478: a Haiku agent built high risk under an Opus
 * parent, an Opus agent under a Sonnet parent was refused. No such file = not measured, never the parent's. */
function callerTranscript(input) {
  const tp = input && input.transcript_path;
  if (!tp) return null;
  const id = String(input.agent_id || '');
  if (!id) return String(tp);
  if (!/^[\w-]+$/.test(id)) return null;
  const sub = path.join(path.dirname(String(tp)), path.basename(String(tp), '.jsonl'), 'subagents', `agent-${id}.jsonl`);
  if (fs.existsSync(sub)) return sub;
  console.error(`content-review-gate: no transcript for sub-agent ${id}, model not checked`);
  return null;
}

/** The model read once, only when a check needs it (review of #478: `git status` should cost no transcript read). */
function lazyModel(input) {
  let done = false, value = null;
  return () => { if (!done) { done = true; const p = callerTranscript(input); value = p ? sessionModel(p) : null; } return value; };
}

function gh(args) {
  const fake = process.env.CONTENT_REVIEW_GATE_GH;
  return execFileSync(fake ? process.execPath : 'gh', fake ? [fake, ...args] : args,
    { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'pipe'] });
}
const PR_FIELDS = 'author,body,comments,reviews,files,changedFiles,headRefOid,baseRefName,headRefName';
/** A release commit only (helpers/release-only.cjs judges the diff); an unreadable diff is never one. */
function releaseOnly(repo, nr) {
  try { return require('./release-only.cjs').judgeDiff(gh(['pr', 'diff', String(nr), '-R', repo])).ok === true; }
  catch (e) { return false; }  // CHECK-OK: an unreadable diff is never release-only: false keeps the review demand (strict side)
}
const readPr = (repo, nr) => JSON.parse(gh(['pr', 'view', String(nr), '-R', repo, '--json', PR_FIELDS]));

/**
 * A train's members, read IN PARALLEL with one shared budget: { <nr>: pr | null } (null = unread in time or unreadable).
 * Measured 2026-11-17 at train #571: 55 members read one after another took 34 s against the hook's 30 s, and the merge
 * was held by the timeout. A child process starts the gh calls together (at most PARALLEL at a time) and returns
 * what came back within MEMBERS_BUDGET_MS. A call that failed is asked once more, inside the same budget.
 * MAX_OUT: node stops a child at 1 MB of output unless told otherwise. Release 2.1.18 (2026-12-22, 85 members, 1.5 MB of
 * threads) lost its last 12 members to that after one second, and they were reported as unreviewed.
 */
const PARALLEL = 8;
const MAX_OUT = 256 * 1024 * 1024;
const MEMBERS_BUDGET_MS = Number(process.env.CONTENT_REVIEW_GATE_BUDGET_MS) || 20000;   // env = the fixture's seam
function readPrs(repo, nrs) {
  const fake = process.env.CONTENT_REVIEW_GATE_GH;
  const child = `
const { execFile } = require('child_process');
const [bin, fake, repo, fields, par, max, ...nrs] = process.argv.slice(1);
const asked = new Set();
let next = 0, running = 0;
const start = () => {
  while (running < Number(par) && next < nrs.length) {
    const n = nrs[next++]; running++;
    const args = ['pr', 'view', n, '-R', repo, '--json', fields];
    execFile(bin, fake ? [fake, ...args] : args, { encoding: 'utf8', timeout: 15000, maxBuffer: Number(max) }, (err, so) => {
      let v = null; try { v = err ? null : JSON.parse(so); } catch (e) { v = null; }
      if (v || asked.has(n)) process.stdout.write(JSON.stringify([n, v]) + '\\n');
      else { asked.add(n); nrs.push(n); }
      running--; start();
    });
  }
};
start();`;
  const r = spawnSync(process.execPath, ['-e', child, fake ? process.execPath : 'gh', fake || '', repo, PR_FIELDS,
    String(PARALLEL), String(MAX_OUT), ...nrs.map(String)], { encoding: 'utf8', timeout: MEMBERS_BUDGET_MS, maxBuffer: MAX_OUT });
  // One line per member as it arrives: a budget overrun keeps every member already answered (Windows review of #590,
  // 2026-11-18: the child wrote its JSON once at the end, a kill at the budget lost all of them).
  const got = {};
  for (const l of String(r.stdout || '').split('\n')) { try { const [n, v] = JSON.parse(l); got[n] = v; } catch (e) { /* partial line */ } }
  const res = {};
  for (const n of nrs) res[n] = got[n] || null;
  return res;
}
/** `-R OWNER/REPO` or gh's long form `-R HOST/OWNER/REPO`, as OWNER/REPO (Windows review of #504). */
function repoArg(cmd) {
  const m = /(?:-R|--repo)[=\s]+["']?([\w.-]+(?:\/[\w.-]+){1,2})/.exec(cmd);
  return m ? m[1].split('/').slice(-2).join('/') : null;
}
/** A remote URL's OWNER/REPO, case-folded: https, ssh:// and scp-like `git@host:owner/repo.git` alike. */
const remoteSlug = (url) => ((/[:/]([\w.-]+\/[\w.-]+?)(?:\.git)?\/?$/.exec(url) || [])[1] || '').toLowerCase();

function target(cmd, verb) {
  const url = /github\.com\/([\w.-]+\/[\w.-]+)\/pull\/(\d+)/.exec(cmd);
  if (url) return { repo: url[1], nr: url[2] };
  const repo = repoArg(cmd);
  const nr = new RegExp(`\\bgh\\s+pr\\s+${verb}\\s+(?:(?:-R|--repo)[=\\s]+\\S+\\s+)?["']?(\\d+)\\b`).exec(cmd);
  return repo && nr ? { repo, nr: nr[1] } : null;
}

function postedText(cmd, ps, cwd) {
  const pub = publishedText(cmd, ps);
  if (!pub) return cmd;
  let text = pub.texts.join('\n');
  for (const f of pub.files) {
    const p = String(f).replace(/^~(?=$|[\\/])/, require('os').homedir());
    // nativePath: a Git Bash `/c/...` path node on Windows cannot open (OS-19, same reader as review-claim-gate)
    try { text += '\n' + fs.readFileSync(path.resolve(cwd, nativePath(p)), 'utf8'); }
    catch (e) { /* the post fails on it too */ }
  }
  return text;
}

function branchFiles(cwd, prBase) {
  const seam = process.env.CONTENT_REVIEW_GATE_FILES;
  if (seam !== undefined) return seam.split('\n').filter(Boolean);
  const git = (args) => execFileSync('git', ['-C', cwd, ...args], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'pipe'] });
  // A stacked PR (`--base <its parent's branch>`) is scored by what IT changes against that base, not by its parent's
  // files against main (2026-12-01: #733 on #722 got the floor of ci.yml, which only #722 changes).
  if (prBase) {
    // An unreadable base, or an empty diff against it (the base IS the head's own branch), falls back to the default
    // branch - said, never a silent "no files" (review of #735).
    let got = null;
    try { got = git(['diff', '--name-only', `origin/${prBase}...HEAD`]).split('\n').filter(Boolean); } catch (e) { got = null; }
    if (got && got.length) return got;
    console.error(`content-review-gate: --base ${prBase} gives ${got ? 'no changed files' : 'no readable diff'} - scored against the default branch`);
  }
  // the remote's default branch, not a fixed `main` (review of #478)
  let base = 'origin/main';
  try { base = git(['rev-parse', '--abbrev-ref', 'origin/HEAD']).trim() || base; } catch (e) { /* no origin/HEAD set: main */ }
  try { return git(['diff', '--name-only', '--no-renames', `${base}...HEAD`]).split('\n').filter(Boolean); } catch (e) { return null; }  // CHECK-OK: null is named by the caller (branch files unreadable, risk floor not checked)
}

/** The PR's files for `gh pr create`. With `-R <repo>` naming another repo than the checkout the call runs in, the
 * checkout's branch says nothing about the PR (2026-11-12: a core PR opened from the brain's working copy was scored
 * by a brain script and forced to "medium"): the files come from the repo's compare view of `--head` instead, and
 * without `--head` they are unreadable (not checked, said on stderr). */
function createFiles(cmd, cwd) {
  // the --base/-B flag of the parsed `gh pr create` invocation, never a `--base` word elsewhere in the text (a title,
  // a body, an earlier listing of PRs; review of #735)
  let prBase = '';
  try { prBase = ((require('./pr-repo.cjs').prCalls(cmd, cwd, false, ['create']) || [])[0] || {}).baseFlag || ''; } catch (e) { prBase = ''; }
  if (process.env.CONTENT_REVIEW_GATE_FILES !== undefined) return branchFiles(cwd, prBase);
  const repo = repoArg(cmd);
  if (!repo) return branchFiles(cwd, prBase);
  let origin = '';
  try { origin = execFileSync('git', ['-C', cwd, 'remote', 'get-url', 'origin'], { encoding: 'utf8', timeout: 5000, stdio: ['ignore', 'pipe', 'ignore'] }).trim(); }
  catch (e) { /* no checkout here */ }
  // the normalised OWNER/REPO, not a '/'-suffix: an SSH origin (git@github.com:owner/repo) has a ':' there
  if (remoteSlug(origin) === repo.toLowerCase()) return branchFiles(cwd, prBase);
  const head = (/--head[=\s]+["']?([^\s"']+)/.exec(cmd) || [])[1];
  const base = (/--base[=\s]+["']?([^\s"']+)/.exec(cmd) || [])[1] || 'main';
  if (!head) { console.error(`content-review-gate: ${repo} is not this checkout and no --head given - risk floor not checked`); return null; }
  try { return gh(['api', `repos/${repo}/compare/${base}...${head}`, '--jq', '.files[].filename']).split('\n').filter(Boolean); }
  catch (e) { console.error(`content-review-gate: compare ${base}...${head} in ${repo} unreadable - risk floor not checked`); return null; }
}

const QUESTIONS =
  `  Fit:    what already does this or part of it (rule, gate, script, skill)? duplicate, extension or contradiction? right place (core / suite / instance)?\n` +
  `  Design: right object and level? a second copy of a rule? a simpler way? what does it couple?\n` +
  `  Cost:   how often does it run, what does it add to always-loaded context or a run, what does it weaken?\n` +
  `  Gaps:   what did you try in order to break it - which inputs, edge cases, bypasses, the other direction of its fixtures - and what came out?\n` +
  `  Model:  <the model this review ran on, as the transcript records it>\n` +
  `  (the questions and the risk criteria: ${DOC}; model minimums: pr-risk.json)`;
const block = (msg) => { console.error(`BLOCKED (content-review-gate): ${msg}`); return 2; };
// The shaped path for a held review (2026-12-15, register content-review-kurze-kostenzeile: a review on arche-ui #32 was
// posted as prose, its "Cost: text only." read under MIN_ANSWER and the merge was held - the writer that checks each
// line against missing() before it posts existed, the hold text did not name it).
// One wording, built per kind (second review of #1131: a .replace on the text and a charAt/slice would drift silently).
const writerTail = (kind) => `writer checks each line before it posts and adds the review block the readers trust: python3 ` +
  `"${path.join(__dirname, '..', 'scripts', 'review-post.py').replace(/\\/g, '/')}" (or \`python\`) <owner/repo> <pr> --head <the sha you read> ` +
  `--kind ${kind} --verdict approve|changes-requested --model <id> --details-file <file> --fit ... --design ... --cost ... --gaps ...`;
const WRITER = `The ${writerTail('content')}`;

const HANDOFF =
  'Hand the build to the right model, chosen by the work, not asked of the operator:\n' +
  '  - an AGENT on that model (Agent tool, `model: "<tier>"`) when the build is self-contained: one PR, a brief that\n' +
  '    states goal, files and the fixture - the agent builds and commits, this session reviews and opens the PR;\n' +
  '  - a SESSION on that model when it needs the operator (questions, decisions), a live system, or many steps over\n' +
  '    time: if one runs in parallel (`ListAgents`, the session map), hand it over by SendMessage with the brief;\n' +
  '    otherwise say so in the closing message and ask the operator to start one.\n' +
  'A model family is matched by name (`pr-risk.json` tiers), so a newer version of the same family counts at once.';

/** CHECK 0 — `git commit` in the core repo (its root carries pr-risk.json): the staged files' floor against the
 * session's model, at the first build step instead of after the build (operator 2026-11-10: the session must
 * report a risky build its model is too small for and hand it to a session or an agent on the right one). */
function checkCommit(cmd, ps, cwd, getModel) {
  const sub = (w) => { let i = 1; while (['-C', '-c'].includes(w[i])) i += 2; return w[i]; };
  const hits = invocations(cmd, ps, 'git', null, null);
  const commits = hits === null ? /\bgit\b[^\n;&|]*\scommit\b/.test(cmd) : hits.some((w) => sub(w) === 'commit');
  if (!commits) return 0;
  // the shared reader of the git target (`-C` quoted or not, `~`, `cd <dir> &&`, Git Bash drive form)
  const repo = require('./git-target.cjs').gitTarget(cmd, cwd, ps, ['commit']) || cwd;
  let root;
  try { root = execFileSync('git', ['-C', repo, 'rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim(); }
  catch (e) { return 0; }
  if (!fs.existsSync(path.join(root, 'pr-risk.json'))) return 0;
  let files = process.env.CONTENT_REVIEW_GATE_FILES;
  if (files === undefined) {
    try { files = execFileSync('git', ['-C', root, 'diff', '--cached', '--name-only', '--no-renames'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }); }
    catch (e) { return 0; }
  }
  const fl = floor(String(files).split('\n').filter(Boolean));
  const least = need(RISKS[fl.risk], 'build');
  const model = getModel();
  if (model === null || tier(model) >= least) return 0;
  return block(`this commit carries ${fl.why} - risk ${RISKS[fl.risk]}, built with at least ${CFG.tiers[least]}; this session runs on ${model}.\n` +
    HANDOFF.replace('<tier>', CFG.tiers[least]));
}

/** The directory a `gh pr <verb>` runs in (`env -C`, `cd`, else the hook's cwd; helpers/pr-repo.cjs), the first
 * invocation's. 2026-11-12: `env -C <clone> gh pr create` was scored by the hook cwd's branch (the brain's working
 * copy) - a brain-only script raised two core PRs (#524, #525) to medium. */
function callDir(cmd, ps, cwd, verbs) {
  let calls = null;
  try { calls = require('./pr-repo.cjs').prCalls(cmd, cwd, ps, verbs); } catch (e) { /* unreadable: the hook cwd */ }
  return (calls && calls[0] && calls[0].dir) || cwd;
}

function checkCreate(cmd, ps, cwd, getModel) {
  const hits = invocations(cmd, ps, 'gh', ['pr'], ['create']);
  if (hits === null ? !/\bgh\s+pr\s+create\b/.test(cmd) : !hits.length) return 0;
  const dir = callDir(cmd, ps, cwd, ['create']);
  const body = postedText(cmd, ps, dir);
  const files = createFiles(cmd, dir);
  if (!files) console.error('content-review-gate: branch files unreadable, risk floor not checked');
  const fl = floor(files || []);
  const d = declared(body);
  if (d < 0) return block('a PR body needs a line `Risk: low|medium|high — <why: reach, complexity, what breaks if it is wrong>`.\n' +
    `The changed files give at least: ${RISKS[fl.risk]}${fl.why ? ` (${fl.why})` : ''}. Criteria: ${DOC}.`);
  if (d < fl.risk) return block(`the body declares risk ${RISKS[d]}, but ${fl.why} sets the floor at ${RISKS[fl.risk]} (pr-risk.json). Declare ${RISKS[fl.risk]} or higher.`);
  const model = getModel();
  if (model === null) { console.error('content-review-gate: build model not measured, not checked'); return 0; }
  const least = need(RISKS[d], 'build');
  if (tier(model) < least) return block(`risk ${RISKS[d]} is built with at least ${CFG.tiers[least]}; this session runs on ${model}.\n` +
    HANDOFF.replace('<tier>', CFG.tiers[least]) + '\nWhy: operator order 2026-11-10 - nothing critical is built with a smaller model.');
  return 0;
}

function checkOrigin(cmd, ps, cwd, getModel) {
  const sw = PO.observe(process.env.CLAUDE_PROJECT_DIR || cwd);   // on every shell call: a switch-off must be seen
  if (!sw || !/\bgh\b/.test(cmd)) return 0;
  const hits = invocations(cmd, ps, 'gh', ['pr'], ['create']);
  if (hits === null ? !/\bgh\s+pr\s+create\b/.test(cmd) : !hits.length) return 0;
  // Unreadable as a whole (a heredoc, an open quote): whether the words are data or run (`execSync('gh pr create')` in a
  // heredoc for node) is not decidable here, so no override lifts it and the hold names the way out (review of #1200).
  const gone = PO.problems(postedText(cmd, ps, callDir(cmd, ps, cwd, ['create'])), getModel(), sw);
  return gone.length ? block(`the PR body needs:\n  - ${gone.join('\n  - ')}\n` +
    `The writer fills Origin, Model, Risk and the instance key: node ${path.join(__dirname, '..', 'scripts', 'pr-form.cjs').replace(/\\/g, '/')} body --text <sections.md> ` +
    '--out <body.md> --origin <word> --model "<family version>" --risk-why "..." (then gh pr create --body-file <body.md>)' +
    (hits === null ? '\nThis command cannot be read whole (a heredoc, an open quote), so the words `gh pr create` in it count as a real create ' +
      'and no marker lifts that. If they are only text: write the script to a file and run that file in a call of its own.' : '')) : 0;
}

function checkReviewPost(cmd, ps, cwd, getModel) {
  const hits = invocations(cmd, ps, 'gh', ['pr'], ['review', 'comment']);
  const isPost = hits === null ? /\bgh\s+pr\s+(?:review|comment)\b/.test(cmd) : hits.length > 0;
  if (!isPost) return 0;
  const model = getModel();
  const text = postedText(cmd, ps, callDir(cmd, ps, cwd, ['review', 'comment']));
  const claimed = modelLine(text);
  if (claimed && model !== null && tier(claimed) !== tier(model)) {
    return block(`the text says \`Model: ${claimed}\`, the transcript says this session runs on ${model}. Write the model it ran on.`);
  }
  // the review block's model is a claim too (helpers/review-block.cjs): it cannot name a stronger model than ran
  const blk = RB.parse(text);
  if (blk && model !== null && tier(blk.model) !== tier(model)) {
    return block(`the review block says \`model=${blk.model}\`, the transcript says this session runs on ${model}. Write it again with scripts/review-post.py --model <the model it ran on>.`);
  }
  const content = !!blk && RB.CONTENT_KINDS.includes(blk.kind);
  const approves = hits === null ? /\bgh\s+pr\s+review\b[^\n]*\s(?:--approve|-a)\b/.test(cmd)
    : hits.some((w) => w[2] === 'review' && (w.includes('--approve') || w.includes('-a')));
  if (!approves) return checkReviewComment(cmd, text, blk);
  // a content review block was checked by its writer (scripts/review-post.py): the four lines are not read again
  const gone = content ? [] : missing(text);
  if (!claimed && !content) gone.push('Model');
  if (gone.length) return block(`an approval needs a content review, not only a function or OS check - missing: ${gone.join(', ')}.\n` +
    `Each a real answer (at least ${MIN_ANSWER} characters):\n${QUESTIONS}\n${WRITER}\n` +
    'Why: operator order 2026-11-10 - review how a change is built and how it fits the whole, in small portions on ' +
    'every side, so the coherence scan and the full audit do not have to find it later.');
  const t = target(cmd, 'review');
  let pr = null;
  if (t) { try { pr = readPr(t.repo, t.nr); } catch (e) { /* below */ } }
  if (!pr) { console.error('content-review-gate: PR unreadable, review model not checked against its risk'); return 0; }
  const risk = RISKS[prRisk(pr)];
  const least = need(risk, 'review');
  if (tier(model || claimed || (blk && blk.model)) < least) return block(`${t.repo}#${t.nr} has risk ${risk}; it is reviewed with at least ${CFG.tiers[least]}, ` +
    `this review runs on ${model || claimed || (blk && blk.model)}.\n` + HANDOFF.replace('<tier>', CFG.tiers[least]).replace(/build/g, 'review'));
  return 0;
}

/**
 * CHECK 3b — a review posted as a COMMENT (an OS hand review on a PR another instance wrote) carries the content lines
 * in the form `missing()` reads, held at posting time. Measured 2026-11-12 on agent-brain #473: the Windows review held
 * fit, design and cost in one heading line ("fit: yes, design: partly, cost: low"); `missing()` read Fit and Design
 * as absent, and nothing said so until the train merge would block - 30 of 33 PRs of that train had no counted review.
 */
function checkReviewComment(cmd, text, blk) {
  // ONE WRITER (2026-12-11): a content review block was written and checked by scripts/review-post.py - its findings are
  // a counted field and its four lines were checked at write time, so neither 3c nor 3b reads its prose. An OS-only
  // block is no content review: 3b still asks for the lines on another instance's PR (below).
  if (blk && RB.LABEL_KINDS.includes(blk.kind)) return 0;
  // CHECK 3c - a review that counts findings writes each in the form the merge gate reads (Windows review of #591,
  // 2026-11-18: four first-round reviews that day said "One finding, measured" / "One finding, read from the code" and
  // would not have held a merge - none carried `**Finding (builder ...)`).
  const { FINDING_FORM_RX } = require('./merge-request-gate.cjs');
  const isReview = /\bcontent review\b/i.test(text) || /^\s*Fit:/m.test(text);
  // A count of zero ("0 finding(s)" quoted from a tool) and a finding the same sentence calls fixed, closed or resolved
  // are no open finding (Windows instance, 2026-12-02: two clean OK reviews and one heavy-metal comment held).
  const sentences = String(text).split(/(?<=[.!?;])\s+|\n+/);
  // a negation up to three words before the fix word is no fix: "not (yet) fixed", "have not been fixed",
  // "aren't fixed", "never fixed", "neither of them fixed", "no longer closed" (train review 2026-12-06, note 3)
  const fixedHere = (s) => /\b(?:fixed|closed|resolved)\b/i.test(s)
    && !/(?:\b(?:not|never|neither|no\s+longer)\b|n't\b)(?:\s+[\w'-]+){0,3}?\s+(?:fixed|closed|resolved)\b/i.test(s);
  // A review that says in one sentence that ALL its counted findings are closed ("both findings ... closed where they
  // arose") counts closed findings everywhere else too (Windows instance, 2026-12-11, second case after "#949
  // finding": "the follow-up of exactly our two findings, nothing else" held a clean approve on #974).
  const allClosed = sentences.some((s) => fixedHere(s)
    && /\b(?:both|all|each|every|the\s+(?:two|three|four|five|[1-9]\d*))\b(?:\s+[\w#'-]+){0,4}?\s+findings?\b/i.test(s));
  // ... but only a count that REFERS BACK to them ("exactly our two findings", "those two findings") - a fresh count
  // ("Two findings in this diff") beside a closing sentence about an earlier round is open (Windows review of #978).
  const refersBack = (s) => /\b(?:our|those|these|the\s+same|both|said|them|the\s+(?:two|three|four|five|[1-9]\d*))\b/i.test(s);
  // a PR or issue number before the word is no count: "closes the #949 finding" (Windows review of #978)
  const counts = sentences.some((s) =>
    /\b(?:one|two|three|four|five|(?<!#)[1-9]\d*)\s+(?:non-blocking\s+|blocking\s+)?findings?\b/i.test(s) && !fixedHere(s)
    && !(allClosed && refersBack(s)));
  if (isReview && counts && !FINDING_FORM_RX.test(text)) {
    return block('this review counts findings but writes none in the form the merge gate reads. Write each one as '
      + '`**Finding (builder: <who builds the fix>) - <what>**` (add `non-blocking` inside the parentheses when it does '
      + 'not hold the merge), at the head it was measured on.\nWhy: 2026-11-18 - four reviews stated a finding in prose, '
      + `and merge-request-gate would have let each PR through.\n${WRITER} `
      + '--finding "<who builds the fix>" blocking|non-blocking "<what>" (one per finding)');
  }
  const { handReview } = require('./os-review.cjs');
  const reviewer = ['macOS', 'Windows', 'Linux'].map((os) => handReview(text, os)).find(Boolean);
  if (!reviewer) return 0;
  const t = target(cmd, 'comment') || target(cmd, 'review');
  let pr = null;
  if (t) { try { pr = readPr(t.repo, t.nr); } catch (e) { /* below */ } }
  if (!pr) { console.error('content-review-gate: PR unreadable, review form not checked'); return 0; }
  // A merge train's OS check is the one hand check at its head; the content reviews belong to its members (CHECK 4
  // reads them there). Windows review of #508, 2026-11-12: without this the train's OS OK would be held.
  if (/^\s*##\s*Merge train\b/.test(String(pr.body || ''))) return 0;
  const author = (KEY_RX.exec(String(pr.body || '')) || [])[1];
  if (author && author.toLowerCase() === String(reviewer).toLowerCase()) return 0;   // the author's own OS check
  const gone = missing(text);
  if (!modelLine(text)) gone.push('Model');
  if (!gone.length) return 0;
  return block(`this comment is an OS review of ${t.repo}#${t.nr} by another instance, but the content review the merge counts is missing: `
    + `${gone.join(', ')}.\nEach on a line of its own, at least ${MIN_ANSWER} characters (a heading like "fit: yes, design: partly" is not read):\n`
    + QUESTIONS + `\nThe ${writerTail('content+os --os <the OS>')}\nWhy: 2026-11-12 - a review in another form was posted, counted nowhere, and found only at the train merge.`);
}

/**
 * ONE REVIEW ROUND (operator, translated - 2026-12-08: "a review of the whole train by the second side"; 2026-12-10:
 * "no loose features, the review traceable"). PRs merge into RELEASE_BRANCH on the author's lint and their CI, with no review
 * of their own (checkMerge). The release PR RELEASE_BRANCH -> main is where the content is judged: ONE content review
 * by an instance other than the release PR's author, signing the current head of the release branch (the sha reading
 * of the train-head rule), whose model meets the release PR's risk, whose `Verdict:` is not negative, and which carries
 * a line per manifest member: `- #<n>: approve|changes-requested - <reason>`. The newest such review decides. A member
 * without its line, or with changes-requested, holds the merge; no member's own review stands in for it.
 * Measured 2026-12-10: the per-PR demand cost every PR 2-3 Windows review rounds before it reached the train.
 */
const RELEASE_BRANCH = 'train/next';
const MEMBER_VERDICT_RX = /^\s*(?:[-*]\s*)?(?:\*\*)?#(\d+)(?:\*\*)?\s*:\s*(?:\*\*)?(approve|changes[\s_-]*requested)(?:\*\*)?\s*[-–—:]\s*(.*)$/i;
/** The member verdict lines of a review (prose only, the last per member wins): { <n>: { ok, line } }. A line whose
 * reason is shorter than 10 characters is no verdict. */
function memberVerdicts(text) {
  const out = {};
  for (const l of proseLines(text)) {
    const m = MEMBER_VERDICT_RX.exec(l);
    if (m && m[3].replace(/\*\*/g, '').trim().length >= 10) out[m[1]] = { ok: /^approve$/i.test(m[2]), line: l.trim() };
  }
  return out;
}
/**
 * ANSWERED BY A FOLLOW-UP (operator 2026-12-22, translated: "a formality must not block us"). Release 2.1.18: five members
 * held by changes-requested, every finding fixed in two later members, both approved by the side that had asked for the
 * changes - and the release waited for a formal line per member that nobody writes. A held member now counts as reviewed
 * when EVERY key that holds it did so at the member's merged head (what was merged was read) and approved another member
 * of this release later, at that member's merged head, both on a model the HELD member's risk allows, and that follow-up says it
 * answers the member: a member line `#<n>: approve - <reason>` in the approve, or a body line `Follow-up to ... #<n>` when
 * the hold counts exactly ONE blocking finding in its review block. With more, or with no count, the body line does not
 * say which of them the follow-up closes, so only the reviewer's own member line does.
 * ONE finding means one in all: a second objection of that key at the merged head, one written after the hold, or one
 * about the member in the release PR's thread takes the body line away, and only the member line answers.
 * Not when an approve of that key there says the member is open (saysOpen) or carries a blocking finding that names it,
 * nor when the key wrote anything later in either thread that is not a plain approve, or anything later in the release
 * PR's thread that names the member and does not approve it - at whatever head (second macOS read of #1210: an objection
 * at the previous release head was read by nobody once the head had moved). A comment without a key counts for the key
 * whose login posted it.
 * LIMIT (named): an objection in the approve is found by English words (saysOpen); one in another language is not.
 * LIMIT (named): a post of the holding side on the release PR that only names the member (where its fix went, a question)
 * counts as an objection; a member line of that side clears it (delta review of #1210).
 * LIMIT (named): the body is read as it stands at the merge, so an author can add the `Follow-up to` line after the
 * approve. The author and the merger are one side, which can also pass this check by its marker; GitHub keeps the edit.
 */
const FOLLOW_UP_RX = /^\s*(?:[-*]\s+)?(?:\*\*)?follow-up to\b/i;
// A body line that limits itself ("the non-blocking findings of #7", "its docs only", "the gate finding goes into a later
// PR") does not say that the BLOCKING finding is answered (Windows review of #1210, rows X1 and X10).
const SCOPED_RX = /\b(?:non-?\s?blocking|only|partly|partially|part|parts|some|later|except|excluding|without|besides|docs?|minor|nits?|remaining|rest|not|no)\b/i;
const answersInBody = (body, n) => proseLines(body).some((l) => FOLLOW_UP_RX.test(l) && namesPr(l.split(/\.\s/)[0], n) && !SCOPED_RX.test(l));
const namesPr = (s, n) => new RegExp(`(?<![\\w/])#${n}(?!\\w)`).test(s);
const OPEN_RX = new RegExp('\\b(?:still|remain(?:s|ing)?|open|outstanding|pending|stands|part(?:ly|ially)|un(?:resolved|answered|fixed|addressed))\\b' +
  "|(?:\\b(?:not|never|neither|none|cannot)\\b|n['\u2019]t\\b)(?:\\s+[\\w'-]+){0,3}?\\s+(?:answer|fix|clos|resolv|address|handl|met\\b|done\\b)" +
  "|\\b(?:needs?|lacks?|misses|missing)\\b|\\b(?:not|never|no)\\s+(?:a\\s+)?(?:part|read|check|look|cover|review|judg|in\\s+scope)", 'i');
/** Does a review say member <n> is open: a `#<n>: changes-requested` line, or a sentence naming it that says so, itself
 * or in the sentence after it ("#7: one of two is fixed. The other is still open."). */
function saysOpen(text, n) {
  const lines = proseLines(text);
  if (lines.some((l) => new RegExp(`^\\s*(?:[-*]\\s*)?\\**#${n}\\**\\s*:\\s*\\**changes\\b`, 'i').test(l))) return true;
  // the member's own approve line is read too: "#7: approve - one of the two is fixed here, the other is still open"
  if (lines.some((l) => (MEMBER_VERDICT_RX.exec(l) || [])[1] === n && OPEN_RX.test(l))) return true;
  if (lines.some((l) => blockingForm(l) && namesPr(l, n))) return true;
  const s = lines.filter((l) => (MEMBER_VERDICT_RX.exec(l) || [])[1] !== n)
    .map((l) => (/^\s*(?:[-*|]|\d+[.)]\s|#{1,6}\s|[A-Z]\w*:)/.test(l) ? '\n' : ' ') + l.trim()).join('').split(/\n|(?<=[.!?])\s+/);
  return s.some((x, i) => namesPr(x, n) && OPEN_RX.test(`${x} ${s[i + 1] || ''}`));
}
/** Does the text write a finding in the form merge-request-gate reads, not marked non-blocking? */
const blockingForm = (text) => String(text || '').split(/\r?\n/).some((l) => require('./merge-request-gate.cjs').FINDING_FORM_RX.test(l) &&
  !/finding[^)\n]*non-blocking/i.test(l));
const PLAIN_OK_RX = /\bverdict\s*(?::|\s[-\u2013\u2014])\s*(?:ok(?:ay)?|approved?)(?:\s+at\s+[0-9a-f]{7,40})?\W*$/i;
/** `held` and every entry of `others` = { p, sha, own: reviewed(p), good: reviewed at its merged head }; `release` = the
 * release PR. */
function answeredBy(n, held, others, release) {
  const least = need(RISKS[prRisk(held.p)], 'review');
  const text = (c) => String((c && c.body) || '');
  const login = (c) => ((c && c.author && c.author.login) || '').toLowerCase();
  return held.own.held.length > 0 && held.own.held.every((h) => namesSha(h.t, held.sha) && tier(modelLine(h.t)) >= least &&
    others.some((m) => m.good && m.own.okBy.some((o) => {
    if (o.key !== h.key || !namesSha(o.t, m.sha) || tier(modelLine(o.t)) < least) return false;
    const theirs = (p) => [...(p.comments || []), ...(p.reviews || [])].filter((c) => {
      const k = KEY_RX.exec(text(c));
      return k ? k[1].toLowerCase() === h.key : login(c) === login(h.c);
    });
    const plain = (c) => PLAIN_OK_RX.test(String(verdictLine(text(c)) || '').replace(/[*`]/g, '')) && !saysOpen(text(c), n) &&
      !require('./merge-request-gate.cjs').FINDING_FORM_RX.test(text(c));
    // what the key says about the member on the release PR: its member verdict there, else any sentence that names it
    const onRelease = theirs(release).filter((c) => {
      const b = RB.parse(text(c));
      const mv = memberVerdicts(text(c))[n] || (b && RB.memberVerdicts(b)[n]);
      return mv ? !mv.ok : proseLines(text(c)).some((l) => namesPr(l, n)) && !plain(c);
    });
    const line = memberVerdicts(o.t)[n];
    const one = (RB.parse(text(h.c)) || {}).findings === 1 && !onRelease.length && !theirs(held.p).some((c) => c !== h.c &&
      (negative(verdictLine(text(c))) || blockingForm(text(c))) && (namesSha(text(c), held.sha) || (when(c) || '9') >= when(h.c)));
    if (!(line && line.ok) && !(one && answersInBody(m.p.body, n))) return false;
    if (onRelease.some((c) => (when(c) || '9') >= when(o.c))) return false;
    const approves = (c) => { const v = verdictLine(text(c)); return !!v && !negative(v); };
    if (theirs(m.p).some((c) => (c === o.c || approves(c)) && saysOpen(text(c), n))) return false;
    // the hold itself stands in this list too: an approve that is not newer than it answers nothing
    return ![...theirs(held.p), ...theirs(m.p)].some((c) => c !== o.c && (when(c) || '9') >= when(o.c) && !plain(c));
  })));
}
/**
 * ALTERED MERGES (Windows review of the per-member verdict, hole 4, 2026-12-10): a member's merge commit whose tree is not
 * the clean merge of its two parents carries changes of its own - a conflict resolution or an edit made in the merge -
 * that no member review saw. Returns the full shas of such merges on the first-parent line base..head. A merge git
 * cannot merge cleanly (merge-tree exit 1) counts as altered: its resolution is the merge's own change.
 */
function alteredMerges(dir, base, head) {
  const git = (a) => execFileSync('git', ['-C', dir, ...a], { encoding: 'utf8', timeout: 10000, stdio: ['ignore', 'pipe', 'ignore'] }).trim();
  const out = [];
  for (const line of git(['rev-list', '--merges', '--first-parent', '--parents', `${base}..${head}`]).split('\n').filter(Boolean)) {
    const [m, p1, p2] = line.split(' ');
    if (!p2) continue;
    let clean = '';
    try { clean = git(['merge-tree', '--write-tree', p1, p2]).split('\n')[0]; } catch (e) { clean = ''; }  // CHECK-OK: exit 1 = conflicts; the empty tree id never equals the merge's tree, so it counts as altered
    if (clean !== git(['rev-parse', `${m}^{tree}`])) out.push(m);
  }
  return out;
}

function checkRelease(t, pr, members, cmd, ps, cwd) {
  const head = String(pr.headRefOid || '').toLowerCase();
  const dir = callDir(cmd, ps, cwd, ['merge']);
  const commits = head ? trainCommits(dir, head) : null;
  const form = `one content review by another instance at the ${RELEASE_BRANCH} head: the four lines, \`Model:\`, a \`Verdict:\` ` +
    `naming the head sha, and per member a line \`- #<n>: approve|changes-requested - <reason>\` (${DOC}, "Merge trains")`;
  if (!head || !commits) return block(`${t.repo}#${t.nr} - the release head ${head.slice(0, 7) || '(unreadable)'} is not readable in ${dir} ` +
    `(fetch ${RELEASE_BRANCH} there), so its review cannot be read.`);
  // The members come from the branch, not from the body (Windows review of #938, N2: a body listing #7 while the train
  // carried #8 passed). helpers/train-members.cjs reads every PR merge on the first-parent line since main; the release
  // wagon (`chore: release X.Y.Z`) is the one plain commit allowed on top; any other plain commit is a member nobody
  // reviewed. The body's list must equal the branch's.
  let fromGit;
  try { fromGit = require('./train-members.cjs').members(dir, 'origin/main', head); }
  catch (e) { return block(`${t.repo}#${t.nr} - the members of ${head.slice(0, 7)} are not readable from git in ${dir} (fetch main and ${RELEASE_BRANCH} there).`); }  // CHECK-OK: fail-closed - an unreadable member list holds the merge
  const plain = fromGit.other.filter((o) => !/^[0-9a-f]{7} chore: release \d+\.\d+\.\d+\b/.test(o));
  if (plain.length) return block(`${t.repo}#${t.nr} - ${RELEASE_BRANCH} carries commits that came in without a PR merge, so no review covers them:\n  ${plain.join('\n  ')}`);
  const git = fromGit.out.map((l) => (/^- #(\d+)/.exec(l) || [])[1]).filter(Boolean);
  const notInBody = git.filter((n) => !members.includes(n)), notInGit = members.filter((n) => !git.includes(n));
  if (notInBody.length || notInGit.length) {
    return block(`${t.repo}#${t.nr} - the body's member list is not the branch's:` +
      (notInBody.length ? ` on the branch, missing in the body: ${notInBody.map((n) => '#' + n).join(', ')};` : '') +
      (notInGit.length ? ` in the body, not on the branch: ${notInGit.map((n) => '#' + n).join(', ')};` : '') +
      ` write the list release.sh prints (helpers/train-members.cjs).`);
  }
  const author = ((KEY_RX.exec(String(pr.body || '')) || [])[1] || '').toLowerCase();
  const at = trainReviews(pr, head, commits).filter((r) => r.key !== author && r.head);
  // A release-named commit is let through by its subject alone above; with no review at the head nothing else reads it
  // (macOS release review of 2.1.14: a one-line gate change committed as `chore: release 2.1.15` passed). Its diff is
  // judged by the one release-only reader; anything beyond text and version needs a review at the head.
  if (!at.length) {
    for (const o of fromGit.other) {
      const sha = o.split(' ')[0];
      const j = require('./release-only.cjs').releaseOnlyRange(dir, `${sha}^`, sha);
      if (j.ok !== true) return block(`${t.repo}#${t.nr} - the release commit ${o} is not release-only (${j.why}), and no review at the head ${head.slice(0, 7)} saw it. A review at the head judges it, or the change goes in through its own PR.`);
    }
  }
  // The whole train reviewed by both sides, the way open (operator 2026-12-11, translated: "the complete train must simply
  // be reviewed in content by both sides; how exactly I do not want to fix rigidly - maybe a head review is one scenario;
  // you must make sure nothing slips through; a blunt head duty is not needed"). A review at the head is ONE way: when
  // there is one, its verdict and its member lines count; every member it does not judge needs its own review.
  const r = at.length ? at.sort((a, b) => b.pos - a.pos)[0] : null;
  const least = need(RISKS[prRisk(pr)], 'review');
  if (r && tier(modelLine(r.t)) < least) return block(`${t.repo}#${t.nr} - the newest review at the head (${r.key}) runs below ${CFG.tiers[least]}.`);
  if (r && negative(r.line)) {
    // a review block names the members it holds (its writer refuses an approve over a changes-requested member)
    const held = r.block ? Object.values(RB.memberVerdicts(r.block)).filter((m) => !m.ok).map((m) => m.line) : [];
    return block(`${t.repo}#${t.nr} - the newest review at the head (${r.key}) says "${r.line}".` +
      (held.length ? `\n  changes requested:\n    ${held.join('\n    ')}` : ''));
  }
  // a review block's members field is the member verdict; no member line of its prose is read then
  const v = r ? (r.block ? RB.memberVerdicts(r.block) : memberVerdicts(r.t)) : {};
  // ROLLING (operator 2026-12-10, "Rollend + Kopf-Delta (Recommended)"): the other side reviews each member as it lands;
  // a member without a line in the head review is covered by its OWN review by another instance that names the head
  // the member was merged with. A head review is one way, not a duty: without one, the release commit is judged
  // release-only above and every member needs its own review.
  let gone = members.filter((n) => !v[n]);
  let unread = [], held = [];
  if (gone.length) {
    // the judged members are read too, last: one of them can be the follow-up that answers a held member
    const read = readPrs(t.repo, [...gone, ...members.filter((n) => v[n])]);
    const st = {};
    for (const n of members) {
      const p = read[n];
      const sha = String((p && p.headRefOid) || '').toLowerCase();
      // a member is a PR INTO the release branch; anything else read here (the release PR itself) covers nothing
      if (!p || !sha || String(p.baseRefName || '') !== RELEASE_BRANCH) continue;
      const own = reviewed(p);
      st[n] = { p, sha, own, good: own.ok && own.oks.some((x) => namesSha(x, sha)) };
    }
    gone = gone.filter((n) => !(st[n] && (st[n].good || answeredBy(n, st[n], members.filter((m) => m !== n && st[m]).map((m) => st[m]), pr))));
    held = gone.filter((n) => st[n] && st[n].own.held.length);
    unread = gone.filter((n) => !read[n]);
    // a held member's follow-up may be the one that was not read
    if (held.length) unread = members.filter((n) => !read[n]);
  }
  const none = gone.filter((n) => !held.includes(n) && !unread.includes(n));
  const no = members.filter((n) => v[n] && !v[n].ok).map((n) => v[n].line);
  if (!gone.length && !no.length) {
    // A merge that carries its own change is judged only when the release review names it (its sha, 7+ hex).
    let altered;
    try { altered = alteredMerges(dir, 'origin/main', head); }
    catch (e) { return block(`${t.repo}#${t.nr} - the merges of ${head.slice(0, 7)} are not readable in ${dir}, so a merge with changes of its own cannot be ruled out.`); }  // CHECK-OK: fail-closed
    const unseen = altered.filter((m) => !r || !new RegExp(`\\b${m.slice(0, 7)}`, 'i').test(r.t));
    if (!unseen.length) return 0;
    return block(`${t.repo}#${t.nr} - ${unseen.length} merge(s) on ${RELEASE_BRANCH} carry changes of their own (a conflict ` +
      `resolution or an edit in the merge), which no member review saw:\n  ${unseen.map((m) => m.slice(0, 7)).join('\n  ')}\n` +
      `The release review names each such merge sha with its judgment, or the member is merged again cleanly.`);
  }
  return block(`${t.repo}#${t.nr} - ${r ? `the review at the head by ${r.key} does not judge every member` : `no review at the head ${head.slice(0, 7)}, and not every member has its own review by another instance at the head it was merged with`}:\n` +
    (none.length ? `  no verdict line: ${none.map((n) => '#' + n).join(', ')}\n` : '') +
    (held.length ? `  held by the member's own review: ${held.map((n) => '#' + n).join(', ')} - lifted by an approve of the same side in ` +
      `that thread, or on a later member of this release whose body has a line \`Follow-up to #<n>\` (more than one blocking finding: a line ` +
      `\`#<n>: approve - <reason>\` in that approve)\n` : '') +
    (unread.length ? `  not read from GitHub (their reviews are unknown, not missing - run the same merge again): ${unread.map((n) => '#' + n).join(', ')}\n` : '') +
    (no.length ? `  changes requested:\n    ${no.join('\n    ')}\n` : '') +
    `Fix in a PR into ${RELEASE_BRANCH}; the same reviewer re-checks only the delta and posts the review again at the new ` +
    `head with a line for every member. Needed: ${form}.\nThe ${writerTail('release')} ` +
    '--member <n> approve|changes-requested "<reason>" (one per member)');
}

// `gh pr merge` flags that take a value: their value is never read as a method flag.
const GH_MERGE_VALUE = new Set(['-A', '--author-email', '-b', '--body', '-F', '--body-file', '--match-head-commit', '-t', '--subject', '-R', '--repo']);
const PFLAG_TRUE = /^(1|t|T|TRUE|true|True)$/;
/** The merge methods one parsed `gh pr merge …` call asks for, the way gh's flag parser reads them: long flags with an
 * optional `=bool`, combined short flags (`-sd`), and a value-taking short flag ending the cluster (`-Ro/r`). */
function mergeMethods(w) {
  const got = new Set();
  const SHORT = { m: 'merge', s: 'squash', r: 'rebase' };
  for (let i = 3; i < w.length; i++) {
    const a = w[i];
    if (a === '--') break;
    if (a.startsWith('--')) {
      const eq = a.indexOf('=');
      const f = eq < 0 ? a : a.slice(0, eq);
      if (GH_MERGE_VALUE.has(f)) { if (eq < 0) i++; continue; }
      const m = /^--(merge|squash|rebase)$/.exec(f);
      if (m && (eq < 0 || PFLAG_TRUE.test(a.slice(eq + 1)))) got.add(m[1]);
      continue;
    }
    if (!/^-./.test(a)) continue;
    for (let k = 1; k < a.length; k++) {
      const c = a[k];
      if (SHORT[c]) {
        if (a[k + 1] === '=') { if (PFLAG_TRUE.test(a.slice(k + 2))) got.add(SHORT[c]); break; }
        got.add(SHORT[c]);
      } else if (GH_MERGE_VALUE.has('-' + c)) { if (k === a.length - 1) i++; break; }
    }
  }
  return got;
}

function checkMerge(cmd, ps, cwd) {
  if (!/\bmerge\b/i.test(cmd)) return 0;
  const all = require('./merge-targets.cjs').targets(cmd, ps, cwd);   // the one reader of a merge target (review of #1057)
  if (!all.length && !all.unread.length) return 0;
  const hits = invocations(cmd, ps, 'gh', ['pr'], ['merge']);   // its words, for the merge method
  if (!all.length) { console.error('content-review-gate: no repo and number in the command, nothing checked'); return 0; }
  for (const t of all) { const rc = checkMergeOf(t, hits, cmd, ps, cwd); if (rc) return rc; }
  return 0;
}

function checkMergeOf(t, hits, cmd, ps, cwd) {
  let pr;
  // Held, not passed: on a slow GitHub the review demand vanished in silence (stderr of a passing gate is not shown).
  try { pr = readPr(t.repo, t.nr); } catch (e) {  // CHECK-OK: an unreadable PR is held, not passed
    return block(`${t.repo}#${t.nr} could not be read from GitHub (${String(e.code || e.stderr || e.message).trim().split('\n')[0].slice(0, 120)}), so ` +
      'no review of it is checked. Run the same merge again once `gh pr view` answers.');
  }
  // ONE REVIEW ROUND (operator 2026-12-08/12-10): a PR into the release branch is judged by the author's lint and its
  // CI only; its content is judged once, at the release PR (checkRelease below).
  if (String(pr.baseRefName || '') === RELEASE_BRANCH) {
    // A member enters train/next as a MERGE commit: the release reads its members from those (train-members.cjs) and
    // refuses every other commit - but only at the release, when the branch can no longer be changed without a rewrite
    // (release 2.1.14, #994 squash-merged). The wrong merge method is refused here, before anything is written.
    // Read from the parsed words (quotes, comments, `;`/`&&` neighbours, PowerShell and `bash -c` handled by the shared
    // tokenizer); only an unparseable command (a heredoc) falls back to the raw text, quotes and comments taken out.
    // Only this PR's calls: a `--squash` of another PR in the same command held this one, and the text named the wrong PR
    // (review of #1231). A call whose number the words do not give (a variable) could be this PR's and still counts.
    const { mergeTarget } = require('./merge-targets.cjs');
    const target = (w) => mergeTarget(w) || mergeTarget([...w, '-R', t.repo]);
    const own = (hits || []).filter((w) => {
      const c = target(w);
      return !c || (c.nr === String(t.nr) && c.repo.toLowerCase() === t.repo.toLowerCase());
    });
    const byMerge = (w) => { const m = mergeMethods(w); return m.size === 1 && m.has('merge'); };
    const ok = !own.length   // none: the call stands in a text these words do not reach (a trap)
      ? (() => {
        // beside other calls the raw line answers with THEIR method too: the calls that may be this PR's are asked as well,
        // read with the quotes taken off (`trap 'gh pr merge 6 --squash' EXIT; gh pr merge 5 --merge`, review of #1279)
        const calls = !(hits || []).length ? [] : [...String(cmd).replace(/["']/g, '').matchAll(/\bgh(?:\.exe)?\s+pr\s+merge\b([^\n;&|]*)/gi)].map((m) => ` ${m[1]} `)
          .filter((x) => { const n = /\s#?(\d+)\s|\/pull\/(\d+)/.exec(x); return !n || (n[1] || n[2]) === String(t.nr); });
        const bare = String(cmd).replace(/"[^"]*"|'[^']*'/g, '""').replace(/(^|\s)#.*$/gm, '$1');
        const merges = (x) => /(^|\s)(--merge|-[a-z]*m[a-z]*)(?=\s|$)/.test(x) && !/(^|\s)(--squash|--rebase|-[a-z]*[sr][a-z]*)(?=\s|=|$)/.test(x);
        return merges(bare) && (!calls.length || merges(calls.join(' ')));   // both: the line's answer as before, and theirs
      })()
      : own.every(byMerge);
    if (!ok) {
      const named = own.filter(target);   // its own calls are right: the wrong one names its PR by a variable
      const other = named.length && named.every(byMerge)
        ? ' The call held here names its PR by a variable, so it may be another PR than this one.' : '';
      return block(`${t.repo}#${t.nr} - a PR into ${RELEASE_BRANCH} is merged with a merge commit, named as the one method ` +
        '(`gh pr merge --merge`); a squash or rebase leaves a commit no member review can be read from, and the release holds on it.' + other);
    }
    console.error(`content-review-gate: ${t.repo}#${t.nr} goes into ${RELEASE_BRANCH} - no review of its own; the release PR's review judges it`);
    return 0;
  }
  // The release PR is recognised by its branches, never by its body's first line (Windows review of #938, N1: one line
  // above the manifest heading sent it to the single-PR path, which asks for no member line).
  const release = String(pr.headRefName || '') === RELEASE_BRANCH && String(pr.baseRefName || '') === 'main';
  const train = release || /^\s*##\s*Merge train\b/m.test(String(pr.body || ''));
  // members are manifest lines (`- #N <branch> <sha>`), never a note line "- #N: …" or a left-out "- #N (conflicts …)" (merge
  // train 2.1.6: release-preflight read train #510's notes as members; this reader had the same loose form)
  // ONE pattern with release-preflight.sh (#574 review): the form merge-train.sh writes, `- #N <branch> <sha>` with 7-40
  // hex and nothing after it, read only above "Left out:".
  const contains = String(pr.body).split(/^Left out:/m)[0];
  const members = train ? [...contains.matchAll(/^- #(\d+) \S+ [0-9a-f]{7,40}[ \t]*$/gm)].map((m) => m[1]) : [t.nr];
  // a train whose body names no member in that form is not "nothing to review" - it is unread (Windows review of #587,
  // 2026-11-19: a short sha below 7 hex merged unchecked)
  if (train && !members.length) {
    return block(`${t.repo}#${t.nr} - a merge train whose body names no member in the form \`- #N <branch> <sha>\` (7-40 hex), ` +
      'so no member review could be read. Write the members as merge-train.sh writes them, or add `# CONTENT-REVIEW-OK: <why>`.');
  }
  if (release) return checkRelease(t, pr, members, cmd, ps, cwd);
  const open = [], held = [], moved = [];
  const read = train ? readPrs(t.repo, members) : {};
  // REVIEWS READ AT BUILD (2026-12-07): merge-train.sh writes each member's review as read at build time
  // (helpers/member-verdicts.cjs). A member unreadable NOW counts on that record when the record was read for this very
  // train head and names the member at its manifest sha - a malfunction report, not a hold (2026-12-03: thirteen
  // "unreadable" members held train #711, a marker passed it). Members read now are judged live, as before.
  const built = train ? require('./member-verdicts.cjs').parse(pr.body) : null;
  const shaOf = {};
  for (const m of contains.matchAll(/^- #(\d+) \S+ ([0-9a-f]{7,40})[ \t]*$/gm)) shaOf[m[1]] = m[2].toLowerCase();
  const fromBuild = (n) => {
    const r = built && built.head === String(pr.headRefOid || '').toLowerCase() && built.ok[n];
    return r && shaOf[n] && (r.sha.startsWith(shaOf[n]) || shaOf[n].startsWith(r.sha)) ? r : null;
  };
  for (const n of members) {
    let p = pr;
    if (train) {
      p = read[n];
      if (!p) {
        const b = fromBuild(n);
        if (b) { console.error(`content-review-gate: malfunction - #${n} unreadable now; counted on the review by ${b.key} read at the train's build`); continue; }
        open.push(`#${n} (unreadable)`); continue;
      }
    }
    const r = reviewed(p);
    if (r.ok) {
      // TRAIN HEAD: a member not reviewed at its own head needs the review at the train head (see uncovered())
      if (train && !r.oks.some((x) => namesSha(x, String(p.headRefOid || '').toLowerCase()))) moved.push({ n, p });
      continue;
    }
    if (r.held.length) held.push(...r.held.map((h) => `#${n}: instance ${h.key} - "${h.line}"`));
    // a release commit (changelog text and the version line only) carries no behaviour to review: the reviews of the
    // head it sits on count (helpers/release-only.cjs; 2026-12-03, release 2.1.8 asked a review of identical code)
    else if (releaseOnly(t.repo, n)) continue;
    // ONE review round per train (operator 2026-12-08, translated: "a review of the whole train by the second side ... at best
    // only one review round of the whole train"): a member with no review of its own is covered by the review at the train
    // head, the same rule as a member that moved after its review (uncovered()). Measured 2026-12-08: train #832 carried 71
    // of 77 members without an own review, and this gate would have held all 71 - one more round per member.
    // ...but only a member whose author is known (its instance key): a keyless member's train-head review cannot be told
    // apart from one by its own author, so with no review of its own it stays held (Windows review of #874, gap 1).
    else if (train && KEY_RX.test(String(p.body || ''))) moved.push({ n, p, none: true });
    else if (train) open.push(`#${n} (no review of its own and no instance key in its body - the train-head review cannot tell its author)`);
    else open.push(`#${n} (risk ${RISKS[prRisk(p)]}, review on ${CFG.tiers[need(RISKS[prRisk(p)], 'review')]} or above)`);
  }
  let stale = [], amb = [];
  if (moved.length) {
    const head = String(pr.headRefOid || '').toLowerCase();
    const dir = callDir(cmd, ps, cwd, ['merge']);
    const commits = head ? trainCommits(dir, head) : null;
    const reviews = commits ? trainReviews(pr, head, commits) : [];
    amb = [...new Set(reviews.flatMap((r) => r.amb))];
    stale = moved.map(({ n, p, none }) => ({ n, why: uncovered(p, { head, dir, commits, reviews }, none) })).filter((m) => m.why)
      .map((m) => `#${m.n}: ${m.why}`);
  }
  const staleText = stale.length ? `Not covered at the train head (moved after their own review, or none of their own):\n  ${stale.join('\n  ')}\n` +
    (amb.length ? `Not read (an ambiguous sha prefix on the train branch): ${amb.join(', ')}.\n` : '') +
    'They count once ONE content review by another instance on the train PR names the current train head sha (7+ hex) with ' +
    'a `Verdict:` that is not negative, and each member\'s head is in that train head. Fix on the member branches, rebuild ' +
    `the train, then ask for that one review at the new head - never one per member (${DOC}, "Merge trains").\n` : '';
  if (held.length) {
    return block(`${t.repo}#${t.nr} - the latest content review says the change is not ready:\n  ${held.join('\n  ')}\n` +
      'What lifts it: a later content review with a positive verdict as its last `Verdict:` line (e.g. `Verdict: OK at <sha>`), ' +
      'or `# CONTENT-REVIEW-OK: <why>` in the call.' + (open.length ? `\nAlso without a content review: ${open.join(', ')}.` : '') +
      (staleText ? `\n${staleText}` : ''));
  }
  if (!open.length && !stale.length) return 0;
  if (!open.length) return block(`${t.repo}#${t.nr} - ${staleText}Why: 2026-11-28 - a member that moved after its review merged on the stale review.`);
  return block(`${t.repo}#${t.nr} - no content review by another instance on: ${open.join(', ')}.\n` + staleText +
    `A merge needs, besides the OS and CI checks, a review (with its instance key, not the author's) carrying:\n${QUESTIONS}\n` +
    `A review written as prose is read line by line (a short line does not count); the reviewer's ${writerTail('content')}\n` +
    'A repo with no second reviewer or a pure data PR: add `# CONTENT-REVIEW-OK: <why>` to the call.\n' +
    'Why: operator order 2026-11-10 - three PRs were approved on green fixtures; one carried a second copy of a rule.');
}

function gate(input) {
  if (!input || !['Bash', 'PowerShell'].includes(input.tool_name)) return 0;
  const cmd = String((input.tool_input && input.tool_input.command) || '');
  const ps = input.tool_name === 'PowerShell';
  const cwd = input.cwd || process.cwd();
  const model = lazyModel(input);
  if (checkOrigin(cmd, ps, cwd, model)) return 2;
  if (ESCAPE.test(cmd) || !/\b(?:gh|git)\b/i.test(cmd)) return 0;
  return checkCommit(cmd, ps, cwd, model) || checkCreate(cmd, ps, cwd, model)
    || checkReviewPost(cmd, ps, cwd, model) || checkMerge(cmd, ps, cwd);
}

if (require.main === module) {
  let data = '';
  process.stdin.setEncoding('utf8');
  process.stdin.on('data', (c) => { data += c; });
  process.stdin.on('end', () => {
    let input = null;
    try { input = JSON.parse(data); } catch (e) { /* unparsable input: nothing to check */ }  // CHECK-OK: only the parse is caught, the harness sends JSON; a crash in the gate is not
    // gate() is not caught: its crash leaves with exit 1, and pretool-dispatcher.cjs names it and holds a call in this gate's subject
    const rc = input ? gate(input) : 0;
    // No forced exit call here: measured 2026-11-23 on the macOS instance (Node 25.9), after reading a large transcript it
    // hung in Node's platform shutdown (uv_thread_join) in 21 of 40 runs - the harness then reports "timed out;
    // blocking". Ending naturally with exitCode: 0 of 40.
    process.exitCode = rc;
  });
  process.stdin.resume();
}

module.exports = { RELEASE_BRANCH, memberVerdicts, gate, missing, reviewed, floor, declared, prRisk, tier, need, resolveSha, namesSha, latestByKey, verdictLine, negative, readPrs, answeredBy, alteredMerges, KEY_RX, RISKS };
