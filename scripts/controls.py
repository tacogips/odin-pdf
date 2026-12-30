"""Shared steps of the native checks that raven verify does not run.

Start the scripts below one managed run: bin/raven builds run -- python -B scripts/NAME.py
Raven names the private directory, removes it on success and keeps it after a failure.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
TRACES = ROOT / 'tests/regression'
COMMAND_TIMEOUT_SECONDS = 1800


def run_dir():
    value = os.environ.get('RAVEN_RUN_DIR')
    if not value or not Path(value).is_dir():
        script = Path(sys.argv[0]).name
        raise RuntimeError('RAVEN_RUN_DIR is not set; start this script with: '
                           f'bin/raven builds run -- python -B scripts/{script}')
    return Path(value).resolve()


def invoke(args, *, log, cwd=ROOT, expected=0, echo=True):
    """Run one command, keep its complete output in `log` and require its exit status."""
    print('+', ' '.join(map(str, args)), flush=True)
    try:
        result = subprocess.run([str(x) for x in args], cwd=cwd, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                                timeout=COMMAND_TIMEOUT_SECONDS)
    except subprocess.TimeoutExpired as error:
        output = (error.output or b'').decode(errors='replace')
        message = f'command timed out after {COMMAND_TIMEOUT_SECONDS} seconds'
        log.write_text(f'{output}\n{message}\n')
        raise RuntimeError(f'{message}: {log}') from error
    log.write_text(result.stdout)
    if echo or result.returncode != expected:
        print(result.stdout, end='', flush=True)
    print('exit status:', result.returncode, flush=True)
    if result.returncode != expected:
        raise RuntimeError(f'unexpected exit status {result.returncode}: {args}')
    return result.stdout


def build(package, out, *, log, cwd=ROOT, flags=()):
    invoke(['odin', 'build', package, '-o:none', *flags, '-out:' + str(out)], cwd=cwd, log=log)


def copy_parts(clone, parts):
    for part in parts:
        shutil.copytree(ROOT / part, clone / part)


def mutate(clone, relative, needle, replacement):
    source = clone / relative
    text = source.read_text()
    if text.count(needle) != 1:
        raise RuntimeError(f'production mutation site missing or ambiguous: {needle!r}')
    source.write_text(text.replace(needle, replacement))
