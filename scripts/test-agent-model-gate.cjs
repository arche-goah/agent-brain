#!/usr/bin/env node
// covers: agent-model-gate
// Fixture for helpers/agent-model-gate.cjs: both directions, plus the record a passing spawn leaves.
'use strict';
const fs = require('fs');
const os = require('os');
const path = require('path');
const assert = require('assert');
const { execFileSync } = require('child_process');
const GATE = path.join(__dirname, '..', 'helpers', 'agent-model-gate.cjs');
const { judge } = require(GATE);

let pass = 0;
const ok = (name, fn) => { fn(); pass++; console.log('  OK   ' + name); };
const call = (prompt, model, type) => ({ tool_name: 'Agent', tool_input: { prompt, ...(model ? { model } : {}), ...(type ? { subagent_type: type } : {}) } });
const denied = (inp, needle) => { const d = judge(inp); assert.ok(d, 'expected a denial'); if (needle) assert.ok(d.includes(needle), `"${needle}" not in: ${d}`); };
const passes = (inp) => assert.strictEqual(judge(inp), null);

ok('no model line -> denied, with the form and the call\'s model', () => denied(call('Read the six files and list the open points.', 'sonnet'), 'This call: model sonnet'));
ok('line and call agree -> passes', () => passes(call('Read the six files.\nModel: sonnet — reading and tagging every line, no judgment needed', 'sonnet')));
ok('inherit named, call sets no model -> passes', () => passes(call('Model: inherit - weighing evidence for and against, the session model\nJudge the findings.')));
ok('line names a class, call inherits -> denied', () => denied(call('Model: sonnet — reading only\nRead.'), 'sets no model'));
ok('line says inherit, call sets a model -> denied', () => denied(call('Model: inherit — the session model judges\nJudge.', 'haiku'), 'sets model haiku'));
ok('line and call name different classes -> denied', () => denied(call('Model: haiku — collecting file names\nCollect.', 'opus'), 'says haiku'));
ok('a word that is no class -> denied', () => denied(call('Model: fast — whatever\nDo it.', 'sonnet'), 'no model class'));
ok('no reason -> denied', () => denied(call('Model: sonnet — ok\nRead.', 'sonnet'), 'no reason'));
ok('the line may stand anywhere in the prompt, as a list item, with "choice"', () => passes(call('Task: read.\n- Model choice: haiku (copying paths from one listing into a file)\nGo.', 'haiku')));
ok('a fork is not asked: it always runs on the parent\'s model', () => passes(call('Continue with the review.', undefined, 'fork')));
ok('another tool is not asked', () => assert.strictEqual(judge({ tool_name: 'Bash', tool_input: { command: 'ls' } }), null));
ok('unreadable input fails open', () => {
  assert.strictEqual(judge(null), null);
  for (const ti of [undefined, null, 'a string']) assert.strictEqual(judge({ tool_name: 'Agent', tool_input: ti }), null, `tool_input ${ti}`);
});
// review findings on #653 (Windows instance, fable family, 2026-11-25), each in the direction it failed
const REVIEW_FORM = 'Return your review with the lines Fit: / Design: / Cost: / Gaps: /\nModel: fable (the family that judged)\n';
ok('a quoted review-form Model line BEFORE the own line -> the own line counts', () => passes(call(REVIEW_FORM + 'Model: sonnet — reading and tagging every changed file\nReview.', 'sonnet')));
ok('a quoted line naming no class before the own line -> passes', () => passes(call('Model: Claude Fable 5.2 (claude-fable-5-2)\nModel: haiku — copying paths from one listing\nGo.', 'haiku')));
ok('only a quoted line of ANOTHER class -> denied, the text says every line is read', () => denied(call(REVIEW_FORM + 'Review.', 'sonnet'), 'every Model line is read'));
ok('a bare quote of the SAME class before the own line -> the own line counts', () => passes(call('Return the review ending in\nModel: fable\nModel: fable — judging a high-risk diff against the whole core\nReview.', 'fable')));
ok('only bare lines of the call\'s class -> denied for the missing reason (control)', () => denied(call('Model: fable\nReview.', 'fable'), 'no reason'));
// review of #653 (Windows instance 2026-11-28): the quoted-line hint only for a bare line
ok('a bare line -> the quoted-line hint is given', () => denied(call('Model: fable\nReview.', 'fable'), 'A quoted return-form line'));
ok('an own line with a too-short reason -> no quoted-line hint', () => { const d = judge(call('Model: opus - judging\nJudge.', 'opus')); assert.ok(d && d.includes('no reason') && !d.includes('A quoted return-form line'), d); });
ok('a full model id counts by its family', () => passes(call('Model: sonnet — reading and tagging every line\nRead.', 'claude-sonnet-4-5')));
ok('a variant counts by its family', () => passes(call('Model: sonnet — reading and tagging every line\nRead.', 'sonnet[1m]')));
ok('a capitalised class counts', () => passes(call('Model: Sonnet — reading and tagging every line\nRead.', 'Sonnet')));
ok('a model parameter that names no class -> denied, said so', () => denied(call('Model: sonnet — reading and tagging every line\nRead.', 'mythos'), 'names no model class'));
ok('"Fork" (any case) is a fork', () => passes(call('Continue.', undefined, 'Fork')));
// round-two findings on #653 (Windows instance, 2026-11-27)
const RETURN_ONLY = 'Return your review ending in\nModel: claude-opus-5-5\nReview.';
ok('only the bare return-form line, call inherits -> the text says the brief lacks its own line', () => denied(call(RETURN_ONLY), 'does not count - add your own line'));
ok('only the bare return-form line, call sets its class -> the text says the brief lacks its own line', () => denied(call(RETURN_ONLY, 'opus'), 'does not count - add your own line'));
ok('an own line of another class with a reason -> no return-form sentence (control)', () => { const d = judge(call('Model: haiku — collecting file names\nCollect.', 'opus')); assert.ok(d && !d.includes('return-form')); });
ok('markdown bold **Model:** is read', () => passes(call('**Model:** haiku - copying paths from one listing into a file\nGo.', 'haiku')));
ok('markdown bold **Model**: is read', () => passes(call('**Model**: haiku - copying paths from one listing into a file\nGo.', 'haiku')));
ok('a numbered list item is read', () => passes(call('1. Read the files.\n2. Model: sonnet — reading and tagging every line\nGo.', 'sonnet')));
ok('a bold numbered line naming another class is read, and denied (control)', () => denied(call('3. **Model:** haiku - copying paths from one listing\nGo.', 'opus'), 'says haiku'));

// the hook as a process: the note shape, and the record of every spawn (only with a session id)
const T = fs.mkdtempSync(path.join(os.tmpdir(), 'amg-'));
try {
  const run = (inp) => execFileSync(process.execPath, [GATE], { input: JSON.stringify(inp), encoding: 'utf8', env: { ...process.env, CLAUDE_PROJECT_DIR: T } });
  ok('a UTF-8 BOM before a flawed call still gives the note', () => {
    const o = execFileSync(process.execPath, [GATE], { input: String.fromCharCode(0xFEFF) + JSON.stringify(call('Read.', 'sonnet')), encoding: 'utf8', env: { ...process.env, CLAUDE_PROJECT_DIR: T } });
    assert.ok(JSON.parse(o).hookSpecificOutput.additionalContext.startsWith('AGENT-MODEL'));
  });
  // AA-27 (audit-audit 2026-12-14): a RECORD, not a hold - never a deny decision
  ok('a flawed call is a note, never a deny decision', () => { const o = JSON.parse(run(call('Read.', 'sonnet'))); assert.strictEqual(o.hookSpecificOutput.permissionDecision, undefined); assert.ok(o.hookSpecificOutput.additionalContext.startsWith('AGENT-MODEL (note')); });
  const eff = (c, effort) => ({ ...c, tool_input: { ...c.tool_input, effort } });
  const good = eff(call('Model: sonnet, effort low — reading and tagging, no judgment\nRead.', 'sonnet', 'general-purpose'), 'low');
  ok('a passing spawn without a session id writes no record', () => { assert.strictEqual(run(good), ''); assert.ok(!fs.existsSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'))); });
  ok('a passing spawn of a session leaves one record line', () => {
    assert.strictEqual(run({ ...good, session_id: 's1', tool_use_id: 'toolu_1' }), '');
    const lines = fs.readFileSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'), 'utf8').trim().split('\n');
    assert.strictEqual(lines.length, 1);
    const r = JSON.parse(lines[0]);
    assert.strictEqual(r.call, 'toolu_1'); // AA-29: the key to the transcript that names the model that ran
    assert.strictEqual(r.model, 'sonnet'); assert.strictEqual(r.type, 'general-purpose'); assert.ok(r.why.includes('reading and tagging'));
  });
  ok('a flawed spawn leaves a record line with its flaw and the call\'s class', () => {
    run({ ...call('Read.', 'sonnet'), session_id: 's1' });
    const lines = fs.readFileSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'), 'utf8').trim().split('\n');
    assert.strictEqual(lines.length, 2);
    const r = JSON.parse(lines[1]);
    assert.ok(r.flaw && r.flaw.includes('no model line') && r.called === 'sonnet', lines[1]);
  });
  ok('a fork leaves no record line', () => { run({ ...call('Continue.', undefined, 'fork'), session_id: 's1' }); assert.strictEqual(fs.readFileSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'), 'utf8').trim().split('\n').length, 2); });
  ok('a disagreeing line is recorded with both classes, its reason and the flaw', () => {
    run({ ...call('Model: haiku — collecting file names\nCollect.', 'opus'), session_id: 's1' });
    const r = JSON.parse(fs.readFileSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'), 'utf8').trim().split('\n')[2]);
    assert.ok(r.model === 'haiku' && r.called === 'opus' && r.why.includes('collecting') && r.flaw.includes('says haiku'), JSON.stringify(r));
  });
  // review of #1087: the class that RAN is recorded as a class (`ran`), so the reader fits on it, not on the stated one
  const nth = (i) => JSON.parse(fs.readFileSync(path.join(T, '.claude-state', 'agent-spawns.jsonl'), 'utf8').trim().split('\n')[i]);
  ok('a full model id is recorded as the class that ran', () => {
    run({ ...call('Model: haiku — collecting file names\nCollect.', 'claude-opus-5-5'), session_id: 's1' });
    const r = nth(3);
    assert.ok(r.ran === 'opus' && r.called === 'claude-opus-5-5' && r.model === 'haiku', JSON.stringify(r));
  });
  ok('an inheriting call is recorded as ran inherit, whatever the line states', () => {
    run({ ...call('Model: haiku — reading the listing only\nRead.'), session_id: 's1' });
    const r = nth(4);
    assert.ok(r.ran === 'inherit' && r.model === 'haiku' && r.flaw, JSON.stringify(r));
  });
  ok('a passing spawn records ran equal to its stated class (control)', () => { assert.strictEqual(nth(0).ran, 'sonnet'); });
  // audit-audit 2026-12-21, AA-30: a checking agent is asked for its finding count
  const review = 'Model: opus, effort xhigh \u2014 judging a high-risk diff\nReview it.';
  ok('a review brief without the count gets the note, and no flaw is recorded', () => {
    const o = JSON.parse(run({ ...eff(call(review, 'opus'), 'xhigh'), session_id: 's1' }));
    assert.ok(o.hookSpecificOutput.additionalContext.includes('findings: <n>'));
    assert.strictEqual(o.hookSpecificOutput.permissionDecision, undefined);
    assert.strictEqual(nth(5).flaw, undefined);
  });
  ok('a review brief that asks for the count is quiet', () => { assert.strictEqual(run(eff(call(review + '\nLast line of your report: findings: <n>', 'opus'), 'xhigh')), ''); });
  ok('a brief that only speaks of findings still gets the note', () => {
    assert.ok(run(call(review + '\nList the findings: one per line.', 'opus')).includes('findings: <n>'));
    assert.strictEqual(run(eff(call(review + '\nEnd with `findings: N`.', 'opus'), 'xhigh')), '');
  });
  ok('a reading agent and a writing agent are not asked for a count', () => {
    assert.strictEqual(run(eff(call('Model: haiku, effort low \u2014 reading and copying lines\nGo.', 'haiku'), 'low')), '');
    assert.strictEqual(run(eff(call('Model: opus, effort high \u2014 writing the new module\nGo.', 'opus'), 'high')), '');
  });
  // operator order 2026-12-31: the same line names the effort, the call sets it, a review's risk sets the least level
  const END = '\nEnd with: findings: <n>';
  const says = (c, needle) => { const o = run(c); assert.ok(o.includes(needle), `"${needle}" not in: ${o}`); assert.ok(!o.includes('permissionDecision')); };
  ok('a line without an effort gets the note, the spawn is not flawed', () => {
    says({ ...call('Model: sonnet \u2014 reading and tagging every line\nGo.', 'sonnet'), session_id: 's1' }, 'names no effort');
    const r = nth(6);
    assert.ok(r.effort === 'inherit' && r.effort_flaw && !r.flaw && !('effortNote' in r), JSON.stringify(r));
  });
  ok('line and call name different levels -> said', () => {
    says(eff(call('Model: opus, effort high \u2014 writing the new module\nGo.', 'opus'), 'low'), 'sets low');
    says(call('Model: opus, effort high \u2014 writing the new module\nGo.', 'opus'), 'sets none');
  });
  ok('a word that is no level -> said', () => says(eff(call('Model: opus, effort huge \u2014 writing the new module\nGo.', 'opus'), 'high'), 'which is no level'));
  ok('"effort inherit" with a call that sets none is a choice -> quiet', () => assert.strictEqual(run(call('Model: opus, effort inherit \u2014 writing the new module\nGo.', 'opus')), ''));
  ok('the effort is no part of the reason: a bare "opus, effort high" still lacks one', () => denied(call('Model: opus, effort high\nGo.', 'opus'), 'no reason'));
  ok('a high-risk review below xhigh -> said, at xhigh and max quiet', () => {
    const b = (l) => eff(call(`Model: opus, effort ${l} \u2014 reviewing the diff against the core\nRisk: high${END}`, 'opus'), l);
    says(b('high'), 'high-risk review runs at effort xhigh');
    assert.strictEqual(run(b('xhigh')), ''); assert.strictEqual(run(b('max')), '');
  });
  ok('a medium-risk review at high is quiet, at medium said; a low-risk one at medium quiet', () => {
    const b = (r, l) => eff(call(`Model: opus, effort ${l} \u2014 reviewing a ${r}-risk diff${END}`, 'opus'), l);
    assert.strictEqual(run(b('medium', 'high')), ''); says(b('medium', 'medium'), 'medium-risk review'); assert.strictEqual(run(b('low', 'medium')), '');
  });
  ok('an explicit Risk line wins over the words high-risk; it is read behind a sentence too (Windows review of #1344)', () => {
    const b = (t, l) => eff(call(`Model: opus, effort ${l} \u2014 reviewing the diff against the core\n${t}${END}`, 'opus'), l);
    assert.strictEqual(run(b('Risk: low\nIt touches no high-risk file.', 'medium')), '');
    assert.strictEqual(run(b('Risk: medium - not high risk because it holds nothing', 'high')), '');
    for (const t of ['Is the risk high enough to hold?', 'we rate that risk high']) assert.strictEqual(run(b(`Risk: low\n${t}`, 'medium')), '');   // Windows review at 02f1dde3
    for (const t of ['Review PR 5. Risk: high', '**Risk** high', 'the change [Risk high] as said', '(Risk = high)', 'Risk level: high', '**Risk:** high']) says(b(t, 'high'), 'high-risk review runs at effort xhigh');
  });
  ok('deep read of #1344: common ways to write the risk, the reason before a quoted lower line, a deep read is a check', () => {
    const b = (w, l, t = '') => eff(call(`Model: opus, effort ${l} \u2014 ${w}\n${t}${END}`, 'opus'), l);
    for (const t of ['Risk high (release chain)', 'risk-high', '`Risk: high`', 'Risk: **high**', '["Risk: high"]']) says(b('reviewing the diff against the core', 'high', t), 'high-risk review runs at effort xhigh');
    says(b('adversarial review of a high-risk change', 'high', 'Risk: medium - one gate'), 'high-risk review runs at effort xhigh');
    for (const w of ['deep read of a high-risk core PR', 'second read of a high-risk core PR']) says(b(w, 'high'), 'high-risk review runs at effort xhigh');
  });
  ok('the higher of the reason and a stated Risk line counts', () => {
    says(eff(call(`Model: opus, effort medium \u2014 reviewing the low-risk half of the change\nRisk: high${END}`, 'opus'), 'medium'), 'high-risk review runs at effort xhigh');
  });
  ok('an effort behind a bracket or a version number is read', () => {
    assert.strictEqual(run(eff(call(`Model: opus (effort high), judging the diff against the core${END}`, 'opus'), 'high')), '');
    assert.strictEqual(run(eff(call('Model: inherit (Opus), effort high \u2014 writing the new module\nGo.'), 'high')), '');
    assert.strictEqual(run(eff(call('Model: opus 5.6, effort high \u2014 writing the new module\nGo.', 'opus'), 'high')), '');
    assert.strictEqual(run(eff(call('Model: opus (effort high) \u2014 writing the new module\nGo.', 'opus'), 'high')), '');
  });
  ok('no review, or a review that names no risk -> no level is demanded (control)', () => {
    assert.strictEqual(run(eff(call('Model: opus, effort low \u2014 writing the text\nRisk: high', 'opus'), 'low')), '');
    assert.strictEqual(run(eff(call(`Model: opus, effort low \u2014 reviewing the text\nRisk: low|medium|high${END}`, 'opus'), 'low')), '');
  });
  console.log(`test-agent-model-gate: ${pass} passed`);
} finally {
  fs.rmSync(T, { recursive: true, force: true });
}
