#!/usr/bin/env python3
# Trigger: a ledger check: line of an instance, or by hand before ending a session with own PRs open
"""own-pr-waiting: own open PRs with green CI and no review that nobody was asked to review.

Why (an instance, 2026-11-29): a lab evening PR waited overnight with green CI. The merge gate wants a content
review by another instance (rules/intelligence.md, Model Routing), but no review request existed anywhere, so no
other instance knew to look. The PR sat until the operator asked why so much was open.

Reads the repos of the brain's collab-watch data (`.claude/rules/collab-watch.json`, `repo_watches[].repos`) and
the shared-memory clone it names (`shared_memory.repo`). A PR counts when it is this login's, open, older than
--hours, its checks are green and it has no review. It is "asked" when a shared-memory .md names `<repo>/pull/<n>`
or `<repo>#<n>`.

    own-pr-waiting.py [--hours 12] [--root <brain>]      rc 1 when a PR waits without a request
Env (tests): OWN_PR_WAITING_GH = the gh command as a JSON list.
"""
import json
import os
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)

GREEN = ('SUCCESS', 'NEUTRAL', 'SKIPPED')


def gh(args):
    cmd = json.loads(os.environ['OWN_PR_WAITING_GH']) if os.environ.get('OWN_PR_WAITING_GH') else ['gh']
    r = subprocess.run(cmd + args, capture_output=True, text=True,
                       encoding='utf-8')
    if r.returncode != 0:
        return None
    return json.loads(r.stdout) if r.stdout.strip() else []


def asked(shared, repo, n):
    name = repo.split('/')[1]
    needles = (f'{name}/pull/{n}', f'{repo}#{n}', f'{name}#{n}')
    for p in shared.rglob('*.md'):
        try:
            text = p.read_text(encoding='utf-8', errors='replace')
        except OSError:
            continue
        if any(x in text for x in needles):
            return True
    return False


def main(argv):
    hours = float(argv[argv.index('--hours') + 1]) if '--hours' in argv else 12
    root = Path(argv[argv.index('--root') + 1]) if '--root' in argv else Path.cwd()
    try:
        cfg = json_file.load(root / '.claude/rules/collab-watch.json')
    except json_file.Unreadable as e:
        print(f'own-pr-waiting: NOT checked - collab-watch.json unreadable ({e})')
        return 1
    if cfg is None:
        print('own-pr-waiting: NOT checked - collab-watch.json unreadable (file missing)')
        return 1
    repos = sorted({r for w in cfg.get('repo_watches') or [] for r in w.get('repos') or []})
    shared = Path(os.path.expanduser(str((cfg.get('shared_memory') or {}).get('repo') or '')))
    if not shared.is_dir():
        print(f'own-pr-waiting: NOT checked - shared-memory clone not found: {shared}')
        return 1
    bad = 0
    now = datetime.now(timezone.utc)
    for repo in repos:
        prs = gh(['pr', 'list', '-R', repo, '--author', '@me', '--state', 'open',
                  '--json', 'number,title,createdAt,reviews,statusCheckRollup'])
        if prs is None:
            print(f'own-pr-waiting: NOT checked - {repo} unreadable')
            bad += 1
            continue
        for pr in prs:
            age = (now - datetime.fromisoformat(pr['createdAt'].replace('Z', '+00:00'))).total_seconds() / 3600
            checks = pr.get('statusCheckRollup') or []
            green = bool(checks) and all((c.get('conclusion') or c.get('state')) in GREEN for c in checks)
            if age < hours or not green or pr.get('reviews'):
                continue
            ok = asked(shared, repo, pr['number'])
            bad += 0 if ok else 1
            print(f'{"asked  " if ok else "UNASKED"} {repo}#{pr["number"]} {age:.0f} h, CI green, no review - '
                  f'{pr["title"][:70]}')
    return 1 if bad else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
