# Handover before compaction

A long session compacts when its context window is full. The harness then keeps only its own summary. With this feature the
session writes a handover first, marks it, compacts, and goes on in the same session from that file.

Two parts, only the second is ours:

| Part | Whose | Where |
|---|---|---|
| where the session compacts | the harness | `autoCompactWindow` in the user settings `~/.claude/settings.json` |
| that it waits for a handover and resumes from it | the core | `helpers/compact-handover.cjs`, off until the brain has its data file |

## Switch it on

1. Set the window, per model, in `~/.claude/settings.json`:

   ```json
   { "modelSettings": { "<model id>": { "autoCompactWindow": 600000 } } }
   ```

   A model without its own entry gets a harness default that no field names. After a new model, add its entry.
2. Write `.claude/rules/handover-context.json` in the brain:

   ```json
   { "threshold_tokens": 480000, "step_tokens": 100000, "hard_tokens": 900000 }
   ```

3. Take the `HANDOVER-CONTEXT` row of `templates/rules-instance/stop-checks.json` into the brain's `stop-checks.json`.

The hooks come with the plugin. Without the data file, with a number missing, or with a threshold at or above `hard_tokens`,
nothing is held and nothing is asked.

## Choose the numbers

They depend on the model and the plan, so they stay instance data.

- **Window:** the compaction runs a little below it. Measured with 600000: eight compactions between 567k and 571k.
- **`threshold_tokens`:** far enough below the window to write the handover in time, about 100k in the measured brain.
- **`step_tokens`:** larger than the gap from the threshold to the compaction asks once per cycle.
- **`hard_tokens`:** the hold gives way here even without a handover. It has to lie below the model's real window: about 90 %.
  A brain that mixes models takes the smallest window it uses.

## What happens

1. Above the threshold the session is asked once, at a turn end or, once a compaction was held, in the middle of a long turn.
2. It writes the handover and marks it: `node core/helpers/compact-handover.cjs ready --session <id> <file>`.
3. The next auto-compaction goes ahead. The summary is told what the handover does not hold.
4. After the compaction the session reads the whole handover first. The mark is used up; the next cycle needs a new one.

A manual `/compact` is never held. `off --session <id>` keeps one session from auto-compacting, `on` switches it back.

## When the hold gives way

- at `hard_tokens`;
- after 25 held compactions in a row at an unchanged context, which means no request got through in between;
- on any error in the hook.

Every hold, question, mark and compaction is a line in `.claude-state/handover-context.jsonl`.
