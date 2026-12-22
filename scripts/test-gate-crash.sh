#!/usr/bin/env bash
# covers: pretool-gates content-review-gate merge-request-gate instance-key-gate public-text-guard release-freeze-gate pr-close-gate check-request-gate review-claim-gate file-guard mechanism-guard secret-guard
# A crash inside a fail-closed gate must leave the process with a code other than 0, or pretool-dispatcher.cjs cannot see it.
# WHY (2026-12-19): content-review-gate threw a ReferenceError for hours and let release merges pass; a `catch` around
# gate() turned every crash into exit 0, so the dispatcher's onFailure never fired. The same line stood in eight gates.
# Every row of hooks/pretool-gates.json with onFailure "block" is probed, so a new gate is covered without a line here:
# a preload hands it an input whose every property read throws; the same gate on unparsable input stays silent.
# Usage: bash scripts/test-gate-crash.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"; ROOT="$_D/.."
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
. "$_D/fixture-lib.sh"
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
# a home of its own: secret-guard writes its crash into ~/.claude/hooks-logs, and there it reads as a real one
export HOME="$TMP" USERPROFILE="$(native "$TMP")"
cat > "$TMP/throwing-input.cjs" <<'JS'
const parse = JSON.parse;
JSON.parse = function (s, ...a) {
  const v = parse(s, ...a);
  return v && v.__probe ? new Proxy({}, { get() { throw new Error('probe: crash inside the gate'); } }) : v;
};
JS
gates="$(node -e 'const g=JSON.parse(require("fs").readFileSync(process.argv[1],"utf8"));const s=new Set();for(const r of g.hooks.PreToolUse)for(const h of r.hooks)if(h.onFailure==="block")s.add(/([\w-]+)\.cjs/.exec(h.command.slice(h.command.lastIndexOf("/")))[1]);process.stdout.write([...s].join("\n"))' "$(native "$ROOT/hooks/pretool-gates.json")")"
[ -n "$gates" ] && ok "the fail-closed rows are readable" || bad "no fail-closed gate found in pretool-gates.json"
while IFS= read -r g; do
  err="$(printf '{"__probe":1}' | CLAUDE_PROJECT_DIR="$(native "$TMP")" node -r "$(native "$TMP/throwing-input.cjs")" "$(native "$ROOT/helpers/$g.cjs")" 2>&1 >/dev/null)"; rc=$?
  if [ "$rc" -ne 0 ]; then ok "$g: a crash leaves with exit $rc"; else bad "$g: a crash leaves with exit 0 - the call passes unseen"; fi
  case "$rc" in 0) ;; *) case "$err" in *'probe: crash'*) ok "$g: the crash is named";; *) bad "$g: exit $rc without the crash: ${err:0:200}";; esac;; esac
  printf 'no json' | CLAUDE_PROJECT_DIR="$(native "$TMP")" node "$(native "$ROOT/helpers/$g.cjs")" >/dev/null 2>&1; rc=$?
  [ "$rc" -eq 0 ] && ok "$g: unparsable input is nothing to check" || bad "$g: unparsable input leaves with exit $rc"
done <<< "$gates"
grep -rqs 'probe: crash' "$TMP/.claude/hooks-logs" && ok "the probe's log line lands in the fixture's own home" || bad "no probe line in $TMP/.claude/hooks-logs - it went into the machine's log"
fixture_end
