#!/usr/bin/env python3
"""Run project-owned commands, with identical behavior locally and in CI."""
import argparse
import json
import subprocess
from pathlib import Path


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--install', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[2]
    config = json.loads((root / '.development-workflow.json').read_text())
    key = 'install' if args.install else 'checks'
    commands = config[key]
    if not isinstance(commands, list) or any(not isinstance(c, str) or not c.strip() for c in commands):
        raise SystemExit(f'{key} must be an array of nonempty shell commands')
    if not commands and not args.install:
        raise SystemExit('Quality checks are not configured: fill checks in .development-workflow.json')
    for command in commands:
        print(f'> {command}', flush=True)
        result = subprocess.run(command, cwd=root, shell=True, check=False)
        if result.returncode:
            raise SystemExit(result.returncode if result.returncode > 0 else 1)
    print('Installation complete' if args.install else 'Quality checks passed')


if __name__ == '__main__':
    main()
