/**
 * ensure-link.cjs — the ONE installer of a suite plugin's npm deps and the ONE writer of its mcp/node_modules link.
 *
 * CORE TEMPLATE (templates/suite/hooks/): copied unchanged next to ensure-deps.cjs. Two callers:
 *  1. the MCP server start, as a preload: `node --require ${CLAUDE_PLUGIN_ROOT}/hooks/ensure-link.cjs
 *     ${CLAUDE_PLUGIN_ROOT}/mcp/src/index.ts` — deps and link exist before the ESM resolver runs;
 *  2. ensure-deps.cjs (SessionStart), which reads `deps` and `result` and only reports.
 * Both run the same code at load time, so whichever starts first installs and the other waits for it.
 *
 * Why the preload links: `claude plugin update` writes a fresh cache dir WITHOUT the link; the next
 * session's MCP connect ran before the SessionStart hook recreated it, failed, and the harness cached the
 * failure ("Skipping connection (recent failure cached ...)") — measured 2026-11-13 on the Windows instance
 * (grandma3-next 1.2.0). CLAUDE_PLUGIN_ROOT and CLAUDE_PLUGIN_DATA are both in the MCP server's environment
 * (measured 2026-11-25, Claude Code 2.1.332, Windows, probe plugin).
 * Why the preload installs: on the first start after an install or an update that changed mcp/package.json or
 * its lock, the harness starts the server CONCURRENTLY with the SessionStart hook — measured 2026-12-08 on the
 * macOS instance: the server started at 07:23:10Z and died with ERR_MODULE_NOT_FOUND @modelcontextprotocol/sdk,
 * the hook wrote node_modules at 07:23:12Z, the server stayed gone until /mcp. A stale stamp with an old tree
 * on disk is the same race: the server imported the old tree, or a half one while `npm ci` rebuilt it.
 *
 * One install at a time: an atomic lock dir (mkdir) in CLAUDE_PLUGIN_DATA; a lock older than STALE_MS (its holder
 * was killed) is broken. The stamp (package.json + lock content) is written before the lock is released, so a
 * reader that sees a current stamp sees a finished tree.
 *
 * As a preload it must stay silent and never exit: stdout is the server's MCP stdio channel. npm's output is
 * piped and dropped here; ensure-deps.cjs prints the verdict.
 */
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

const NPM_TIMEOUT_MS = 110_000; // inside the SessionStart hook's 120 s (hooks.json)
const WAIT_MS = NPM_TIMEOUT_MS + 5_000; // the longest one starter waits for another one's install
const STALE_MS = NPM_TIMEOUT_MS + 30_000; // a lock this old outlived any install: its holder is gone
const sleep = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

// Returns "no-plugin" | "no-package" | "current" | "installed" | "installed-by-other" | "failed: <reason>".
// Never throws, never prints.
function ensureDeps() {
  const root = process.env.CLAUDE_PLUGIN_ROOT;
  const data = process.env.CLAUDE_PLUGIN_DATA;
  if (!root || !data) return "no-plugin"; // dev checkout — nothing to do
  try {
    const pkgSrc = path.join(root, "mcp", "package.json");
    if (!fs.existsSync(pkgSrc)) return "no-package";
    // The lockfile ships with the plugin and must travel WITH the manifest. Until 2026-08-04 only package.json
    // was copied, so npm resolved the ranges fresh on every install and the pinned tree was silently discarded —
    // measured on a Windows brain: lock pins @modelcontextprotocol/sdk 1.29.0, installed was 1.30.0.
    const lockSrc = path.join(root, "mcp", "package-lock.json");
    const hasLock = fs.existsSync(lockSrc);
    // The stamp covers manifest AND lock: a lock-only change (the usual security bump) has to trigger a
    // reinstall, otherwise the pin exists on disk and never reaches node_modules.
    const want = fs.readFileSync(pkgSrc, "utf8") + (hasLock ? fs.readFileSync(lockSrc, "utf8") : "");
    const stamp = path.join(data, "package.json.installed");
    const current = () => {
      try { return fs.readFileSync(stamp, "utf8") === want && fs.existsSync(path.join(data, "node_modules")); }
      catch (_) { return false; }
    };
    if (current()) return "current";

    fs.mkdirSync(data, { recursive: true });
    const lock = path.join(data, ".install.lock");
    const end = Date.now() + WAIT_MS;
    let waited = false;
    for (;;) {
      let mine = false;
      try { fs.mkdirSync(lock); mine = true; } catch (e) { if (e.code !== "EEXIST") throw e; }
      if (mine) {
        try {
          if (current()) return "installed-by-other"; // the holder before us finished between our checks
          fs.copyFileSync(pkgSrc, path.join(data, "package.json"));
          if (hasLock) fs.copyFileSync(lockSrc, path.join(data, "package-lock.json"));
          // Windows has no file literally named `npm` — only npm.cmd/npm.ps1. execFileSync spawns via
          // CreateProcess without PATHEXT resolution, so plain "npm" is ENOENT (measured, B3 of the Windows
          // onboarding run). And node refuses to spawn a .cmd without a shell (CVE-2024-27980), so on win32 both
          // the name AND shell change.
          const isWin = process.platform === "win32";
          // `npm ci` when a lock is present: it installs the pinned tree exactly and fails instead of silently
          // resolving something newer. Without a lock there is nothing to be exact about, so `install` stays the
          // fallback.
          //
          // --ignore-scripts is the actual hardening: this runs UNATTENDED at SessionStart and at the server
          // start. Without it every install/postinstall in the whole tree executes with the user's rights before
          // anyone has looked at what was pulled — the 2026 npm attack class (Shai-Hulud and the SAP-CAP
          // compromise both shipped their payload in lifecycle scripts). Measured on this tree: no installed
          // package declares install/postinstall today, so nothing legitimate is lost by refusing them.
          //
          // --no-audit was dropped: it switched off npm's vulnerability check on every unattended reinstall. It
          // costs one registry roundtrip and buys the only warning anyone would ever see here.
          const args = hasLock
            ? ["ci", "--omit=dev", "--ignore-scripts", "--no-fund"]
            : ["install", "--omit=dev", "--ignore-scripts", "--no-fund"];
          fs.rmSync(stamp, { force: true }); // a killed install must not leave a stamp that calls it current
          execFileSync(isWin ? "npm.cmd" : "npm", args, {
            cwd: data,
            stdio: "pipe", // never the preload's stdout (MCP stdio)
            timeout: NPM_TIMEOUT_MS,
            shell: isWin,
          });
          fs.writeFileSync(stamp, want);
          return waited ? "installed-by-other" : "installed";
        } finally {
          try { fs.rmdirSync(lock); } catch (_) { /* gone already */ }
        }
      }
      // Someone else installs. Their lock outlived any install: it is left from a killed run — break it.
      try {
        if (Date.now() - fs.statSync(lock).mtimeMs > STALE_MS) { fs.rmdirSync(lock); continue; }
      } catch (_) { continue; } // released between mkdir and stat: try again at once
      if (Date.now() > end) return "failed: waited too long for another install (lock " + lock + ")";
      waited = true;
      sleep(200);
      if (current()) return "installed-by-other";
    }
  } catch (e) {
    return `failed: ${String((e && e.stderr && String(e.stderr).trim()) || e).slice(0, 200)}`;
  }
}

// Returns "present" | "made" | "no-deps" | "no-plugin" | "failed: <reason>". Never throws, never prints.
function ensureLink() {
  const root = process.env.CLAUDE_PLUGIN_ROOT;
  const data = process.env.CLAUDE_PLUGIN_DATA;
  if (!root || !data) return "no-plugin"; // dev checkout — nothing to do
  const linkPath = path.join(root, "mcp", "node_modules");
  const target = path.join(data, "node_modules");
  if (!fs.existsSync(target)) return "no-deps"; // the install failed or never ran
  try {
    const st = fs.lstatSync(linkPath);
    if (st.isSymbolicLink() || st.isDirectory()) return "present"; // link or real dir
  } catch (_) { /* missing — create below */ }
  try {
    // Windows: junction (no elevated rights needed).
    fs.symlinkSync(target, linkPath, process.platform === "win32" ? "junction" : "dir");
    return "made";
  } catch (e) {
    // The preload and the SessionStart hook can link at the same instant; the loser gets EEXIST although the
    // link is there (macOS review of agent-brain#667, 2026-11-25). Re-read before calling it a failure.
    try { fs.lstatSync(linkPath); return "present"; } catch (_) { /* really missing */ }
    return `failed: ${String(e).slice(0, 100)}`;
  }
}

const deps = ensureDeps();
const result = ensureLink();
module.exports = { ensureDeps, ensureLink, deps, result };
