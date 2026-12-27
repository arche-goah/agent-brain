#!/usr/bin/env python3
"""English-only ratchet — new content must be English, legacy shrinks monotonically.

WHY a ratchet and not a plain grep: the operator ordered English for everything
public-bound (2026-08-13) while 52 tracked files still carry German from the working
setup. A plain grep would be permanently red and train everyone to ignore it; a
baseline that only ever SHRINKS blocks exactly the drift — new German — while the
legacy waits for its translation sweep.

Rules enforced, both directions:
  1. A file NOT in scripts/english-legacy.txt that contains German  -> FAIL (drift)
  2. A file IN the list that no longer contains German              -> FAIL
     (translated: remove the entry, the ratchet must click)
  3. An entry whose file no longer exists                           -> FAIL (stale)

Detection is the dual grep from the 2026-08-13 language invariant: umlauts alone are
blind to ASCII-transliterated German ("fuer", "gehoert"), so both classes count.
Word list is deliberately conservative — a false red teaches ignoring.

DETECTION BOUNDARY, deliberate and stated (T3, 2026-09-30): this ratchet recognises
GERMAN drift only. French, Czech or Spanish text would pass unseen. That is a choice,
not an oversight: German is the one measured drift source of the fleet that writes
here, and a detector for languages nobody writes in would carry unmeasured word lists
— the false reds this file warns about. The day a second working language writes to
this repo, its detector belongs here the same way: umlaut-class + transliteration-class
grep for THAT language, measured on real drift before it can fail a build.

Since 2026-08-14 (LA1 audit) the ratchet also checks NAMES: a German token in a
tracked file's PATH fails, regardless of content — the audit's trigger was that
`rules/arbeitsregeln.md` sat invisible in a content-only check. Known legacy paths
(the LA1 deprecation stubs) live in scripts/english-legacy-names.txt and may only
ever disappear from it, same one-way semantics as the content baseline.

LINE RATCHET on the legacy files (2026-10-25): the file baseline said nothing about a
legacy file that GAINS German — measured on a suite PR (2026-08-16) that added a new
German line to a baseline file and stayed green, so the baseline shrank by file count
while it grew in depth. With `--base REF` (or env ENGLISH_ONLY_BASE, which CI sets to the
commit the PR was merged onto) every baseline file is compared line-wise against REF: a German line
that is not in the base version is a finding; the existing German is tolerated as before.
Without a base the file-level rules hold unchanged — a local run needs no history.

Usage: scripts/english-only.py [--write-baseline] [--root DIR] [--base REF]
  (run from anywhere; repo = script's repo, or DIR)
Exit 0 = clean, 1 = findings, 2 = bad --root.
"""
from __future__ import annotations

import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# --root DIR checks another repo (the repo baseline workflow, CONVENTIONS §14); its
# baselines live at the same place there, scripts/english-legacy*.txt, or are empty.
if "--root" in sys.argv:
    _i = sys.argv.index("--root")
    if _i + 1 >= len(sys.argv) or not Path(sys.argv[_i + 1]).is_dir():
        print("english-only: --root needs an existing directory", file=sys.stderr)
        sys.exit(2)
    ROOT = Path(sys.argv[_i + 1]).resolve()
BASELINE = ROOT / "scripts" / "english-legacy.txt"
NAME_BASELINE = ROOT / "scripts" / "english-legacy-names.txt"

TEXT_SUFFIX = {".md", ".py", ".sh", ".cjs", ".js", ".json", ".yml", ".yaml",
               ".lua", ".html", ".txt"}
# The baseline lists German-named entries, this script carries the German word
# list as detection data, and skill-lint.py carries German stopwords as similarity
# data — none of that is German CONTENT.
# test-premise-gate.sh and test-stop-checks.sh carry German SAMPLES: the premise
# fixture ships a second language to prove that a language is data, and the stop
# fixture feeds transliterated German to the orthography check. In both the German
# IS the subject under test — translating it would delete the test.
# test-stoppen-gate.sh joins them on the same terms: it writes the German stop-pattern
# pack as an instance file and feeds the sentences that pack must match. The HOOK itself
# (stoppen-gate.cjs) left this set when its inline German pack moved out to instance data
# (T3) — keeping an engine OUT of the skip set is what holds the layering "engine
# built-ins English, every language is data": German creeping back into it fails here.
# test-promise-gate.sh enters on exactly those terms (2026-09-12): its prose is English,
# its German is the instance pattern file it writes and the sentences that file must
# match — and its discriminator DEPENDS on German, because it proves the hit comes from
# the data by running the same German sentence without that file and requiring silence.
# test-open-items-gate.sh enters on the same terms (2026-10-07): its German is the
# instance pattern file it writes ("nichts offen", "geparkt") and the reply that file must
# accept, and one case runs that German reply WITHOUT the file and requires a block.
# autonomy-diagnose.py (2026-10-16) carries German brake phrases as DETECTION data, like this
# script's own word list: it reads another brain's rule texts, written in that operator's
# language, and must run as one downloaded file without any instance data. Its fixture joins
# on the same terms: the German rule lines it plants are what the detector must find.
# english-only-test.py (2026-10-25) enters on the same terms: its German is the legacy file it
# plants and the new German line the line ratchet must catch — the subject under test.
SKIP_NAMES = {"english-legacy.txt", "english-legacy-names.txt", "english-only.py",
              "english-only-test.py",
              "skill-lint.py", "test-premise-gate.sh", "test-promise-gate.sh",
              "test-open-items-gate.sh", "test-stop-checks.sh",
              "test-stoppen-gate.sh", "autonomy-diagnose.py", "test-autonomy-diagnose.sh",
              "test-conditional-order-gate.sh", "test-time-gate.sh",
              "test-session-scope.sh"}
# test-session-scope.sh (2026-11-23) enters on the promise-gate terms: its prose is English, its German is the instance
# pattern file it writes (helper_scope_patterns) and the operator's real helper sentences that file must match, and one
# case runs the same German sentence WITHOUT the file and requires a hold.
# test-conditional-order-gate.sh (2026-10-16) enters on the promise-gate terms: its German is
# the instance pattern file it writes ("dann", "danach") and the operator sentence that file
# must match, and its discriminator runs the same German sentence without the file and
# requires silence.
# test-time-gate.sh (2026-11-06) enters on the same terms: its German is the instance pattern file
# it writes ("gestern", a daytime slot) and the sentences that file must match, and one case runs
# the same German sentence without the file and requires silence.

UMLAUT = re.compile(r"[äöüßÄÖÜ]")
# Transliterated / bare German that does not occur in technical English. Extend only
# with words you have never seen in an English sentence.
GERMAN_WORDS = re.compile(
    r"\b(fuer|ueber|gehoert|traegt|unabhaengig|ausloesen|zuerst|nicht|wird|keine|"
    r"jede[rn]?|Pflicht|Werkzeug|Geraet|Ansage|Regel|Vorfall|gemessen|Auftrag|"
    r"und|wurde|koennen|muessen|sollen|waehrend|bereits|zwingend|heisst|bleibt|"
    r"deshalb|jedoch|sowie|gemaess|dafuer|dazu|beim|ausserdem|trotzdem)\b")
# German tokens that must not appear in a tracked file PATH. Matched against path
# components split on -_./ so compound names (autonomer-lauf) hit token-wise. Same
# conservatism as above: only tokens with no English reading.
GERMAN_NAME_TOKENS = {
    "arbeitsregeln", "instanz", "kohaerenz", "koharenz", "synthese", "autonomer",
    "auftrag", "auftraege", "pruefung", "pruef", "messung", "werkzeug", "geraet",
    "geraete", "uebersicht", "vorlage", "beispiel", "hinweis", "regeln", "punkte",
    "traeger", "sprache", "woerterbuch", "anleitung", "uebergabe", "lauf",
}


def tracked_files():
    out = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z"],
                         capture_output=True, text=True, timeout=30)
    return [ROOT / p for p in out.stdout.split("\0") if p]


def untracked_candidates():
    """New text files this check CANNOT see — the blind spot that makes a local run lie.

    The ratchet reads `git ls-files`, so a file that is not staged yet is not in its input.
    Measured twice in one session (2026-08-30): a new script was written, the local run said
    clean, and CI went red the moment the file was staged. A checker that is silent about
    what it did not examine prints the same word for "clean" and "not looked". So these are
    NAMED, never failed: they may be scratch files, and a checker that blocks on what it
    cannot judge is worse than one that says so.
    """
    out = subprocess.run(["git", "-C", str(ROOT), "ls-files", "-z", "--others",
                          "--exclude-standard"],
                         capture_output=True, text=True, timeout=30)
    return sorted(p for p in out.stdout.split("\0")
                  if p and Path(p).suffix.lower() in TEXT_SUFFIX
                  and Path(p).name not in SKIP_NAMES)


def unseen_note() -> str:
    unseen = untracked_candidates()
    if not unseen:
        return ""
    shown = ", ".join(unseen[:5]) + (" …" if len(unseen) > 5 else "")
    return (f"   note: {len(unseen)} untracked file(s) NOT checked — stage them and re-run "
            f"before trusting this: {shown}")


# A verbatim quote of the operator's words may stay in its language when its translation follows: typographic quotes
# “…”, then `(translated: …)` - after a line break and a comment prefix too. Only the quote is exempt; German outside
# it, a quote without its translation, or a quote in ASCII quotes still counts. Ported from the grandma3 suite, where
# the operator's decisions are cited word for word (ledger english-ratchet-file-granular).
# OPT-IN PER REPO, NEVER THE CORE (review of the Windows instance, 2026-12-14): AGENTS.md rule 7 keeps the original
# wording in the private brain repos; the core cites the operator in English only (`translated: "..."`, CONVENTIONS.md).
# A repo opts in with scripts/english-translated-quotes.txt (its reason, one line); in a tree that carries
# core-contract.json the file is itself a finding. The translation must carry English: not empty, not German, and at
# least half as many words as the quote - "(translated: x)" behind a German paragraph exempts nothing.
OPT_IN = ROOT / "scripts" / "english-translated-quotes.txt"
IS_CORE = (ROOT / "core-contract.json").exists()
QUOTE_TRANSLATED = re.compile(r"“([^”\n]*)”(\s*(?:--|//|#)?\s*)\(translated:([^)\n]*)\)")
WORD = re.compile(r"[^\W\d_]+")


def _opted_in() -> bool:
    if IS_CORE or not OPT_IN.exists():
        return False
    return any(l.strip() and not l.startswith("#") for l in OPT_IN.read_text(encoding="utf-8").splitlines())


TRANSLATED_QUOTES = _opted_in()


def _translation_holds(quote: str, translation: str) -> bool:
    words = WORD.findall(translation)
    return bool(words) and not (UMLAUT.search(translation) or GERMAN_WORDS.search(translation)) \
        and len(words) * 2 >= len(WORD.findall(quote))


def strip_translated_quotes(text: str) -> str:
    """The text with every exempt quote blanked; the translation stays and is read like any other text."""
    if not TRANSLATED_QUOTES:
        return text
    return QUOTE_TRANSLATED.sub(
        lambda m: (" " + m.group(2) + "(translated:" + m.group(3) + ")")
        if _translation_holds(m.group(1), m.group(3)) else m.group(0), text)


def has_german(path: Path) -> bool:
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return False
    text = strip_translated_quotes(text)
    return bool(UMLAUT.search(text) or GERMAN_WORDS.search(text))


def german_named(rel_posix: str) -> bool:
    tokens = re.split(r"[-_./]", rel_posix.lower())
    return any(t in GERMAN_NAME_TOKENS for t in tokens)


def base_ref() -> str:
    """The ref the legacy files are compared against line-wise: --base REF, else
    ENGLISH_ONLY_BASE, else nothing (file-level rules only)."""
    if "--base" in sys.argv:
        i = sys.argv.index("--base")
        return sys.argv[i + 1].strip() if i + 1 < len(sys.argv) else ""
    return os.environ.get("ENGLISH_ONLY_BASE", "").strip()


def german_lines(text: str) -> list[str]:
    text = strip_translated_quotes(text)
    return [l.strip() for l in text.splitlines() if UMLAUT.search(l) or GERMAN_WORDS.search(l)]


def new_german_lines(rel_posix: str, base: str) -> list[str]:
    """German lines of the working-tree file that the base version does not have. Compared as
    stripped line text, not by position: a moved German line is not new German. Empty when
    the file does not exist at the base (then the file-level rule judges it) or git fails."""
    try:
        head = (ROOT / rel_posix).read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError):
        return []
    r = subprocess.run(["git", "-C", str(ROOT), "show", f"{base}:{rel_posix}"],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    if r.returncode != 0:
        return []
    old = set(german_lines(r.stdout))
    return [l for l in german_lines(head) if l not in old]


def main() -> int:
    # as_posix: git ls-files and the baseline speak forward slashes; bare
    # relative_to() yields backslashes on Windows and every comparison misses
    # (measured 2026-08-13: 100 findings on a clean tree).
    german = sorted(p.relative_to(ROOT).as_posix() for p in tracked_files()
                    if p.suffix.lower() in TEXT_SUFFIX
                    and p.name not in SKIP_NAMES
                    and has_german(p))

    if "--write-baseline" in sys.argv:
        BASELINE.parent.mkdir(parents=True, exist_ok=True)
        with open(BASELINE, "w", encoding="utf-8", newline="\n") as fh:
            fh.write("\n".join(german) + "\n")
        print(f"english-only: baseline written, {len(german)} legacy files")
        return 0

    baseline = set()
    if BASELINE.exists():
        baseline = {l.strip() for l in BASELINE.read_text(encoding="utf-8").splitlines()
                    if l.strip() and not l.startswith("#")}
    base = base_ref()

    findings = []
    for f in german:
        if f not in baseline:
            findings.append(f"NEW GERMAN: {f} — public-bound repos are English-only "
                            "(AGENTS.md rule 7); translate before merging")
    tracked = {p.relative_to(ROOT).as_posix() for p in tracked_files()}
    for entry in sorted(baseline):
        if entry not in tracked:
            findings.append(f"STALE ENTRY: {entry} — file gone, remove from english-legacy.txt")
        elif entry not in german:
            findings.append(f"TRANSLATED: {entry} — remove from english-legacy.txt "
                            "(the ratchet only turns one way)")
        elif base:
            grew = new_german_lines(entry, base)
            if grew:
                findings.append(f"NEW GERMAN LINES: {entry} (+{len(grew)} against {base}) — a legacy "
                                f"file may not grow German; translate the new lines, first: {grew[0][:70]!r}")

    # NAME ratchet: German tokens in tracked paths, every suffix — a rename is a
    # rename regardless of file type. Legacy = the LA1 deprecation stubs only.
    name_baseline = set()
    if NAME_BASELINE.exists():
        name_baseline = {l.strip() for l in NAME_BASELINE.read_text(encoding="utf-8").splitlines()
                         if l.strip() and not l.startswith("#")}
    for f in sorted(tracked):
        if german_named(f) and f not in name_baseline:
            findings.append(f"GERMAN NAME: {f} — file/dir names in public-bound repos "
                            "are English (AGENTS.md rule 7); rename with a deprecation path")
    for entry in sorted(name_baseline):
        if entry not in tracked:
            findings.append(f"STALE NAME ENTRY: {entry} — path gone, remove from "
                            "english-legacy-names.txt")

    if IS_CORE and OPT_IN.exists():
        findings.append(f"QUOTE OPT-IN IN THE CORE: {OPT_IN.relative_to(ROOT).as_posix()} — the core cites the "
                        "operator in English only, the original stays in the private brain (AGENTS.md rule 7); "
                        "remove the file")

    note = unseen_note()
    if findings:
        for f in findings:
            print(f"!! {f}")
        if note:
            print(note)
        return 1
    print(f"english-only: clean — {len(baseline)} legacy files awaiting sweep, 0 drift")
    if note:
        print(note)
    return 0


if __name__ == "__main__":
    sys.exit(main())
