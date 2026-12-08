#!/usr/bin/env bash
# covers: shell-tools
# test-shell-tools.sh — no core helper reads a shell command only when the tool was `Bash`.
#
# WHY (measured 2026-11-24 on the macOS instance at the train head 72c6663): ten core gates compared the tool name
# with 'Bash' alone; on Windows the main shell is the PowerShell tool, so a background run, a search, a diff read
# or an own failure there went unseen. One list now lives in helpers/shell-tools.cjs. A site that must read only
# Bash says so on its line: `// bash-only: <why>`.
# Usage: bash scripts/test-shell-tools.sh   (exit 0 = pass)
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT

# Prints every helper line that compares a tool name with 'Bash' and names neither PowerShell nor a reason.
scan() {
  node -e '
    const fs = require("fs"), path = require("path");
    const dir = process.argv[1];
    // every form the Windows review of #691 probed (2026-11-26): any name/tool identifier on either side, an array,
    // an anchored regex, a case label - the first scan saw only name/tool_name and missed two live sites
    const rx = new RegExp([
      "\\b\\w*(?:name|tool|Tool)\\w*\\s*[!=]==?\\s*[\"\x27]Bash[\"\x27]",
      "[\"\x27]Bash[\"\x27]\\s*[!=]==?\\s*\\w",
      "\\[\\s*[\"\x27]Bash[\"\x27]\\s*\\]",
      "/\\^Bash\\\$/",
      "case\\s+[\"\x27]Bash[\"\x27]\\s*:",
    ].join("|"));
    for (const f of fs.readdirSync(dir).filter((x) => x.endsWith(".cjs") && x !== "shell-tools.cjs")) {
      fs.readFileSync(path.join(dir, f), "utf8").split("\n").forEach((l, i) => {
        if (rx.test(l) && !/PowerShell|\bps\b|bash-only:\s*\S/.test(l)) console.log(`${f}:${i + 1}: ${l.trim()}`);
      });
    }' "$(native "$1")"
}

out=$(scan "$ROOT/helpers")
[ -z "$out" ] && ok "no core helper reads a shell command from Bash alone" || bad "Bash-only sites:
$out"
# The same class at the matcher level (Windows re-review of #691, 2026-11-27: the junk-cleaner PostToolUse matcher
# read `Bash` alone, and the helpers scan cannot see hooks.json): a matcher that fires on Bash fires on PowerShell.
mscan() {
  node -e '
    const h = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")).hooks || {};
    for (const [ev, list] of Object.entries(h)) for (const e of list || []) {
      if (typeof e.matcher !== "string") continue;
      const rx = new RegExp(`^(?:${e.matcher})$`);
      if (rx.test("Bash") && !rx.test("PowerShell")) console.log(`${ev}: matcher "${e.matcher}"`);
    }' "$(native "$1")"
}
out=$(mscan "$ROOT/hooks/hooks.json")
[ -z "$out" ] && ok "every hooks.json matcher that fires on Bash fires on PowerShell" || bad "Bash-only matchers:
$out"
printf '{"hooks":{"PostToolUse":[{"matcher":"Bash","hooks":[]},{"matcher":"Bash|PowerShell","hooks":[]},{"matcher":".*","hooks":[]}]}}\n' > "$T/m.json"
out=$(mscan "$T/m.json")
case "$out" in *'"Bash"'*) ok "a Bash-only matcher is found";; *) bad "Bash-only matcher not found: $out";; esac
case "$out" in *PowerShell*|*'.*'*) bad "a matcher that covers PowerShell was flagged: $out";; *) ok "Bash|PowerShell and .* pass";; esac

# The answer is printed and compared, never read from the exit code of a process that loads the subject (weak-checks
# run 2026-11-29: a subject replaced by `process.exit(0)` ended the require with 0 and the case stayed green).
isshell=$(node -e 'const s=require(process.argv[1]); console.log(["Bash", "PowerShell", "Agent"].map((t) => s.isShell(t)).join(" "))' \
  "$(native "$ROOT/helpers/shell-tools.cjs")" 2>&1)
[ "$isshell" = "true true false" ] && ok "isShell: Bash and PowerShell yes, Agent no" || bad "isShell answers wrong: $isshell"

# Negative controls: the scanner finds the incident's form and lets the two declared forms pass.
mkdir -p "$T/h"
printf "if (b.name === 'Bash') x();\n" > "$T/h/a.cjs"
printf "if (input.tool_name !== 'Bash') return '';\n" > "$T/h/b.cjs"
printf "if (b.name === 'Bash' || b.name === 'PowerShell') x();\n" > "$T/h/c.cjs"
printf "if (b.name === 'Bash') x();   // bash-only: reads a bash heredoc\n" > "$T/h/d.cjs"
for f in "tool === 'Bash'" "hinTool === 'Bash'" "'Bash' === b.name" "['Bash'].includes(x)" "/^Bash\$/.test(name)" "case 'Bash':"; do
  n=$(ls "$T/h" | wc -l | tr -d ' '); printf '%s\n' "if ($f) x();" > "$T/h/w$n.cjs"
done
out=$(scan "$T/h")
case "$out" in *"a.cjs:1"*) ok "the incident form (=== 'Bash') is found";; *) bad "=== 'Bash' not found: $out";; esac
case "$out" in *"b.cjs:1"*) ok "the !== 'Bash' form is found";; *) bad "!== 'Bash' not found: $out";; esac
for n in 4 5 6 7 8 9; do case "$out" in *"w$n.cjs:1"*) ok "widened form w$n.cjs is found";; *) bad "widened form w$n.cjs not found: $(cat "$T/h/w$n.cjs")";; esac; done
case "$out" in *"c.cjs"*|*"d.cjs"*) bad "a PowerShell or bash-only line was flagged: $out";; *) ok "PowerShell named or a bash-only reason passes";; esac

# Behaviour per gate lives in the gate fixtures: a PowerShell case each in test-review-claim-gate.sh,
# test-stoppen-gate.sh and test-foreign-entry-gate.sh.

[ "$fail" -eq 0 ] && echo "shell-tools: all cases pass" || { echo "shell-tools: FAILURES"; exit 1; }
