#!/usr/bin/env python3
"""Run the scalar proof, model and production replay acceptance checks."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parent.parent
RAVEN = ROOT / '.raven' / 'raven'
SEED = '42'


def invoke(args, *, cwd=ROOT, env=None, log=None, expected=0):
    print('+', ' '.join(map(str, args)), flush=True)
    result = subprocess.run([str(x) for x in args], cwd=cwd, env=env,
                            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    print(result.stdout, end='', flush=True)
    print('exit status:', result.returncode, flush=True)
    if log is not None:
        log.write_text(result.stdout + f'\nexit status: {result.returncode}\n')
    if result.returncode != expected:
        raise RuntimeError(f'unexpected exit status {result.returncode}: {args}')
    return result.stdout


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
    evidence = home / ('scalar-check-' + str(time.time_ns()))
    evidence.mkdir()
    print('evidence:', evidence, 'seed:', SEED, flush=True)
    # Raven's Lean CLI resolves its audit helper relative to the working
    # directory. Here Raven is a submodule, so invoke the same two proof
    # gates explicitly with the pinned helper's actual path.
    lean_root = Path(invoke(['mise', 'where', 'github:leanprover/lean4']).strip())
    lean = lean_root / 'bin' / 'lean'
    lean_env = os.environ.copy()
    lean_env['RAVEN_TOOL_LEAN'] = str(lean)
    lean_env['PATH'] = str(lean.parent) + os.pathsep + lean_env.get('PATH', os.defpath)
    invoke([lean, '-DwarningAsError=true', 'proofs/Scalar.lean'],
           env=lean_env, log=evidence / 'lean.log')
    invoke([sys.executable, 'vendor/raven/lean-odin/audit_axioms.py',
            'axioms', 'proofs/Scalar.lean'], env=lean_env, log=evidence / 'lean-audit.log')
    invoke([RAVEN, 'quint', 'check', 'proofs/scalar.qnt'], log=evidence / 'quint-check.log')
    env = os.environ.copy()
    env['RAVEN_RUNNER'] = 'tests/replay'
    env['RAVEN_QUINT_KEEP_ALL'] = '1'
    invoke([RAVEN, 'quint', 'test', 'proofs/scalar.qnt', 'safe', '100', '8', SEED],
           env=env, log=evidence / 'quint-test.log')
    invoke(['quint', 'test', 'proofs/scalar.qnt', '--match', '^two_ascii_run$',
            '--seed', SEED, '--out-itf', str(evidence / '{test}_{seq}.itf.json')],
           log=evidence / 'two_ascii_generate.log')
    traces = sorted(evidence.glob('two_ascii_run_*.itf.json'))
    if len(traces) != 1:
        raise RuntimeError('expected exactly one two_ascii_run trace')
    trace = traces[0]
    binary = run / 'replay'
    invoke(['odin', 'build', 'tests/replay', '-out:' + str(binary)], log=evidence / 'build.log')
    invoke([binary, trace], log=evidence / 'baseline.log')
    clone = run / 'mutant'
    for part in ('scalar', 'tests/replay', 'vendor/raven/quint-odin'):
        shutil.copytree(ROOT / part, clone / part)
    source = clone / 'scalar/utf16.odin'
    text = source.read_text()
    needle = '  next_state, status := step_utf8(units, policy, dst, s)'
    replacement = '  if s.units > 0 { s.remaining = budget }\n' + needle
    if text.count(needle) != 1:
        raise RuntimeError('production mutation site missing or ambiguous')
    source.write_text(text.replace(needle, replacement))
    mutant = run / 'mutant-replay'
    invoke(['odin', 'build', 'tests/replay', '-out:' + str(mutant)], cwd=clone,
           log=evidence / 'mutant-build.log')
    output = invoke([mutant, trace], log=evidence / 'mutant.log', expected=1)
    if 'whole-prefix mismatch:' not in output or 'step 2:' not in output:
        raise RuntimeError('mutant failed for a reason other than the expected whole-prefix mismatch')
    invoke([binary, trace], log=evidence / 'restored.log')
    print('scalar checks passed; evidence:', evidence, flush=True)


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print('scalar checks failed:', error, file=sys.stderr)
        sys.exit(1)
