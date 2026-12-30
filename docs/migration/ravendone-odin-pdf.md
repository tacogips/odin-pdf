# Formal checks through raven alone, without the `.raven` link

Status: implemented and verified with focused checks. Base commit `dfc5a78`, which pins Raven `a3db4be`.
The fresh-clone trial used the reviewed prototype. The implementation checkout passed the formal task, the outline policy tests, the native mutation controls and the Lean vector comparison. The independent full-suite gate remains pending.
"Run" means observed in the prototype trial or the implementation checkout, and "read" means taken from the source.

## 0. What does not apply

- Rust reference: none. The reference is the behaviour of the base commit.
- Java: no check used it at the base. The `java` line in `mise.toml` is unused and goes.
- Copies of Raven's tests, demo project or setup script, a `lean-odin` or `quint-odin` link: none (`git ls-files`).
- Checked-in Lean bindings, `raven.model.json`, extractions, `.riela` workflows: none.
- New Lean theorems or Quint properties: none. No product rule changes.
- Threads, windows, GPU: none in this slice.
- Raven's migration lists do not name this project, so the list below comes from a new `git grep`.

## 1. Verified gap

| Gap | Where | Evidence |
| --- | --- | --- |
| **No task runs at the base.** `build:raven` starts `vendor/raven/cli/build_paths.py`, which the pinned Raven deleted; every other task depends on it | `mise.toml:35-54` | run: `can't open file`, exit 2 |
| Both scripts call the deleted `audit_axioms.py` | `scripts/check_outline.py:87`, `scripts/check_scalar.py:57` | read |
| Both scripts refuse to start without the link `.raven` | `scripts/check_outline.py:49-53`, `scripts/check_scalar.py:30-34` | read |
| The first Raven binary is written through the link | `mise.toml:46` | read |
| The dependency helper needs `build_paths.py` and the link | `.agents/skills/odin-package-design/scripts/deps.py:42-109` | read |
| The documented setup names `cli/build_paths.py`, which does not exist at this root | `AGENTS.md:20-36` | read |
| Neither model was ever checked exhaustively: 100 samples of 8 or 12 steps | `scripts/check_scalar.py:62`, `scripts/check_outline.py:17-18` | read |
| No `verify:formal`, no `raven.json`. Discovery leaves `tests/replay` unresolved, because it names no model | `raven verify --list` | run, exit 1 |

## 2. User journey

```text
git submodule update --init
mise trust && mise install
mise run build:raven              # builds the ignored bin/raven
bin/raven veil install --check    # must say ready; installing is the operator's step
mise run test
mise run verify:formal            # only proofs, models and replays
bin/raven verify proofs/scalar.qnt
```

A checkout with old links runs `bin/raven builds unlink` once.

## 3. Invariants

1. Every check of the base exists afterwards at the same or a larger scope (section 5).
2. No tracked file reads or writes `.raven` or `_apalache-out`. Scripts write only to `RAVEN_RUN_DIR`; without it they stop with a message.
3. Checks that run at the same time share no output name: `raven verify` uses `verify.*`, each `raven builds run` its own `run.*`.
4. The transitions and `safe` of both models are unchanged. Equal state counts before and after show it (section 4).
5. The public API and the behaviour of `pdf`, `scalar` and `outline_policy` do not change. No package imports Raven outside `tests/`.
6. No task name disappears, and `test` keeps every direct dependency of the base (`build:raven`). mise still builds Raven once.

## 4. Models

| Model, `safe` | Base | New | TLC, base text / new text (one-time control) |
| --- | --- | --- | --- |
| `proofs/scalar.qnt` | simulator, 100 samples of 8 steps, seed 42 | Veil, every reachable state: **holds, 2,878 states** | 2,878 / 2,878, holds |
| `proofs/outline.qnt` | simulator, 100 samples of 12 steps, seed 42 | Veil, every reachable state: **holds, 14,330 states** | 14,330 / 14,330, holds |

Both are also simulated 1000 times with 60 steps, and 100 random traces of each are replayed, as before.
Cold checker 89 s and 151 s, both on a loaded machine; warm 6 s and 7 s. Remaining Java: none. Checks without a verdict: none.

**Edit of the models.** On the base text Veil gives no verdict (exit 3): `assignments that read each other through a definition`.
Raven's README, step 4 of "Move an existing project", names the repair: bind the old values with `val` before the `all` block.
`step` in both files does that and nothing else. Guards, expressions, `init`, `safe` and the runs stay as they are.
This is not an adjusted verdict: TLC accepts the old and the new text with the same number of states, and Veil finds that number too.

What this establishes: the model never breaks its row, byte, work, depth and cursor limits for the six graphs and the listed limits, and never uses an undefined value.
The Lean theorems cover admission and accounting for all natural numbers. The replays tie both to the production code.

## 5. What replaces each old check

| Old check | Now |
| --- | --- |
| `lean -DwarningAsError=true proofs/*.lean`, `audit_axioms.py axioms` | `proof proofs/Outline.lean`, `proof proofs/Scalar.lean` |
| `raven quint check` | `model proofs/outline.qnt`, `model proofs/scalar.qnt`, which type check first |
| `raven quint test ... safe` (simulation, 100 replayed traces) | the same two lines, and `replay tests/outline_replay (proofs/outline.qnt)`, `replay tests/replay (proofs/scalar.qnt)` |
| `quint test --match` of six outline runs and `two_ascii_run`, each replayed | the same four lines: `6 runs`, `1 run` |
| none | `check proofs/outline.qnt (safe: veil)`, `check proofs/scalar.qnt (safe: veil)` |
| `odin build` of the two replay programs | `build tests/outline_replay`, `build tests/replay`, both with `-vet` |
| Lean vectors against production, 1,981 lines (exported oracle) | stays in `verify:outline` |
| four production mutants; two of them also against the vectors | stay in `verify:outline` and the new `verify:scalar` |
| native tests of `.`, `scalar`, `tests/scalar`, `outline_policy`, `tests/outline` | stay in the same two tasks |
| the same tests with `-o:speed` | `mise run test:release`, see below |

Dropped as repetition: the run of the unchanged binary on the same trace after each mutant (`restored-*.log`), and the second pass over the tests of `.`, which both `test` and `verify:outline` ran.

**Decisions**

- **Traces for the mutants.** The scripts generated them with a direct `quint test --out-itf`. Raven has no command that writes the traces of named runs. The four traces are checked in under `tests/regression` instead. So the scripts need no Quint, and `raven verify` replays the traces on the original code. If a model changes shape, the replay fails visibly.
- **`lean --run`** stays the one direct call of a proof tool. It runs the oracle program and proves nothing; Raven has no command for it. The script takes the pinned `lean` by its path and no longer puts Lean's `bin` on PATH.
- **Optimized builds.** The owner's rule is `-o:none` by default and `-o:speed` with `ODIN_CHECK_RELEASE=1`, as in the sibling projects. `test:release` runs the whole suite that way. It was not run in this slice, which forbids optimized builds.
- **`deps.py`** is Raven's copy with one difference: the fallback `.raven/raven` is removed, because of invariant 2.
- **`scripts/odin_paths.py`** is no Raven helper. It names the compiler scratch directory and stays.

## 6. Files

By hand: `mise.toml`, `raven.json` (new), `.gitignore`, `proofs/outline.qnt`, `proofs/scalar.qnt`, `scripts/check_outline.py`, `scripts/check_scalar.py`,
`scripts/controls.py` (new, the steps both scripts share), `outline_policy/policy.odin` (comment only), `AGENTS.md`, `README.md`, `.agents/skills/odin-package-design/SKILL.md`.
Copied: `.agents/skills/odin-package-design/scripts/deps.py`. Generated: `tests/regression/{outline_entry_boundary,outline_work_exact,outline_preorder,scalar_two_ascii}.itf.json`.
No file is deleted. No other file needs a mechanical rule; the search is
`git grep -nIE '(^|[^[:alnum:]_])\.raven([^[:alnum:]_]|$)|_apalache-out|build_paths|audit_axioms' -- ':!vendor' ':!docs/migration'` and must end empty.

**Production Odin.** This slice needs no change of production code. The workflow's gate demands a changed production file. The one change is a comment at the top of `outline_policy/policy.odin`. It says which proof, model and replay cover the package, and that `scripts/check_outline.py` mutates three of its lines by their exact text. That is worth stating, because an edit of such a line stops the script. The reviewer should judge it as a comment and nothing more.

`scripts/controls.py`:

```python
run_dir() -> Path                      # RAVEN_RUN_DIR, or RuntimeError with the right command
invoke(args, *, log, cwd=ROOT, expected=0, echo=True) -> str   # complete output in log; other exit status raises
build(package, out, *, log, cwd=ROOT, flags=())                # odin build -o:none
copy_parts(clone, parts); mutate(clone, relative, needle, replacement)  # exactly one site, else RuntimeError
```

Failure paths: any unexpected exit status, a missing or ambiguous mutation site, a wrong number of vector lines, or a mutant that fails for another reason ends the script with exit 1. Raven then keeps the run directory with all logs and prints its path. A missing Veil installation blocks the two `check` parts and names the install command.

## 7. Tasks

```toml
[tasks."verify:formal"]
depends = ["build:raven"]
description = "Check the proofs, models and replays that raven verify --list names"
run = "bin/raven verify --jobs 2"
```

`raven.json`:

```json
{
  "version": 1,
  "models": {
    "proofs/outline.qnt": {"verify": ["safe"]},
    "proofs/scalar.qnt": {"verify": ["safe"]}
  },
  "replays": {
    "tests/outline_replay": {"models": ["proofs/outline.qnt"], "flags": ["-vet"]},
    "tests/replay": {"models": ["proofs/scalar.qnt"], "flags": ["-vet"]}
  }
}
```

| Task | Content |
| --- | --- |
| `build:raven` | `mkdir -p bin`, `odin build vendor/raven/cli -o:none -out:bin/raven` |
| `verify:packages` | body unchanged |
| `verify:scalar` (new) | below `bin/raven builds run`: tests of `scalar`, `tests/scalar`, then `scripts/check_scalar.py` |
| `verify:outline` | the same for `outline_policy`, `.`, `tests/outline`, then `scripts/check_outline.py` |
| `test` | depends on `build:raven` (as at the base), `verify:packages`, `verify:formal`, `verify:scalar`, `verify:outline`; no body |
| `test:release` (new) | `ODIN_CHECK_RELEASE=1 mise run test` |

## 8. Acceptance

Expected values come from the source or TLC, not from the new output.

| Check | Expected |
| --- | --- |
| `bin/raven verify --list` | 12 parts, 0 skipped, 0 unresolved, exit 0 |
| `mise run verify:formal` | 12 passed; the `check` logs say 2,878 and 14,330 states |
| `mise run verify:outline` | 12, 26 and 3 tests; `vector lines compared: 1981` = 1 + 6·5·6 + 6·4·5·3·5; `outline controls passed` |
| `mise run verify:scalar` | 4 and 4 tests; `scalar control passed` |
| `mise run test` in a fresh clone, path with a space | exit 0; no `.raven`, no `_apalache-out`; `git status` clean |
| `bin/raven builds prepare`, then `bin/raven builds unlink` | both links gone, `bin/raven home` prints the same directory |
| a script without `RAVEN_RUN_DIR` | exit 1 and the message with the right command |

Mutation controls. C1 to C4 run on every `mise run test`; C5 and C6 once, in a scratch copy.

| | Change | Must fail with | Tried |
| --- | --- | --- | --- |
| C1 | `scalar/utf16.odin`: a resumed step gets the whole budget back | `step 2: whole-prefix mismatch` | yes |
| C2 | `policy.odin`: `t.rows >= lim.rows` becomes `>` | `state mismatch`, and different vectors | yes, step 4 |
| C3 | `policy.odin`: `n > limit - used` becomes `>=` | `state mismatch`, and different vectors | yes, step 4 |
| C4 | `policy.odin`: take the oldest pending frame | `state mismatch` | yes, step 2 |
| C5 | `outline.qnt`: `w2 > lim_work` becomes `w2 > lim_work + 1` in `stage` | `raven quint refute COPY safe` exits 0: `violated safe` | yes, 3 states |
| C6 | `scalar.qnt`: `width > budget` becomes `width > budget + 1` | the same | yes, 2 states |

Trial: `mise run --jobs 2 test` in the fresh clone, exit 0 in 50 s with warm checkers. The type check and the safety check of the workflow reported nothing.

Implementation: `mise run --jobs 2 verify:formal` passed all 12 parts in 49 s. The Veil logs reported 2,878 scalar and 14,330 outline states. The focused outline policy run passed 12 tests. The Lean comparison matched all 1,981 vector lines and the native checks caught C1–C4. A link trial in a path with spaces removed both old links and preserved the output directory. Both control scripts reported their managed command when started without `RAVEN_RUN_DIR`. The reviewed TLC and C5–C6 logs still apply to the unchanged model inputs.

## 9. Instructions

1. Save `git grep -nIE '(^|[^[:alnum:]_])\.raven([^[:alnum:]_]|$)|_apalache-out|build_paths|audit_axioms|raven' -- ':!vendor' ':!docs/migration'` as the before list. A use that section 1 does not name goes into the notes.
2. `git apply design-prototype.patch` from the shared notes. Read it against this text; this text decides. The parts:
   1. `mise.toml`, `raven.json`, `.gitignore` (remove `.raven` and `_apalache-out`, add `/bin/`).
   2. `step` of the two models, section 4.
   3. The four traces. They come from `quint test proofs/outline.qnt --match '^(entry_boundary_run|work_exact_run|preorder_run)$' --backend rust --seed 42 --out-itf 'DIR/{test}.itf.json'` and the same for `two_ascii_run`. Only `format` and `source` are kept in the top `#meta`, so no date or time zone is tracked.
   4. The three scripts and `deps.py`.
   5. The comment in `outline_policy/policy.odin`.
   6. `AGENTS.md` (engines, "Fewer runs", output), `README.md` (development commands), `SKILL.md` (the two places that described the link).
3. Run the workflow's type check. Run `mise run build:raven` and `bin/raven veil install --check`. If it does not say `ready`, stop and report. Never install, clean or move Veil.
4. Run `bin/raven verify --list`, `mise run verify:formal`, `mise run verify:packages`, `mise run verify:scalar`, `mise run verify:outline`, with complete logs in the notes directory. Another verdict or state count is a finding: report it and stop.
5. If `.raven` exists in this checkout, run `bin/raven builds unlink`.
6. In a scratch clone: the fresh-clone check, the link check, and C5 and C6. A scratch clone needs `MISE_TRUSTED_CONFIG_PATHS` in the environment of that command. Do not repeat the TLC runs; their logs are `design-tlc-*.log`.
7. The search of section 6 is empty. No tracked file holds a machine path or user name. `git diff --check` and the safety check are clean.
8. Write the notes: the tables of sections 4 and 5, the consumer list, the runs saved, and the Raven items below. Add your own times here.

**Runs saved.** The suite starts no fewer Lean or Quint processes: it gained two exhaustive checks. The native tests of `.` run once instead of four times by default, and each replay program is built once for all its traces. The larger saving is the rule in `AGENTS.md` to reuse results.

## 10. Consumers

Read from the neighbouring repositories at their present commits. Emaki and Noko have this repository as a submodule at `06a826f`; Bukko reaches it through Emaki.
**No consumer calls a script or task of this repository.** They import `.`, `scalar` and `outline_policy`, whose files and API stay. Their own `.raven` is not touched.

| Consumer | With the new pin |
| --- | --- |
| Noko | update the line `vendor odin-pdf` in `odin/connectors/host/pins.lock`; its check compares it with the submodule commit |
| Emaki | nothing required. Five test drivers copy `vendor/odin-pdf` and skip `.raven`; add `bin` to the skipped names if Raven is ever built inside the submodule |
| Bukko | nothing |
| all | a checkout whose submodule has old links runs `raven builds unlink --project vendor/odin-pdf` once, since the links are no longer ignored there |

## 11. Raven

No defect found. One missing command: no `raven` command writes the traces of named runs. Example: `raven quint test proofs/outline.qnt safe 100 12 42` keeps only random traces; for `entry_boundary_run` one needs `quint test --out-itf`. Recorded for the owner, not worked around: the project checks in the four traces.

## 12. Gekko gaps

None. No code here is duplicated between Emaki and Bukko.

## 13. Left open

- `test:release`, before a release.
- The edits in Noko and the other consumers, with their next pin.
- Refreshing the four traces is manual. It is needed only if a model gains or loses a variable.
