#!/usr/bin/env python3
"""Validate PR routing using event metadata, never shell interpolation."""
import json
import os
import re
from pathlib import Path

PROTECTED = {'main', 'dev'}
RETIRED = {'preview', 'testing'}


def validate(event):
    pr = event['pull_request']
    base, head = pr['base']['ref'], pr['head']['ref']
    same_repo = pr['base']['repo']['full_name'].lower() == pr['head']['repo']['full_name'].lower()
    if base == 'main':
        if head != 'dev' or not same_repo:
            raise ValueError('main only accepts dev from the same repository')
    elif base == 'dev':
        if head in PROTECTED | RETIRED:
            raise ValueError('dev only accepts working branches')
        if head.startswith('feature/') and not re.fullmatch(r'feature/[1-9][0-9]*-[a-z0-9][a-z0-9-]*', head):
            raise ValueError('feature branches must use feature/<Issue number>-<slug>')
    else:
        raise ValueError('Unsupported integration target')


def main():
    if os.environ.get('GITHUB_EVENT_NAME') != 'pull_request':
        print('Promotion routing applies to pull requests')
        return
    event = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_text())
    try:
        validate(event)
    except (ValueError, KeyError, TypeError) as error:
        raise SystemExit(str(error))
    print('Promotion routing passed')


if __name__ == '__main__':
    main()
