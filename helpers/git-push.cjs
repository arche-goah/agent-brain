'use strict';
/**
 * Does a shell command line run `git push`? `push` must be git's SUBCOMMAND: `git [-C <dir>]
 * [-c k=v] [--opt…] push`. Reading "git … push" anywhere in the line also took a
 * `git commit -m "… push …"` for a push (measured 2026-10-25 on a macOS instance: a watch-gate
 * demand for a CI run that did not exist). A token walk, not one regex: the regex form with
 * optional option groups backtracks exponentially on a crafted line (CodeQL, 2026-10-26).
 * Shared by watch-gate.cjs and conditional-order-gate.cjs.
 */
const SEP = /&&|\|\||[;|\n&]/;

function words(segment) {
  const out = [];
  const re = /"([^"]*)"|'([^']*)'|(\S+)/g;
  let m;
  while ((m = re.exec(segment)) !== null) out.push(m[1] !== undefined ? m[1] : m[2] !== undefined ? m[2] : m[3]);
  return out;
}

function isGitPush(cmd) {
  for (const segment of String(cmd || '').split(SEP)) {
    const w = words(segment);
    for (let i = 0; i < w.length; i++) {
      if (!/(^|[\\/])git(\.exe)?$/i.test(w[i])) continue;
      let j = i + 1;
      while (j < w.length && w[j].startsWith('-')) j += (w[j] === '-C' || w[j] === '-c') ? 2 : 1;
      if (w[j] === 'push') return true;
    }
  }
  return false;
}

/**
 * Does a shell command line RUN `shared-memory-post.py … --push`? That call commits and pushes the shared memory without
 * a `git push` in the line, so both gates missed it (review of #1141, 2026-12-21, Windows instance: a request posted with
 * --push ended the turn with no watcher). Counted only where the script is what the segment runs, itself or through an
 * interpreter: a grep, an echo or a commit message that names it is no post. `ps`: a PowerShell line.
 */
const WRAPPER = /^(?:env|command|exec|nohup|time|nice|sudo|timeout|if|then|elif|else|do|while|until|!|\{)$/;
const PYTHON = /^(?:py|pythonw?[\d.]*)(?:\.exe)?$|^\$/i;   // `$PY <script>`: an unread variable in the program's place
const base = (w) => String(w || '').replace(/^.*[\\/]/, '');

// The command without its heredoc bodies: they are text, and the shared reader (published-text.cjs) gives up on a line that
// carries one - a post whose body is written in the same call. One pass over the lines; one that never closes stays.
function withoutHeredocs(cmd) {
  const out = [];
  let end = null;
  for (const line of cmd.split('\n')) {
    if (end !== null) { if (line.trim() === end) end = null; continue; }
    const m = /<<-?[ \t]*(['"]?)(\w+)\1/.exec(line);
    if (m) end = m[2];
    out.push(m ? line.replace(m[0], ' ') : line);
  }
  return end === null ? out.join('\n') : cmd;
}

function isSharedMemoryPush(cmd, ps) {
  if (!/shared-memory-post/.test(cmd || '')) return false;
  const { invocations, ranTexts, expandVars } = require('./published-text.cjs');
  let text = withoutHeredocs(String(cmd).replace(/<<</g, ' '));
  if (ps) text = text.replace(/`\r?\n/g, ' ');   // PowerShell's line continuation
  for (const t of [text, ...ranTexts(text)]) {
    const segs = invocations(t, ps);
    // unreadable (an open quote): unsure means stricter, as for every reader of published-text.cjs
    if (!segs) { if (/shared-memory-post\.py\b[\s\S]*\s--push(?![\w-])/.test(t)) return true; continue; }
    for (const seg of segs) {
      const w = seg.map((x) => expandVars(x, text) ?? x);
      let i = 0;
      while (i < w.length && /^\w+=/.test(w[i])) i++;
      while (i < w.length && WRAPPER.test(base(w[i]))) {
        i++;
        while (i < w.length && /^(?:-|\w+=|\d+[smhd]?$)/.test(w[i])) i += /^(?:-[Cunks]|--chdir|--unset)$/.test(w[i]) ? 2 : 1;
      }
      if (PYTHON.test(base(w[i]))) {
        i++;
        while (i < w.length && /^-[^cm]/.test(w[i])) i += /^-[XW]$/.test(w[i]) ? 2 : 1;
      }
      if (base(w[i]) !== 'shared-memory-post.py') continue;
      const args = w.slice(i + 1);
      // argparse takes a prefix of --push too; --help prints and writes nothing
      if (args.some((a) => /^--p(?:u|us|ush)?$/.test(a)) && !args.some((a) => a === '-h' || a === '--help')) return true;
    }
  }
  return false;
}

module.exports = { isGitPush, isSharedMemoryPush };
