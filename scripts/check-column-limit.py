#!/usr/bin/env python3
import re
import subprocess
import sys
import unicodedata


def count_text(count, noun):
    return f'{count} {noun}' if count == 1 else f'{count} {noun}s'


limit_text, clang_format, paths = sys.argv[1], sys.argv[2], sys.argv[3:]
if not limit_text.isdecimal() or int(limit_text) == 0:
    sys.exit(f'COLUMN_LIMIT takes a positive number of columns, not {limit_text!r}')
limit = int(limit_text)
long_files = set()
long_lines = 0
for path in paths:
    style = subprocess.run([clang_format, '--dump-config', path], capture_output=True, text=True)
    if style.returncode != 0:
        reason = style.stderr.strip() or f'exit status {style.returncode}'
        sys.exit(f'{clang_format} --dump-config {path}: {reason}')
    tab_width = int(re.search(r'^TabWidth: *(\d+)', style.stdout, re.MULTILINE).group(1))
    with open(path, encoding='utf-8-sig', errors='replace', newline='') as source:
        text = source.read()
    for line_number, line in enumerate(text.split('\n'), 1):
        width = 0
        for character in line.rstrip():
            if character == '\t':
                width += tab_width - width % tab_width
            elif unicodedata.category(character) not in ('Mn', 'Me'):
                width += 2 if unicodedata.east_asian_width(character) in ('W', 'F') else 1
        if width > limit:
            print(f'{path}:{line_number}: {width} columns')
            long_files.add(path)
            long_lines += 1
files_text = count_text(len(paths), 'file')
lines_text = count_text(long_lines, 'line')
if long_lines:
    summary = f'{lines_text} over {limit} columns in {len(long_files)} of {files_text}'
else:
    summary = f'no line over {limit} columns in {files_text}'
print(f'=> check-column-limit: {summary}')
