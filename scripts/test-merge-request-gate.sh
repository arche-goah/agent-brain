#!/usr/bin/env bash
# covers: merge-request-gate os-review
# test-merge-request-gate.sh — `gh pr merge` waits while the PR body asks THIS machine for a check
# that no comment of this instance answered. Both directions, no network: a fake gh answers.
#
# WHY (2026-10-24): three "please counter-check on macOS" requests were merged unanswered.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
GATE="$ROOT/helpers/merge-request-gate.cjs"
fail=0
ok()  { echo "  OK   $1"; }
bad() { echo "  FAIL $1"; fail=1; }
native() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi; }
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
mkdir -p "$T/brain/.claude"
KEY="$(node -e 'console.log(require(process.argv[1]).keyFor("mac"))' "$(native "$ROOT/helpers/instance-key-gate.cjs")")"
# the fake gh: `api <path>` answers from $T/api.json (a path it does not know fails like gh does), everything else is the PR
cat > "$T/gh.js" <<'JS'
const fs = require('fs'), path = require('path');
// GH_SLOW = ms per call; every call is logged. The PR's commit list is the `commits/<sha>` answers put together.
if (process.env.GH_SLOW) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Number(process.env.GH_SLOW));
fs.appendFileSync(path.join(path.dirname(process.argv[1]), 'calls.log'), process.argv.slice(2, 4).join(' ') + '\n');
if (process.argv[2] === 'api' && /^repos\//.test(process.argv[3] || '')) {
  const f = path.join(path.dirname(process.argv[1]), 'api.json');
  const all = fs.existsSync(f) ? JSON.parse(fs.readFileSync(f, 'utf8')) : {};
  const list = Object.entries(all).filter(([k]) => /\/commits\//.test(k)).map(([k, v]) => ({sha: k.split('/').pop(), ...v}));
  const a = /\/pulls\/67\/commits\?/.test(process.argv[3]) && list.length ? list : all[process.argv[3]];
  if (a === undefined) { process.stderr.write('gh: Not Found (HTTP 404)'); process.exit(1); }
  process.stdout.write(JSON.stringify(a));
} else process.stdout.write(fs.readFileSync(process.env.PR_JSON, 'utf8'));
JS

pr() { node -e 'process.stdout.write(JSON.stringify({body: process.argv[1], comments: JSON.parse(process.argv[2]).map((b) => ({body: b}))}))' "$1" "$2" > "$T/pr.json"; }
probe() { # $1 label, $2 command, $3 block|allow, [$4 OS, default darwin]
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac PR_JSON="$(native "$T/pr.json")" \
          MERGE_REQUEST_GATE_GH="$(native "$T/gh.js")" MERGE_REQUEST_GATE_OS="${4-darwin}" node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then [ "$3" = block ] && ok "$1 blocks" || bad "$1 blocked: ${out:0:160}"
  else [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}
M="gh pr merge 67 -R o/r --merge"

# The ONE reader of a merge target (review of #1057, Windows instance): the call's own argument, never a PR URL elsewhere
# in the line; content-review-gate and mechanism-guard read through it.
tgt() { cd "$T" && node -e 'const m=require(process.argv[1]);process.stdout.write(JSON.stringify(m.target(process.argv[2])))' "$(native "$GATE")" "$1"; }
[ "$(tgt 'gh pr merge 8 -R o/core # https://github.com/o/core/pull/7')" = '{"repo":"o/core","nr":"8"}' ] \
  && ok "target: a PR URL in a shell comment is not the target" || bad "target with a comment URL: $(tgt 'gh pr merge 8 -R o/core # https://github.com/o/core/pull/7')"
[ "$(tgt "gh pr merge 5 -R o/r --merge --subject 'see https://github.com/o/r/pull/9'")" = '{"repo":"o/r","nr":"5"}' ] \
  && ok "target: a PR URL in the subject is not the target" || bad "target with a subject URL"
[ "$(tgt 'gh pr merge https://github.com/o/r/pull/67 --squash')" = '{"repo":"o/r","nr":"67"}' ] \
  && ok "target: the PR URL as the argument is the target (control)" || bad "target URL argument"
# every form of the repo flag gh takes (Windows review of #1065: -R=V and a host returned no target, so nothing was checked)
for f in '-R=o/core' '-Ro/core' '--repo=o/core' '-R github.com/o/core' '--repo=github.com/o/core'; do
  [ "$(tgt "gh pr merge 8 $f --merge")" = '{"repo":"o/core","nr":"8"}' ] \
    && ok "target: $f is read" || bad "target with $f: $(tgt "gh pr merge 8 $f --merge")"
done
# the call names its number, the repo stands elsewhere in the line (builder's deep review of #1065: 2 of 1883 real commands)
while IFS='|' read -r want c; do
  [ "$(tgt "$c")" = "$want" ] && ok "target: $c" || bad "target of $c: $(tgt "$c"), want $want"
done <<'CASES'
{"repo":"o/r","nr":"67"}|env -C /tmp/x gh pr merge 67 --squash --match-head-commit "$(gh pr view 67 -R o/r --json headRefOid -q .headRefOid)"
{"repo":"o/r","nr":"67"}|gh pr merge "https://github.com/o/r/pull/67#issuecomment-1" --merge
{"repo":"o/r","nr":"67"}|gh pr merge https://github.com/o/r/pull/67/files --merge
{"repo":"o/r","nr":"67"}|gh pr merge 67 --merge # reviewed: https://github.com/o/r/pull/67#issuecomment-1
{"repo":"o/r","nr":"67"}|gh pr merge -st 9 67 -R o/r
null|gh pr merge 67 --merge # like https://github.com/o/r/pull/9
CASES
grep -q "require('./merge-targets.cjs').targets(cmd, ps, cwd)" "$ROOT/helpers/content-review-gate.cjs" \
  && grep -q "require('./merge-targets.cjs').targets(cmd, ps, cwd)" "$ROOT/helpers/core-merge-lint-gate.cjs" \
  && grep -q "mrg.mergeTarget(calls\[0\])" "$ROOT/helpers/mechanism-guard.cjs" \
  && ok "content-review-gate and mechanism-guard read the merge target through it" || bad "a second merge-target reader is back"

pr $'## Tests\nWindows green.\n**Please counter-check on macOS** at the head.' '[]'
probe "unanswered macOS request" "$M" block
probe "a number only the running command knows is held" 'for n in $(seq 67 68); do gh pr merge $n -R o/r --merge; done' block
probe "same request, this machine is Windows" "$M" allow win32
probe "URL form" "gh pr merge https://github.com/o/r/pull/67 --squash" block
probe "marker names where it was answered" "$M # REQUEST-ANSWERED: shared-memory reply 2026-10-24" allow
probe "not a merge" "gh pr view 67 -R o/r" allow
probe "the merge behind env, with the repo in a variable" "R=o/r; env A=b gh pr merge 67 -R \$R --merge" block
probe "a merge that is only the second of the call" "gh pr merge 5 --merge; $M" block
probe "a merge in a script the command writes and runs" $'cat > m.sh <<\'E\'\ngh pr merge 67 -R o/r --merge\nE\nbash m.sh' block
probe "a merge in a loop that waits first" 'n=3; for n in 67 68; do until gh pr checks $n -R o/r; do sleep 9; done; gh pr merge $n -R o/r --merge; done' block
pr $'Tested on macOS and Windows, all green.' '[]'
probe "a loop that waits, then merges, each PR fine" 'for n in 1 2; do until gh pr checks $n -R o/r; do sleep 9; done; gh pr merge $n -R o/r --merge; done' allow
probe "a merge in a substitution of the loop, each PR fine" 'for n in 1 2; do out=$(gh pr merge $n -R o/r --merge 2>&1); echo "$out"; done' allow
probe "three merges in one call, each fine" "for n in 1 2 3; do gh pr merge \$n -R o/r --merge; done" allow
GH_SLOW=4000 probe "a list that does not fit into the time is held by the gate itself" "for n in 1 2 3 4; do gh pr merge \$n -R o/r --merge; done" block
pr $'Please counter-check on macOS.' "[\"macOS: tests pass at abc <!-- instance-key: $KEY -->\"]"
probe "answered by this instance, naming the OS" "$M" allow
pr $'Please counter-check on macOS.' '["macOS: tests pass <!-- instance-key: 0123456789 -->"]'
probe "answered only by ANOTHER instance" "$M" block
pr $'Please counter-check on macOS.' "[\"merging <!-- instance-key: $KEY -->\"]"
probe "own comment that does not name the OS" "$M" block
pr $"Please counter-check on Windows.
<!-- instance-key: $KEY -->" '[]'
probe "own PR (body carries own key)" "$M" allow
pr $'Tested on macOS and Windows, all green.' '[]'
probe "a statement, no request" "$M" allow

# Second check (2026-10-26): in a suite or the core, every required OS says OK at the head, or the
# merge names itself a beta. Incident: two suite PRs merged with author and reviewer both on Windows.
spr() { node -e 'process.stdout.write(JSON.stringify({headRefOid: "abc1234def5678", body: process.argv[1], comments: JSON.parse(process.argv[2]).map((b) => ({body: b}))}))' "$1" "$2" > "$T/pr.json"; }
printf '{}\n' > "$T/deps.json"
printf '{"required_os": ["Windows"]}\n' > "$T/deps-win.json"
sprobe() { # same as probe, with the suite seam: $4 deps file or none, $5 OS, $6 text a block must carry
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T")\",\"tool_input\":{\"command\":$(node -e 'process.stdout.write(JSON.stringify(process.argv[1]))' "$2")}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac PR_JSON="$(native "$T/pr.json")" \
          MERGE_REQUEST_GATE_GH="$(native "$T/gh.js")" MERGE_REQUEST_GATE_OS="${5-win32}" MERGE_REQUEST_GATE_DEPS="$4" node "$(native "$GATE")" 2>&1); rc=$?
  if [ "$rc" -eq 2 ]; then
    [ "$3" = block ] || { bad "$1 blocked: ${out:0:160}"; return; }
    case "$out" in *"${6-}"*) ok "$1 blocks" ;; *) bad "$1 blocks without saying '$6': ${out:0:160}" ;; esac
  else [ "$3" = allow ] && ok "$1 allows" || bad "$1 did NOT block (rc=$rc)"; fi
}
D="$(native "$T/deps.json")"
spr 'feat: x' '["**Review: OK at head `abc1234`** (the Windows instance) - Windows, CI green"]'
sprobe "suite, the incident: Windows OK only" "$M" block "$D"
sprobe "same PR merged as a declared beta" "$M # BETA-MERGE: Windows checked, macOS open" allow "$D"
sprobe "same PR, repo is not a suite (control)" "$M" allow none
sprobe "same PR, the suite requires Windows only" "$M" allow "$(native "$T/deps-win.json")"
spr 'feat: x' '["Windows OK at head `abc1234`", "macOS: ci-lint-local rc 0 at head `abc1234`"]'
sprobe "suite, both systems OK at the head" "$M" allow "$D"
spr 'feat: x' '["Windows OK at head `abc1234`", "macOS: tests pass at head `9999999`"]'
sprobe "suite, macOS OK only at an OLDER head" "$M" block "$D"
# 2026-12-10 (#968): a content review's verdict "approve" at the head is that OS's OK
spr 'feat: x' '["Windows content review at abc1234: approve", "macOS OK at head `abc1234`"]'
sprobe "suite, the Windows content review says approve at the head (#968)" "$M" allow "$D"
# Windows review of #971: "requested" as a bare word held real OKs; only its request form is no verdict
spr 'feat: x' '["Windows OK at abc1234, the changes requested in the first round are in", "macOS OK at head `abc1234`"]'
sprobe "a real OK that mentions changes requested earlier counts (#971 finding)" "$M" allow "$D"
spr 'feat: x' '["Windows content review at abc1234: approve - the requested fixture case is there", "macOS OK at head `abc1234`"]'
sprobe "an approve that mentions the requested fixture counts (#971 finding)" "$M" allow "$D"
spr 'feat: x' '["Windows OK requested at abc1234", "macOS OK at head `abc1234`"]'
sprobe "control: 'Windows OK requested at abc123...' asks for the OK, it is none (Windows review of #979)" "$M" block "$D"
spr 'feat: x' '["Windows OK requested for abc1234 please", "macOS OK at head `abc1234`"]'
sprobe "control: 'Windows OK requested for abc12...' asks for the OK, it is none (Windows review of #979)" "$M" block "$D"
spr 'feat: x' '["Windows: OK requested at the head abc1234", "macOS OK at head `abc1234`"]'
sprobe "control: 'Windows: OK requested at the h...' asks for the OK, it is none (Windows review of #979)" "$M" block "$D"
spr 'feat: x' '["Windows content review at abc1234: changes requested", "macOS OK at head `abc1234`"]'
sprobe "control: a Windows review asking for changes is no OK" "$M" block "$D"
spr 'feat: x' '["Windows: please review and approve at abc1234", "macOS OK at head `abc1234`"]'
sprobe "control: a request that says approve is no OK (review of #952)" "$M" block "$D"
spr 'feat: x' '["Windows: approve at abc1234?", "macOS OK at head `abc1234`"]'
sprobe "control: request form 1 of the review of #970 is no OK" "$M" block "$D"
spr 'feat: x' '["Windows instance - approve at abc1234 please", "macOS OK at head `abc1234`"]'
sprobe "control: request form 2 of the review of #970 is no OK" "$M" block "$D"
spr 'feat: x' '["Asking the Windows instance: approve at abc1234, or name what holds it.", "macOS OK at head `abc1234`"]'
sprobe "control: request form 3 of the review of #970 is no OK" "$M" block "$D"
spr 'feat: x' '["Please, Windows instance: approve at abc1234 when you have run it", "macOS OK at head `abc1234`"]'
sprobe "control: request form 4 of the review of #970 is no OK" "$M" block "$D"
spr 'feat: x' '["Windows review requested: approve or request changes at abc1234", "macOS OK at head `abc1234`"]'
sprobe "control: request form 5 of the review of #970 is no OK" "$M" block "$D"
spr 'feat: x' '["Windows OK at head `abc1234`; macOS check wanted, macOS unchecked"]'
sprobe "suite, macOS named only as open" "$M" block "$D"
# 2026-11-13 (grandma3-suite #253): an OS named in the evidence of ANOTHER system's OK is no verdict for it.
spr 'feat: x' '["Windows OK at head `abc1234` - npm test rc 0 (257 tests, 256 pass - the same totals as macOS); CI green at this head."]'
sprobe "the incident: a Windows OK naming macOS in its evidence is no macOS OK" "$M" block "$D"
spr 'feat: x' '["Windows OK at head `abc1234` - npm test rc 0.", "macOS: tests pass at head `abc1234`"]'
sprobe "control: the same Windows OK plus a macOS line of its own" "$M" allow "$D"
spr 'feat: x' '["Windows OK at head `abc1234`, macOS: all 256 pass at head `abc1234`"]'
sprobe "a labelled second verdict in the same line (macOS:) stays a macOS OK" "$M" allow "$D"
# One review round (operator 2026-12-10): a PR into train/next needs no hand OS check at its head; into main it does.
bpr() { node -e 'process.stdout.write(JSON.stringify({headRefOid: "abc1234def5678", baseRefName: process.argv[1], body: "feat: x", comments: []}))' "$1" > "$T/pr.json"; }
bpr train/next
sprobe "a PR into train/next without hand OS checks" "$M" allow "$D"
bpr main
sprobe "control: the same PR into main without hand OS checks" "$M" block "$D"
bpr train/next-old
sprobe "control: a base that only starts like train/next" "$M" block "$D"
# 2027-01-02 (release 2.2.1): the release PR train/next -> main. Its portability checks are the cut's full run: no OS OK by hand.
rpr() { # $1 head branch, $2 from a fork (true|false), then "<check name>=<conclusion>" ...
  node -e 'const [h, x, ...c] = process.argv.slice(1); process.stdout.write(JSON.stringify({headRefOid: "abc1234def5678", baseRefName: "main",
    headRefName: h, isCrossRepository: x === "true", body: "chore: release", comments: [],
    statusCheckRollup: c.map((s) => ({name: s.split("=")[0], conclusion: s.split("=")[1]}))}))' "$@" > "$T/pr.json"; }
MACOK="portability (macos-latest)=SUCCESS"; WINOK="portability (windows-latest)=SUCCESS"
rec() { # $1 file the head commit touches (a name, or GitHub's entry as JSON), $2 sha the full run stands at, $3 its branch: what GitHub holds about the cut
  node -e 'const [f, at, b] = process.argv.slice(1), run = (s) => `repos/o/r/actions/workflows/ci.yml/runs?event=workflow_dispatch&status=success&head_sha=${s}`;
    const o = {"repos/o/r/commits/abc1234def5678": {files: [f[0] === "{" ? JSON.parse(f) : {filename: f}], parents: [{sha: "cut0000"}]}};
    for (const s of ["abc1234def5678", "cut0000"]) o[run(s)] = {workflow_runs: s === at ? [{head_branch: b, head_sha: s}] : []};
    process.stdout.write(JSON.stringify(o))' "$@" > "$T/api.json"; }
rec CHANGELOG.md cut0000 train/next
rpr train/next false "$MACOK" "$WINOK"
sprobe "the release PR, its run green on both systems" "$M" allow "$D"
rec .github/workflows/ci.yml cut0000 train/next
sprobe "control: a commit on top of the cut rewrites the workflow, the names alone are green" "$M" block "$D"
# second look of #1365: what a file name alone does not show
rec '{"filename": "changelog.d/x.md", "previous_filename": "helpers/x.cjs", "status": "renamed"}' cut0000 train/next
sprobe "control: a commit on top of the cut moves a helper into changelog.d/" "$M" block "$D"
rec '{"filename": ".claude-plugin/plugin.json", "patch": "@@ -1,3 +1,3 @@\n-  \"hooks\": \"a\"\n+  \"hooks\": \"b\""}' cut0000 train/next
sprobe "control: a commit on top of the cut changes the hooks line of plugin.json" "$M" block "$D"
rec '{"filename": ".claude-plugin/plugin.json"}' cut0000 train/next
sprobe "control: plugin.json without a readable patch" "$M" block "$D"
rec '{"filename": ".claude-plugin/plugin.json", "patch": "@@ -1,3 +1,3 @@\n-  \"version\": \"1.0.0\",\n+  \"version\": \"1.0.1\","}' cut0000 train/next
sprobe "the version line of plugin.json alone" "$M" allow "$D"
rec .github/workflows/ci.yml abc1234def5678 train/next
sprobe "the full run stands at that very head" "$M" allow "$D"
rec CHANGELOG.md none train/next
sprobe "control: green names, and GitHub holds no full run of the cut" "$M" block "$D"
rec CHANGELOG.md cut0000 fix/other
sprobe "control: the full run belongs to another branch" "$M" block "$D"
rm -f "$T/api.json"
sprobe "control: the record cannot be read" "$M" block "$D"
rec CHANGELOG.md cut0000 train/next
rpr train/next false "$WINOK"
sprobe "control: the release PR without a macOS run" "$M" block "$D"
rpr train/next false "portability (macos-latest)=SKIPPED" "$WINOK"
sprobe "control: the release PR, its macOS run skipped" "$M" block "$D"
rpr train/next false "$MACOK" "portability (macos-latest)=FAILURE" "$WINOK"
sprobe "control: the release PR, one of two macOS runs red" "$M" block "$D"
rpr train/next false "lint on macos-latest=SUCCESS" "$WINOK"
sprobe "control: another green check that names macOS is not the run" "$M" block "$D"
rpr train/next true "$MACOK" "$WINOK"
sprobe "control: a fork's branch of that name" "$M" block "$D"
rpr feat/x false "$MACOK" "$WINOK"
sprobe "control: any other PR into main with the same green checks" "$M" block "$D"
# 2026-12-09 (release 2.1.9, #902/#909): a release-only diff inherits the OS checks of its head.
printf 'const f=process.env.REL_DIFF;process.stdout.write(f?require("fs").readFileSync(f,"utf8"):"")\n' > "$T/rel.js"
printf 'diff --git a/CHANGELOG.md b/CHANGELOG.md\n+## 9.9.9\ndiff --git a/.claude-plugin/plugin.json b/.claude-plugin/plugin.json\n-  "version": "9.9.8",\n+  "version": "9.9.9",\n' > "$T/rel.diff"
printf 'diff --git a/helpers/x.cjs b/helpers/x.cjs\n+x\n' > "$T/code.diff"
spr 'chore: release' '["Windows OK at head `abc1234`"]'
REL_DIFF="$(native "$T/rel.diff")" RELEASE_ONLY_GH="$(native "$T/rel.js")" sprobe "release-only diff, no macOS line: inherits the head" "$M" allow "$D"
REL_DIFF="$(native "$T/code.diff")" RELEASE_ONLY_GH="$(native "$T/rel.js")" sprobe "control: a code diff, no macOS line" "$M" block "$D"

# 2026-11-15 (operator, question tool: "Ja, bauen"): a PR whose every file is under the suite's data_paths needs no OS OK.
dpr() { node -e 'const f = JSON.parse(process.argv[1]); process.stdout.write(JSON.stringify({headRefOid: "abc1234def5678", body: "data: result rows", comments: [], changedFiles: Number(process.argv[2] || f.length), files: f.map((p) => ({path: p}))}))' "$1" "${2-}" > "$T/pr.json"; }
printf '{"data_paths": ["releases/*.md", "references/fixture-types/**"]}\n' > "$T/deps-data.json"
DD="$(native "$T/deps-data.json")"
dpr '["releases/v1.2.0.md"]'
sprobe "data change: only release-record rows, no OS OK" "$M" allow "$DD"
dpr '["references/fixture-types/a/b.xml", "releases/v1.2.0.md"]'
sprobe "data change: ** crosses folders" "$M" allow "$DD"
dpr '["releases/v1.2.0.md", "mcp/src/index.ts"]'
sprobe "one code file next to the data rows: OS OK required" "$M" block "$DD"
dpr '["releases/notes/v1.2.0.md"]'
sprobe "* stays in one folder (releases/notes/x.md is no data path)" "$M" block "$DD"
dpr '["releases/v1.2.0.md.js"]'
sprobe "anchored: releases/x.md.js is not releases/*.md" "$M" block "$DD"
dpr '[]'
sprobe "no file list: not a data change" "$M" block "$DD"
dpr '["releases/v1.2.0.md"]' 150
sprobe "file list shorter than changedFiles (gh page limit): not a data change" "$M" block "$DD"
dpr '["releases/v1.2.0.md"]'
sprobe "same data PR, suite without data_paths (control)" "$M" block "$D"

# 2026-12-22: two .md files approved with `os=-` were held for a Windows OK. Text approved at the head by another instance
# needs none; every control is the same PR with one thing changed. No registry here: the authorAssociation floor.
H40=abc1234def567890abc1234def567890abc12345
doc() { # files, verdict, head of the review, key of the reviewer, [changedFiles], [kind], [a second verdict]
  node -e 'const [f, v, h, k, n, kind, v2] = process.argv.slice(1); const files = JSON.parse(f);
    const c = (x) => ({author: {login: "rev"}, authorAssociation: "MEMBER", body: "Read.\n<!-- review: kind=" + (kind || "content") + " verdict=" + x +
      " head=" + h + " model=m-1 os=- findings=" + (x === "approve" ? 0 : 1) + " members=- -->\n<!-- instance-key: " + k + " -->"});
    process.stdout.write(JSON.stringify({headRefOid: "'"$H40"'", author: {login: "aut"}, body: "docs\n<!-- instance-key: aaaaaaaaaa -->",
      changedFiles: Number(n || files.length), files: files.map((p) => ({path: p, changeType: "MODIFIED"})), comments: [c(v), ...(v2 ? [c(v2)] : [])]}))' "$@" > "$T/pr.json"; }
# one more post on doc()'s PR: $1 text (@H = the head), $2 comments|reviews, $3 first|last
post() { node -e 'const fs = require("fs"), [f, x, where, pos] = process.argv.slice(1), o = JSON.parse(fs.readFileSync(f, "utf8"));
  o[where] = o[where] || []; o[where][pos === "first" ? "unshift" : "push"]({author: {login: "rev"}, authorAssociation: "MEMBER", body: x.replace(/@H/g, "'"$H40"'") + "\n<!-- instance-key: bbbbbbbbbb -->"});
  fs.writeFileSync(f, JSON.stringify(o))' "$(native "$T/pr.json")" "$@"; }
dprobe() { SHARED_MEMORY_REPO="$(native "$T/no-registry")" sprobe "$1" "$M" "$2" "$D"; }
B10=bbbbbbbbbb
doc '["references/gotchas.md", "changelog.d/x.md"]' approve $H40 $B10; dprobe "only .md, approved at the head" allow
doc '["references/gotchas.md", "tools/x.py"]' approve $H40 $B10; dprobe "docs control: a code file next to it" block
doc '["references/gotchas.md"]' changes-requested $H40 $B10; dprobe "docs control: changes requested" block
doc '["references/gotchas.md"]' approve 1111111111111111111111111111111111111111 $B10; dprobe "docs control: approved at an older head" block
doc '["references/gotchas.md"]' approve $H40 aaaaaaaaaa; dprobe "docs control: the author's own approve" block
doc '["references/gotchas.md"]' approve $H40 $B10 150; dprobe "docs control: a cut file list" block
doc '["references/gotchas.md"]' approve $H40 $B10 '' '' changes-requested; dprobe "docs control: a later changes-requested" block
OSNO='FAIL.
<!-- review: kind=os verdict=changes-requested head=@H model=m-1 os=Windows findings=0 members=- -->'
for pos in first last; do doc '["a.md"]' approve $H40 $B10; post "$OSNO" comments $pos; dprobe "docs control: an OS fail block at the head, posted $pos" block; done
doc '["a.md"]' approve $H40 $B10; post "$OSNO" comments last; post "${OSNO/changes-requested/approve}" comments last; dprobe "docs: the OS fail block answered by a later OS approve" allow
doc '["a.md"]' approve $H40 $B10; post "Windows: not OK at @H" comments last; dprobe "docs control: an OS no in words at the head" block
doc '["a.md"]' approve $H40 $B10; post "Text only, needs no Windows OK at @H." comments last; dprobe "docs: no OS OK needed is no verdict" allow
doc '["a.md"]' approve $H40 $B10; post "$(printf '%s' "$OSNO" | sed 's/kind=os/kind=content/; s/os=Windows/os=-/')" reviews last; dprobe "docs control: changes requested as a GitHub review" block
for ct in RENAMED ''; do doc '["docs/run.md"]' approve $H40 $B10
  node -e 'const fs = require("fs"), f = process.argv[1], o = JSON.parse(fs.readFileSync(f, "utf8")); o.files[0].changeType = process.argv[2] || undefined; fs.writeFileSync(f, JSON.stringify(o))' "$(native "$T/pr.json")" "$ct"
  dprobe "docs control: a file of change type '$ct' is no proof of text" block; done
doc '["references/gotchas.md.js"]' approve $H40 $B10; dprobe "docs control: x.md.js is no text" block

# 2026-11-06 (operator, question tool: "Ja, auf solche Suiten ausweiten"): for a repo the instance lists in
# .claude/rules/os-proof.json, a green CI job named for the OS counts as that OS's check at the head.
cipr() { node -e 'process.stdout.write(JSON.stringify({headRefOid: "abc1234def5678", body: "feat: x", comments: [{body: "macOS OK at head `abc1234`"}], statusCheckRollup: [{name: "check (ubuntu-latest)", conclusion: "SUCCESS"}, {name: "check (windows-latest)", conclusion: process.argv[1]}]}))' "$1" > "$T/pr.json"; }
cipr SUCCESS
sprobe "suite, macOS OK + green windows-latest, repo NOT listed (control: old rule)" "$M" block "$D"
printf '{"ci_counts_as_os_check": {"o/r": ["Windows"]}}\n' > "$T/brain/.claude/rules/os-proof.json" 2>/dev/null || { mkdir -p "$T/brain/.claude/rules"; printf '{"ci_counts_as_os_check": {"o/r": ["Windows"]}}\n' > "$T/brain/.claude/rules/os-proof.json"; }
sprobe "suite listed, macOS OK + green windows-latest job covers Windows" "$M" allow "$D"
cipr FAILURE
sprobe "negative control: the same listed suite with a red windows job blocks" "$M" block "$D"
printf '{"ci_counts_as_os_check": {"o/r": ["Linux"]}}\n' > "$T/brain/.claude/rules/os-proof.json"
cipr SUCCESS
sprobe "negative control: the listed OS is not Windows, Windows still needs its check" "$M" block "$D"
rm -f "$T/brain/.claude/rules/os-proof.json"

# 2026-10-28 (#156-#159): the negation of ANOTHER system's clause does not cancel this one's OK.
spr 'feat: x' '["macOS: OK at `abc1234` - lint rc 0 (the macOS instance). Windows check still open.", "Windows OK at head `abc1234`"]'
sprobe "macOS OK, Windows named open in the same line" "$M" allow "$D"
spr 'feat: x' '["Windows OK at head `abc1234`, macOS open"]'
sprobe "Windows OK, macOS open in the same line" "$M" block "$D"
# 2026-10-28 (#164): a file name in a code span is no verdict; the same word outside one still is.
spr 'feat: x' '["**macOS OK at head `abc1234`**: `test-open-items.sh` all cases pass", "Windows OK at head `abc1234`"]'
sprobe "a code span naming a file with a negation word" "$M" allow "$D"
spr 'feat: x' '["**macOS OK at head `abc1234`**: test-open-items.sh red", "Windows OK at head `abc1234`"]'
sprobe "the same word outside a code span (control)" "$M" block "$D"
# 2026-11-02 (mikrotik-suite #44): a file name without backticks and the fixture phrase "red against the old code" are no
# verdict either; a real "red against main" still is.
spr 'feat: x' '["macOS: OK at `abc1234` (scripts/test-fail-fast.py, 7/7).", "Windows OK at head `abc1234`"]'
sprobe "a bare file name with a negation word" "$M" allow "$D"
spr 'feat: x' '["macOS OK at `abc1234`: all 7 cases pass (the new case red against the old code)", "Windows OK at head `abc1234`"]'
sprobe "the fixture phrase red against the old code" "$M" allow "$D"
spr 'feat: x' '["macOS OK at `abc1234`, but lint red against main", "Windows OK at head `abc1234`"]'
sprobe "red against main stays a negation (control)" "$M" block "$D"

# 2026-11-06 (agent-brain #414, #332; the reader is helpers/os-review.cjs, shared with release-preflight check 8): a
# compound word is no fail word, and a word in the evidence after "<OS> OK at head" does not cancel the verdict.
spr 'feat: x' '["**macOS OK at head `abc1234`** (the macOS instance): fixture 14/14 (new case 8 red-free both directions in one tree)", "Windows OK at head `abc1234`"]'
sprobe "a compound word (red-free) after the OK" "$M" allow "$D"
spr 'feat: x' '["macOS OK at head abc1234 — read the diff: prompt text only — read the open entries first, a matching one gets a seen-again line", "Windows OK at head `abc1234`"]'
sprobe "a word in the evidence after the verdict" "$M" allow "$D"
spr 'feat: x' '["**macOS OK at head `abc1234`** - the fixture is red", "Windows OK at head `abc1234`"]'
sprobe "a whole fail word in the verdict clause still cancels it (control)" "$M" block "$D"

# 2026-11-12 (agent-brain #473, measured on the Windows instance): an OK named as a thing or promised is no verdict.
# The reviewer's "No Windows OK yet: one finding" and the author's "The Windows OK stays with you" both counted as a
# Windows hand review at the head. Both block cases are red against the reader before this fix.
spr 'feat: x' '["macOS OK at head `abc1234`", "No Windows OK yet: one finding, builder = author side. Head abc1234."]'
sprobe "No Windows OK yet (a finding, not a verdict)" "$M" block "$D"
spr 'feat: x' '["macOS OK at head `abc1234`", "Windows finding fixed, head `abc1234`. Please re-run your probe. The Windows OK stays with you."]'
sprobe "the author asking for the Windows OK" "$M" block "$D"
spr 'feat: x' '["macOS OK at head `abc1234`", "Windows OK once the path is translated (head abc1234)"]'
sprobe "an OK promised on a condition" "$M" block "$D"
spr 'feat: x' '["macOS OK at head `abc1234`", "**Windows OK at head `abc1234`** (the Windows instance, measured once)"]'
sprobe "a real Windows OK with the instance named after it (control)" "$M" allow "$D"
# A finding comment whose evidence carries pass words is no OK: the explicit no is its verdict (13 drafts, 2026-11-12).
spr 'feat: x' '["macOS OK at head `abc1234`", "Windows check (head abc1234)\nNo Windows OK yet: 1 finding, builder = author side.\n- **Windows, measured:** 17/17 passed rc=0"]'
sprobe "a finding comment with passing suites" "$M" block "$D"
spr 'feat: x' '["macOS OK at head `abc1234`", "Windows FAIL at head abc1234: test-x.sh red; the other suites pass on Windows"]'
sprobe "Windows FAIL with pass words after it (control, blocked before too)" "$M" block "$D"

# 2026-10-28 (#157): an earlier head separated only by "update branch" merges still counts.
cpr() { node -e 'process.stdout.write(JSON.stringify({headRefOid: "fff0000aaa", body: "feat: x", commits: JSON.parse(process.argv[2]), comments: JSON.parse(process.argv[1]).map((b) => ({body: b}))}))' "$1" "$2" > "$T/pr.json"; }
OKS='["macOS OK at `abc1234`", "Windows OK at `abc1234`"]'
# mapi <second parent is ahead of the base by n> <patch before> <patch after> [<own parent>]: head fff0000aaa merges
# ba5e000 into the own parent (default abc1234def, the commit the OKs name)
mapi() { node -e 'const [n, a, b, own] = process.argv.slice(1), f = (p) => ({files: [{filename: "x.py", status: "modified", patch: p}]});
  process.stdout.write(JSON.stringify({"repos/o/r/commits/fff0000aaa": {parents: [{sha: own}, {sha: "ba5e000"}]},
    "repos/o/r/commits/abc1234def": {parents: [{sha: "0ld0000"}]}, "repos/o/r/commits/eee1111bbb": {parents: [{sha: "abc1234def"}]},
    "repos/o/r/compare/main...ba5e000": {ahead_by: Number(n)},
    ["repos/o/r/compare/ba5e000..." + own]: f(a), "repos/o/r/compare/ba5e000...fff0000aaa": f(b)}))' "$1" "$2" "$3" "${4-abc1234def}" > "$T/api.json"; }
SAME1=$'@@ -1,2 +1,3 @@\n ctx\n+mine'; SAME2=$'@@ -9,2 +9,3 @@\n other\n+mine'
mhead() { cpr "$OKS" "$(node -e 'process.stdout.write(JSON.stringify([{oid: "abc1234def", messageHeadline: "fix: x"}, {oid: "fff0000aaa", messageHeadline: process.argv[1]}]))' "$1")"; }
mapi 0 "$SAME1" "$SAME2"
# 2026-12-14: git's own line for a merge of the fetched base, and a hand-written one, dropped both OKs
for h in "Merge branch 'main' into fix/x" "Merge remote-tracking branch 'origin/main' into fix/x" "bring the branch up to date"; do
  mhead "$h"
  sprobe "OKs at the head before a base merge named: $h" "$M" allow "$D"
done
mapi 0 "$SAME1"$'\n+' "$SAME2"
sprobe "a base merge that differs by a blank line only (the CHANGELOG of 2026-12-14)" "$M" allow "$D"
mapi 3 "$SAME1" "$SAME2"
mhead "Merge branch 'feature-y' into fix/x"
sprobe "a merged feature branch the base does not hold" "$M" block "$D"
mapi 0 "$SAME1" "$SAME2"$'\n+slipped in'
mhead "Merge branch 'main' into fix/x"
sprobe "a base merge that changes a line of the PR itself" "$M" block "$D"
# no list of files is no information, on one side or on both (review of #1188: [] equalled [] and the merge passed)
nofiles() { node -e 'const fs = require("fs"), f = process.argv[1], a = JSON.parse(fs.readFileSync(f, "utf8"));
  for (const k of process.argv.slice(2)) delete a["repos/o/r/compare/ba5e000..." + k].files; fs.writeFileSync(f, JSON.stringify(a))' "$(native "$T/api.json")" "$@"; }
mapi 0 "$SAME1" "$SAME2"; nofiles abc1234def fff0000aaa
sprobe "a base merge with no file list in both compares" "$M" block "$D"
mapi 0 "$SAME1" "$SAME2"; nofiles fff0000aaa
sprobe "a base merge with no file list after it" "$M" block "$D"
# the stated limit: the PR's own line under other context, or whitespace-only lines more
mapi 0 "$SAME1" "$SAME2"$'\n+   '
sprobe "a base merge that adds a whitespace-only line (the stated limit)" "$M" allow "$D"
# <n> base merges back to the OKs: m1 (on abc1234def) .. mn (the head), each merging the next commit of the base
chain() { node -e 'const fs = require("fs"), n = Number(process.argv[1]), change = Number(process.argv[2] || 0), a = {"repos/o/r/commits/abc1234def": {parents: [{sha: "0ld0000"}]}};
  const m = (i) => i ? (i === n ? "fff0000aaa" : "aaaa00" + i + "bbb") : "abc1234def", b = (i) => "ba5e00" + i;
  const d = (from, i) => ({merge_base_commit: {sha: from}, files: [{filename: "x.py", status: "modified", patch: i >= change && change ? "+mine\n+slipped in" : "+mine"}]});
  for (let i = 1; i <= n; i++) { a["repos/o/r/commits/" + m(i)] = {parents: [{sha: m(i - 1)}, {sha: b(i)}]};
    a["repos/o/r/compare/main..." + b(i)] = {ahead_by: 0};
    a[`repos/o/r/compare/${b(i)}...${m(i - 1)}`] = d(b(i - 1), i - 1); a[`repos/o/r/compare/${b(i)}...${m(i)}`] = d(b(i), i); }
  fs.writeFileSync(process.argv[3], JSON.stringify(a));
  process.stdout.write(JSON.stringify([...Array(n + 1).keys()].map((i) => ({oid: m(i), messageHeadline: "x"}))))' "$1" "${2:-0}" "$(native "$T/api.json")"; }
cpr "$OKS" "$(chain 3)"; : > "$T/calls.log"
sprobe "OKs three base merges back" "$M" allow "$D"
n=$(grep -c '^api repos' "$T/calls.log"); [ "$n" -le 6 ] && ok "  ... read with $n calls (list, base, after, one per merge)" || bad "three merges cost $n calls"
for k in 1 2 3; do cpr "$OKS" "$(chain 3 $k)"; sprobe "OKs three base merges back, merge $k changes the PR itself" "$M" block "$D"; done
cpr "$OKS" "$(chain 3)"
GH_SLOW=1300 sprobe "OKs three base merges back, gh at 1.3 s per call (Windows, 2026-12-22)" "$M" allow "$D"
GH_SLOW=2600 sprobe "  ... and at 2.6 s per call" "$M" allow "$D"
cpr "$OKS" "$(chain 12)"
sprobe "OKs twelve base merges back, more than are read at once" "$M" allow "$D"
t0=$(date +%s)
GH_SLOW=5000 sprobe "the same at 5 s per call: held by the gate itself, with the cause" "$M" block "$D" win32 "GitHub answered too slowly"
row=$(node -e 'const s = JSON.stringify(require(process.argv[1])), i = s.indexOf("helpers/merge-request-gate.cjs"); process.stdout.write(/"timeout":(\d+)/.exec(s.slice(i))[1])' "$(native "$ROOT/hooks/pretool-gates.json")")
took=$(( $(date +%s) - t0 )); [ "$took" -lt "$row" ] && ok "  ... in $took s, under the row's $row s" || bad "the hold took $took s, the row gives $row s"
b=$(node -e 'process.stdout.write(String(require(process.argv[1]).WALK_BUDGET_MS))' "$(native "$GATE")")
[ "$b" -le $(( row * 1000 - 2000 )) ] && ok "  ... the walk's budget leaves 2 s of the row's limit" || bad "budget $b ms against a row of $row s"
rm "$T/api.json"
cpr "$OKS" '[{"oid":"abc1234def","messageHeadline":"fix: x"},{"oid":"fff0000aaa","messageHeadline":"Merge"}]'
sprobe "a base merge GitHub does not answer about (rate limit)" "$M" block "$D" win32 "could not be read from GitHub"
printf '{"repos/o/r/commits/fff0000aaa": {"parents": [{"sha": "abc1234def"}]}}' > "$T/api.json"
cpr "$OKS" '[{"oid":"abc1234def","messageHeadline":"fix: x"},{"oid":"fff0000aaa","messageHeadline":"fix: second change"}]'
sprobe "OKs at an older head before a real commit" "$M" block "$D"
mapi 0 "$SAME1" "$SAME2" eee1111bbb
cpr "$OKS" '[{"oid":"abc1234def","messageHeadline":"fix: x"},{"oid":"eee1111bbb","messageHeadline":"fix: y"},{"oid":"fff0000aaa","messageHeadline":"Merge branch '"'"'main'"'"' into fix/x"}]'
sprobe "update-branch merge after a real commit past the OK" "$M" block "$D"

# Third + fourth check (2026-10-26, merge table conditions "CI green" and "open own findings"):
# gh merges on red CI where no branch protection asks, and nothing read an open own finding.
rpr() { node -e 'process.stdout.write(JSON.stringify({body: "feat: x", statusCheckRollup: JSON.parse(process.argv[1]), comments: JSON.parse(process.argv[2]).map((b) => ({body: b}))}))' "$1" "$2" > "$T/pr.json"; }
rpr '[{"name":"lint","status":"COMPLETED","conclusion":"SUCCESS"},{"name":"tag","status":"COMPLETED","conclusion":"SKIPPED"}]' '[]'
probe "CI green, skipped check (control)" "$M" allow
rpr '[]' '[]'
probe "no CI at all (control)" "$M" allow
rpr '[{"name":"lint","status":"COMPLETED","conclusion":"FAILURE"}]' '[]'
probe "CI red" "$M" block
probe "CI red, the marker of an answered request does not cover it" "$M # REQUEST-ANSWERED: shared-memory reply 2026-10-24" block
probe "CI red, marker says why" "$M # CI-RED-OK: flaky runner, rerun green on main" allow
rpr '[{"name":"lint","status":"IN_PROGRESS","conclusion":""}]' '[]'
probe "CI still running" "$M" block
rpr '[{"name":"dependency-review","status":"IN_PROGRESS","conclusion":"SUCCESS"}]' '[]'
probe "a check with conclusion SUCCESS but a stale IN_PROGRESS status counts as green (#968)" "$M" allow
rpr '[{"context":"ci/legacy","state":"FAILURE"}]' '[]'
probe "a failed commit status" "$M" block
rpr '[]' "[\"**Finding:** the guard misses \`x\` <!-- instance-key: $KEY -->\"]"
probe "own finding open" "$M" block
probe "own finding open, the marker of an answered request does not cover it" "$M # REQUEST-ANSWERED: shared-memory reply" block
probe "own finding, marker names where it closed" "$M # FINDING-CLOSED: follow-up PR #9" allow
rpr '[]' "[\"Finding: x <!-- instance-key: $KEY -->\", \"Fixed at head, OK <!-- instance-key: $KEY -->\"]"
probe "own finding, later own OK" "$M" allow
rpr '[]' "[\"New head.\\n\\n| finding | now |\\n|---|---|\\n| the cap is gone | bounded again |\\n<!-- instance-key: $KEY -->\"]"
probe "the header row of a table that lists what was done (#1209)" "$M" allow
for h in "Finding 1: the cap is gone" "FAIL" "**F1** the cap is gone"; do
  rpr '[]' "[\"Read.\\n\\n| $h | x.cjs |\\n|---|---|\\n| y | z |\\n<!-- instance-key: $KEY -->\"]"
  probe "a finding written as the first row of a table ($h) holds" "$M" block
done
rpr '[]' "[\"Read.\\n\\n| what | where |\\n|---|---|\\n| Finding: the cap is gone | x.cjs |\\n<!-- instance-key: $KEY -->\"]"
probe "  ... a finding in a row of the table (control)" "$M" block
rpr '[]' '["Finding: x <!-- instance-key: 0123456789 -->"]'
probe "another instance's finding (not this gate's)" "$M" allow
rpr '[]' "[\"<!-- instance-key: $KEY -->\\nAnswer to the Windows re-review of 2026-11-28 (at 7ac84db). Head now fc2718d.\\n\\n- **Finding 3 (break in the PR body)** - the body now names the OSC change.\"]"
probe "the author's own answer listing the findings (a private project repo, 2026-11-28)" "$M" allow
rpr '[]' "[\"<!-- instance-key: $KEY -->\\nReply to the answer at abc1234.\\n\\n**Finding (builder: PR author)**: finding 2 is not fixed.\\n\\nVerdict: not OK as is\"]"
probe "  ... a reply that raises a new finding in the finding form (control)" "$M" block
rpr '[]' "[\"<!-- instance-key: $KEY -->\\nReply to the answer at abc1234.\\n\\nThe second point still stands.\\n\\nVerdict: not OK - the fix misses the CRLF case\"]"
probe "  ... a reply that says Verdict: not OK (control)" "$M" block
rpr '[]' "[\"<!-- instance-key: $KEY -->\\nReply to the answer at abc1234.\\n\\n**Finding 1 (builder: PR author)**: still not fixed.\"]"
probe "  ... a reply that reopens a finding in the NUMBERED form (Windows review, 2026-12-02)" "$M" block
rpr '[]' "[\"Answer to the review at abc1234.\\n\\n- **Finding 1:** fixed - a reply opens one when it carries the form (\`**Finding (builder: ...)**\`) or a \`Verdict: not OK\`.\\n\\n<!-- instance-key: $KEY -->\"]"
probe "  ... an answer that only quotes the finding form in backticks" "$M" allow
rpr '[]' "[\"<!-- instance-key: $KEY -->\\nNote on the re-review.\\n\\n- **Finding 3 (break in the PR body)** - still open.\"]"
probe "  ... the same line in a comment that is no answer (control)" "$M" block
rpr '[]' "[\"Finding: x <!-- instance-key: $KEY -->\", \"<!-- instance-key: $KEY -->\\nAnswer to the review: - **Finding 1** - fixed in abc1234.\"]"
probe "  ... an answer does not close an own finding raised before it" "$M" block
rpr '[]' "[\"Windows OK; leak-scan 0 findings, the old pattern fails both cases <!-- instance-key: $KEY -->\"]"
probe "an OK that mentions findings and fails in prose (control)" "$M" allow
# 2026-12-05 (macOS instance, measured on #729, #732, #735): the verdict line decides, not "ok/pass/green" anywhere.
# vpr: comments as a JSON array, @K stands for this instance's key line.
vpr() { KEYLINE="<!-- instance-key: $KEY -->" node -e 'const c = JSON.parse(process.argv[1]).map((b) => b.split("@K").join(process.env.KEYLINE));
  process.stdout.write(JSON.stringify({body: "feat: x", statusCheckRollup: [], comments: c.map((b) => ({body: b}))}))' "$1" > "$T/pr.json"; }
vpr '["**Content review - verdict: changes requested.**\n\n- **F1, path: x** - misses y\n\nGaps: the suite is green.\n@K"]'
probe "changes requested with a **F1 line and 'green' in Gaps" "$M" block
vpr '["Re-review at abc1234 - verdict: approve.\n\n**Finding (builder: author, non-blocking)** a\n**Finding (builder: author, non-blocking)** b\n**Finding (builder: author, non-blocking)** c\n@K"]'
probe "an approving re-review listing non-blocking findings" "$M" allow
vpr '["Verdict: changes requested\n- **F1** x\n@K", "Thanks for the review. Taken at head abc1234:\n\n- **F1** (owner) - done, the suite is green\n@K"]'
probe "an answer opening 'Thanks for the review' closes nothing" "$M" block
vpr '["Verdict: changes requested\n- **F1** x\n@K", "Answer to the review.\n**Finding (builder: macOS instance) - the path**: fixed\n@K"]'
probe "an answer reporting a finding-form line as fixed raises and closes nothing" "$M" block
# 2026-12-14 (macOS instance, #1016 and #1017): an answer opening "Author answer to the review" was no answer - its
# quoted "**Finding (blocking) - ...:** fixed" line held the merge as an own open finding
vpr '["Author answer to the review at abc1234 - fixed in def5678 (new commit on top).\n\n**Finding (blocking) - the path is not anchored:** fixed. The arm now reads the tool_use id.\n@K"]'
probe "an 'Author answer to the review' quoting a fixed finding" "$M" allow
vpr '["Author answer to the review at abc1234.\n\n**Finding (builder: PR author)**: still open, needs the other side.\n@K"]'
probe "  ... the same answer raising one in the finding form (control)" "$M" block
vpr '["Finding taken in 7cf25f02 (new commit on top).\n\n**Finding (blocking) - the lint step is skipped:** fixed, the step runs.\n@K"]'
probe "a 'Finding taken in <sha>' answer quoting a fixed finding" "$M" allow
vpr '["Both findings taken in f89ec7fd.\n\n- **F1** the path - fixed\n- **F2** the count - fixed\n@K"]'
probe "a 'Both findings taken' answer listing **F1/**F2 as fixed" "$M" allow
# Delta review of #1049 at 2aefbd32 (Windows instance): with the wider answer openings a real own finding in the numbered
# form, a FAIL line or a changes-requested verdict passed the merge (R1-R4, R7; held at train/next)
vpr '["Author answer to the review.\nVerdict: changes requested\n**F2** the count is still wrong\n@K"]'
probe "an answer with Verdict: changes requested and an open **F2** (R1)" "$M" block
vpr '["Finding taken in 7cf25f02. One more: **F2** the lock is never freed (blocking)\n@K"]'
probe "'Finding taken' with one more **F2** marked blocking (R2)" "$M" block
vpr '["All findings taken except F2: **F2** not fixed, needs the other side\n@K"]'
probe "'All findings taken except F2: **F2** not fixed' (R3)" "$M" block
vpr '["Finding taken? Not yet. **F1** still open\n@K"]'
probe "'Finding taken? Not yet. **F1** still open' (R4)" "$M" block
vpr '["Finding taken in 7cf25f02.\n  FAIL test-x still red here\n@K"]'
probe "'Finding taken' with a FAIL line (R7)" "$M" block
vpr '["Finding taken in 7cf25f02: **F2** fixed, the lock is freed\n@K"]'
probe "  ... '**F2** fixed' on the answer line raises nothing (control)" "$M" allow
vpr '["All findings taken in 7cf25f02, the `**F1**` form is quoted here only\n@K"]'
probe "  ... a **F1** inside backticks raises nothing (control)" "$M" allow
# Deep review of train/next e654e413 (macOS instance): any "fixed" on the line passed an own finding the line says is open
while IFS= read -r l; do
  vpr '["Author answer to the review at abc1234 - fixed in def5678.\n\n'"$l"'\n@K"]'
  probe "an answer line '$l' raises" "$M" block
done <<'LINES'
- **F2** is not yet fixed, blocks the merge
- **F2** isn't fixed
- **F2** (blocking) cannot be fixed here
- **F2** still to be fixed before the merge
- **F2** partly fixed, the release path is open
- **F1** fixed; **F2** still open (blocking)
**Finding (builder: PR author) - the path** is not yet fixed
LINES
while IFS= read -r l; do
  vpr '["Author answer to the review at abc1234 - fixed in def5678.\n\n'"$l"'\n@K"]'
  probe "an answer line '$l' raises nothing (control)" "$M" allow
done <<'LINES'
- **F1** fixed; **F2** fixed
- **F1**, **F2** and **F3** fixed in def5678
- **F2** the lock was never freed - fixed in def5678
- **F2** the count is not read. Fixed, with a fixture
- **F1** fixed, **F2** (non-blocking) not yet fixed
LINES
# non-blocking finding: a markdown heading or quote before the answer words
vpr '["## Author answer to the review\n\n**Finding (blocking) - the path:** fixed\n@K"]'
probe "a '## Author answer' heading is an answer" "$M" allow
vpr '["> Author answer to the review\n\n**Finding (blocking) - the path:** fixed\n@K"]'
probe "a '> Author answer' quote is an answer" "$M" allow
vpr '["Verdict: comment\n- **Finding 4 (x)** - y\n@K"]'
probe "a comment verdict with a blocking finding line" "$M" block
vpr '["Verdict: comment\n- **Finding 4 (x, non-blocking)** - y\n@K"]'
probe "  ... the same line marked non-blocking" "$M" allow
vpr '["Verdict: changes requested\n**N1: x**\n@K", "Re-review - verdict: approve\n@K"]'
probe "changes requested, then an approve" "$M" allow
vpr '["Verdict: changes requested\n- **F1** x\n@K", "Verdict: OK. No blocking finding.\n@K"]'
probe "the Windows form 'Verdict: OK. No blocking finding'" "$M" allow
vpr '["Verdict: comment\n\n| # | note |\n|---|---|\n| **Finding 1** - x | y |\n@K"]'
probe "a finding in a table row under a comment verdict" "$M" block
vpr '["Verdict: changes requested\n\n**N1: the guard misses x**\n@K"]'
probe "an **N1 line under changes requested" "$M" block
vpr '["Re-review - verdict: approve\n@K", "Reply to the answer.\n\nVerdict: not OK - x\n@K"]'
probe "an answer saying Verdict: not OK reopens" "$M" block
vpr '["Verdict: changes requested\n- **F1** x\n@K", "Pass on Windows, all green.\n@K"]'
probe "a comment without a verdict saying green closes nothing" "$M" block

# Fifth check (follow-up 5, port of an instance alpha): a finding of ANY instance that names the current head holds.
hpr() { node -e 'process.stdout.write(JSON.stringify({body: "feat: x", headRefOid: process.argv[1], statusCheckRollup: [], comments: JSON.parse(process.argv[2]).map((b) => ({body: b})), reviews: []}))' "$1" "$2" > "$T/pr.json"; }
F1='**Content review at head `abc1234`**\n**Finding (builder: the author side) — the guard misses x** <!-- instance-key: 0123456789 -->'
hpr abc1234def0 "[\"$F1\"]"
probe "another instance's finding at this head" "$M" block
probe "  ... the merge in a trap is checked too (fourth review of #1231)" "trap '$M' EXIT" block
probe "  ... a marker names where it closed" "$M # FINDING-CLOSED: answered in the thread, not a defect" allow
hpr fff0000aaa0 "[\"$F1\"]"
probe "the head moved past the finding" "$M" allow
hpr abc1234def0 '["**Content review at head `abc1234`**\n**Finding (builder: the author side, non-blocking) — x** <!-- instance-key: 0123456789 -->"]'
probe "a finding marked non-blocking" "$M" allow
hpr abc1234def0 '["Windows FAIL at head abc1234: test-guards red <!-- instance-key: 0123456789 -->"]'
probe "an OS FAIL at this head" "$M" block
hpr abc1234def0 "[\"The note recommended before merge (at abc1234) is done in fff0000. <!-- instance-key: $KEY -->\"]"
probe "the author's own answer quoting the finding" "$M" allow
hpr abc1234def0 '["**Finding (builder: the author side) — x**, no head named <!-- instance-key: 0123456789 -->"]'
probe "a finding that names no head is not judged" "$M" allow

# GitHub gives no answer (2026-12-21): the PR or the suite's dependencies.json unread is a hold, never "nothing checked";
# a repo WITHOUT the file (HTTP 404) stays no suite
down() { # $1 label, $2 fake gh, $3 want rc, $4 text the output must carry
  local out rc
  out=$(printf '%s' "{\"tool_name\":\"Bash\",\"cwd\":\"$(native "$T")\",\"tool_input\":{\"command\":\"$M\"}}" \
        | CLAUDE_PROJECT_DIR="$(native "$T/brain")" SHARED_MEMORY_SELF=mac PR_JSON="$(native "$T/pr.json")" MERGE_REQUEST_GATE_GH_DEPS=1 \
          MERGE_REQUEST_GATE_GH="$(native "$T/$2")" MERGE_REQUEST_GATE_OS=darwin node "$(native "$GATE")" 2>&1); rc=$?
  [ "$rc" -eq "$3" ] && case "$out" in *"$4"*) true;; *) false;; esac && ok "$1" || bad "$1: rc=$rc ${out:0:200}"
}
pr "A small fix." '[]'
printf 'process.stderr.write("dial tcp: i/o timeout\\n"); process.exit(1)\n' > "$T/gh-down.js"
answers() { printf 'if (process.argv[2] === "api" && /dependencies/.test(process.argv[3])) { process.stderr.write("%s\\n"); process.exit(1); }\nprocess.stdout.write(require("fs").readFileSync(process.env.PR_JSON, "utf8"))\n' "$1"; }
answers "dial tcp: i/o timeout" > "$T/gh-nodeps.js"
answers "gh: Not Found (HTTP 404)" > "$T/gh-404.js"
down "an unreadable PR is held" gh-down.js 2 "the PR of o/r#67 could not be read"
down "an unreadable dependencies.json is held" gh-nodeps.js 2 "the dependencies.json"
down "control: a repo without dependencies.json is no suite and passes" gh-404.js 0 ""
# 2026-12-22: read but broken is told apart from no answer - trying again never clears it, the ways out are named
content() { printf 'if (process.argv[2] === "api" && /dependencies/.test(process.argv[3])) { process.stdout.write("%s\\n"); process.exit(0); }\nprocess.stdout.write(require("fs").readFileSync(process.env.PR_JSON, "utf8"))\n' "$1"; }
content "$(printf '{broken' | base64)" > "$T/gh-broken.js"; content "" > "$T/gh-empty.js"
answers "expected an object but got: array ([{])" > "$T/gh-folder.js"
for k in broken empty folder; do down "a dependencies.json that is no JSON ($k) is held, the way out named" "gh-$k.js" 2 "BETA-MERGE:"; done
down "  ... and is not called unanswered" gh-broken.js 2 "GitHub answered, but"
down "no answer names GitHub's own reason, not the command" gh-nodeps.js 2 "dial tcp: i/o timeout"
down "no answer still says to run the merge again (control)" gh-nodeps.js 2 "Run the same merge again"
MB="$M"; M="$M # BETA-MERGE: macOS checked, Windows open"
down "the named way out passes a broken file" gh-broken.js 0 ""; M="$MB"

# FIFTH CHECK (2026-12-27): a high-risk suite PR waits for the building side's deep read at its head
mkdir -p "$T/sm"
OTHER="$(node -e 'console.log(require(process.argv[1]).keyFor("win"))' "$(native "$ROOT/helpers/instance-key-gate.cjs")")"
printf '{"people": {"a": {"github": "a-gh", "devices": {"mac": {"os": "macos"}, "mac2": {"os": "macos"}}}, "b": {"github": "b-gh", "devices": {"win": {"os": "windows"}}}}}\n' > "$T/sm/parties.json"
export SHARED_MEMORY_REPO="$(native "$T/sm")"
HD=abc1234def5678abc1234def5678abc1234def56; OLD=1111111def5678abc1234def5678abc1234def56
deep() { # head verdict key [model] [kind]
  printf 'read it\n<!-- review: kind=%s verdict=%s head=%s model=%s os=- findings=0 members=- -->\n<!-- instance-key: %s -->' "${5-deep}" "$2" "$1" "${4-claude-opus-5-5}" "$3"; }
dpr() { # $1 risk line, $2 files (json), then login + comment pairs; both systems are OK at the head
  node -e 'const [risk, files, key, head, base, headRef, ...c] = process.argv.slice(1);
const comments = [{body: "macOS OK at head `abc1234`"}, {body: "Windows OK at head `abc1234`"}];
for (let i = 0; i < c.length; i += 2) comments.push({author: {login: c[i]}, body: c[i + 1], createdAt: "2026-12-28T0" + i + ":00:00Z"});
const f = JSON.parse(files);
process.stdout.write(JSON.stringify({headRefOid: head, baseRefName: base, headRefName: headRef, author: {login: "a-gh"}, files: f.map((p) => ({path: p, changeType: "MODIFIED"})), changedFiles: f.length,
  body: risk + (process.env.NOKEY ? "" : "\n<!-- instance-key: " + key + " -->"), comments}));' "$1" "$2" "$KEY" "$HD" "${BASE-main}" "${HEADREF-feat/x}" "${@:3}" > "$T/pr.json"; }
HI='Risk: high - writes into the show file'; F='["src/a.ts"]'
dpr "$HI" "$F"; sprobe "high risk without a deep read" "$M" block "$D" win32 "no deep read by the side that built it"
sprobe "  ... in a repo that is no suite (control)" "$M" allow none
sprobe "  ... as a beta: the label names the systems, not the depth" "$M # BETA-MERGE: macOS checked, Windows open" block "$D" win32 "deep read"
sprobe "  ... with the operator's dated word" "$M # DEEP-READ-WAIVED: operator \"merge es so, passt\" 2026-12-27" allow "$D"
sprobe "  ... with a waiver that quotes nobody" "$M # DEEP-READ-WAIVED: small change" block "$D"
dpr 'Risk: medium - one tool answers wrongly' "$F"; sprobe "medium risk owes none (control)" "$M" allow "$D"
dpr 'Risk: medium - one tool answers wrongly' '["hooks/x.cjs"]'; sprobe "medium said, high by its files" "$M" block "$D"
dpr "$HI" '["docs/a.md"]'; sprobe "text only owes none" "$M" allow "$D"
dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY)"; sprobe "the deep read at the head" "$M" allow "$D"
dpr "$HI" "$F" b-gh "$(deep $HD approve $KEY)"; sprobe "the author's key posted by another login" "$M" block "$D"
dpr "$HI" "$F" b-gh "$(deep $HD approve $OTHER)"; sprobe "a deep read by the other side" "$M" block "$D"
dpr "$HI" "$F" b-gh "$(deep $HD approve $OTHER claude-opus-5-5 content)"; sprobe "the other side's content review is not the deep read" "$M" block "$D"
KEY2="$(node -e 'console.log(require(process.argv[1]).keyFor("mac2"))' "$(native "$ROOT/helpers/instance-key-gate.cjs")")"
dpr "$HI" '["docs/a.md"]'; node -e 'const fs=require("fs"),f=process.argv[1],j=JSON.parse(fs.readFileSync(f,"utf8"));j.files[0].changeType="RENAMED";fs.writeFileSync(f,JSON.stringify(j))' "$(native "$T/pr.json")"
sprobe "a file renamed to .md is no text" "$M" block "$D" win32 "deep read"
# the builder's form in the body names one system; the prose around it is no OK of the other one
obody() { node -e 'process.stdout.write(JSON.stringify({headRefOid: process.argv[1], baseRefName: "main", headRefName: "feat/x", author: {login: "a-gh"}, files: [{path: "src/a.ts", changeType: "MODIFIED"}], changedFiles: 1, comments: [], body: process.argv[2] + "\n<!-- instance-key: " + process.argv[3] + " -->"}))' "$HD" "$1" "$KEY" > "$T/pr.json"; }
FORM="**macOS OK at head \`abc1234\`** (the building side): npm test 12 of 12
<!-- os-review: os=macOS verdict=ok head=$HD -->"
FIND="Finding of the Windows instance in the review: a crop that lies only partly on the window passes."
obody "$HI
$FORM
$FIND
- Not run on Windows."; sprobe "the form in the body, a sentence with 'Windows ... passes' beside it" "$M" block "$D" win32 "on: Windows"
sprobe "  ... names the open deep read in the same round" "$M" block "$D" win32 "ask for both in one round"
obody "Risk: low - a table row
$FORM
<!-- os-review: os=Windows verdict=ok head=$HD -->"; sprobe "a form for each system in the body (control)" "$M" allow "$D"
dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY2)"; sprobe "the deep read from the builder's second device" "$M" allow "$D"
dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY)" b-gh "$(deep $HD approve $OTHER claude-opus-5-5 content)"; sprobe "a deep read before the other side's review" "$M" block "$D" win32 "before the other side"
dpr "$HI" "$F" b-gh "$(deep $HD approve $OTHER claude-opus-5-5 content)" a-gh "$(deep $HD approve $KEY)"; sprobe "the deep read after the other side's review" "$M" allow "$D"
NOKEY=1 dpr "$HI" "$F" b-gh "$(deep $HD approve $OTHER)"; sprobe "a PR without a key: the other side's deep read is not the builder's" "$M" block "$D"
NOKEY=1 dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY)"; sprobe "a PR without a key: the deep read under the PR's login" "$M" allow "$D"
dpr "$HI" "$F" a-gh "$(deep $OLD approve $KEY)"; sprobe "the deep read of an older head" "$M" block "$D" win32 "not at this head"
dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY claude-haiku-4-5)"; sprobe "a deep read on a small model" "$M" block "$D" win32 "below what high risk"
dpr "$HI" "$F" a-gh "$(deep $HD approve $KEY)" a-gh "$(deep $HD changes-requested $KEY)"; sprobe "the newest deep read decides: changes" "$M" block "$D" win32 "asks for changes"
dpr "$HI" "$F" a-gh "$(deep $HD changes-requested $KEY)" a-gh "$(deep $HD approve $KEY)"; sprobe "the newest deep read decides: approve" "$M" allow "$D"
BASE=train/next dpr "$HI" "$F"; sprobe "a member of the core train is asked at the train, not here" "$M" allow "$D"
HEADREF=train/next dpr "$HI" "$F"; sprobe "the train itself is not asked here" "$M" allow "$D"

echo
[ "$fail" -eq 0 ] && echo "test-merge-request-gate: all checks passed" || echo "test-merge-request-gate: FAILURES"
exit "$fail"
