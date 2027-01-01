# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem,
implement the smallest change that satisfies it, then run `mise run test`.
Use `mise run verify:formal` for proofs, models and replays only, and
`bin/raven verify --list` to see what it covers.
Check in a minimized failing trace under `tests/regression` when it becomes a
regression test; `raven verify` replays it.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports. Update its checks
when replacing the sample packages with your own.

## Models

- What must hold: `bin/raven quint verify MODEL --invariant NAME`. What must be
  violated, a witness or a mutant: `bin/raven quint refute MODEL NAME`.
- Exit 0 is the expected verdict, 1 the opposite, 2 usage, 3 no verdict. Exit 3
  is never a pass. A changed verdict is a finding: report it, do not adjust the model.
- Bind values of the old state with `val` before the `all` block of an action.
- At most two heavy searches at once, three minutes each.

## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: only its models and proofs, with `bin/raven verify PATH`.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete test suite: once, before the merge. `mise run test:release` adds the
  optimized builds before a release.

## Output

`mise run build:raven` builds the pinned Raven to the ignored `bin/raven`.
`bin/raven veil install --check` must say `ready`; installing Veil is a step of
the machine, not of this project. Do not set `RAVEN_VEIL_HOME` here.

Write disposable files to `$RAVEN_RUN_DIR` below `bin/raven builds run -- PROGRAM`.
Write lasting output to the directory that `bin/raven home --create` prints.
Capture that path before changing HOME, and always quote it. In a checkout with
old links run `bin/raven builds unlink` once.

Use `python3 -B scripts/odin_paths.py` for a compiler scratch directory outside
the checkout, and `--logical` to display it through the configured root. Run
checks in the current job without opening a terminal window or creating a
`.command` launcher.

## Time budget

A slow check is a defect of the check. On an otherwise idle machine the complete
test takes at most 30 minutes, at most 10 when nothing changed, and one task at
most 5. When a check exceeds this, measure what its time is spent on and remove
work before running more of it in parallel. State the cause in the report.

- After a failure repeat only the checks that failed or whose inputs changed. A
  script or agent workflow that retries follows the same rule.
- Every model and proof runs through one `raven verify`, never one after another
  in a list of commands, and never again in a second task.
- Compile a package once for each set of compile-time flags and select its tests
  at run time.
- Injected faults prove that a check can fail. Run them when that check changed,
  on request, and before a release, not in the complete test.
- Count whole test runs, builds and agents of all checkouts together when choosing
  how many run at once. A large Odin build uses every core and several gigabytes.
- One whole test of a repository at a time on a machine. An agent never starts one
  to prove its own change, and it leaves no process behind.
- Before the whole test look for fault controls whose text the change removed. This
  takes seconds, and the whole test would find them an hour later.
- Take the number and names of tests from the source. Never write a fixed count
  that every new test has to change.
- Run the complete test of a joined branch before the next branch is joined.
- A whole test reports failures while it runs. Do not call a running test clean
  because its log shows none yet.
- The commit message of a repair has lines `Problem:`, `Cause:`, `Fix:` and
  `Checked:`, with numbers before and after and with what was not checked.
