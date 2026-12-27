"""json_file.py - the ONE reader of a JSON file a core script reads from a brain (instance rules, templates, settings).

WHY (weak-checks audit 2026-11-29, measured on copies): the scripts opened these files with `encoding="utf-8"` inside a
try/except whose fallback is "no file". A UTF-8 byte order mark - what Windows PowerShell 5.1 writes with
`Out-File -Encoding utf8` - makes `json.loads` raise, so a BOM'd stop-checks.json was reported as if it were absent
(hook-coverage.py said nothing about a registered check the core does not ship, template-drift.py named no missing
stop check). One comma too many did the same, without a word. The Node helpers have no
shared reader: most take the mark off in their own JSON.parse line.

    load(path, missing=None)            the value; `missing` when the file is absent; raises Unreadable when the file
                                        is there but cannot be read as JSON (bad bytes, bad JSON, a folder, no access)
    load(path, missing, notes=<list>)   the same, but an unreadable file appends one line to `notes` and returns
                                        `missing` - the caller prints the notes, so the fallback is said, never silent
    decode(raw)                         bytes -> str: UTF-8 with or without a BOM, UTF-16 with a BOM

A missing file stays each caller's own documented case; only a PRESENT file that cannot be read changes from silence to a
line. `Unreadable` is no ValueError on purpose: an old `except (OSError, ValueError)` around the call does not swallow it.
scripts/py-json-reader-lint.py holds the readers that still open JSON with plain `utf-8` on a shrink-only list.
"""
import codecs
import json
from pathlib import Path


class Unreadable(Exception):
    """A JSON file that is there but cannot be read."""

    def __init__(self, path, why):
        super().__init__(f"{path}: present but cannot be read as JSON ({why})")
        self.path = str(path)
        self.why = why


def decode(raw):
    """The text of a JSON file's bytes: a UTF-8 BOM is dropped, a UTF-16 BOM selects UTF-16, else strict UTF-8."""
    if raw.startswith(codecs.BOM_UTF8):
        return raw[len(codecs.BOM_UTF8):].decode("utf-8")
    if raw.startswith((codecs.BOM_UTF16_LE, codecs.BOM_UTF16_BE)):
        return raw.decode("utf-16")
    return raw.decode("utf-8")


def load(path, missing=None, notes=None):
    """The parsed JSON of `path`. Absent -> `missing`. Present but unreadable -> Unreadable, or, with a `notes` list,
    one line appended to it and `missing` returned."""
    try:
        raw = Path(path).read_bytes()
    except (FileNotFoundError, NotADirectoryError):  # absent, or a path component is a file: nothing there
        return missing
    except OSError as e:  # a folder, no access
        err = Unreadable(path, e.strerror or type(e).__name__)
    else:
        try:
            return json.loads(decode(raw))
        except UnicodeDecodeError as e:
            err = Unreadable(path, f"not UTF-8 or UTF-16 text: {e.reason} at byte {e.start}")
        except ValueError as e:
            err = Unreadable(path, f"not valid JSON: {e}")
    if notes is None:
        raise err
    notes.append(f"{err} - read as if it were absent; fix the file")
    return missing
