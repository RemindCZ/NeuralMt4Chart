"""Independent OHLC barrier, cost, risk and equity audit of a frozen strategy export."""
import csv
import hashlib
import json
import math
import sys
from pathlib import Path

market, trades, out = map(Path, sys.argv[1:4])
cost, stress_cost, risk, horizon = map(float, sys.argv[4:8])
horizon = int(horizon)
with market.open(encoding='utf-8-sig', newline='') as f:
    raw = list(csv.DictReader(f, delimiter='\t'))
bars = [dict(time=r['<DATE>'].replace('.', '-')+' '+r['<TIME>'],
             o=float(r['<OPEN>']), h=float(r['<HIGH>']), l=float(r['<LOW>']), c=float(r['<CLOSE>'])) for r in raw]
lookup = {b['time']: i for i,b in enumerate(bars)}
with trades.open(encoding='utf-8-sig', newline='') as f:
    rows = list(csv.DictReader(f, delimiter=';'))
eq = stress = peak = stress_peak = 10000.0
max_dd = stress_dd = error = 0.0
last_exit = -1
ambiguous = wins = 0
for r in rows:
    origin = lookup[r['signal_time']]
    entry_i = lookup[r['entry_time']]
    assert entry_i == origin+1 and origin >= last_exit
    assert origin+horizon < len(bars)-1
    atr = sum(max(bars[i]['h']-bars[i]['l'], abs(bars[i]['h']-bars[i-1]['c']),
                  abs(bars[i]['l']-bars[i-1]['c'])) for i in range(origin-13,origin+1))/14
    atr = max(atr,1e-12,abs(sum(bars[origin][k] for k in ('o','h','l','c'))/4)*1e-8)
    side, entry = int(r['side']), bars[entry_i]['o']
    stop_distance = float(r['sl_atr'])*atr
    stop = entry-side*stop_distance
    take = entry+side*float(r['tp_atr'])*atr
    exit_i, exit_price, kind, amb = origin+horizon, bars[origin+horizon]['c'], 0, False
    for i in range(entry_i,origin+horizon+1):
        b=bars[i]
        if side*(b['o']-stop)<=0:
            exit_i,exit_price,kind=i,b['o'],3
            break
        if side*(b['o']-take)>=0:
            exit_i,exit_price,kind=i,take,1
            break
        hit_stop = b['l']<=stop if side==1 else b['h']>=stop
        hit_take = b['h']>=take if side==1 else b['l']<=take
        if hit_stop or hit_take:
            exit_i, exit_price, kind, amb = i, stop if hit_stop else take, 2 if hit_stop else 1, hit_stop and hit_take
            break
    assert bars[exit_i]['time']==r['exit_time'] and kind==int(r['exit_kind'])
    assert int(amb)==int(r['ambiguous'])
    assert abs(exit_price-float(r['exit']))<1e-10 and abs(entry-float(r['entry']))<1e-10
    exposure=min(1.0,risk/(stop_distance/entry))
    assert abs(exposure-float(r['exposure']))<1e-10
    gain=(side*(exit_price/entry-1)-cost/10000)*exposure
    stressed=(side*(exit_price/entry-1)-stress_cost/10000)*exposure
    assert abs(gain-float(r['net_return']))<1e-10
    eq*=max(0,1+gain);stress*=max(0,1+stressed)
    peak=max(peak,eq);stress_peak=max(stress_peak,stress)
    max_dd=max(max_dd,1-eq/peak);stress_dd=max(stress_dd,1-stress/stress_peak)
    error=max(error,abs(eq-float(r['equity'])),abs(stress-float(r['stress_equity'])))
    assert error<1e-7
    ambiguous+=amb;wins+=gain>0;last_exit=exit_i
result={'source_sha256':hashlib.sha256(market.read_bytes()).hexdigest(),
        'trades_sha256':hashlib.sha256(trades.read_bytes()).hexdigest(),
        'trades':len(rows),'wins':wins,'ambiguous':ambiguous,'net_percent':100*(eq/10000-1),
        'stress_percent':100*(stress/10000-1),'drawdown_percent':100*max_dd,
        'stress_drawdown_percent':100*stress_dd,'maximum_equity_error':error,
        'cost_bps':cost,'stress_bps':stress_cost,'risk_fraction':risk,'horizon':horizon,
        'audit':'PASS: independent OHLC, gaps, ambiguous bars, fees, next-open entry, risk, no overlap, equity'}
out.write_text(json.dumps(result,indent=2),encoding='utf-8')
print(json.dumps(result,indent=2))
