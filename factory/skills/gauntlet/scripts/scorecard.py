"""Record a frozen comparison and verify the evidence on every read (POSIX)."""
import argparse
import fcntl
import hashlib
import json
import math
import os
import sys
import tempfile
from decimal import Decimal
from pathlib import Path


def require(condition, message):
    if not condition:
        raise ValueError(message)


def text(value):
    return isinstance(value, str) and bool(value.strip())


def number(value):
    return type(value) in (float, int) and math.isfinite(value)


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, allow_nan=False).encode()).hexdigest()


def read(path):
    value = json.loads(path.read_text(encoding='utf8'))
    require(isinstance(value, dict), 'Expected a JSON object')
    return value


def evidence(folder, files):
    require(isinstance(files, list) and files and all(map(text, files)), 'Missing evidence')
    hashes = {}
    for name in files:
        path = (folder / name).resolve()
        require(not Path(name).is_absolute() and folder in path.parents and path.is_file()
                and path != folder / 'run.json' and path.stat().st_size, 'Invalid evidence path')
        hashes[name] = hashlib.sha256(path.read_bytes()).hexdigest()
    return hashes


def summarize(folder, run):
    spec = run['contract']
    for field in ('area', 'objective', 'baseline', 'reference', 'metric'):
        require(text(spec[field]), 'Invalid ' + field)
    checks = spec['checks']
    require(isinstance(checks, list) and checks and all(map(text, checks))
            and len(checks) == len(set(checks)), 'Invalid checks')
    remaining = spec['budget_minutes']
    require(number(remaining) and remaining > 0, 'Invalid budget')
    remaining = Decimal(str(remaining))
    require(number(spec['target']) and spec['direction'] in ('min', 'max'), 'Invalid metric')
    sign = 1 if spec['direction'] == 'max' else -1
    status, best, stalls, value = 'ready', None, 0, None
    next_action = 'Capture baseline'
    judges, builders, candidates = set(), set(), set()
    seen = set()
    for row in run['rounds']:
        require(status in ('ready', 'revise', 'blocked', 'inconclusive'), 'Run already ended')
        require(row['hashes'] == evidence(folder, row['evidence']), 'Evidence changed')
        require(number(row['minutes']) and row['minutes'] > 0, 'Invalid elapsed minutes')
        remaining -= Decimal(str(row['minutes']))
        stopping = row['verdict'] == 'hard-stop'
        candidate = row['candidate']
        require(text(candidate) and (stopping or candidate not in candidates), 'Duplicate or missing candidate')
        require(text(row['builder']), 'Missing builder')
        builders.add(row['builder'].strip().casefold())
        for actor in [row['critic'], row.get('integration')]:
            if actor is None:
                continue
            require(text(actor), 'Empty judge')
            judge = actor.strip().casefold()
            require(stopping or judge not in judges, 'Use a fresh critic')
            judges.add(judge)
        require(stopping or not judges & builders, 'Builder cannot judge')
        results = row['results']
        require(isinstance(results, dict) and set(results) == set(checks)
                and set(results.values()) <= {'pass', 'fail', 'unknown'}, 'Invalid check results')
        status, next_action = row['verdict'], row['next_action']
        require(text(next_action) and status in ('pass', 'revise', 'blocked', 'inconclusive',
                                                 'hard-stop'), 'Invalid verdict or next action')
        value = row['value']
        if status in ('pass', 'revise'):
            require(text(row['critic']) and number(value), 'Need an independent critic and value')
            require(best is not None or candidate == spec['baseline'], 'Measure the baseline first')
            require(set(row['hashes'].values()) - seen, 'Need fresh evidence')
            candidates.add(candidate)
            improved = best is None or sign * value > sign * best
            best, stalls = (value, 0) if improved else (best, stalls + 1)
            if status == 'pass':
                require(text(row.get('integration')) and row.get('integration_result') == 'pass'
                        and set(results.values()) == {'pass'}
                        and sign * value >= sign * spec['target'], 'Pass lacks proof')
                status = 'passed'
            elif stalls >= 2:
                status = 'plateau'
        else:
            require(value is None or number(value), 'Invalid value')
        seen.update(row['hashes'].values())
        if status != 'hard-stop' and (remaining < 0 or (remaining == 0 and status != 'passed')):
            status = 'budget-stop'
    return dict(area=spec['area'], status=status, rounds=len(run['rounds']),
                remaining_minutes=max(0, float(remaining)), metric=spec['metric'], best_value=best,
                target=spec['target'], last_observed=value, next_action=next_action)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('action', choices=['init', 'add', 'report'])
    parser.add_argument('directory', type=Path)
    parser.add_argument('input', type=Path, nargs='?')
    args = parser.parse_args()
    folder = args.directory.resolve()
    writing = args.action != 'report'
    require(writing == bool(args.input), 'init/add take an input JSON file, report takes none')
    path = folder / 'run.json'
    if args.action == 'init':
        run = dict(contract=read(args.input), rounds=[])
        summarize(folder, run)
        folder.mkdir()
    # Lock the directory, since atomic replacement changes the file inode.
    fd = os.open(folder, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX if writing else fcntl.LOCK_SH)
        if args.action != 'init':
            run = read(path)
            require(run.pop('checksum') == digest(run), 'Record changed outside scorecard')
            if writing:
                row = read(args.input)
                row['hashes'] = evidence(folder, row['evidence'])
                run['rounds'].append(row)
        result = summarize(folder, run)
        if writing:
            run['checksum'] = digest(run)
            with tempfile.NamedTemporaryFile(mode='w', dir=folder, delete=False) as tmp:
                json.dump(run, tmp, indent=2, allow_nan=False)
                tmp.write('\n')
                tmp.flush()
                os.fsync(tmp.fileno())
            os.replace(tmp.name, path)
        print(json.dumps(result))
    finally:
        os.close(fd)


if __name__ == '__main__':
    try:
        main()
    except (OSError, KeyError, TypeError, ValueError, OverflowError) as error:
        print('scorecard:', error, file=sys.stderr)
        sys.exit(2)
