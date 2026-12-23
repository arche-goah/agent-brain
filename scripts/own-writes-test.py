#!/usr/bin/env python3
"""Fixture for scripts/own-writes.py: a temp git repo with three open changes, a session-areas record naming one file
and one folder, a transcript with one shell command run in the repo. Exit 0 = all pass.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import git_sandbox  # noqa: E402,F401 - the host git config never reaches a fixture repo

HERE = os.path.dirname(os.path.abspath(__file__))
fails = total = 0


def ok(cond, name):
    global fails, total
    total += 1
    print(('  OK   ' if cond else '  FAIL ') + name)
    fails += 0 if cond else 1


tmp = os.path.realpath(tempfile.mkdtemp(prefix='own-writes-'))
repo, root = os.path.join(tmp, 'repo'), os.path.join(tmp, 'brain')
os.makedirs(os.path.join(repo, 'bench', 'rec'))
os.makedirs(os.path.join(repo, 'firmware'))
git = lambda *a: subprocess.run(['git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', *a], capture_output=True, check=True)
git('init', '-q')
for p in ('notes.md', 'bench/rec/a.csv', 'firmware/main.c'):
    open(os.path.join(repo, p), 'w', encoding='utf-8').write('x\n')
git('add', '-A')
git('commit', '-qm', 'init')
open(os.path.join(repo, 'notes.md'), 'a', encoding='utf-8').write('mine\n')            # written by the session (file in record)
os.remove(os.path.join(repo, 'bench', 'rec', 'a.csv'))               # deleted by its script, folder in record
open(os.path.join(repo, 'bench', 'rec', 'a.csv.gz'), 'w', encoding='utf-8').write('z')
open(os.path.join(repo, 'firmware', 'main.c'), 'a', encoding='utf-8').write('peer\n')  # another session's
open(os.path.join(repo, 'caf\u00e9.md'), 'w', encoding='utf-8').write('y')  # git quotes such a name unless told not to

sid = '11111111-2222-3333-4444-555555555555'
os.makedirs(os.path.join(root, '.claude-state', 'session-areas'))
json.dump({'id': sid, 'areas': {
    repo: {'at': '2026-12-08T10:00:00Z', 'root': repo, 'files': [os.path.join(repo, 'notes.md'), os.path.join(repo, 'caf\u00e9.md')]},
    os.path.join(repo, 'bench', 'rec'): {'at': '2026-12-08T10:00:00Z', 'root': repo, 'files': []},
}}, open(os.path.join(root, '.claude-state', 'session-areas', sid + '.json'), 'w', encoding='utf-8'))
tr = os.path.join(tmp, sid + '.jsonl')
with open(tr, 'w', encoding='utf-8') as f:
    f.write(json.dumps({'cwd': repo, 'message': {'role': 'assistant', 'content': [
        {'type': 'tool_use', 'id': 'x', 'name': 'Bash', 'input': {'command': 'bash bench/pack.sh'}}]}}) + '\n')
    f.write(json.dumps({'cwd': '/elsewhere', 'message': {'role': 'assistant', 'content': [
        {'type': 'tool_use', 'id': 'y', 'name': 'Bash', 'input': {'command': 'ls /elsewhere'}}]}}) + '\n')

run = lambda *extra: subprocess.run([sys.executable, os.path.join(HERE, 'own-writes.py'), repo, '--session', sid, '--root', root, *extra],
                                    capture_output=True, text=True, encoding='utf-8', env={**os.environ, 'PYTHONIOENCODING': 'utf-8'})
r = run('--transcript', tr)
out = r.stdout
ok(r.returncode == 0, 'runs, exit 0')
ok('written by this session 2' in out and ' M notes.md' in out.split('in a folder')[0] and 'caf\u00e9.md' in out.split('in a folder')[0],
   'the files of the record -> written by this session, one with an accent among them')
ok('in an area it wrote 2' in out, 'deleted a.csv and new a.csv.gz -> in a folder this session wrote')
mine_part = out.split("not in this session's record:", 1)
ok(len(mine_part) == 2 and 'firmware/main.c' in mine_part[1] and 'firmware/main.c' not in mine_part[0], 'firmware/main.c -> not in the record')
ok('in or naming this repo: 1' in out and 'bench/pack.sh' in out and '/elsewhere' not in out, 'the shell command run in the repo is listed, the other not')
sys.dont_write_bytecode = True
import importlib.util  # noqa: E402
spec = importlib.util.spec_from_file_location('own_writes', os.path.join(HERE, 'own-writes.py'))
ow = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ow)
ok(getattr(ow, 'spelled', lambda *a: [])('d:/w/repo', 'd:/w') == ['d:/w/repo', '/d/w/repo', '/cygdrive/d/w/repo', '~/repo'],
   'a drive path is looked for in the Git Bash and the Cygwin form too (Windows review of #1246)')
ok(getattr(ow, 'spelled', lambda *a: [])('/r/repo', '/h') == ['/r/repo'], 'a path without a drive has one form')
if hasattr(ow, 'named'):
    find = lambda top, home, cmd: bool(ow.named(ow.spelled(top, home)).search(ow.plain(cmd)))
    for want, cmd in ((True, 'ls /h/my repo/x'), (True, 'ls "/h/my repo"'), (True, 'cd /h/my\\ repo && ls'), (True, 'ls ~/my\\ repo'),
                      (True, 'cat "$HOME/my repo/a"'), (True, 'cat ${HOME}/my\\ repo'), (True, 'git -C="/h/my repo" log'),
                      (True, 'cd ${D:-/h/my repo}'), (True, 'make -C/h/my\\ repo all'), (False, 'ls /x-C/h/my\\ repo'),
                      (False, 'ls "/h/my repo-two/x"'), (False, 'ls "/h/my repo.old"'), (False, 'ls "/old/h/my repo"')):
        ok(find('/h/my repo', '/h', cmd) is want, f"{'names' if want else 'does not name'} the repo: {cmd}")
    ok(not find('c:/w', 'c:/users/x', 'cat /src/c/work/x.py') and find('c:/w', 'c:/users/x', 'cat /c/w/x.py'),
       'the short form of a drive path is a whole path, no piece of another')
else:
    ok(False, 'a match ends at a path boundary')
r2 = run('--transcript', tr, '--session', 'no-such-session')
ok(r2.returncode == 0 and 'NO session-areas record' in r2.stdout and 'not in its record 5' in r2.stdout, 'no record -> said so, all five unattributed')
r3 = subprocess.run([sys.executable, os.path.join(HERE, 'own-writes.py'), tmp, '--session', sid], capture_output=True, text=True)
ok(r3.returncode == 2, 'not a git repo -> exit 2')

record = os.path.join(root, '.claude-state', 'session-areas', sid + '.json')
open(record, 'w', encoding='utf-8').write('{')
r4 = run('--transcript', tr)
ok(r4.returncode == 2 and 'cannot be read' in r4.stderr, 'a broken record -> exit 2, never "not yours"')

shutil.rmtree(tmp, ignore_errors=True)
print(f'RESULT {total - fails}/{total}')
sys.exit(1 if fails else 0)
