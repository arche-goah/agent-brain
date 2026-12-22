- **`shared-memory-post.py` names only the paths its own run wrote** (test: T1)
  (level: writer; higher: design — one checkout per session would end shared dirty trees altogether, not built: the sessions of one machine share the checkout on purpose;
  debt: none). Without `--push` the closing list and its `git add` line named every changed path of the checkout.
  Measured 2026-12-22 on the Windows instance, two sessions in one checkout: the list of one post carried three files
  of the other session's unsaved entry, and the printed line would have committed them. The writer reads the changed
  paths once before it writes (it did so already, for `--push`) and now keeps their bytes: a path changed before the
  run and the same after it is left out and named as such; a path changed before AND written by this run - the root
  index, an area's LOG - stays in the list with one line saying it carries both, so the page does not lag behind on
  the remote. `--push` commits the same list. Fixture `shared-memory-post-test.py`: two sessions without `--push`
  (list, next line, the left-out line, the root index) and the control alone in a clean checkout.
