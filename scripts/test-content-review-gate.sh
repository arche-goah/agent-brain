#!/usr/bin/env bash
# covers: content-review-gate pr-risk pr-origin
# test-content-review-gate.sh — a PR is built and reviewed at the model its risk needs, and approved and merged
# only on a content review (Fit / Design / Cost / Model). Both directions, no network: a fake gh answers.
#
# WHY (operator orders 2026-11-10): three PRs were approved on green fixtures and an OS run; one carried a second
# copy of a rule. And: nothing critical is built or reviewed with a smaller model.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/helpers/content-review-gate.cjs"
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
N="$(native "$T")"  # native form: the gate (node) reads the --body-file paths below
# the fake gh: `gh api ...` (the compare view) answers COMPARE_FILES, everything else the PR JSON
# pr-<n>.json next to pr.json, when present, answers `gh pr view <n>` (a train's member); else pr.json
printf 'const fs = require("fs"); const own = process.env.PR_JSON.replace(/\\.json$/, "-" + process.argv[4] + ".json");\nif (process.env.GH_DELAY_MS && process.argv[2] === "pr") Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Number(process.env.GH_DELAY_MS));\nif (process.env.GH_SLOW_NR && process.argv[2] === "pr" && process.argv[4] === process.env.GH_SLOW_NR) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 10000);\nif (process.env.GH_FAIL_NR && process.argv[2] === "pr" && process.argv[4] === process.env.GH_FAIL_NR) { const f = require("path").join(__dirname, "gh-failed"); if (process.env.GH_FAIL_ALWAYS || !fs.existsSync(f)) { fs.writeFileSync(f, ""); process.exit(1); } }\nif (process.argv[2] === "pr" && process.argv[3] === "diff" && process.env.PR_DIFF) { process.stdout.write(fs.readFileSync(process.env.PR_DIFF, "utf8")); process.exit(0); }\nprocess.stdout.write(process.argv[2] === "api" ? (process.env.COMPARE_FILES || "") : fs.readFileSync(fs.existsSync(own) ? own : process.env.PR_JSON, "utf8"))\n' > "$T/gh.js"
# a core-like repo: its root carries pr-risk.json
git init -q "$T/core"
cp "$ROOT/pr-risk.json" "$T/core/pr-risk.json"
transcript() { printf '{"type":"assistant","message":{"model":"%s"}}\n' "$1" > "$T/t.jsonl"; }
pr() { node -e 'const fs=require("fs"); const rd=(l)=>(l||"").split(",").filter(Boolean).map((e)=>{ const [f, d] = e.split("@"); return d ? {body: fs.readFileSync(f,"utf8"), createdAt: d} : {body: fs.readFileSync(f,"utf8")}; }); process.stdout.write(JSON.stringify({body: process.argv[1], files: process.argv[2].split(",").filter(Boolean).map((p) => ({path: p})), comments: rd(process.argv[3]), reviews: rd(process.argv[4]), ...(process.argv[5] ? {changedFiles: Number(process.argv[5])} : {}), ...(process.argv[6] ? {headRefOid: process.argv[6]} : {})}))' "$@" > "$T/pr.json" || bad "fixture input: the PR JSON was not written (an unreadable review file) - the next probe reads an empty PR"; }
probe() { # $1 label, $2 command, $3 block|allow, [$4 staged/branch files, newline list]
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",${AGENT:+\"agent_id\":\"$AGENT\",}\"cwd\":\"$(native "${PCWD:-$T/core}")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")}}" \
        | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" CONTENT_REVIEW_GATE_FILES="${4-}" \
          node "$(native "$GATE")" 2>&1); rc=$?; LAST_OUT="$out"
  if [ "$rc" -eq 2 ]; then [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}"
  else [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}
A="aaaaaaaaaa"; B="bbbbbbbbbb"
GOOD="Fit: no existing gate asks for a design verdict, searched helpers/README.md
Design: one reader for approval and merge, data in pr-risk.json, no second copy
Cost: runs only on gh pr and git commit calls, one gh view per merge
Gaps: fed an empty answer, a one-line heading and a second instance key; all three held"
# the same review before the Gaps line existed (2026-11-15): counts only when it is dated before GAPS_FROM
OLD="$(printf '%s\n' "$GOOD" | grep -av '^Gaps:')"

# CHECK 0 - commit at build time
transcript claude-sonnet-5-5
probe "sonnet commits a hook change in the core" "git commit -m x" block "hooks/hooks.json"
probe "sonnet commits a script change (medium)" "git commit -m x" allow "scripts/foo.py"
probe "sonnet commits docs (low)" "git -C . commit -m x" allow "docs/a.md"
probe "sonnet commits a plugin manifest change (high: version and pin)" "git commit -m x" block ".claude-plugin/plugin.json"
transcript claude-opus-5-5
probe "opus commits a gate change" "git commit -m x" allow "helpers/x-gate.cjs"
transcript claude-opus-6
probe "a newer opus version counts as opus" "git commit -m x" allow "helpers/x-gate.cjs"
transcript claude-sonnet-5-5
probe "not a commit (git status)" "git status" allow "hooks/hooks.json"

# CHECK 1b - who wanted the PR and which model wrote it (helpers/pr-origin.cjs), only in a brain with ai-prs.json
B1="$T/brain1b"; mkdir -p "$B1/.claude/rules"
sw() { printf '{"autonomous_prs":"%s","on_word":"%s"}' "$1" "$2" > "$B1/.claude/rules/ai-prs.json"; }
origin() { # $1 label, $2 block|allow, $3 needle in the hold ("" = none), $4... body lines after Risk
  local label="$1" want="$2" needle="$3" out rc; shift 3
  printf '%s\n' "Risk: low - one doc line" "$@" > "$T/body-origin.md"
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T/core")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"${OCMD:-gh pr create -R o/r --body-file $N/body-origin.md}\"}}" \
        | CLAUDE_PROJECT_DIR="$(native "$B1")" PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" CONTENT_REVIEW_GATE_FILES="docs/a.md" \
          node "$(native "$GATE")" 2>&1); rc=$?
  printf '%s' "$out" > "$T/last-origin"
  if [ "$want" = block ]; then { [ "$rc" -eq 2 ] && case "$out" in *"$needle"*) true ;; *) false ;; esac; } && ok "$label" || bad "$label (rc=$rc): ${out:0:200}"
  else [ "$rc" -ne 2 ] && ok "$label" || bad "$label: ${out:0:200}"; fi
}
SIX="$(printf "%s\nx\n" "## Cause" "## Necessity" "## Alternatives considered" "## Risk and rollback" "## Tests" "## Reflection")"
transcript claude-opus-5-6
origin "no ai-prs.json: neither line is asked" allow "" "text"
sw on "on (day 1)"
origin "no Origin line is held" block "Origin: operator-ordered" "Model: Opus 5.6"
origin "  ... and the hold names the writer" block "scripts/pr-form.cjs body" "text"
origin "an unknown origin is held" block "none of the three" "Origin: myself" "Model: Opus 5.6"
origin "no Model line is held, the measured one named" block "claude-opus-5-6" "Origin: operator-ordered"
origin "another family than the session's is held" block "opus 5.6" "Origin: operator-ordered" "Model: Sonnet 5.6"
origin "another version of the family is held" block "opus 5.6" "Origin: operator-ordered" "Model: Opus 5.5"
origin "a family without a version is held" block "opus 5.6" "Origin: operator-ordered" "Model: Opus"
origin "ordered with family and version passes" allow "" "Origin: operator-ordered - in the session" "Model: Claude Opus 5.6 (claude-opus-5-6)"
origin "the bare model id names both" allow "" "Origin: operator-ordered" "Model: claude-opus-5-6"
origin "autonomous without the sections is held, the missing ones named" block "Necessity, Alternatives, Risk, Reflection" "Origin: ai-autonomous" "Model: Opus 5.6" "## Cause" x "## Tests" x
origin "autonomous with the six sections passes" allow "" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
origin "a template placeholder left is held" block "placeholder" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX" "<The measured cause.>"
OCMD="gh pr create -R o/r --body-file $N/body-origin.md # CONTENT-REVIEW-OK: pure data" origin "the review override does not lift the origin" block "Origin:" "text"
# 2026-12-22: a text the shell reader cannot read whole that only MENTIONS the create
OCMD="node - <<'X'\\nconsole.log('gh pr create')\\nX" origin "an unreadable text that mentions the create is held" block "Origin:" "text"
# review of #1200: data or a real create is not decidable in an unreadable command, so the override lifts none of them
OCMD="node - <<'X' # CONTENT-REVIEW-OK: words only\\nconsole.log('gh pr create')\\nX" origin "  ... with the override too, and the hold names the way out" block "write the script to a file" "text"
OCMD="node - <<'X' # CONTENT-REVIEW-OK: x\\nrequire('child_process').execSync('gh pr create -R o/r --body-file $N/body-origin.md')\\nX" origin "a create node runs from a heredoc is not lifted" block "Origin:" "text"
OCMD="python - <<'X' # CONTENT-REVIEW-OK: x\\nimport os; os.system('gh pr create -R o/r --fill')\\nX" origin "  ... nor one python runs" block "Origin:" "text"
OCMD="bash -c 'gh pr create -R o/r --fill' <<'X' # CONTENT-REVIEW-OK: x\\ntext\\nX" origin "  ... nor one in bash -c with a heredoc" block "Origin:" "text"
OCMD="node $N/say-create.cjs" origin "the way out, a script file in a call of its own, passes (control)" allow "" "text"
origin "a readable create gets no word about unreadable commands (control)" block "Origin:" "text"; case "$(cat "$T/last-origin")" in *"cannot be read whole"*) bad "  ... but it did" ;; *) ok "  ... and it did not" ;; esac
OCMD="gh pr create -R o/r --title x --body-file - <<'X' # CONTENT-REVIEW-OK: x\\nRisk: low - one line\\nX" origin "a real create with a heredoc body is not lifted (control)" block "Origin:" "text"
OCMD="cat <<'X' > n.md\\nit's text\\nX\\ncd d && GH_REPO=o/r gh pr create --fill # CONTENT-REVIEW-OK: x" origin "a real create behind a heredoc is not lifted (control)" block "Origin:" "text"
OCMD="if true; then env -C d gh pr create --body-file - <<'X' # CONTENT-REVIEW-OK: x\\nRisk: low - one line\\nX\\nfi" origin "  ... nor one behind then and env -C (control)" block "Origin:" "text"
OCMD="gh pr view 5 -R o/r" origin "another gh call is not asked" allow "" "text"
OCMD="git commit -m 'gh pr create needs Origin'" origin "a commit message that quotes the command is not asked" allow "" "text"
sw off "on (day 1)"
OCMD="ls" origin "the switch-off is seen by a plain shell call" allow "" "text"
origin "switched off: autonomous is held" block "switched OFF" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
OCMD="node - <<'X' # CONTENT-REVIEW-OK: x\\nrequire('child_process').execSync('gh pr create -R o/r --body-file $N/body-origin.md')\\nX" origin "  ... also from a heredoc with the review override" block "" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
for v in false '"false"' '"no"' 0 null '"off "' '[]'; do
  printf '{"autonomous_prs":%s}' "$v" > "$B1/.claude/rules/ai-prs.json"
  origin "the switch at $v is off" block "switched OFF" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
done
printf '{}' > "$B1/.claude/rules/ai-prs.json"
origin "a switch file without the key is off" block "switched OFF" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
printf "{broken" > "$B1/.claude/rules/ai-prs.json"
origin "an unreadable switch file counts as off" block "switched OFF" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
sw off "on (day 1)"
origin "switched off: prompted passes" allow "" "Origin: operator-prompted" "Model: Opus 5.6"
sw on "on (day 1)"
origin "on again with the old word is held" block "without a new word" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
rm "$B1/.claude/rules/ai-prs.json"
origin "the file deleted after a switch-off is no way back on" block "without a new word" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
sw on "on again (day 9)"
origin "on again with a new word passes" allow "" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"
origin "  ... and stays open on the next call" allow "" "Origin: ai-autonomous" "Model: Opus 5.6" "$SIX"

# CHECK 1 - gh pr create
printf 'Fix it.\n' > "$T/body-none.md"
printf 'Risk: low - one doc line\n' > "$T/body-low.md"
printf 'Risk: high - a gate wired in every brain blocks calls\n' > "$T/body-high.md"
transcript claude-opus-5-5
probe "create without Risk line" "gh pr create -R o/r --body-file $N/body-none.md" block "docs/a.md"
probe "create below the file floor" "gh pr create -R o/r --body-file $N/body-low.md" block "helpers/x-gate.cjs"
probe "create with high risk on opus" "gh pr create -R o/r --body-file $N/body-high.md" allow "helpers/x-gate.cjs"
# risk by effect: a gate that holds nothing outward is medium; one outward file in the same PR, or a gate nobody listed, is high
printf 'Risk: medium - a gate on the wording of the closing message\n' > "$T/body-medium.md"
probe "create medium: an inward gate and rule text" "gh pr create -R o/r --body-file $N/body-medium.md" allow $'helpers/stoppen-gate.cjs\nrules/techniques.md'
probe "create medium: rule text alone" "gh pr create -R o/r --body-file $N/body-medium.md" allow "rules/working-rules.md"
probe "create low: rule text alone keeps the medium floor" "gh pr create -R o/r --body-file $N/body-low.md" block "rules/working-rules.md"
probe "create medium: a gate that guards against lost work is high" "gh pr create -R o/r --body-file $N/body-medium.md" block "helpers/close-loss-gate.cjs"
probe "create low: an inward gate keeps the medium floor" "gh pr create -R o/r --body-file $N/body-low.md" block "helpers/stoppen-gate.cjs"
probe "create medium: an inward gate next to an outward one" "gh pr create -R o/r --body-file $N/body-medium.md" block $'helpers/stoppen-gate.cjs\nhelpers/merge-request-gate.cjs'
probe "create medium: a new gate nobody listed" "gh pr create -R o/r --body-file $N/body-medium.md" block "helpers/x-gate.cjs"
gone=$(node -e 'const fs=require("fs"),r=process.argv[1];for(const p of JSON.parse(fs.readFileSync(r+"/pr-risk.json","utf8")).inward)if(!p.includes("*")&&!fs.existsSync(r+"/"+p))console.log(p)' "$(native "$ROOT")")
[ -z "$gone" ] && ok "every inward file exists" || bad "pr-risk.json inward names a missing file: $gone"
transcript claude-sonnet-5-5
probe "create with high risk on sonnet" "gh pr create -R o/r --body-file $N/body-high.md" block "helpers/x-gate.cjs"
probe "create low risk on sonnet" "gh pr create -R o/r --body-file $N/body-low.md" allow "docs/a.md"
# 2026-11-12: `gh pr create -R <core>` run from ANOTHER repo's checkout (the brain) was scored by that checkout's branch
# (a brain script set the floor). Here the cwd is a brain-like repo whose branch carries a gate file; -R names o/r.
git init -q "$T/brain"
git -C "$T/brain" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$T/brain" update-ref refs/remotes/origin/main HEAD
git -C "$T/brain" remote add origin https://github.com/x/brain.git
mkdir -p "$T/brain/helpers"; printf 'x\n' > "$T/brain/helpers/x-gate.cjs"
git -C "$T/brain" add helpers/x-gate.cjs
git -C "$T/brain" -c user.name=t -c user.email=t@t commit -q -m gate
foreign=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T/brain")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"gh pr create -R o/r --body-file $N/body-low.md\"}}" \
  | env -u CONTENT_REVIEW_GATE_FILES CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" PR_JSON="$(native "$T/pr.json")" node "$(native "$GATE")" 2>&1); frc=$?
[ "$frc" -ne 2 ] && ok "create -R from another repo's checkout: its branch files do not set the floor" \
  || bad "create -R from another repo's checkout was scored by the checkout: ${foreign:0:200}"
[[ "$foreign" == *"not this checkout"* ]] && ok "  ... and says the floor was not checked" || bad "  ... no 'not this checkout' note"
# Windows review of #504: an SSH origin of the SAME repo was read as foreign, so a high-risk PR passed declared low
# an empty global git config: a machine's `url.<https>.insteadOf git@github.com:` turns the SSH origin back into
# https in `git remote get-url`, and the case would pass on the old code (measured on the macOS instance)
: > "$T/empty.gitconfig"
create_in() { # $1 label, $2 cwd, $3 command, $4 block|allow, [$5 compare files of the fake gh api]
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$2")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$3")}}" \
    | env -u CONTENT_REVIEW_GATE_FILES GIT_CONFIG_GLOBAL="$(native "$T/empty.gitconfig")" GIT_CONFIG_NOSYSTEM=1 \
      CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" PR_JSON="$(native "$T/pr.json")" COMPARE_FILES="${5-}" \
      node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$4" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:200}"
  else [ "$4" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc): ${out:0:200}"; fi
}
git init -q "$T/ssh"
git -C "$T/ssh" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
git -C "$T/ssh" update-ref refs/remotes/origin/main HEAD
git -C "$T/ssh" remote add origin git@github.com:O/R.git
mkdir -p "$T/ssh/helpers"; printf 'x\n' > "$T/ssh/helpers/x-gate.cjs"
git -C "$T/ssh" add helpers/x-gate.cjs
git -C "$T/ssh" -c user.name=t -c user.email=t@t commit -q -m gate
create_in "create -R from an SSH origin of the same repo is scored by the branch (gate file, declared low)" "$T/ssh" "gh pr create -R o/r --body-file $N/body-low.md" block
create_in "create -R HOST/OWNER/REPO from the same repo is scored by the branch" "$T/ssh" "gh pr create -R github.com/o/r --body-file $N/body-low.md" block
# 2026-12-01 (#733 on #722): a stacked PR is scored by what IT changes against its --base, not by its parent's files
git -C "$T/ssh" update-ref refs/remotes/origin/parent HEAD
mkdir -p "$T/ssh/docs"; printf 'y\n' > "$T/ssh/docs/page.md"
git -C "$T/ssh" add docs/page.md
git -C "$T/ssh" -c user.name=t -c user.email=t@t commit -q -m doc
create_in "a stacked PR (--base parent) that only adds a doc is not scored by the parent's gate file" "$T/ssh" "gh pr create -R o/r --base parent --body-file $N/body-low.md" allow
create_in "  ... the same PR against main still carries the gate file (control)" "$T/ssh" "gh pr create -R o/r --base main --body-file $N/body-low.md" block
# review of #735: the base is the parsed invocation's flag, never a `--base` word elsewhere in the text
create_in "  ... -B parent (short flag) is read too" "$T/ssh" "gh pr create -R o/r -B parent --body-file $N/body-low.md" allow
create_in "  ... a title that mentions --base parent does not set the base" "$T/ssh" "gh pr create -R o/r --title \"stacked on --base parent\" --base main --body-file $N/body-low.md" block
create_in "  ... the last --base wins (parent then main)" "$T/ssh" "gh pr create -R o/r --base parent --base main --body-file $N/body-low.md" block
create_in "  ... a --base of an earlier gh pr list is not the create's" "$T/ssh" "gh pr list --base parent && gh pr create -R o/r --body-file $N/body-low.md" block
create_in "  ... an unfetched base falls back to the default branch, said" "$T/ssh" "gh pr create -R o/r --base nowhere --body-file $N/body-low.md" block
git -C "$T/ssh" update-ref refs/remotes/origin/main2 HEAD
create_in "  ... the base the head itself is on (empty diff) falls back too" "$T/ssh" "gh pr create -R o/r --base main2 --body-file $N/body-low.md" block
# the child touches a gate file itself: held against its own base
mkdir -p "$T/ssh/helpers"; printf 'z\n' > "$T/ssh/helpers/y-gate.cjs"
git -C "$T/ssh" add helpers/y-gate.cjs
git -C "$T/ssh" -c user.name=t -c user.email=t@t commit -q -m gate2
create_in "a stacked PR that touches a gate file itself is held against its own base" "$T/ssh" "gh pr create -R o/r --base parent --body-file $N/body-low.md" block
create_in "create -R a foreign repo with --head: the compare view sets the floor" "$T/brain" "gh pr create -R o/r --head feat/x --body-file $N/body-low.md" block "helpers/x-gate.cjs"
create_in "create -R a foreign repo with --head, docs only in the compare view (control)" "$T/brain" "gh pr create -R o/r --head feat/x --body-file $N/body-low.md" allow "docs/a.md"
# 2026-11-12 (#524, #525): `env -C <clone> gh pr create` was scored by the HOOK cwd's branch (the brain's working copy),
# a brain-only script raised the floor. The directory comes from helpers/pr-repo.cjs prCalls: env -C, cd, else cwd.
mkrepo() { # $1 dir, $2 origin url, $3 file on the branch
  git init -q "$1"
  git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m base
  git -C "$1" update-ref refs/remotes/origin/main HEAD
  git -C "$1" remote add origin "$2"
  mkdir -p "$1/$(dirname "$3")"; printf 'x\n' > "$1/$3"
  git -C "$1" add "$3"
  git -C "$1" -c user.name=t -c user.email=t@t commit -q -m change
}
mkrepo "$T/cdocs" https://github.com/o/r.git docs/a.md
mkrepo "$T/cgate" https://github.com/o/r.git helpers/y-gate.cjs
mkrepo "$T/bdocs" https://github.com/x/brain.git docs/b.md
NCD="$(native "$T/cdocs")"; NCG="$(native "$T/cgate")"
create_in "env -C <docs clone> from a cwd whose branch has a gate: the gate in the cwd does not raise the floor" "$T/brain" "env -C $NCD gh pr create --body-file $N/body-low.md" allow
create_in "env -C <gate clone> from a docs-only cwd: the clone's gate sets the floor" "$T/bdocs" "env -C $NCG gh pr create --body-file $N/body-low.md" block
create_in "cd <docs clone> && gh pr create from a gate cwd" "$T/brain" "cd $NCD && gh pr create --body-file $N/body-low.md" allow
# a gate file moved out of helpers/ still sets the floor: its old path counts too (review of #735, 2026-12-01: a moved
# file under hooks/ or .github/ counted only with its new path)
mkrepo "$T/cmove" https://github.com/o/r.git helpers/z-gate.cjs
git -C "$T/cmove" update-ref refs/remotes/origin/main HEAD
mkdir -p "$T/cmove/docs"; git -C "$T/cmove" mv helpers/z-gate.cjs docs/z-gate-notes.md
git -C "$T/cmove" -c user.name=t -c user.email=t@t commit -q -m move
NCM="$(native "$T/cmove")"
create_in "a gate moved to docs/ on the branch: the old path sets the floor" "$T/bdocs" "env -C $NCM gh pr create --body-file $N/body-low.md" block
create_in "cd <gate clone> && gh pr create from a docs-only cwd" "$T/bdocs" "cd $NCG && gh pr create --body-file $N/body-low.md" block
create_in "env -C <gate clone> gh pr create -R o/r --head: the clone's branch, not the compare view" "$T/brain" "env -C $NCG gh pr create -R o/r --head feat/x --body-file $N/body-low.md" block "docs/a.md"
create_in "env -C <docs clone> gh pr create -R o/r --head: a gate in the cwd does not count" "$T/brain" "env -C $NCD gh pr create -R o/r --head feat/x --body-file $N/body-low.md" allow "docs/a.md"
create_in "pushd <gate clone> && gh pr create from a docs-only cwd" "$T/bdocs" "pushd $NCG && gh pr create --body-file $N/body-low.md" block
create_in "gh.exe pr create in a gate clone, declared low" "$T/bdocs" "cd $NCG && gh.exe pr create --body-file $N/body-low.md" block
# Windows review of #526 (2026-11-13): PowerShell's own directory commands, case-insensitive, a -Path flag skipped.
# prCalls read directly with ps=true (the dir it reports is what the gate scores).
PRC="$(native "$ROOT/helpers/pr-repo.cjs")"
psdir() { node -e 'const c=require(process.argv[1]).prCalls(process.argv[2],process.argv[3],true,["create"]);process.stdout.write(c&&c[0]?c[0].dir:"")' "$PRC" "$1" "$(native "$T/bdocs")"; }
for form in "Set-Location -Path \"$NCG\"; gh pr create --fill" "Push-Location $NCG; gh pr create --fill" "sl $NCG; gh pr create --fill" \
            "CD $NCG; gh pr create --fill" "set-location -LiteralPath '$NCG'; gh pr create --fill"; do
  got="$(psdir "$form")"
  [ "$(native "$got")" = "$NCG" ] && ok "PowerShell: '${form%%;*}' moves the directory" || bad "PowerShell: '${form%%;*}' read '$got', not the gate clone"
done
got="$(psdir "Get-Location; gh pr create --fill")"
[ "$(native "$got")" = "$(native "$T/bdocs")" ] && ok "PowerShell: a command that is no directory change keeps the cwd (control)" || bad "PowerShell control read '$got'"
create_in "no directory named: the hook cwd's branch as before (gate, declared low)" "$T/brain" "gh pr create --body-file $N/body-low.md" block
create_in "no directory named, docs-only cwd (control)" "$T/bdocs" "gh pr create --body-file $N/body-low.md" allow
printf 'Risk: low - one doc line in the clone\n' > "$T/cdocs/rel-body.md"
create_in "env -C <clone>: a relative --body-file is read in the clone" "$T/bdocs" "env -C $NCD gh pr create --body-file rel-body.md" allow
create_in "the same relative --body-file without env -C, cwd elsewhere: no Risk line read (control)" "$T/bdocs" "gh pr create --body-file rel-body.md" block
# review of #478 (Windows instance): a trailing synthetic entry or an unknown family is no model at all
printf '{"type":"assistant","message":{"model":"claude-sonnet-5-5"}}\n{"type":"assistant","message":{"model":"<synthetic>"}}\n' > "$T/t.jsonl"
probe "a trailing <synthetic> entry: the last real model counts (sonnet, high)" "gh pr create -R o/r --body-file $N/body-high.md" block "helpers/x-gate.cjs"
probe "a trailing <synthetic> entry does not block a low PR" "gh pr create -R o/r --body-file $N/body-low.md" allow "docs/a.md"
# counter-check of #478 (macOS instance): a "model" key outside an assistant record is no session model -
# an Agent call with a model override, a tool result that prints JSON with a model field
printf '{"type":"assistant","message":{"model":"claude-opus-5-5"}}\n{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Agent","input":{"model":"haiku"}}],"model":"claude-opus-5-5"},"x":1}\n{"type":"user","message":{"content":[{"type":"tool_result","content":"{\\"model\\":\\"haiku\\"}"}]}}\n{"type":"user","toolUseResult":{"model":"sonnet"}}\n' > "$T/t.jsonl"
probe "a sub-agent override or a printed model field is not the session model (opus, high)" "gh pr create -R o/r --body-file $N/body-high.md" allow "helpers/x-gate.cjs"
transcript "<synthetic>"
probe "only <synthetic>: model not measured, not checked" "gh pr create -R o/r --body-file $N/body-high.md" allow "helpers/x-gate.cjs"
transcript claude-zeta-1
probe "an unknown family is not measured, not the smallest" "git commit -m x" allow "hooks/hooks.json"

# Windows review of #478: a sub-agent's call (agent_id) is judged by the sub-agent's own transcript, both directions
mkdir -p "$T/t/subagents"
transcript claude-opus-5-5
printf '{"type":"assistant","message":{"model":"claude-haiku-5-5"}}\n' > "$T/t/subagents/agent-a1.jsonl"
AGENT=a1 probe "a haiku sub-agent under an opus parent commits high risk" "git commit -m x" block "hooks/hooks.json"
transcript claude-sonnet-5-5
printf '{"type":"assistant","message":{"model":"claude-opus-5-5"}}\n' > "$T/t/subagents/agent-a2.jsonl"
AGENT=a2 probe "an opus sub-agent under a sonnet parent commits high risk" "git commit -m x" allow "hooks/hooks.json"
AGENT=a9 probe "a sub-agent without its transcript is not measured, never the parent's model" "git commit -m x" allow "hooks/hooks.json"
probe "the sonnet parent itself still commits no high risk" "git commit -m x" block "hooks/hooks.json"

# CHECK 2/3 - approval and Model line
printf '%s\nModel: claude-opus-5-5\n' "$GOOD" > "$T/rev-opus.md"
printf 'Tests green on macOS.\n' > "$T/rev-thin.md"
printf 'Fit: ok\nDesign: ok\nCost: ok\nModel: claude-opus-5-5\n' > "$T/rev-empty.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" ""
transcript claude-opus-5-5
probe "approve with the full block on opus" "gh pr review 5 -R o/r --approve --body-file $N/rev-opus.md" allow
probe "approve on tests only" "gh pr review 5 -R o/r --approve --body-file $N/rev-thin.md" block
probe "approve with empty answers" "gh pr review 5 -R o/r --approve --body-file $N/rev-empty.md" block
# short is not enough either (weak-checks run 2026-11-29: MIN_ANSWER 25 -> 1 left the suite green, the only short case
# was `ok`, which EMPTY_RX catches on its own): every answer present, none of them "ok", each under 25 characters
printf 'Fit: fits the plan.\nDesign: one place.\nCost: none here.\nGaps: fed a typo.\nModel: claude-opus-5-5\n' > "$T/rev-short.md"
probe "approve with short answers that are not empty words" "gh pr review 5 -R o/r --approve --body-file $N/rev-short.md" block
# register content-review-kurze-kostenzeile (2026-12-15): every hold for a missing or short line names the writer
case "$LAST_OUT" in *review-post.py*) ok "the short-answer hold names review-post.py" ;; *) bad "short-answer hold: ${LAST_OUT:0:200}" ;; esac
probe "a plain comment needs no block" "gh pr comment 5 -R o/r --body-file $N/rev-thin.md" allow
transcript claude-sonnet-5-5
probe "Model line claims opus, session is sonnet" "gh pr comment 5 -R o/r --body-file $N/rev-opus.md" block
printf '%s\nModel: claude-sonnet-5-5\n' "$GOOD" > "$T/rev-sonnet.md"
probe "sonnet approves a high-risk PR" "gh pr review 5 -R o/r --approve --body-file $N/rev-sonnet.md" block
pr "Risk: low - docs <!-- instance-key: $A -->" "docs/a.md" ""
probe "sonnet approves a low-risk PR" "gh pr review 5 -R o/r --approve --body-file $N/rev-sonnet.md" allow
# Windows review of #478: "Model: reviewed by Opus" names opus, not the word "reviewed"
printf '%s\nModel: reviewed by Opus 5.5\n' "$GOOD" > "$T/rev-prose.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" ""
transcript claude-opus-5-5
probe "approve with a prose Model line naming opus" "gh pr review 5 -R o/r --approve --body-file $N/rev-prose.md" allow
transcript claude-sonnet-5-5
probe "a prose Model line claiming opus on a sonnet session" "gh pr comment 5 -R o/r --body-file $N/rev-prose.md" block

# CHECK 3c - a review that counts findings writes them in the merge gate's form (Windows review of #591, 2026-11-18)
printf 'Content review at abc1234 from the Windows workstation instance. One finding, read from the code.\nFit: x\n' > "$N/rev-prose-finding.md"
probe "a review that says 'One finding' in prose only" "gh pr comment 5 -R o/r --body-file $N/rev-prose-finding.md" block
case "$LAST_OUT" in *review-post.py*--finding*) ok "the finding-form hold names review-post.py --finding" ;; *) bad "finding-form hold: ${LAST_OUT:0:200}" ;; esac
printf 'Content review at abc1234. One finding.\n**Finding (builder: the author side) - x misses y**\n' > "$N/rev-form-finding.md"
probe "the same with the structured finding line" "gh pr comment 5 -R o/r --body-file $N/rev-form-finding.md" allow
printf 'Content review at abc1234. No finding.\n' > "$N/rev-no-finding.md"
probe "a review with no finding" "gh pr comment 5 -R o/r --body-file $N/rev-no-finding.md" allow
printf 'Content review at abc1234. Lint: 0 finding(s).\nFit: x\n' > "$N/rev-zero-count.md"
probe "a quoted zero count is no finding (Windows instance, 2026-12-02)" "gh pr comment 5 -R o/r --body-file $N/rev-zero-count.md" allow
printf 'Content review at abc1234. One finding of the earlier round (B2) is fixed.\nFit: x\n' > "$N/rev-earlier-fixed.md"
probe "an earlier finding the sentence calls fixed is no open one" "gh pr comment 5 -R o/r --body-file $N/rev-earlier-fixed.md" allow
printf 'Content review at abc1234. One finding of the earlier round is fixed. Two findings remain, read from the code.\nFit: x\n' > "$N/rev-fixed-and-open.md"
probe "a fixed one beside two open ones in prose still holds" "gh pr comment 5 -R o/r --body-file $N/rev-fixed-and-open.md" block
# a count the same review calls closed as a whole is no open count (Windows instance 2026-12-11, two held approves)
printf 'Windows content review at abc1234: approve - both findings of the Windows review of #940 closed where they arose.\nFit: the follow-up of exactly our two findings, nothing else in the diff.\n' > "$N/rev-all-closed.md"
probe "a count beside 'both findings ... closed' is no open finding (#974 text)" "gh pr comment 5 -R o/r --body-file $N/rev-all-closed.md" allow
printf 'Content review at abc1234: approve - all three findings of the first round are fixed at this head.\nFit: the three findings were the whole round.\n' > "$N/rev-all-fixed.md"
probe "a count beside 'all three findings ... fixed' is no open finding" "gh pr comment 5 -R o/r --body-file $N/rev-all-fixed.md" allow
printf 'Content review at abc1234. Both findings of the first round are closed. Two findings remain, read from the code.\nFit: x\n' > "$N/rev-closed-and-new.md"
probe "control: 'both closed' beside two findings that remain still holds" "gh pr comment 5 -R o/r --body-file $N/rev-closed-and-new.md" block
printf 'Content review at abc1234. Both findings are not closed yet. Two findings, read from the code.\nFit: x\n' > "$N/rev-both-not-closed.md"
probe "control: 'both findings are not closed' opens nothing" "gh pr comment 5 -R o/r --body-file $N/rev-both-not-closed.md" block
# Windows review of #978: a fresh count beside a closing sentence about an earlier round stays open; a PR number is no count
printf 'Content review at abc1234: approve - all findings of the earlier round are closed.\nTwo findings in this diff, read from the code.\nFit: x\n' > "$N/rev-closed-plus-fresh.md"
probe "control: a fresh count beside 'all ... closed' about an earlier round still holds" "gh pr comment 5 -R o/r --body-file $N/rev-closed-plus-fresh.md" block
printf 'Content review at abc1234: approve - both findings of the first round closed.\nThe diff has three findings: x, y, z.\nFit: x\n' > "$N/rev-closed-plus-three.md"
probe "control: 'the diff has three findings' beside 'both ... closed' still holds" "gh pr comment 5 -R o/r --body-file $N/rev-closed-plus-three.md" block
printf 'Content review at abc1234: approve - closes the #949 finding: the record is read first.\nFit: x\n' > "$N/rev-pr-number.md"
probe "a PR number before 'finding' is no count (#949 text)" "gh pr comment 5 -R o/r --body-file $N/rev-pr-number.md" allow
# "not fixed" is no fix (train review 2026-12-06: the negation was read as "fixed" and the open finding slipped)
printf 'Content review at abc1234. Two blocking findings, not fixed yet.\nFit: x\n' > "$N/rev-not-fixed.md"
probe "two findings 'not fixed yet' still hold" "gh pr comment 5 -R o/r --body-file $N/rev-not-fixed.md" block
# the class, not the two named sentences (macOS train review 2026-12-06, note 3): every negation before the fix word
printf 'Content review at abc1234. Two findings have not been fixed.\nFit: x\n' > "$N/rev-neg1.md"
probe "two findings 'have not been fixed' still hold" "gh pr comment 5 -R o/r --body-file $N/rev-neg1.md" block
printf "Content review at abc1234. Two findings aren't fixed.\nFit: x\n" > "$N/rev-neg2.md"
probe "two findings 'aren't fixed' still hold" "gh pr comment 5 -R o/r --body-file $N/rev-neg2.md" block
printf 'Content review at abc1234. Two findings were never fixed.\nFit: x\n' > "$N/rev-neg3.md"
probe "two findings 'never fixed' still hold" "gh pr comment 5 -R o/r --body-file $N/rev-neg3.md" block
printf 'Content review at abc1234. Two findings, neither of them fixed.\nFit: x\n' > "$N/rev-neg4.md"
probe "two findings 'neither of them fixed' still hold" "gh pr comment 5 -R o/r --body-file $N/rev-neg4.md" block
printf 'Content review at abc1234. One blocking finding that is still not resolved.\nFit: x\n' > "$N/rev-not-resolved.md"
probe "a finding 'still not resolved' still holds" "gh pr comment 5 -R o/r --body-file $N/rev-not-resolved.md" block
printf 'Finding answered in abc1234: fixed, new case.\n' > "$N/rev-answer.md"
probe "the author's answer to a finding is no review" "gh pr comment 5 -R o/r --body-file $N/rev-answer.md" allow

# CHECK 3b - an OS review posted as a comment carries the counted content lines (agent-brain #473, 2026-11-12)
transcript claude-opus-5-5
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" ""
printf '<!-- instance-key: %s -->\nWindows check OK at head abc1234.\n**fit: yes, design: partly, cost: low**\n- Model: claude-opus-5-5\n' "$B" > "$T/os-heading.md"
printf '<!-- instance-key: %s -->\nWindows check OK at head abc1234.\n%s\nModel: claude-opus-5-5\n' "$B" "$GOOD" > "$T/os-full.md"
printf '<!-- instance-key: %s -->\nmacOS OK at head abc1234, all fixtures pass.\n' "$A" > "$T/os-author.md"
probe "the incident: an OS review with fit/design/cost in one heading line" "gh pr comment 5 -R o/r --body-file $N/os-heading.md" block
probe "an OS review with the four lines" "gh pr comment 5 -R o/r --body-file $N/os-full.md" allow
probe "the author's own OS check needs no content review" "gh pr comment 5 -R o/r --body-file $N/os-author.md" allow
probe "an author update without an OS verdict stays free" "gh pr comment 5 -R o/r --body-file $N/rev-thin.md" allow
# 2026-12-13 (macOS instance): a merge note that RELAYS the author's result is no OS review of this instance - it was
# held for Fit/Design/Cost/Gaps/Model. A sentence that opens with the OS (or labels it) is still one.
printf '<!-- instance-key: %s -->\nMerged into train/next at abc1234 on two OKs - author: Windows fixtures green, CI green.\n' "$B" > "$T/os-relay.md"
probe "the incident: a merge note relaying the author's Windows result" "gh pr comment 5 -R o/r --body-file $N/os-relay.md" allow
printf '<!-- instance-key: %s -->\nWindows: OK at abc1234, all fixtures pass.\n' "$B" > "$T/os-colon.md"
probe "control: a real 'Windows: OK at <sha>' by another instance still needs the lines" "gh pr comment 5 -R o/r --body-file $N/os-colon.md" block
case "$LAST_OUT" in *review-post.py*) ok "the OS-review hold names review-post.py" ;; *) bad "OS-review hold: ${LAST_OUT:0:200}" ;; esac
case "$LAST_OUT" in *"--kind content+os --os"*) ok "the OS-review hold names the content+os kind" ;; *) bad "OS-review hold kind: ${LAST_OUT:0:300}" ;; esac
# Windows review of #508: the one OS check at a merge train's head carries no content lines - its members do
pr "## Merge train train/x
- #5 a/b 1234567
<!-- instance-key: $A -->" "helpers/x-gate.cjs" ""
printf '<!-- instance-key: %s -->\nWindows OK at head abc1234, ci-lint-local all steps passed.\n' "$B" > "$T/os-train.md"
probe "the OS check at a merge train's head" "gh pr comment 5 -R o/r --body-file $N/os-train.md" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" ""
probe "control: the same OS check on a plain PR is held" "gh pr comment 5 -R o/r --body-file $N/os-train.md" block

# CHECK 4 - merge
M="gh pr merge 5 -R o/r --merge"
printf '%s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/c-other.md"
printf '%s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$A" > "$T/c-self.md"
printf '%s\nModel: claude-sonnet-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/c-small.md"
printf 'macOS OK at abc1234 <!-- instance-key: %s -->\n' "$B" > "$T/c-os.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "" "$T/c-other.md"
probe "merge with another instance's opus content review (as a review)" "$M" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$T/c-self.md"
probe "merge with only the author's own review" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$T/c-small.md"
probe "merge reviewed on a too small model" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$T/c-os.md"
probe "merge with an OS check only" "$M" block
case "$LAST_OUT" in *review-post.py*) ok "the merge hold without a content review names review-post.py" ;; *) bad "merge hold: ${LAST_OUT:0:200}" ;; esac
probe "override names why" "$M # CONTENT-REVIEW-OK: data PR, no second reviewer in this repo" allow
# DELTA REVIEW (2026-12-10, #935): a later review by the same key with only a Verdict counts on its earlier full review
printf 'Fit: the change belongs here and replaces the old reader in one place.\nDesign: fixed at the writer, the level is right.\nCost: one more read per merge, measured under a second.\nGaps: fed the other OS form and a look-alike name, both held as they should.\nVerdict: changes-requested at abc1234\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$B" > "$T/c-full-neg.md"
printf 'Delta at def5678: the fix closes the finding.\nVerdict: approve at def5678\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$B" > "$T/c-delta.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-full-neg.md")@2026-12-10T10:00:00Z,$(native "$T/c-delta.md")@2026-12-10T12:00:00Z"
probe "a delta approve by the same reviewer after its full review counts" "$M" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-delta.md")@2026-12-10T12:00:00Z"
probe "control: a verdict-only review without an earlier full review of that key is held" "$M" block
# RELEASE-ONLY (2026-12-03, release 2.1.8): a release commit (changelog text, the version line) inherits the reviews of the
# head it sits on - no review of identical code; a diff that touches anything else is held as before
printf 'diff --git a/.claude-plugin/plugin.json b/.claude-plugin/plugin.json\n--- a/x\n+++ b/x\n-  "version": "2.1.7",\n+  "version": "2.1.8",\ndiff --git a/CHANGELOG.md b/CHANGELOG.md\n+## 2.1.8\n' > "$T/rel.diff"
printf 'diff --git a/CHANGELOG.md b/CHANGELOG.md\n+## 2.1.8\ndiff --git a/helpers/x-gate.cjs b/helpers/x-gate.cjs\n+x\n' > "$T/relcode.diff"
pr "Risk: high - release <!-- instance-key: $A -->" ".claude-plugin/plugin.json,CHANGELOG.md" ""
PR_DIFF="$(native "$T/rel.diff")" probe "merge of a release-only commit without its own review" "$M" allow
PR_DIFF="$(native "$T/relcode.diff")" probe "control: a release commit that also changes a helper" "$M" block
# VERDICT (2026-11-27, macOS instance): #654 "Verdict: not OK as is" and #662 "Verdict: changes needed (small)" at their
# heads would have passed - the verdict was never read. The latest content review per key decides.
vrev() { printf '%s\nVerdict: %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$1" "$B" > "$T/$2"; }
vrev "not OK as is - the reader keeps a second copy" v-notok.md
vrev "changes needed (small) - one fixture missing" v-changes.md
vrev "OK at ce21a59." v-ok.md
vrev "OK with findings - one non-blocking note" v-okfind.md
printf '%s\n**Verdict:** **Not OK** - blocked on the reader\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/v-bold.md"
d1=2026-11-20T10:00:00Z; d2=2026-11-21T10:00:00Z
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/v-notok.md")@$d1"
probe "merge on a review whose verdict is not OK" "$M" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T/core")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$M\"}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"o/r#5"*"$B"*"Verdict: not OK as is"*"CONTENT-REVIEW-OK"*) ok "  ... the deny names PR, key, verdict line and what lifts it";; *) bad "  ... deny text: ${out:0:300}";; esac
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "" "$(native "$T/v-changes.md")@$d1"
probe "merge on a review whose verdict is changes needed (as a review)" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/v-bold.md")@$d1"
probe "merge on a bold **Verdict:** **Not OK**" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/v-notok.md")@$d1" "$(native "$T/v-ok.md")@$d2"
probe "a later OK by the same key supersedes its not OK" "$M" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/v-notok.md")@$d2" "$(native "$T/v-ok.md")@$d1"
probe "a later not OK by the same key supersedes its OK (the other direction)" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/v-okfind.md")@$d1"
probe "merge on OK with findings" "$M" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-other.md")@$d1"
probe "merge on a review with no Verdict line (counts as before)" "$M" allow
pr "## Merge train tv
- #7 fix/a abc1234
- #8 fix/b def5678" "" ""
# the member's head is the sha its OK review names (reviewed at its own head; the train-head rule is its own section)
printf '{"body":"Risk: high - gate","headRefOid":"ce21a59000000000000000000000000000000000","files":[{"path":"helpers/x-gate.cjs"}],"comments":[{"body":%s}],"reviews":[]}' \
  "$(node -e 'process.stdout.write(JSON.stringify(require("fs").readFileSync(process.argv[1],"utf8")))' "$T/v-ok.md")" > "$T/pr-7.json"
printf '{"body":"Risk: high - gate","files":[{"path":"helpers/x-gate.cjs"}],"comments":[{"body":%s}],"reviews":[]}' \
  "$(node -e 'process.stdout.write(JSON.stringify(require("fs").readFileSync(process.argv[1],"utf8")))' "$T/v-notok.md")" > "$T/pr-8.json"
probe "a train member whose review says not OK holds the train" "$M" block
cp "$T/pr-7.json" "$T/pr-8.json"
probe "control: the same train with both members OK" "$M" allow
rm -f "$T/pr-7.json" "$T/pr-8.json"
# Round three (2026-11-28, Windows instance): (a) the FIRST verdict-looking line won, quotes and fences included;
# (b) `changes requested` / `not okay` / `not-OK` passed; (c) a newer not OK under one key was overridden by an older
# OK under another. $1 = text before the final verdict, $2 = final verdict, $3 = file, $4 = key (default B).
vtail() { printf '%s\n%s\nVerdict: %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$1" "$2" "${4:-$B}" > "$T/$3"; }
H='Risk: high - gate <!-- instance-key: '"$A"' -->'
vtail "> Verdict: changes needed (small) - quoted from round two" "OK at 093711e." v-quote.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-quote.md")@$d1"
probe "a quoted earlier verdict above a final OK does not hold (a)" "$M" allow
vtail "- Verdict: not OK as is -> held (a probe input)" "OK - all probes behave" v-bullet.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-bullet.md")@$d1"
probe "a probe bullet above a final OK does not hold (a)" "$M" allow
vtail '```
Verdict: OK | OK with findings | not OK as is
```' "not OK as is - the reader keeps a second copy" v-fence.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-fence.md")@$d1"
probe "a fenced form template above a final not OK holds (a)" "$M" block
vtail "" "changes needed - one fixture missing" v-cr0.md
printf '%s\nVerdict: OK at 093711e.\n' "$(cat "$T/v-cr0.md")" > "$T/v-last-ok.md"
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-last-ok.md")@$d1"
probe "control: an unquoted not OK then a final OK in one review passes (last line decides)" "$M" allow
for v in "changes requested - two findings" "changes required - one fixture" "not okay - reader is wrong" \
  "not-OK - reader is wrong" "$(printf '\360\237\232\253') not OK as is" "Changes Requested" \
  "changes-requested - the hyphen form a review template used" "CHANGES_REQUESTED" "request-changes" "not_ok - reader is wrong"; do
  vtail "" "$v" v-neg.md
  pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-neg.md")@$d1"
  probe "verdict '$v' holds (b)" "$M" block
done
printf '%s\nVerdict - not OK as is\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/v-dash.md"
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-dash.md")@$d1"
probe "verdict with a dash for the colon holds (b)" "$M" block
C="cccccccccc"
vtail "" "OK at 093711e." v-ok-b.md "$B"
vtail "" "not OK as is - newer finding" v-no-c.md "$C"
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-ok-b.md")@$d1,$(native "$T/v-no-c.md")@$d2"
probe "a newer not OK under key C is not undercut by an older OK under key B (c)" "$M" block
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-no-c.md")@$d1,$(native "$T/v-ok-b.md")@$d2"
probe "control: an OK under key B after C's not OK lifts it (c)" "$M" allow
# Round four (2026-11-28, Windows instance): a line starting with an inline ```...``` span opened a fence that never
# closed, an unclosed fence or a `~~~` closed by ``` hid the final not OK, and `1. Verdict:` was not read.
vtail '```git status``` was clean' "not OK as is - x" v-inline.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-inline.md")@$d1"
probe "a line starting with an inline triple-backtick span does not hide a final not OK (d)" "$M" block
vtail '```
git status' "not OK as is - the fence was never closed" v-open.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-open.md")@$d1"
probe "an unclosed fence does not hide a final not OK (d)" "$M" block
vtail '~~~
x
```' "not OK as is - tilde fence closed by backticks" v-mix.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-mix.md")@$d1"
probe "a tilde fence closed by backticks stays open and does not hide a final not OK (d)" "$M" block
vtail '~~~
Verdict: not OK as is
~~~' "OK - template above" v-tilde-ok.md
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-tilde-ok.md")@$d1"
probe "control: a closed tilde fence with a not OK template above a final OK passes (d)" "$M" allow
printf '%s\n1. Verdict: not OK as is - x\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/v-num.md"
pr "$H" "helpers/x-gate.cjs" "$(native "$T/v-num.md")@$d1"
probe "a numbered list item '1. Verdict: not OK' holds (d)" "$M" block
# Gaps (2026-11-15): a review without it counts only when it was posted before GAPS_FROM
printf '%s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$OLD" "$B" > "$T/c-nogaps.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-nogaps.md")@2026-11-15T10:00:00Z"
probe "merge on a review without Gaps, posted before the line existed" "$M" allow
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-nogaps.md")@2026-11-16T10:00:00Z"
probe "merge on a review without Gaps, posted after" "$M" block
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$T/c-nogaps.md"
probe "merge on an undated review without Gaps" "$M" block
printf '%s\nModel: claude-opus-5-5\n' "$OLD" > "$T/rev-nogaps.md"
probe "approve without a Gaps line" "gh pr review 5 -R o/r --approve --body-file $N/rev-nogaps.md" block
# 2026-12-07 (grandma3-suite #260, Windows instance's re-review): a label with a note in parentheses before its colon
# ("Gaps (what I fed it, ...):") is the same label; held as "no Gaps" and passed with a marker.
printf '%s\nGaps (what I fed it, and what came out): a re-run of the fixture with the patch line removed, red\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$OLD" "$B" > "$T/c-gaps-paren.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-gaps-paren.md")@2026-12-07T10:00:00Z"
probe "merge on a review whose Gaps label carries a note in parentheses" "$M" allow
printf '%s\nGaps (what I fed it): -\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$OLD" "$B" > "$T/c-gaps-paren-empty.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$(native "$T/c-gaps-paren-empty.md")@2026-12-07T10:00:00Z"
probe "control: the same label with an empty answer still holds" "$M" block
pr "Risk: low - docs <!-- instance-key: $A -->" "docs/x.md" "$T/c-small.md" "" 1
probe "control: low-risk docs PR, review on the smaller model" "$M" allow
pr "Risk: low - docs <!-- instance-key: $A -->" "docs/x.md" "$T/c-small.md" "" 150
probe "file list shorter than changedFiles (gh page limit): top risk, smaller model too small" "$M" block
pr "## Merge train t1
- #7 fix/a abc1234
- #8 fix/b def5678" "" ""
probe "train PR whose members lack a content review" "$M" block
# merge train 2.1.6: a note line "- #N: …" or a left-out line is no member; only #7, which has its review, is one
# the member review names its head (MH): reviewed at its own head, no train-head review needed (TRAIN HEAD below)
MH=abc1234000000000000000000000000000000000
printf 'Content review at abc1234.\n%s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$GOOD" "$B" > "$T/c-7.md"
pr "## Merge train t2
- #7 fix/a abc1234

Left out:
- #9 (conflicts with the train so far)

Train-level fixes:
- #8: a note about #8, which is no member
- #8 fix/b def5678 was merged by hand later (prose after the sha: no member line)" "" "$T/c-7.md" "" "" "$MH"
printf '{"body":"Risk: high - gate","files":[{"path":"helpers/x-gate.cjs"}],"comments":[],"reviews":[]}' > "$T/pr-8.json"
cp "$T/pr-8.json" "$T/pr-9.json"
probe "note and left-out lines of a train are no members" "$M" allow
rm -f "$T/pr-8.json" "$T/pr-9.json"
# Windows review of #587: a train with no member line in the writer's form (a 6-hex sha) was "nothing open" and merged
pr "## Merge train t3
- #7 fix/a abc123" "" ""
probe "a train whose body names no member in the writer's form is held" "$M" block
pr "## Merge train t4" "" ""
probe "an empty train body is held" "$M" block

# TRAIN HEAD (2026-11-29; design agreed with the Windows instance, shared memory
# core/reply-train-head-review-design-yes-but-name-the-train-he-2026-11-29): a member that moved after its own review
# counts when ONE content review on the train PR names the current train head sha. A real git train: #7 reviewed at a1,
# fixed to a2; #8 reviewed at its head b1; train = main + a2 + b1 (H1); a late fix a3 on #7 rebuilds it (H2).
G="$T/tr"; git init -q "$G"
gc() { git -C "$G" -c user.name=t -c user.email=t@t "$@"; }
gc commit -q --allow-empty -m base; base=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b m7; gc commit -q --allow-empty -m a1; a1=$(git -C "$G" rev-parse HEAD)
gc commit -q --allow-empty -m a2; a2=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b m8 "$base"; gc commit -q --allow-empty -m b1; b1=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b train "$base"; gc merge -q --no-ff -m "Merge pull request #7 from o/m7" "$a2"; gc merge -q --no-ff -m "Merge pull request #8 from o/m8" "$b1"
H1=$(git -C "$G" rev-parse HEAD)
gc update-ref refs/remotes/origin/main "$base"   # the release check reads the members from git since main
gc checkout -q m7; gc commit -q --allow-empty -m a3; a3=$(git -C "$G" rev-parse HEAD)
gc checkout -q train; gc merge -q --no-ff -m "Merge pull request #7 from o/m7" "$a3"; H2=$(git -C "$G" rev-parse HEAD)
# a member PR: $1 nr, $2 head, $3 comma list of review files (key B unless the file says otherwise)
mpr() { node -e 'const fs=require("fs"); process.stdout.write(JSON.stringify({body: "Risk: high - gate <!-- instance-key: '"$A"' -->", headRefOid: process.argv[1], files: [{path: "helpers/x-gate.cjs"}], comments: (process.argv[2]||"").split(",").filter(Boolean).map((f) => ({body: fs.readFileSync(f, "utf8")})), reviews: []}))' "$2" "${3-}" > "$T/pr-$1.json"; }
# a review: $1 file, $2 the sha text, $3 verdict, [$4 key, default B], [$5 model, default opus]
rv() { printf 'Content review at %s.\n%s\nVerdict: %s\nModel: %s <!-- instance-key: %s -->\n' "$2" "$GOOD" "$3" "${5:-claude-opus-5-5}" "${4:-$B}" > "$T/$1"; }
rv th-m7-a1.md "${a1:0:7}" "OK"
rv th-m8-b1.md "${b1:0:7}" "OK"
rv th-h1.md "the train head $H1" "OK at the train head"
rv th-h1-short.md "the train head ${H1:0:7}" "OK"
rv th-h1-six.md "the train head ${H1:0:6}" "OK"
rv th-h1-notok.md "the train head ${H1:0:7}" "changes requested - the late fix drops a case"
rv th-h1-self.md "the train head ${H1:0:7}" "OK" "$A"
rv th-h1-small.md "the train head ${H1:0:7}" "OK" "$B" claude-sonnet-5-5
rv th-h2.md "the train head ${H2:0:7}" "OK"
rv th-m7-a2.md "${a2:0:7}" "OK"
train_pr() { # $1 train head, $2 member line sha for #7, $3 comma list of train-PR review files
  pr "## Merge train train/th
- #7 m7 $2
- #8 m8 $b1" "" "$3" "" "" "$1"; }
TH="gh pr merge 5 -R o/r --merge"
mpr 7 "$a2" "$T/th-m7-a1.md"; mpr 8 "$b1" "$T/th-m8-b1.md"
train_pr "$H1" "$a2" ""
PCWD="$G" probe "train head: #7 moved after its review, no review at the train head" "$TH" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"#7: head ${a2:0:7} moved"*) case "$out" in *"#8:"*) bad "  ... names #8, which was reviewed at its head: ${out:0:300}";; *) ok "  ... the deny names the moved member #7 only";; esac;; *) bad "  ... deny text: ${out:0:300}";; esac
train_pr "$H1" "$a2" "$T/th-h1.md"
PCWD="$G" probe "train head: one review naming the full train head sha covers the moved member" "$TH" allow
train_pr "$H1" "$a2" "$T/th-h1-short.md"
PCWD="$G" probe "train head: a 7-hex train head sha counts" "$TH" allow
train_pr "$H1" "$a2" "$T/th-h1-six.md"
PCWD="$G" probe "train head (gap: short sha): a 6-hex prefix is not read" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1-notok.md"
PCWD="$G" probe "train head (gap: verdict): a review at the train head that says changes requested" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1-self.md"
PCWD="$G" probe "train head: a review by the member's own author does not cover it" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1-small.md"
PCWD="$G" probe "train head: a review below the member's model minimum does not cover it" "$TH" block
# Windows train review at d06e26e (B3): across keys the newer side wins, as for a single PR - a positive review at the
# head by B, then "changes requested" at the same head by C, held; the reverse order lifts it
C="cccccccccc"
rv th-h1-notok-c.md "the train head ${H1:0:7}" "changes requested - a case is missing" "$C"
# native paths: Git Bash converts a lone /tmp path argument for node, not one joined with `@<date>,` (train CI c4e2e53:
# node read D:\tmp\..., the PR JSON stayed empty and both cases passed or failed on nothing)
train_pr "$H1" "$a2" "$N/th-h1-short.md@2026-11-29T10:00:00Z,$N/th-h1-notok-c.md@2026-11-29T11:00:00Z"
PCWD="$G" probe "train head (B3): positive by B at 10:00, then changes requested by C at 11:00, both at the head" "$TH" block
train_pr "$H1" "$a2" "$N/th-h1-notok-c.md@2026-11-29T10:00:00Z,$N/th-h1-short.md@2026-11-29T11:00:00Z"
PCWD="$G" probe "control (B3): changes requested by C at 10:00, then positive by B at 11:00, lifts it" "$TH" allow
# which sha a review signs: the Verdict line's first, else the head line's first, else the prose outside fences and
# outside lines that say "not read" (Windows train review at d06e26e: a sha anywhere counted as reviewed at)
printf 'Reviewed at %s; the train moved to %s since, which I have not read.\n%s\nVerdict: OK at %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${a1:0:7}" "${H1:0:7}" "$GOOD" "${a1:0:7}" "$B" > "$T/th-moved.md"
train_pr "$H1" "$a2" "$T/th-moved.md"
PCWD="$G" probe "train head (sha read): 'reviewed at a1, moved to <head>, not read', Verdict OK at a1" "$TH" block
printf 'Content review.\nThe train moved since; I have not read %s.\n%s\nVerdict: OK\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H1:0:7}" "$GOOD" "$B" > "$T/th-unread.md"
train_pr "$H1" "$a2" "$T/th-unread.md"
PCWD="$G" probe "train head (sha read): the head sha only in a 'not read' sentence" "$TH" block
printf 'Content review.\n```\ngit log --oneline %s\n```\n%s\nVerdict: OK\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H1:0:7}" "$GOOD" "$B" > "$T/th-fence.md"
train_pr "$H1" "$a2" "$T/th-fence.md"
PCWD="$G" probe "train head (sha read): the head sha only inside a code fence" "$TH" block
printf 'Train head reviewed: %s (branch train/th). It follows %s, reviewed earlier.\n%s\nVerdict: OK\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "$H1" "${a1:0:7}" "$GOOD" "$B" > "$T/th-headline.md"
train_pr "$H1" "$a2" "$T/th-headline.md"
PCWD="$G" probe "control (sha read): the head line names the train head first, an older sha after it" "$TH" allow
printf 'Content review.\n```\ngit log --oneline %s\n```\n%s\nVerdict: OK at %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${a1:0:7}" "$GOOD" "${H1:0:7}" "$B" > "$T/th-verdict.md"
train_pr "$H1" "$a2" "$T/th-verdict.md"
PCWD="$G" probe "control (sha read): the Verdict line names the train head, an older sha in a fence" "$TH" allow
# Windows review of #713 (2026-12-02): a range <old>..<head> signed its OLD end (P1, P2); a head sha in a four-space
# indented code block counted as signed (P3)
printf 'Train head reviewed: %s\n%s\nVerdict: OK for the delta %s..%s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H1:0:7}" "$GOOD" "${a1:0:7}" "${H1:0:7}" "$B" > "$T/th-range-v.md"
train_pr "$H1" "$a2" "$T/th-range-v.md"
PCWD="$G" probe "train head (range): 'Verdict: OK for the delta <old>..<head>' signs the head (P1)" "$TH" allow
printf 'Delta review of %s...%s.\n%s\nVerdict: OK\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${a1:0:7}" "${H1:0:7}" "$GOOD" "$B" > "$T/th-range-h.md"
train_pr "$H1" "$a2" "$T/th-range-h.md"
PCWD="$G" probe "train head (range): a head line 'Delta review of <old>...<head>' signs the head (P2)" "$TH" allow
printf 'Content review.\n\n    git log --oneline %s\n\n%s\nVerdict: OK\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H1:0:7}" "$GOOD" "$B" > "$T/th-indent.md"
train_pr "$H1" "$a2" "$T/th-indent.md"
PCWD="$G" probe "train head (sha read): the head sha only in an indented code block (P3)" "$TH" block
# the keyless-member limit (named in docs/content-review.md): a member body without an instance key has no known
# author, so a train-head review by its real author counts - the same limit reviewed() has for a single PR
mpr 7 "$a2" "$T/th-m7-a1.md"
sed -i.bak 's/ <!-- instance-key: [0-9a-f]* -->//' "$T/pr-7.json"
train_pr "$H1" "$a2" "$T/th-h1-self.md"
PCWD="$G" probe "limit (named): a keyless member is covered by a train-head review of its unknown author" "$TH" allow
# ...but the limit does not widen to a keyless member with NO review of its own (Windows review of #874, gap 1): its
# author is unknown, so no train-head review can be told apart from its own - it stays held as "no content review"
mpr 7 "$a2" ""
sed -i.bak 's/ <!-- instance-key: [0-9a-f]* -->//' "$T/pr-7.json"
PCWD="$G" probe "keyless member with an empty thread: a train-head review by its real author does not cover it" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1.md"
PCWD="$G" probe "keyless member with an empty thread: no train-head review covers it, also another instance's" "$TH" block
mpr 7 "$a2" ""
train_pr "$H1" "$a2" "$T/th-h1.md"
# ONE review round per train (operator 2026-12-08): the train-head review covers a member with no review of its own
# (was held here as "gap: never reviewed" - train #832 would have needed 71 member reviews)
PCWD="$G" probe "train head: a member with an empty thread is covered by the train-head review" "$TH" allow
train_pr "$H1" "$a2" ""
PCWD="$G" probe "control: a member with an empty thread and no train-head review is held" "$TH" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"#7: no review of its own"*) ok "  ... the deny says #7 has no review of its own";; *) bad "  ... deny text for the unreviewed member: ${out:0:300}";; esac
train_pr "$H1" "$a2" "$T/th-h1-notok.md"
PCWD="$G" probe "control: a member with an empty thread and a NEGATIVE train-head review is held" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1-self.md"
PCWD="$G" probe "control: a member with an empty thread, the train-head review by its own author does not cover it" "$TH" block
train_pr "$H1" "$a2" "$T/th-h1.md"
mpr 7 "$a3" "$T/th-m7-a1.md"
train_pr "$H2" "$a3" "$T/th-h1.md"
PCWD="$G" probe "train head (gap: rebuilt): the train moved to H2 after the review named H1" "$TH" block
train_pr "$H2" "$a3" "$T/th-h2.md"
PCWD="$G" probe "control: a new review at the rebuilt head H2 covers it" "$TH" allow
train_pr "$H1" "$a2" "$T/th-h1.md"
PCWD="$G" probe "train head: a member head (a3) that is not in the train head H1 is held" "$TH" block
mpr 7 "$a2" "$T/th-m7-a1.md"
PCWD="$T/core" probe "train head: a clone that cannot read the train head holds the moved member" "$TH" block
mpr 7 "$a2" "$T/th-m7-a2.md"
train_pr "$H1" "$a2" ""
PCWD="$G" probe "control: a member whose review names its own head needs no train-head review" "$TH" allow
mpr 7 "$a2" "$T/th-m7-a1.md"
pr "Risk: high - gate <!-- instance-key: $A -->" "helpers/x-gate.cjs" "$T/th-m7-a1.md" "" "" "$a2"
PCWD="$G" probe "control: a single PR outside a train whose review names an older sha merges as before" "$TH" allow

# ONE REVIEW ROUND (operator 2026-12-08/12-10): a PR into train/next merges with no review of its own; the release PR
# train/next -> main needs ONE review at its head by another instance with a verdict line per member.
rm -f "$T"/pr-[0-9]*.json   # members carry no own review here unless a case gives one (rolling, below)
# $1 body, $2 base, $3 head branch, $4 head sha, $5 comma list of comment files
# PRBY (the PR author's login) and BY (every comment's login, MEMBER) are optional: set, they are written into the JSON
rel() { node -e 'const fs=require("fs"); const by=process.env.BY; process.stdout.write(JSON.stringify({...(process.env.PRBY ? {author: {login: process.env.PRBY}} : {}), body: process.argv[1], baseRefName: process.argv[2], headRefName: process.argv[3], headRefOid: process.argv[4], files: [{path: "helpers/x-gate.cjs"}], comments: (process.argv[5]||"").split(",").filter(Boolean).map((f) => ({body: fs.readFileSync(f, "utf8"), ...(by ? {author: {login: by}, authorAssociation: "MEMBER"} : {})})), reviews: []}))' "$@" > "$T/pr.json"; }
rel "Risk: high - gate <!-- instance-key: $A -->" train/next feat/x "$a2" ""
probe "a PR into train/next without a review of its own merges" "$M" allow
probe "a squash merge into train/next is held" "gh pr merge 5 -R o/r --squash" block
probe "a squash merge written GH is held like gh" "GH pr merge 5 -R o/r --squash" block
probe "a rebase merge into train/next is held (short flag)" "gh pr merge 5 -R o/r -r" block
probe "control: --squash named only in a comment or a quoted subject does not hold" "gh pr merge 5 -R o/r --merge --subject 'no --squash' # not --squash" allow
probe "a squash in combined short flags into train/next is held" "gh pr merge 5 -R o/r -ds" block
probe "a squash given as --squash=true into train/next is held" "gh pr merge 5 -R o/r --squash=true" block
probe "a merge into train/next that names no method is held" "gh pr merge 5 -R o/r --auto" block
probe "a squash inside bash -c into train/next is held" "bash -c 'gh pr merge 5 -R o/r --squash'" block
probe "a squash inside a trap into train/next is held" "trap 'gh pr merge 5 -R o/r --squash' EXIT" block
probe "control: a flag value or a later command's -r does not hold" "gh pr merge 5 -R o/r -m -t -s && git pull -r" allow
probe "control: combined short flags with the merge method pass" "gh pr merge 5 -R o/r -dm" allow
# Two PRs in one command, each with its own method (review of #1231): the hold names the PR whose method is wrong.
# PR 9 lives in another repo and goes into main; without a review it is held for that, by its own name.
cp "$T/pr.json" "$T/pr-5.json"; cp "$T/pr.json" "$T/pr-6.json"
rel "Risk: high - gate <!-- instance-key: $A -->" main feat/y "$a2" ""; mv "$T/pr.json" "$T/pr-9.json"; cp "$T/pr-5.json" "$T/pr.json"
names() { case "$LAST_OUT" in *"$2"*) ok "$1 names $2";; *) bad "$1 does not name $2: ${LAST_OUT:0:200}";; esac; }
probe "a merge next to an unreviewed squash in another repo" "gh pr merge 5 -R o/r --merge && gh pr merge 9 -R x/y --squash" block
names "  the hold" "x/y#9 "
probe "two PRs into train/next, the second squashed" "gh pr merge 5 -R o/r --merge && gh pr merge 6 -R o/r --squash" block
names "  the hold" "o/r#6 - a PR into"
probe "control: the first of the two squashed" "gh pr merge 5 -R o/r --squash && gh pr merge 6 -R o/r --merge" block
names "  the hold" "o/r#5 - a PR into"
probe "control: both merged with --merge" "gh pr merge 5 -R o/r --merge && gh pr merge 6 -R o/r --merge" allow
probe "control: a squash whose number only the running command knows still holds" "gh pr merge 5 -R o/r --merge; gh pr merge \$PRNR -R o/r --squash" block
probe "a squash in a trap beside a merge of another PR" "trap 'gh pr merge 6 -R o/r --squash' EXIT; gh pr merge 5 -R o/r --merge" block
names "  the hold" "o/r#6 - a PR into"
probe "control: a merge in a trap beside a merge of another PR" "trap 'gh pr merge 6 -R o/r --merge' EXIT; gh pr merge 5 -R o/r --merge" allow
probe "a squash whose number is a set variable, beside a merge of another PR" "N=6; gh pr merge 5 -R o/r --merge; gh pr merge \$N -R o/r --squash" block
names "  the hold" "names its PR by a variable"
probe "control: the variable alone" "N=6; gh pr merge \$N -R o/r --squash" block
names "  the hold" "o/r#6 - a PR into"
case "$LAST_OUT" in *"by a variable"*) bad "  the hold of a lone call speaks of another PR";; *) ok "  the hold of a lone call speaks of no other PR";; esac
rm -f "$T"/pr-[0-9]*.json
rel "Risk: high - gate <!-- instance-key: $A -->" main feat/x "$a2" ""
probe "control: the same PR into main without a review is held" "$M" block
rel "Risk: high - gate <!-- instance-key: $A -->" train/next-old feat/x "$a2" ""
probe "control: a base that only starts like train/next is held" "$M" block
REL="## Merge train train/next <!-- instance-key: $A -->
- #7 m7 $a2
- #8 m8 $b1"
# a release review: $1 file, $2 member lines, [$3 key, default B], [$4 verdict, default OK]
rr() { printf 'Train head reviewed: %s\n%s\n%s\nVerdict: %s at %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H1:0:7}" "$GOOD" "$2" "${4:-OK}" "${H1:0:7}" "${3:-$B}" > "$T/$1"; }
rr rel-all.md "- #7: approve - the late fix keeps the reader and the writer in one place
- #8: approve - one regex, fixture covers both directions"
rr rel-miss.md "- #7: approve - the late fix keeps the reader and the writer in one place"
rr rel-cr.md "- #7: approve - the late fix keeps the reader and the writer in one place
- #8: changes-requested - the fixture misses the PowerShell form"
rr rel-short.md "- #7: approve - the late fix keeps the reader and the writer in one place
- #8: approve - ok"
rr rel-self.md "- #7: approve - the late fix keeps the reader and the writer in one place
- #8: approve - one regex, fixture covers both directions" "$A"
rr rel-neg.md "- #7: approve - the late fix keeps the reader and the writer in one place
- #8: approve - one regex, fixture covers both directions" "$B" "changes requested"
rel "$REL" main train/next "$H1" "$T/rel-all.md"
PCWD="$G" probe "release PR: one review at the head with a line per member passes" "$TH" allow
rel "$REL" main train/next "$H1" "$T/rel-miss.md"
PCWD="$G" probe "release PR: one member without its verdict line holds" "$TH" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"no verdict line: #8"*) ok "  ... the deny names #8";; *) bad "  ... deny text: ${out:0:300}";; esac
rel "$REL" main train/next "$H1" "$T/rel-cr.md"
PCWD="$G" probe "release PR: one member with changes-requested holds" "$TH" block
rel "$REL" main train/next "$H1" "$T/rel-short.md"
PCWD="$G" probe "release PR: a member line without a reason holds" "$TH" block
# a blanket approval names no member (2026-12-21): "all members read, OK" at the head is a form without a finding
rr rel-blanket.md "All members read, every diff is fine: approve"
rel "$REL" main train/next "$H1" "$T/rel-blanket.md"
PCWD="$G" probe "release PR: a blanket approval without member lines holds" "$TH" block
# GitHub gives no answer: held, not passed (2026-12-21: "PR unreadable, nothing checked" went to a stderr nobody sees)
printf 'process.stderr.write("dial tcp: i/o timeout\\n"); process.exit(1)\n' > "$T/gh-down.js"
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh-down.js")" node "$(native "$GATE")" 2>&1); rc=$?
[ $rc -eq 2 ] && case "$out" in *"could not be read from GitHub"*) true;; *) false;; esac \
  && ok "merge of an unreadable PR is held and says so" || bad "unreadable PR: rc=$rc ${out:0:200}"
rel "$REL" main train/next "$H1" "$T/rel-self.md"
PCWD="$G" probe "release PR: the review by the release PR's own author does not count" "$TH" block
rel "$REL" main train/next "$H1" "$T/rel-neg.md"
PCWD="$G" probe "release PR: an overall negative Verdict holds" "$TH" block
rel "$REL" main train/next "$H2" "$T/rel-all.md"
PCWD="$G" probe "release PR: the head moved after the review holds" "$TH" block
# Windows review of #938: N1 - a line above the manifest heading must not skip the member check
rel "Release notes first.
$REL" main train/next "$H1" "$T/rel-miss.md"
PCWD="$G" probe "release PR: a line above the manifest heading still needs every member line (N1)" "$TH" block
# N2 - the body lists #7 only while the branch carries #7 and #8: the branch's list counts, not the text
rel "## Merge train train/next <!-- instance-key: $A -->
- #7 m7 $a2" main train/next "$H1" "$T/rel-miss.md"
PCWD="$G" probe "release PR: a body that drops a member the branch carries holds (N2)" "$TH" block
mpr 7 "$a2" "$T/th-m7-a2.md"; mpr 8 "$b1" "$T/th-m8-b1.md"
rel "$REL" main train/next "$H1" ""
PCWD="$G" probe "release PR: members' own reviews do not stand in for the release review" "$TH" block
# ROLLING (operator 2026-12-10): #8 has no line in the head review, but its own review by B names the head it was merged with
mpr 8 "$b1" "$T/th-m8-b1.md"; node -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f,"utf8"));j.baseRefName="train/next";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr-8.json")"
rel "$REL" main train/next "$H1" "$T/rel-miss.md"
PCWD="$G" probe "release PR: a member reviewed rolling at its own head needs no line in the head review" "$TH" allow
mpr 8 "$b1" ""; node -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f,"utf8"));j.baseRefName="train/next";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr-8.json")"
PCWD="$G" probe "control: the same member without an own review still needs its line" "$TH" block
# operator 2026-12-11: no head review needed when EVERY member has its own review at its merged head; one without still holds
for n in 7 8; do
  [ "$n" = 7 ] && mpr 7 "$a2" "$T/th-m7-a2.md" || mpr 8 "$b1" "$T/th-m8-b1.md"
  node -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f,"utf8"));j.baseRefName="train/next";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr-$n.json")"
done
rel "$REL" main train/next "$H1" ""
PCWD="$G" probe "release PR: every member reviewed rolling at its own head, no head review needed" "$TH" allow
# macOS release review of 2.1.14: with no head review, a release-named commit was judged by its subject alone - a gate
# change committed as `chore: release` passed. Its diff is read: text and version pass, code holds.
gc checkout -q -b trainrc "$H1"; echo "- a line" > "$G/CHANGELOG.md"; gc add CHANGELOG.md; gc commit -q -m "chore: release 9.9.9"; HRT=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b trainrx "$H1"; mkdir -p "$G/helpers"; echo "x" > "$G/helpers/x-gate.cjs"; gc add helpers/x-gate.cjs; gc commit -q -m "chore: release 9.9.9"; HRX=$(git -C "$G" rev-parse HEAD)
gc checkout -q train
rel "$REL" main train/next "$HRT" ""
PCWD="$G" probe "release PR: no head review, a text-only release commit on top passes" "$TH" allow
rel "$REL" main train/next "$HRX" ""
PCWD="$G" probe "release PR: no head review, a release-named commit that changes code holds" "$TH" block
mpr 8 "$b1" ""; node -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f,"utf8"));j.baseRefName="train/next";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr-8.json")"
PCWD="$G" probe "control: no head review and one member without its own review holds" "$TH" block
# ANSWERED BY A FOLLOW-UP (2026-12-22, release 2.1.18): #7 is held by B at its merged head, B approved #8 later. Every case
# states what differs from that pass case (`base`).
C="cccccccccc"
# thr: $1 nr, $2 head, $3 body, $4 changed file, $5 base, $6 comma list of <file>@<date>[@<login>, default b-gh]
thr() { node -e 'const fs=require("fs"); const [body, head, file, base, list]=process.argv.slice(1); process.stdout.write(JSON.stringify({body: body+"\n<!-- instance-key: '"$A"' -->", headRefOid: head, baseRefName: base, files: [{path: file}], reviews: [], comments: list.split(",").filter(Boolean).map((e) => { const [f, d, l]=e.split("@"); return {body: fs.readFileSync(f, "utf8"), createdAt: d, author: {login: l||"b-gh"}}; })}))' "$3" "$2" "$4" "$5" "${6//"$T"/$N}" > "$T/pr-$1.json"; }
# rx: a review with prose of its own: $1 file, $2 sha, $3 verdict, $4 prose, [$5 key], [$6 model]
# hx: a hold the same way with its review block, $7 = the blocking findings it counts (default 1)
hx() { rx "$@"; printf '<!-- review: kind=content verdict=changes-requested head=%s model=%s os=- findings=%s members=- -->\n<!-- instance-key: %s -->\n' "$2" "${6:-claude-opus-5-5}" "${7:-1}" "${5:-$B}" > "$T/hx.tail"
  { sed 's/ <!-- instance-key.*//' "$T/$1"; cat "$T/hx.tail"; } > "$T/hx.all"; mv "$T/hx.all" "$T/$1"; }
rx() { printf 'Content review.\n%s\n\n%s\nVerdict: %s\nModel: %s <!-- instance-key: %s -->\n' "$4" "$GOOD" "$3 at $2" "${6:-claude-opus-5-5}" "${5:-$B}" > "$T/$1"; }
say() { printf '%s\n%s\n' "$2" "${3-<!-- instance-key: $B -->}" > "$T/$1"; }
D0=2026-11-30T10:00:00Z; D1=2026-12-01T10:00:00Z; D2=2026-12-02T10:00:00Z; D3=2026-12-03T10:00:00Z
hx f-hold.md "$a2" "changes requested" "One finding: the late fix drops a case."
rx f-ok.md "${b1:0:7}" approve "Read the diff and the three findings it answers, all measured."
base() { R7=high; FILE8=helpers/x-gate.cjs; BASE8=train/next; B8="Follow-up to two merged changes: #6, #7. One commit per finding."; T7="$T/f-hold.md@$D1"; T8="$T/f-ok.md@$D2"; HR=""; HRJ=""; }
fu() { # $1 label, $2 allow|block; reads what base() set, then resets it
  thr 7 "$a2" "Risk: $R7 - the case under test" "docs/a.md" train/next "$T7"
  thr 8 "$b1" "$B8" "$FILE8" "$BASE8" "$T8"
  rel "$REL" main train/next "$H1" "$HR"
  # HRJ: dated comments for the release PR
  [ -z "$HRJ" ] || node -e 'const fs=require("fs"); const [p,j]=process.argv.slice(1); const o=JSON.parse(fs.readFileSync(p,"utf8")); o.comments=JSON.parse(fs.readFileSync(j,"utf8")); fs.writeFileSync(p, JSON.stringify(o))' "$N/pr.json" "${HRJ/"$T"/$N}"
  PCWD="$G" probe "follow-up: $1" "$TH" "$2"; base; }
base
fu "the holding side approved it later, its body names #7 - passes" allow
B8="Touches the same file as #7."; fu "a body that only mentions #7 - holds" block
B8="Follow-up to #70 and #7a."; fu "#70 and #7a are not #7 - holds" block
B8="Follow-up to other/repo#7."; fu "#7 of another repo - holds" block
B8="Follow-up to #6. It leaves #7 alone."; fu "#7 named after the first sentence only - holds" block
BT='```'; B8="$BT
Follow-up to #7
$BT"; fu "the line only inside a code fence - holds" block
# a body line that limits itself does not claim the blocking finding (Windows review of #1210, X1 and X10)
B8="Follow-up to the non-blocking findings of #7."; fu "the line claims only the non-blocking findings - holds" block
B8="Follow-up to #7 (its docs only; the gate finding goes into a later PR)."; fu "the line leaves the blocking part for later - holds" block
B8="Follow-up to the review of #7: the blocking finding is fixed."; fu "control: the line names the blocking finding - passes" allow
rx f-line.md "${b1:0:7}" approve "- #7: approve - its three findings are fixed here"
B8="No word of it."; T8="$T/f-line.md@$D2"; fu "a member line in the approve instead of the body line - passes" allow
# one approve answers only what the follow-up names: a body line stands for ONE blocking finding, a member line for all
hx f-hold2.md "$a2" "changes requested" "Two findings." "$B" claude-opus-5-5 2
T7="$T/f-hold2.md@$D1"; fu "the hold counts two blocking findings, only the body names #7 - holds" block
T7="$T/f-hold2.md@$D1"; T8="$T/f-line.md@$D2"; fu "control: two blocking findings, a member line in the approve - passes" allow
rx f-hold0.md "$a2" "changes requested" "It is not ready."
T7="$T/f-hold0.md@$D1"; fu "a hold in prose without a count, only the body names #7 - holds" block
# the approve says the member is open
rx f-open1.md "${b1:0:7}" approve "The blocking finding of #7 is NOT answered here."
T8="$T/f-open1.md@$D2"; fu "the approve says #7 is not answered - holds" block
rx f-open2.md "${b1:0:7}" approve "#7: the first finding is fixed. The second
is still there."
T8="$T/f-open2.md@$D2"; fu "the sentence after the one naming #7 says still - holds" block
rx f-open3.md "${b1:0:7}" approve "- #7: changes-requested - its blocking finding stands"
T8="$T/f-open3.md@$D2"; fu "the approve holds #7 in a member line - holds" block
# (Windows review of #1210, X9, X7, X6)
rx f-open4.md "${b1:0:7}" approve "#7 was not part of this check."
T8="$T/f-open4.md@$D2"; fu "the approve says #7 was not part of the check - holds" block
rx f-open5.md "${b1:0:7}" approve "#7 needs one more case before its finding is done."
T8="$T/f-open5.md@$D2"; fu "the approve says #7 needs one more case - holds" block
rx f-open6.md "${b1:0:7}" approve "- #7: approve - one of the two findings is fixed here, the other is still open"
T7="$T/f-hold2.md@$D1"; T8="$T/f-open6.md@$D2"; fu "the approve line of #7 itself says one is still open - holds" block
rx f-delta.md "${b1:0:7}" approve "Only a test line changed since."
T8="$T/f-open1.md@$D1,$T/f-delta.md@$D2"; fu "an earlier approve there says #7 is not answered, the delta is silent - holds" block
rx f-fine.md "${b1:0:7}" approve "All three findings of #7 are fixed, measured one by one. The older form is documented too."
T8="$T/f-fine.md@$D2"; fu "control: the approve says the findings of #7 are fixed - passes" allow
# the model the HELD member needs, not the one the follow-up needs
rx f-small.md "${b1:0:7}" approve "Read the diff and the finding it answers." "$B" claude-sonnet-5-5
FILE8=docs/a.md; B8="Risk: low - one line of a document
Follow-up to #7."; T8="$T/f-small.md@$D2"; fu "approved on a smaller model than #7 needs - holds" block
R7=low; FILE8=docs/a.md; B8="Risk: low - one line of a document
Follow-up to #7."; T8="$T/f-small.md@$D2"; fu "control: the same approve for a #7 of low risk - passes" allow
hx f-hold-small.md "$a2" "changes requested" "One finding." "$B" claude-sonnet-5-5
T7="$T/f-hold-small.md@$D1"; fu "#7 itself was read on a smaller model than it needs - holds" block
hx f-hold-old.md "$a1" "changes requested" "One finding."
T7="$T/f-hold-old.md@$D1"; fu "#7 moved after the hold, nobody read what was merged - holds" block
# time: the hold after the approve, and anything newer by the same side that is no plain approve
T7="$T/f-hold.md@$D3"; fu "the hold is newer than the approve - holds" block
T7="$T/f-hold.md@$D2"; fu "the hold and the approve carry the same time - holds" block
say f-note.md "One more thing: the PowerShell form is not covered."
T7="$T/f-hold.md@$D1,$T/f-note.md@$D3"; fu "a newer plain comment of that side on #7 - holds" block
T8="$T/f-ok.md@$D2,$T/f-note.md@$D3"; fu "a newer plain comment of that side on the follow-up - holds" block
T8="$T/f-note.md@$D1,$T/f-ok.md@$D2"; fu "control: the same comment before the approve - passes" allow
say f-bare.md "Verdict: changes requested"
T7="$T/f-hold.md@$D1,$T/f-bare.md@$D3"; fu "a newer bare 'changes requested' on #7 - holds" block
say f-cond.md "Verdict: OK once the PowerShell form is in"
T7="$T/f-hold.md@$D1,$T/f-cond.md@$D3"; fu "a newer OK with a condition on #7 - holds" block
say f-keyless.md "This does not work for me." ""
T7="$T/f-hold.md@$D1,$T/f-keyless.md@$D3"; fu "a newer comment without a key from the same login - holds" block
T7="$T/f-hold.md@$D1,$T/f-keyless.md@$D3@a-gh"; fu "control: a keyless comment from another login - passes" allow
say f-author.md "Built in #8." "<!-- instance-key: $A -->"
T7="$T/f-hold.md@$D1,$T/f-author.md@$D3@a-gh"; fu "control: a newer comment of the author's side - passes" allow
say f-plain.md "Verdict: approve"
T7="$T/f-hold.md@$D1,$T/f-plain.md@$D3"; fu "control: a newer plain approve on #7 - passes" allow
# who approved, and where
BASE8=main; fu "the follow-up is no PR into train/next - holds" block
rx f-okc.md "${b1:0:7}" approve "Read the diff and the finding it answers." "$C"
T8="$T/f-okc.md@$D2@c-gh"; fu "another key approved it - holds" block
hx f-holdc.md "$a2" "changes requested" "A second finding." "$C"
T7="$T/f-hold.md@$D1,$T/f-holdc.md@$D1@c-gh"; fu "two keys hold #7, one approved - holds" block
T7="$T/f-hold.md@$D1,$T/f-holdc.md@$D1@c-gh"; T8="$T/f-ok.md@$D2,$T/f-okc.md@$D2@c-gh"; fu "control: both keys approved - passes" allow
rx f-okold.md "${base:0:7}" approve "Read the diff and the finding it answers."
T8="$T/f-okold.md@$D2"; fu "the follow-up moved after its approve - holds" block
rr f-rel8.md "- #8: approve - one regex, fixture covers both directions" "$C"
HR="$T/f-rel8.md"; T8="$T/f-okold.md@$D2"; fu "the same, and a third key judged the follow-up in the head review - holds" block
HR="$T/f-rel8.md"; fu "control: judged in the head review and approved at its head by the holding side - passes" allow

# ONE finding means one in all, and the release PR's thread is read at every head (second macOS read of #1210)
say f-second.md "**Finding (builder: PR author) - a second one: the PowerShell form is let through.**
<!-- instance-key: $B -->"
T7="$T/f-hold.md@$D1,$T/f-second.md@$D1"; fu "a second finding as a comment after the hold, body line only - holds" block
say f-small.md "**Finding (builder: PR author, non-blocking) - a typo in the header.**
<!-- instance-key: $B -->"
T7="$T/f-hold.md@$D1,$T/f-small.md@$D1"; fu "control: a non-blocking one beside the hold - passes" allow
hx f-hold-b.md "$a2" "changes requested" "Another finding, on another line."
T7="$T/f-hold-b.md@$D0,$T/f-hold.md@$D1"; fu "two hold reviews at the merged head, one finding each, body line only - holds" block
T7="$T/f-hold-b.md@$D0,$T/f-hold.md@$D1"; T8="$T/f-line.md@$D2"; fu "control: the same with a member line in the approve - passes" allow
hx f-hold-a1.md "$a1" "changes requested" "Two findings." "$B" claude-opus-5-5 2
T7="$T/f-hold-a1.md@$D0,$T/f-hold.md@$D1"; fu "control: an earlier round at an older head does not count - passes" allow
rx f-okform.md "${b1:0:7}" approve "Read the diff.
**Finding (builder: PR author) - the guard of #7 accepts an empty list.**"
T8="$T/f-okform.md@$D2"; fu "the approve carries a blocking finding that names #7 - holds" block
hr() { node -e 'const fs=require("fs"); const [out,f,d]=process.argv.slice(1); fs.writeFileSync(out, JSON.stringify([{body: fs.readFileSync(f,"utf8"), createdAt: d, author: {login: "b-gh"}, authorAssociation: "MEMBER"}]))' "$N/hr.json" "$N/$1" "$2"; HRJ="$T/hr.json"; }
printf 'Train head reviewed: %s\n%s\n%s\nVerdict: changes requested at %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${a1:0:7}" "$GOOD" "- #7: changes-requested - the PowerShell form is still let through
- #8: approve - one regex, fixture covers both directions" "${a1:0:7}" "$B" > "$T/f-relold.md"
hr f-relold.md "$D3"; fu "the key holds #7 on the release PR at an older head, after its approve - holds" block
hr f-relold.md "$D3"; T8="$T/f-line.md@$D2"; fu "the same with a member line in the older approve - holds" block
hr f-relold.md "$D1"; fu "the same before the approve, body line only - holds" block
hr f-relold.md "$D1"; T8="$T/f-line.md@$D2"; fu "control: before the approve, whose member line answers it - passes" allow
say f-relnote.md "#7 must not go out."
hr f-relnote.md "$D3"; fu "a plain note of the key on the release PR against #7 - holds" block
say f-relother.md "#8 reads well, CI is running."
hr f-relother.md "$D3"; fu "control: a note on the release PR about another member - passes" allow

# MEMBERS NOT READ (2026-12-22): 12 reviewed members were named "no verdict line". Measured cause: not the time budget but
# node's 1 MB limit on a child's output. Both members approved here, 700 KB of thread each.
rel "$REL" main train/next "$H1" ""
rx f-ok7.md "${a2:0:7}" approve "Read the diff."
head -c 700000 /dev/zero | tr '\0' x > "$T/f-big.md"
thr 7 "$a2" "Risk: high - the case under test" docs/a.md train/next "$T/f-ok7.md@$D1,$T/f-big.md@$D2@a-gh"
thr 8 "$b1" "Risk: high - the case under test" docs/a.md train/next "$T/f-ok.md@$D1,$T/f-big.md@$D2@a-gh"
PCWD="$G" probe "unread: threads above 1 MB together are all read" "$TH" allow
thr 7 "$a2" "Risk: high - the case under test" docs/a.md train/next "$T/f-ok7.md@$D1"
thr 8 "$b1" "Risk: high - the case under test" docs/a.md train/next "$T/f-ok.md@$D1"
rm -f "$T/gh-failed"; export GH_FAIL_NR=8
PCWD="$G" probe "unread: a member GitHub refused once is asked again" "$TH" allow
unread() { case "$LAST_OUT" in *"no verdict line"*) bad "  ... called unreviewed: ${LAST_OUT:0:300}";; *"not read from GitHub"*": #8"*) ok "  ... named as unread, not as unreviewed";; *) bad "  ... deny text: ${LAST_OUT:0:300}";; esac; }
GH_FAIL_ALWAYS=1 PCWD="$G" probe "unread: a member GitHub refuses twice holds" "$TH" block; unread
unset GH_FAIL_NR
GH_SLOW_NR=8 CONTENT_REVIEW_GATE_BUDGET_MS=2000 PCWD="$G" probe "unread: a member over the time budget holds" "$TH" block; unread
thr 7 "$a2" "Risk: high - the case under test" docs/a.md train/next "$T/f-ok7.md@$D1"
thr 8 "$b1" "Risk: high - the case under test" docs/a.md train/next ""
PCWD="$G" probe "control: a member read and not reviewed holds" "$TH" block
case "$LAST_OUT" in *"not read from GitHub"*) bad "  ... called unread: ${LAST_OUT:0:300}";; *"no verdict line: #8"*) ok "  ... named as unreviewed, not as unread";; *) bad "  ... deny text: ${LAST_OUT:0:300}";; esac
rm -f "$T/pr-7.json" "$T/pr-8.json"
# ONE WRITER end to end (#984, both reviews asked for it): the release review as a review block (scripts/review-post.py
# --kind release). Trusted only from the login that owns its key (parties.json of the shared memory, written here):
# alpha-gh = the release PR's author (key RA), beta-gh = the reviewer (key RK). The prose around the block says nothing.
mkdir -p "$T/sm"
printf '{"people": {"alpha": {"github": "alpha-gh", "devices": {"alpha-mac": {}, "alpha-win": {}}}, "beta": {"github": "beta-gh", "devices": {"beta-win": {}}}}}\n' > "$T/sm/parties.json"
kf() { node -e 'console.log(require(process.argv[1]).keyFor(process.argv[2]))' "$(native "$ROOT/helpers/instance-key-gate.cjs")" "$1"; }
RA=$(kf alpha-mac); RK=$(kf beta-win)
RELK="## Merge train train/next <!-- instance-key: $RA -->
- #7 m7 $a2
- #8 m8 $b1"
# rb: $1 file, $2 members field, $3 key, [$4 verdict, default approve]
rb() { printf 'Release review of the whole train; read every member diff.\n<!-- review: kind=release verdict=%s head=%s model=claude-opus-5-5 os=- findings=0 members=%s -->\n<!-- instance-key: %s -->\n' "${4:-approve}" "$H1" "$2" "$3" > "$T/$1"; }
# The builder's deep read from its second device is no review by another side, neither as a block nor by its prose.
dk() { # $1 poster login, $2 key, $3 kind, [$4 older no by the reviewer]
  node -e 'const [risk, author, good, login, key, kind, h, no, rk] = process.argv.slice(1);
const block = (k, v, sha, key) => `${good}\nModel: claude-opus-5-5\nVerdict: ${v} at ${sha}\n<!-- review: kind=${k} verdict=${v === "approve" ? v : "changes-requested"} head=${sha} model=claude-opus-5-5 os=- findings=0 members=- -->\n<!-- instance-key: ${key} -->`;
const comments = [{author: {login}, body: block(kind, "approve", h, key), createdAt: "2026-12-28T03:00:00Z"}];
if (no) comments.unshift({author: {login: "beta-gh"}, body: block("content", "changes requested", "1".repeat(40), rk), createdAt: "2026-12-28T01:00:00Z"});
process.stdout.write(JSON.stringify({headRefOid: h, baseRefName: "main", headRefName: "feat/x", author: {login: "alpha-gh"}, body: `${risk}\n<!-- instance-key: ${author} -->`, files: [{path: "docs/a.md"}], changedFiles: 1, comments, reviews: []}));' \
    "Risk: high - the case under test" "$RA" "$GOOD" "$1" "$2" "$3" "$H1" "${4-}" "$RK" > "$T/pr.json"; }
RA2=$(kf alpha-win); DM="gh pr merge 5 -R o/r --merge"
dk beta-gh "$RK" content; SHARED_MEMORY_REPO="$(native "$T/sm")" probe "deep read: the other side's content review counts (control)" "$DM" allow
dk alpha-gh "$RA2" deep; SHARED_MEMORY_REPO="$(native "$T/sm")" probe "deep read: from the builder's second device it is no content review" "$DM" block
dk alpha-gh "$RA2" deep no; SHARED_MEMORY_REPO="$(native "$T/sm")" probe "deep read: ... and lifts no open no" "$DM" block
dk alpha-gh "$RA" deep; SHARED_MEMORY_REPO="$(native "$T/sm")" probe "deep read: with the builder's own key neither" "$DM" block
rb rb-all.md 7:a,8:a "$RK"
rb rb-c.md 7:a,8:c "$RK" changes-requested
rb rb-omit.md 7:a "$RK"
rb rb-self.md 7:a,8:a "$RA"
relb() { PRBY=alpha-gh BY="$1" rel "$RELK" main train/next "$H1" "$T/$2"; }
SM="$(native "$T/sm")"
relb beta-gh rb-all.md
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: the reviewer's block at the head, every member approve" "$TH" allow
relb beta-gh rb-c.md
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: one member changes-requested holds" "$TH" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | SHARED_MEMORY_REPO="$SM" PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"#8: changes-requested"*) case "$out" in *"#7: changes-requested"*) bad "  ... names #7 too: ${out:0:300}";; *) ok "  ... the deny names #8 only";; esac;; *) bad "  ... deny text: ${out:0:300}";; esac
relb beta-gh rb-omit.md
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: a member missing from the members field holds" "$TH" block
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$G")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":\"$TH\"}}" \
  | SHARED_MEMORY_REPO="$SM" PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$GATE")" 2>&1)
case "$out" in *"no verdict line: #8"*) ok "  ... the deny names #8";; *) bad "  ... deny text: ${out:0:300}";; esac
case "$out" in *"review-post.py"*"--kind release"*"--member"*) ok "the member hold names review-post.py --kind release --member";; *) bad "member hold: ${out:0:300}";; esac
mpr 8 "$b1" "$T/th-m8-b1.md"; node -e 'const fs=require("fs");const f=process.argv[1];const j=JSON.parse(fs.readFileSync(f,"utf8"));j.baseRefName="train/next";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr-8.json")"
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: the missing member with its own rolling review at its merged head passes (#981)" "$TH" allow
rm -f "$T/pr-8.json"
relb alpha-gh rb-self.md
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: a block by the release PR's own login and key does not count" "$TH" block
relb alpha-gh rb-all.md
SHARED_MEMORY_REPO="$SM" PCWD="$G" probe "release block: the reviewer's key posted by the author's login does not count" "$TH" block
# hole 4 (Windows review of the per-member verdict, 2026-12-10): a member merge whose tree is not the clean merge of its
# parents carries a change no member review saw. H3 = H1 + member #9 merged with an extra file written in the merge.
gc checkout -q -b m9 "$base"; gc commit -q --allow-empty -m c1; c1=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b train3 "$H1"; gc merge -q --no-ff --no-commit "$c1"; echo edit > "$G/in-merge.txt"; gc add in-merge.txt
gc commit -q -m "Merge pull request #9 from o/m9"; M9=$(git -C "$G" rev-parse HEAD)
gc checkout -q -b m10 "$base"; gc commit -q --allow-empty -m d1; d1=$(git -C "$G" rev-parse HEAD)
gc checkout -q train3; gc merge -q --no-ff -m "Merge pull request #10 from o/m10" "$d1"; H3=$(git -C "$G" rev-parse HEAD)
REL3="$REL
- #9 m9 $c1
- #10 m10 $d1"
rr3() { printf 'Train head reviewed: %s\n%s\n- #7: approve - the late fix keeps the reader and the writer in one place\n- #8: approve - one regex, fixture covers both directions\n- #9: approve - the member itself is an empty commit\n- #10: approve - the member itself is an empty commit\n%s\nVerdict: OK at %s\nModel: claude-opus-5-5 <!-- instance-key: %s -->\n' "${H3:0:7}" "$GOOD" "$2" "${H3:0:7}" "$B" > "$T/$1"; }
rr3 rel3-plain.md ""
rr3 rel3-named.md "Merge ${M9:0:7}: approve - the file written in the merge is the release note the member forgot"
rel "$REL3" main train/next "$H3" "$T/rel3-plain.md"
PCWD="$G" probe "release PR: a member merge with a change of its own holds when the review does not name it (hole 4)" "$TH" block
rel "$REL3" main train/next "$H3" "$T/rel3-named.md"
PCWD="$G" probe "release PR: the same merge passes once the release review names its sha" "$TH" allow
gc checkout -q train
rm -f "$T/pr-7.json" "$T/pr-8.json"
# gap: ambiguous prefix - two train commits share the token; read in the resolver (a real 7-hex collision needs ~16k commits)
amb=$(node -e 'const g=require(process.argv[1]); const c=["abc1234aaaa","abc1234bbbb","fff0000"]; process.stdout.write([JSON.stringify(g.resolveSha("abc1234",c)), g.resolveSha("abc1234a",c).sha, JSON.stringify(g.resolveSha("1234567",c))].join(" "))' "$(native "$GATE")")
[ "$amb" = '{"ambiguous":2} abc1234aaaa {}' ] && ok "train head (gap: ambiguous prefix): refused, a longer prefix resolves, no match is none" || bad "resolver: $amb"

# 2026-11-23, macOS instance (Node 25.9): after reading a large transcript, `process.exit()` hung in Node's platform
# shutdown (DisposePlatform -> uv_thread_join) - 21 of 40 runs on a real 7 MB transcript, 2 of 20 on a synthetic one -
# and the harness reported "timed out; blocking". With `process.exitCode` the same runs ended 40 of 40. The hang is
# too rare on synthetic data for a timed red case, so the fixture holds the form: the entry point sets exitCode.
main=$(sed -n '/^if (require.main === module)/,$p' "$GATE")
case "$main" in *"process.exit("*) bad "the gate's entry point calls process.exit() (hangs at Node shutdown)";; *) ok "the gate's entry point ends naturally (process.exitCode)";; esac
case "$main" in *"process.exitCode"*) ok "the gate's exit code is still set";; *) bad "the gate sets no exit code";; esac

# train #571 (2026-11-17): 55 members read one after another took 34 s against the hook's 30 s. 40 members whose gh
# answer takes 1 s each: read in parallel, the merge is judged within the budget (sequential would need 40 s).
body="## Merge train big"; for n in $(seq 100 139); do body="$body
- #$n fix/m$n abc1234"; done
pr "$body" "" "$T/c-7.md" "" "" "$MH"
for n in $(seq 100 139); do cp "$T/pr.json" "$T/pr-$n.json"; done
pr "$body" "" ""
t0=$(date +%s)
GH_DELAY_MS=1000 probe "40 members, 1 s per gh answer: all read, all reviewed" "$M" allow
t1=$(date +%s)
[ $((t1 - t0)) -le 15 ] && ok "  ... in $((t1 - t0)) s (sequential: 40 s)" || bad "  ... took $((t1 - t0)) s"
for n in $(seq 100 139); do rm -f "$T/pr-$n.json"; done
# Windows review of #590 (2026-11-18): over the budget only the slow member is unread, the answered ones count
body="## Merge train slow"; for n in $(seq 200 209); do body="$body
- #$n fix/s$n abc1234"; done
pr "$body" "" "$T/c-7.md" "" "" "$MH"
for n in $(seq 200 209); do cp "$T/pr.json" "$T/pr-$n.json"; done
pr "$body" "" ""
out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T/core")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$M")}}" \
  | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" GH_SLOW_NR=205 CONTENT_REVIEW_GATE_BUDGET_MS=3000 node "$(native "$GATE")" 2>&1)
case "$out" in *"#205 (unreadable)"*) case "$out" in *"#200 (unreadable)"*) bad "budget overrun lost the answered members: ${out:0:200}";; *) ok "budget overrun names only the slow member";; esac;; *) bad "budget overrun did not name the slow member: ${out:0:200}";; esac
# REVIEWS READ AT BUILD (2026-12-07): the slow member counts on merge-train's record when it was read for THIS train head
# at the manifest sha; a record for another head, another sha or one that says `open` keeps the hold.
TH=feed000000000000000000000000000000000000
slow() { # $1 label, $2 record lines, $3 train head in the record, $4 expect allow|block
  pr "$body

Reviews read at build (train head $3):
$2" "" "" "" "" "$TH"
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T/core")\",\"transcript_path\":\"$(native "$T/t.jsonl")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$M")}}" \
    | PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" GH_SLOW_NR=205 CONTENT_REVIEW_GATE_BUDGET_MS=3000 node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$4" = allow ]; then [ $rc -eq 0 ] && case "$out" in *"malfunction - #205 unreadable now"*) true;; *) false;; esac && ok "$1" || bad "$1: rc=$rc ${out:0:200}"
  else [ $rc -eq 2 ] && case "$out" in *"#205 (unreadable)"*) true;; *) false;; esac && ok "$1" || bad "$1: rc=$rc ${out:0:200}"; fi
}
slow "an unreadable member counts on the review read at build, said as a malfunction" "- review #205 abc1234 ok by $B" "$TH" allow
slow "  ... not when the record was read for another train head (negative control)" "- review #205 abc1234 ok by $B" "dead000000000000000000000000000000000000" block
slow "  ... not when the record names another member sha (negative control)" "- review #205 0123456 ok by $B" "$TH" block
slow "  ... not when the record says open (negative control)" "- review #205 abc1234 open" "$TH" block
# member-verdicts.cjs writes that record: one PR reviewed at its head, one without a review, one gh cannot answer
mv=$(PR_JSON="$(native "$T/pr.json")" CONTENT_REVIEW_GATE_GH="$(native "$T/gh.js")" node "$(native "$ROOT/helpers/member-verdicts.cjs")" o/r "$TH" 200:abc1234 999:abc1234 2>&1)
for n in $(seq 200 209); do rm -f "$T/pr-$n.json"; done
case "$mv" in *"Reviews read at build (train head $TH):"*"- review #200 abc1234 ok by $B"*) ok "member-verdicts records a member reviewed at its head with the reviewer's key";; *) bad "member-verdicts ok line: $mv";; esac
case "$mv" in *"- review #999 abc1234 open"*) ok "member-verdicts records a member without a review at that head as open (control)";; *) bad "member-verdicts open line: $mv";; esac
# The record's header is matched literally: every regex character in it is escaped (CodeQL on the train PR: only
# the parentheses were). A header with a dot and a backslash finds its own record, and not a line where the dot
# stands for another character.
mvp() { node -e 'const {parse}=require(process.argv[1]);const r=parse(process.argv[2],process.argv[3]);process.stdout.write(r?r.head:"none")' "$(native "$ROOT/helpers/member-verdicts.cjs")" "$1" 'a.b\c (x '; }
H40=0123456789abcdef0123456789abcdef01234567
[ "$(mvp "a.b\\c (x $H40):")" = "$H40" ] && ok "member-verdicts reads a header with a dot and a backslash literally" || bad "member-verdicts literal header: $(mvp "a.b\\c (x $H40):")"
[ "$(mvp "aXb\\c (x $H40):")" = none ] && ok "member-verdicts: the dot of the header matches no other character (control)" || bad "member-verdicts dot matched another character"
node "$(native "$ROOT/helpers/member-verdicts.cjs")" o/r short 1:abc1234 >/dev/null 2>&1; [ $? -eq 2 ] && ok "member-verdicts refuses a short train head (usage)" || bad "member-verdicts took a short head"

# A no with its reason is an answer, however short (2026-12-05: 5 of 422 reviews wrote "None at run time." for Cost and
# failed the length alone); a bare no stays empty.
miss() { node -e 'process.stdout.write(require(process.argv[1]).missing(process.argv[2]).join(","))' "$(native "$GATE")" "$1"; }
L4='Fit: the change sits where its readers already look.
Design: one reader, no second copy of the rule.
Gaps: fed it a body with every form, two failed as expected.'
[ "$(miss "$L4
Cost: None at run time.")" = "" ] && ok "a no with its reason answers Cost" || bad "a reasoned no was rejected: $(miss "$L4
Cost: None at run time.")"
[ "$(miss "$L4
Cost: None.")" = "Cost" ] && ok "a bare no stays empty (control)" || bad "a bare no was taken: $(miss "$L4
Cost: None.")"
[ "$(miss "$L4
Cost: none here")" = "Cost" ] && ok "a no with one word is still too thin (control)" || bad "a one-word no was taken"

# One filler line under every label is no review (weak-checks G19): four identical 25+ character answers, and the same
# line with only case and punctuation changed, count for none of the labels; two distinct answers keep counting.
FILL='Fit: looked at it, all fine here.
Design: looked at it, all fine here.
Cost: looked at it, all fine here.
Gaps: looked at it, all fine here.'
[ "$(miss "$FILL")" = "Fit,Design,Cost,Gaps" ] && ok "four identical filler answers count for no label" || bad "identical filler counted: [$(miss "$FILL")]"
[ "$(miss "$L4
Cost: Fed it a body with every form; two failed as expected!")" = "Cost,Gaps" ] && ok "an answer copied from another label (case and marks aside) counts for neither" \
  || bad "a near-identical copy counted: [$(miss "$L4
Cost: Fed it a body with every form; two failed as expected!")]"
[ "$(miss "$L4
Cost: one extra read per merge, measured under a second.")" = "" ] && ok "four distinct answers still count (control)" || bad "distinct answers rejected"

[ "$fail" -eq 0 ] && echo "content-review-gate fixtures: ALL passed" || { echo "content-review-gate fixtures: FAILURES"; exit 1; }
