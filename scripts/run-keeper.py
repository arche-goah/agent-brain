#!/usr/bin/env python3
"""run-keeper.py - keeps a long queue run alive from OUTSIDE Claude: restarts its driver when it died, independent of
any session, and never takes the machine away from the operator.

Why (an instance, 2026-12-09): a priority render queue was stopped by the agent for another task; the other task's
server never came up, a background wait without a limit waited 8.5 h, nothing woke the session, the GPU stood idle all
night. loop-watchdog.sh guards a SESSION's heartbeat and only reports; nothing restarted a run whose driver had died.
This script is the outside half: the OS scheduler runs it every 10 min, it measures and acts by files and processes.

Registry: <brain>/.claude-state/runs.json - a list; a driver registers itself (no git churn, state not config):
  {"name": "...", "order": "<the operator's words>", "priority": "...",
   "queue": "<queue.json: [{name, folder}] - an item is done when <folder>/<done_file> exists>",
   "done_file": "work/done.txt", "process_match": "<words that must all be argv file names of the driver>",
   "start": ["<python>", "-u", "<driver.py>", "queue.json"], "cwd": "...", "journal": "<append-only log>",
   "progress": "<file the driver touches while it works>", "paused": {"until": "YYYY-MM-DD HH:MM", "word": "..."}}
Decision per run, in this order:
  nothing open                      -> done
  paused (the operator's word)      -> start nothing; {"until"} expires; a bare true counts PAUSE_MAX from first seen
  driver running                    -> ok, or a STALLED line when progress has not moved for STALL_AFTER
  gave up                           -> RESTART_MAX starts within RESTART_WINDOW without a newly done item: no restart
                                       until an item is done (a broken item, a driver that ends at once) - one line
  a foreign GPU program is working  -> a listed program runs AND GPU >= GPU_BUSY % without our driver: do not start
                                       (the operator works); open but idle: start
  otherwise                         -> start, remember the time; GRACE against a double start
"Running" = a python process whose argv file names contain every word of process_match - never a text search over all
command lines (measured 2026-12-09: the keeper's own start, a path with spaces in quotes, missed a plain substring
pattern = a second driver every pass; any shell holding the pattern text counted as the driver).
A second pass at the same time exits at once (lock file, stale after 15 min). Every pass writes one line to
.claude-state/run-keeper.log - that line is the keeper's own pulse.

Install (one of):
  Windows:  schtasks /Create /TN brain-run-keeper /SC MINUTE /MO 10 /TR "<pythonw.exe> -I <brain>\\core\\scripts\\run-keeper.py"
  macOS/Linux (cron):  */10 * * * * python3 -I <brain>/core/scripts/run-keeper.py
Usage: python3 scripts/run-keeper.py [--selftest] [--dry]
"""
import json, os, pathlib, shlex, subprocess, sys, time

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import json_file  # noqa: E402 - the one JSON reader (BOM-safe; a broken file is named, not read as absent)
ROOT = HERE.parent.parent if HERE.parent.name == 'core' else HERE.parent   # brain root when mounted as core/
STATE = ROOT / '.claude-state'
REGISTRY, LOG, MEMO, LOCK = STATE / 'runs.json', STATE / 'run-keeper.log', STATE / 'run-keeper-state.json', STATE / 'run-keeper.lock'
STALL_AFTER, GRACE = 40 * 60, 5 * 60
RESTART_WINDOW, RESTART_MAX = 90 * 60, 3
PAUSE_MAX, GPU_BUSY = 4 * 3600, 30
GPU_PROGRAMS = {'touchdesigner': 'TouchDesigner', 'houdini': 'Houdini', 'happrentice': 'Houdini', 'hindie': 'Houdini',
                'resolve': 'DaVinci Resolve', 'davinci': 'DaVinci Resolve', 'blender': 'Blender', 'unrealeditor': 'Unreal'}


def now():
    return time.strftime('%Y-%m-%d %H:%M:%S')


def items(run):
    return json.loads(pathlib.Path(run['queue']).read_text(encoding='utf-8-sig'))


def open_items(run):
    done = run.get('done_file', 'work/done.txt')
    return [e['name'] for e in items(run) if not (pathlib.Path(e['folder']) / done).exists()]


def processes():
    """[(image name, command line)] of every process."""
    if os.name == 'nt':
        r = subprocess.run(['powershell', '-NoProfile', '-Command',
                            'Get-CimInstance Win32_Process | Select-Object Name,CommandLine | ConvertTo-Json -Compress'],
                           capture_output=True, text=True, encoding='utf-8', errors='replace', timeout=60,
                           creationflags=0x08000000)
        return [(p.get('Name') or '', p.get('CommandLine') or '') for p in json.loads(r.stdout or '[]')]
    # args= only: macOS truncates comm= (a Python driver read as "Ce"), so the image name comes from argv[0]
    # (review 2026-12-09, macOS instance: a running driver was never seen, a second one started every pass).
    r = subprocess.run(['ps', '-axo', 'args='], capture_output=True, text=True, timeout=60)
    return [(posix_name(line), line.strip()) for line in r.stdout.splitlines() if line.strip()]


def posix_name(args_line):
    """Image name of a POSIX process from its args line: argv[0]'s base name (a framework python reads as python3.x)."""
    first = args_line.strip().split(None, 1)[0] if args_line.strip() else ''
    return os.path.basename(first)


def argv_names(cmdline):
    try:
        parts = shlex.split(cmdline, posix=False)
    except ValueError:
        parts = cmdline.split()
    return [pathlib.PureWindowsPath(p.strip('"\'')).name.lower() for p in parts]


def driver_running(run, procs):
    words = [w.lower() for w in run['process_match'].split()]
    return any(name.lower().startswith('python') and all(w in argv_names(cmd) for w in words) for name, cmd in procs)


def foreign_gpu(procs):
    return sorted({v for name, _ in procs for k, v in GPU_PROGRAMS.items() if name.lower().startswith(k)})


def gpu():
    try:
        r = subprocess.run(['nvidia-smi', '--query-gpu=utilization.gpu,memory.used', '--format=csv,noheader,nounits'],
                           capture_output=True, text=True, timeout=30)
        u, m = r.stdout.strip().split(',')[:2]
        return int(u), int(m)
    except Exception:
        return None, None


def journal(run, text):
    if run.get('journal'):
        with open(run['journal'], 'a', encoding='utf-8') as f:
            f.write(f'{now()} RUN-KEEPER {text}\n')


def pause_active(run, st, t):
    p = run.get('paused')
    if not p:
        st.pop('pause_seen', None)
        return None
    bad = None
    if isinstance(p, dict) and p.get('until'):
        try:
            until = time.mktime(time.strptime(p['until'], '%Y-%m-%d %H:%M'))
        except (ValueError, TypeError, OverflowError):
            until, bad = None, p['until']
        if until is not None:
            return f'paused until {p["until"]} ({p.get("word", "no word")})' if t < until else None
    first = 'pause_seen' not in st
    seen = st.setdefault('pause_seen', t)
    if bad is not None:
        # an unreadable end keeps the operator's pause (safe default), bounded by PAUSE_MAX
        if first:
            journal(run, f'pause end unreadable: {bad}')
        return f'pause end unreadable: {bad} (pause kept, expires after {PAUSE_MAX // 3600} h)' if t - seen < PAUSE_MAX else None
    return f'paused without an end (expires after {PAUSE_MAX // 3600} h)' if t - seen < PAUSE_MAX else None


def one_pass(runs, procs, g, memo, dry=False, start=None, t=None):
    t = t or time.time()
    report = []
    for run in runs:
        if not run.get('queue'):
            continue
        name = run.get('name', '?')
        st = memo.setdefault(name, {})
        try:
            todo = open_items(run)
            done_n = len(items(run)) - len(todo)
        except Exception as ex:
            report.append(f'{name}: queue unreadable ({ex})'); continue
        if not todo:
            report.append(f'{name}: done, nothing open'); continue
        if st.get('done_n') != done_n:   # progress resets the restart count and a give-up
            st.update(done_n=done_n, starts=[], gave_up=False)
        pause = pause_active(run, st, t)
        if pause:
            report.append(f'{name}: {len(todo)} open, {pause} - nothing started'); continue
        if driver_running(run, procs):
            pf = run.get('progress')
            age = t - os.path.getmtime(pf) if pf and os.path.exists(pf) else 0
            if age > STALL_AFTER:
                text = f'STALLED? progress unchanged for {int(age // 60)} min, driver running, GPU {g[0]} %'
                if not dry:
                    journal(run, text)
                report.append(f'{name}: {text}'); continue
            report.append(f'{name}: running, {len(todo)} open, GPU {g[0]} %'); continue
        starts = [s for s in st.get('starts', []) if t - s < RESTART_WINDOW]
        st['starts'] = starts
        if starts and t - starts[-1] < GRACE:
            report.append(f'{name}: started {int((t - starts[-1]) // 60)} min ago, driver not visible yet - grace'); continue
        if st.get('gave_up') or len(starts) >= RESTART_MAX:
            text = f'GAVE UP: {len(starts)} restarts in {RESTART_WINDOW // 60} min without a newly done item, {len(todo)} open - needs a look'
            if not st.get('gave_up') and not dry:
                journal(run, text)
            st['gave_up'] = True
            report.append(f'{name}: {text}'); continue
        foreign = foreign_gpu(procs)
        # GPU load not measurable (no nvidia-smi, e.g. macOS): an open GPU program counts as working - the operator's
        # work wins over a restart that cannot prove the GPU is idle (review 2026-12-09, macOS instance).
        if foreign and (g[0] is None or g[0] >= GPU_BUSY):
            load = 'not measurable' if g[0] is None else f'{g[0]} %'
            text = f'not started: {", ".join(foreign)} is working on the GPU ({load}), {len(todo)} open'
            if st.get('gpu_busy') != text and not dry:
                journal(run, text)
            st['gpu_busy'] = text
            report.append(f'{name}: {text}'); continue
        st.pop('gpu_busy', None)
        text = (f'driver was down, {len(todo)} open, GPU {g[0]} % / {g[1]} MiB'
                + (f', {", ".join(foreign)} open but idle' if foreign else '') + ' - restarted')
        if not dry:
            (start or launch)(run)
            journal(run, text)
            st['starts'] = starts + [t]
        report.append(f'{name}: {text}')
    return report


def launch(run):
    cwd = run.get('cwd') or str(pathlib.Path(run['queue']).parent)
    out = open(pathlib.Path(cwd) / 'run.log', 'a', encoding='utf-8')
    err = open(pathlib.Path(cwd) / 'run-error.log', 'a', encoding='utf-8')
    # CREATE_NO_WINDOW, not a detached process: the driver's console children (ffmpeg, git, python) inherit its hidden
    # console instead of opening one window each on the operator's screen (docs/os-traps.md OS-18).
    flags = getattr(subprocess, 'CREATE_NO_WINDOW', 0) | getattr(subprocess, 'CREATE_NEW_PROCESS_GROUP', 0)
    subprocess.Popen(run['start'], cwd=cwd, stdout=out, stderr=err, creationflags=flags,
                     start_new_session=(os.name != 'nt'))


def take_lock(lock):
    try:
        if lock.exists() and time.time() - lock.stat().st_mtime > 15 * 60:
            lock.unlink()
        fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.write(fd, str(os.getpid()).encode())
        os.close(fd)
        return True
    except FileExistsError:
        return False


def selftest():
    import tempfile
    d = pathlib.Path(tempfile.mkdtemp())
    for n in 'abc':
        (d / n / 'work').mkdir(parents=True)
    (d / 'a' / 'work' / 'done.txt').write_bytes(b'x')
    q = d / 'q.json'
    q.write_bytes(json.dumps([{'name': n, 'folder': str(d / n)} for n in 'abc']).encode())
    j = d / 'journal.log'
    run = {'name': 't', 'queue': str(q), 'process_match': 'driver.py q.json', 'journal': str(j),
           'start': [r'C:\Users\X Y\Python311\python.exe', '-u', r'D:\a b\tools\driver.py', 'q.json']}
    own = ('python.exe', subprocess.list2cmdline(run['start']))
    shell = ('bash.exe', 'bash -c "grep driver.py q.json"')
    started = []
    s = lambda r: started.append(1)
    T = 1_000_000.0
    assert driver_running(run, [own]), 'own start (quoted path with spaces) must be seen - else a double start'
    assert driver_running(run, [('python3', 'python3 -u ../tools/driver.py q.json')])
    assert not driver_running(run, [shell]), 'a shell holding the text is no driver'
    assert not driver_running(run, [('python.exe', 'python driver.py other.json')]), 'another queue is no driver'
    mac = '/Library/Frameworks/Python.framework/Versions/3.12/bin/python3.12 -u /opt/tools/driver.py q.json'
    assert driver_running(run, [(posix_name(mac), mac)]), 'macOS args= line: argv[0] base name, not truncated comm'
    assert one_pass([run], [('TouchDesigner', '')], (None, None), {}, start=lambda r: None, t=1.0)[0].startswith('t: not started'), \
        'GPU not measurable and a GPU program open: no start'
    m = {}
    r = one_pass([run], [shell], (3, 1000), m, start=s, t=T)
    assert started == [1] and 'restarted' in r[0], r
    r = one_pass([run], [], (3, 1000), m, start=s, t=T + 60)
    assert started == [1] and 'grace' in r[0], r
    r = one_pass([run], [own], (90, 20000), m, start=s, t=T + 600)
    assert started == [1] and 'running, 2 open' in r[0], r
    for k in range(1, 6):   # a driver that dies at once: three starts, then one GAVE UP line
        one_pass([run], [], (0, 0), m, start=s, t=T + 600 * k + 600)
    assert len(started) == 3, started
    assert j.read_text(encoding='utf-8').count('GAVE UP') == 1
    (d / 'b' / 'work' / 'done.txt').write_bytes(b'x')
    r = one_pass([run], [], (0, 0), m, start=s, t=T + 9000)
    assert len(started) == 4 and 'restarted' in r[0], r
    m2 = {}
    r = one_pass([run], [('TouchDesigner.exe', '')], (85, 9000), m2, start=s, t=T)
    assert len(started) == 4 and 'TouchDesigner is working' in r[0], r
    r = one_pass([run], [('houdinifx.exe', '')], (0, 900), m2, start=s, t=T + 600)
    assert len(started) == 5 and 'idle' in r[0], r
    p = dict(run, paused={'word': 'I need the GPU', 'until': time.strftime('%Y-%m-%d %H:%M', time.localtime(T + 3600))})
    m3 = {}
    r = one_pass([p], [], (0, 0), m3, start=s, t=T)
    assert len(started) == 5 and 'paused until' in r[0], r
    r = one_pass([p], [], (0, 0), m3, start=s, t=T + 7200)
    assert len(started) == 6, r
    m4 = {}
    r = one_pass([dict(run, paused=True)], [], (0, 0), m4, start=s, t=T)
    assert len(started) == 6 and 'without an end' in r[0], r
    r = one_pass([dict(run, paused=True)], [], (0, 0), m4, start=s, t=T + PAUSE_MAX + 1)
    assert len(started) == 7, r
    assert foreign_gpu([('DaVinci', '')]) == ['DaVinci Resolve']  # macOS argv[0] of Resolve
    for bad in ('2026-12-10 25:00', '10.12.2026 23:00'):
        mb = {}
        pb = dict(run, paused={'word': 'I need the GPU', 'until': bad})
        r = one_pass([pb], [], (0, 0), mb, start=s, t=T)
        assert len(started) == 7 and 'pause end unreadable' in r[0] and bad in r[0], (bad, r)
        r = one_pass([pb], [], (0, 0), mb, start=s, t=T + PAUSE_MAX + 1)
        assert len(started) == 8, r
        started.pop()
    (d / 'c' / 'work' / 'done.txt').write_bytes(b'x')
    r = one_pass([run], [], (0, 0), {}, start=s, t=T)
    assert len(started) == 7 and 'done' in r[0], r
    lock = d / 'k.lock'
    assert take_lock(lock) and not take_lock(lock), 'a second pass at the same time must exit'
    os.utime(lock, (T, T))
    assert take_lock(lock), 'a stale lock is taken over'
    print('selftest ok')


if __name__ == '__main__':
    # An unknown argument is the usage, never a pass: `--help` ran a LIVE keeper pass (it can start a registered
    # driver) - macOS self-review of release 2.1.12, 2026-12-10.
    unknown = [a for a in sys.argv[1:] if a not in ('--selftest', '--dry')]
    if unknown:
        print(f'run-keeper: unknown argument(s) {" ".join(unknown)} - nothing done', file=sys.stderr)
        print(next(x.strip() for x in __doc__.splitlines() if x.startswith('Usage:')), file=sys.stderr)
        sys.exit(2)
    if '--selftest' in sys.argv:
        selftest(); sys.exit(0)
    dry = '--dry' in sys.argv
    STATE.mkdir(exist_ok=True)
    if not take_lock(LOCK):
        sys.exit(0)
    try:
        runs = json.loads(REGISTRY.read_text(encoding='utf-8-sig')) if REGISTRY.exists() else []
        memo = json_file.load(MEMO, {})
        g = gpu()
        report = one_pass(runs, processes(), g, memo, dry=dry)
        if not dry:   # a dry pass writes nothing: the log line is the scheduler's pulse
            MEMO.write_bytes(json.dumps(memo, ensure_ascii=False, indent=1).encode('utf-8'))   # bytes: LF on every OS (os-traps OS-2)
            with open(LOG, 'a', encoding='utf-8') as f:
                f.write(f'{now()} GPU {g[0]} % / {g[1]} MiB | ' + ' | '.join(report or ['no run registered']) + '\n')
        print('\n'.join(report or ['no run registered']))
    finally:
        LOCK.unlink(missing_ok=True)
