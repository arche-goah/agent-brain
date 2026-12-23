- **Folders the operator opens are laid out for the operator** (operator decision 2026-11-29). File Rules carry one new
  line, `docs/human-navigable-folders.md` the full text: the current version on top, superseded ones in `old/`, working
  material in one work folder, a map at every root, no junk. `scripts/folder-hygiene.py` checks the folders an instance
  names in `.claude/rules/folder-hygiene.json`; the session close runs it over what the session itself wrote. Without
  that file nothing is checked.
  (test: `scripts/folder-hygiene-test.py`)
  (level: writer; higher: design - no tool sees every program that saves a file; debt: rules 2 and 4 of the text are
  read by nobody but the agent)
