- **A review and an OS OK name the head that was read or run, not the head of the moment** (test: T1)
  (level: writer; higher: design — a review tied to the diff it read (a tree or patch id) would also survive a rebase that changes nothing, not built: every reader keys on the head sha;
  debt: the writer cannot prove the sha was read - it can only refuse to take one itself). `review-post.py` took the
  PR's head when it WROTE the body. Measured 2026-12-22 on the Windows instance over one review run: 3 of 72 reviews
  named a head nobody had read - a merge of the base had landed between the read and the post - and each needed a
  correction on its PR. The reviewer now gives the head it read as `--head <sha>` (7 to 40 hex, written in full); a PR
  that moved since is refused and nothing is written. The refusal names the command that shows what came in, the one
  for a branch that was moved back (the first then shows nothing), and says a mistyped sha looks the same. A missing
  `--head` is named together with every other error, and its text gives no command for "the head now" - pasting that
  answer would be the old defect with a flag in front. When gh gives no answer the head is unreadable; the pull ref,
  which can stand a push behind the branch, no longer decides a refusal. The sister writer `post-os-ok.sh` had the same
  defect whenever its variable was unset and takes the head as its fifth argument now. The environment seams
  `REVIEW_POST_HEAD` and `POST_OS_OK_HEAD` are gone: one way to name the head. The hold text of
  `content-review-gate.cjs` and `docs/content-review.md` show the new form. Fixtures `test-review-post.sh` (a moved PR
  with both commands, no `--head` alone and with another error, gh without an answer, a short head) and
  `test-os-ok-form.sh` (no head, gh without an answer).
