"""Read historical MT5 quotes for the frozen decisions. No order/account functions."""
import argparse
import csv
from datetime import datetime, timezone
from pathlib import Path
import sys
import numpy as np
from rfnn_euraud import Bars, BPS, ledger
from rfnn_markets import friction


def check_fill(api,symbol,bars,r):
    a,b=[int(np.searchsorted(bars.text,r[k])) for k in ('entry_time','exit_bar')]
    if r['reason']=='OPEN':
        raise ValueError('Open position')
    start,finish=[int(bars.ts[i])*3600 for i in [a,b]]
    side=int(r['side'])
    entry=float(r['entry'])
    size=float(r['exposure'])
    sl,tp=float(r['stop']),float(r['target'])
    spec=friction(symbol)
    dt=lambda t:datetime.fromtimestamp(t,timezone.utc)
    parts=[]
    for t in range(start,finish+3600,12*3600):
        to=min(t+12*3600,finish+3600)
        ticks=api.copy_ticks_range(symbol,dt(t),dt(to),api.COPY_TICKS_ALL)
        if ticks is None:
            raise ValueError('No ticks '+str(api.last_error()))
        valid=(ticks['time']<to)&(ticks['bid']>0)&(ticks['ask']>=ticks['bid'])
        if valid.any():
            parts.append(ticks[valid][['time_msc','bid','ask']].copy())
    if not parts:
        raise ValueError('Empty interval')
    ticks=np.concatenate(parts)
    bid,ask,ms=ticks['bid'],ticks['ask'],ticks['time_msc']
    if (np.diff(ms)<0).any():
        raise ValueError('Unsorted ticks')
    hours=ms//3600000
    counted,first=np.unique(hours,return_index=True)
    expected=bars.ts[a:b+1]
    matched=np.isin(counted,expected)
    if not np.array_equal(counted[matched],expected):
        raise ValueError('Missing trade hours')
    # Keep tick-only hours in the barrier search. TIME remains the 96th actual
    # chart bar. No OHLC bar is invented to fill a missing chart interval.
    eps=spec.point*1.01
    if np.max(abs(bid[first[matched]]-bars.op[a:b+1]))>eps:
        raise ValueError('Tick open differs from OHLC')
    if (np.max(abs(np.maximum.reduceat(bid,first)[matched]-bars.hi[a:b+1]))>eps
            or np.max(abs(np.minimum.reduceat(bid,first)[matched]-bars.lo[a:b+1]))>eps):
        raise ValueError('Tick extrema differ from OHLC')
    # The paper signal watches the same BID thresholds as the chart. The
    # executable quote is ASK on a purchase and BID on a sale, one second later.
    hits=np.flatnonzero((side*(bid-sl)<=0)|(side*(bid-tp)>=0))
    k=int(hits[0]) if len(hits) else len(bid)
    if r['reason']=='TIME':
        k=min(k,int(first[-1]))
    if k==len(bid) or hours[k]!=bars.ts[b]:
        raise ValueError('First tick crossing does not match the exit bar')
    if 'SL' in r['reason'] and side*(bid[k]-sl)>0:
        raise ValueError('Wrong stop trigger')
    if 'TP' in r['reason'] and side*(bid[k]-tp)<0:
        raise ValueError('Wrong target trigger')
    buy,sell=(ask,bid) if side>0 else (bid,ask)
    i,j=np.searchsorted(ms,[ms[0]+1000,ms[k]+1000])
    if i>=k or j>=len(ms) or hours[i]!=bars.ts[a] or hours[j]!=bars.ts[b]:
        raise ValueError('Delayed executable quote missing')
    gross=side*(sell[j]-buy[i])/entry*BPS
    # Count the actual bid/ask crossing only once. Add a round-trip reserve
    # and keep the identical funding assumption. No optimization on tick fills.
    days=int(bars.day[b]-bars.day[a])
    fee=spec.carry*days+1.
    stress=spec.carry*days+1.+(spec.stress-spec.floor)
    return dict(coverage='OK',ticks=len(ticks),hours=len(counted),tick_only_hours=int(sum(~matched)),
                entry_fill=float(buy[i]),exit_fill=float(sell[j]),
                entry_delay_ms=int(ms[i]-ms[0]),exit_delay_ms=int(ms[j]-ms[k]),raw_bp=float(gross),
                net=float((gross-fee)*size/BPS),stress=float((gross-stress)*size/BPS))


def main():
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('history',type=Path)
    cli.add_argument('audit',type=Path)
    cli.add_argument('--terminal',required=True)
    cli.add_argument('--packages',type=Path)
    args=cli.parse_args()
    if args.packages:
        sys.path.insert(0,str(args.packages.resolve()))
    import MetaTrader5 as mt
    if not mt.initialize(args.terminal,timeout=15000):
        raise RuntimeError('No terminal connection')
    try:
        if not mt.terminal_info().connected:
            raise RuntimeError('Disconnected terminal')
        for s in ('USDJPY','BTCUSD'):
            dest=args.audit/f'{s}-fills.csv'
            bars=Bars([args.history/f'{s}_H1_2017_20261230.csv'],since='2018.07.01')
            with (args.audit/f'{s}-trades.csv').open() as f:
                rows=list(csv.DictReader(f))
            report=[]
            for row in reversed(rows):
                item=dict(entry_time=row['entry_time'],coverage='',ticks=0,hours=0,tick_only_hours=0,entry_fill=None,exit_fill=None,
                          entry_delay_ms=None,exit_delay_ms=None,raw_bp=None,net=None,stress=None)
                try:
                    item.update(check_fill(mt,s,bars,row))
                except ValueError as exc:
                    item['coverage']=str(exc)
                report.insert(0,item)
                ledger(dest,report)
                print(s,len(report),len(rows),row['entry_time'],item['coverage'],item['ticks'],flush=True)
    finally:
        mt.shutdown()


if __name__=='__main__':
    main()
