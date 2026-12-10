#!/usr/bin/env node
/**
 * ensure-deps.cjs — SessionStart hook of a suite plugin that ships an npm MCP server.
 *
 * CORE TEMPLATE (templates/suite/hooks/): a suite copies this file, ensure-link.cjs and hooks.json UNCHANGED
 * into its own hooks/ folder. The plugin's name is read from .claude-plugin/plugin.json, so
 * no line is edited per suite; `scripts/suite-check.py` warns when a suite's copy differs
 * from the pinned core's template (a suite may deviate with a reason it writes down).
 * Measured 2026-11-03 on the macOS instance: two suites carried the same 105 lines, differing
 * only in the five lines naming the suite, and every further suite with a server would copy
 * it again — a fix in one copy reached no other.
 *
 * The plugin cache is read-only delivery; node_modules must not live there (they'd be
 * wiped on every update and bloat git). The MCP server's npm deps are installed ONCE
 * into CLAUDE_PLUGIN_DATA and re-installed only when mcp/package.json or its lock changed.
 * The install and the link the ESM server resolves through live in ONE place, ensure-link.cjs
 * (same folder), which the suite's .mcp.json also loads as `--require` preload in front of the
 * server: the harness starts the server concurrently with this hook (measured 2026-12-08), so
 * whichever of the two comes first installs under a lock and the other waits. Requiring it runs
 * that code here; this hook only reports what it did — the preload must stay silent.
 *
 * Fails soft: a broken npm install prints a warning; the session still starts —
 * the MCP server will then fail loudly with a missing-module error.
 */
const fs = require("node:fs");
const path = require("node:path");

const root = process.env.CLAUDE_PLUGIN_ROOT;
const data = process.env.CLAUDE_PLUGIN_DATA;
if (!root || !data) process.exit(0); // not running as a plugin (dev checkout) — nothing to do

// The plugin's own name, for every message; falls back to the folder name.
let name = path.basename(root);
try {
  const manifest = JSON.parse(fs.readFileSync(path.join(root, ".claude-plugin", "plugin.json"), "utf8"));
  if (manifest && typeof manifest.name === "string" && manifest.name) name = manifest.name;
} catch (_) { /* no manifest, no name — the folder name stands */ }

// Loading it installs (or waits for the server start's install) and links; it never prints.
const { deps, result: link } = require("./ensure-link.cjs");

if (deps === "installed") console.log(`${name}: npm deps installed/refreshed in CLAUDE_PLUGIN_DATA`);
else if (deps === "installed-by-other") console.log(`${name}: npm deps installed/refreshed in CLAUDE_PLUGIN_DATA (by the MCP server start)`);
else if (deps.startsWith("failed")) {
  console.log(`${name}: npm dep install FAILED (${deps.slice(8, 128)}) — the plugin's MCP server will not start until this is fixed (run npm install in ${data})`);
}
if (link === "made") console.log(`${name}: node_modules link restored in plugin cache`);
else if (link.startsWith("failed")) console.log(`${name}: could not link node_modules into the cache (${link.slice(8)})`);
process.exit(0);
