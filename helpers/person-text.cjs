#!/usr/bin/env node
/**
 * person-text.cjs - SessionStart hook: the operator's own text (who they are, their vision, how they want to be worked
 * with) lives ONCE, in a private repo of their own, and every start copies it into this brain, where it loads.
 *
 * Why a copy and no import (measured 2026-12-22 on Claude Code 2.1.355 in a throwaway project): an import from outside the
 * project asks first, the marked answer is "No", Enter or Esc takes it, and after a no it never asks again. A file in
 * `.claude/rules/` loads like every rule of the project, without a question. Why one place: an operator with three brains
 * had the same text in three states, one brain without a word of the vision (measured the same day).
 *
 * Opt-in: runs only with `.claude/rules/person-text.json` (template of that name; how a brain gets there: docs/person-repo.md):
 *   { "source": "~/path/to/private-repo/person", "clone": "git clone <url> <dir>" }
 *   { "declined": "YYYY-MM-DD" }   the operator said no: silent for good
 * The untouched template still holds its `<...>` placeholder: then the line asks the AI to put the one question.
 * Copies `<source>/*.md` to `.claude/rules/person/`, each with a first line that names its original. The folder gets a
 * `.gitignore` of its own: a private text never reaches the brain's history, a shared or public brain least of all.
 * The original is never written. A copy somebody edited by hand is reported, never overwritten; a copy whose original is
 * gone is removed; a file without the first line is somebody else's and stays.
 * Silent when all is well. A text that is new or changed at this start may not be loaded in this session: the line says
 * to read it. Missing source: the line names the clone command - it is run by hand or on the operator's word, never here.
 *   node core/helpers/person-text.cjs            the hook, exit 0 always
 *   node core/helpers/person-text.cjs --check    the same, exit 1 when a line was said (scripts/onboarding-verify.sh)
 * Fixture: scripts/test-person-text.sh.
 */
'use strict';
const fs = require('fs');
const path = require('path');
const os = require('os');
const crypto = require('crypto');

const MARK = /^<!-- GENERATED from (.+) \(sha ([0-9a-f]{12})\): edit there, never here -->\n/;
const read = (f) => { try { return fs.readFileSync(f, 'utf8').replace(/^\uFEFF/, ''); } catch (e) { return null; } }; // CHECK-OK: every caller treats null as missing: off, first copy, or a line that says so
const sha = (s) => crypto.createHash('sha256').update(s).digest('hex').slice(0, 12);
const md = (d) => { try { return fs.readdirSync(d).filter((f) => f.endsWith('.md')).sort(); } catch (e) { return []; } }; // CHECK-OK: an empty source is said by sync() below

/** The lines to say; [] = every text is here and was here before this start. */
function sync(root) {
  const conf = path.join(root, '.claude', 'rules', 'person-text.json');
  const raw = read(conf);
  if (raw === null) return [];
  let c;
  try { c = JSON.parse(raw); } catch (e) { return [`${conf} is no readable JSON - nothing copied`]; } // CHECK-OK: the line is said, --check exits 1
  if (c && c.declined) return [];
  if (!c || typeof c.source !== 'string' || !c.source.trim()) return [`${conf} names no "source" - nothing copied`];
  if (/<[^>]*>/.test(c.source)) return ['no private repo is set up yet. Ask the operator ONCE, with the explanation in core/docs/person-repo.md; a no goes into .claude/rules/person-text.json as {"declined": "<date>"} and ends this line'];
  const src = path.resolve(root, c.source.replace(/^~(?=[\\/]|$)/, () => os.homedir()));
  const out = path.join(root, '.claude', 'rules', 'person');
  const files = md(src); const have = md(out);
  if (!files.length) {
    return [`no text at ${src}. ${c.clone ? `To get it: ${c.clone}. ` : ''}` +
      (have.length ? 'The last copies are loaded, they may be old.' : 'NOTHING of it is loaded.')];
  }
  const say = []; const fresh = [];
  fs.mkdirSync(out, { recursive: true });
  if (read(path.join(out, '.gitignore')) === null) fs.writeFileSync(path.join(out, '.gitignore'), '*\n');
  for (const f of files) {
    const from = path.join(src, f); const to = path.join(out, f);
    const text = read(from);
    if (text === null) { say.push(`${from} could not be read`); continue; }
    // an import of a neighbour would load it twice: every file of the folder is copied anyway
    const body = text.replace(/\r\n/g, '\n').replace(/^@(?![~/])\S+\n+/gm, '');
    const now = read(to); const old = now === null ? null : now.replace(/\r\n/g, '\n');
    const m = MARK.exec(old || '');
    if (old !== null && (!m || sha(old.slice(m[0].length)) !== m[2])) {
      say.push(`${to} was edited by hand or is not a copy: move the change to ${from}, commit it there, delete this file`);
      continue;
    }
    const next = `<!-- GENERATED from ${c.source.replace(/[\\/]+$/, '')}/${f} (sha ${sha(body)}): edit there, never here -->\n${body}`;
    if (next === old) continue;
    const tmp = `${to}.${process.pid}.tmp`;
    fs.writeFileSync(tmp, next);
    fs.renameSync(tmp, to);
    fresh.push(from);
  }
  for (const f of have) if (!files.includes(f) && MARK.test((read(path.join(out, f)) || '').replace(/\r\n/g, '\n'))) fs.unlinkSync(path.join(out, f));
  if (fresh.length) say.push(`new or changed at this start, so perhaps not loaded in this session - read now, in full: ${fresh.join(', ')}`);
  return say;
}

module.exports = { sync };

if (require.main === module) {
  let said;
  try { said = sync(process.env.CLAUDE_PROJECT_DIR || process.cwd()); } catch (e) { said = [`the copy failed: ${e.message}`]; }
  for (const l of said) console.log(`!! PERSON TEXT (the operator's own words: vision, preferences): ${l}`);
  process.exitCode = process.argv.includes('--check') && said.length ? 1 : 0;
}
