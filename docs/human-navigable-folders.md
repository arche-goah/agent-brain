# Folders the operator opens

The full text behind the File Rules line in `rules/working-rules.md` (operator decision 2026-11-29: a clean folder
structure is a rule of the core, generic and flexible per operator, always for the human who navigates it).

A folder grows for the agent that fills it: every version of a list stays where it was written, scripts lie beside the
offer, renders beside the plan. The agent finds its file by name. The operator opens the folder and sees thirty files, and
the one that counts is not marked.

1. **The current, approved version lies on top, every superseded one in `old/` beside it.** Versioned names
   (`<name>_v<N>_<date>`) stay. Whoever writes a new version moves the one before it, in the same step. A draft that is
   not approved yet says so in its name or in the folder's map.
2. **What the operator reads, sends or edits lies on top; working material lies in one work folder.** Scripts, scans,
   references, test renders and notes go there. A file that a tool must find at the root (`CLAUDE.md`, `AGENTS.md`, a
   plugin manifest, `LICENSE`) stays at the root.
3. **Every root has a map:** a `README.md` in the operator's language that says which folder holds what. Where a repo has
   to stay in another language, the operator's map lies one level up, in the folder that holds the repos.
4. **A document the operator edits further is built to be edited:** a list with sums is a spreadsheet with a formula in
   every total, a text is an editable document, not a rendered page.
5. **No helper junk where the operator looks:** system files, caches, autosave copies.
6. **Which folders count, and what the work folder is called, is instance data:** `.claude/rules/folder-hygiene.json`
   (template `templates/rules-instance/folder-hygiene.json`).

`scripts/folder-hygiene.py` checks 1, 3 and 5. The session close runs it with `--recent`, so the session that wrote a new
version also clears the old one away. Measured on the macOS instance with the check but without that step: 39 findings in
14 folders after a clean-up on 2026-11-29, 72 in 15 folders on 2026-12-22.
