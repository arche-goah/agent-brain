#!/usr/bin/env bash
# covers: shell-segments
# Fixture for helpers/shell-segments.cjs - separators split only outside quotes, both directions.
# Usage: bash scripts/test-shell-segments.sh   (exit 0 = pass)
set -u
_D="$(cd "$(dirname "$0")" && pwd)"
S="$_D/../helpers/shell-segments.cjs"
fail=0
ok()  { echo "  OK  $1"; }
bad() { echo "  FAIL $1"; fail=1; }
seg() { node -e 'const {segments}=require(process.argv[1]);process.stdout.write(JSON.stringify(segments(process.argv[2]).map((s)=>s.trim()).filter(Boolean)))' "$S" "$1"; }
eq() { local got; got="$(seg "$2")"; [ "$got" = "$3" ] && ok "$1" || bad "$1: got $got, wanted $3"; }
eq "a ( and ; inside double quotes do not split" 'git commit -m "gate (alpha; yes)" -- a.txt' '["git commit -m \"gate (alpha; yes)\" -- a.txt"]'
eq "a | inside a grep pattern does not split" "grep -E 'a|b' dir" "[\"grep -E 'a|b' dir\"]"
eq "an escaped quote stays inside the string" 'echo "x \" ; y" ; ls' '["echo \"x \\\" ; y\"","ls"]'
eq "real separators split (control)" 'cd x && grep -r foo . ; ls | wc -l' '["cd x","grep -r foo .","ls","wc -l"]'
eq "a subshell splits (control)" 'echo $(git log) (cd x)' '["echo","git log)","cd x)"]'
# writeTargets (2026-12-05): the files a command WRITES, read from its structure - both directions
wt() { node -e 'const {writeTargets}=require(process.argv[1]);process.stdout.write(JSON.stringify(writeTargets(process.argv[2]).sort()))' "$S" "$1"; }
te() { local got; got="$(wt "$2")"; [ "$got" = "$3" ] && ok "$1" || bad "$1: got $got, wanted $3"; }
te "a redirection is a target" 'make > build/out.log 2>&1' '["build/out.log"]'
# deep read of #1143: from the second file on, forEach's index counted as proven and the unresolved word became a target
te "an unresolved word is no target behind another file either" 'mkdir -p out/a "$OUT/b"; rm -f out/c "$TMPDIR/d"; ls | tee out/e "$LOG"' '["out/a","out/c","out/e"]'
te "an append and tee are targets" 'ls >> a.txt; ls | tee -a b/c.txt' '["a.txt","b/c.txt"]'
te "the destination of cp is the target, not the source" 'cp docs/a.md out/b.md' '["out/b.md"]'
te "sed -i edits its files, not its script" "sed -i '' 's/a/b/' f.sh g.sh" '["f.sh","g.sh"]'
te "python -c writing through a variable names its path literals" "python3 -c 'p=\"docs/m/ledger.md\"; s=open(p).read(); open(p,\"w\").write(s)'" '["docs/m/ledger.md"]'
te "python -c writing a literal names only that literal" "python3 -c 's=open(\"in.md\").read(); open(\"out/o.txt\",\"w\").write(s)'" '["out/o.txt"]'
te "a grep pattern that looks like a path is no target" 'grep -n "docs/maintenance/x.md" notes.md' '[]'
te "a > inside quotes is no target" 'echo "a > b.txt"; git commit -m "x > c.md" -- d.md' '[]'
te "python -c that only reads is no target" "python3 -c 'print(open(\"docs/r.md\").read())'" '[]'
te "/dev/null and a closing paren are no target" 'x=$(ls a 2>/dev/null)' '[]'
# 2026-12-15 (audit row AA-18): an interpreter reading its script from a heredoc writes what that script writes
te "an interpreter heredoc that writes names its target" "$(printf "python3 - <<'X'\nopen('out/h.json','w').write('1')\nX")" '["out/h.json"]'
te "an interpreter heredoc that only reads is no target" "$(printf "python3 -I - a.md <<'X'\nprint(open('docs/r.md').read())\nX")" '[]'
# 2026-12-17: a write path put together from constants names its file, and the literals that are only read are no targets
te "python: a path from constants is the one target" "python3 -c \"S='out/'; t=open('in/a.js').read(); open(S+'a.js','w').write(t)\"" '["out/a.js"]'
te "python: a name bound twice keeps every literal" "python3 -c \"p='out/a.js'; p='in/a.js'; open(p,'w')\"" '["in/a.js","out/a.js"]'
te "python: a write the reader does not know keeps every literal" "python3 -c \"import os; p='out/a.js'; q='in/a.js'; open(p,'w'); os.replace(p,q)\"" '["in/a.js","out/a.js"]'
# 2026-12-27: an argument that is written was in no list. The literals stay beside it, a read one too
te "python: a read literal stays beside a written argument" "python3 -c 'import sys; r=open(\"in/a.csv\").read(); open(sys.argv[1]+\"/o.csv\",\"w\").write(r)' out/d" '["/o.csv","in/a.csv","out/d/o.csv"]'
te "python: read with a mode and an encoding, the same" "python3 -c 'import sys; r=open(\"in/a.csv\", \"r\", encoding=\"utf-8\").read(); open(sys.argv[1],\"w\").write(r)' out/o.csv" '["in/a.csv","out/o.csv"]'
te "python: a file read here and written through its name stays a target" "python3 -c 'import sys; f=open(\"in/a.csv\"); open(f.name if sys.argv[1:] else 0,\"w\")'" '["in/a.csv"]'
te "python: a literal that stands in the code twice stays a target" "python3 -c 'import sys; r=open(\"in/a.csv\").read(); p=\"in/a.csv\"; open(p or sys.argv[1],\"w\").write(r)'" '["in/a.csv"]'
te "python: a file opened for r+ stays a target" "python3 -c 'import sys; f=open(\"in/a.csv\",\"r+\"); open(sys.argv[1],\"w\")'" '["in/a.csv"]'
te "python: a write to an argument names the argument" "python3 -c 'import sys; open(sys.argv[1],\"w\").write(\"1\")' docs/x.md" '["docs/x.md"]'
te "python: an argument that is only read is no target beside the written one" "python3 -c 'import sys; open(sys.argv[2],\"w\").write(open(sys.argv[1]).read())' cl/in.md out/o.md" '["out/o.md"]'
te "python: arguments through names, only the written one" "python3 -c 'import sys; p=sys.argv[1]; q=sys.argv[2]; s=open(p).read(); open(q,\"w\").write(s)' cl/in.md out/o.md" '["out/o.md"]'
te "python: a name bound twice stands for no argument" "python3 -c 'import sys; p=sys.argv[1]; p=sys.argv[2]; open(p,\"w\")' cl/in.md out/o.md" '[]'
te "python: a written argument reaches a script in a heredoc" "$(printf "python3 - cl/a.md <<'X'\nimport sys\nopen(sys.argv[1],'w').write('1')\nX")" '["cl/a.md"]'
te "python: the folder of an argument, joined" "python3 -c 'import os,sys; r=open(\"in/a.csv\").read(); open(os.path.join(sys.argv[1],\"o.csv\"),\"w\").write(r)' out/d" '["out/d/o.csv"]'
# review of #1317: the file just read, written again through a path put together, passed
te "python: written through Path(dir)/name, the read literal stays" "python3 -c 'from pathlib import Path; s=open(\"cl/a.md\").read(); q=Path(\"cl\")/\"a.md\"; q.write_text(s)'" '["a.md","cl/a.md"]'
te "python: written through a glob, the read literal stays" "python3 -c 'import glob; s=open(\"cl/a.md\").read(); t=glob.glob(\"cl/*.md\")[0]; open(t,\"w\").write(s)'" '["cl/a.md"]'
te "python: written through the environment, the read literal stays" "P=cl/a.md python3 -c 'import os; s=open(\"cl/a.md\").read(); open(os.environ[\"P\"],\"w\").write(s)'" '["cl/a.md"]'
te "python: written through getattr, the read literal stays" "python3 -c 'f=open(\"cl/a.md\"); p=getattr(f,\"name\"); open(p,\"w\")'" '["cl/a.md"]'
te "python: an argument written beside a path put together, the read literal stays" "python3 -c 'import sys,glob; s=open(\"cl/a.md\").read(); open(sys.argv[1],\"w\").write(s); open(glob.glob(\"cl/*\")[0],\"w\")' out/o.md" '["cl/a.md","out/o.md"]'
te "python: argv set in the code, the read literal stays" "python3 -c 'import sys,glob; s=open(\"cl/a.md\").read(); sys.argv[1]=glob.glob(\"cl/*\")[0]; open(sys.argv[1],\"w\").write(s)' out/o.md" '["cl/a.md","out/o.md"]'
# deep read of #1317: each of these really wrote into the read file and had lost it as a target
NAME=python   # the word the cases carry, nothing is started
RW='import sys; from pathlib import Path; s=open("cl/a.md").read(); open(sys.argv[1],"w").write(s);'
for w in 'Path("cl").joinpath("a.md").unlink()' 'Path(sys.argv[1]).replace(Path("cl")/"a.md")' '(Path("cl")/"a.md").touch()' 'import zipfile; zipfile.ZipFile("z.zip").extractall("cl")' 'sys.argv.insert(1,"x")'; do
  case "$(wt "python3 -c '$RW $w' out/o.md")" in *'"cl/a.md"'*'"out/o.md"'*) ok "python: beside an argument the read literal stays: $w" ;; *) bad "python: lost a target beside: $w" ;; esac
done
for w in '"$F"' "'cl/a.*'" '$(ls cl/a.md)' '~/cl/a.md'; do
  case "$(wt "F=cl/a.md; $NAME -c '$RW' $w")" in *'"cl/a.md"'*) ok "python: an argument nobody can read whole, the literal stays: $w" ;; *) bad "python: lost the literal behind $w" ;; esac
done
te "python: a heredoc behind cd names no relative argument of the wrong folder" "$(printf "cd elsewhere && $NAME - cl/a.md <<'X'\nimport sys\nopen(sys.argv[1],'w')\nX")" '[]'
# deep read of the third version: blanks, brackets and a long index took 29 s or threw, and a gate without an answer passes the call
# the texts are built inside node: as an argument Windows does not start it at all, and a case that judges only the seconds was green (review of #1374)
for w in blanks brackets index name; do
  T0=$(date +%s); got="$(node -e '
    const {writeTargets}=require(process.argv[1]), n=120000;
    const front={blanks:"a"+" ".repeat(n)+"b = sys.argv[1]\n",brackets:"a"+")".repeat(n)+"b = sys.argv[1]\n",index:"p=sys.argv["+" ".repeat(n)+"1]\n"+"p ".repeat(n/2)+"\n",name:"p=sys.argv[1]\n"+"p ".repeat(n/2)+"\n"}[process.argv[2]];
    process.stdout.write(JSON.stringify(writeTargets("python3 -c \x27"+front+"open(\"cl/a.md\",\"w\")\x27 out/o.md")))' "$S" "$w" 2>&1)"; T1=$(date +%s)
  case "$got" in *'"cl/a.md"'*) [ $((T1 - T0)) -lt 4 ] && ok "python: 120 kB of $w are read in time" || bad "python: slow on $w: $((T1 - T0)) s" ;; *) bad "python: no target behind 120 kB of $w: ${got:0:200}" ;; esac
done
te "python: a file only read is no new target beside mode=" "python3 -c 'import sys; s=open(\"cl/r.md\").read(); open(sys.argv[1],mode=\"w\").write(s)' out/o.md" '["out/o.md"]'
te "python: the text mode wt" "python3 -c 'import sys; s=open(\"cl/r.md\").read(); open(sys.argv[1],\"wt\").write(s)' out/o.md" '["out/o.md"]'
te "python: with open(name) as f" "$(printf "python3 -c 'import sys\np=sys.argv[1]\nwith open(p,\"w\") as f: f.write(\"x\")' cl/a.md")" '["cl/a.md"]'
te "python: a loop that binds the name again" "python3 -c 'import sys; p=sys.argv[1]; [open(p,\"w\") for p in sys.argv[2:]]' cl/a.md out/b.md" '[]'
te "python: a walrus that binds the name again" "python3 -c 'import sys; p=sys.argv[1]; print(p:=sys.argv[2]); open(p,\"w\")' cl/a.md out/b.md" '[]'
te "python: arguments moved along name none" "python3 -c 'import sys; sys.argv.pop(1); open(sys.argv[1],\"w\")' cl/a.md out/b.md" '[]'
te "python: a heredoc behind pushd names no relative argument" "$(printf "pushd other && $NAME - cl/a.md <<'X'\nimport sys\nopen(sys.argv[1],'w')\nX")" '[]'
te "python: a folder change in the body moves no argument" "$(printf "$NAME - cl/a.md <<'X'\nimport sys\n# then cd back\nopen(sys.argv[1],'w')\nX")" '["cl/a.md"]'
te "python: a folder change behind the heredoc moves no argument" "$(printf "$NAME - cl/a.md <<'X'\nimport sys\nopen(sys.argv[1],'w')\nX\ncd elsewhere && ls")" '["cl/a.md"]'
# 2027-01-02: behind a `cd` the script stands in that folder. A write in a scratch folder was held as one into a claimed path of the
# same name, and the other way round a write behind `cd <claimed folder>` named a file elsewhere
# (folders of more than one letter: `/s/x` is a drive for Git Bash)
wc() { node -e 'const {writeTargets}=require(process.argv[1]);const p=require("path");process.stdout.write(JSON.stringify(writeTargets(process.argv[2],p.resolve("/r")).map((t)=>t.replace(p.resolve("/"),"/").replace(/\\/g,"/"))))' "$S" "$1"; }
tc() { local got; got=$(wc "$2"); [ "$got" = "$3" ] && ok "$1" || bad "$1: $got, expected $3"; }
NL=$'\n'; PW="p='c/a.md'; s=open(p).read(); open(p,'w').write(s)"
hd() { printf "%s$NAME - <<'X'\n%s\nX" "$1" "${2:-$PW}"; }
# followed is one form alone: the script is the first thing behind one cd to a whole path
tc "right behind cd: its folder" "$(hd 'cd /srv/x && ')" '["/srv/x/c/a.md"]'
tc "... on the next line, in quotes" "$(hd "cd \"/srv/x\" &&${NL}  ")" '["/srv/x/c/a.md"]'
tc "... a relative argument too" "$(printf "cd /srv/x && $NAME - c/b.md <<'X'\nimport sys\nopen(sys.argv[1],'w')\nX")" '["/srv/x/c/b.md"]'
case "$(wc "$(hd "cd $(cd "$(dirname "$S")" && pwd); ")")" in *'"/r/c/a.md"'*|'[]') bad "behind ; an existing folder is not followed";; *) ok "behind ; or a line end: followed when the folder exists";; esac
for f in 'cd /srv/x; ' "cd /srv/x${NL}" 'mkdir -p /srv/x && cd /srv/x && ' 'cd x && ' 'cd /srv && cd x && ' "# a${NL}cd /srv/x && " 'cd /srv/x && ls; ' 'D="$W/x"; cd $D && ' 'cd $W/x && ' \
         'cd $W:h && ' 'W=/srv; cd $W:h && ' 'IFS=/; W=/srv; cd $W && ' '_=/srv; cd $_ && ' 'W=${X:-a;cd /srv;} && ' 'D="$(echo ";cd /srv/x; b")"; ' 'mkdir -p $Q && cd /srv/x; ' \
         "cd /srv/x${NL}. ./go.sh${NL}" 'cd /srv/x &&. ./go.sh; ' "cd /srv/x && put() {${NL}" "cd /srv/x && for d in 1 2; do${NL}" 'cd #x && ' 'S=/srv; cd $S/x && ' 'cd "~/x" && ' 'cd /srv/x /tst && ' 'cd /srv/* && ' 'make -C .. a : ' 'cd "$W"; ' 'W=/srv; export W=/tst; cd $W; ' 'W=$(pwd); cd $W; ' '(cd /srv/x; ls); ' '(ls; cd /srv/x); ' 'cd /srv/x | cat; ' 'true || cd /srv/x; ' \
         'cd /srv/x & ' 'pushd /srv/x; ' 'cd /srv/x; popd; ' 'cd -; ' 'if t; then cd /srv/x; fi; ' 'if t; then ls; cd /srv/x; fi; ' 'cd /srv x; ' \
         '[ -d nope ] && cd /srv/x; ' "false && cd /srv/x${NL}" 'false && W=/srv/x; cd $W; ' 'mkdir x && cd /srv/x && ls; ' 'cd /srv/x && ls || ' 'cd /srv/x && ls & ' \
         'cd /srv/x && ls $(pwd) & ' "cd '\$W'; " 'W=/srv; W+=/x; cd $W; ' 'W=/srv; printf -v W /tst; cd $W; ' 'W=/srv; unset W; cd $W; ' 'W=/srv | cat; cd $W; ' 'CDPATH=/srv; cd x; ' 'HOME=/srv; cd ~/x; ' \
         "cd \\${NL}/srv/x; " 'cd /srv/x && node a.js && cd /tst && ' "cd /srv/x; $NAME a.py; cd ..; " "[ -d nope ] && cd /srv/x && cat > n.txt <<E${NL}t${NL}E${NL}" \
         "[ -d nope ] && cd /srv/x && cat <<< t${NL}" "[ -d nope ] &&${NL} cd /srv/x${NL}" "[ -d nope ] && \\${NL} cd /srv/x${NL}" "[ -d docs ] ||${NL} cd /srv/x${NL}" \
         "function f {${NL} cd /srv/x${NL}}${NL}" 'echo `ls; cd /srv/x; ls`; ' 'D="$(echo "a; cd /srv/x; b")"; ' 'cd /srv/x; "cd" ..; ' 'cd /srv/x; \cd ..; ' \
         'cd /srv/x; eval "cd .."; ' 'cd /srv/x; env -C .. ' 'cd /srv/x; . ./go.sh; ' 'W="~/x"; cd "$W"; ' "cd /srv/x$(printf '\r')${NL}" 'mkdir x && cd /srv/x; '; do
  case "$(wc "$(hd "$f")")" in *'"/r/c/a.md"'*) ok "the folder is not known, the script counts from the cwd: $f";; *) bad "unknown folder guessed: $f $(wc "$(hd "$f")")";; esac
done
case "$(wc "$(hd 'cd /srv/x && ' "import os; os.chdir('/r')${NL}$PW")")" in *'"/r/c/a.md"'*) ok "a script that changes its own folder: not known";; *) bad "chdir in the script overlooked";; esac
T0=$(date +%s); got="$(node -e '
  const {writeTargets}=require(process.argv[1]), T=process.argv[2]+" - <<\x27X\x27\np=\x27c/a.md\x27; open(p,\x27w\x27)\nX\n";
  process.stdout.write([writeTargets("W=/"+"a".repeat(20000)+"; cd "+"$W".repeat(20000)+"; "+T,"/r"), writeTargets("cd /srv/x; "+T.repeat(4000),"/r"),
    writeTargets("cd"+" ".repeat(100000)+"( "+T,"/r"), writeTargets("W=/a;".repeat(20000)+"cd x "+T,"/r"), writeTargets("cd /x && python3"+" -u".repeat(40000)+" ( "+T,"/r")].map((x)=>x.length).join(" "))' "$S" "$NAME" 2>&1)"; T1=$(date +%s)
[ "$got" = "1 1 1 1 1" ] && [ $((T1 - T0)) -lt 5 ] && ok "a long name expanded many times, 4000 scripts in one call: read in time" || bad "slow or dead on long input: $((T1 - T0)) s, ${got:0:200}"
case "$(wc "$(hd "cat <<E${NL}cd /srv/x${NL}E${NL}")")" in *'"/r/c/a.md"'*) ok "a cd in the text of an earlier heredoc moves nothing";; *) bad "a cd in a heredoc text moved the folder";; esac
tc "a number with dots is no file" "$(hd '' "p='c/a.md'; v='79.5'; n='192.0.2.1'; s=open(p).read(); q=p if v else n; open(q,'w').write(s)")" '["/r/c/a.md"]'
te "python: a call only printed is no target" "$(printf 'python3 - <<E\nprint(\047open("cl/a.md","w")\047)\nE')" '[]'
te "python: a call in a comment is no target" "$(printf 'python3 - <<E\n# open("cl/a.md","w")\nprint(1)\nE')" '[]'
te "python: a call in a written text is no target" "$(printf 'python3 - <<E\nopen("out/t.py","w").write(\047x = open("cl/a.md","w")\047)\nE')" '["out/t.py"]'
te "python: a raw literal opened r+ is one" "$(printf 'python3 - <<E\nopen(r"cl/a.md","r+")\nE')" '["cl/a.md"]'
for m in r+ w+b w+t r+b rb+ xt; do
  te "python: mode $m writes the argument" "python3 -c 'import sys; open(sys.argv[1],\"$m\")' cl/a.md" '["cl/a.md"]'
  te "python: mode $m writes the literal" "python3 -c 'open(\"cl/a.md\",\"$m\")'" '["cl/a.md"]'
done
te "python: mode= writes the literal, the read one stays out" "python3 -c 's=open(\"cl/r.md\").read(); open(\"cl/a.md\",mode=\"r+\").write(s)'" '["cl/a.md"]'
for m in r rb rt; do te "python: mode $m writes nothing (control)" "python3 -c 'import sys; open(sys.argv[1],\"$m\"); open(\"cl/b.md\",\"$m\")' cl/a.md" '[]'; done
te "node: every literal stays a target" "node -e \"const p='out/a.js', q='in/a.js'; require('fs').writeFileSync(p, q)\"" '["in/a.js","out/a.js"]'
# review of #1073: a clobber redirect writes; the Windows launcher and a versioned python are interpreters
te "a clobber redirect >| names its target" 'echo 1 >| out/c.json' '["out/c.json"]'
te "py -c that writes names its target" "py -c \"open('out/p.json','w').write('1')\"" '["out/p.json"]'
te "python3.12 -c that writes names its target" "python3.12 -c \"open('out/q.json','w').write('1')\"" '["out/q.json"]'
# fourth review of #1073: a long word in inline code (a hash, hex data) is read in time - with the cubic search the claim
# gate ran into its limit and the write passed
got=$(node -e 'const child=`const {writeTargets}=require(process.argv[1]);process.stdout.write(JSON.stringify(writeTargets("python3 -c \x27d=\\""+"a".repeat(20000)+"\\"; open(\\"docs/x.md\\",\\"w\\").write(d)\x27")))`;
  process.stdout.write(require("child_process").spawnSync(process.execPath,["-e",child,process.argv[1]],{timeout:8000,encoding:"utf8"}).stdout||"no answer in 8 s")' "$S")
[ "$got" = '["docs/x.md"]' ] && ok "inline code with a 20000-character word: its target, in time" || bad "a long word in inline code: got $got"
# a loop variable is no constant, and a line that repeats `for p` gets its answer in time (8 kB took 7.7 s as one pattern)
te "python: a name bound by a loop keeps every literal" "python3 -c \"p='out/a.js'; [open(p,'wb') for p in ['in/a.js']]\"" '["in/a.js","out/a.js"]'
te "python: a loop over another name leaves the constant (control)" "python3 -c \"p='out/a.js'; [open(p,'w') for q in ['in/a.js']]\"" '["out/a.js"]'
got=$(node -e 'const child=`const {writeTargets}=require(process.argv[1]);process.stdout.write(JSON.stringify(writeTargets("python3 -c \x27p=\\"docs/x.md\\"; "+"for p ".repeat(4000)+"; open(p,\\"w\\")\x27")))`;
  process.stdout.write(require("child_process").spawnSync(process.execPath,["-e",child,process.argv[1]],{timeout:8000,encoding:"utf8"}).stdout||"no answer in 8 s")' "$S")
[ "$got" = '["docs/x.md"]' ] && ok "inline code with 4000 x 'for p': its target, in time" || bad "a repeated for: got $got"
# third review of #1073: the separators on request, and a Windows path in double quotes keeps its backslashes
got=$(node -e 'const p=[];require(process.argv[1]).segments(process.argv[2],p);process.stdout.write(p.join(" "))' "$S" 'a | b |& c; d $(e) && (f "|")')
[ "$got" = '| | ; $( && (' ] && ok "segments hands back its separators" || bad "separators: got $got"
te "a double-quoted backslash path keeps its backslashes" 'echo 1 > "out\new\c.json"' '["out\\new\\c.json"]'
te "an escaped quote in double quotes is still a quote" 'echo "a \" > b.txt" > c.txt' '["c.txt"]'
# review of #1174: the one pattern that read interpreter heredocs took 4 s on 5 kB of a text that repeats `node <<`
te "an interpreter heredoc in a bracket" "$(printf '(python3 - <<X\nopen("a/b.txt", "w")\nX\n)')" '["a/b.txt"]'
te "two interpreter heredocs, the second with tabs" "$(printf "python3 - <<'X'\nopen('a/b.txt', 'w')\nX\npython3 - <<-Y\n\topen('a/c.txt', 'w')\n\tY")" '["a/b.txt","a/c.txt"]'
te "a body line that only starts like the end word" "$(printf "python3 - <<'X'\nprint(1)\nXY = 1\nopen('a/b.txt', 'w')\nX")" '["a/b.txt"]'
te "text behind the end word is no code" "$(printf "python3 - <<'X'\nprint(1)\nX\nopen('a/b.txt', 'w')")" '[]'
for i in "python3|[\"a/b.txt\"]" "node|[\"a/b.txt\",\"a/c.txt\"]"; do te "a path from constants counts in python code only: ${i%%|*}" "$(printf "${i%%|*} - <<'X'\np='a/b.txt'\nq=open('a/c.txt').read()\nopen(p, 'w')\nX")" "${i#*|}"; done
got=$(node -e 'const s=require(process.argv[1]);const t=Date.now();s.writeTargets("cat <<Z\n"+Array.from({length:500},(_,i)=>"node <<A"+i).join(" ")+"\nZ");process.stdout.write(Date.now()-t<1000?"fast":"slow")' "$S")
[ "$got" = fast ] && ok "5 kB that repeat node <<" || bad "5 kB that repeat node <<: $got"
# Git Bash words on win32 (Windows review of #832): a drive path and /tmp map to their Windows place; elsewhere untouched
SS="$(dirname "$0")/../helpers/shell-segments.cjs"
got=$(node -e 'const s=require(require("path").resolve(process.argv[1]));const t=require("os").tmpdir().replace(/\\/g,"/");process.stdout.write([s.fromShellPath("/d/w/l.md","win32"),s.fromShellPath("/tmp/x","win32")===t+"/x",s.fromShellPath("/d/w/l.md","darwin")].join(" "))' "$SS")
[ "$got" = "D:/w/l.md true /d/w/l.md" ] && ok "fromShellPath: /d/... and /tmp map on win32 only" || bad "fromShellPath: got $got"
echo
[ "$fail" -eq 0 ] && echo "shell-segments: all cases pass" || { echo "shell-segments: FAILURE"; exit 1; }
