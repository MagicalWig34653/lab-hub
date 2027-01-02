#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-only
"""Short check of the docs level: relative links of tracked Markdown files exist, no private paths or credentials."""
from pathlib import Path
import re
import subprocess
import sys

root = Path(__file__).resolve().parent.parent
MARKERS = re.compile(r'/Users/[A-Za-z0-9._-]+/|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----')
tracked = subprocess.run(['git', 'ls-files', '-z', '*.md'], cwd=root, capture_output=True, text=True, check=True).stdout
files = [root / name for name in tracked.split('\0') if name]
errors = []
for path in files:
    content = path.read_text()
    name = path.relative_to(root)
    if MARKERS.search(content):
        errors.append(f'{name}: private path or credential marker')
    for link in re.findall(r'\]\(([^)\s]+)\)', re.sub(r'```.*?```|`[^`\n]*`', '', content, flags=re.S)):
        target = link.partition('#')[0]
        if target and not re.match(r'[a-z]+:', link) and not (path.parent / target).exists():
            errors.append(f'{name}: missing link {link}')
for error in errors:
    print(error, file=sys.stderr)
print(f'{len(files)} files checked; {len(errors)} errors')
sys.exit(bool(errors))
