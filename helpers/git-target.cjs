'use strict';
/**
 * git-target.cjs - the ONE reader of which directory a shell command's `git` invocations act on.
 *
 * WHY (measured 2026-11-20 on the macOS instance, class search after a Windows review of #620): seven gates kept
 * their own reader of the `git -C <dir>` target, and the forms they understood differed - quoted or not, `-C<dir>`
 * without a space, the Git Bash drive form `/c/...`, a leading `~`, a `cd <dir> &&` before the call. A gate that
 * read the hook's cwd instead of the target judged the wrong repo. Measured again 2026-11-23: a regex reader took
 * `-C reader` INSIDE a quoted commit message for `git -C <repo>` and blocked the commit. This reader works on the
 * shell's own words (published-text.cjs `shellSegments`), so a quoted argument is one word and never an option.
 *
 * gitCalls(cmd, cwd, ps) -> [{ dir, sub, args, words }] for every `git` invocation at command position
 * (`git`, a path to it, `git.exe`, after `env`/`sudo`/`VAR=x` prefixes); null when the command cannot be read.
 *   dir   the directory git runs in: the last `cd/pushd <dir>` earlier in the same command (PowerShell: cd, chdir,
 *         sl, Set-Location, Push-Location), then `env -C <dir>`, then each `git -C <dir>` in turn (git applies them
 *         relative to each other); `~` and `$HOME` are the home folder, a Git Bash drive path is made native (OS-19)
 *         `$VAR`/`${VAR}` set by an assignment earlier in the same command (PowerShell `$VAR = <dir>`) is expanded,
 *         else (not PowerShell) a variable of the environment; one neither sets leaves the call marked
 *         `unresolved: true` (its dir is then a guess); `known`, only on a call whose folder a substitution gives: the
 *         folder its text names in full, else the one in front of it; missing where the text names one that is not there
 *   sub   the subcommand (first word after git's own options), args = the words after it, words = the whole call,
 *         plain = args as git gets them, without redirects and their files,
 *         readings = the same in every way a shell reads it (`{a}>` and `12>` are a word to some), plain first
 * gitTarget(cmd, cwd, ps, subs) -> dir of the first call whose `sub` is in `subs` (any call when omitted), else null.
 * Fixture: scripts/test-git-target.sh
 */
const fs = require('fs');
const path = require('path');
const os = require('os');
const { shellSegments, redirectReadings, nativePath } = require('./published-text.cjs');

const DIR_SH = /^(?:cd|pushd)$/;
const DIR_PS = /^(?:cd|chdir|sl|set-location|push-location|pushd)$/i;
// git's global options that take the next word as their value
const WITH_VALUE = new Set(['-c', '--git-dir', '--work-tree', '--namespace', '--exec-path', '--config-env']);
const SH_KEYWORD = new Set(['if', 'then', 'elif', 'else', 'while', 'until', 'do', '!', 'time', '{']);
// The program word of one shellSegments segment, past keywords, `{`, the wrappers that run their next word as the
// command, `VAR=x` prefixes and `function <name>` - read on the SAME words the loop below walks (delta review of #1043 at
// a679a0b3: a second splitter, shell-segments.cjs, did not split at `)` nor drop a leading `\`, and `case ..) source f;;`
// and `\source f` passed where the base held them).
const PROGRAM_WRAPPERS = new Set([...SH_KEYWORD, 'env', 'command', 'exec', 'nohup', 'builtin', 'sudo']);
function programWord(w) {
  let i = 0;
  while (i < w.length) {
    const t = String(w[i]);
    if (t === 'function') { i += 2; continue; }
    if (PROGRAM_WRAPPERS.has(t)) { do i += 1; while (/^-/.test(String(w[i] || ''))); continue; }   // with its options: `command -p source f`
    if (/^[A-Za-z_][A-Za-z0-9_]*=/.test(t)) { i += 1; continue; }
    return t;
  }
  return '';
}
const SOURCES = /^(?:source|\.|eval)$/;
const SOURCES_PS = /^(?:\.|iex|invoke-expression)$/i;
// A PowerShell `$R = <dir>` counts only when it is the ONE thing in the command that can set R: its name appears nowhere
// else but as a plain `$R` read (Windows review of #1043 at 870f50da: `Set-Variable R`, `$R='x'`, `${R} =`, `$script:R =`,
// `foreach ($R in ..)`, a second `$R = ..` each left the first value standing). Over-matching only drops a value.
function setOnce(text, n) {
  if ((text.match(new RegExp(`\\$${n}\\s+=\\s`, 'gi')) || []).length !== 1) return false;
  const rest = text.replace(new RegExp(`\\$${n}\\s+=\\s`, 'i'), ' ')
    .replace(new RegExp(`\\$${n}(?![\\w:]|\\s*(?:[-+*/%?]{0,2}=|\\+\\+|--|,)|\\s+in\\b)`, 'gi'), ' ');
  return !new RegExp(`(?<!\\w)${n}(?!\\w)`, 'i').test(rest);
}

function home() { return process.env.HOME || process.env.USERPROFILE || os.homedir(); }

// A shell variable set earlier in the same command (`W=<dir>; git -C $W commit`, `export W=<dir> && cd $W`) is
// expanded (measured 2026-12-06, macOS instance: `git -C $W commit -- mcp/scripts/x.sh` resolved to `<cwd>/$W`, whose
// repo root is the cwd's, so a scratch worktree's files were recorded as `<brain>/mcp/scripts`, a folder that does not
// exist). A variable this command does not set stays unknown: `unresolved` marks the call, the directory is a guess.
const VAR = /\$(?:\{([A-Za-z_][A-Za-z0-9_]*)\}|([A-Za-z_][A-Za-z0-9_]*))/g;
function expand(d, vars) {
  return String(d).replace(VAR, (m, a, b) => {
    const n = a || b;
    if (Object.prototype.hasOwnProperty.call(vars, n)) return vars[n];
    if (n === 'HOME') return home();
    return m;
  });
}
function abs(base, d, vars) {
  const h = home();
  const s = expand(String(d).replace(/^~(?=$|[\\/])/, h), vars || {});
  return path.resolve(base, nativePath(s));
}
const ASSIGN = /^([A-Za-z_][A-Za-z0-9_]*)=(.*)$/s;

// What PowerShell assigns to: `$o`, `${o}`, `$o.x`, `$o[0]`, a cast in front with or without a blank, several with commas.
// The blank, the braces and the comma are measured on Windows PowerShell 5.1 (review of #1304), member and index are not.
const PS_TARGET = /^(?:\[[^\]=]+\]+|\$(?:[\w:]+|\{[^}]+\})(?:\.\w+|\[[^\]]*\])*|,)+/;
const PS_ASSIGNS = /^(?:[-+*/%]|\?\?)?=/;
/** The words of a PowerShell segment without the brackets of the block around it: `{ $o = git push }`, `{git push origin main}`.
 *  Glued ones hid the program and turned `main}` into another branch (Windows review of #1333). `stash@{0}` stays whole. */
function unblocked(seg) {
  const w = Object.assign([...seg], { redirects: [...(seg.redirects || [])] });   // one redirect entry per word, moved with it
  const shut = [...(seg.shut || [])];   // does the word end in a bracket outside its quotes? `-m "}"` does not
  while (w.length && /^[({]/.test(w[0])) { w[0] = w[0].replace(/^[({]+/, ''); if (!w[0]) { w.shift(); w.redirects.shift(); shut.shift(); } }
  const count = (t, rx) => (t.match(rx) || []).length;
  for (let k = w.length - 1; k >= 0; k = w.length - 1) {
    if (w.redirects[k] || shut[k] === false || !/[)}]$/.test(w[k]) || count(w[k], /[)}]/g) <= count(w[k], /[({]/g)) break;
    w[k] = w[k].slice(0, -1);
    if (!w[k]) { w.pop(); w.redirects.pop(); }
  }
  return w;
}
// A block word with its bracket glued on: `try{git`, `push}finally{git`. A word with a blank in it is a text, never one.
const PS_BLOCK = /^([^\s]*\})?(try|catch|finally|else|do|begin|process|end|%|\?)\{(\S*)$/i;
/** One PowerShell segment as the blocks it holds: the splitter ends a segment at `;`, `(` and a line end, not at a bracket,
 *  so `try { .. } finally { git push }` and `if (..) { a } else { git push }` were read as the one call in front (Windows
 *  review of #1333). The opening bracket stays in front of its block: a `cd` behind one may not run or goes back.
 *  Known limits: a push in `$(git push)` at the start of a statement or inside a double-quoted text, and one in
 *  `function f{ git push }` with the bracket glued to the name, are not seen;
 *  nor is one behind a glued comment that holds a quote (185 of 53,356 pushes of a generator, second look of #1366). */
function psBlocks(seg, cmd) {
  const out = []; let cur = [], red = [], shut = [];
  const put = (w, r, s = true) => { cur.push(w); red.push(r); shut.push(s); };
  const end = () => { if (cur.length) out.push(Object.assign(cur, { redirects: red, shut })); cur = []; red = []; shut = []; };
  const count = (t, rx) => (t.match(rx) || []).length;
  seg.forEach((w, k) => {
    const r = (seg.redirects || [])[k];
    const raw = seg.spans && seg.spans[k] ? cmd.slice(...seg.spans[k]) : w;
    const bare = !r && raw === w;   // a quoted word is a text: `-m "}"`, `-C 'end{1}'` (deep read of #1366)
    const m = bare ? PS_BLOCK.exec(w) : null;
    if (m) { if (m[1]) put(m[1]); end(); put(m[2]); end(); put(`{${m[3]}`); return; }
    if (bare && /^\}\w/.test(w)) { put('}'); end(); put(w.slice(1)); return; }   // `}while(`
    if (!r && raw[0] === '{') end();   // `{` and `{git`, not a quoted "{.."
    put(w, r, /[)}]$/.test(raw));
    if (!r && /\}$/.test(raw) && count(w, /\}/g) > count(w, /\{/g)) end();   // `}` and `{git push}`, not `stash@{0}`
  });
  end();
  return out;
}
/** The index of the first word behind a PowerShell assignment, 0 without one; a call glued to the `=` is cut free in place. */
function behindAssignment(w) {
  let named = false;
  for (let k = 0; k < w.length; k++) {
    const t = (PS_TARGET.exec(w[k]) || [''])[0];
    const rest = w[k].slice(t.length);
    named = named || t.includes('$');
    if (!rest) continue;
    if (!named || !PS_ASSIGNS.test(rest)) return 0;
    const call = rest.replace(PS_ASSIGNS, '');
    const next = call || w[k + 1] || '';
    if (call) w[k] = call;
    if (!/^[[$]/.test(next)) return call ? k : k + 1;
    if (call) k -= 1;   // `$o = $p = git push`: one more target behind the sign (Windows review of #1333)
    named = false;
  }
  return 0;
}

// A folder the shell computes is not computed here. `$(git -C <dir> rev-parse --show-toplevel)` names it, `$(pwd)` names none
// and is the folder in front, `$(echo /tmp/x*)` names one that is not there: null, unknown (replay of #1304: 35 past pushes).
const SUBST = /\$\(|`/;
const NAMED = /(?:^|[\s("'`=])((?:~|[A-Za-z]:)?[\\/][^\s"'`();&|]*)/;
function knownDir(base, d, vars) {
  const s = expand(d, vars); const sub = SUBST.test(s);
  if (sub && /\bmktemp\b/.test(s)) return null;   // a new folder is none the reader knows
  const m = sub ? NAMED.exec(s.replace(/\d*>+\s*[^\s)]+/g, '')) : [s, s];
  const tail = sub ? (/[)`]"?[\\/]+([^()`]*)$/.exec(s) || [])[1] : '';   // `$(git rev-parse --show-toplevel)/core`
  const inside = (p) => { const t = p && tail && path.join(p, tail); return t && fs.existsSync(t) ? t : p; };
  if (!m) return inside(base);
  if (base === null && !path.isAbsolute(nativePath(m[1])) && !m[1].startsWith('~')) return null;
  const p = abs(base || '.', m[1], vars);
  if (!sub) return p;
  try { return fs.statSync(p).isDirectory() ? inside(p) : path.dirname(p); } catch (e) { return null; }   // CHECK-OK: not there = unknown, as before
}
const isGit = (w) => String(w).replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '') === 'git';

function gitCalls(cmd, cwd, ps, glued) {
  const segs = shellSegments(String(cmd || ''), ps, false, glued);
  if (!segs) return null;
  let dir = path.resolve(cwd || process.cwd());
  let dirUnresolved = false;
  let known = dir;
  // A variable the command does not set is the environment's: the shell the tool runs inherits it, and so does the hook
  // (measured 2026-12-14, macOS instance: `git -C $R commit` with R exported was judged in `<cwd>/$R` - no repo, "visibility
  // unknown" - where #835 covered only `R=<dir>; git -C $R`). PowerShell's `$R` is no environment variable: there only
  // an assignment in the command counts (`$R = '<dir>'`, the same measurement on the Windows form).
  const vars = ps ? {} : Object.assign({}, process.env);
  // ...but only for a name the command uses solely as `$NAME`/`${NAME}`: any other appearance of the bare name may set
  // it (`R=`, `R+=`, `for R in`, `read R`, `printf -v R`, `select R in`, `unset R`, `declare -n R`). The class, not its
  // members (deep review of #1043: `for R in <public clone>`; delta review at 19e13e53, Windows instance: `printf -v`,
  // `select`, `unset` each passed a named commit the base held). Over-matching (the name as a word in quoted text) only
  // drops an env value - stricter, never looser. A sourced file or `eval` may set any name: see the loop below.
  const cmdText = String(cmd || '');
  const bare = new Set(cmdText.replace(/\$\{?[A-Za-z_][A-Za-z0-9_]*/g, ' ').match(/[A-Za-z_][A-Za-z0-9_]*/g) || []);
  // CLAUDE_*: the harness gives them to the hook, not to the shell the tool runs - there `git -C "$CLAUDE_PROJECT_DIR"` is
  // `git -C ""`, the folder the command is in (builder's deep review of #1043, 2026-12-17: both unset in the tool shell).
  for (const k of Object.keys(vars)) if (bare.has(k) || /^CLAUDE_/.test(k)) delete vars[k];
  // ...except what the shell keeps itself: `$PWD` is the folder the command is in, `$OLDPWD` the one before its last
  // `cd`, never the hook's (Windows review of #1043: with the hook's PWD a private folder, `git -C "$PWD" commit` in a
  // public tool cwd passed a named commit). Both follow every `cd` below; an OLDPWD the command never set is unknown.
  delete vars.OLDPWD;
  vars.PWD = dir;
  const out = [];
  const unknown = (d) => /\$/.test(expand(d, vars));
  for (const seg of ps ? segs.flatMap((x) => psBlocks(x, String(cmd || ''))) : segs) {
    const w = ps ? unblocked(seg) : seg;
    if (!w.length) continue;
    // a sourced file or `eval` may set any name: from here on no value counts that was known before - env seeds,
    // assignments of the command and PowerShell `$R = ..` alike, only the folder stays (delta review of #1043 at a679a0b3:
    // `$R = '<private>'; . .\f.ps1; git -C $R` and `R=<private>; source f; git -C "$R"` kept the value set before)
    if ((ps ? SOURCES_PS : SOURCES).test(programWord(w))) {
      for (const k of Object.keys(vars)) if (k !== 'PWD') delete vars[k];
      continue;
    }
    if (ps && w.length === 3 && w[1] === '=' && /^\$[A-Za-z_][A-Za-z0-9_]*$/.test(w[0])) {
      const n = w[0].slice(1);
      if (setOnce(cmdText, n)) vars[n] = expand(w[2], vars);
      continue;
    }
    // a segment of only assignments (`W=<dir>`, `export W=<dir>`) sets shell variables for the rest of the command
    const aw = !ps && w[0] === 'export' ? w.slice(1) : w;
    if (!ps && aw.length && aw.every((x) => ASSIGN.test(x))) {
      // the shell expands a `~` that opens an assignment's value (Windows review of #1043: `R=~/<private clone>; git -C
      // $R commit` stayed `<cwd>/~/...`, "no GitHub origin", and the measured private commit was still held)
      for (const x of aw) { const m = x.match(ASSIGN); vars[m[1]] = expand(m[2].replace(/^~(?=$|[\\/])/, home()), vars); }
      continue;
    }
    // the segment as it stands: a `cd` behind a block's bracket may not run or goes back, the folder in front still counts
    if (ps ? DIR_PS.test(seg[0]) : DIR_SH.test(w[0])) {
      const to = w.slice(1).find((x) => !/^-(?:-|P|L|Path|LiteralPath)$/i.test(x));
      if (to && to !== '-') { dirUnresolved = unknown(to); vars.OLDPWD = dir; known = knownDir(known, to, vars); dir = abs(dir, to, vars); vars.PWD = dir; }
      continue;
    }
    // PowerShell runs the call behind an assignment: `$o = git push`, `$null = git …`, `$o=git …` (review of #1291)
    const from = ps ? behindAssignment(w) : 0;
    // prefixes before git: env [-C dir] [-u x] [VAR=x]..., sudo, VAR=x
    let i = from; let here = dir; let seen = known; let unres = dirUnresolved;
    const to = (d) => { if (unknown(d)) unres = true; seen = knownDir(seen, d, vars); here = abs(here, d, vars); };
    while (i < w.length && !isGit(w[i])) {
      const t = w[i];
      if (t === 'env' || /(^|\/)env$/.test(t)) {
        i += 1;
        while (i < w.length && !isGit(w[i])) {
          if ((w[i] === '-C' || w[i] === '--chdir') && w[i + 1]) { to(w[i + 1]); i += 2; continue; }
          if (/^--chdir=/.test(w[i])) { to(w[i].slice(8)); i += 1; continue; }
          if (w[i] === '-u' || w[i] === '--unset') { i += 2; continue; }
          i += 1;
        }
        break;
      }
      // a shell keyword before the call (`if git commit …; then`, `do git push`) - measured 2026-11-25: such a call was not
      // read at all, and a gate that wanted its folder judged the cwd instead
      if (t === 'sudo' || SH_KEYWORD.has(t) || /^[A-Za-z_][A-Za-z0-9_]*=/.test(t)) { i += 1; continue; }
      break;
    }
    if (i >= w.length || !isGit(w[i])) continue;
    const words = w.slice(i);
    let j = 1;
    while (j < words.length && String(words[j]).startsWith('-')) {
      const t = words[j];
      if (t === '-C' && words[j + 1] !== undefined) { to(words[j + 1]); j += 2; continue; }
      if (/^-C./.test(t)) { to(t.slice(2)); j += 1; continue; }
      // `--git-dir <repo>/.git` names the repository too; git reads its remotes from there (review of agent-brain #679,
      // 2026-11-26, Windows: `git --git-dir=<public>/.git commit` was judged in the cwd)
      if (t === '--git-dir' && words[j + 1] !== undefined) { to(words[j + 1]); j += 2; continue; }
      if (t.startsWith('--git-dir=')) { to(t.slice(10)); j += 1; continue; }
      if (WITH_VALUE.has(t)) { j += 2; continue; }
      j += 1;
    }
    if (j >= words.length) continue;
    const call = { dir: here, sub: words[j], args: words.slice(j + 1), readings: redirectReadings(w, i + j + 1), words };
    call.plain = call.readings[0];
    if (unres) call.unresolved = true;
    if (seen && SUBST.test(here)) call.known = seen;
    out.push(call);
  }
  return out;
}

function gitTarget(cmd, cwd, ps, subs) {
  const calls = gitCalls(cmd, cwd, ps) || [];
  const c = calls.find((x) => !subs || subs.includes(x.sub));
  return c ? c.dir : null;
}

module.exports = { gitCalls, gitTarget };
