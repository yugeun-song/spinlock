#!/usr/bin/env python3
"""Run, debug, and test existing hosted binaries."""

# PYTHON_ARGCOMPLETE_OK

import argparse
import json
import os
import platform
import re
import shlex
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUILD_ROOT = ROOT / 'linux' if (ROOT / 'linux' / 'build.mk').is_file() else ROOT
MODES = ('debug', 'sanitize', 'release')
HOST_ARCH = {'amd64': 'x86_64', 'arm64': 'aarch64'}.get(
    platform.machine().lower(), platform.machine().lower()
)
HOST_OS = {'Darwin': 'macos'}.get(platform.system(), platform.system().lower())


def complete(parser):
    if '_ARGCOMPLETE' in os.environ:
        import argcomplete

        argcomplete.autocomplete(parser)


def file_path(value):
    path = Path(value).resolve()
    if not path.is_file():
        raise ValueError(f'file does not exist: {path}')
    return path


def tool(name, *alternatives):
    for candidate in (name, *alternatives):
        if path := shutil.which(candidate):
            return path
    raise ValueError(f'cannot find {name}; install it or supply its path')


def cache(preset):
    path = BUILD_ROOT / 'build' / preset / 'CMakeCache.txt'
    if not path.is_file():
        return {}
    entries = (line.partition('=') for line in path.read_text(errors='replace').splitlines())
    return {key.split(':', 1)[0]: value for key, sep, value in entries if ':' in key and sep}


def print_command(command):
    display = subprocess.list2cmdline if os.name == 'nt' else shlex.join
    print(f'=> {display([str(word) for word in command])}', flush=True)


def invoke(command, **kwargs):
    print_command(command)
    status = subprocess.run(command, **kwargs).returncode
    if status < 0:
        print(f'error: {command[0]} was terminated by signal {-status}', file=sys.stderr)
        return 128 - status
    return status


def program_target(path, preset):
    if not preset:
        try:
            preset = path.relative_to(BUILD_ROOT / 'bin').parts[0]
        except ValueError:
            return HOST_ARCH, HOST_OS, '', {}
        if not preset or '-' not in preset:
            return HOST_ARCH, HOST_OS, '', {}
    if not re.fullmatch(r'[a-z0-9_]+-[a-z0-9_]+-(gcc|clang)', preset):
        raise ValueError(f'invalid preset name: {preset}')
    arch, os_name, family = preset.split('-')
    return arch, os_name, family, cache(preset)


def companion(compiler, name):
    if not compiler or not Path(compiler).is_file():
        return shutil.which(name)
    result = subprocess.run(
        [compiler, f'-print-prog-name={name}'],
        capture_output=True,
        text=True,
        check=False,
    )
    return shutil.which(result.stdout.strip()) or shutil.which(name)


def runtime_prefix(args, executable):
    arch, target_os, _, entries = program_target(executable, args.preset)
    if args.runner:
        return [tool(args.runner), *args.runner_arg], None, arch
    if (
        not args.qemu_user
        and not getattr(args, 'socket', None)
        and (arch, target_os)
        == (
            HOST_ARCH,
            HOST_OS,
        )
    ):
        return [], None, arch
    if target_os != 'linux' or HOST_OS != 'linux':
        raise ValueError(f'{arch}-{target_os} needs an explicit --runner on this host')
    prefix = [tool(f'qemu-{arch}', f'qemu-{arch}-static'), '-cpu', args.cpu or 'max']
    sysroot = args.sysroot or entries.get('CMAKE_SYSROOT')
    if not sysroot:
        for parent in executable.parents:
            manifest = parent / 'programs.json'
            if manifest.is_file():
                sysroot = json.loads(manifest.read_text()).get('sysroot')
                break
            if parent == BUILD_ROOT / 'bin':
                break
    if not sysroot and (compiler := entries.get('CMAKE_C_COMPILER')) and Path(compiler).is_file():
        result = subprocess.run(
            [compiler, '-print-sysroot'],
            capture_output=True,
            text=True,
            check=False,
        )
        if result.returncode == 0:
            sysroot = result.stdout.strip()
    if sysroot:
        if not Path(sysroot).is_dir():
            raise ValueError(f'guest sysroot does not exist: {sysroot}')
        prefix.extend(['-L', sysroot])
    return prefix, sysroot, arch


def selected_compiler(executable, entries):
    if compiler := entries.get('CMAKE_C_COMPILER'):
        return compiler
    for parent in executable.parents:
        manifest = parent / 'programs.json'
        if manifest.is_file():
            return json.loads(manifest.read_text()).get('compiler')
        if parent == BUILD_ROOT / 'bin':
            break
    return None


def program_environment(executable, preset):
    env = os.environ.copy()
    if 'sanitize' not in executable.parts:
        return env
    _, target_os, family, entries = program_target(executable, preset)
    env.setdefault('UBSAN_OPTIONS', 'print_stacktrace=1')
    if target_os == 'windows':
        return env
    env.setdefault('ASAN_OPTIONS', 'detect_leaks=1')
    name = 'addr2line' if family == 'gcc' else 'llvm-symbolizer'
    if symbolizer := companion(selected_compiler(executable, entries), name):
        for runtime in ('ASAN', 'UBSAN'):
            if f'{runtime}_SYMBOLIZER_PATH' not in env:
                env[f'{runtime}_SYMBOLIZER_PATH'] = symbolizer
                if family == 'gcc' and 'allow_addr2line=' not in env[f'{runtime}_OPTIONS']:
                    env[f'{runtime}_OPTIONS'] += ':allow_addr2line=1'
    return env


def run_program(args):
    executable = file_path(args.program)
    prefix, _, _ = runtime_prefix(args, executable)
    return invoke(
        [*prefix, executable, *args.program_args],
        env=program_environment(executable, args.preset),
    )


def socket_path(value):
    if os.name == 'nt':
        raise ValueError('Unix sockets require a Unix host. Use a remote TCP endpoint.')
    path = Path(value).absolute()
    if any(c in str(path) for c in ',\r\n') or not path.parent.is_dir():
        raise ValueError(f'need a valid socket path in an existing directory: {path}')
    if path.exists() or path.is_symlink():
        raise ValueError(f'debugger socket already exists: {path}')
    return path


def debugger_for(args, executable, arch, qemu_user):
    _, _, family, entries = program_target(executable, args.preset)
    name = args.debugger or ('lldb' if family == 'clang' else 'gdb')
    kind = Path(name).stem.lower()
    if qemu_user and kind == 'gdb' and not args.debugger:
        return tool('gdb-multiarch', f'{arch}-linux-gnu-gdb', 'gdb'), 'gdb'
    client = companion(selected_compiler(executable, entries), name) or tool(name)
    if 'lldb' in kind:
        return client, 'lldb'
    if 'gdb' in kind:
        return client, 'gdb'
    if kind == 'devenv' and not qemu_user:
        return client, 'devenv'
    raise ValueError(f'expected GDB, LLDB or native Visual Studio, got {name}')


def remote_client(client, kind, arch, executable, endpoint, sysroot=None, qemu_user=False):
    if kind == 'gdb':
        cmd = [client]
        if sysroot:
            cmd += ['-ex', f'set sysroot {sysroot}']
        cmd += ['-ex', f'target remote {endpoint}', str(executable)]
        return cmd
    before = (
        [
            '-O',
            f'settings set platform.plugin.qemu-user.architecture {arch}',
            '-O',
            'platform select qemu-user',
        ]
        if qemu_user
        else []
    )
    address = f'unix-connect://{endpoint}' if endpoint.startswith('/') else f'connect://{endpoint}'
    cmd = [client, *before, '--file', str(executable)]
    if sysroot:
        cmd += ['-o', f'target modules search-paths add / "{sysroot}"']
    return cmd + ['-o', f'process connect -p gdb-remote "{address}"']


def debug_with_qemu(prefix, command, client, kind, arch, executable, sysroot, env):
    with tempfile.TemporaryDirectory(prefix='qemu-debug-') as directory:
        path = Path(directory) / 'guest.sock'
        qemu = [*prefix, '-g', str(path), *command]
        print_command(qemu)
        with subprocess.Popen(qemu, env=env) as process:
            try:
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline and process.poll() is None:
                    if path.exists() and stat.S_ISSOCK(path.stat().st_mode):
                        return invoke(
                            remote_client(
                                client,
                                kind,
                                arch,
                                executable,
                                str(path),
                                sysroot,
                                qemu_user=True,
                            ),
                            env=env,
                        )
                    time.sleep(0.05)
                raise ValueError(f'QEMU did not open its debugger socket: {path}')
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=3)
                    except subprocess.TimeoutExpired:
                        process.kill()


def debug_program(args):
    executable = file_path(args.program)
    arch, _, _, _ = program_target(executable, args.preset)
    env = program_environment(executable, args.preset)
    if args.connect:
        client, kind = debugger_for(args, executable, arch, args.qemu_user)
        if kind == 'devenv':
            raise ValueError('a remote connection needs GDB or LLDB')
        return invoke(
            remote_client(
                client,
                kind,
                arch,
                executable,
                args.connect,
                args.sysroot,
                args.qemu_user,
            ),
            env=env,
        )
    if args.runner:
        raise ValueError('start your custom runner with its debug server, then use debug --connect')
    prefix, sysroot, arch = runtime_prefix(args, executable)
    command = [str(executable), *args.program_args]
    if args.socket:
        endpoint = socket_path(args.socket)
        print(f'=> awaiting GDB or LLDB at {endpoint}', flush=True)
        return invoke([*prefix, '-g', str(endpoint), *command], env=env)
    client, kind = debugger_for(args, executable, arch, bool(prefix))
    if prefix:
        return debug_with_qemu(prefix, command, client, kind, arch, executable, sysroot, env)
    option = {'gdb': '--args', 'lldb': '--', 'devenv': '/DebugExe'}[kind]
    return invoke([client, option, *command], env=env)


def run_tests(args):
    output = BUILD_ROOT / 'bin' / args.preset
    _, target_os, _, _ = program_target(output, args.preset)
    modes = [args.mode] if args.mode else MODES
    suite = ROOT / 'scripts' / 'tests.json'
    declared = json.loads(suite.read_text()) if suite.is_file() else None
    if declared == []:
        print('=> no automated runtime tests are registered')
        return 0
    total = 0
    found_manifest = False
    for mode in modes:
        directory = output / mode
        manifest = directory / 'programs.json'
        if not manifest.is_file():
            if args.mode:
                raise ValueError(f'build {args.preset} {mode} first; missing {manifest}')
            print(f'=> {mode}: skipped, no build manifest', flush=True)
            continue
        found_manifest = True
        entries = declared if declared is not None else json.loads(manifest.read_text())['programs']
        for entry in entries:
            name = entry['path']
            if not entry.get('test', True) or (args.target and args.target != name):
                continue
            path = directory / (name + ('.exe' if target_os == 'windows' else ''))
            if not path.is_file():
                raise ValueError(f'build {name} for {args.preset} {mode} first')
            command, _, _ = runtime_prefix(args, path)
            command += [path, *entry.get('args', [])]
            print_command(command)
            check_field = entry.get('check_lines')
            capture = declared is not None
            result = subprocess.run(
                command,
                env=program_environment(path, args.preset),
                text=True,
                stdout=subprocess.PIPE if capture else None,
            )
            if result.returncode != entry.get('status', 0):
                status = result.returncode
                expected = entry.get('status', 0)
                if status < 0:
                    number = -status
                    try:
                        label = signal.Signals(number).name
                    except ValueError:
                        label = 'unknown'
                    message = f'{mode}/{name} terminated by {label} (signal {number})'
                else:
                    message = f'{mode}/{name}: exit status {status}, expected {expected}'
                if result.stdout:
                    message += f'\n{result.stdout}'
                raise ValueError(message)
            if check_field:
                lines = [line for line in result.stdout.splitlines() if check_field in line]
                if not lines or not all(line.rstrip().endswith('(OK)') for line in lines):
                    raise ValueError(
                        f'{mode}/{name}: unexpected benchmark results\n{result.stdout}'
                    )
            total += 1
    if not found_manifest:
        raise ValueError(f'build {args.preset} first; no test manifests found')
    if not total:
        if args.target:
            raise ValueError(f'no runtime test for {args.target}')
        print('=> no automated runtime tests are registered')
        return 0
    print(f'=> {total} test runs passed')
    return 0


def user_options(parser):
    parser.add_argument('--runner', metavar='COMMAND', help='external launcher')
    parser.add_argument(
        '--runner-arg', action='append', default=[], help='one launcher argument (repeatable)'
    )
    parser.add_argument('--qemu-user', action='store_true', help='force Linux user emulation')
    parser.add_argument('--sysroot', help='guest Linux loader and library directory')
    parser.add_argument('--cpu', help='QEMU user CPU model (default: max)')


def parse_args(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest='action', required=True)
    for name, handler in (('run', run_program), ('debug', debug_program)):
        cmd = actions.add_parser(name, help=f'{name} an existing executable')
        cmd.add_argument(
            'program', help='path to a built binary; append -- before program arguments'
        )
        cmd.add_argument('--preset', help='target preset (inferred from bin/<preset>/...)')
        user_options(cmd)
        if name == 'debug':
            cmd.add_argument(
                '--debugger', help='debugger path; defaults to GDB for GCC and LLDB for Clang'
            )
            session = cmd.add_mutually_exclusive_group()
            session.add_argument('--connect', help='connect to an existing GDB endpoint')
            session.add_argument('--socket', help='start a QEMU user stub for an external debugger')
        cmd.set_defaults(handler=handler)
    test = actions.add_parser('test', help='run registered programs from existing build manifests')
    test.add_argument('preset', help='target preset of an existing build')
    test.add_argument('--mode', choices=MODES, help='test one built configuration')
    test.add_argument('--target', help='test one program in the manifest')
    user_options(test)
    test.set_defaults(handler=run_tests)
    complete(parser)
    end = argv.index('--') if '--' in argv else len(argv)
    args = parser.parse_args(argv[:end])
    args.program_args = argv[end + 1 :]
    if args.program_args and args.action not in ('run', 'debug'):
        parser.error('program arguments after -- apply to run and debug')
    return args


def main():
    args = parse_args(sys.argv[1:])
    try:
        if getattr(args, 'runner_arg', None) and not args.runner:
            raise ValueError('--runner-arg requires --runner')
        if getattr(args, 'runner', None) and (
            getattr(args, 'qemu_user', False)
            or getattr(args, 'socket', None)
            or getattr(args, 'connect', None)
        ):
            raise ValueError('--runner selects an external launcher; omit other runner options')
        return args.handler(args)
    except (OSError, ValueError, KeyError) as error:
        print(f'error: {error}', file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130


if __name__ == '__main__':
    sys.exit(main())
