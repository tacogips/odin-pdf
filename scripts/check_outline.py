#!/usr/bin/env python3
"""Compare the Lean vectors with the production policy, then check that the replay and the
vectors notice source mutants in a scratch copy. raven verify proves and replays the original."""
from pathlib import Path
import subprocess
import sys

from controls import TRACES, build, copy_parts, invoke, mutate, run_dir

POLICY = 'outline_policy/policy.odin'
VECTOR_LINES = 1981  # 1 item size + 6*5*6 charges + 6*4*5*3*5 admissions

# label, trace, production text, mutant, and whether the Lean vectors must notice it too
# (ordering is not part of the scalar vectors).
CONTROLS = (
    ('boundary', 'outline_entry_boundary',
     'if t.rows < 0 || t.rows >= lim.rows {', 'if t.rows < 0 || t.rows > lim.rows {', True),
    ('charge', 'outline_work_exact',
     'if n > limit - used {', 'if n >= limit - used {', True),
    ('order', 'outline_preorder',
     'f := pop(&w.pending)', 'f := w.pending[0]\n\tordered_remove(&w.pending, 0)', False),
)


def compare_vectors(run):
    """Return the Lean lines after requiring the same lines from production."""
    # The pinned Lean by its path: its bin directory on PATH would also replace the linker.
    where = invoke(['mise', 'where', 'github:leanprover/lean4'], log=run / 'lean-where.log')
    lean = Path(where.strip()) / 'bin/lean'
    expected = invoke([lean, '--run', 'proofs/Outline.lean'], log=run / 'lean-vectors.txt', echo=False)
    vectors = run / 'vectors'
    build('tests/outline_vectors', vectors, flags=['-vet'], log=run / 'vectors-build.log')
    actual = invoke([vectors], log=run / 'production-vectors.txt', echo=False)
    if expected.count('\n') != VECTOR_LINES:
        raise RuntimeError(f"expected {VECTOR_LINES} vector lines, Lean wrote {expected.count(chr(10))}")
    if expected != actual:
        raise RuntimeError('Lean and production policy vectors differ')
    print('vector lines compared:', VECTOR_LINES, flush=True)
    return expected


def main():
    run = run_dir()
    expected = compare_vectors(run)
    binary = run / 'replay'
    build('tests/outline_replay', binary, flags=['-vet'], log=run / 'build.log')
    clone = run / 'mutants'
    copy_parts(clone, ('scalar', 'outline_policy', 'tests/outline_replay', 'tests/outline_vectors',
                       'vendor/raven/quint-odin'))
    for label, name, needle, replacement, in_vectors in CONTROLS:
        trace = TRACES / (name + '.itf.json')
        invoke([binary, trace], log=run / (label + '-baseline.log'))
        mutate(clone, POLICY, needle, replacement)
        mutant = run / ('mutant-' + label)
        build('tests/outline_replay', mutant, cwd=clone, log=run / (label + '-build.log'))
        output = invoke([mutant, trace], log=run / (label + '.log'), expected=1)
        if 'state mismatch' not in output:
            raise RuntimeError(f'{label} mutant failed for a reason other than a state mismatch')
        if in_vectors:
            vectors = run / ('vectors-' + label)
            build('tests/outline_vectors', vectors, cwd=clone, log=run / (label + '-vectors-build.log'))
            if invoke([vectors], log=run / (label + '-vectors.txt'), echo=False) == expected:
                raise RuntimeError(f'{label} mutant not detected by the Lean vectors')
        mutate(clone, POLICY, replacement, needle)  # the next mutant starts from production
    print('outline controls passed', flush=True)


if __name__ == '__main__':
    try:
        main()
    except (OSError, RuntimeError, subprocess.SubprocessError) as error:
        print('outline controls failed:', error, file=sys.stderr)
        sys.exit(1)
