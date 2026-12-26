#!/usr/bin/env python3
"""own-writes.py - split a repo's open changes into what THIS session wrote and what it did not.

WHY (macOS instance 2026-12-05): a session close said a neighbour repo's open changes "belong to other sessions" while its
own scripts had written part of them; nothing it read could tell the two apart. As a local script 36
sessions ran it from 2026-12-08 to 2026-12-22. Used by skill session-close, step 4.

Sources, both written by the harness or a hook, none rebuilt from prose:
  1. the session's record of core/helpers/session-areas.cjs, `.claude-state/session-areas/<session id>.json`:
     every file a Write/Edit/MultiEdit/NotebookEdit touched, and the files of its `git commit` calls;
  2. the session's transcript: the shell commands it ran IN or NAMING the repo. session-areas does not see what a
     shell command or a script writes (measured 2026-12-08: only `git commit` is derived from a shell call), so
     these commands are listed for reading - "not in this session's record" is no proof of "another session".

  own-writes.py <repo> [--session <id>] [--root <brain>] [--transcript <file.jsonl>]
     session default: $CLAUDE_CODE_SESSION_ID, else $CLAUDE_SESSION_ID; root default: this brain (project_dir.py).
Exit 0 = ran, 2 = not a git repo or no session id. Fixture: scripts/own-writes-test.py
"""
import argparse
import glob
import json
import os
import re
import subprocess
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import json_file  # noqa: E402  (the one reader of a brain's JSON)
from project_dir import resolve_project_dir  # noqa: E402

# A command that starts with a pure read and holds no redirect, sed -i, rm, mv, cp, tee or script run is left out.
READ_ONLY = re.compile(r'^\s*(?:grep|rg|ls|cat|head|tail|wc|find|stat|file|gh\s+(?:pr|issue|run)\s+(?:list|view|diff|checks)|'
                       r'git\s+(?:-C\s+(?:"[^"]*"|\S+)\s+)?(?:log|status|diff|show|ls-files|blame|rev-parse))\b'
                       r'(?!.*(?:>|\bsed\s+-i|\brm\b|\bmv\b|\bcp\b|\btee\b|\bpython3?\b|\bbash\b|\bnode\b|\bsh\b|&&\s*cd\b))')
WRITE_LIKE = re.compile(r'\.sh\b|\.py\b|\.cjs\b|\.js\b|>|\bsed\s+-i|\brm\b|\bmv\b|\bcp\b|\btee\b|\bgit\s+(?:-C\s+(?:"[^"]*"|\S+)\s+)?(?:checkout|restore|reset|apply|mv|rm)\b')


def real(p):
    """One form for every path, so git's, the record's and the transcript's compare (Windows: case and slashes)."""
    return os.path.normcase(os.path.realpath(os.path.expanduser(p))).replace(os.sep, '/')


def status_paths(repo):
    out = subprocess.run(['git', '-C', repo, '-c', 'core.quotePath=false', 'status', '--porcelain', '--untracked-files=all'],
                         capture_output=True, text=True, encoding='utf-8', errors='replace')
    if out.returncode != 0:
        return None
    rows = []
    for line in out.stdout.splitlines():
        if len(line) < 4:
            continue
        p = line[3:].split(' -> ')[-1].strip('"')
        rows.append((line[:2], p))
    return rows


def own_record(root, sid):
    rec = json_file.load(os.path.join(root, '.claude-state', 'session-areas', sid + '.json'))
    if not isinstance(rec, dict):
        return None, None
    files, areas = set(), set()
    for area, v in (rec.get('areas') or {}).items():
        if (v or {}).get('root') and real(area) != real(v['root']):
            areas.add(real(area))
        for f in (v or {}).get('files') or []:
            files.add(real(f))
    return files, areas


def spelled(top, home):
    """The ways a command writes the folder `top`: as it is, a drive also as Git Bash and Cygwin write it, and under ~."""
    forms = [top]
    if re.match(r'[a-z]:/', top):   # 888 of 10,750 Bash commands of a Windows brain carry the /c/ form (review of #1246)
        forms += [f'/{top[0]}{top[2:]}', f'/cygdrive/{top[0]}{top[2:]}']
    return forms + (['~' + top[len(home):]] if top.startswith(home + '/') else [])


def named(forms):
    """A finder for the folder in one of its spellings, as a whole path: `/w/repo` is not `/w/repo-two`, and `/c/w` not a part
    of `/src/c/work` (reviews of #1266). `${D:-/w/repo}` and `make -C/w/repo` put it right behind a word (#1274)."""
    return re.compile(r'(?:(?<![\w.~/-])|(?<=:-)|(?<=\s-[Cc]))(?:' + '|'.join(re.escape(f) for f in forms) + r')(?![\w.~-])')


def plain(cmd):
    """The command as the shell means its paths: `my\\ repo` holds a blank, $HOME is ~."""
    return re.sub(r'\$HOME\b|\$\{HOME\}', '~', cmd.replace('\\ ', ' '))


def shell_commands(transcript, repo):
    """Bash calls of the session that ran inside the repo (record cwd) or name its path."""
    hits = []
    home, top = real('~'), real(repo)
    here = named(spelled(top, home) + [os.path.normcase(repo).replace(os.sep, '/')])
    try:
        fh = open(transcript, encoding='utf-8', errors='replace')
    except OSError:
        return None
    with fh:
        for line in fh:
            if '"tool_use"' not in line:
                continue
            try:
                d = json.loads(line)
            except ValueError:
                continue
            content = (d.get('message') or {}).get('content')
            if not isinstance(content, list):
                continue
            cwd = real(d['cwd']) if d.get('cwd') else ''
            for b in content:
                if isinstance(b, dict) and b.get('type') == 'tool_use' and b.get('name') in ('Bash', 'PowerShell'):
                    cmd = str((b.get('input') or {}).get('command', ''))
                    names = bool(here.search(os.path.normcase(plain(cmd)).replace(os.sep, '/')))
                    if (names or cwd == top or cwd.startswith(top + '/')) and not READ_ONLY.match(cmd):
                        hits.append(cmd)
    return list(dict.fromkeys(hits))


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('repo')
    ap.add_argument('--session', default=os.environ.get('CLAUDE_CODE_SESSION_ID') or os.environ.get('CLAUDE_SESSION_ID', ''))
    ap.add_argument('--root', default=resolve_project_dir())
    ap.add_argument('--transcript', default='')
    ap.add_argument('--all-commands', action='store_true')
    a = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")   # file names in any language, also into a file on Windows
    sys.stderr.reconfigure(encoding="utf-8")
    repo = os.path.abspath(os.path.expanduser(a.repo))
    rows = status_paths(repo)
    if rows is None:
        print(f'own-writes: {repo} is not a git repo', file=sys.stderr)
        return 2
    if not a.session:
        print('own-writes: no session id (--session or CLAUDE_CODE_SESSION_ID)', file=sys.stderr)
        return 2
    try:
        files, areas = own_record(a.root, a.session)
    except json_file.Unreadable as e:
        print(f'own-writes: {e}', file=sys.stderr)
        return 2
    mine, near, other = [], [], []
    for st, p in rows:
        ap_ = real(os.path.join(repo, p))
        if files and ap_ in files:
            mine.append((st, p))
        elif areas and any(ap_.startswith(x + '/') for x in areas):
            near.append((st, p))
        else:
            other.append((st, p))
    tr = a.transcript or next(iter(glob.glob(os.path.join(os.environ.get('CLAUDE_CONFIG_DIR') or os.path.expanduser('~/.claude'), 'projects', '*', f'{a.session}.jsonl'))), '')
    cmds = shell_commands(tr, repo) if tr else None
    print(f'own-writes: {repo} · {len(rows)} open · written by this session {len(mine)} · in an area it wrote '
          f'{len(near)} · not in its record {len(other)}'
          + ('' if files is not None else ' · NO session-areas record (pid gone or nothing written)'))
    for title, group in (('written by this session (session-areas record):', mine),
                         ('in a folder this session wrote, file not recorded:', near),
                         ('not in this session\'s record:', other)):
        if group:
            print(title)
            for st, p in group[:40]:
                print(f'  {st} {p}')
            if len(group) > 40:
                print(f'  … {len(group) - 40} more')
    if cmds is None:
        print('shell commands: transcript not found - shell writes of this session are unknown')
    elif cmds:
        print(f'shell commands of this session in or naming this repo: {len(cmds)} - their writes are NOT in the '
              f'record; read them before calling any open change another session\'s:')
        # script runs and file-changing commands first: they write what no record sees (pack.sh in the incident)
        cmds.sort(key=lambda c: 0 if WRITE_LIKE.search(c) else 1)
        shown = cmds if a.all_commands else cmds[:15]
        for c in shown:
            print('  $ ' + ' '.join(c.split())[:200])
        if len(cmds) > len(shown):
            print(f'  … {len(cmds) - len(shown)} more (--all-commands)')
    else:
        print('shell commands of this session in or naming this repo: 0')
    return 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
