"""Run a predeclared series of native FT/NN experiments; rank validation only.

No CSV prices or final-test caches are read here. Interrupted jobs resume their
last complete generation. The plan itself is immutable once the campaign starts.
"""
from pathlib import Path
import argparse
import configparser
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import subprocess
import sys


def ini(path):
    result = configparser.ConfigParser(interpolation=None)
    with Path(path).open(encoding='utf-8-sig') as source:
        result.read_file(source)
    return result


def save(path, value):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2), encoding='utf-8')
    temporary.replace(path)


def run_configuration(path, trainer, reporter):
    config = ini(path)
    if config.getboolean('Run', 'EvaluateFinalTest', fallback=False):
        raise ValueError('Research campaigns never open the final test')
    directory = Path(config['Run']['Directory'])
    if (directory / 'stop.request').exists():
        print('Stopped by stop.request:', directory, flush=True)
        return None
    state_path = directory / 'state.ini'
    complete = False
    if state_path.exists():
        state = ini(state_path)
        if state.getboolean('State', 'FinalTestOpened', fallback=False):
            raise ValueError('Final-test run cannot return to search')
        champion = ini(Path(state['State']['Champion']) / 'candidate.ini')
        complete = state.getint('State', 'Generation') >= config.getint('Run', 'Generations') or (
            config.getboolean('Run', 'StopWhenEligible', fallback=True)
            and state.getint('State', 'Generation') >= config.getint('Run', 'MinGenerations')
            and champion.getboolean('Validation', 'Eligible'))
    if not complete:
        print('Training:', path, flush=True)
        subprocess.run([str(trainer), str(path)], check=True)
    if (directory / 'stop.request').exists():
        return None
    state = ini(state_path)
    if state.getboolean('State', 'FinalTestOpened', fallback=False):
        raise ValueError('Unexpected final-test access')
    candidate = Path(state['State']['Champion'])
    metrics = ini(candidate / 'candidate.ini')['Validation']
    subprocess.run([str(reporter), str(path)], check=True)
    return {'configuration': str(path), 'candidate': str(candidate), 'metrics': dict(metrics),
            'quality_sha256': hashlib.sha256((candidate / 'quality.rnn').read_bytes()).hexdigest(),
            'policy_sha256': hashlib.sha256((candidate / 'policy.ini').read_bytes()).hexdigest()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('plan', type=Path)
    parser.add_argument('--trainer', required=True, type=Path)
    parser.add_argument('--reporter', required=True, type=Path)
    parser.add_argument('--jobs', type=int, default=1, help='Independent configurations at once (1..8); each keeps its own native workers.')
    args = parser.parse_args()
    if not 1 <= args.jobs <= 8:
        raise ValueError('jobs must be between 1 and 8')
    plan_path = args.plan.resolve()
    plan = json.loads(plan_path.read_text(encoding='utf-8-sig'))
    configs = [(plan_path.parent / name).resolve() for name in plan['configs']]
    output = (plan_path.parent / plan['output']).resolve()
    output.mkdir(parents=True, exist_ok=True)
    frozen = {'plan': plan, 'config_sha256': {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in configs}}
    manifest = output / 'plan.json'
    if manifest.exists() and json.loads(manifest.read_text(encoding='utf-8')) != frozen:
        raise ValueError('Campaign plan/configuration changed; use a new campaign directory')
    if not manifest.exists():
        save(manifest, frozen)
    if len(set(configs)) != len(configs):
        raise ValueError('Duplicate configurations in campaign')
    directories = [Path(ini(p)['Run']['Directory']).resolve() for p in configs]
    if len(set(directories)) != len(directories):
        raise ValueError('Each configuration needs a distinct run directory')
    results = []
    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = [pool.submit(run_configuration, path, args.trainer.resolve(), args.reporter.resolve()) for path in configs]
        for future in as_completed(pending):
            result = future.result()
            if result is None:
                continue
            results.append(result)
            results.sort(key=lambda r: (r['metrics']['eligible'] == '1', float(r['metrics']['fitness'])), reverse=True)
            save(output / 'validation-ranking.json', results)
            print('Validation leader:', results[0]['candidate'], results[0]['metrics'], flush=True)
    print('Campaign ended. Ranking is validation research; no unseen profitability claim.', flush=True)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, OSError, subprocess.CalledProcessError) as error:
        print(type(error).__name__ + ': ' + str(error), file=sys.stderr)
        sys.exit(1)
