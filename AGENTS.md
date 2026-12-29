# Odin development

Use the odin-coding skill for package changes, raven-quint for state machines
and raven-lean for verified algorithms. Work from a reviewed invariant or theorem
and implement the smallest change that satisfies it. Verify in the stages below.
Keep generated traces and binaries under .raven. Check in a minimized failing
trace under tests when it becomes a regression test.

Use the homebrew-release skill for Odin CLI archives, GitHub Releases for
Homebrew, tap formula updates and installation checks.

For Odin package boundaries and dependency checks, use the
[odin-package-design skill](.agents/skills/odin-package-design/SKILL.md).
Run `mise run verify:packages` after changing imports. Update its checks
when replacing the sample packages with your own.

## When to verify

Check the idea early and the whole project once. Do not run the complete
`mise run test` after every change.

1. **Design.** For a new or changed state machine, write the Quint model and its
   invariant, simulate it, then model check it. For a verified algorithm, write
   the Lean theorem to be proved. Do this before writing the Odin code: a wrong
   model costs minutes here and a rewrite later.
2. **While coding.** Run `odin check` on the changed package, its own tests, and
   the safety or package checks of this file that apply.
3. **When a part is finished.** Run only the models and proofs of that part, and
   replay its traces against the real Odin code.
4. **Final version, before a merge or release.** Run the complete `mise run test`
   once. Repeat it if anything it checks changes afterwards; a change to prose
   alone needs no repeat.

An intermediate review runs the checks of the change, not the complete test. Name
the checks left for stage 4 in the report. If a change reaches shared code, also
run the tests of the packages that import it.

Use models and proofs where they pay off: several states, concurrency, recovery
after a crash, and calculations that must be exact. Plain commands, formatting
and configuration need ordinary tests only.

## Temporary files

On a clean checkout, run `mise run build:raven` to bootstrap the pinned Raven
CLI. The task builds a temporary CLI to validate and prepare the configured
output before installing Raven under `.raven`. Then run this sequence before
changing HOME or writing verification output.

```sh
expected=$(.raven/raven builds path) || exit $?
if [ -L "$expected" ]; then echo "Invalid configured Raven destination" >&2; exit 1; fi
if [ -e .raven ] || [ -L .raven ]; then
  active=$(.raven/raven home) || exit $?
  if [ ! -L .raven ] || [ ! -d .raven ] || [ "$active" != "$expected" ]; then
    echo "Invalid Raven placement" >&2; exit 1
  fi
fi
.raven/raven builds prepare || exit $?
output=$(.raven/raven home) || exit $?
target=$(.raven/raven builds path) || exit $?
if [ -L "$expected" ] || [ ! -L .raven ] || [ ! -d .raven ] || [ "$output" != "$expected" ] || [ "$target" != "$expected" ]; then
  echo "Invalid Raven placement" >&2; exit 1
fi
root=$(python3 -B scripts/odin_paths.py) || exit $?
```

Run the commands from the checkout root. Stop on placement errors.
Never replace an existing directory or link
during normal setup. Use the captured paths after switching HOME.
For disposable foreground test binaries use `raven builds run` and the
child's `RAVEN_RUN_DIR`. Keep durable evidence outside that directory.

Use `python3 -B scripts/odin_paths.py --logical` to display paths through
the configured root, including `~/.builds` symlinks. The default form returns
the same directory with links resolved for tools that require it. Always
quote the result. Run checks directly in the current background job without
opening a terminal window or creating a `.command` launcher.
