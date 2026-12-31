#!/usr/bin/env node
const fs = require('fs');
const os = require('os');
const path = require('path');

/**
 * The transcript without the lines the mode never reads (tool output, the agent's own text), kept beside the temp files
 * and grown by what was appended since the last line. Returns the path of that short copy, or null (read the whole).
 *
 * WHY (measured 2026-12-20 and 2026-12-23, macOS): the verdict was cached for an unchanged transcript, but the
 * transcript grows with every message, so every line read all of it again: 0.5 s at 176 MB idle, up to 1 s under load.
 * The copy holds LINES, not a verdict: classifier record, close stamp and word lists arrive after the prompt they
 * belong to, and autonomousMode() reads them fresh each time. Its file name stays the session id, which they match on.
 * First line: {offset, ask} - how far the transcript was read, and the ids of the question calls, whose answers count.
 */
const COPY_DAYS = 7;
/** The copies of sessions not drawn for a week go: they hold the operator's prompts. Asked when a session gets its first copy.
 * Only what modeLines() writes: a folder with its name form, in a real folder. Behind a link lie someone's own files. */
function sweepCopies(all) {
  let names = [];
  try { if (fs.lstatSync(all).isSymbolicLink()) return; names = fs.readdirSync(all); } catch { return; } // CHECK-OK: no copy was ever written
  for (const n of names.filter((x) => /^[0-9a-f]{16}$/.test(x))) {
    const d = path.join(all, n);
    try { if (Date.now() - fs.lstatSync(d).mtimeMs > COPY_DAYS * 86400000) fs.rmSync(d, { recursive: true, force: true }); } catch {} // CHECK-OK: another line took it, or holds it: the next session's turn
  }
}
function modeLines(tp) {
  try {
    const dir = path.join(os.tmpdir(), 'statusline-mode', require('crypto').createHash('sha1').update(path.resolve(tp)).digest('hex').slice(0, 16));
    const copy = path.join(dir, path.basename(tp));
    const size = fs.statSync(tp).size;
    let head = { offset: 0, ask: [] }, kept = '';
    if (!fs.existsSync(copy)) sweepCopies(path.dirname(dir));
    try {
      const old = fs.readFileSync(copy, 'utf8'), nl = old.indexOf('\n'), h = JSON.parse(old.slice(0, nl));
      if (h.offset <= size) { head = h; kept = old.slice(nl + 1); }   // a shorter transcript is another one: start over
    } catch {} // CHECK-OK: no copy yet, or an unreadable one: it is built from the start
    const ask = new Set(head.ask);
    const fd = fs.openSync(tp, 'r');
    let grown = false;
    try {
      const PART = 32 * 1024 * 1024;
      for (let at = head.offset; at < size;) {
        let buf = Buffer.alloc(Math.min(PART, size - at)), n = fs.readSync(fd, buf, 0, buf.length, at), end = buf.lastIndexOf(10, n - 1) + 1;
        if (!end && at + n < size) { buf = Buffer.alloc(size - at); n = fs.readSync(fd, buf, 0, buf.length, at); end = buf.lastIndexOf(10, n - 1) + 1; }   // one line longer than a part
        if (!end) break;   // the last line is still being written: next time
        for (const l of buf.toString('utf8', 0, end).split('\n')) {
          if (!l.includes('"AskUserQuestion"') && !l.includes('"user"') && !l.includes('queued_command')) continue;
          let r;
          try { r = JSON.parse(l); } catch { continue; }
          const c = r.message && Array.isArray(r.message.content) ? r.message.content : [];
          const asks = c.filter((b) => b && b.type === 'tool_use' && b.name === 'AskUserQuestion');
          for (const b of asks) ask.add(b.id);
          const output = c.length > 0 && c.every((b) => b && b.type === 'tool_result' && !ask.has(b.tool_use_id));
          if (asks.length || (r.attachment && r.attachment.type === 'queued_command') || (r.type === 'user' && !output)) kept += l + '\n';
        }
        head.offset = at += end;
        grown = true;
      }
    } finally { fs.closeSync(fd); }
    if (grown) {
      fs.mkdirSync(dir, { recursive: true, mode: 0o700 });
      const tmp = `${copy}.${process.pid}`;   // two lines drawn at once: each writes its own, the last one stays
      fs.writeFileSync(tmp, JSON.stringify({ offset: head.offset, ask: [...ask] }) + '\n' + kept, { mode: 0o600 });
      try { fs.renameSync(tmp, copy); } catch (e) { fs.rmSync(tmp, { force: true }); throw e; }   // Windows, while another line reads the copy
    }
    return fs.existsSync(copy) ? copy : null;
  } catch { return null; }
}

// one short copy per line drawn: the run mode and the session kind read the same one
let short;
const shortCopy = (tp) => (short ??= modeLines(tp) || tp);

// What this session is, "Technical: website", behind the mode (operator 2026-12-29). Read by the brain's own
// session-kind.cjs, never worked out here; a brain without .claude/rules/session-kinds.json shows nothing.
function sessionKind(d) {
  try {
    const dir = d.workspace?.project_dir || d.cwd;
    if (!dir || !d.transcript_path) return null;
    const helper = [path.join(dir, 'core', 'helpers', 'session-kind.cjs'), path.join(dir, 'helpers', 'session-kind.cjs')]
      .find((p) => fs.existsSync(p));
    if (!helper) return null;
    const K = require(helper), data = K.load(dir);
    if (!data || !data.statusline) return null;   // a brain on an older core has no `statusline` here: nothing, as before
    const st = K.state(shortCopy(d.transcript_path), data, null, dir);
    const text = K.tag(st).replace(/[\x00-\x1f\x7f-\x9f\u200e\u200f\u202a-\u202e\u2066-\u2069]/g, '');   // the topic is typed text: no control characters and no change of writing direction into the terminal
    const rgb = data.kinds[st.kind]?.color;
    return text && (/^\d{1,3};\d{1,3};\d{1,3}$/.test(rgb) && rgb.split(';').every((n) => n < 256) ? `\x1b[1;38;2;${rgb}m${text}\x1b[0m` : text);
  } catch { return null; } // CHECK-OK: a display; without the kind the line is the one from before
}

// Run mode at the right end (operator 2026-10-29: "status-line ... interaktiv / autonom mit klarer signalfarbe"):
// the latch every gate reads, helpers/autonomous-mode.cjs of the session's brain (<project>/core/helpers/ in an
// instance, <project>/helpers/ in the core repo itself). A project without it shows nothing. Labels are instance
// data (`statusline_labels` in .claude/rules/autonomous-patterns.json), English by default. The copy under
// ~/.claude/helpers is refreshed from here by the session start, so a change belongs here, never in the copy.
function runMode(d) {
  try {
    const dir = d.workspace?.project_dir || d.cwd;
    const tp = d.transcript_path;
    if (!dir || !tp) return null;
    const helper = [path.join(dir, 'core', 'helpers', 'autonomous-mode.cjs'), path.join(dir, 'helpers', 'autonomous-mode.cjs')]
      .find((p) => fs.existsSync(p));
    if (!helper) return null;
    let labels = {};
    try { labels = JSON.parse(fs.readFileSync(path.join(dir, '.claude', 'rules', 'autonomous-patterns.json'), 'utf8')).statusline_labels || {}; } catch {}
    // per session: every session hands its OWN transcript - five parallel sessions show five modes. A fresh session has
    // no transcript file yet: no on word was said, so it is interactive.
    const auto = fs.existsSync(tp) && require(helper).autonomousMode(shortCopy(tp), dir);
    // Both modes side by side, the active one bold in a 24-bit signal colour (the theme's 16-colour "bright magenta"
    // rendered as a soft red, operator 2026-10-29), the other dim. A click cannot switch: a status-line link only
    // opens a URL, and the mode comes from the operator's words in the transcript, nothing else.
    // A tile of its own (operator 2026-10-29, screenshot: with the same "|" as 5h/7d/Ctx the mode read as one more
    // field): a dark background around both words, interactive first (the default), a thin divider, then autonomous.
    // Inside the tile only foreground/bold are switched (22/39), never a full reset, so the background holds.
    // tile and frame take the active mode's colour (operator 2026-10-29): dark violet / dark sage
    const BG = auto ? '\x1b[48;2;58;52;86m' : '\x1b[48;2;36;66;52m';
    const dim = (s) => `\x1b[38;2;120;120;135m${s}\x1b[39m`;
    const on = (s, rgb) => `\x1b[1;38;2;${rgb}m${s}\x1b[22;39m`;
    const a = labels.autonomous || 'AUTONOMOUS', i = labels.interactive || 'INTERACTIVE';
    // No frame: tried (over/underline + side strokes) and dropped by the operator the same day — the tile colour is
    // the area marker.
    const pair = `${BG} ` + (auto ? dim(i) : on(i, '150;255;190'))           // sage neon
      + ' \x1b[38;2;110;110;130m│\x1b[39m '
      + (auto ? on(a, '199;125;255') : dim(a)) + ' \x1b[0m';                 // neon violet
    // No hover tooltip exists for the status line (docs: statusline, "Links": OSC 8 only, Cmd/Ctrl+click). The
    // instance names a page that explains the modes and how to switch (`statusline_labels.help`: a project path or
    // a URL); it gets its own ⓘ link next to the pair.
    // a file URL through pathToFileURL: 'file://' + a Windows path carried backslashes (CI on Windows, 2026-10-29)
    const help = labels.help && (/^[a-z]+:\/\//.test(labels.help) ? labels.help
      : require('url').pathToFileURL(path.resolve(dir, labels.help)).href);
    return help ? `${pair} \x1b]8;;${help}\x07\x1b[1;38;2;140;200;255mⓘ\x1b[0m\x1b]8;;\x07` : pair;
  } catch { return null; }
}

let raw = '';
process.stdin.on('data', c => raw += c);
process.stdin.on('end', () => {
  let d = {};
  try { d = JSON.parse(raw); } catch {}

  const model = d.model?.display_name || '?';
  const parts = [`\x1b[36m${model}\x1b[0m`];

  const fmtReset = (epoch) => {
    if (!epoch) return '';
    let s = Math.max(0, epoch - Math.floor(Date.now() / 1000));
    const dDays = Math.floor(s / 86400); s %= 86400;
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    if (dDays > 0) return `${dDays}d ${h}h`;
    if (h > 0) return `${h}h ${m}m`;
    return `${m}m`;
  };

  const color = (rem) => rem <= 10 ? '\x1b[31m' : rem <= 30 ? '\x1b[33m' : '\x1b[32m';

  const win = (label, w) => {
    if (!w || w.used_percentage == null) return;
    const rem = Math.max(0, 100 - w.used_percentage);
    parts.push(`${label}: ${color(rem)}${rem.toFixed(0)}% left\x1b[0m (reset ${fmtReset(w.resets_at)})`);
  };

  win('5h', d.rate_limits?.five_hour);
  win('7d', d.rate_limits?.seven_day);

  let ctx = d.context_window?.used_percentage;
  // the window the percentage counts against, beside it (operator 2026-12-18, translated: show the current maximum
  // context instead of the warning, so it is clear what the percentage refers to). Measured 2026-12-18: with an
  // autoCompactWindow in modelSettings the percentage is of THAT window while context_window_size still names the
  // model's (409,615 tokens = 77 %, size 1000000, window 533000) - so the setting is read, the model's size follows
  // in parentheses when it differs. The fixed 50 % warning (2026-12-12) read 266k as high once the window was 533k.
  const modelWin = d.context_window?.context_window_size;
  let compactWin = 0, plainWin = 0;   // a model's own entry before the plain setting for every model
  for (const f of [path.join(os.homedir(), '.claude', 'settings.json'), ...(d.workspace?.project_dir ? ['settings.json', 'settings.local.json']
    .map((n) => path.join(d.workspace.project_dir, '.claude', n)) : [])]) {
    try {
      const c = JSON.parse(fs.readFileSync(f, 'utf8')), w = c.modelSettings?.[d.model?.id]?.autoCompactWindow;
      if (w > 0) compactWin = w;
      if (c.autoCompactWindow > 0) plainWin = c.autoCompactWindow;
    } catch {} // CHECK-OK: a missing or unreadable settings file names no window, the percentage still shows
  }
  compactWin = compactWin || plainWin;
  // the percentage is computed against the window named beside it, never taken over: a model without its own
  // autoCompactWindow entry gets a harness default no field names (measured 2026-12-21, Opus 5.6: 427k tokens read
  // used_percentage 100 with context_window_size 1000000, so the line said "100% of 1M" where 42% was true)
  const u = d.context_window?.current_usage;
  const tokens = u ? (u.input_tokens || 0) + (u.cache_creation_input_tokens || 0) + (u.cache_read_input_tokens || 0) : 0;
  const win0 = compactWin > 0 ? (modelWin > 0 ? Math.min(compactWin, modelWin) : compactWin) : modelWin;
  if (tokens > 0 && win0 > 0) ctx = Math.min(100, tokens / win0 * 100);
  const fmtTok = (n) => n >= 1e6 ? `${+(n / 1e6).toFixed(1)}M` : `${Math.round(n / 1e3)}k`;
  const of = win0 > 0 ? ` of ${fmtTok(win0)}` + (modelWin > 0 && modelWin !== win0 ? ` (model ${fmtTok(modelWin)})` : '') : '';
  if (ctx != null) parts.push(`Ctx ${Math.floor(ctx)}%${of}`);

  // the mode tile stands apart: two spaces before it, not the field separator
  const mode = runMode(d), kind = sessionKind(d);
  process.stdout.write(parts.join(' \x1b[90m|\x1b[0m ') + (mode ? '  ' + mode : '') + (kind ? '  ' + kind : ''));
});
