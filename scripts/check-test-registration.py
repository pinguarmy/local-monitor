#!/usr/bin/env python3
"""Fail when a test would silently never run.

Core modules: every `func test...` must be listed in that directory's StandaloneRunner.swift
(and every listed one must exist). UI checks: every top-level `run...Checks` function must be
called from somewhere (PresentationRunner.swift or another check function).
"""
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '.')
for module in ('BatteryCoreTests', 'SystemCoreTests', 'DeviceCoreTests'):
    directory = root / 'Tests' / module
    runner = directory / 'StandaloneRunner.swift'
    sources = [path for path in sorted(directory.glob('*.swift')) if path != runner]
    if not runner.is_file() or not sources:
        raise SystemExit(f'{module}: missing StandaloneRunner.swift or test sources')
    defined = set()
    for path in sources:
        defined |= set(re.findall(r'\bfunc (test\w+)\(', path.read_text()))
    registered = set(re.findall(r'\.(test\w+)\b', runner.read_text()))
    if not defined or defined != registered:
        raise SystemExit(f'{module}: unregistered={sorted(defined - registered)}, unknown={sorted(registered - defined)}')
    print(f'{module}: {len(defined)} tests, all registered')

ui = root / 'Tests' / 'LocalMonitorTests'
texts = [path.read_text() for path in sorted(ui.glob('*.swift'))]
defined = set()
for text in texts:
    defined |= set(re.findall(r'^func (run\w*Checks)\(', text, re.M))
# A definition matches itself, so a function is called only if its name appears twice.
uncalled = [name for name in sorted(defined)
            if sum(len(re.findall(r'\b' + name + r'\(', text)) for text in texts) < 2]
if uncalled:
    raise SystemExit(f'LocalMonitorTests: check functions never called: {uncalled}')
print(f'LocalMonitorTests: {len(defined)} check functions, all called')
