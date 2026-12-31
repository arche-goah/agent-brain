#!/usr/bin/env bash
# covers: junk-cleaner notify statusline memory-sync
#
# Effect proof for the helpers that are not gates. They fail differently and worse: a
# gate that stops firing lets something through and eventually someone notices; a
# helper that stops working produces NOTHING, and nothing looks exactly like "there was
# nothing to do".
#
# Usage: bash scripts/test-session-helpers.sh   (exit 0 = all fixtures pass)
set -u
# The mode is set by its words here (the latch before the mode-confirm answer); the confirmation: test-mode-confirm.sh.
export MODE_READING=words
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
. "$ROOT/scripts/fixture-lib.sh"   # ok/bad, need_subject, assert_block/allow, RESULT line (fixture-lib.sh)

# Two layouts, one fixture: inside a brain the helpers live under core/helpers, inside
# the core repo itself under helpers. A fixture that only knows one of them silently
# tests nothing in the other — so resolution is explicit, and a missing subject is
# SKIPPED loudly rather than passing quietly.
resolve() {
  for cand in "core/$1" "$1"; do
    [ -f "$cand" ] && { printf '%s' "$cand"; return 0; }
  done
  return 1
}
skip() { echo "  --  $1 (not in this layout)"; }


echo "session helpers:"

# --- junk-cleaner: removes what nobody wants, keeps what was written ---------
# The dangerous direction is the second one: a cleaner that deletes real work is worse
# than junk lying around, so both cases are asserted.
mkdir -p "$T/w"
touch "$T/w/.DS_Store" "$T/w/real.py"
printf '{"tool_name":"Write","tool_input":{"file_path":"%s/w/real.py"},"cwd":"%s"}' "$T" "$ROOT" \
  | CLAUDE_PROJECT_DIR="$T" node "$(resolve helpers/junk-cleaner.cjs)" >/dev/null 2>&1; jrc1=$?
[ -f "$T/w/real.py" ] && ok "junk-cleaner keeps real files" || bad "junk-cleaner deleted real work"
# The contract this PR establishes: BOTH junk classes are removed from the project
# root — code-fragment filenames (size-capped) and OS/toolchain debris by exact name,
# including directories. Every other dotfile stays untouched; .env is the case that
# must never be collateral.
touch "$T/flex" "$T/.DS_Store" "$T/.env"
mkdir -p "$T/__pycache__" && touch "$T/__pycache__/x.pyc"
printf '{"tool_name":"Write","tool_input":{"file_path":"%s/w/real.py"},"cwd":"%s"}' "$T" "$T" \
  | CLAUDE_PROJECT_DIR="$T" node "$(resolve helpers/junk-cleaner.cjs)" >/dev/null 2>&1; jrc2=$?
# a hook that cleans up never fails the tool call (mutation probe 2026-12-01: with the exit inverted the suite
# stayed green - it read the files and never what the hook returned)
[ "$jrc1:$jrc2" = "0:0" ] && ok "junk-cleaner exits 0 on both runs" || bad "junk-cleaner exited $jrc1 / $jrc2"
[ -f "$T/flex" ] && bad "junk-cleaner left a code-fragment file" \
  || ok "junk-cleaner removes code-fragment names"
[ -f "$T/.DS_Store" ] && bad "junk-cleaner left .DS_Store — the rule promises otherwise" \
  || ok "junk-cleaner removes .DS_Store"
[ -d "$T/__pycache__" ] && bad "junk-cleaner left __pycache__ — directories need their own path" \
  || ok "junk-cleaner removes __pycache__"
[ -f "$T/.env" ] && ok "junk-cleaner leaves other dotfiles alone" \
  || bad "junk-cleaner deleted .env — collateral damage"
# The project's other working folders (additionalDirectories, 2026-12-06): debris at their root goes, a short odd
# name there stays (class 1 is the project root's only), and a folder not listed is never touched.
X="$T/xdir"; N="$T/notlisted"; mkdir -p "$X" "$N" "$T/.claude"
touch "$X/.DS_Store" "$X/flex" "$N/.DS_Store"
# A real Windows settings file holds a native path; an MSYS /tmp path resolves on another drive in node (CI 2026-12-06).
XN="$X"; command -v cygpath >/dev/null 2>&1 && XN="$(cygpath -m "$X")"
printf '{"permissions":{"additionalDirectories":["%s"]}}' "$XN" > "$T/.claude/settings.json"
printf '{"tool_name":"Bash","tool_input":{"command":"x"},"cwd":"%s"}' "$T" \
  | CLAUDE_PROJECT_DIR="$T" node "$(resolve helpers/junk-cleaner.cjs)" >/dev/null 2>&1
[ -f "$X/.DS_Store" ] && bad "junk-cleaner left .DS_Store in an additional working folder" \
  || ok "junk-cleaner removes .DS_Store in an additional working folder"
[ -f "$X/flex" ] && ok "junk-cleaner leaves a short odd name in an additional folder (control)" \
  || bad "junk-cleaner deleted a possible real file in the operator's folder"
[ -f "$N/.DS_Store" ] && ok "junk-cleaner never touches a folder that is not listed (control)" \
  || bad "junk-cleaner cleaned a folder outside the project's list"
rm -f "$T/.claude/settings.json"

# --- notify: must not crash on a payload, and must stay silent on stdout -----
# It talks to the OS notifier; the contract that matters for a hook is that it never
# writes to stdout (a hook's stdout is protocol) and never fails the turn.
out=$(printf '{"hook_event_name":"Notification","message":"fixture","cwd":"%s"}' "$ROOT" \
      | CLAUDE_PROJECT_DIR="$ROOT" node "$(resolve helpers/notify.cjs)" 2>/dev/null)
rc=$?
[ "$rc" -eq 0 ] && ok "notify exits clean" || bad "notify exited $rc"
[ -z "$out" ] && ok "notify keeps stdout free" || bad "notify wrote to stdout: $out"
# ... and it does something: an empty stub is also clean and silent (mutation probe 2026-11-29, the declared
# survivor). NOTIFY_WIN_CMD is the helper's fixture seam - a command run in place of the sound.
printf '{"hook_event_name":"Notification","message":"fixture","cwd":"%s"}' "$ROOT" \
  | NOTIFY_PROOF="$T/notify.proof" NOTIFY_WIN_CMD="require('fs').writeFileSync(process.env.NOTIFY_PROOF, 'ran')" \
    CLAUDE_PROJECT_DIR="$ROOT" node "$(resolve helpers/notify.cjs)" >/dev/null 2>&1
[ "$(cat "$T/notify.proof" 2>/dev/null)" = "ran" ] && ok "notify runs its notifier to the end" || bad "notify ran nothing"

# --- statusline: prints one line, and it is not empty ------------------------
out=$(printf '{"session_id":"fix","cwd":"%s","model":{"display_name":"test"}}' "$ROOT" \
      | HOME="$XN/nohome" USERPROFILE="$XN/nohome" CLAUDE_PROJECT_DIR="$ROOT" node "$(resolve helpers/statusline.cjs)" 2>/dev/null)
[ -n "$out" ] && ok "statusline produces output" || bad "statusline produced nothing"
[ "$(printf '%s' "$out" | wc -l | tr -d ' ')" -le 1 ] \
  && ok "statusline stays one line" || bad "statusline printed multiple lines"
# the window the percentage counts against stands beside it; no fixed warning (operator 2026-12-18)
ctxline() { local x=''; [ -n "${2:-}" ] && x=",\"context_window_size\":$2"
  printf '{"model":{"display_name":"test"},"context_window":{"used_percentage":%s%s}}' "$1" "$x" \
  | HOME="$XN/nohome" USERPROFILE="$XN/nohome" CLAUDE_PROJECT_DIR="$ROOT" node "$(resolve helpers/statusline.cjs)" 2>/dev/null; }
case "$(ctxline 62 533000)" in *"Ctx 62% of 533k"*) ok "statusline names the window beside Ctx";; *) bad "no window beside Ctx: $(ctxline 62 533000)";; esac
case "$(ctxline 30 1000000)" in *"Ctx 30% of 1M"*) ok "statusline writes a million as 1M";; *) bad "1M not written: $(ctxline 30 1000000)";; esac
# HOME is empty here: the line reads the user settings of the machine too, and a plain window there answered for the fixture
# measured 2026-12-18: an autoCompactWindow makes the percentage count against it while context_window_size stays the model's
CW="$X/cw"; mkdir -p "$CW/.claude"; printf '%s\n' '{"modelSettings":{"m-1":{"autoCompactWindow":533000}}}' > "$CW/.claude/settings.json"
cwline="$(printf '{"model":{"id":"m-1"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":77,"context_window_size":1000000}}' "$XN/cw" | HOME="$XN/nohome" USERPROFILE="$XN/nohome" node "$(resolve helpers/statusline.cjs)" 2>/dev/null)"
case "$cwline" in *"Ctx 77% of 533k (model 1M)"*) ok "statusline names the compact window and the model's beside it";; *) bad "compact window not named: $cwline";; esac
# measured 2026-12-21: with no compact window set for the model, used_percentage counted against an unnamed default (100 at 427k of 1M)
usage() { printf '{"model":{"id":"%s"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":100,"context_window_size":1000000,"current_usage":{"input_tokens":2,"cache_creation_input_tokens":1000,"cache_read_input_tokens":426330}}}' "$1" "$XN/cw" | HOME="$XN/nohome" USERPROFILE="$XN/nohome" node "$(resolve helpers/statusline.cjs)" 2>/dev/null; }
case "$(usage m-2)" in *"Ctx 42% of 1M"*) ok "statusline computes the percentage against the model's window it names";; *) bad "percentage not of the named window: $(usage m-2)";; esac
case "$(usage m-1)" in *"Ctx 80% of 533k (model 1M)"*) ok "statusline computes the percentage against the compact window it names";; *) bad "percentage not of the compact window: $(usage m-1)";; esac
# review of #1192: the template sets the plain key, the line read only the model's own entry (57% of 1M where the compaction comes)
printf '%s\n' '{"autoCompactWindow":600000,"modelSettings":{"m-1":{"autoCompactWindow":533000}}}' > "$CW/.claude/settings.json"
case "$(usage m-2)" in *" of 600k (model 1M)"*) ok "statusline reads the plain autoCompactWindow";; *) bad "plain window not named: $(usage m-2)";; esac
case "$(usage m-1)" in *" of 533k (model 1M)"*) ok "statusline takes the model's own window before the plain one";; *) bad "model window lost: $(usage m-1)";; esac
# deep read of #1192: the template's 600k on a 200k model read "90% of 600k (model 200k)" - the text names the window counted against
small="$(printf '{"model":{"id":"m-3"},"workspace":{"project_dir":"%s"},"context_window":{"used_percentage":90,"context_window_size":200000,"current_usage":{"input_tokens":180000}}}' "$XN/cw" | HOME="$XN/nohome" USERPROFILE="$XN/nohome" node "$(resolve helpers/statusline.cjs)" 2>/dev/null)"
case "$small" in *"(model"*|*600k*) bad "window above the model's own named: $small";; *"Ctx 90% of 200k"*) ok "statusline names the model's window when the compact window lies above it";; *) bad "model window not named: $small";; esac
printf '%s\n' '{"autoCompactWindow":"auto"}' > "$CW/.claude/settings.json"
case "$(usage m-2)" in *"Ctx 42% of 1M"*) ok "statusline: \"auto\" names no window";; *) bad "auto read as a window: $(usage m-2)";; esac
rm -rf "$CW"
# the mode tile reads what was appended, not the transcript again (2026-12-23), and shows a change in the next line
MB="$X/modebrain"; mkdir -p "$MB/helpers" "$MB/tmp"; cp "$ROOT"/helpers/*.cjs "$MB/helpers/"
TRM="$MB/6d6f6465-0000.jsonl"
modeline() { printf '{"model":{"display_name":"test"},"workspace":{"project_dir":"%s"},"transcript_path":"%s"}' "$XN/modebrain" "$XN/modebrain/6d6f6465-0000.jsonl" \
  | HOME="$XN/nohome" USERPROFILE="$XN/nohome" TMPDIR="$XN/modebrain/tmp" TEMP="$XN/modebrain/tmp" TMP="$XN/modebrain/tmp" node "$(resolve helpers/statusline.cjs)" 2>/dev/null; }
says() { printf '{"type":"user","timestamp":"2026-12-23T10:0%s:00.000Z","message":{"role":"user","content":"%s"},"origin":{"kind":"human"}}\n' "$1" "$2" >> "$TRM"; }
shows() { case "$(modeline)" in *"[1;38;2;$1m$2"*) ok "$3";; *) bad "$3 - shown: $(modeline | tr -d '\033')";; esac; }
says 1 "please fix the parser"
shows '150;255;190' INTERACTIVE "mode tile: interactive without a mode word"
says 2 "work the list on your own, autonomously"
shows '199;125;255' AUTONOMOUS "mode tile: the appended order shows in the next line"
printf '{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"UNREAD-OUTPUT ask mode"}]}}\n' >> "$TRM"
shows '199;125;255' AUTONOMOUS "mode tile: tool output switches nothing"
COPY="$(find "$MB/tmp" -name '6d6f6465-0000.jsonl')"
{ [ -n "$COPY" ] && ! grep -q UNREAD-OUTPUT "$COPY" && grep -q autonomously "$COPY"; } && ok "mode tile: the short copy leaves tool output out" || bad "no short copy, or tool output in it: '$COPY'"
# proof that the old part is not read again: it is overwritten in place, same length, and the mode stays
node -e 'const fs=require("fs"),p=process.argv[1]; fs.writeFileSync(p, fs.readFileSync(p,"utf8").replace("autonomously","xxxxxxxxxxxx").replace("on your own","xxxxxxxxxxx"))' "$XN/modebrain/6d6f6465-0000.jsonl"
shows '199;125;255' AUTONOMOUS "mode tile: only the appended part is read"
says 3 "ask mode"
shows '150;255;190' INTERACTIVE "mode tile: the off-word shows in the next line"
: > "$TRM"; says 4 "please fix the parser"
shows '150;255;190' INTERACTIVE "mode tile: a shorter transcript is read from the start"
# a copy nobody drew for a week goes with the next session's first line, a younger one stays
SM="$MB/tmp/statusline-mode"; AGED="$SM/00000000000000aa"; YOUNG="$SM/00000000000000bb"; mkdir -p "$AGED" "$YOUNG" "$SM/not-ours"; echo x > "$AGED/a.jsonl"; echo x > "$YOUNG/b.jsonl"; echo x > "$SM/not-ours/c"
days() { node -e 'const fs=require("fs"),[n,...p]=process.argv.slice(1),d=Date.now()/1000-n*86400; for (const f of p) fs.utimesSync(f,d,d)' "$@"; }
SN="$XN/modebrain/tmp/statusline-mode"; days 8 "$SN/00000000000000aa" "$SN/not-ours"; days 6 "$SN/00000000000000bb"
modeline >/dev/null; [ -e "$AGED" ] && ok "mode tile: a session that has its copy sweeps nothing" || bad "swept on every line"
rm -rf "$(dirname "$COPY")"; modeline >/dev/null
{ [ ! -e "$AGED" ] && [ -e "$YOUNG" ]; } && ok "mode tile: a copy older than a week is removed, a younger one stays" || bad "sweep of old copies: $(ls "$SM")"
[ -e "$SM/not-ours/c" ] && ok "mode tile: a name the line does not write is not swept" || bad "a foreign folder was swept"
# the folder is a link to someone's own files: nothing behind it goes (second read of #1274)
rm -rf "$SM"; mkdir -p "$MB/own/00000000000000cc"; echo x > "$MB/own/00000000000000cc/keep"; days 40 "$XN/modebrain/own/00000000000000cc"
node -e 'require("fs").symlinkSync(process.argv[1], process.argv[2], "junction")' "$XN/modebrain/own" "$SN"
modeline >/dev/null; [ -e "$MB/own/00000000000000cc/keep" ] && ok "mode tile: nothing behind a linked folder is swept" || bad "swept behind a link"
node -e 'require("fs").unlinkSync(process.argv[1])' "$SN"
# a rename that fails leaves no file behind, and the tile is right all the same
says 5 "work the list on your own, autonomously"
printf 'const fs=require("fs"); fs.renameSync=()=>{ throw new Error("EPERM"); };\n' > "$MB/norename.cjs"
NODE_OPTIONS="${NODE_OPTIONS:+$NODE_OPTIONS }--require=$XN/modebrain/norename.cjs" shows '199;125;255' AUTONOMOUS "mode tile: a failed rename reads the whole transcript"
[ -z "$(find "$MB/tmp" -name '*.jsonl.[0-9]*')" ] && ok "mode tile: a failed rename leaves no file" || bad "left behind: $(find "$MB/tmp" -name '*.jsonl.[0-9]*')"
rm -rf "$MB"
case "$(ctxline 63)" in *"context high"*|*" of "*) bad "warning or window without a size: $(ctxline 63)";; *"Ctx 63%"*) ok "statusline without a window size shows the percentage alone, no warning";; *) bad "no Ctx at 63 %";; esac

# --- statusline run mode (2026-10-29): the latch of autonomous-mode.cjs at the right end ---------
SL="$(resolve helpers/statusline.cjs)"
nat() { if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf %s "$1"; fi; }
printf '%s\n' '{"type":"user","message":{"role":"user","content":"work through the open points autonomously"}}' > "$T/auto.jsonl"
printf '%s\n' '{"type":"user","message":{"role":"user","content":"status?"}}' > "$T/inter.jsonl"
sl() { printf '{"cwd":"%s","workspace":{"project_dir":"%s"},"transcript_path":"%s","model":{"display_name":"test"}}' \
         "$(nat "$2")" "$(nat "$2")" "$(nat "$1")" | node "$SL" 2>/dev/null; }
# both words are shown; the ACTIVE one is bold in its signal colour (AON / ION), the other dim
AON='[1;38;2;199;125;255mAUTONOMOUS'; ION='[1;38;2;150;255;190mINTERACTIVE'
o1=$(sl "$T/auto.jsonl" "$ROOT"); o2=$(sl "$T/inter.jsonl" "$ROOT")
case "$o1" in *INTERACTIVE*"$AON"*) ok "statusline marks AUTONOMOUS active after an on word, both shown, interactive first";; *) bad "AUTONOMOUS not active after an on word: $(printf %s "$o1" | od -c | head -3 | tr -s ' ' | tr '\n' ' ')";; esac
case "$o2" in *"$ION"*AUTONOMOUS*) ok "statusline marks INTERACTIVE active without one, interactive first";; *) bad "INTERACTIVE not active without an on word: $(printf %s "$o2" | od -c | head -3 | tr -s ' ' | tr '\n' ' ')";; esac
printf %s "$o2" | grep -aqF '│' && ok "a divider stands between the two modes" || bad "no divider between the modes"
case "$(sl "$T/inter.jsonl" "$ROOT")" in *'[48;2;'*INTERACTIVE*AUTONOMOUS*) ok "the mode pair sits on a tile of its own (background)";; *) bad "no tile around the mode pair";; esac
case "$(sl "$T/inter.jsonl" "$ROOT")" in *'|'*'[48;2;'*) bad "the field separator stands before the mode tile";; *) ok "no field separator before the mode tile";; esac
case "$(sl "$T/inter.jsonl" "$ROOT")" in *"$AON"*) bad "an interactive session marks AUTONOMOUS active";; *) ok "an interactive session does not mark AUTONOMOUS active";; esac
case "$(sl "$T/not-yet-written.jsonl" "$ROOT")" in *"$ION"*) ok "a fresh session without a transcript file is INTERACTIVE";; *) bad "a fresh session shows no mode";; esac
# two sessions side by side keep their own mode (the cache is keyed per transcript)
a=$(sl "$T/auto.jsonl" "$ROOT"); b=$(sl "$T/inter.jsonl" "$ROOT"); a2=$(sl "$T/auto.jsonl" "$ROOT")
case "$a|$b|$a2" in *"$AON"*"|"*"$ION"*"|"*"$AON"*) ok "parallel sessions show their own modes";; *) bad "sessions share a mode: $a | $b | $a2";; esac
mkdir -p "$T/nocore"
case "$(sl "$T/auto.jsonl" "$T/nocore")" in *AUTONOMOUS*|*INTERACTIVE*) bad "a project without the mode reader shows a mode";; *) ok "a project without the mode reader shows none";; esac
mkdir -p "$T/lab/.claude/rules" "$T/lab/core"
ln -s "$ROOT/$(dirname "$(resolve helpers/autonomous-mode.cjs)")" "$T/lab/core/helpers" 2>/dev/null || cp -R "$ROOT/$(dirname "$(resolve helpers/autonomous-mode.cjs)")" "$T/lab/core/helpers"
printf '%s\n' '{"statusline_labels":{"autonomous":"AUTONOM","interactive":"INTERAKTIV"}}' > "$T/lab/.claude/rules/autonomous-patterns.json"
case "$(sl "$T/auto.jsonl" "$T/lab")" in *AUTONOM*) ok "statusline labels come from instance data";; *) bad "instance labels not used";; esac
case "$(sl "$T/auto.jsonl" "$T/lab")" in *']8;;'*) bad "a link without a help page";; *) ok "no help page, no link";; esac
printf '%s\n' '{"statusline_labels":{"autonomous":"AUTONOM","interactive":"INTERAKTIV","help":"docs/modes.md"}}' > "$T/lab/.claude/rules/autonomous-patterns.json"
case "$(sl "$T/auto.jsonl" "$T/lab")" in *INTERAKTIV*AUTONOM*']8;;file://'*'docs/modes.md'*'ⓘ'*']8;;'*) ok "an ⓘ next to the pair links to the instance's help page (OSC 8)";; *) bad "help link missing";; esac

# --- statusline: the session's kind and topic (2026-12-29), read by session-kind.cjs -----------------
unset CLAUDE_SESSION_KIND CLAUDE_SESSION_TOPIC
KD="$T/lab/.claude/rules/session-kinds.json"; REC="$T/lab/.claude-state/session-kind"; mkdir -p "$REC" "$T/lab/core/templates/rules-instance"
cp "$ROOT/$(resolve templates/rules-instance/session-kinds.json)" "$T/lab/core/templates/rules-instance/"
kindline() { sl "$T/$1.jsonl" "$T/lab"; }
printf '%s\n' '{"launched":"2026-12-29T10:00:00Z","kind":"technical","topic":"website","label":"Website"}' > "$REC/auto.json"
case "$(kindline auto)" in *Technical*) bad "kind shown without the brain's session-kinds.json";; *AUTONOM*) ok "statusline: no session-kinds.json, no kind";; *) bad "no line: $(kindline auto)";; esac
printf '{"ask": false}\n' > "$KD"
case "$(kindline auto)" in *AUTONOM*'[1;38;2;255;150;50mTechnical: Website'*) ok "statusline: kind and project of a launched session, behind the mode, in the kind's colour";; *) bad "launched kind not shown: $(kindline auto | tr -d '\033')";; esac
printf '%s\n' '{"launched":"2026-12-29T10:00:00Z","kind":"technical","topic":"website","label":"Web\u202esite","helps":"x"}' > "$REC/auto.json"
case "$(kindline auto)" in *'Technical: Website (helper)'*) ok "statusline: a helper says so, no change of writing direction from the topic";; *) bad "helper not shown: $(kindline auto | od -c | tail -8)";; esac
printf '%s\n' '{"launched":"2026-12-29T10:00:00Z","kind":"technical","topic":"website","label":"Website"}' > "$REC/auto.json"
case "$(kindline auto)" in *helper*) bad "a main session reads as a helper";; *) ok "statusline: a main session does not say helper";; esac
printf '{"ask": false, "kinds": {"technical": {"color": "999;0;0"}}}\n' > "$KD"
case "$(kindline auto)" in *'999;0;0'*) bad "a colour above 255 reaches the terminal";; *'Technical: Website'*) ok "statusline: a colour above 255 is left out";; *) bad "no kind: $(kindline auto | tr -d '\033')";; esac
printf '{"ask": false}\n' > "$KD"
case "$(kindline inter)" in *Technical*|*Creative*) bad "a session without a kind shows one";; *INTERAKTIV*) ok "statusline: a session whose kind is not set shows none";; *) bad "no line: $(kindline inter)";; esac
# a session asked in the chat: the answers stand in its transcript, and a second answer changes nothing
node -e 'const q=(id,h,a)=>[{type:"assistant",message:{role:"assistant",content:[{type:"tool_use",id,name:"AskUserQuestion",input:{questions:[{header:h,question:h+"?"}]}}]}},
  {type:"user",message:{role:"user",content:[{type:"tool_result",tool_use_id:id,content:"x"}]},toolUseResult:{questions:[{header:h,question:h+"?"}],answers:{[h+"?"]:a}}}];
  process.stdout.write([...q("a","Session kind","Creative"),...q("b","Topic","river\u001b[31m light"),...q("c","Session kind","Technical")].map((r)=>JSON.stringify(r)+"\n").join(""))' > "$T/asked.jsonl"
case "$(kindline asked)" in *'[1;38;2;0;255;225mCreative: river[31m light'*) ok "statusline: kind and topic answered in the chat, the first answer stays, no control character of the topic";; *) bad "asked kind not shown: $(kindline asked | od -c | tail -8)";; esac
printf '{"ask": false, "kinds": {"technical": {"label": "technisch", "color": "red"}}}\n' > "$KD"
case "$(kindline auto)" in *'38;2;red'*) bad "a colour that is none reaches the terminal";; *'technisch: Website'*) ok "statusline: the brain's own label; a colour that is none is left out";; *) bad "own label not shown: $(kindline auto | tr -d '\033')";; esac
printf '{"ask": false, "statusline": false}\n' > "$KD"
case "$(kindline auto)" in *Technical*) bad "statusline: false still shows the kind";; *AUTONOM*) ok "statusline: false shows no kind";; *) bad "no line: $(kindline auto)";; esac
printf '{broken' > "$KD"
case "$(kindline auto)" in *Technical*) bad "a broken kinds file shows a kind";; *AUTONOM*) ok "statusline: a broken kinds file leaves the rest of the line";; *) bad "no line: $(kindline auto)";; esac

# --- memory-sync: import/export round-trip without touching the real memory --
# Run against a throwaway root so the fixture can never damage actual memory.
mkdir -p "$T/m/docs/memory-snapshot"
printf '# Memory Index\n' > "$T/m/docs/memory-snapshot/MEMORY.md"
out=$(cd "$T/m" && CLAUDE_PROJECT_DIR="$T/m" node "$ROOT/$(cd "$ROOT" && resolve helpers/memory-sync.cjs)" export 2>&1)
rc=$?
[ "$rc" -eq 0 ] && ok "memory-sync export runs on a fresh root" \
  || bad "memory-sync export failed: ${out:0:100}"

# The manifest is tracked and the export runs as a Stop/SessionEnd hook: an export that
# changed nothing must not rewrite it (measured 2026-09-13: `lastSync` alone made the
# tree dirty after every close commit). Both directions — unchanged memory leaves the
# manifest byte-identical, a changed file changes it.
MS="$ROOT/$(cd "$ROOT" && resolve helpers/memory-sync.cjs)"
mkdir -p "$T/live"; printf 'one\n' > "$T/live/note.md"
manifest="$T/m/docs/memory-snapshot/.sync-manifest.json"
(cd "$T/m" && CLAUDE_PROJECT_DIR="$T/m" CLAUDE_MEMORY_DIR="$T/live" node "$MS" export >/dev/null 2>&1)
[ -f "$manifest" ] && ok "memory-sync export writes the manifest on first export" \
  || bad "memory-sync export wrote no manifest"
before=$(cat "$manifest" 2>/dev/null)
sleep 1   # lastSync is an ISO timestamp; an unchanged export must not depend on the second
(cd "$T/m" && CLAUDE_PROJECT_DIR="$T/m" CLAUDE_MEMORY_DIR="$T/live" node "$MS" export >/dev/null 2>&1)
[ "$(cat "$manifest")" = "$before" ] && ok "memory-sync export leaves the manifest untouched without a memory change" \
  || bad "memory-sync export rewrote the manifest although nothing changed"
printf 'two\n' > "$T/live/note.md"
(cd "$T/m" && CLAUDE_PROJECT_DIR="$T/m" CLAUDE_MEMORY_DIR="$T/live" node "$MS" export >/dev/null 2>&1)
[ "$(cat "$manifest")" != "$before" ] && ok "memory-sync export updates the manifest on a memory change" \
  || bad "memory-sync export missed a changed memory file"

# prune heals a manifest ghost: an entry whose file is gone from BOTH sides (memory
# deleted, snapshot copy removed by hand or by git) was never touched by prune, which
# only walked the snapshot files — memory-lint names it, so its fix must exist. The
# live entry beside it must survive (prune never drops a manifest line that still has
# a file).
node -e 'const f=process.argv[1],m=JSON.parse(require("fs").readFileSync(f,"utf8"));m.files["ghost.md"]={hash:"x",updated:"t"};require("fs").writeFileSync(f,JSON.stringify(m))' "$manifest"
(cd "$T/m" && CLAUDE_PROJECT_DIR="$T/m" CLAUDE_MEMORY_DIR="$T/live" node "$MS" prune >/dev/null 2>&1)
grep -q '"ghost.md"' "$manifest" && bad "memory-sync prune left a manifest entry without any file" \
  || ok "memory-sync prune drops a manifest entry without any file"
grep -q '"note.md"' "$manifest" && ok "memory-sync prune keeps a manifest entry that has its file" \
  || bad "memory-sync prune dropped a live entry"

# --- memory-sync: the base is per machine; a pulled snapshot is never overwritten -----
# Measured 2026-10-10: a machine whose memory had not synced for weeks pulled the other
# machine's snapshot mid-session; the Stop-hook export then read the TRACKED manifest (the
# other machine's view) as its base, saw every live file as "changed" and wrote the stale
# memory over the fresh snapshot. The base now lives in <live>/.sync-base.json. Three cases:
# no base yet (upgrade path), snapshot moved under an unchanged live, both sides moved.
ms_run() { (cd "$T/p" && CLAUDE_PROJECT_DIR="$T/p" CLAUDE_MEMORY_DIR="$T/plive" node "$MS" "$1" >/dev/null 2>&1); }
set_manifest_hash() { # as the other machine's export would have committed it
  node -e 'const fs=require("fs"),c=require("crypto");const [f,n,p]=process.argv.slice(1);
    let m={files:{}};try{m=JSON.parse(fs.readFileSync(f,"utf8"))}catch(e){}
    m.files[n]={hash:c.createHash("sha256").update(fs.readFileSync(p,"utf8")).digest("hex"),updated:"t"};
    fs.writeFileSync(f,JSON.stringify(m))' "$1" "$2" "$3"
}
mkdir -p "$T/p/docs/memory-snapshot" "$T/plive"
pman="$T/p/docs/memory-snapshot/.sync-manifest.json"
printf 'theirs\n' > "$T/p/docs/memory-snapshot/note.md"; set_manifest_hash "$pman" note.md "$T/p/docs/memory-snapshot/note.md"
printf 'mine, stale\n' > "$T/plive/note.md"
ms_run export
[ "$(cat "$T/p/docs/memory-snapshot/note.md")" = "theirs" ] && ok "memory-sync export without a base leaves a differing snapshot alone" \
  || bad "memory-sync export without a base overwrote the snapshot (the 2026-10-10 loss)"
ms_run import
[ -f "$T/plive/note.incoming.md" ] && ok "memory-sync import without a base keeps both sides (.incoming.md)" \
  || bad "memory-sync import without a base dropped one side"
rm -f "$T/plive/note.incoming.md"
# converge, so a base exists: both sides agree
printf 'theirs\n' > "$T/plive/note.md"; ms_run export
[ -f "$T/plive/.sync-base.json" ] && ok "memory-sync writes the per-machine base next to the live memory" \
  || bad "memory-sync wrote no .sync-base.json"
# the other machine moves the snapshot (a pull), live untouched
printf 'theirs v2\n' > "$T/p/docs/memory-snapshot/note.md"; set_manifest_hash "$pman" note.md "$T/p/docs/memory-snapshot/note.md"
ms_run export
[ "$(cat "$T/p/docs/memory-snapshot/note.md")" = "theirs v2" ] && ok "memory-sync export keeps a snapshot that moved under an unchanged live" \
  || bad "memory-sync export undid a pull"
ms_run import
[ "$(cat "$T/plive/note.md")" = "theirs v2" ] && [ ! -f "$T/plive/note.incoming.md" ] \
  && ok "memory-sync import takes the pulled snapshot into an unchanged live" \
  || bad "memory-sync import did not bring the pulled snapshot in cleanly"
# deleted HERE (2026-11-02): base and snapshot agree, the live copy was deleted on this machine
printf 'gone soon\n' > "$T/plive/old.md"; ms_run export
rm -f "$T/plive/old.md"
cp "$T/plive/.sync-base.json" "$T/base.keep"
ms_run import
[ ! -f "$T/plive/old.md" ] && ok "memory-sync import does not bring back a memory deleted here" \
  || bad "memory-sync import restored a memory this machine deleted (the 2026-11-02 return)"
# control: the other machine changed it after this machine synced it - it comes in
printf 'gone soon, then edited elsewhere\n' > "$T/p/docs/memory-snapshot/old.md"
ms_run import
[ -f "$T/plive/old.md" ] && ok "memory-sync import brings in a snapshot that moved since this machine synced it (control)" \
  || bad "memory-sync import dropped a file another machine changed"
rm -f "$T/plive/old.md" "$T/p/docs/memory-snapshot/old.md"
# deleted ELSEWHERE (2026-11-02): synced here, unchanged here, gone from the snapshot after a pull
printf 'stale lesson\n' > "$T/plive/lesson.md"; printf 'kept\n' > "$T/plive/keep.md"; ms_run export
rm -f "$T/p/docs/memory-snapshot/lesson.md"
ms_run export
[ ! -f "$T/p/docs/memory-snapshot/lesson.md" ] && ok "memory-sync export does not write back a memory deleted elsewhere" \
  || bad "memory-sync export wrote back a memory another machine deleted (the 2026-10-23 return)"
out=$(cd "$T/p" && CLAUDE_PROJECT_DIR="$T/p" CLAUDE_MEMORY_DIR="$T/plive" node "$MS" import 2>/dev/null)
moved=$(ls "$T"/memory-deleted-elsewhere/*/lesson.md 2>/dev/null | head -1)
[ ! -f "$T/plive/lesson.md" ] && [ -n "$moved" ] && [ "$(cat "$moved")" = "stale lesson" ] \
  && ok "memory-sync import moves a memory deleted elsewhere next to the live memory, not deleted" \
  || bad "memory-sync import left or lost a memory deleted elsewhere"
case "$out" in *"1 memory file(s) deleted on another machine"*) ok "memory-sync import names the move on stdout (start report)" ;;
  *) bad "memory-sync import printed no move line: ${out:0:120}" ;; esac
[ -f "$T/plive/keep.md" ] && ok "memory-sync import keeps a memory the snapshot still has (control)" \
  || bad "memory-sync import moved a memory that is still in the snapshot"
# control: edited here after the sync, deleted elsewhere - the edit goes back
printf 'v1\n' > "$T/plive/edited.md"; ms_run export
rm -f "$T/p/docs/memory-snapshot/edited.md"; printf 'v2 edited here\n' > "$T/plive/edited.md"
ms_run export
[ "$(cat "$T/p/docs/memory-snapshot/edited.md" 2>/dev/null)" = "v2 edited here" ] \
  && ok "memory-sync export writes back a memory edited here although deleted elsewhere (control)" \
  || bad "memory-sync export dropped an edit made here"
# guard: a snapshot that lost more than half of what this machine synced is no list of deletions
mkdir -p "$T/g/docs/memory-snapshot" "$T/glive"
for f in a b c d; do printf '%s\n' "$f" > "$T/glive/$f.md"; done
(cd "$T/g" && CLAUDE_PROJECT_DIR="$T/g" CLAUDE_MEMORY_DIR="$T/glive" node "$MS" export >/dev/null 2>&1)
rm -f "$T/g/docs/memory-snapshot/"[abc].md
(cd "$T/g" && CLAUDE_PROJECT_DIR="$T/g" CLAUDE_MEMORY_DIR="$T/glive" node "$MS" import >/dev/null 2>&1)
[ -f "$T/glive/a.md" ] && [ -f "$T/glive/b.md" ] && [ -f "$T/glive/c.md" ] \
  && ! ls "$T"/memory-deleted-elsewhere/*/a.md >/dev/null 2>&1 \
  && ok "memory-sync import moves nothing when the snapshot lost more than half (guard)" \
  || bad "memory-sync import moved files on an incomplete snapshot"
# both sides move
printf 'mine v3\n' > "$T/plive/note.md"
printf 'theirs v3\n' > "$T/p/docs/memory-snapshot/note.md"; set_manifest_hash "$pman" note.md "$T/p/docs/memory-snapshot/note.md"
ms_run export
[ "$(cat "$T/p/docs/memory-snapshot/note.md")" = "theirs v3" ] && ok "memory-sync export holds a diverged file instead of overwriting" \
  || bad "memory-sync export overwrote a diverged snapshot"
ms_run import
[ "$(cat "$T/plive/note.md")" = "mine v3" ] && [ "$(cat "$T/plive/note.incoming.md" 2>/dev/null)" = "theirs v3" ] \
  && ok "memory-sync import keeps the local edit and parks the remote one as .incoming.md" \
  || bad "memory-sync import lost one side of a diverged file"

# --- memory-sync: no export onto a snapshot base the upstream has moved past ----------
# Coherence finding 2026-11-16: an export onto a checkout behind its upstream on docs/memory-snapshot
# writes over a snapshot the import has not seen; the next pull is refused. Held until pull + import.
# no host git config: a machine's global pre-push guard refuses the push into the temp bare repo (scripts/git-sandbox.sh)
gq() { GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 git -c user.email=t@t -c user.name=t -c init.defaultBranch=main "$@" >/dev/null 2>&1; }
gq init -q --bare "$T/xr.git"; gq clone -q "$T/xr.git" "$T/xa"
mkdir -p "$T/xa/docs/memory-snapshot" "$T/xlive"; printf 'v1\n' > "$T/xa/docs/memory-snapshot/n.md"
gq -C "$T/xa" add -A; gq -C "$T/xa" commit -qm s; gq -C "$T/xa" push -q -u origin HEAD:main
gq clone -q "$T/xr.git" "$T/xb"; printf 'v2 from another machine\n' > "$T/xb/docs/memory-snapshot/n.md"
gq -C "$T/xb" commit -qam other; gq -C "$T/xb" push -q origin HEAD:main
gq -C "$T/xa" fetch -q origin
printf 'local edit\n' > "$T/xlive/fresh.md"
out=$(cd "$T/xa" && CLAUDE_PROJECT_DIR="$T/xa" CLAUDE_MEMORY_DIR="$T/xlive" node "$MS" export 2>&1)
[ ! -f "$T/xa/docs/memory-snapshot/fresh.md" ] && ok "memory-sync export is held while the upstream is ahead on the snapshot" \
  || bad "memory-sync export wrote onto a snapshot base behind its upstream"
case "$out" in *"export held"*) ok "memory-sync export says why it held" ;; *) bad "memory-sync held export without a line: ${out:0:120}" ;; esac
gq -C "$T/xa" merge -q --ff-only '@{u}'
(cd "$T/xa" && CLAUDE_PROJECT_DIR="$T/xa" CLAUDE_MEMORY_DIR="$T/xlive" node "$MS" export >/dev/null 2>&1)
[ -f "$T/xa/docs/memory-snapshot/fresh.md" ] && ok "memory-sync export runs once the checkout is level again (control)" \
  || bad "memory-sync export still held after the pull"

# --- memory-sync: export prunes what was deleted HERE, and holds everything else -------
# Coherence scan 2026-10-15 (P1-2): the SessionEnd/PreCompact export never pruned, so a memory
# deleted in a session that closed without the skill came back at the next import. The guard
# is the per-machine base: only a file this machine synced, unchanged since, was deleted here.
msq() { (cd "$T/q" && CLAUDE_PROJECT_DIR="$T/q" CLAUDE_MEMORY_DIR="$T/qlive" node "$MS" export >/dev/null 2>&1); }
qsnap="$T/q/docs/memory-snapshot"
mkdir -p "$qsnap" "$T/qlive"
printf 'keep\n' > "$T/qlive/keep.md"; printf 'gone\n' > "$T/qlive/gone.md"; printf 'moved\n' > "$T/qlive/moved.md"
msq
rm -f "$T/qlive/gone.md"
msq
[ ! -f "$qsnap/gone.md" ] && ok "export prunes the snapshot copy of a memory deleted here" \
  || bad "export kept the snapshot copy of a memory deleted here (it would come back at the next import)"
grep -q '"gone.md"' "$qsnap/.sync-manifest.json" && bad "export left the manifest entry of the pruned file" \
  || ok "export drops the manifest entry of the pruned file"
[ -f "$qsnap/keep.md" ] && ok "export keeps a memory that still lives" || bad "export pruned a live memory"
printf 'theirs only\n' > "$qsnap/theirs-only.md"
msq
[ -f "$qsnap/theirs-only.md" ] && ok "export holds a snapshot-only file this machine never synced (an import needs it)" \
  || bad "export pruned a file this machine never imported (the other machine's memory)"
printf 'moved elsewhere\n' > "$qsnap/moved.md"; rm -f "$T/qlive/moved.md"
msq
[ "$(cat "$qsnap/moved.md" 2>/dev/null)" = "moved elsewhere" ] && ok "export holds a file deleted here but changed in the snapshot since (import pending)" \
  || bad "export pruned a snapshot that moved since this machine synced it"
mkdir -p "$T/qempty"; mv "$T/qlive/keep.md" "$T/qempty/"
msq
[ -f "$qsnap/keep.md" ] && ok "export prunes nothing from an empty live dir (blind)" \
  || bad "export pruned against an empty live dir"

echo
fixture_end
