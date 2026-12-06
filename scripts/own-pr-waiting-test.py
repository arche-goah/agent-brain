#!/usr/bin/env python3
"""Fixture test for scripts/own-pr-waiting.py - both directions, with a fake gh."""
import json
import os
import subprocess
import sys
import tempfile
from datetime import datetime, timedelta, timezone
from pathlib import Path

HERE = Path(__file__).resolve().parent
SCRIPT = HERE / 'own-pr-waiting.py'
OLD = (datetime.now(timezone.utc) - timedelta(hours=30)).strftime('%Y-%m-%dT%H:%M:%SZ')
NEW = (datetime.now(timezone.utc) - timedelta(hours=1)).strftime('%Y-%m-%dT%H:%M:%SZ')
GREEN = [{'conclusion': 'SUCCESS'}]


def pr(n, created=OLD, checks=GREEN, reviews=()):
    return {'number': n, 'title': f'pr {n}', 'createdAt': created, 'statusCheckRollup': checks,
            'reviews': list(reviews)}


def run(t, prs, shared_text=None, unreadable=False):
    root = Path(t) / 'brain'
    (root / '.claude/rules').mkdir(parents=True)
    shared = Path(t) / 'shared'
    shared.mkdir()
    if shared_text:
        (shared / 'request.md').write_text(shared_text, encoding='utf-8')
    (root / '.claude/rules/collab-watch.json').write_text(json.dumps({
        'shared_memory': {'repo': str(shared)}, 'repo_watches': [{'repos': ['o/r']}]}), encoding='utf-8')
    data = Path(t) / 'prs.json'
    data.write_text(json.dumps(prs), encoding='utf-8')
    fake = Path(t) / 'gh.py'
    fake.write_text('import sys\n' + ('sys.exit(1)\n' if unreadable else
                    f'print(open({str(data)!r}, encoding="utf-8").read())\n'), encoding='utf-8')
    env = dict(os.environ, OWN_PR_WAITING_GH=json.dumps([sys.executable, str(fake)]))
    r = subprocess.run([sys.executable, str(SCRIPT), '--root', str(root)], capture_output=True, text=True,
                       encoding='utf-8', env=env)
    return r.returncode, r.stdout


CASES = [
    ('an old green PR without review and without a request is UNASKED', [pr(5)], None, False, 1, 'UNASKED o/r#5'),
    ('the same PR named in the shared memory is asked', [pr(5)], 'please review r/pull/5', False, 0, 'asked   o/r#5'),
    ('the o/r#5 form counts as a request too', [pr(5)], 'review o/r#5 please', False, 0, 'asked   o/r#5'),
    ('a young PR is not listed', [pr(5, created=NEW)], None, False, 0, ''),
    ('a red PR is not listed', [pr(5, checks=[{'conclusion': 'FAILURE'}])], None, False, 0, ''),
    ('a PR without checks is not listed', [pr(5, checks=[])], None, False, 0, ''),
    ('a reviewed PR is not listed', [pr(5, reviews=[{'state': 'APPROVED'}])], None, False, 0, ''),
    ('an unreadable repo is named, never silent green', [], None, True, 1, 'NOT checked - o/r unreadable'),
]

if __name__ == '__main__':
    fails = 0
    for title, prs, shared, unreadable, want_rc, want_out in CASES:
        with tempfile.TemporaryDirectory() as t:
            rc, out = run(t, prs, shared, unreadable)
        ok = rc == want_rc and (want_out in out if want_out else not out.strip())
        fails += 0 if ok else 1
        print(('ok  ' if ok else 'FAIL') + '  ' + title + ('' if ok else f' - rc={rc} out={out!r}'))
    print(f'RESULT {len(CASES) - fails}/{len(CASES)}')   # the count CI compares with main (scripts/fixture-counts.json)
    sys.exit(1 if fails else 0)
