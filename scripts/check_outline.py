#!/usr/bin/env python3
"""Run the outline proof, model, production replay, vector and negative-control checks.

Everything runs inside one Raven managed run. Evidence logs are written below the Raven
home; nothing is written to a fixed scratch path or the system temporary directory.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
RAVEN = ROOT / '.raven' / 'raven'
SEED = '42'
QUINT_SAMPLES = '100'
QUINT_MAX_STEPS = '12'
RUNS = ('preorder_run', 'entry_boundary_run', 'work_exact_run', 'work_short_run',
        'cycle_run', 'depth_run')


def invoke(args, *, cwd=ROOT, env=None, log=None, expected=0, echo=True, capture=None):
    print('+', ' '.join(map(str, args)), flush=True)
    result = subprocess.run([str(x) for x in args], cwd=cwd, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if echo:
        print(result.stdout, end='', flush=True)
    print('exit status:', result.returncode, flush=True)
    if log is not None:
        log.write_text(result.stdout + f'\nexit status: {result.returncode}\n')
    if capture is not None:
        capture.write_text(result.stdout)
    if result.returncode != expected:
        raise RuntimeError(f'unexpected exit status {result.returncode}: {args}')
    return result.stdout


def mutate(clone, relative, needle, replacement):
    source = clone / relative
    text = source.read_text()
    if text.count(needle) != 1:
        raise RuntimeError(f'production mutation site missing or ambiguous: {needle!r}')
    source.write_text(text.replace(needle, replacement))


def main():
    os.chdir(ROOT)
    if not RAVEN.is_file() or not (ROOT / '.raven').is_symlink():
        raise RuntimeError('prepared pinned Raven link and executable required')
    home = Path(invoke([RAVEN, 'home']).strip().splitlines()[0]).resolve()
    configured = Path(invoke([RAVEN, 'builds', 'path']).strip().splitlines()[0]).resolve()
    if home != configured or home != (ROOT / '.raven').resolve() or not home.is_dir():
        raise RuntimeError('invalid Raven placement')
    if len(sys.argv) == 1:
        invoke([RAVEN, 'builds', 'run', '--', sys.executable, __file__, '--managed'])
        return
    if sys.argv[1:] != ['--managed'] or not os.environ.get('RAVEN_RUN_DIR'):
        raise RuntimeError('must run inside Raven managed run')
    run = Path(os.environ['RAVEN_RUN_DIR']).resolve(strict=True)
    if run.parent != home or not run.is_dir():
        raise RuntimeError('invalid managed run directory')
    evidence = home / ('outline-check-' + str(time.time_ns()))
    evidence.mkdir()
    print('evidence:', evidence.relative_to(home), 'seed:', SEED, flush=True)

    # Lean always comes from the mise-pinned install, never from an ambient environment
    # variable or global tool.
    lean_root = Path(invoke(['mise', 'where', 'github:leanprover/lean4']).strip())
    lean = lean_root / 'bin' / 'lean'
    lean_env = os.environ.copy()
    lean_env['RAVEN_TOOL_LEAN'] = str(lean)
    lean_env['PATH'] = str(lean.parent) + os.pathsep + lean_env.get('PATH', os.defpath)

    lean_vectors = run_lean_checks(run, evidence, lean, lean_env)
    traces, binary = run_quint_checks(run, evidence)
    run_negative_controls(run, evidence, traces, binary, lean_vectors)
    print('outline checks passed; evidence:', evidence.relative_to(home), flush=True)


def run_lean_checks(run, evidence, lean, lean_env):
    """Check the proof and compare its vectors with production; return the vector file."""
    # Proof scope: guarded admission and work accounting over unbounded naturals, with the
    # u64 no-wrap theorems. Replay scope below is finite and is reported separately.
    invoke([lean, '-DwarningAsError=true', 'proofs/Outline.lean'],
           env=lean_env, log=evidence / 'lean.log')
    invoke([sys.executable, 'vendor/raven/lean-odin/audit_axioms.py',
            'axioms', 'proofs/Outline.lean'], env=lean_env, log=evidence / 'lean-audit.log')

    # Lean results versus the production policy at zero, adjacent limits and maxima.
    lean_vectors = evidence / 'lean-vectors.txt'
    invoke([lean, '--run', 'proofs/Outline.lean'], env=lean_env, log=evidence / 'lean-run.log',
           echo=False, capture=lean_vectors)
    vectors = run / 'vectors'
    invoke(['odin', 'build', 'tests/outline_vectors', '-vet', '-out:' + str(vectors)],
           log=evidence / 'vectors-build.log')
    production_vectors = evidence / 'production-vectors.txt'
    invoke([vectors], log=evidence / 'vectors-run.log', echo=False, capture=production_vectors)
    if lean_vectors.read_text() != production_vectors.read_text():
        raise RuntimeError('Lean and production policy vectors differ')
    lines = production_vectors.read_text().count('\n')
    print('vector lines compared:', lines, flush=True)
    return lean_vectors


def run_quint_checks(run, evidence):
    """Check and sample the model, then replay each named run; return traces and binary."""
    invoke([RAVEN, 'quint', 'check', 'proofs/outline.qnt'], log=evidence / 'quint-check.log')
    env = os.environ.copy()
    env['RAVEN_RUNNER'] = 'tests/outline_replay'
    env['RAVEN_QUINT_KEEP_ALL'] = '1'
    invoke([RAVEN, 'quint', 'test', 'proofs/outline.qnt', 'safe', QUINT_SAMPLES,
            QUINT_MAX_STEPS, SEED],
           env=env, log=evidence / 'quint-test.log')
    invoke(['quint', 'test', 'proofs/outline.qnt', '--match', '^(' + '|'.join(RUNS) + ')$',
            '--seed', SEED, '--out-itf', str(evidence / '{test}_{seq}.itf.json')],
           log=evidence / 'runs-generate.log')
    traces = {}
    for name in RUNS:
        found = sorted(evidence.glob(name + '_*.itf.json'))
        if len(found) != 1:
            raise RuntimeError(f'expected exactly one {name} trace')
        traces[name] = found[0]

    binary = run / 'replay'
    invoke(['odin', 'build', 'tests/outline_replay', '-vet', '-out:' + str(binary)],
           log=evidence / 'build.log')
    for name, trace in traces.items():
        invoke([binary, trace], log=evidence / (name + '-baseline.log'))
    return traces, binary


def run_negative_controls(run, evidence, traces, binary, lean_vectors):
    # Negative controls: each production mutation must fail its own discriminating trace.
    clone = run / 'mutants'
    for part in ('scalar', 'outline_policy', 'tests/outline_replay', 'tests/outline_vectors',
                 'vendor/raven/quint-odin'):
        shutil.copytree(ROOT / part, clone / part)
    policy = 'outline_policy/policy.odin'
    # check_vectors: whether the Lean vectors also observe the mutation (ordering is not
    # part of the scalar vectors).
    controls = (
        ('boundary', 'entry_boundary_run',
         'if t.rows < 0 || t.rows >= lim.rows {', 'if t.rows < 0 || t.rows > lim.rows {', True),
        ('charge', 'work_exact_run',
         'if n > limit - used {', 'if n >= limit - used {', True),
        ('order', 'preorder_run',
         'f := pop(&w.pending)', 'f := w.pending[0]\n\tordered_remove(&w.pending, 0)', False),
    )
    for label, trace_name, needle, replacement, check_vectors in controls:
        mutate(clone, policy, needle, replacement)
        mutant = run / ('mutant-' + label)
        invoke(['odin', 'build', 'tests/outline_replay', '-out:' + str(mutant)], cwd=clone,
               log=evidence / ('mutant-' + label + '-build.log'))
        output = invoke([mutant, traces[trace_name]], log=evidence / ('mutant-' + label + '.log'),
                        expected=1)
        if 'state mismatch' not in output:
            raise RuntimeError(f'{label} mutant failed for a reason other than a state mismatch')
        if check_vectors:
            # The same boundary change is visible to the Lean vector comparison.
            mutated_vectors = run / ('vectors-' + label)
            invoke(['odin', 'build', 'tests/outline_vectors', '-out:' + str(mutated_vectors)],
                   cwd=clone, log=evidence / ('mutant-' + label + '-vectors-build.log'))
            mutated = evidence / ('mutant-' + label + '-vectors.txt')
            invoke([mutated_vectors], echo=False, capture=mutated)
            if mutated.read_text() == lean_vectors.read_text():
                raise RuntimeError(f'{label} mutant not detected by the Lean vectors')
        mutate(clone, policy, replacement, needle)  # restore the production text
        invoke([binary, traces[trace_name]], log=evidence / ('restored-' + label + '.log'))


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print('outline checks failed:', error, file=sys.stderr)
        sys.exit(1)
