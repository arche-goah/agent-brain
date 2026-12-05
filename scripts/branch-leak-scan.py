#!/usr/bin/env python3
"""branch-leak-scan: every branch of a PUBLIC repo, scanned for names of the watch list in its commits.

Why (the operator, 2026-12-05, translated: "how can the private name keep coming into the public repo? there is CI and
checks, aren't there?" - then "you must make sure it cannot happen again"): measured on the macOS instance the same day,
two branches of the public core carried the operator's private author name since 2026-11-04. CI had caught both (job
`leaks`, step "leak scan (commits)"), the PRs were closed and re-made under the neutral identity - and the branches stayed
public for a month. Nothing looked at branches whose PR was gone. This script does: it fetches every remote branch of the
given clone and runs leak-scan's commit check on what each branch carries beyond the default branch.

    branch-leak-scan.py --clone <clone of the public repo> [--base origin/main] [--names <leak-names.json>]
Exit 0 = clean, 1 = a branch carries a watched name (named, matches redacted), 2 = could not run (no clone, no list,
fetch failed) - never a silent 0.
"""
import argparse
import json
import os
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent


def git(clone, *a):
    return subprocess.run(['git', '-C', str(clone), *a], capture_output=True, text=True, encoding='utf-8')


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('--clone', required=True)
    ap.add_argument('--base', default='origin/main')
    ap.add_argument('--names', help='watch list file (default: LEAK_NAMES_JSON, else <cwd>/.claude/rules/leak-names.json)')
    a = ap.parse_args(argv)
    env = dict(os.environ)
    names = a.names or str(Path.cwd() / '.claude/rules/leak-names.json')
    if not env.get('LEAK_NAMES_JSON'):
        try:
            env['LEAK_NAMES_JSON'] = Path(names).read_text(encoding='utf-8')
        except OSError:
            print(f'branch-leak-scan: NOT run - no watch list ({names}, LEAK_NAMES_JSON empty)')
            return 2
    f = git(a.clone, 'fetch', '-q', '--prune', 'origin', '+refs/heads/*:refs/remotes/origin/*')
    if f.returncode != 0:
        print(f'branch-leak-scan: NOT run - fetch failed: {f.stderr.strip()[:200]}')
        return 2
    refs = [r for r in git(a.clone, 'for-each-ref', '--format=%(refname:short)', 'refs/remotes/origin').stdout.split()
            if r not in (a.base, 'origin/HEAD', 'origin')]
    # one git log over every branch first: a text that names nobody of the list needs no per-branch leak-scan (94 branches
    # took 6.7 s per branch run, the session-start budget is 5 s - measured 2026-12-05)
    try:
        wl = json.loads(env['LEAK_NAMES_JSON'])
        words = [str(w).casefold() for k in ('names', 'instances') for w in (wl.get(k) or []) if str(w).strip()]
    except ValueError:
        words = []
    if words:
        blob = git(a.clone, 'log', '--remotes=origin', '--not', a.base, '--format=%an%n%ae%n%cn%n%ce%n%B').stdout.casefold()
        if not any(w in blob for w in words):
            print(f'branch-leak-scan: {len(refs)} branch(es) read, 0 with a watched name')
            return 0
    hits = []
    for ref in refs:
        r = subprocess.run([sys.executable, str(HERE / 'leak-scan.py'), '--root', str(a.clone), '--no-tree',
                            '--commits', f'{a.base}..{ref}'], capture_output=True, text=True, encoding='utf-8', env=env)
        if r.returncode == 1:
            lines = [l for l in r.stdout.splitlines() if l.startswith('!!')]
            hits.append((ref, lines))
        elif r.returncode != 0:
            print(f'branch-leak-scan: NOT read - {ref}: leak-scan rc={r.returncode}')
            return 2
    for ref, lines in hits:
        print(f'!! {ref} carries a watched name in {len(lines)} place(s):')
        for l in lines[:4]:
            print(f'   {l}')
        print(f'   delete it: gh api -X DELETE repos/<owner>/<repo>/git/refs/heads/{ref.split("/", 1)[1]}')
    print(f'branch-leak-scan: {len(refs)} branch(es) read, {len(hits)} with a watched name')
    return 1 if hits else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
