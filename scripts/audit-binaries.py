#!/usr/bin/env python3
"""Check ELF programs in the debug, sanitize and release directories.

Each bin/<arch>-<os>-<cc>/<mode>/ directory holds a programs.json that the build writes: the
sanitizer list of the build and, per program, whether it links statically, without the C
library, or without gprof instrumentation. The checks follow from those facts, so no program
name is known here. When both layouts exist, the nested profile manifest takes priority.
"""

import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

MODES = ('debug', 'sanitize', 'release')
TARGET_RE = re.compile(r'(?P<arch>[a-z0-9_]+)-[a-z0-9_]+-(?P<cc>[a-z0-9_]+)')
MACHINES = {
    'x86_64': ('X86-64', 'ELF64'),
    'aarch64': ('AArch64', 'ELF64'),
    'riscv64': ('RISC-V', 'ELF64'),
    'riscv32': ('RISC-V', 'ELF32'),
}
# Only sanitizers whose runtime always leaves a symbol; UBSan links a handler only where the code
# has a check, so a program without one is not a failure.
SANITIZER_SYMBOLS = {
    'address': '__asan_init',
}
GPROF_SYMBOLS = ('mcount', '__fentry__')
NOT_PROGRAMS = ('programs.json', 'gmon.out')
NOT_PROGRAM_SUFFIXES = ('.pdb', '.ilk', '.lib', '.exp', '.s', '.disasm', '.json')


def count_text(count, noun, plural=None):
    return f'{count} {noun}' if count == 1 else f'{count} {plural or noun + "s"}'


def readelf(tool, option, path):
    proc = subprocess.run(
        [tool, option, str(path)], capture_output=True, text=True, errors='replace'
    )
    return proc.stdout if proc.returncode == 0 else ''


def is_elf(path):
    with open(path, 'rb') as binary:
        return binary.read(4) == b'\x7fELF'


def audit(tool, path, arch, cc, mode, facts, sanitizers):
    errors = []
    header = readelf(tool, '-h', path)
    segments = readelf(tool, '-l', path)
    dynamic = readelf(tool, '-d', path)
    symbols = readelf(tool, '-s', path)
    notes = readelf(tool, '-n', path)
    comment = readelf(tool, '--string-dump=.comment', path)

    if arch not in MACHINES:
        known = ', '.join(sorted(MACHINES))
        errors.append(f'unsupported architecture {arch!r} (known: {known})')
    else:
        machine, elf_class = MACHINES[arch]
        if machine not in header:
            errors.append(f'machine is not {machine}')
        if elf_class not in header:
            errors.append(f'class is not {elf_class}')
    compiled_c = facts.get('c', True)
    signatures = {'gcc': 'GCC: ', 'clang': 'clang version'}
    if cc not in signatures:
        known = ', '.join(sorted(signatures))
        errors.append(f'unsupported compiler family {cc!r} (known: {known})')
    elif compiled_c and signatures[cc] not in comment:
        errors.append(f'.comment has no {cc} signature')

    static = facts.get('static', False)
    hosted = facts.get('hosted', True)
    if not static:
        if mode == 'release':
            if 'DYN' not in header:
                errors.append('release program is not position independent (-pie)')
        elif mode in ('debug', 'sanitize'):
            if 'EXEC' not in header:
                errors.append(f'{mode} program is position independent; expected -no-pie')
        else:
            errors.append(f'unhandled build mode {mode!r} (known: {", ".join(MODES)})')
    if hosted and not static:
        if 'INTERP' not in segments:
            errors.append('no PT_INTERP dynamic loader')
        if not re.search(r'Shared library: \[libc\.', dynamic):
            errors.append('no NEEDED C library')
    stack = [line for line in segments.splitlines() if 'GNU_STACK' in line]
    if any(re.search(r'\bRWE\b', line) for line in stack):
        errors.append('executable GNU_STACK')

    if mode in ('debug', 'sanitize') and compiled_c and facts.get('gprof', True):
        if not any(name in symbols for name in GPROF_SYMBOLS):
            errors.append('no mcount or __fentry__ (-pg)')
    if mode == 'sanitize' and not static:
        for sanitizer in sanitizers:
            symbol = SANITIZER_SYMBOLS.get(sanitizer)
            if symbol and symbol not in symbols:
                errors.append(f'no {symbol} (-fsanitize={sanitizer})')
    if mode == 'release' and not static:
        if 'GNU_RELRO' not in segments:
            errors.append('no GNU_RELRO segment (-Wl,-z,relro)')
        if 'BIND_NOW' not in dynamic and 'NOW' not in dynamic:
            errors.append('no BIND_NOW (-Wl,-z,now)')
        if arch == 'x86_64' and hosted and ('IBT' not in notes or 'SHSTK' not in notes):
            errors.append('no CET IBT and SHSTK property note')
    return errors


def mode_directories(bin_root):
    for directory in sorted(path for path in bin_root.iterdir() if path.is_dir()):
        target = TARGET_RE.fullmatch(directory.name)
        if target:
            for mode in MODES:
                path = directory / mode
                if path.is_dir():
                    yield path, target['arch'], target['cc'], mode
            continue

        target_name, _, mode = directory.name.rpartition('-')
        target = TARGET_RE.fullmatch(target_name)
        if target and mode in MODES and not (bin_root / target_name / mode / 'programs.json').is_file():
            yield directory, target['arch'], target['cc'], mode


def readelf_for(arch, family):
    if family == 'clang':
        names = ['llvm-readelf']
        for directory in os.get_exec_path():
            versions = sorted(
                (
                    path for path in Path(directory).glob('llvm-readelf-*')
                    if path.name.rsplit('-', 1)[1].isdigit()
                ),
                key=lambda path: int(path.name.rsplit('-', 1)[1]),
                reverse=True,
            )
            names.extend(str(path) for path in versions)
        vendor = 'LLVM'
    else:
        names = (f'{arch}-linux-gnu-readelf', 'greadelf', 'readelf')
        vendor = 'GNU'
    for name in names:
        tool = shutil.which(name)
        if tool is None:
            continue
        try:
            result = subprocess.run(
                [tool, '--version'], capture_output=True, text=True, timeout=5, check=False
            )
        except (OSError, subprocess.TimeoutExpired):
            continue
        if result.returncode == 0 and vendor in result.stdout:
            return tool
    return None


def main():
    bin_root = Path(sys.argv[1] if len(sys.argv) > 1 else 'bin')
    if not bin_root.is_dir():
        print(f'=> audit: skipped, no {bin_root}/ yet')
        return 0

    tools = {}
    missing_tools = 0
    checked = 0
    failed = 0
    skipped = 0
    stale = 0
    for mode_dir, arch, cc, mode in mode_directories(bin_root):
        mode_label = mode_dir.relative_to(bin_root).as_posix()
        manifest_path = mode_dir / 'programs.json'
        if not manifest_path.is_file():
            print(f'{mode_label}: no programs.json; build this mode again to audit it')
            stale += 1
            continue
        key = (arch, cc)
        if key not in tools:
            tools[key] = readelf_for(arch, cc)
        tool = tools[key]
        if tool is None:
            missing_tools += 1
            required = 'llvm-readelf' if cc == 'clang' else 'GNU readelf'
            print(f'{mode_label}: {required} is required to audit {cc} output')
            continue
        manifest = json.loads(manifest_path.read_text())
        facts_by_path = {entry['path']: entry for entry in manifest.get('programs', [])}
        sanitizers = [name for name in manifest.get('sanitize', '').split(',') if name]
        for path in sorted(mode_dir.rglob('*')):
            if (
                not path.is_file()
                or path.name in NOT_PROGRAMS
                or path.name.endswith(NOT_PROGRAM_SUFFIXES)
            ):
                continue
            if not is_elf(path):
                skipped += 1
                continue
            relative = path.relative_to(mode_dir).as_posix()
            facts = facts_by_path.get(relative, {})
            errors = audit(tool, path, arch, cc, mode, facts, sanitizers)
            checked += 1
            if errors:
                failed += 1
                print(f'{mode_label}/{relative}: {"; ".join(errors)}')

    skipped_text = f', {skipped} not ELF skipped' if skipped else ''
    if stale:
        skipped_text += (
            f', {count_text(stale, "directory", "directories")} without programs.json skipped'
        )
    if missing_tools:
        print(f'=> audit: missing the required reader for {missing_tools} build directories')
        return 1
    if failed:
        print(f'=> audit: {failed} of {count_text(checked, "ELF program")} failed{skipped_text}')
        return 1
    print(
        f'=> audit: {count_text(checked, "ELF program")} match their target and mode{skipped_text}'
    )
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
