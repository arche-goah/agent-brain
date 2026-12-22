# Handover before compaction

A long session compacts when its context window is full. The harness then keeps only its own summary. With this feature the
session writes a handover first, marks it, compacts, and goes on in the same session from that file.

Two parts, only the second is ours:

| Part | Whose | Where |
|---|---|---|
| where the session compacts | the harness | `autoCompactWindow`, recommended value in `templates/settings.json` |
| that it waits for a handover and resumes from it | the core | `helpers/compact-handover.cjs`, off until the brain has its data file |

## Switch it on

1. Set the window for every model in the brain's `.claude/settings.json`, so it reaches all its machines:

   ```json
   { "autoCompactWindow": 600000 }
   ```

   A `modelSettings` entry sets one model apart and has to be added again for each new model; the plain setting does not.
2. Write `.claude/rules/handover-context.json` in the brain:

   ```json
   { "threshold_tokens": 480000, "step_tokens": 100000, "hard_tokens": 900000 }
   ```

3. Take the `HANDOVER-CONTEXT` row of `templates/rules-instance/stop-checks.json` into the brain's `stop-checks.json`.

The hooks come with the plugin. Without the data file, with a number missing, or with a threshold at or above `hard_tokens`,
nothing is held and nothing is asked.

## No brain sits on the default unnoticed

Without the setting the harness uses `auto`: 400k on the models with a 1M window, so the compaction comes near 367k (docs
model-config, read 2026-12-22 through a page summary). `scripts/template-drift.py` names the missing setting at every session
start. It is silent once the brain sets the recommended value or its own. A brain that wants the default writes `"auto"`.
This holds with or without the handover part.

## Choose the numbers

They depend on the model and the plan, so they stay instance data.

- **Window:** 600000 is the recommendation; a larger context costs more of the plan per request. The compaction runs a little below it, measured with 600000: eight compactions between 567k and 571k.
- **`threshold_tokens`:** far enough below the window to write the handover in time, about 100k in the measured brain.
- **`step_tokens`:** larger than the gap from the threshold to the compaction asks once per cycle.
- **`hard_tokens`:** the hold gives way here even without a handover. It has to lie below the model's real window: about 90 %.
  A brain that mixes models takes the smallest window it uses. Set too high, the hold can cost a request: per the harness
  documentation (read 2026-12-22, not measured here) a blocked compaction that answers a context-limit error makes that request fail.

## What happens

1. Above the threshold the session is asked once, at a turn end or, once a compaction was held, in the middle of a long turn.
2. It writes the handover and marks it: `node core/helpers/compact-handover.cjs ready --session <id> <file>`.
3. The next auto-compaction goes ahead. The summary is told what the handover does not hold.
4. After the compaction the session reads the whole handover first. The mark is used up; the next cycle needs a new one.

A manual `/compact` and the compaction of a sub-agent are never held. `off --session <id>` keeps one session from auto-compacting, `on` switches it back.

## When the hold gives way

- at `hard_tokens`;
- after 24 held compactions in a row at an unchanged context (the 25th goes ahead), which means no request got through in between;
- on any error in the hook.

Every hold, question, mark and compaction is a line in `.claude-state/handover-context.jsonl`.
