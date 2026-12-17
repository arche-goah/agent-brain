#!/usr/bin/env python3
"""covers: invariant-check

The runner had no fixture at all until now, which made it an instance of an invariant its
own register carries: "a mechanism without a fixture is an assertion about itself".

Both directions, and the negative half carries the weight — this report is read to decide
whether a class is still held, so a false "all quiet" is the expensive failure.

Run: scripts/invariant-check-test.py    Exit 0 = all green.
"""
from __future__ import annotations

import importlib.util
import io
import contextlib
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SPEC = importlib.util.spec_from_file_location("ic", ROOT / "scripts" / "invariant-check.py")
ic = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(ic)

fails = 0


def ok(m):
    print(f"  ok    {m}")


def bad(m):
    global fails
    fails += 1
    print(f"  FAIL  {m}")


def run(register: Path) -> tuple[str, int]:
    buf = io.StringIO()
    with contextlib.redirect_stdout(buf):
        rc = ic.main([str(register)])
    return buf.getvalue(), rc


def write(tmp: Path, body: str) -> Path:
    reg = tmp / "invariants.md"
    reg.write_text("root: .\n\n" + body, encoding="utf-8")
    return reg


def main() -> int:
    print("invariant-check:")
    with tempfile.TemporaryDirectory() as td:
        tmp = Path(td)
        (tmp / "src").mkdir()
        (tmp / "src" / "a.py").write_text("value = FORBIDDEN_CALL()\n", encoding="utf-8")

        # 1. a pattern whose baseline matches reality is quiet
        reg = write(tmp, """## X-1 — a mechanized invariant
invariant: the thing must not spread
pattern: FORBIDDEN_CALL
paths: --include=*.py src
known: src/a.py=1
instances: 1
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "  ok  X-1" in out and rc == 0:
            ok("1 pattern with a matching baseline reports ok")
        else:
            bad(f"1 expected ok, got rc={rc}: {out.strip()[:160]}")

        # 2. a NEW site is drift and must fail loudly — the whole point of the register
        (tmp / "src" / "b.py").write_text("FORBIDDEN_CALL()\n", encoding="utf-8")
        out, rc = run(reg)
        if "NEW site" in out and rc == 1:
            ok("2 a new site fails loudly")
        else:
            bad(f"2 expected NEW site + rc 1, got rc={rc}")

        # 2b. the baseline may span lines, one entry each (2026-10-28: one long `known:` line made
        #     every parallel PR that added a fixture conflict); both entries count
        reg2 = write(tmp, """## X-2 — a baseline over two lines
invariant: the thing must not spread
pattern: FORBIDDEN_CALL
paths: --include=*.py src
known: src/a.py=1
known: src/b.py=1
instances: 2
repeat: no
status: closed
""")
        out, rc = run(reg2)
        if "  ok  X-2" in out and rc == 0:
            ok("2b a baseline over several known: lines counts every line")
        else:
            bad(f"2b expected ok over two known: lines, got rc={rc}: {out.strip()[:160]}")
        # 2c. --write (the session close, 2026-11-16): the drift is reported, then absorbed into the baseline;
        #     a second plain run is quiet, the other blocks and lines stay byte-identical, and rc is 0
        reg3 = write(tmp, """## X-3 — drifts, then absorbed
invariant: the thing must not spread
pattern: FORBIDDEN_CALL
paths: --include=*.py src
known: src/a.py=1
status: open
note: keep me

## X-4 — external, untouched
invariant: judged by hand
check: manual
mechanizable: no — the term differs every time
known: free text that is no baseline
status: open
""")
        before = reg3.read_text(encoding="utf-8")
        buf = io.StringIO()
        with contextlib.redirect_stdout(buf):
            rc = ic.main(["--write", str(reg3)])
        out = buf.getvalue()
        after = reg3.read_text(encoding="utf-8")
        if "NEW site: src/b.py" in out and "baseline written: 1 block(s)" in out and rc == 0:
            ok("2c --write reports the drift, then absorbs it (rc 0)")
        else:
            bad(f"2c --write expected report + absorb + rc 0, got rc={rc}: {out.strip()[-200:]}")
        if "known: src/a.py=1 src/b.py=1" in after and "known: free text that is no baseline" in after \
                and after.replace("known: src/a.py=1 src/b.py=1", "known: src/a.py=1") == before:
            ok("2c --write rewrote only the drifted known: line")
        else:
            bad(f"2c --write changed more than the drifted baseline: {after!r}")
        out, rc = run(reg3)
        if "  ok  X-3" in out and rc == 0:
            ok("2c after --write a plain run is quiet")
        else:
            bad(f"2c drift still reported after --write: rc={rc}")
        (tmp / "src" / "b.py").unlink()

        # 3. NO pattern and NO reason -> '??' and counted in the closing summary. This is
        #    the case the report used to hide: 35 of 43 entries printed as plain '--'.
        reg = write(tmp, """## Y-1 — held by prose alone
invariant: something a grep cannot span
check: think about it
instances: 2
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "  ??  Y-1" in out and "1 invariant(s) with neither" in out:
            ok("3 no pattern, no reason -> ?? and counted as backlog")
        else:
            bad(f"3 backlog not surfaced: {out.strip()[:200]}")

        # 4. NEGATIVE: the same entry with a STATED reason is a decision, not a backlog
        #    item — it must NOT appear in the summary.
        reg = write(tmp, """## Y-2 — deliberately external
invariant: the search term differs every time
check: grep whatever just changed
mechanizable: no — the search word is in the change, never in the register
instances: 2
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "  --  Y-2" in out and "external by decision" in out \
                and "with neither" not in out:
            ok("4 stated reason -> external by decision, not counted")
        else:
            bad(f"4 stated reason mishandled: {out.strip()[:200]}")

        # 5. NEGATIVE: 'mechanizable' must not be a magic word that silences a REAL
        #    pattern — an entry with both keeps being checked.
        reg = write(tmp, """## Y-3 — has both
invariant: still mechanized
pattern: FORBIDDEN_CALL
paths: --include=*.py src
known: src/a.py=1
mechanizable: no — should be ignored here
instances: 1
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "  ok  Y-3" in out and "external by decision" not in out:
            ok("5 a pattern wins over the mechanizable field")
        else:
            bad(f"5 pattern was skipped: {out.strip()[:200]}")

        # 6. NEGATIVE: an open status still prints its verdict in every branch, so a
        #    backlog entry that is ALSO open cannot hide behind the new symbol
        reg = write(tmp, """## Y-4 — open and unmechanized
invariant: two problems at once
check: manual
instances: 3
repeat: yes
status: open
""")
        out, rc = run(reg)
        if "  ??  Y-4" in out and "->" in out:
            ok("6 open + unmechanized shows both the symbol and the verdict")
        else:
            bad(f"6 verdict missing: {out.strip()[:200]}")


        # 7. the THIRD state: a named TOOL re-checks it, not a grep. Measured on the real
        #    register — several entries name effect-check.sh or an MCP verb in check:.
        #    Deliberate, so it must not be counted as backlog either.
        reg = write(tmp, """## Y-5 — checked by a tool
invariant: a tool re-runs this
check: core/scripts/effect-check.sh
mechanizable: tool — effect-check.sh bundles the four effect probes
instances: 4
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "  --  Y-5" in out and "mechanized by a tool" in out \
                and "with neither" not in out:
            ok("7 tool-checked invariant is deliberate, not backlog")
        else:
            bad(f"7 tool state mishandled: {out.strip()[:200]}")

        # 8. closed, stated reason, no pattern and no tool: nothing here can ever
        #    contradict the word "closed" again. Must show up in the closing list.
        reg = write(tmp, """## Y-6 — closed by assertion
invariant: closed with no instrument behind it
check: read it and judge
mechanizable: no — the judgement is human
instances: 2
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "closed invariant(s) with no instrument" in out and "-- Y-6" in out:
            ok("8 closed without an instrument is listed")
        else:
            bad(f"8 asserted-closed not reported: {out.strip()[:200]}")

        # 9. NEGATIVE, and this is the half that matters: a closed entry WITH a pattern
        #    has an instrument — the search re-runs every time. Listing it too would make
        #    the new list noise, and a noisy list gets skimmed, which is how the state it
        #    reports became invisible in the first place.
        reg = write(tmp, """## Y-7 — closed and re-checked
invariant: closed, but the search still runs
pattern: FORBIDDEN_CALL
paths: --include=*.py src
known: src/a.py=1
instances: 2
repeat: no
status: closed
""")
        out, rc = run(reg)
        if "no instrument" not in out:
            ok("9 closed WITH a pattern is not listed — it has an instrument")
        else:
            bad(f"9 false positive on a re-checked class: {out.strip()[:200]}")

        # 10. a status is prose, not an enum. "offen (R-14)" is open, and before the word
        #     match it was neither open nor closed — the build-threshold verdict silently
        #     vanished for 36 of 45 entries on the real register.
        reg = write(tmp, """## Y-8 — open with a qualifier
invariant: the status carries a suffix
check: manual
mechanizable: no — human judgement
instances: 4
repeat: yes
status: offen (R-14); die Uhr-Schicht ist zu
""")
        out, rc = run(reg)
        if "MECHANISM due" in out and "no instrument" not in out:
            ok("10 a qualified status still counts as open")
        else:
            bad(f"10 qualified status misread: {out.strip()[:200]}")

        # 11. `instances` is hand-written and is prose as often as a number. int() on the
        #     whole field raised ValueError; the crash was invisible while the status match
        #     was exact, because those entries never reached the verdict line.
        reg = write(tmp, """## Y-9 — prose in instances
invariant: the count is written as a sentence
check: manual
mechanizable: no — human judgement
instances: 3 geprueft, 1 als Fehlbefund verworfen
repeat: no
status: open
""")
        out, rc = run(reg)
        if "MECHANISM due" in out:
            ok("11 a prose `instances` field is read, not crashed on")
        else:
            bad(f"11 prose instances mishandled: {out.strip()[:200]}")

        # 12. a class that cannot be grepped, whose `mechanizable` names the hand check that
        #     carries it ("carrier since <date>: <checklist point>"), HAS its mechanism: the
        #     checklist enumerates it on every scan. Measured on a real register: 17 such
        #     classes still printed "MECHANISM due" and the scan reported them as missing
        #     mechanisms run after run. The register's own language counts too (the status
        #     field already accepts it).
        for n, clause in ((12, "carrier since 2026-10-15: scan checklist §7b"),
                          (13, "Tr" + chr(0xE4) + "ger seit 2026-10-15: Scan-Checkliste §7b"),
                          (14, "Traeger seit 2026-10-15: Scan-Checkliste §7b")):
            reg = write(tmp, f"""## Y-{n} — carried by a checklist point
invariant: enumerated by hand, carried by the checklist
check: manual enumeration
mechanizable: no — not greppable · {clause}
instances: 5
repeat: yes
status: open
""")
            out, rc = run(reg)
            if "MECHANISM due" not in out and "carried by" in out and "§7b" in out:
                ok(f"{n} a named hand-check carrier is no mechanism due ({clause.split()[0]})")
            else:
                bad(f"{n} carrier clause ignored: {out.strip()[:200]}")

        # 15. NEGATIVE: the word "carrier" alone in the reason names no carrier — the class
        #     stays due, or the clause becomes a way to talk a backlog item away.
        reg = write(tmp, """## Y-15 — reason mentions a carrier, names none
invariant: still without a carrier
check: manual
mechanizable: no — a carrier would be nice
instances: 5
repeat: no
status: open
""")
        out, rc = run(reg)
        if "MECHANISM due" in out:
            ok("15 a reason without a named carrier stays due")
        else:
            bad(f"15 carrier talked away without a name: {out.strip()[:200]}")

        # 16. NEGATIVE (weak-checks audit 2026-11-29): a paths filter that matches no file read nothing - "ok (0 hits
        #     in 0 files)" with rc 0 hid the real hit in src/a.sh behind a typo (*.bash for *.sh).
        (tmp / "src" / "a.sh").write_text("x=$(python3 foo)\n", encoding="utf-8")
        reg = write(tmp, """## Y-16 — a search over nothing
invariant: no bare python3 in shell
pattern: \\$\\(python3
paths: --include=*.bash src
known:
instances: 1
repeat: no
status: closed
""")
        out, rc = run(reg)
        if rc == 1 and "search spans nothing" in out and "  ok  Y-16" not in out:
            ok("16 a search that reads no file is a failed search, never ok")
        else:
            bad(f"16 empty search space read as ok: rc={rc} {out.strip()[:200]}")
        reg = write(tmp, """## Y-16b — the same search over the right files (control)
invariant: no bare python3 in shell
pattern: \\$\\(python3
paths: --include=*.sh src
known: src/a.sh=1
instances: 1
repeat: no
status: closed
""")
        out, rc = run(reg)
        if rc == 0 and "  ok  Y-16b" in out:
            ok("16b control: the same search over the .sh file is ok with its known hit")
        else:
            bad(f"16b control failed: rc={rc} {out.strip()[:200]}")

        # 17. a TOOL carrier counts when its file is there (2026-12-06: 11 of 17 "MECHANISM due" named an existing tool),
        #     and the same entry with the file missing stays due - the negative half.
        (tmp / "tools").mkdir(exist_ok=True)
        (tmp / "tools" / "probe.sh").write_text("#!/bin/sh\n", encoding="utf-8")
        reg = write(tmp, """## Y-9 — a tool re-checks it
invariant: a tool re-runs this
mechanizable: tool — tools/probe.sh re-checks this
check: tools/probe.sh
instances: 4
repeat: yes
status: open
""")
        out, rc = run(reg)
        if "carried by a tool: tools/probe.sh" in out and "MECHANISM due" not in out:
            ok("17 a named tool file that exists carries the class")
        else:
            bad(f"17 existing tool not counted: {out.strip()[:300]}")
        (tmp / "tools" / "probe.sh").unlink()
        out, rc = run(reg)
        if "MECHANISM due - the named tool tools/probe.sh is not there" in out:
            ok("18 a named tool file that is missing keeps the class due")
        else:
            bad(f"18 missing tool counted as carrier: {out.strip()[:300]}")

        # 19. the tool line names the tool in prose, `check:` names the script by its bare name under scripts/
        (tmp / "scripts").mkdir(exist_ok=True)
        (tmp / "scripts" / "report.py").write_text("print(1)\n", encoding="utf-8")
        reg = write(tmp, """## Y-10 — a report re-checks it
invariant: a report lists it
mechanizable: tool — the report re-checks this
check: `python3 report.py` lists every site
instances: 3
repeat: no
status: open
""")
        out, rc = run(reg)
        if "carried by a tool: report.py" in out and "MECHANISM due" not in out:
            ok("19 a bare script name in check: is found under scripts/")
        else:
            bad(f"19 bare script name not resolved: {out.strip()[:300]}")

    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
