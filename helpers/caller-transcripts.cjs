'use strict';
/**
 * caller-transcripts.cjs - the transcripts of the CALLER of a tool hook: the session's, plus the sub-agent's own when
 * the call comes from one.
 *
 * WHY: a sub-agent's tool calls land in `<session>/subagents/agent-<agent_id>.jsonl`, not in the session transcript a
 * hook gets as `transcript_path`; that one sees them only once the agent has returned. A gate that asks "did this
 * session write or read X" therefore misses everything the sub-agent did itself. Measured 2026-12-08 on the macOS
 * instance: a sub-agent wrote a register line through `fall-register.py set` and committed it in its next call;
 * foreign-entry-gate read only the parent's transcript, where the set call was not yet, and held the agent's own line
 * as another session's (passed with FOREIGN-ENTRY-OK). skill-gate.cjs, live-read-gate.cjs and content-review-gate.cjs
 * built the same path each on its own; this is the one reader for new callers.
 *
 * transcripts(input) -> [session transcript, sub-agent transcript?]; the second only when `agent_id` is a plain id and
 * its file exists. No `transcript_path`: [].
 */
const fs = require('fs');
const path = require('path');

function transcripts(input) {
  const tp = input && input.transcript_path;
  if (!tp) return [];
  const out = [String(tp)];
  const id = String((input && input.agent_id) || '');
  if (!/^[\w-]+$/.test(id)) return out;
  const sub = path.join(path.dirname(String(tp)), path.basename(String(tp), '.jsonl'), 'subagents', `agent-${id}.jsonl`);
  if (fs.existsSync(sub)) out.push(sub);
  return out;
}

/** The text of every caller transcript, joined; unreadable files are left out. */
function readAll(input) {
  return transcripts(input).map((p) => { try { return fs.readFileSync(p, 'utf8'); } catch (e) { return ''; } }).join('\n');
}

module.exports = { transcripts, readAll };
