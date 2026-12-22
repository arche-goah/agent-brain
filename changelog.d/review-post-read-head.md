- **A review names the head that was read, not the head of the moment** (test: T1)
  (level: writer; higher: design — a review tied to the diff it read (a tree or patch id) would also survive a rebase that changes nothing, not built: every reader keys on the head sha;
  debt: none). `review-post.py` took the PR's head when it WROTE the body. Measured 2026-12-22 on the Windows instance
  over one review run: 3 of 72 reviews named a head nobody had read - a merge of the base had landed between the read
  and the post - and each needed a correction on its PR. The reviewer now gives the head it read as `--head <sha>`
  (7 to 40 hex, written in full); a PR that moved since is refused, nothing is written, and the refusal names the
  command that shows what came in (`gh api repos/<repo>/compare/<read>...<live>`). The environment seam
  `REVIEW_POST_HEAD`, which the same instance had used as a stopgap, is gone: one way to name the head. The hold text of
  `content-review-gate.cjs` and `docs/content-review.md` show the new form. Fixture `test-review-post.sh`: a moved PR
  is refused with the delta command, a call without `--head` writes nothing, a short head is written in full.
