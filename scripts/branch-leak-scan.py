#!/usr/bin/env python3
# Trigger: by hand or a ledger check: - every branch of a public repo, after a leak finding and before a release
"""branch-leak-scan: every branch of a PUBLIC repo, scanned for leaks in its commits - every class leak-scan knows
(watched names, private e-mail addresses, home paths, private IPs, MACs).

Why (the operator, 2026-12-05, translated: "how can the private name keep coming into the public repo? there is CI and
checks, aren't there?" - then "you must make sure it cannot happen again"): measured on the macOS instance the same day,
two branches of the public core carried the operator's private author name since 2026-11-04. CI had caught both (job
`leaks`, step "leak scan (commits)"), the PRs were closed and re-made under the neutral identity - and the branches stayed
public for a month. Nothing looked at branches whose PR was gone. This script does: it fetches every remote branch of the
given clone and runs leak-scan's commit check on what each branch carries beyond the default branch.

    branch-leak-scan.py --clone <clone of the public repo> [--base origin/main] [--names <leak-names.json>]
Exit 0 = clean, 1 = a branch carries a leak (named with the kind of finding, matches redacted), 2 = could not run (no clone, no list,
fetch failed) - never a silent 0.
"""
import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
# leak-scan's finding classes, as the report names them
KINDS = {'person': 'a watched name', 'instance': 'a watched name', 'email': 'a private e-mail address',
         'home_path': 'a home path', 'private_ip': 'a private IP address', 'mac': 'a MAC address'}


def git(clone, *a):
    # errors='replace' (round-2 review of the 2026-12-06 train): commit metadata in another encoding raised a traceback
    # with exit 1, which reads as "a leak", not as "not run"; a replaced byte cannot hide an ASCII name
    return subprocess.run(['git', '-C', str(clone), *a], capture_output=True, text=True, encoding='utf-8', errors='replace')


def main(argv):
    ap = argparse.ArgumentParser()
    ap.add_argument('--clone', required=True)
    ap.add_argument('--base', default='origin/main')
    ap.add_argument('--names', help='watch list file (default: LEAK_NAMES_JSON, else <cwd>/.claude/rules/leak-names.json)')
    a = ap.parse_args(argv)
    # the child prints its hits in the console code page on Windows (cp1252) unless told otherwise; a hit with an umlaut
    # then failed to decode and the reader crashed exactly when a leak was found (Windows review of #832, measured)
    env = dict(os.environ, PYTHONIOENCODING='utf-8')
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
    # one leak-scan over the log of every branch first: when that whole text holds no finding of ANY class leak-scan
    # knows, no branch can, and the per-branch runs are skipped (94 branches took 6.7 s per branch run, the session-start
    # budget is 5 s - measured 2026-12-05). A finding here only opens the per-branch runs; each branch is judged and
    # labelled by its own findings, never by another branch's.
    log = git(a.clone, 'log', '--remotes=origin', '--not', a.base, '--format=%an <%ae>%n%cn <%ce>%n%B')
    if log.returncode != 0:
        print(f'branch-leak-scan: NOT run - git log failed: {log.stderr.strip()[:200]}')
        return 2
    with tempfile.TemporaryDirectory() as td:
        blob = Path(td) / 'all-branches.txt'
        with open(blob, 'w', encoding='utf-8', newline='\n') as fh:
            fh.write(log.stdout)
        pre = subprocess.run([sys.executable, str(HERE / 'leak-scan.py'), '--root', str(a.clone), '--no-tree',
                              '--text', str(blob)], capture_output=True, text=True, encoding='utf-8', errors='replace', env=env)
    if pre.returncode == 0:
        print(f'branch-leak-scan: {len(refs)} branch(es) read, 0 with a leak')
        return 0
    if pre.returncode != 1:
        print(f'branch-leak-scan: NOT read - leak-scan over all branches rc={pre.returncode}')
        return 2
    hits = []
    for ref in refs:
        r = subprocess.run([sys.executable, str(HERE / 'leak-scan.py'), '--root', str(a.clone), '--no-tree',
                            '--commits', f'{a.base}..{ref}'], capture_output=True, text=True, encoding='utf-8', errors='replace', env=env)
        if r.returncode == 1:
            lines = [l for l in r.stdout.splitlines() if l.startswith('!!')]
            hits.append((ref, lines))
        elif r.returncode != 0:
            print(f'branch-leak-scan: NOT read - {ref}: leak-scan rc={r.returncode}')
            return 2
    for ref, lines in hits:
        kinds = []
        for l in lines:
            k = KINDS.get(l[4:l.find(']')] if l.startswith('!! [') else '', 'a leak')
            if k not in kinds:
                kinds.append(k)
        print(f'!! {ref} carries {" and ".join(kinds)} in {len(lines)} place(s):')
        for l in lines[:4]:
            print(f'   {l}')
        print(f'   delete it: gh api -X DELETE repos/<owner>/<repo>/git/refs/heads/{ref.split("/", 1)[1]}')
    print(f'branch-leak-scan: {len(refs)} branch(es) read, {len(hits)} with a leak')
    return 1 if hits else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
