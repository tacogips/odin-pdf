#!/usr/bin/env python3
"""Check that the scalar replay notices a resumed budget in a scratch copy of production."""
import subprocess
import sys

from controls import TRACES, build, copy_parts, invoke, mutate, run_dir


def main():
    run = run_dir()
    trace = TRACES / 'scalar_two_ascii.itf.json'
    binary = run / 'replay'
    build('tests/replay', binary, flags=['-vet'], log=run / 'build.log')
    invoke([binary, trace], log=run / 'baseline.log')

    clone = run / 'mutant'
    copy_parts(clone, ('scalar', 'tests/replay', 'vendor/raven/quint-odin'))
    needle = '  next_state, status := step_utf8(units, policy, dst, s)'
    mutate(clone, 'scalar/utf16.odin', needle,
           '  if s.units > 0 { s.remaining = budget }\n' + needle)
    mutant = run / 'mutant-replay'
    build('tests/replay', mutant, cwd=clone, log=run / 'mutant-build.log')
    output = invoke([mutant, trace], log=run / 'mutant.log', expected=1)
    if 'whole-prefix mismatch:' not in output or 'step 2:' not in output:
        raise RuntimeError('mutant failed for a reason other than the expected whole-prefix mismatch')
    print('scalar control passed', flush=True)


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print('scalar control failed:', error, file=sys.stderr)
        sys.exit(1)
