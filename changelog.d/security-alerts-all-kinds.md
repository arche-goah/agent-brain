- **The session start names open secret and dependency alerts, not only code scanning.**
  `scripts/code-scanning-alerts.sh` also reads secret scanning and Dependabot of every repo of the owner, one line for
  all three, with the manifest or the kind of secret. No answer from any repo is now said as "NOT checked". Measured
  2026-12-13 on the macOS instance: a vulnerable dependency in a suite's lock file stood open, and only a local script
  named it.
  (test: `scripts/test-code-scanning-alerts.sh`)
  (level: reader; higher: writer - the alerts are GitHub's; debt: a kind that is off in a repo is skipped without a word)
