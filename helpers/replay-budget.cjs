'use strict';
/**
 * Replay budget of the model classifiers: every model call outside the live hook is recorded with the script that made
 * it, and from LIMIT calls a day on it needs a number the caller stated.
 *
 * Why: on 2026-12-18 about 2,150 classifier calls came from history replays of build agents, split over parallel shards.
 * No run named its caller, nobody had said how many there would be, and the class was found by comparing clock times.
 * Four of the five replay scripts of that day called `modelVerdict` of a classifier, so the count sits there; a script
 * that starts `claude -p` by itself is not seen.
 *
 * Record: <root>/.claude-state/classifier-replays.jsonl, one line per call {at, classifier, script}. Reader:
 * scripts/run-price.py. The day's lines of every process count together, so shards share one budget.
 * Env: CLASSIFIER_REPLAY_MAX=<number> - the calls this day may reach, stated by whoever starts the replay.
 */
const fs = require('fs');
const path = require('path');

const LIMIT = 300;

function spend(root, classifier) {
  const file = path.join(root, '.claude-state', 'classifier-replays.jsonl');
  const today = new Date().toISOString().slice(0, 10);
  let used = 0;
  try {
    used = fs.readFileSync(file, 'utf8').split('\n').filter((l) => l.startsWith(`{"at":"${today}`)).length;
  } catch (e) { /* CHECK-OK: no record yet = nothing spent today */ }
  const stated = Number(process.env.CLASSIFIER_REPLAY_MAX) || 0;
  const max = stated || LIMIT;
  if (used >= max) {
    throw new Error(`classifier replay stopped: ${used} model calls today, ${stated ? 'the stated maximum' : 'the limit without a stated number'} is ${max}. `
      + 'Say how many this replay needs: CLASSIFIER_REPLAY_MAX=<calls of the whole day> before the command.');
  }
  fs.mkdirSync(path.dirname(file), { recursive: true });
  fs.appendFileSync(file, JSON.stringify({ at: new Date().toISOString(), classifier, script: path.basename(process.argv[1] || 'inline') }) + '\n');
}

module.exports = { spend, LIMIT };
