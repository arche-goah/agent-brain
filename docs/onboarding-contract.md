# Onboarding contract — what must be TRUE after onboarding

> Target state as a file + a check against it (order fidelity #6: a gate that only
> checks its own change cannot see that the whole is broken).
> `scripts/onboarding-verify.sh` checks every line and writes
> `docs/maintenance/onboarding-report-<host>-<date>.txt` into the verified brain —
> never into its root (an artifact has no seat in the root whitelist); `--out <file>`
> overrides the place.
>
> **The default scope is ONLY the core brain** (brain-core plugin + own brain with
> the `core/` submodule). Additional suites — tool-domain plugins from your
> marketplace — are installed exclusively on explicit request; their checks only run
> when a suite is actually installed (otherwise `SKIP`, not red).

| # | Check | Green means |
|---|---|---|
| 1 | `gh auth status` + `ssh -T git@github.com` | `gh` is logged in (mandatory); SSH greets you too. gh without SSH is `WARN`, not red — HTTPS through gh is enough to start, as in the preflight |
| 2 | `claude plugin list` | marketplace registered, `brain-core` installed AND enabled (suites noted as opt-in only) |
| 3 | plugin skills present | at least 1 core skill findable in the plugin cache (suite skills only with an installed suite) |
| 4 | output style | `caveman.md` comes from the brain-core plugin cache |
| 5 | SessionStart hooks | own brain exists and `core/helpers/session-bootup.sh` runs at SessionStart — shipped by the enabled brain-core plugin (`hooks/hooks.json`, since 2.0.4) or wired in a settings scope (`hook-coverage.py --runs`); the script runs |
| 6 | suite runtime deps | *only with an installed suite:* `node_modules` present — the plugin's npm install hook has fired |
| 7 | suite MCP startable | *only with an installed suite:* server manifest in the plugin cache + node >= 23.6 (a live round-trip needs the connected device) |
| 8 | leak check across the own tree | no foreign home paths or names landed in the own brain |
| 9 | `suite-check.py .` in the core checkout | the contract is verifiable on YOUR side, not only at the sender's |
| 10 | `ecosystem-sync.py` | your state is nameable (repo x commit x version) |
| 11 | shell start into the brain | marker `brain shell-start` in the shell profile — a bare `claude` in a fresh terminal starts IN the brain, not as a bare `$HOME` session |
| 12 | shared-memory self | *only with a shared-memory checkout:* `SHARED_MEMORY_SELF` set in the brain's `env` block — the session-start inbox filters to entries for this instance, the LOG rotation can name its own entries. Its FIRST token is this device's id: it must be listed in the shared memory's `parties.json`, and `scripts/device-status.py report` records under it which core, plugin channel and suites the device runs (`devices/<id>.json` — one file per device, written by that tool only, versions/commits/dates, never a path) |
| 13 | person repo | *only once set up:* `.claude/rules/person-text.json` names the private repo of this person, its clone is here and `.claude/rules/person/` holds the current copies (`docs/person-repo.md`). Not set up, or declined by the person = `SKIP` with the reason |

Negative control (part of the acceptance, not of everyday use): deliberately break
one check (e.g. disable the plugin) — the verifier MUST turn red. A verifier that
can only go green is decoration.
