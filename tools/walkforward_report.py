"""Reconcile every completed chronological fold without selecting on test results.

Usage: python tools/walkforward_report.py RUN_DIRECTORY OUTPUT_DIRECTORY
The output trade files can be checked independently with audit_strategy.py.
All equity is closed-trade equity; overlapping prediction labels are not treated
as independent observations for confidence intervals.
"""
import configparser
import csv
import hashlib
import json
import math
import sys
from pathlib import Path


def ini(path):
    value = configparser.ConfigParser(interpolation=None)
    value.read(path, encoding='utf-8-sig')
    return value


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def load_rows(path):
    with path.open(encoding='utf-8-sig', newline='') as stream:
        return list(csv.DictReader(stream, delimiter=';'))


def check_close(actual, expected, label):
    if not math.isfinite(actual) or abs(actual - expected) > 1e-7:
        raise ValueError(f'{label}: {actual} != {expected}')


def summarize(rows, cost, stress_cost):
    equity = stress = peak = stress_peak = 10000.0
    dd = stress_dd = positive = negative = 0.0
    wins = 0
    previous_exit = ''
    for row in rows:
        if row['signal_time'] < previous_exit:
            raise ValueError('Trades overlap or are out of chronological order')
        previous_exit = row['exit_time']
        gain = float(row['net_return'])
        stressed = gain - (stress_cost-cost)/10000 * float(row['exposure'])
        equity *= max(0, 1+gain)
        stress *= max(0, 1+stressed)
        peak, stress_peak = max(peak, equity), max(stress_peak, stress)
        dd, stress_dd = max(dd, 1-equity/peak), max(stress_dd, 1-stress/stress_peak)
        positive += max(0, gain)
        negative += max(0, -gain)
        wins += gain > 0
        row['equity'], row['stress_equity'] = format(equity, '.17g'), format(stress, '.17g')
    return dict(trades=len(rows), wins=wins, net_percent=100*(equity/10000-1),
                stress_percent=100*(stress/10000-1), drawdown_percent=100*dd,
                stress_drawdown_percent=100*stress_dd,
                profit_factor_return_sum=positive/negative if negative else None)


def build_report(run, out):
    if not (run/'complete.txt').is_file():
        raise ValueError('Run is incomplete; never report selected successful folds')
    config = ini(run/'configuration.ini')
    folds = sorted(run.glob('fold-*/result.ini'))
    count = int((run/'complete.txt').read_text().split()[1])
    if len(folds) != count:
        raise ValueError('Completed fold count does not match all result files')
    out.mkdir(parents=True, exist_ok=True)
    cost, stress_cost = (config['Risk'].getfloat(k) for k in ('CostBps', 'StressCostBps'))
    variants = {'Calibrated': 'trades.csv', 'Raw': 'raw-trades.csv', 'FixedFT': 'ft-trades.csv'}
    combined = {name: [] for name in variants}
    fold_results, prediction_count = [], 0
    accuracy_keys = ['RawMSE', 'CalibratedMSE', 'BaselineMSE', 'QualityMSE',
                     'QualityBaselineMSE', 'RawMean', 'CalibratedMean', 'ActualMean']
    totals = dict.fromkeys(accuracy_keys, 0.0)
    header = None
    for index, result_file in enumerate(folds, 1):
        result = ini(result_file)
        if result['Fold'].getint('Index') != index:
            raise ValueError('Missing/reordered fold')
        candidate = Path(result['Fold']['Candidate'])
        cal = ini(candidate/'policy.ini')['Calibration']
        record = {'index': index, 'first': result['Fold']['TestFirst'],
                  'last': result['Fold']['TestLast'], 'candidate': str(candidate),
                  'validation_eligible': result['Fold'].getboolean('ValidationEligible'),
                  'calibration_count': cal.getint('Count'), 'calibration_slope': cal.getfloat('Slope'),
                  'calibration_penalty': cal.getfloat('Penalty'),
                  'quality_sha256': sha(candidate/'quality.rnn'),
                  'policy_sha256': sha(candidate/'policy.ini')}
        for variant, filename in variants.items():
            path = result_file.parent/filename
            with path.open(encoding='utf-8-sig', newline='') as stream:
                reader = csv.DictReader(stream, delimiter=';')
                header = reader.fieldnames
                rows = list(reader)
            local = [dict(row) for row in rows]
            metric = summarize(local, cost, stress_cost)
            for old, recalculated in zip(rows, local):
                for field in ('equity', 'stress_equity'):
                    check_close(float(old[field]), float(recalculated[field]), str(path)+' '+field)
            for field, key in [('net_percent', 'NetPercent'), ('stress_percent', 'StressPercent'),
                               ('drawdown_percent', 'Drawdown'), ('stress_drawdown_percent', 'StressDrawdown')]:
                check_close(metric[field], result[variant].getfloat(key), variant+' '+field)
            if metric['trades'] != result[variant].getint('Trades') or metric['wins'] != result[variant].getint('Wins'):
                raise ValueError('Trade counts do not reconcile')
            record[variant] = metric
            for row in rows:
                row['fold'] = result_file.parent.name
            combined[variant].extend(rows)
        predictions = load_rows(result_file.parent/'predictions.csv')
        n = len(predictions)
        if n != result['Accuracy'].getint('Samples') or n == 0:
            raise ValueError('Prediction count mismatch or empty fold')
        pairs = {'RawMSE': ('raw_R', 'actual_R'), 'CalibratedMSE': ('calibrated_R', 'actual_R'),
                 'BaselineMSE': ('prior_mean_R', 'actual_R'), 'QualityMSE': ('quality', 'actual_quality'),
                 'QualityBaselineMSE': ('quality_baseline', 'actual_quality')}
        measured = {key: sum((float(r[a])-float(r[b]))**2 for r in predictions)/n for key, (a, b) in pairs.items()}
        measured.update({key: sum(float(r[field]) for r in predictions)/n for key, field in
                         [('RawMean', 'raw_R'), ('CalibratedMean', 'calibrated_R'), ('ActualMean', 'actual_R')]})
        for key in accuracy_keys:
            check_close(measured[key], result['Accuracy'].getfloat(key), 'Accuracy '+key)
            totals[key] += n*measured[key]
        record['accuracy'] = dict(samples=n, **measured)
        prediction_count += n
        fold_results.append(record)
    accuracy = {key: value/prediction_count for key, value in totals.items()}
    accuracy['samples'] = prediction_count
    accuracy['calibrated_skill_vs_prior_mean_percent'] = 100*(1-accuracy['CalibratedMSE']/accuracy['BaselineMSE'])
    accuracy['quality_skill_vs_prior_mean_percent'] = 100*(1-accuracy['QualityMSE']/accuracy['QualityBaselineMSE'])
    aggregate, annual = {}, []
    for variant, filename in variants.items():
        aggregate[variant] = summarize(combined[variant], cost, stress_cost)
        with (out/filename).open('w', encoding='utf-8', newline='') as stream:
            writer = csv.DictWriter(stream, fieldnames=header+['fold'], delimiter=';')
            writer.writeheader(); writer.writerows(combined[variant])
        for year in sorted({record['first'][:4] for record in fold_results}):
            selected = [dict(row) for row in combined[variant] if row['exit_time'].startswith(year)]
            annual.append(dict(year=year, variant=variant, **summarize(selected, cost, stress_cost)))
    source = Path(config['Run']['Source'])
    report = dict(interpretation='Historical walk-forward research; includes previously examined dates, not a new independent holdout.',
                  run=str(run), source=str(source), source_sha256=sha(source),
                  first=fold_results[0]['first'], last=fold_results[-1]['last'], folds=fold_results,
                  cost_bps=cost, stress_cost_bps=stress_cost, risk_fraction=config['Risk'].getfloat('RiskFraction'),
                  horizon=config['Run'].getint('Horizon'), accuracy=accuracy, aggregate=aggregate, annual=annual)
    (out/'report.json').write_text(json.dumps(report, indent=2, ensure_ascii=False), encoding='utf-8')
    lines = ['NEURALMT4CHART / EURAUD H1 / PRŮBĚŽNÉ UČENÍ',
             f"{report['first']} až {report['last']} / {count} po sobě jdoucích období",
             '', 'Historický vývojový test. Rok 2026 byl prohlížen již před návrhem této změny.',
             'Nejde o nový nezávislý holdout ani důkaz budoucí ziskovosti.', '',
             f'Varianta;Obchody;Čistě {cost:g} bp [%];Zátěž {stress_cost:g} bp [%];Uzavřený DD [%];Zátěž DD [%]']
    for key, label in [('Calibrated', 'NN s kalibrací'), ('Raw', 'Stejné NN bez kalibrace'), ('FixedFT', 'FT s pevnými TP/SL')]:
        m = aggregate[key]
        lines.append(f"{label};{m['trades']};{m['net_percent']:.4f};{m['stress_percent']:.4f};{m['drawdown_percent']:.4f};{m['stress_drawdown_percent']:.4f}")
    lines += ['', 'PŘESNOST VŠECH VYBRANÝCH PREDIKCÍ, I KDYŽ NEDOŠLO K OBCHODU',
              f"Počet časů predikce: {prediction_count} (horizonty se překrývají).",
              f"MSE syrové NN: {accuracy['RawMSE']:.6f}; po kalibraci: {accuracy['CalibratedMSE']:.6f}.",
              f"MSE konstantního průměru z dřívější kalibrace: {accuracy['BaselineMSE']:.6f}.",
              f"Skill kalibrované NN proti tomuto průměru: {accuracy['calibrated_skill_vs_prior_mean_percent']:.4f} %.",
              f"Průměr odhadu R: {accuracy['RawMean']:.6f} -> {accuracy['CalibratedMean']:.6f}; skutečnost {accuracy['ActualMean']:.6f}.",
              f"Skill kvality FT proti dřívějšímu průměru: {accuracy['quality_skill_vs_prior_mean_percent']:.4f} %.", '',
              f"Validačně způsobilý model: {sum(r['validation_eligible'] for r in fold_results)} z {count} období.",
              'Výzkumný test uvádí i nezpůsobilé vítěze. Žádné období se zpětně nevynechává.',
              'Kalibrace používá samostatné předchozí období a nepřekrývající se horizonty.',
              'Odečtená rezerva je heuristika nejistoty průměru, nikoli garantovaný interval.',
              f'DD je z uzavřených obchodů; náklady jsou model {cost:g}/{stress_cost:g} bp, nikoli tickový účet.',
              'Měsíce: kvalita / TP-SL / kalibrace / výběr / vyhodnocení = '+
              ' / '.join(config['WalkForward'][k] for k in ('QualityMonths','PolicyMonths','CalibrationMonths','SelectionMonths','StepMonths')),
              'Populace se v každém kroku učí znovu. Výběr nevidí následující test.', '',
              'ROČNÍ VÝSLEDKY', 'Rok;Varianta;Obchody;Čistě [%];Zátěž [%]']
    lines += [f"{m['year']};{m['variant']};{m['trades']};{m['net_percent']:.4f};{m['stress_percent']:.4f}" for m in annual]
    (out/'CTI-ME.txt').write_text('\n'.join(lines)+'\n', encoding='utf-8')
    print(json.dumps(dict(folds=count, aggregate=aggregate, accuracy=accuracy, annual=annual), indent=2))
    return report


if __name__ == '__main__':
    build_report(*(Path(p).resolve() for p in sys.argv[1:3]))
