#!/usr/bin/env node
// Fixture for the first start after a suite install/update: the harness starts the MCP server CONCURRENTLY with
// the SessionStart hook (measured 2026-12-08 on the macOS instance: the server started at 07:23:10Z and died with
// ERR_MODULE_NOT_FOUND @modelcontextprotocol/sdk, the hook wrote node_modules at 07:23:12Z; the server stayed gone
// until /mcp). The server's preload (templates/suite/hooks/ensure-link.cjs) must not let the server import before
// the deps are installed, whichever of the two starts first, with ONE install at a time.
// A fake `npm` on the PATH stands in for the registry: it records its run, sleeps, and installs a module whose
// value is the version of the package.json it was given - so a stale tree is told apart from a fresh one.
"use strict";
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { spawn } = require("node:child_process");

const TPL = path.join(__dirname, "..", "templates", "suite", "hooks");
let fails = 0, total = 0;
const ok = (cond, what, extra) => {
  total++;
  console.log((cond ? "PASS " : "FAIL ") + what);
  if (!cond) { fails++; if (extra) console.log("     " + String(extra).replace(/\n/g, "\n     ").slice(0, 1200)); }
};
const exists = (p) => { try { fs.lstatSync(p); return true; } catch { return false; } };

const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "ensure-deps-race-"));
const bin = path.join(tmp, "bin");
fs.mkdirSync(bin);
// The fake npm: argv recorded to runs.log (one line per run), "started" marker, a sleep, then the dep installed.
fs.writeFileSync(path.join(bin, "fake-npm.js"), `
const fs = require("fs"), path = require("path");
const cwd = process.cwd();
fs.appendFileSync(path.join(cwd, "..", "runs.log"), process.argv.slice(2).join(" ") + "\\n");
fs.writeFileSync(path.join(cwd, "..", "npm-started"), "1");
Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, Number(process.env.FAKE_NPM_MS || 1500));
if (process.env.FAKE_NPM_FAIL) { process.stderr.write("fake npm failure"); process.exit(1); }
const ver = JSON.parse(fs.readFileSync(path.join(cwd, "package.json"), "utf8")).version;
const dir = path.join(cwd, "node_modules", "dep");
fs.rmSync(path.join(cwd, "node_modules"), { recursive: true, force: true });
fs.mkdirSync(dir, { recursive: true });
fs.writeFileSync(path.join(dir, "package.json"), '{"name":"dep","version":"1.0.0","type":"module","exports":"./index.js"}');
fs.writeFileSync(path.join(dir, "index.js"), "export const v = " + JSON.stringify(ver) + ";\\n");
`);
fs.writeFileSync(path.join(bin, "npm"), `#!/bin/sh\nexec "${process.execPath}" "${path.join(bin, "fake-npm.js")}" "$@"\n`);
fs.chmodSync(path.join(bin, "npm"), 0o755);
fs.writeFileSync(path.join(bin, "npm.cmd"), `@"${process.execPath}" "${path.join(bin, "fake-npm.js")}" %*\r\n`);

let caseNo = 0;
function setup(version, { oldTree } = {}) {
  const base = path.join(tmp, `c${++caseNo}`);
  const root = path.join(base, "cache", "suite", version);
  const data = path.join(base, "data", "suite");
  fs.mkdirSync(path.join(root, "hooks"), { recursive: true });
  fs.mkdirSync(path.join(root, "mcp", "src"), { recursive: true });
  fs.mkdirSync(path.join(root, ".claude-plugin"), { recursive: true });
  for (const f of ["ensure-link.cjs", "ensure-deps.cjs"]) fs.copyFileSync(path.join(TPL, f), path.join(root, "hooks", f));
  fs.writeFileSync(path.join(root, ".claude-plugin", "plugin.json"), '{"name":"suite"}');
  const pkg = JSON.stringify({ name: "srv", version, type: "module", dependencies: { dep: "1.0.0" } });
  fs.writeFileSync(path.join(root, "mcp", "package.json"), pkg);
  fs.writeFileSync(path.join(root, "mcp", "package-lock.json"), '{"lockfileVersion":3}');
  fs.writeFileSync(path.join(root, "mcp", "src", "index.mjs"), 'import { v } from "dep";\nprocess.stderr.write("dep=" + v);\n');
  fs.mkdirSync(data, { recursive: true });
  if (oldTree) { // an earlier version's install: tree and stamp of version oldTree
    const d = path.join(data, "node_modules", "dep");
    fs.mkdirSync(d, { recursive: true });
    fs.writeFileSync(path.join(d, "package.json"), '{"name":"dep","version":"1.0.0","type":"module","exports":"./index.js"}');
    fs.writeFileSync(path.join(d, "index.js"), `export const v = ${JSON.stringify(oldTree)};\n`);
    fs.writeFileSync(path.join(data, "package.json.installed"), "old stamp");
  }
  const env = { ...process.env, CLAUDE_PLUGIN_ROOT: root, CLAUDE_PLUGIN_DATA: data,
                PATH: bin + path.delimiter + process.env.PATH, FAKE_NPM_MS: "1500" };
  const runs = () => { try { return fs.readFileSync(path.join(base, "data", "runs.log"), "utf8").trim().split("\n").filter(Boolean); } catch { return []; } };
  const started = path.join(base, "data", "npm-started");
  const serverArgs = ["--require", path.join(root, "hooks", "ensure-link.cjs"), path.join(root, "mcp", "src", "index.mjs")];
  const hookArgs = [path.join(root, "hooks", "ensure-deps.cjs")];
  return { root, data, env, runs, started, serverArgs, hookArgs };
}
// Run a child to its end without blocking the event loop of this process (both children overlap).
const run = (args, env) => new Promise((resolve) => {
  const p = spawn(process.execPath, args, { env });
  let stdout = "", stderr = "";
  p.stdout.on("data", (d) => { stdout += d; });
  p.stderr.on("data", (d) => { stderr += d; });
  p.on("close", (status) => resolve({ status, stdout, stderr }));
});
const waitFor = async (p, ms) => { const end = Date.now() + ms; while (!exists(p) && Date.now() < end) await new Promise((r) => setTimeout(r, 20)); return exists(p); };

(async () => {
  try {
    // 1. The measured race: the hook starts the install, the server starts while npm runs.
    {
      const c = setup("1.0.0");
      const hook = run(c.hookArgs, c.env);
      const npmRuns = await waitFor(c.started, 10000);
      const srv = await run(c.serverArgs, c.env);
      const h = await hook;
      ok(npmRuns && srv.status === 0 && srv.stderr.includes('dep=1.0.0'),
         "fresh data, hook installing, server starts meanwhile: the server waits and resolves its dependency", srv.stderr);
      ok(srv.stdout === "", "the preload writes nothing to stdout while it waits (the MCP stdio channel)", srv.stdout);
      ok(c.runs().length === 1, `one npm run for two starters (got ${c.runs().length})`, c.runs().join("\n"));
      ok(h.status === 0 && h.stdout.includes("suite: npm deps installed/refreshed"), "the hook still reports the install", h.stdout);
    }
    // 2. The server starts first, alone (the hook comes later or not at all): the preload installs itself.
    {
      const c = setup("1.0.0");
      const srv = await run(c.serverArgs, c.env);
      ok(srv.status === 0 && srv.stderr.includes("dep=1.0.0") && srv.stdout === "",
         "fresh data, server first and alone: the preload installs silently, the server resolves its dependency", srv.stderr);
      const r = c.runs();
      ok(r.length === 1 && /^ci\b/.test(r[0]) && r[0].includes("--ignore-scripts") && r[0].includes("--omit=dev"),
         "the preload's install is `npm ci --omit=dev --ignore-scripts` (lock present)", r.join("\n"));
      const h = await run(c.hookArgs, c.env);
      ok(h.status === 0 && c.runs().length === 1, "the hook after it finds the deps current: no second npm run", h.stdout);
    }
    // 3. The server first, the hook while the server's install runs: the hook waits, one npm run.
    {
      const c = setup("1.0.0");
      const srv = run(c.serverArgs, c.env);
      const npmRuns = await waitFor(c.started, 10000);
      const h = await run(c.hookArgs, c.env);
      const s = await srv;
      ok(npmRuns && s.status === 0 && s.stderr.includes("dep=1.0.0") && h.status === 0 && c.runs().length === 1,
         `server installing, hook starts meanwhile: one npm run (got ${c.runs().length}), both green`, h.stdout + s.stderr);
    }
    // 4. A plugin update with a changed package.json: the old tree is there, the stamp is stale.
    {
      const c = setup("2.0.0", { oldTree: "1.0.0" });
      const hook = run(c.hookArgs, c.env);
      const npmRuns = await waitFor(c.started, 10000);
      const srv = await run(c.serverArgs, c.env);
      await hook;
      ok(npmRuns && srv.status === 0 && srv.stderr.includes("dep=2.0.0"),
         "stale stamp after an update, hook reinstalling: the server imports the NEW tree, never the old or a half one", srv.stderr);
      ok(c.runs().length === 1, `one npm run (got ${c.runs().length})`);
    }
    // 5. A lock left by a killed installer is stale after its age limit: the next starter takes over.
    {
      const c = setup("1.0.0");
      const lock = path.join(c.data, ".install.lock");
      fs.mkdirSync(lock);
      const old = new Date(Date.now() - 10 * 60 * 1000);
      fs.utimesSync(lock, old, old);
      const srv = await run(c.serverArgs, c.env);
      ok(srv.status === 0 && srv.stderr.includes("dep=1.0.0") && !exists(lock),
         "a stale install lock (10 min old) is broken: the server installs and starts, no lock left behind", srv.stderr);
    }
    // 6. npm fails: the preload stays silent and never throws, the hook names the failure.
    {
      const c = setup("1.0.0");
      const env = { ...c.env, FAKE_NPM_FAIL: "1", FAKE_NPM_MS: "50" };
      const srv = await run(c.serverArgs, env);
      ok(srv.stdout === "" && /ERR_MODULE_NOT_FOUND|Cannot find package/.test(srv.stderr) && !/at .*ensure-link/.test(srv.stderr.split("\n")[0]),
         "npm fails: the preload stays silent, the server fails on the missing module (not on the preload)", srv.stderr);
      const h = await run(c.hookArgs, env);
      ok(h.status === 0 && h.stdout.includes("suite: npm dep install FAILED") && !exists(path.join(c.data, ".install.lock")),
         "npm fails: the hook reports FAILED and leaves no lock", h.stdout);
    }
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true });
  }
  // the RESULT line the fixture-count check reads on every OS (a new suite needs one)
  console.log(`RESULT ${total - fails}/${total}`);
  console.log(fails ? `${fails} FAILED` : "all passed");
  process.exit(fails ? 1 : 0);
})();
