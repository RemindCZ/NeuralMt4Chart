"""Summarize only fully covered calendar ranges. Never impute missing quotes."""
import argparse
import csv
from collections import Counter
import math
from pathlib import Path
from rfnn_euraud import write_json


def read(path):
    with path.open(encoding='utf-8-sig',newline='') as f:
        return list(csv.DictReader(f))


def report(folder):
    instruments=('USDJPY','BTCUSD')
    data={}
    result=dict(source='Historical MT5 quotes for H1 signals. Bid triggers. First executable quote at least 1 s later.',
                allocation='50/50 at the beginning of each shown period. No subsequent rebalance.',
                costs='Actual spread plus 1 bp and modelled nights. Stress adds 3 bp USDJPY and 10 bp BTCUSD.',
                coverage={},periods={})
    for s in instruments:
        trades=read(folder/f'{s}-trades.csv')
        fills=read(folder/f'{s}-fills.csv')
        if not trades or [t['entry_time'] for t in trades]!=[r['entry_time'] for r in fills]:
            raise ValueError(f'Fill ledger does not match {s} signals')
        if any(t['entry_time'][:4]!=t['exit_bar'][:4] or t['reason']=='OPEN' for t in trades):
            raise ValueError('Annual rebasing requires zero exposure across year boundaries')
        if any(t['exit_bar']>=n['entry_time'] for t,n in zip(trades,trades[1:])):
            raise ValueError('Overlapping trades')
        data[s]=fills
        ok=[r for r in fills if r['coverage']=='OK']
        result['coverage'][s]=dict(expected=len(fills),checked=len(ok),
            missed=dict(Counter(r['coverage'] for r in fills if r['coverage']!='OK')),
            ticks=sum(int(r['ticks']) for r in ok),tick_only_hours=sum(int(r['tick_only_hours']) for r in ok))
    for start,end in [(2024,2024),(2025,2025),(2026,2026),(2025,2026),(2024,2026)]:
        rows={s:[r for r in data[s] if start<=int(r['entry_time'][:4])<=end] for s in instruments}
        n=sum(map(len,rows.values()))
        passed=sum(r['coverage']=='OK' for rr in rows.values() for r in rr)
        rec=dict(expected=n,checked=passed)
        result['periods'][f'{start}-{end}']=rec
        if n!=passed or not n:
            continue
        for key in ('net','stress'):
            parts={s:math.prod(1+float(r[key]) for r in rows[s]) for s in instruments}
            rec[key+'_pct']=100*(sum(parts.values())/len(parts)-1)
            rec[key+'_by_symbol_pct']={s:100*(val-1) for s,val in parts.items()}
    return result


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('audit',type=Path)
    cli.add_argument('output',type=Path)
    args=cli.parse_args()
    write_json(args.output,report(args.audit))
