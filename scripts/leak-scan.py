#!/usr/bin/env python3
"""Instance-data leak scan — blocking, deterministic, stdlib, no network.

WHY this exists as a script and not as a habit: this repository was cut fresh out of a
private working repo precisely because a history cannot be cleaned (see the public-repo
guide). The cut was verified once by hand — 281 replacements, then 0 hits. A one-time
verification protects commit 1 and nothing after it. This runs on every push.

Classes it refuses:
  private IPv4   RFC1918 and CGNAT — a real address from someone's network
  MAC            hardware identity
  home paths     /Users/<name>, /home/<name> — leaks a person and a machine layout
  email          any address outside the GitHub noreply forms and the reserved example
                 domains — a private address is an identity that cannot be rotated
  people         names from the watch list (see _instance_list)
  instances      show, venue and rig names from the watch list

Three surfaces, because a file scan alone let a cut repo fill up again (measured 2026-10-18
before the second cut: 84 commits with a private author address, 22 messages and 164 file
versions naming people — none of it in a working-tree file the scan would have seen):
  the tree         every file (default)
  --commits RANGE  author and committer address of every commit in RANGE, and its message
  --text FILE      free text — a pull request's title and body, a comment

Watch list in CI: a shared repo cannot carry the names in clear text (a guard that ships
its list tells the world whom it protects), so CI hands it in through the secret
LEAK_NAMES_JSON (same shape as the file). Matches from that source are printed redacted —
CI logs of a public repo are public. LEAK_NAMES_REQUIRED=1 makes a missing list a failure
(exit 2) instead of a silent pass: the first cut lived for weeks with CI green because the
names check had no list there.

Deliberately allowed: loopback, 0.0.0.0, the RFC 5737 documentation ranges (192.0.2.x,
198.51.100.x, 203.0.113.x) and RFC 3849 (2001:db8::) — those exist to be written down. Also the base
addresses of the three RFC1918 ranges, bare or with the range's own prefix (10.0.0.0/8, 172.16.0.0/12,
192.168.0.0/16): they name the range, nobody's network. A narrower prefix is a finding.

Usage: scripts/leak-scan.py [--json] [--root DIR] [--only PATH ...] [--commits RANGE] [--text FILE ...]
Exit 0 = clean, 1 = findings, 2 = bad --root, or no watch list while LEAK_NAMES_REQUIRED=1.
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKIP_DIRS = {".git", "node_modules", "__pycache__", ".venv", "venv"}
SKIP_SUFFIX = {".png", ".jpg", ".jpeg", ".gif", ".pdf", ".zip", ".gz", ".ico", ".woff",
               ".woff2", ".ttf", ".mp4", ".mov", ".wav"}

# Names that must never appear — loaded from the INSTANCE, never carried here
# (public-readiness sweep 2026-08-13: a guard that ships its own watch list in
# clear text tells the world exactly whom it protects). Each brain keeps its list
# in .claude/rules/leak-names.json at the scan root:
#   {"names": ["..."], "instances": ["..."]}
# Core and suite CI get the list from the secret LEAK_NAMES_JSON (docstring). The old note
# here said person names "simply cannot occur in shared repos" — refuted by the history of
# this very repo.
REDACT = False  # set when the list came from the environment: never echo it into a log


def _instance_list(root):
    import json as _json
    import os as _os
    global REDACT
    names, instances = [], []
    sources = []
    try:
        with open(root / ".claude/rules/leak-names.json", encoding="utf-8") as f:
            sources.append(_json.load(f))
    except Exception:
        pass
    env = _os.environ.get("LEAK_NAMES_JSON", "").strip()
    if env:
        try:
            sources.append(_json.loads(env))
            REDACT = True
        except ValueError:
            print("leak-scan: LEAK_NAMES_JSON is not valid JSON", file=sys.stderr)
    for d in sources:
        names += [str(n).lower() for n in d.get("names", []) if str(n).strip()]
        instances += [str(i).lower() for i in d.get("instances", []) if str(i).strip()]
        ACCOUNTS.extend(str(a) for a in d.get("accounts", []) if str(a).strip())
    NAMES_ALL[:] = names + instances
    return (names, instances)


# GitHub logins of the collaborators (`accounts` in the list). A login is the public account
# every PR and comment already shows, and the noreply address carries it; a person name that
# is part of a login ("<name>-lights") is not a leak of the name. Masked before matching.
ACCOUNTS: list[str] = []


def mask_accounts(text: str, accounts, names=()) -> str:
    """The ONE mask rule for a collaborator's login, read by leak-scan, the pre-push hook (imports it) and the
    public-text guard (its JS copy is held equal to this by scripts/test-public-text-guard.sh). A login masks only as a
    whole word; an account equal to a watched name masks nothing - the list says which login is public, never which
    name is free (review of #1051, Windows instance)."""
    bare = {str(n).casefold() for n in names}
    for a in accounts:
        if str(a).casefold() in bare:
            continue
        text = re.sub(rf"(?<![\w-]){re.escape(str(a))}(?![\w-])", "<account>", text, flags=re.I)
    return text


NAMES_ALL: list[str] = []


def _mask_accounts(line: str) -> str:
    return mask_accounts(line, ACCOUNTS, NAMES_ALL)


# /Users/Shared is a real macOS system path used for IPC with the console, not a
# person's home directory.
# The Windows spelling is scanned too since 2026-12-08; the core's docs name its traps with placeholders behind a
# backslash or a drive (`C:\Users\First Last`, an 8.3 `ABCDEF~1`, `x`, `...`, `someone`), and Windows has two folders of its own there.
# Those whole names, never a prefix of a longer one, are no person; a full stop behind one ends the sentence.
ALLOWED_PATHS = re.compile(r"^(?:[A-Za-z]:)?(?:[\\/]{1,2}[Uu]sers[\\/]{1,2}Shared"
                           r"|(?:(?<=:)[\\/]{1,2}|\\{1,2})[Uu]sers[\\/]{1,2}(?:[A-Za-z]|\.{3}|First|ABCDEF|someone|username|Public|Default))\.*$")

# RFC 7042 reserves 00:00:5E:00:53:xx for documentation. An example MAC has to be
# written down somewhere, and this is the range that exists for it.
ALLOWED_MACS = re.compile(r"^(?:[0-9A-F]{2}[:-])?00([:-])00(?:\1)5E\1(?:00\1)53\1", re.I)

# Two RFC1918 addresses stay allowed here because they are technical CONSTANTS, not
# somebody's network: 172.17.0.1 is Docker's default bridge gateway, and 192.168.88.1 is
# MikroTik's factory default address — the address a fresh board answers on, which is
# the entire point of the bootstrap example. Rewriting them to a documentation range
# would make the documentation wrong.
# The base addresses of the three RFC1918 ranges name the ranges themselves (a firewall rule, a doc sentence), nobody's
# network; exactly these three, bare or with the range's own prefix or dotted mask - a narrower one (/24) names a subnet.
RANGE_BASES = re.compile(r"(?:10\.0\.0\.0(?:/8|/255\.0\.0\.0)?|172\.16\.0\.0(?:/12|/255\.240\.0\.0)?|192\.168\.0\.0(?:/16|/255\.255\.0\.0)?)(?!\.?\d|/\d)")
ALLOWED_IPS = re.compile(
    r"^(127\.|0\.0\.0\.0|255\.|192\.0\.2\.|198\.51\.100\.|203\.0\.113\.|"
    r"224\.|239\.|2\.4\.|1\.0\.0\.0|1\.1\.1\.1|172\.17\.0\.1$|192\.168\.88\.1$)"
)

CHECKS = [
    # 10/8 needs THREE more octets. The first version of this line wrote \d.\d and
    # matched the version string "10.2.0" in package-lock.json — a scanner that cries
    # wolf on a lockfile is a scanner nobody runs.
    ("private_ip", re.compile(
        r"\b(?:10(?:\.\d{1,3}){3}"
        r"|192\.168(?:\.\d{1,3}){2}"
        r"|172\.(?:1[6-9]|2\d|3[01])(?:\.\d{1,3}){2}"
        r"|100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])(?:\.\d{1,3}){2})\b")),
    # Windows spellings too (weak-checks run 2026-11-29: `C:\Users\<name>`, the MAC `3C-22-FB-11-22-33` and an IPv6 ULA
    # `fd12:3456:789a::1` all gave 0 findings; the core has a Windows instance).
    # Windows review of #869 (2026-12-08) on the first form: a time-like `fcNN:NN:NN` read as a ULA and a six-byte dash
    # hex dump as a MAC. So: six bytes, and a longer run (a fingerprint, a dump) is no MAC. Seven still are one: `12:<mac>`
    # is what grep prints. Only a WHOLE byte behind the same sign makes a run longer - `mac:<mac>`, `node-<mac>`,
    # `<mac>-eth0` and `<mac>:8080` stay finds (own read of #1297: one hex letter next to the sign hid the address).
    # The dash form only in upper case, the way Windows prints a MAC (ipconfig, getmac, Get-NetAdapter), and with a
    # letter in it, or `24-12-26-10-11-12` in a file name is one - an upper-case six-byte dash dump still reads as one,
    # and an all-digit dash MAC does not (named limits). A ULA only in fd00::/8 (fc00::/8 is unassigned), only in a whole
    # IPv6 shape (a `::`, or eight groups) and with a digit, or `fdab::add` is one. The home path also in lower case behind
    # backslashes or a drive (a lower-case `/users/<name>` is a URL path, not a home) and JSON-escaped; the name in
    # every script, or one with an umlaut ends at it.
    ("mac", re.compile(r"(?<!\b[0-9A-Fa-f]{2}:)\b(?:[0-9A-Fa-f]{2}:){5,6}[0-9A-Fa-f]{2}\b(?!:[0-9A-Fa-f]{2}\b)"
                       r"|(?<!\b[0-9A-F]{2}-)\b(?=[0-9-]{0,20}[A-F])(?:[0-9A-F]{2}-){5,6}[0-9A-F]{2}\b(?!-[0-9A-F]{2}\b)")),
    ("ipv6_ula", re.compile(r"\b(?=[0-9a-fA-F:]{0,39}\d)[fF][dD][0-9a-fA-F]{2}(?:(?::[0-9a-fA-F]{1,4}){7}"
                            r"|(?::[0-9a-fA-F]{1,4}){0,6}::(?:[0-9a-fA-F]{1,4}(?::[0-9a-fA-F]{1,4}){0,5})?)"
                            r"(?!\w|:[0-9a-fA-F:])")),
    ("home_path", re.compile(r"(?i:(?:\b[A-Z]:|/mnt/[a-z])[\\/]{1,2}users[\\/]{1,2})[\w.-]+"
                             r"|[\\/]{1,2}(?:Users|home)[\\/]{1,2}[\w.-]+|\\{1,2}users\\{1,2}[\w.-]+")),
    # the part from the @ on is optional, a match without one is a bare run and dropped in scan(): a long run with no @
    # (an embedded mesh or data blob on one line) is read once, not again from every character, and an address glued
    # behind another one is still read. A domain label takes the letters and digits of every script, not ASCII alone
    # (2026-12-23): under a domain with an umlaut the match ended before the umlaut and the rest carried no @, so such
    # an address was no finding at all. The underscore stays out as before (`A@B_inv.dot` in code is no address).
    # The part before the @ takes them too: a name that ends in an accented letter, or is written in Cyrillic, left no
    # part before the @ and was no finding either (second read of #1262).
    ("email", re.compile(r"[\w.%+-]+(?:@(?:(?!_)[\w-])+(?:\.(?:(?!_)[\w-])+)*\.[^\W\d_]{2,})?")),
]
# zero width non-joiner and joiner (inside words of Persian and Indic scripts); soft hyphen, zero width space and word
# joiner (copies from web pages)
_INSIDE_A_WORD = "\u200c\u200d\u00ad\u200b\u2060"
# What a mark is read as: a letter for the pattern and for the classes of the allow list, and one that no reserved name
# is spelled with. Read as a plain a, a domain written like a reserved name with a mark where its a stands was read as
# that name and passed (second read of this change, 2026-12-23). U+00AA has no other case, so ignoring case changes nothing.
_AS_LETTER = "\u00aa"


def _mail_text(line):
    """A line as the mail check reads it: (the composed text, the same text with every mark that belongs to a letter
    read as a letter). Both have the same length, so the span of a match on the second cuts the first.

    A letter written with a combining mark (macOS file names, some copies) is the same letter: the line is composed
    first, or the match ends at the mark and the address is no finding. A mark that has no composed form (the vowel
    signs of Indic scripts) is read as a letter where it follows a letter or a digit, an invisible character of
    _INSIDE_A_WORD where it stands between two of them. Anywhere else they stay what they are, and so do the marks that
    belong to no word at all, a variation selector and an enclosing mark: the selector behind an emoji in front of an
    address is no part of its name, a keycap no name, a soft hyphen behind an address none of its domain.
    """
    text = unicodedata.normalize("NFC", line)
    if text.isascii():
        return text, text
    # Behind an invisible character the word goes on when what follows, past further invisible characters, is a letter,
    # a digit, the @ (the end of a name is still inside the address) or the full stop in front of the next label. Read
    # in one pass from the end, so a long run of them is read once.
    goes_on = [False] * (len(text) + 1)
    if any(c in text for c in _INSIDE_A_WORD):
        for i in range(len(text) - 1, -1, -1):
            c = text[i]
            goes_on[i] = goes_on[i + 1] if c in _INSIDE_A_WORD else (
                c.isalnum() or c == "@" or (c == "." and text[i + 1:i + 2].isalnum()))
    read, in_word = [], False
    for i, c in enumerate(text):
        kind = unicodedata.category(c)
        if kind[0] == "M":
            in_word = in_word and kind != "Me" and not ("\ufe00" <= c <= "\ufe0f" or "\U000e0100" <= c <= "\U000e01ef")
            read.append(_AS_LETTER if in_word else c)
        elif c in _INSIDE_A_WORD:
            in_word = in_word and goes_on[i + 1]
            read.append(_AS_LETTER if in_word else c)
        else:
            read.append(c)
            in_word = c.isalnum()
    return text, "".join(read)
# Addresses that identify nobody: GitHub's noreply forms (the account id is public anyway),
# the git SSH user, bots, and the RFC 2606 / RFC 6761 reserved names.
# Asked with the lower-cased text, never with IGNORECASE: that flag lets the dotless i, the dotted capital I and the long
# s stand for i and s, and since a domain is read in every script a look-alike of an allowed name (a GitHub name with a
# dotless i) passed as that name (measured 2026-12-23).
ALLOWED_EMAILS = re.compile(
    r"^(?:\d+\+[\w.-]+@users\.noreply\.github\.com|[\w.-]+@users\.noreply\.github\.com"
    r"|(?:noreply|support|git)@github\.com|noreply@anthropic\.com"
    r"|.*@(?:[\w-]+\.)*(?:example\.(?:com|org|net)|invalid|test|localhost)"
    # file names, not addresses: `Maker@Type.gdtf` (lamp files), `logo@2x.png`. Only endings that are no top-level domain
    # (IANA root zone, read 2026-12-23) - .py, .sh, .md, .zip and .mov are, they stay findings,
    # and so does an address inside a longer name (`a@mail.net.xml`).
    r"|[^@]*@[\w-]+\.(?:gdtf|mvr|pxml|xml|png|jpe?g|gif|webp|svg))$")
# Empty lists must contribute NO pattern — "|".join([]) compiles to "" and an
# empty regex matches every line (measured while building this: full-tree false red).
def add_instance_checks(root):
    """Person and instance patterns come from the SCAN ROOT's watch list — the tree being
    scanned, not the cwd and not the scanner's own checkout (the two used to disagree:
    files from the scanner's checkout, names from the cwd)."""
    names, instances = _instance_list(root)
    if names:
        CHECKS.append(("person",
                       # s?: the German genitive is the name too (2026-11-02, same as public-text-guard.cjs)
                       re.compile("|".join(rf"\b{re.escape(n)}s?\b" for n in names), re.I)))
    if instances:
        CHECKS.append(("instance",
                       # left boundary only: a German compound starting with the name is still the name
                       # ("Quellhofparty"), a run of letters inside an encoded blob is not
                       re.compile("|".join(rf"(?<![A-Za-z0-9+/]){re.escape(i)}" for i in instances), re.I)))


def files(only=None):
    """All tracked-ish files under ROOT, or only those under the given subpaths.

    The subpath filter exists for the PRIVATE brain: scanning it whole is meaningless
    (it is full of real rig data by design — that is the point of the private layer).
    What matters is the subset that is a candidate for the shared core. U-01.
    """
    roots = [ROOT / p for p in only] if only else [ROOT]
    seen = set()
    for base in roots:
        if base.is_file():
            candidates = [base]
        else:
            candidates = sorted(base.rglob("*"))
        for path in candidates:
            if not path.is_file() or path.suffix.lower() in SKIP_SUFFIX:
                continue
            try:
                rel = path.relative_to(ROOT)
            except ValueError:
                continue
            if any(part in SKIP_DIRS for part in rel.parts):
                continue
            if path.resolve() == Path(__file__).resolve():
                continue  # the scanner names what it looks for
            if path in seen:
                continue
            seen.add(path)
            yield path


def decode(data: bytes):
    """Text of a file in whichever encoding it carries, or None for a binary file.

    Weak-checks run 2026-11-29 (S4): a file that was not UTF-8 (Latin-1, UTF-16) was skipped
    in silence, so a name in it never reached the scan. UTF-8 first; a UTF-16 BOM, or NUL bytes
    on every other position, is UTF-16; other NUL bytes = binary (None, named by the caller);
    the rest is Latin-1, which decodes every byte.
    """
    try:
        return data.decode("utf-8-sig")
    except UnicodeDecodeError:
        pass
    if data[:2] in (b"\xff\xfe", b"\xfe\xff"):
        return data.decode("utf-16", "replace")
    if b"\0" in data:
        even, odd = data[0::2], data[1::2]
        for enc, nul in (("utf-16-le", odd), ("utf-16-be", even)):
            if len(nul) and nul.count(0) >= 0.9 * len(nul):
                return data.decode(enc, "replace")
        return None
    return data.decode("latin-1")


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--only", nargs="*", metavar="PATH",
                    help="restrict the scan to these subpaths (relative to the scan root)")
    ap.add_argument("--root", metavar="DIR",
                    help="tree to scan (default: the checkout this script lives in). A brain "
                         "scanning ITSELF through its core/ submodule must pass --root . — "
                         "without it the scan measures the submodule (measured 2026-09-23)")
    ap.add_argument("--commits", metavar="RANGE",
                    help="also scan author/committer address and message of every commit in "
                         "RANGE (git rev-list syntax, e.g. origin/main..HEAD)")
    ap.add_argument("--text", nargs="*", metavar="FILE", default=[],
                    help="also scan these free-text files (PR title and body, a comment)")
    ap.add_argument("--no-tree", action="store_true",
                    help="skip the file tree (only --commits / --text)")
    ap.add_argument("--staged", action="store_true",
                    help="scan the staged blobs instead of the working tree (the pre-commit's view: an "
                         "untracked file is no part of the commit, a blob cleaned only in the tree still is)")
    args = ap.parse_args()

    # A finding is printed whatever the console can show. A Windows pipe is in the ANSI code page: a match in another
    # script (a domain in Cyrillic, a watched name) ended the report with a traceback after the findings before it
    # (measured 2026-12-23). What the stream cannot carry goes out as \uXXXX.
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(errors="backslashreplace")

    global ROOT
    if args.root:
        ROOT = Path(args.root).resolve()
        if not ROOT.is_dir():
            print(f"leak-scan: --root {args.root} is not a directory", file=sys.stderr)
            return 2
    names, _ = _instance_list(ROOT)
    global REDACT
    # A public CI log is a publication: the finding must not repeat what it found.
    REDACT = REDACT or os.environ.get("GITHUB_ACTIONS") == "true"
    if os.environ.get("LEAK_NAMES_REQUIRED") == "1" and not names:
        print("leak-scan: LEAK_NAMES_REQUIRED=1 but no watch list (LEAK_NAMES_JSON secret or "
              ".claude/rules/leak-names.json) — the names check would pass by not looking",
              file=sys.stderr)
        return 2
    if not names:
        # A clean result without a watch list says so (measured 2026-12-06 on the macOS instance: a hand run in a core
        # worktree printed "0 findings" for a staged person name; the commit hook, which passes the brain's list, held
        # it - the hand run had simply not looked). stderr, so a reader of the summary line is unchanged.
        print("leak-scan: names not checked - no watch list (LEAK_NAMES_JSON or .claude/rules/leak-names.json); "
              "the commit hook passes the brain's list", file=sys.stderr)
    add_instance_checks(ROOT)

    findings = []
    not_scanned = []  # (path, why) - named on stderr, never skipped in silence

    def scan(lines, where):
        for lineno, line in enumerate(lines, 1):
            for name, pattern in CHECKS:
                if name == "email" and "@" not in line:
                    continue
                text = _mask_accounts(line) if name in ("person", "instance") else line
                read = text
                if name == "email":
                    text, read = _mail_text(text)
                for match in pattern.finditer(read):
                    hit = text[match.start():match.end()]
                    if name == "private_ip" and (ALLOWED_IPS.match(hit) or RANGE_BASES.match(line, match.start())):
                        continue
                    if name == "home_path" and ALLOWED_PATHS.match(hit):
                        continue
                    if name == "ipv6_ula" and hit.lower() == "fd00::":  # the range itself (fd00::/8), nobody's net
                        continue
                    if name == "mac" and ALLOWED_MACS.match(hit):
                        continue
                    # the allow list reads what the pattern read: with the marks as letters, or a file name or a
                    # reserved name with a vowel sign in it is no longer known to it
                    if name == "email" and ("@" not in hit
                                            or ALLOWED_EMAILS.match(read[match.start():match.end()].lower())):
                        continue
                    if REDACT and name in ("person", "instance", "email"):
                        hit = f"<redacted {len(hit)} chars>"
                    findings.append({"check": name, "file": where, "line": lineno, "match": hit})

    if args.staged and not args.no_tree:
        names = subprocess.run(["git", "-C", str(ROOT), "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"],
                               capture_output=True).stdout.decode("utf-8", "replace").split("\0")
        for rel in sorted(n for n in names if n):
            p = Path(rel)
            if p.suffix.lower() in SKIP_SUFFIX or any(part in SKIP_DIRS for part in p.parts):
                continue
            if (ROOT / p).resolve() == Path(__file__).resolve():
                continue  # the scanner names what it looks for
            blob = subprocess.run(["git", "-C", str(ROOT), "show", f":{rel}"], capture_output=True)
            if blob.returncode != 0:
                not_scanned.append((p.as_posix(), "staged blob unreadable"))
                continue
            text = decode(blob.stdout)
            if text is None:
                not_scanned.append((p.as_posix(), "binary"))
                continue
            scan(text.splitlines(), p.as_posix())
    elif not args.no_tree:
        for path in files(args.only):
            rel = path.relative_to(ROOT).as_posix()
            try:
                text = decode(path.read_bytes())
            except OSError as e:
                not_scanned.append((rel, f"unreadable: {e.strerror or e}"))
                continue
            if text is None:
                not_scanned.append((rel, "binary"))
                continue
            scan(text.splitlines(), rel)
    for rel, why in not_scanned:
        print(f"leak-scan: NOT scanned ({why}): {rel}", file=sys.stderr)
    for t in args.text:
        try:
            scan(Path(t).read_text(encoding="utf-8").splitlines(), f"text:{Path(t).name}")
        except (OSError, UnicodeDecodeError) as e:
            print(f"leak-scan: cannot read --text {t}: {e}", file=sys.stderr)
            return 2
    if args.commits:
        r = subprocess.run(["git", "-C", str(ROOT), "log", "--format=%H%x00%an <%ae>%x00%cn <%ce>%x00%B%x1e",
                            args.commits], capture_output=True, text=True, encoding="utf-8",
                           errors="replace")
        if r.returncode != 0:
            print(f"leak-scan: git log {args.commits} failed: {r.stderr.strip()}", file=sys.stderr)
            return 2
        for rec in r.stdout.split("\x1e"):
            parts = rec.strip("\n").split("\x00")
            if len(parts) < 4:
                continue
            sha, author, committer, msg = parts[0][:12], parts[1], parts[2], parts[3]
            scan([author], f"commit:{sha}:author")
            scan([committer], f"commit:{sha}:committer")
            scan(msg.splitlines(), f"commit:{sha}:message")

    if args.json:
        print(json.dumps(findings, indent=2))
    else:
        print(f"leak-scan: {len(findings)} findings")
        for f in findings:
            print(f"!! [{f['check']}] {f['file']}:{f['line']}: {f['match']}")
    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
