# Onboarding — from zero to your own brain

This is the human entry point into a brain setup built on this repo. Work through it
top to bottom; every step ends with a measurement, and only a green measurement moves
you forward. A Claude Code session started in this repo (or later in your fresh brain)
can execute these steps for you — you explain where you are, it runs the commands and
re-measures. The scripts referenced here all live in this repo.

**Prefer to be guided?** Clone this repo, `cd` into the clone, run `claude`, type
`/onboard`. An agent then walks you through the steps below in order, measures after each
one, stops on anything unexpected, and asks before every step that changes something
outside the clone. After a pause or a restart, type `/onboard` again: it measures where you
stand and goes on from there.

Throughout this document, `your-org` is a placeholder — replace it with the GitHub
organization that hosts your marketplace and private repos.

## 0. Prerequisites

Before anything else you need, in this order:

- **A GitHub account**, with any invitations to your org's private repos accepted.
- **Node >= 23.6** (nodejs.org) — suite MCP servers rely on native type stripping.
- **git** (git-scm.com).
- **Python 3.9 or newer** (stdlib only — the core scripts need no packages). The stock
  macOS `/usr/bin/python3` is 3.9 and is enough; the preflight fails below 3.9.
- **`gh` CLI, logged in over SSH** (`gh auth login`, choose SSH as the protocol —
  gh generates the key and uploads it to GitHub for you).
- **Claude Code** (claude.com/claude-code).

Windows: after EVERY installation, open a new terminal. Windows does not propagate
PATH changes to already-running processes — otherwise the preflight reports tools as
missing although they are installed, and you install things twice.

New to Claude Code, plugins and hooks? `docs/onboarding-explained.md` is the picture behind
these steps: the three layers (core, your brain, suites), the four carriers of behaviour,
the Windows traps in depth, and a glossary. Nothing in it has to be executed.

**SSH is recommended; HTTPS is enough.** Clones and fetches work over HTTPS, `claude plugin
marketplace add` falls back to HTTPS by itself ("SSH not configured, cloning via HTTPS"), and
the core plugin's entries name an HTTPS URL, so `claude plugin install` works without SSH too
(an entry of the form `"source": "github"` cloned over SSH only and stopped with
`Permission denied (publickey)` — measured on Windows, Claude Code 2.1.310). If a background
marketplace refresh still asks for SSH, let git take HTTPS for GitHub:
`git config --global url."https://github.com/".insteadOf git@github.com:`. The preflight measures both: it is green once
`ssh -T git@github.com` greets you by name, and it reports missing SSH only as a warning
when an HTTPS `git ls-remote` to GitHub succeeds; it fails only when neither works.

## 1. Preflight — measure, do not assume

```
bash scripts/preflight.sh
```

It checks OS, Node version, git (plus `core.longpaths` on Windows), Python, `gh`
login, access to GitHub (SSH, or HTTPS with a warning), and the `claude` CLI. It installs nothing. For
every red line it prints the exact fix; run it again after each fix — "I did it" is
not evidence, only the green re-check is. (On Windows, `scripts/preflight.ps1` is the
same set of checks for the PowerShell view; the Git Bash edition is authoritative.)

## 2. Marketplace registration — the default is ONLY the core

**Without a marketplace of your own** (one person, or a first try): this repo is its own
public marketplace, named `agent-brain`. Register it once, then install the core plugin:

```
claude plugin marketplace add arche-goah/agent-brain
claude plugin install brain-core-next@agent-brain
```

(`brain-core-next` while the stable channel's pin is older than v2.0.4 — see "Which
channel" below.)

It offers the core in two channels, both pinned to release tags of this repo, never to
`main`. `brain-core` is **stable**: a tag moves there only after it ran as a beta without
regression. `brain-core-next` is the **beta**: the newest tag under check, for a machine
that helps check it. Enable one of the two, never both — they ship the same skills and
hooks; to switch, `claude plugin disable brain-core@agent-brain`, then
`claude plugin install brain-core-next@agent-brain` (and the reverse to go back). The pins
move only on the core owner's word (AGENTS.md #12). The plugin carries the core's hooks
from tag v2.0.4 on (`claude plugin list` shows the version a channel installed), and they
run the helpers of your brain's `core/` submodule: step 3 is not optional — install,
create your brain, then start Claude in it. This marketplace carries the core only; suites
(step 4) come from a team marketplace.

**Which channel a new brain takes:** the one whose `ref` in
`.claude-plugin/marketplace.json` is the higher release tag — right after a release that is
the beta, `brain-core-next@agent-brain`. A channel pinned below v2.0.4 ships no hooks at
all: a brain on it runs without its gates, and `scripts/onboarding-verify.sh` check 5 stays
red. The newest tag of this repo (`git tag -l 'v*' --sort=-v:refname | head -1`) can be
newer than both refs for a while: a tag is cut before its pin moves.

**With your org's own marketplace** (a team that pins the core for itself): your org
publishes plugins through a marketplace repo that pins released tags of this repo.
Register it once, then install the core plugin:

```
claude plugin marketplace add your-org/claude-marketplace
claude plugin install brain-core@your-org
```

**Restart Claude Code afterwards.** Skills, hooks and the output style of a freshly
installed plugin are only read on the next start. Check with `claude plugin list`: the
core channel you chose (`brain-core` or `brain-core-next`) must be installed AND enabled.

Everything else in the marketplace (tool-domain suites) is opt-in — install a suite
only when you explicitly want and need it (step 4).

**Scope: install the core exactly ONCE — the binding part is the "once", not which
scope.** The same plugin id enabled in two scopes at the same time is a defect, not
belt-and-braces: every skill and hook loads twice and which version wins is left to the
harness. `scripts/onboarding-verify.sh` (step 6) prints the scope per core entry and
turns check 2 red on a duplicate; a single install is green in EITHER scope. Fix a
duplicate with `claude plugin uninstall <plugin>@your-org --scope project` (or
`--scope user` — keep the one you decided on).

**Which scope is the instance's decision.** Nothing in the core requires one: the
updater reads the enabled plugins from the user config, the project `settings.json` and
`settings.local.json` (the later one wins), and bootup, hooks and cache paths hang off the plugin, not off the scope. Choose by how
the machine is used:

- **`user` (the default) when Claude starts in more than one directory on that machine** —
  the brain, a suite checkout opened for a PR, an unrelated project repo. A
  project-scoped plugin is enabled only for sessions started in that directory, so
  everything outside it would run without bootup, hooks and the output style.
- **`project` when every session starts in the brain** and there is no session outside
  it. Then the plugin travels in the repo's own settings, which is one less thing to
  keep in sync per machine.
- **`project` is also the documented exception for a TRIAL beside an older setup that
  must stay untouched.** That one is temporary: when the trial ends, pick the scope that
  matches the two cases above, uninstall the other, restart Claude Code.

**One measurement to know before relying on `project` to travel:** `enabledPlugins` in a
project's `settings.json` was measured to register the marketplace at the trust dialog
but NOT to install the plugin (Windows, Claude Code 2.1.220). On that version a fresh
clone still needs `claude plugin install --scope project` by hand. If you measure
otherwise on a newer build, that is worth reporting back — it changes this paragraph.

## 3. Your own private brain

```
bash scripts/bootstrap-brain.sh ~/Projects/<your-name>-brain
```

This creates your brain from `templates/` (CLAUDE.md skeleton, instance rules, empty
feedback file, settings with hooks) and mounts this repo as the `core/` submodule,
checked out at its newest release tag (`BOOTSTRAP_CORE_REF=<tag|branch|commit>` picks
another; the bootstrap names the ref it took). One hand step afterwards (the template is deliberately generic): in your new brain's
`.claude/settings.json`, replace the placeholder `<your-org>` (angle brackets included)
with your real org — a Claude session in the brain does that for you if you ask. On the
public marketplace of step 2 the entry is named `agent-brain`, its repo is
`arche-goah/agent-brain`, and the plugin is the channel step 2 chose (today
`brain-core-next@agent-brain`).

**Your brain is yours:** a private repo under YOUR account, never shared. Creating
the remote and pushing stays with you.

Then start `claude` IN the brain directory and accept the trust dialog. Both
mistakes look identical ("style/hooks do nothing"): start in the wrong directory and
the project settings never apply; start in the right one and they stay silent until
the trust dialog is accepted. Only after trust is the brain actually on.

## 4. Optional: install a suite

Suites (one plugin per tool domain) are never part of the default scope. When you
need one:

```
claude plugin install <suite>@your-org
bash scripts/suite-install.sh <suite>
```

`suite-install.sh` puts the suite's working checkout at its released tag — it never
consumes an untagged state. Restart Claude Code after any plugin install.

## 5. Shell start: `claude` always lands in the brain

The most common stumbling block AFTER onboarding: new terminal, type `claude` — and
it starts a bare session in `$HOME`, without rules, hooks or style. Against that:

```
bash scripts/setup-shell-start.sh ~/Projects/<your-name>-brain
```

It writes a marked block (`brain shell-start`) into your shell profiles: every new
shell that starts in `$HOME` changes into the brain. Working in another repo stays
untouched — the block only fires on a start in `$HOME`. To remove it, delete the
marked blocks.

Then let `claude` ask what a session is for, in your brain:

```
node core/helpers/session-start.cjs setup
```

It puts a marked `claude` function into your shell profile (a dated copy of the file stays beside it); from the next new
terminal on, `claude` in the brain asks two things first: creative or technical, and which project. Skip it and your first
session leads you through it; `setup --off` switches it off for good. More: `core/docs/session-start.md`.

## 6. Verify + report

```
bash scripts/onboarding-verify.sh ~/Projects/<your-name>-brain
```

This checks the 11 points of `docs/onboarding-contract.md` and writes
`docs/maintenance/onboarding-report-<host>-<date>.txt` into your brain (never into
its root; `--out <file>` picks another place). Suite checks (6+7) read `SKIP` on a
core-only onboarding — that is correct, not red. Send the report back to whoever
invited you; it answers "does it run on your machine?" without screenshots.

## Optional: one brain on several machines

Two opt-in pieces, both off until the brain has their file:

- **Machine profile.** `bash core/scripts/machine-key.sh` prints this machine's key;
  `cp core/templates/machine-profile.md config/machines/<key>.md` and fill in alias, role
  and the sender id your shared-memory entries carry. Identity only — which tools a
  machine has is measured at every session start from `config/machines/probe-tools.txt`
  (one command name per line), never written into the profile. The session start prints
  one `machine:` line; once `config/machines/` exists, a machine without a profile is
  named there with the command to create it.
- **Session pull.** `cp core/templates/session-pull.json config/session-pull.json` (edit
  `extra`); the SessionStart hook `core/helpers/session-pull.sh` comes with the plugin
  (`hooks/hooks.json`). Every start then fast-forwards the brain and the
  repos `config/ecosystem.json` records; dirty or diverged checkouts are only reported,
  and the core submodule is never pulled — it follows the pin via `brain-update.sh`.
  `- Session pull: off` in a machine's profile keeps that machine still (a show machine).

## Afterwards: the maintenance rhythm

- The session start updates the core by itself (hold it on a show day with
  `.claude/rules/core-update.json`, CONVENTIONS "The sync beat"); by hand: `bash core/scripts/brain-update.sh` from your brain —
  one command that follows the marketplace pin on every layer (marketplaces, plugins
  with provenance check, `core/` submodule on the pinned tag, ecosystem.json).
  NOT `git submodule update --remote core`: that tracks `main` instead of the pin.
- Own changes to a suite or to the core: branch in that repo, PR, CI green, merge,
  tag, marketplace pin. Never in the plugin cache, never as a copy in your brain.
  **Without write access to this repo:** never fix the core locally and never work in a
  fork — open an issue (bug report, feature request, or local-deviation request) and it
  is fixed for every brain. `CONTRIBUTING.md` says how, and how to declare a local
  deviation meanwhile so your session start does not report it as undeclared.
  The working checkout belongs at `~/Projects/<repo-name>` — the repo's name, no
  abbreviation, so `ecosystem.json` entries match their repos and the next person
  finds the checkout.
- Details: `core/CONVENTIONS.md` — it sits in your brain after step 3.
