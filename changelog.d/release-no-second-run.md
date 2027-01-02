- **A release tests its code once, not three times.** On release 2.2.1 the full run on macOS, Windows and Linux was green at the
  head of the cut; the release commit on top changed the changelog, the version line and the pin. Still all 306 suites ran a
  second time by hand (15 min, load 28 while another session measured at a desk) and the merge lint ran the fixtures of all
  82 members a third time, because main had moved by one pin line; for the same line the push to main and the tag each
  started the three systems again. Four readers now take the run that exists: job `proven` of `ci.yml` also reads a merge whose
  tree differs from the train's only by text, version or pin lines as the train's state,
  `release-preflight.sh` check 8 counts the full run of the cut for every member merged into it, `merge-request-gate.cjs`
  counts it for the release PR when GitHub holds that run itself and not only three green names, and `core-merge-lint.sh` stamps a base that moved only by text, version or pin lines on a
  clean merge. The preflight also compares main with the cut: code in the merge commit or a push without a PR is red. A member outside the cut, a run with a missing or red system, code on top of the run and code on the base
  are judged as before; the other side's content review is untouched. (test: T1,
  scripts/release-preflight-test.sh, scripts/test-merge-request-gate.sh, scripts/test-core-merge-lint.sh)
  (level: reader; higher: writer - the full run already writes the record GitHub keeps, the readers did not look at it; debt: none)
