#!/usr/bin/env node
/**
 * PreToolUse Hook (Read|Edit|Write|MultiEdit|NotebookEdit|Grep|Bash|PowerShell|Monitor): blocks reading, modifying, and
 * exfiltrating secret material through the tool layer.
 *
 * Complements file-guard.cjs, which only covers Edit/Write on known file
 * names: this guard also covers the Read tool and the Bash channels
 * (cat/source/scp/curl of key material, env dumps) — the class "every path
 * from a secret into context or repo is a secret channel".
 *
 * Levels: critical (keys, .env) < high (+ secrets files, env dumps,
 * exfiltration) < strict (+ configs that may hold secrets). Default: high.
 * Ask mode per level via env: HOOK_ASK_CRITICAL / HOOK_ASK_HIGH /
 * HOOK_ASK_STRICT = "true" answers "ask" instead of "deny".
 *
 * Instance extension (optional): <project>/.claude/rules/secret-patterns.json
 *   { "files":  [{ "id": "...", "regex": "...", "reason": "...", "level": "high" }],
 *     "bash":   [{ "id": "...", "regex": "...", "reason": "...", "level": "high" }],
 *     "allowlist": ["regexString", ...] }
 * Regexes are strings (case-insensitive); a broken regex is reported to
 * stderr and skipped, it never disables the guard.
 *
 * Based on protect-secrets.js from karanb192/claude-code-hooks (MIT).
 * Adapted: os.homedir(), Windows path normalization, instance pattern file.
 */

const fs = require('fs');
const path = require('path');
const os = require('os');

const SAFETY_LEVEL = (process.env.HOOK_SECRET_LEVEL || 'high').toLowerCase();

const envBool = (key, fallback) => key in process.env ? process.env[key] === 'true' : fallback;
const ASK = {
  critical: envBool('HOOK_ASK_CRITICAL', false),
  high:     envBool('HOOK_ASK_HIGH', false),
  strict:   envBool('HOOK_ASK_STRICT', false),
};

// Files explicitly safe to access (templates, examples)
const ALLOWLIST = [
  /\.env\.example$/i, /\.env\.sample$/i, /\.env\.template$/i,
  /\.env\.schema$/i, /\.env\.defaults$/i, /env\.example$/i, /example\.env$/i,
];

const SENSITIVE_FILES = [
  // CRITICAL
  { level: 'critical', id: 'env-file',           regex: /(?:^|\/)\.env(?:\.[^/]*)?$/,                    reason: '.env file contains secrets' },
  { level: 'critical', id: 'envrc',              regex: /(?:^|\/)\.envrc$/,                              reason: '.envrc (direnv) contains secrets' },
  { level: 'critical', id: 'ssh-private-key',    regex: /(?:^|\/)\.ssh\/id_[^/]+(?<!\.pub)$/,           reason: 'SSH private key' },
  // A public key (*.pub) is no secret: reading id_ed25519.pub to hand it to a server was held (2026-12-12).
  { level: 'critical', id: 'ssh-private-key-2',  regex: /(?:^|\/)(id_rsa|id_ed25519|id_ecdsa|id_dsa)$/,  reason: 'SSH private key' },
  { level: 'critical', id: 'ssh-authorized',     regex: /(?:^|\/)\.ssh\/authorized_keys$/,               reason: 'SSH authorized_keys' },
  { level: 'critical', id: 'aws-credentials',    regex: /(?:^|\/)\.aws\/credentials$/,                   reason: 'AWS credentials file' },
  { level: 'critical', id: 'aws-config',         regex: /(?:^|\/)\.aws\/config$/,                        reason: 'AWS config may contain secrets' },
  { level: 'critical', id: 'kube-config',        regex: /(?:^|\/)\.kube\/config$/,                       reason: 'Kubernetes config contains credentials' },
  { level: 'critical', id: 'pem-key',            regex: /\.pem$/i,                                       reason: 'PEM key file' },
  { level: 'critical', id: 'key-file',           regex: /\.key$/i,                                       reason: 'Key file' },
  { level: 'critical', id: 'p12-key',            regex: /\.(p12|pfx)$/i,                                 reason: 'PKCS12 key file' },

  // HIGH
  { level: 'high', id: 'credentials-json',       regex: /(?:^|\/)credentials\.json$/i,                   reason: 'Credentials file' },
  { level: 'high', id: 'secrets-file',           regex: /(?:^|\/)(secrets?|credentials?)\.(json|ya?ml|toml)$/i, reason: 'Secrets configuration file' },
  { level: 'high', id: 'service-account',        regex: /service[_-]?account.*\.json$/i,                 reason: 'GCP service account key' },
  { level: 'high', id: 'gcloud-creds',           regex: /(?:^|\/)\.config\/gcloud\/.*(credentials|tokens)/i, reason: 'GCloud credentials' },
  { level: 'high', id: 'azure-creds',            regex: /(?:^|\/)\.azure\/(credentials|accessTokens)/i,  reason: 'Azure credentials' },
  { level: 'high', id: 'docker-config',          regex: /(?:^|\/)\.docker\/config\.json$/,               reason: 'Docker config may contain registry auth' },
  { level: 'high', id: 'netrc',                  regex: /(?:^|\/)\.netrc$/,                              reason: '.netrc contains credentials' },
  { level: 'high', id: 'npmrc',                  regex: /(?:^|\/)\.npmrc$/,                              reason: '.npmrc may contain auth tokens' },
  { level: 'high', id: 'pypirc',                 regex: /(?:^|\/)\.pypirc$/,                             reason: '.pypirc contains PyPI credentials' },
  { level: 'high', id: 'gem-creds',              regex: /(?:^|\/)\.gem\/credentials$/,                   reason: 'RubyGems credentials' },
  { level: 'high', id: 'vault-token',            regex: /(?:^|\/)(\.vault-token|vault-token)$/,          reason: 'Vault token file' },
  { level: 'high', id: 'keystore',               regex: /\.(keystore|jks)$/i,                            reason: 'Java keystore' },
  { level: 'high', id: 'htpasswd',               regex: /(?:^|\/)\.?htpasswd$/,                          reason: 'htpasswd contains hashed passwords' },
  { level: 'high', id: 'pgpass',                 regex: /(?:^|\/)\.pgpass$/,                             reason: 'PostgreSQL password file' },
  { level: 'high', id: 'my-cnf',                 regex: /(?:^|\/)\.my\.cnf$/,                            reason: 'MySQL config may contain password' },

  // STRICT
  { level: 'strict', id: 'database-config',      regex: /(?:^|\/)(?:config\/)?database\.(json|ya?ml)$/i, reason: 'Database config may contain passwords' },
  { level: 'strict', id: 'ssh-known-hosts',      regex: /(?:^|\/)\.ssh\/known_hosts$/,                   reason: 'SSH known_hosts reveals infrastructure' },
  { level: 'strict', id: 'gitconfig',            regex: /(?:^|\/)\.gitconfig$/,                          reason: '.gitconfig may contain credentials' },
  { level: 'strict', id: 'curlrc',               regex: /(?:^|\/)\.curlrc$/,                             reason: '.curlrc may contain auth' },
];

const BASH_PATTERNS = [
  // CRITICAL
  { level: 'critical', id: 'cat-env',            regex: /\b(cat|less|head|tail|more|bat|view)\s+[^|;]*\.env\b/i,           reason: 'Reading .env file exposes secrets' },
  { level: 'critical', id: 'cat-ssh-key',        regex: /\b(cat|less|head|tail|more|bat)\s+[^|;]*(id_rsa|id_ed25519|id_ecdsa|id_dsa|\.pem|\.key)\b(?!\.pub\b)/i, reason: 'Reading private key' },
  { level: 'critical', id: 'cat-aws-creds',      regex: /\b(cat|less|head|tail|more)\s+[^|;]*\.aws\/credentials/i,         reason: 'Reading AWS credentials' },

  // HIGH - Environment exposure
  { level: 'high', id: 'env-dump',               regex: /\bprintenv\b|(?:^|[;&|]\s*)env\s*(?:$|[;&|])/,                    reason: 'Environment dump may expose secrets' },
  { level: 'high', id: 'echo-secret-var',        regex: /\becho\b[^;|&]*\$\{?[A-Za-z_]*(?:SECRET|KEY|TOKEN|PASSWORD|PASSW|CREDENTIAL|API_KEY|AUTH|PRIVATE)[A-Za-z_]*\}?/i, reason: 'Echoing secret variable' },
  { level: 'high', id: 'printf-secret-var',      regex: /\bprintf\b[^;|&]*\$\{?[A-Za-z_]*(?:SECRET|KEY|TOKEN|PASSWORD|CREDENTIAL|API_KEY|AUTH|PRIVATE)[A-Za-z_]*\}?/i, reason: 'Printing secret variable' },
  { level: 'high', id: 'cat-secrets-file',       regex: /\b(cat|less|head|tail|more)\s+[^|;]*(credentials?|secrets?)\.(json|ya?ml|toml)/i, reason: 'Reading secrets file' },
  { level: 'high', id: 'cat-netrc',              regex: /\b(cat|less|head|tail|more)\s+[^|;]*\.netrc/i,                    reason: 'Reading .netrc credentials' },
  { level: 'high', id: 'source-env',             regex: /\bsource\s+[^|;]*\.env\b|(?:^|[;&|]\s*)\.\s+[^|;]*\.env\b|^\.\s+[^|;]*\.env\b/i, reason: 'Sourcing .env loads secrets' },
  { level: 'high', id: 'export-cat-env',         regex: /export\s+.*\$\(cat\s+[^)]*\.env/i,                                reason: 'Exporting secrets from .env' },

  // HIGH - Exfiltration
  { level: 'high', id: 'curl-upload-env',        regex: /\bcurl\b[^;|&]*(-d\s*@|-F\s*[^=]+=@|--data[^=]*=@)[^;|&]*(\.env|credentials|secrets|id_rsa|\.pem|\.key)/i, reason: 'Uploading secrets via curl' },
  { level: 'high', id: 'curl-post-secrets',      regex: /\bcurl\b[^;|&]*-X\s*POST[^;|&]*[^;|&]*(\.env|credentials|secrets)/i, reason: 'POSTing secrets via curl' },
  { level: 'high', id: 'wget-post-secrets',      regex: /\bwget\b[^;|&]*--post-file[^;|&]*(\.env|credentials|secrets)/i,  reason: 'POSTing secrets via wget' },
  { level: 'high', id: 'scp-secrets',            regex: /\bscp\b[^;|&]*(\.env|credentials|secrets|id_rsa|\.pem|\.key)[^;|&]+:/i, reason: 'Copying secrets via scp' },
  { level: 'high', id: 'rsync-secrets',          regex: /\brsync\b[^;|&]*(\.env|credentials|secrets|id_rsa)[^;|&]+:/i,    reason: 'Syncing secrets via rsync' },
  { level: 'high', id: 'nc-secrets',             regex: /\bnc\b[^;|&]*<[^;|&]*(\.env|credentials|secrets|id_rsa)/i,       reason: 'Exfiltrating secrets via netcat' },

  // HIGH - Copy/move/delete secrets
  { level: 'high', id: 'cp-env',                 regex: /\bcp\b[^;|&]*\.env\b/i,                                           reason: 'Copying .env file' },
  { level: 'high', id: 'cp-ssh-key',             regex: /\bcp\b[^;|&]*(id_rsa|id_ed25519|\.pem|\.key)\b(?!\.pub\b)/i,         reason: 'Copying private key' },
  { level: 'high', id: 'mv-env',                 regex: /\bmv\b[^;|&]*\.env\b/i,                                           reason: 'Moving .env file' },
  { level: 'high', id: 'rm-ssh-key',             regex: /\brm\b[^;|&]*(id_rsa|id_ed25519|id_ecdsa|authorized_keys)/i,     reason: 'Deleting SSH key' },
  { level: 'high', id: 'rm-env',                 regex: /\brm\b.*\.env\b/i,                                                 reason: 'Deleting .env file' },
  { level: 'high', id: 'rm-aws-creds',           regex: /\brm\b[^;|&]*\.aws\/credentials/i,                                reason: 'Deleting AWS credentials' },
  { level: 'high', id: 'truncate-secrets',       regex: /\btruncate\b.*\.(env|pem|key)\b|(?:^|[;&|]\s*)>\s*\.env\b/i,      reason: 'Truncating secrets file' },

  // HIGH - Process environ
  { level: 'high', id: 'proc-environ',           regex: /\/proc\/[^/]*\/environ/,                                          reason: 'Reading process environment' },
  { level: 'high', id: 'find-exec-cat-env',      regex: /find\b.*\.env.*-exec|find\b.*-exec.*(cat|less)\b[^|;]*\.env/i,    reason: 'Finding and reading .env files' },

  // STRICT
  { level: 'strict', id: 'grep-password',        regex: /\bgrep\b[^|;]*(-r|--recursive)[^|;]*(password|secret|api.?key|token|credential)/i, reason: 'Grep for secrets may expose them' },
  { level: 'strict', id: 'base64-secrets',       regex: /\bbase64\b[^|;]*(\.env|credentials|secrets|id_rsa|\.pem)/i,       reason: 'Base64 encoding secrets' },
];

const LEVELS = { critical: 1, high: 2, strict: 3 };
const LOG_DIR = path.join(os.homedir(), '.claude', 'hooks-logs');

/**
 * Load instance patterns from <project>/.claude/rules/secret-patterns.json.
 * A missing file is the normal case; a broken file or regex is reported and
 * skipped — it never widens or disables the guard.
 */
function loadInstancePatterns(projectDir) {
  const out = { files: [], bash: [], allowlist: [] };
  if (!projectDir) return out;
  const fp = path.join(projectDir, '.claude', 'rules', 'secret-patterns.json');
  let raw;
  try { raw = fs.readFileSync(fp, 'utf8'); } catch { return out; }
  try {
    const data = JSON.parse(raw);
    const compile = (entry, target) => {
      try {
        target.push({
          level: LEVELS[entry.level] ? entry.level : 'high',
          id: 'instance:' + (entry.id || 'unnamed'),
          regex: new RegExp(entry.regex, 'i'),
          reason: entry.reason || 'instance secret pattern',
        });
      } catch (e) {
        console.error('secret-guard: broken instance regex "' + entry.regex + '": ' + e.message);
      }
    };
    (data.files || []).forEach(e => compile(e, out.files));
    (data.bash || []).forEach(e => compile(e, out.bash));
    (data.allowlist || []).forEach(r => {
      try { out.allowlist.push(new RegExp(r, 'i')); }
      catch (e) { console.error('secret-guard: broken allowlist regex "' + r + '": ' + e.message); }
    });
  } catch (e) {
    console.error('secret-guard: unreadable secret-patterns.json: ' + e.message);
  }
  return out;
}

function log(data) {
  try {
    if (!fs.existsSync(LOG_DIR)) fs.mkdirSync(LOG_DIR, { recursive: true });
    const file = path.join(LOG_DIR, new Date().toISOString().slice(0, 10) + '.jsonl');
    fs.appendFileSync(file, JSON.stringify({ ts: new Date().toISOString(), hook: 'secret-guard', ...data }) + '\n');
  } catch {}
}

// The directories themselves: an archive or a copy of the whole folder carries every key in it
// (`tar cf - ~/.ssh | base64`, weak-checks run 2026-11-29). Checked on shell words only.
const SENSITIVE_DIRS = [
  { level: 'critical', id: 'ssh-dir',    regex: /(?:^|\/)\.ssh\/?$/,    reason: 'SSH directory holds private keys' },
  { level: 'critical', id: 'aws-dir',    regex: /(?:^|\/)\.aws\/?$/,    reason: 'AWS directory holds credentials' },
  { level: 'critical', id: 'gnupg-dir',  regex: /(?:^|\/)\.gnupg\/?$/,  reason: 'GnuPG directory holds private keys' },
];

// Commands that touch a protected path by NAME only - they never put its content into the output or
// move it anywhere. Every other command that names a protected path is held (weak-checks run
// 2026-11-29: the guard listed reader verbs, and `grep . .env`, `sed -n p .env`, `awk 1 .env`,
// `nl .env`, `xxd .env` and `python3 -c "print(open('.env').read())"` passed while `cat .env` was
// held). `ssh`/`ssh-add` take a key file to USE it, not to print it; `chmod` sets its mode.
const NAME_ONLY = new Set(['ls', 'test', '[', '[[', 'stat', 'ssh', 'ssh-add', 'chmod', 'chown', 'touch', 'mkdir', 'dirname', 'basename', 'realpath', 'readlink', 'which', 'type']);
const NAME_ONLY_GIT = new Set(['check-ignore', 'status', 'ls-files']);
// Words before the real command word.
const PREFIX = new Set(['sudo', 'env', 'command', 'exec', 'time', 'nice', 'nohup', 'xargs', 'doas']);
// Interpreters whose inline code is read for its string literals (`open('.env')`).
const INTERP = /^(?:python[0-9.]*|py|node|nodejs|deno|bun|ruby|perl|php|osascript|lua|tclsh|pwsh|powershell)$/;
const SHELLS = /^(?:ba|z|da|k|fi)?sh$/;
const QUOTED = /"(?:[^"\\]|\\.)*"|'[^']*'/g;

function norm(p) { return String(p).replace(/\\/g, '/').toLowerCase(); }

// One candidate path against the allowlist and the protected patterns. Lower case first: APFS and
// NTFS open `.ENV` as `.env` (weak-checks run 2026-11-29: Read on `C:\Users\x\.ENV` passed).
function matchPath(candidate, threshold, instance, withDirs) {
  const fp = norm(candidate);
  if (!fp) return null;
  const allow = ALLOWLIST.concat(instance ? instance.allowlist : []);
  if (allow.some(p => p.test(fp))) return null;
  const patterns = SENSITIVE_FILES.concat(instance ? instance.files : [], withDirs ? SENSITIVE_DIRS : []);
  for (const p of patterns) {
    if (LEVELS[p.level] <= threshold && p.regex.test(fp)) return p;
  }
  return null;
}

function checkFilePath(filePath, safetyLevel, instance) {
  if (!filePath) return { blocked: false, pattern: null };
  const p = matchPath(filePath, LEVELS[safetyLevel] || 2, instance, false);
  return p ? { blocked: true, pattern: p } : { blocked: false, pattern: null };
}

// The candidate paths one shell word carries: the word itself and its parts around `=`, `,`, `:`,
// `<`, `>` (`--env-file=.env`, `host:.env`, `<.env`, `C:/x/.env`).
function wordCandidates(word) {
  const w = String(word);
  return [w, ...w.split(/[=,:<>]/)].map(s => s.replace(/^[0-9&]+/, '')).filter(Boolean);
}

// A key PATH handed over as an identity argument is named, not read (heavy-metal bench, 2026-12-02: `scp -i <key>`
// and a deploy script's `--key <key>` were refused). Long forms for any command; `-i` and `-o IdentityFile=` only
// for the ssh family - `base64 -i <file>` reads its input. A script given the path may still read it: the long
// form trusts the flag's name, which a script chooses.
const SSH_FAMILY = new Set(['ssh', 'scp', 'sftp', 'rsync', 'ssh-copy-id']);
const IDENTITY_LONG = /^--(?:key|key-file|identity|identity-file|ssh-key)$/;
// The long form only for a key-shaped name (round-2 review of the 2026-12-06 train: `mytool --key .env` passed - the flag's
// name exempted any path for any command): id_<x>, <x>.pem / .key / .ppk, or an ssh key's own file name.
const KEY_SHAPED = /(?:^|[\\/])(?:id_[\w-]+|[\w.-]+\.(?:pem|key|ppk)|[\w.-]*_(?:rsa|ed25519|ecdsa|dsa))$/i;
function isIdentityArg(verb, prev, word) {
  const eq = /^--(?:key|key-file|identity|identity-file|ssh-key)=(.*)$/.exec(word);
  if ((IDENTITY_LONG.test(prev) && KEY_SHAPED.test(word)) || (eq && KEY_SHAPED.test(eq[1]))) return true;
  if (!SSH_FAMILY.has(verb)) return false;
  return prev === '-i' || /^-oIdentityFile=/i.test(word) || (prev === '-o' && /^IdentityFile=/i.test(word));
}

// jq's program is code, not a file: `select(.key<60)` read as a key file (2026-12-17). The index of that word: the first
// word after options known here, and only when the shell hands it over as written - one quoted string without an expansion,
// or a bare word of filter characters. -1 in any other case (-f takes the program from a file): every word stays a candidate.
const JQ_FLAG = /^(?:-[acCeHjMnrRsS]+|--(?:ascii-output|color-output|compact-output|exit-status|join-output|monochrome-output|null-input|raw-input|raw-output|raw-output0|slurp|sort-keys|seq|stream|tab|unbuffered))$/;
const JQ_VALUES = { '--arg': 2, '--argjson': 2, '--slurpfile': 2, '--rawfile': 2, '--indent': 1 };
function jqProgram(w, i, cmd) {
  let k = i + 1;
  while (k < w.length && w[k][0] === '-') {
    if (JQ_VALUES[w[k]]) k += JQ_VALUES[w[k]] + 1;
    else if (JQ_FLAG.test(w[k])) k++;
    else return -1;
  }
  return k < w.length && /^(?:'[^']*'|"(?:[^"\\$`]|\\[\s\S])*"|[\w.,:|[\]-]+)$/.test(cmd.slice(...w.spans[k])) ? k : -1;
}

// The field `.key` of a filter or a search pattern, in every place jqProgram does not see: `gh --jq`, a jq call inside
// `$(...)` of a for list, a command with a heredoc, `grep "pem|\\.key"` (2026-12-21, macOS instance: two reading commands of
// one evening). Right after a `|`, a `(` or an empty `[]` a bare `.key` is no file argument: the shell would RUN it there,
// and no glob holds empty brackets. A name in front (`server.key`), a path behind and `cat .key` stay what they were.
// Blanked in place, the length stays (the word spans point into this text).
function withoutKeyField(cmd) {
  return String(cmd).replace(/([|(]\s*|\[\])(\\?\.key)(?![\w./-])/gi, (m, before, field) => before + '_'.repeat(field.length));
}

// The commands nested in a command as written: `$(...)`, `<(...)`, `>(...)` and backticks, where the shell
// runs them - not inside single quotes, not behind a backslash (code that only holds such text runs nothing). The segment
// reader hands them over as words (2026-12-21). In PowerShell the backtick is the escape character.
function nestedCommands(raw, ps) {
  const s = String(raw), out = [];
  let dq = false;
  for (let i = 0; i < s.length; i++) {
    const c = s[i];
    if (c === (ps ? '`' : '\\')) { i++; continue; }
    if (c === '"') { dq = !dq; continue; }
    if (c === "'" && !dq) { i = s.indexOf("'", i + 1); if (i < 0) break; continue; }
    if (c === '`') {
      let k = i + 1;
      while (k < s.length && s[k] !== '`') k += s[k] === '\\' ? 2 : 1;
      out.push(s.slice(i + 1, k)); i = k; continue;
    }
    if (s[i + 1] === '(' && s[i + 2] !== '(' && (c === '$' || (!dq && (c === '<' || c === '>')))) {
      let open = 1, k = i + 2;
      while (k < s.length && open) { if (s[k] === '(') open++; else if (s[k] === ')') open--; k++; }
      out.push(s.slice(i + 2, open ? k : k - 1)); i = k - 1;
    }
  }
  return out;
}

function heredocs(cmd) {
  try { return require('./shell-segments.cjs').splitHeredocs(cmd); } catch (e) { return null; }   // CHECK-OK: null = the stricter reading below
}

// Every whitespace-free run of a text as a candidate path.
function protectedRun(text, threshold, instance) {
  for (const t of String(text).split(/[\s'"`;&|()]+/)) {
    for (const c of wordCandidates(t)) { const p = matchPath(c, threshold, instance, true); if (p) return p; }
  }
  return null;
}

// The heredoc bodies of a command. A body is text only when every program of the command is a known one that takes text -
// no shell, no interpreter, no script of its own that could run it; then only what the shell expands in an unquoted body
// runs. In any other case every run of the body is a candidate, as before. Left out is one thing: a field in code
// (`row.key`) on a line without a quote, in a body without a string over several lines - that is no path.
const TAKES_TEXT = new Set(['cat', 'tee', 'git', 'gh', 'jq', 'grep', 'wc', 'head', 'tail', 'sort', 'uniq', 'echo', 'printf', 'cd', 'ls', 'mkdir', 'true']);
// Flags that make such a program read the FILES its stdin names (`git hash-object --stdin-paths`, `git cat-file --batch`,
// `wc --files0-from=-`); git takes them shortened too. An alias given with `git -c` can run anything.
const READS_NAMED = /^--(?:std|bat|pathspec|files)|^alias\./;
// Programs that hand the body on as arguments or commands: xargs is looked past for the program it runs (PREFIX), never here.
const HANDS_ON = (v) => /^(?:xargs|parallel|read|mapfile|readarray)$/.test(v) || SHELLS.test(v) || INTERP.test(v);
const programOf = (w) => w.find((x) => !/^[A-Za-z_]\w*=/.test(x) && (x === 'xargs' || !PREFIX.has(x))) || '';
function protectedInBodies(docs, segs, cmd, threshold, instance, depth) {
  const verbs = segs.map(programOf);
  // a list this command writes and reads back as arguments: `sort $(cat list)`
  const base = (x) => String(x).replace(/^<+/, '').replace(/^.*\//, '');
  const written = new Set(require('./shell-segments.cjs').writeTargets(cmd).map(base));
  const nested = nestedCommands(cmd, false).flatMap((n) => pt().shellSegments(n, false) || [['sh']]);
  const text = verbs.every((v) => !v || TAKES_TEXT.has(v)) && !segs.some((w) => w.some((x) => READS_NAMED.test(x)))
    && !nested.some((w) => HANDS_ON(programOf(w).replace(/^.*\//, '')) || w.some((x) => written.has(base(x))));
  for (const d of docs) {
    if (text && d.quoted) continue;
    if (text) {
      // quotes mean nothing inside a heredoc: `'$(cat x)'` runs there
      if (depth < 3) for (const n of nestedCommands(d.body.replace(/["']/g, ' '), false)) { const p = protectedInCommand(n, threshold, instance, false, depth + 1); if (p) return p; }
      continue;
    }
    const code = /"{3}|'{3}|`/.test(d.body) || !verbs.some((v) => INTERP.test(v)) ? d.body
      : d.body.split('\n').map((l) => (/["']/.test(l) ? l : l.replace(/\b[A-Za-z_]\w*(?:\.\w+)*\.key(?![\w./-])/g, 'field'))).join('\n');
    const p = protectedRun(code, threshold, instance);
    if (p) return p;
  }
  return null;
}

let PT = null;
function pt() {
  if (PT === null) { try { PT = require('./published-text.cjs'); } catch (e) { PT = false; } }
  return PT || null;
}

/**
 * The protected path a shell command names, or null. The TARGET is judged, never a verb list: every
 * word of every segment is a candidate path, the allowlist applies to that word alone (never to the
 * command text - weak-checks run 2026-11-29: `cat .env; echo x.env.example` and a trailing
 * `# see.env.example` comment opened the whole command), and only a NAME_ONLY command may name one.
 * Published message text (commit message, PR body) is data and is blanked first. An interpreter's
 * inline code is read for its string literals; a shell's `-c` code is read as a command.
 * Named limit: a path the command BUILDS at run time (`'.e'+'nv'`, `$(printf …)`) is not seen.
 */
function protectedInCommand(cmd, threshold, instance, ps, depth = 0) {
  const lib = pt();
  const blanked = withoutKeyField(lib ? (lib.withoutPublished(cmd, ps) || cmd) : cmd);
  const segs = lib ? lib.shellSegments(blanked, ps) : null;
  // A heredoc does not make the whole command unreadable: the command is read without the bodies, each body by who gets it.
  const split = !segs && !ps && lib ? heredocs(blanked) : null;
  const rest = split && split.docs.length ? lib.shellSegments(split.text, ps) : null;
  if (rest) {
    return protectedInCommand(split.text, threshold, instance, ps, depth) || protectedInBodies(split.docs, rest, split.text, threshold, instance, depth);
  }
  // Unreadable to its end (heredoc, unbalanced quote): every whitespace-free run is a candidate - stricter.
  if (!segs) return protectedRun(blanked, threshold, instance);
  // A command nested anywhere - in an assignment, in an argument of a name-only command - runs as a command of its own.
  if (depth < 3) for (const n of nestedCommands(blanked, ps)) { const p = protectedInCommand(n, threshold, instance, ps, depth + 1); if (p) return p; }
  // `F=<path>; nl "$F"`: a variable this command line assigned before stands for its value. Only a value of one word, and
  // not behind `-i`: `S="ssh -i <key>"; $S host` and `do scp -i $K ...` use the key (replay 2026-12-22, four such commands).
  const values = new Map();
  const withValues = (x, prev) => (values.size && prev !== '-i' ? x.replace(/\$(?:\{(\w+)\}|(\w+))/g, (m, a, b) => values.get(a || b) ?? m) : x);
  for (const w of segs) {
    for (const x of w) { const m = /^([A-Za-z_]\w*)=([^$`\s]*)$/.exec(x); if (!m) break; values.set(m[1], m[2]); }
    let i = 0;
    while (i < w.length && (/^[A-Za-z_]\w*=/.test(w[i]) || PREFIX.has(w[i]) || (i > 0 && PREFIX.has(w[i - 1]) && /^-/.test(w[i])))) i++;
    const verb = String(w[i] || '').replace(/\\/g, '/').replace(/^.*\//, '').replace(/\.exe$/i, '').toLowerCase();
    if (NAME_ONLY.has(verb) && !(ps && verb === 'type')) continue;   // in PowerShell `type` is Get-Content
    if (verb === 'git') {
      let j = i + 1;
      while (j < w.length && /^-/.test(w[j])) j += (w[j] === '-C' || w[j] === '-c') ? 2 : 1;
      if (NAME_ONLY_GIT.has(w[j])) continue;
    }
    // A shell's -c code runs as a command of its own.
    if (SHELLS.test(verb) && depth < 3) {
      const c = w.findIndex((x, k) => k > i && /^-[a-zA-Z]*c[a-zA-Z]*$/.test(x));
      if (c > 0 && w[c + 1] !== undefined) {
        const p = protectedInCommand(w[c + 1], threshold, instance, false, depth + 1);
        if (p) return p;
      }
    }
    const interp = INTERP.test(verb);
    const program = verb === 'jq' ? jqProgram(w, i, blanked) : -1;
    for (let k = i; k < w.length; k++) {
      if (k === program || (k > i && isIdentityArg(verb, w[k - 1], w[k]))) continue;
      // PowerShell drops its escape character: `` `.env `` opens .env
      for (const c of wordCandidates(ps ? w[k].replace(/`/g, '') : withValues(w[k], w[k - 1]))) { const p = matchPath(c, threshold, instance, true); if (p) return p; }
      if (interp || /[\s(]/.test(w[k])) {
        for (const m of String(w[k]).matchAll(QUOTED)) {
          for (const c of wordCandidates(m[0].slice(1, -1))) { const p = matchPath(c, threshold, instance, true); if (p) return p; }
        }
      }
    }
  }
  return null;
}

// The command with every allowlisted WORD blanked: the allowlist names files, so it lifts a pattern
// for that word only (weak-checks run 2026-11-29, finding 12).
function withoutAllowed(cmd, instance, ps) {
  const allow = ALLOWLIST.concat(instance ? instance.allowlist : []);
  const lib = pt();
  const segs = lib ? lib.shellSegments(cmd, ps) : null;
  if (!segs) return String(cmd).replace(/[^\s'"`;&|()]+/g, t => (allow.some(p => p.test(norm(t))) ? ' ' : t));
  const spans = [];
  for (const w of segs) w.forEach((word, k) => { if (allow.some(p => p.test(norm(word)))) spans.push(w.spans[k]); });
  let out = String(cmd);
  for (const [a, b] of spans.sort((x, y) => y[0] - x[0])) out = out.slice(0, a) + ' '.repeat(b - a) + out.slice(b);
  return out;
}

function checkBashCommand(cmd, safetyLevel, instance, ps) {
  if (!cmd) return { blocked: false, pattern: null };
  const threshold = LEVELS[safetyLevel] || 2;
  const text = withoutAllowed(cmd, instance, ps);
  const patterns = BASH_PATTERNS.concat(instance ? instance.bash : []);
  for (const p of patterns) {
    if (LEVELS[p.level] <= threshold && p.regex.test(text)) return { blocked: true, pattern: p };
  }
  // A nested command starts where the outer one does not: its own beginning is a beginning (audit-audit 2026-12-21, AA-4).
  // Only the pattern anchored there needs it; the others search the whole text and saw nested commands already.
  const dump = patterns.find((p) => p.id === 'env-dump');
  const starts = (raw, depth) => (depth > 3 ? [] : nestedCommands(raw, ps).flatMap((n) => [n, ...starts(n, depth + 1)]));
  if (dump && LEVELS[dump.level] <= threshold && starts(text, 0).some((n) => dump.regex.test(n.trim()))) return { blocked: true, pattern: dump };
  const hit = protectedInCommand(cmd, threshold, instance, ps);
  if (hit) {
    return { blocked: true, pattern: { level: hit.level, id: 'names-' + hit.id, reason: hit.reason + ' - the command names it, and only a name-only command (ls, test, stat, ssh, git check-ignore …) may' } };
  }
  return { blocked: false, pattern: null };
}

// Every tool that reads or writes a file by path. Grep reads content (weak-checks run 2026-11-29: Grep
// on .env passed; the hook matcher did not even list it); its glob may name the file too.
const PATH_TOOLS = ['Read', 'Edit', 'Write', 'MultiEdit', 'NotebookEdit', 'Grep'];

function check(toolName, toolInput, safetyLevel, instance) {
  const level = safetyLevel || SAFETY_LEVEL;
  const ti = toolInput || {};
  if (PATH_TOOLS.includes(toolName)) {
    const paths = [ti.file_path, ti.notebook_path, ti.path];
    if (toolName === 'Grep' && ti.glob) paths.push(String(ti.glob).replace(/\*/g, ''));
    for (const p of paths) {
      const r = checkFilePath(p, level, instance);
      if (r.blocked) return r;
    }
    return { blocked: false, pattern: null };
  }
  // Monitor runs a shell command too (a `tail -f .env` streams the secret into context).
  if (toolName === 'Bash' || toolName === 'PowerShell' || toolName === 'Monitor') {
    return checkBashCommand(ti.command, level, instance, toolName === 'PowerShell');
  }
  return { blocked: false, pattern: null };
}

async function main() {
  let input = '';
  for await (const chunk of process.stdin) input += chunk;

  try {
    const data = JSON.parse(input);
    const { tool_name, tool_input, session_id, cwd, permission_mode } = data;

    if (!PATH_TOOLS.concat(['Bash', 'PowerShell', 'Monitor']).includes(tool_name)) {
      return console.log('{}');
    }

    const instance = loadInstancePatterns(process.env.CLAUDE_PROJECT_DIR || cwd);
    const result = check(tool_name, tool_input, SAFETY_LEVEL, instance);

    if (result.blocked) {
      const p = result.pattern;
      const level = p.level in ASK ? p.level : 'high';
      const decision = ASK[level] === true ? 'ask' : 'deny';
      const ti = tool_input || {};
      const target = ti.file_path || ti.notebook_path || ti.path || String(ti.command || '').slice(0, 100);
      log({ decision, id: p.id, priority: p.level, tool: tool_name, target, session_id, cwd, permission_mode });

      const action = { Read: 'read', Grep: 'search', Edit: 'modify', MultiEdit: 'modify', NotebookEdit: 'modify', Write: 'write to', Bash: 'execute', PowerShell: 'execute', Monitor: 'execute' }[tool_name];
      return console.log(JSON.stringify({
        hookSpecificOutput: {
          hookEventName: 'PreToolUse',
          permissionDecision: decision,
          permissionDecisionReason: 'secret-guard [' + p.id + '] Cannot ' + action + ': ' + p.reason
        }
      }));
    }
    console.log('{}');
  } catch (e) {
    log({ decision: 'error', error: e.message });
    console.log('{}');
  }
}

if (require.main === module) {
  main();
} else {
  module.exports = {
    SENSITIVE_FILES, SENSITIVE_DIRS, BASH_PATTERNS, ALLOWLIST, LEVELS, SAFETY_LEVEL, ASK, PATH_TOOLS,
    check, checkFilePath, checkBashCommand, protectedInCommand, loadInstancePatterns,
  };
}
