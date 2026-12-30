"""Cross-market check of hourly RFNN risk sizing. No trading API."""
import argparse
from dataclasses import dataclass,asdict
import json
from pathlib import Path
import numpy as np
from rfnn_euraud import (Bars, Inputs, BPS, WARMUP, predict, lag, simulate, summarize, digest, ledger,
                          write_json, mean_trailing)

MARKETS = ('EURAUD','EURUSD','GBPUSD','AUDUSD','USDJPY','USDCHF','BTCUSD','XAUUSD')


@dataclass(frozen=True)
class Friction:
    point: float
    floor: float
    stress: float
    carry: float

    def __call__(self,bars,i,j):
        spread = max(bars.spread[i],bars.spread[j])*self.point*BPS/bars.op[i]
        days = int(bars.day[j]-bars.day[i])
        return (max(self.floor,1.+spread)+days*self.carry,
                max(self.stress,3.+spread)+days*self.carry)


def friction(symbol):
    if symbol=='BTCUSD':
        return Friction(.01,10.,20.,5.)
    if symbol=='XAUUSD':
        return Friction(.01,3.,6.,2.)
    return Friction(.001 if symbol=='USDJPY' else .00001,2.,5.,1.)


@dataclass(frozen=True)
class Trend:
    threshold: float
    horizon: int
    stop: float
    take: float
    oldest: int


class Market:
    def __init__(self, symbol, path, weights, before=None):
        self.symbol = symbol
        self.bars = b = Bars([path],before=before,since='2018.07.01')
        self.x = x = Inputs(b)
        self.pred = predict(x.x,weights)
        self.start = int(np.searchsorted(b.year,2019))
        self.costs = friction(symbol)
        p = lag(np.log(b.cl)*BPS,1)
        self.changes = {k:(p-lag(p,k))/np.sqrt(k) for k in (120,480,1200,2400)}
        self.scale = np.maximum(5.,mean_trailing(np.abs(p-lag(p,1)),480)*1.25)
        self.risk = x.vol * np.exp(.5*self.pred[:,3].clip(-.7,.7))

    def trend(self,p):
        legs=np.array([self.changes[k] for k in (120,480,p.oldest)])
        rating = legs.mean(axis=0)/self.scale
        direction = np.sign(rating)
        valid = self.x.ready & (abs(rating)>=p.threshold) & (np.min(legs*direction,axis=0)>0)
        return np.flatnonzero(valid),direction,self.risk*np.sqrt(p.horizon),rating

    def run(self,p,start=None,end=None):
        return simulate(self.bars,*self.trend(p),p,self.start if start is None else start,
                        self.bars.size if end is None else end,self.costs)


def load_basket(folder, weights, before=None):
    return [Market(s,folder/f'{s}_H1_2017_20261230.csv',weights,before) for s in MARKETS]


def grid():
    return [Trend(th,ho,1.,3.,old) for th in [1.5,2.] for ho in [96,240] for old in [1200,2400]]


def freeze(history,weights,out):
    """Keep only markets that remained profitable in every neighbouring stress run."""
    out.mkdir(parents=True,exist_ok=True)
    if (out/'plan.json').exists():
        raise FileExistsError('Keep the original plan. Choose an empty output folder.')
    markets=load_basket(history,weights,before=2024)
    screening=[]
    for p in grid():
        record=asdict(p)
        for m in markets:
            start=int(np.searchsorted(m.bars.year,2020))
            record[m.symbol]=summarize(m.run(p,start),'stress')['net_pct']
        record['mean']=float(np.mean([record[s] for s in MARKETS]))
        screening.append(record)
    ledger(out/'screening.csv',screening)
    accepted=[s for s in MARKETS if min(row[s] for row in screening)>0]
    if not accepted:
        raise ValueError('No market passed all eight scenarios')
    top=max(screening,key=lambda r:r['mean'])
    p=Trend(**{k:top[k] for k in Trend.__annotations__})
    plan=dict(version=1,period='H1',start='2024-01-01',end_exclusive='2026-12-30',
              selection='2020-23: positive after stress for all eight configurations. Pick the shared configuration with highest average stressed return across all eight markets.',
              capital='Equal initial allocation to each selected market. No transfers or leverage.',
              markets=list(MARKETS),selected=accepted,policy=asdict(p),
              costs={s:asdict(friction(s)) for s in MARKETS},
              weights_sha256=digest(weights),program_sha256=digest(__file__),
              core_sha256=digest(Path(__file__).with_name('rfnn_euraud.py')),
              data_sha256={s:digest(history/f'{s}_H1_2017_20261230.csv') for s in MARKETS})
    write_json(out/'plan.json',plan)
    print(accepted,p)
