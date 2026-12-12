#!/usr/bin/env python3
"""ci-watch-triggers.py <ref> <dir> <workflow path>... - the trigger reader of scripts/ci-watch.sh (point 11).

Each <dir>/<n>.b64 holds the base64 content of the n-th workflow file at the watched commit. Prints the workflow
paths (comma-joined) when NONE of them has a push trigger that matches <ref>; prints nothing when one may run for
it, or when a file cannot be read or parsed (a run may come: the caller keeps waiting). Stdlib only, no YAML
library: the simple `on:` forms GitHub documents (scalar, flow list, block map with branches/tags lists); any
other form counts as "may run". Fixture: scripts/ci-watch-test.sh (the ref_no_trigger cases)."""
import base64, pathlib, re, sys
ref, d, names = sys.argv[1], sys.argv[2], sys.argv[3:]

def glob(pat):  # GitHub filter patterns: ** crosses '/', * does not
    out, i = '', 0
    while i < len(pat):
        if pat.startswith('**', i): out += '.*'; i += 2
        elif pat[i] == '*': out += '[^/]*'; i += 1
        elif pat[i] == '?': out += '.'; i += 1
        else: out += re.escape(pat[i]); i += 1
    return re.compile(out + r'\Z')

def items(lines, i, indent):
    """A YAML list at lines[i]: flow form on the key line, or block '- x' lines below it."""
    key = lines[i]
    m = re.search(r':\s*\[(.*)\]\s*(#.*)?$', key)
    if m: return [x.strip().strip('"\'') for x in m.group(1).split(',') if x.strip()]
    if re.search(r':\s*\S', key.split('#')[0]): raise ValueError('scalar list')
    out = []
    for l in lines[i + 1:]:
        if not l.strip() or l.strip().startswith('#'): continue
        if len(l) - len(l.lstrip()) <= indent: break
        m = re.match(r'\s*-\s*(.+?)\s*(#.*)?$', l)
        if not m: raise ValueError('list form')
        out.append(m.group(1).strip('"\''))
    return out

def push_filters(text):
    """None = no push trigger; {} = push for every ref; else the filter lists. ValueError = not readable."""
    lines = text.splitlines()
    for i, l in enumerate(lines):
        m = re.match(r'''^(?:on|"on"|'on'|true)\s*:\s*(.*?)\s*(#.*)?$''', l)
        if not m: continue
        rest = m.group(1)
        if rest:
            evs = [x.strip().strip('"\'') for x in rest.strip('[]').split(',')]
            return {} if 'push' in evs else None
        block = []
        for l2 in lines[i + 1:]:
            if l2.strip() and not l2.startswith((' ', '\t')) and not l2.strip().startswith('#'): break
            block.append(l2)
        for j, b in enumerate(block):
            mm = re.match(r'^(\s+)push\s*:\s*(.*?)\s*(#.*)?$', b)
            if not mm: continue
            ind = len(mm.group(1))
            if mm.group(2) not in ('', '{}', 'null', '~'): raise ValueError('push value')
            f, child = {}, None
            for k, b2 in enumerate(block[j + 1:], j + 1):
                if not b2.strip() or b2.strip().startswith('#'): continue
                ind2 = len(b2) - len(b2.lstrip())
                if ind2 <= ind: break
                child = ind2 if child is None else child
                if ind2 != child: continue           # a list line of the key above
                km = re.match(r'^\s+([\w-]+)\s*:', b2)
                if not km: raise ValueError('push child')
                f[km.group(1)] = items(block, k, ind2)
            if set(f) - {'branches', 'branches-ignore', 'tags', 'tags-ignore'}: raise ValueError('paths filter')
            return f
        return None
    raise ValueError('no on: key')

def runs_for(f, ref):
    if f is None: return False
    if not f: return True
    def hit(key): return any(glob(p).match(ref) for p in f.get(key, []) if not p.startswith('!'))
    b = ('branches' in f and hit('branches')) or ('branches-ignore' in f and not hit('branches-ignore'))
    t = ('tags' in f and hit('tags')) or ('tags-ignore' in f and not hit('tags-ignore'))
    if not any(k in f for k in ('branches', 'branches-ignore')) and any(k in f for k in ('tags', 'tags-ignore')):
        return t                       # tags only: branch pushes do not run it
    if not any(k in f for k in ('tags', 'tags-ignore')) and any(k in f for k in ('branches', 'branches-ignore')):
        return b                       # branches only: tag pushes do not run it
    return b or t

for n, name in enumerate(names):
    try:
        text = base64.b64decode(pathlib.Path(d, f'{n}.b64').read_text(encoding='ascii')).decode('utf-8')
        if runs_for(push_filters(text), ref): sys.exit(0)
    except Exception:
        sys.exit(0)                    # not readable: a run may come
print(', '.join(names))
