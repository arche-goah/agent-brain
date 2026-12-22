/**
 * gate-label.cjs - ONE reader for the name of the gate behind a hook refusal.
 *
 * Why (2026-11-23): the label was parsed in four places with four regexes - root-cause-gate's malfunction path, its
 * anomaly path, gate-health.py and the refusal register - and they disagreed. A label with spaces ("SHARED WORKING
 * COPY") was cut to its first word in one, an unlabelled refusal became "a hook" in another (the Windows review of
 * the strand counted 6). One reader, used by every caller in node; gate-health.py carries the same two rules in
 * Python and points here.
 *
 *   gateLabel(rawText) -> string
 *   1. a refusal's own label, up to the first `:` or ` (`:  `MECHANISM CHECK (agent-brain): …` -> "MECHANISM CHECK",
 *      `BLOCKED (content-review-gate): …` -> "content-review-gate"
 *   2. else the hook the harness names: `[node "…/x-gate.cjs"]` -> "x-gate", `[command hook 29]` -> "command hook 29"
 *      (the form in gate-malfunction.json, the one source of the malfunction shape)
 *   3. else "a hook"
 */
'use strict';
const fs = require('fs');
const path = require('path');
const { stripLead, lines } = require('./operator-lines.cjs');

const HEAD = /^(?:PreToolUse|PostToolUse):\S+ hook error:\s*/;
// `BLOCKED (instance-key-gate, change level)` names its gate before the comma; a bare `BLOCKED:` (file-guard) names
// none - it is a verdict word, not a gate, and fell through to step 2 (Windows review of #643, 2026-11-24: the bare
// word lumped two gates and matched any register entry holding "blocked").
const LABEL = /^(?:\[(?:[^\]\n]|\](?!:))*\]:\s*)?(?:BLOCKED \(([\w-]+)[,)]|(?!BLOCKED\b)([A-Z][A-Z0-9 _-]{2,40}?)\s*(?::| \())/;
let hookForm = null;
function hookRx() {
  if (hookForm) return hookForm;
  try {
    hookForm = new RegExp(JSON.parse(fs.readFileSync(path.join(__dirname, '..', 'gate-malfunction.json'), 'utf8')).gate);
  } catch (e) {
    hookForm = /\[(?:(?:[^\]\n]|\](?!:)){0,400}?[;&|]\s*)??(?:node|python3?|py|bash|sh|cmd)\b(?:[^\]\n]|\](?!:))*?[\s"'\/\\]([\w.-]+)\.(?:cjs|mjs|js|py|sh)\b(?!["']?\s+(?:"[^"\n]*|'[^'\n]*|[^\s"'\]]*)\.(?:cjs|mjs|js|py|sh)\b)(?:[^\]\n]|\](?!:))*\]|\[command hook (\d+)\]/;
  }
  return hookForm;
}

function gateLabel(rawText, root) {
  // The operator's sentence in front of a hold (hooks/operator-lead.cjs) is no label: taken off first (Windows review
  // of #683: with it every hold read "a hook"). Its text comes from the brain's operator-lines.json - one source.
  const t = stripLead(String(rawText || '').trim(), root).replace(HEAD, '');
  let m = LABEL.exec(t);
  // Structurally too (Windows re-review of #683, 2026-11-27): a hold written with a sentence the operator has since
  // edited or translated no longer matches the table, and read "a hook" again. In a brain that writes sentences, up
  // to three leading lines without a label are dropped when a line after them carries one - the table's history
  // does not matter. A brain without sentences reads as before (no line is taken off). A label found this way counts
  // only when a sentence can stand in front of it (Windows review of #683, 2026-11-28: a foreign multi-line refusal
  // "…\nNOTE: retry later" read "NOTE"): the guard form `BLOCKED (<gate>`, or a marker of the table - a sentence is
  // written only where a marker names the hold.
  const known = Object.keys(lines(root));
  if (!(m && (m[1] || m[2])) && known.length) {
    const ls = t.split(/\r?\n/);
    let s = null;
    for (let i = 1; i < Math.min(ls.length, 4) && !s; i++) {
      const c = LABEL.exec(ls.slice(i).join('\n'));
      if (c && (c[1] || (c[2] && known.includes(c[2].trim())))) s = c;
    }
    if (s) m = s;
  }
  const own = m && (m[1] || m[2]);
  if (own && own.trim()) return own.trim();
  const h = hookRx().exec(t);
  if (h) return h[1] || `command hook ${h[2]}`;
  return 'a hook';
}

module.exports = { gateLabel };
