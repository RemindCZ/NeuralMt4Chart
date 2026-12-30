"""RFNN EURAUD H1. Train on past data, freeze one policy, then replay it.
No account connection or order submission. Requires numpy, training uses the Remind GPU DLL.
"""
import argparse
import csv
from dataclasses import dataclass, asdict
from hashlib import sha256
import json
from pathlib import Path
import sys
import numpy as np

ROOT = Path(__file__).resolve().parents[1]
WARMUP = 2424
HORIZONS = (48, 96, 144)
FEATURES, HIDDEN = 14, 12
FIT_END, TEST_START = 2020, 2024
SYMBOL = "EURAUD"
POINT = 0.00001
SEED = 2015
BPS = 10000.0
DURATION = np.array(HORIZONS)


def digest(path):
    return sha256(Path(path).read_bytes()).hexdigest()


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2, allow_nan=False, ensure_ascii=False) + "\n", encoding="utf-8")


class Bars:
    def __init__(self, files, before=None, since=None):
        rows = []
        for path in files:
            with Path(path).open(encoding="utf-8-sig", newline="") as f:
                reader = csv.reader(f, delimiter="\t")
                header = next(reader)
                if header != "<DATE> <TIME> <OPEN> <HIGH> <LOW> <CLOSE> <TICKVOL> <VOL> <SPREAD>".split():
                    raise ValueError(f"{path}: expected MT5 H1 TSV")
                for row in reader:
                    if before and int(row[0][:4]) >= before:
                        break
                    if since and row[0]<since:
                        continue
                    if len(row) != 9 or row[1][2:] != ":00:00":
                        raise ValueError(f"{path}: incomplete or non-hourly bar")
                    rows.append(row)
        if len(rows) < WARMUP + 2:
            raise ValueError("Insufficient H1 history")
        ts = np.array([a.replace('.', '-') + 'T' + b for a,b,*_ in rows], dtype='datetime64[h]')
        self.ts = ts.astype(np.int64)
        self.year = ts.astype("datetime64[Y]").astype(int) + 1970
        self.hour = self.ts % 24
        self.day = self.ts // 24
        self.text = np.datetime_as_string(ts, unit='m')
        self.size = len(rows)
        x = np.array([r[2:] for r in rows], dtype=np.float64)
        self.op, self.hi, self.lo, self.cl, _, _, self.spread = x.T
        if (not np.isfinite(x).all() or np.any(np.diff(self.ts) < 1)
                or np.any(self.lo <= 0) or np.any(x[:,4:] < 0)
                or np.any(self.hi < np.maximum(self.op, self.cl))
                or np.any(self.lo > np.minimum(self.op, self.cl))):
            raise ValueError("Invalid OHLC, non-finite data, duplicate or reversed time")
        if np.median(np.diff(self.ts)) != 1:
            raise ValueError("Expected H1 data")


def mean_trailing(a, k):
    acc = np.cumsum(np.r_[0., a])
    return np.r_[np.zeros(k-1), (acc[k:] - acc[:-k]) / k]


def lag(a, k):
    return np.r_[np.zeros(k), a[:-k]]


def fourier_weights(ahead):
    # Three harmonics of 120 past log-closes. Subtract the fitted endpoint.
    k = np.arange(120)
    w = np.zeros(120)
    for j in (1, 2, 3):
        q = 2*np.pi*j/120
        w += (np.cos(q*(k-119-ahead)) - np.cos(q*(k-119))) / 60
    return w


class Inputs:
    """Row i is available on the first tick of bar i. Only closes through i-1 enter it."""
    def __init__(self, bars):
        p = lag(np.log(bars.cl)*BPS, 1)
        dr = np.abs(p - lag(p, 1))
        self.vol = vol = np.maximum(5., 1.25*mean_trailing(dr,120))
        anchor = (p - mean_trailing(p,2400)) / (vol * np.sqrt(800))
        self.stretch = lag(anchor,24)
        self.side = np.where(self.stretch >= 0., -1., 1.)
        self.turn = self.side * (p-lag(p,24))/(vol*np.sqrt(24))
        x = []
        for k in (6, 24, 96, 240, 1200):
            x.append(self.side * (p-lag(p,k))/(vol*np.sqrt(k)))
        for k in (240, 1200, 2400):
            x.append(self.side * (p-mean_trailing(p,k))/(vol*np.sqrt(k/3)))
        x.append(np.abs(self.stretch))
        for k in (24, 48):
            ft = np.convolve(p, fourier_weights(k)[::-1], mode='full')[:len(p)]
            x.append(self.side * ft / (vol*np.sqrt(k)))
        x.extend([np.log(vol/10), np.log(np.maximum(2.,1.25*mean_trailing(dr,24))/vol),
                  np.log(np.maximum(2.,1.25*mean_trailing(dr,480))/vol)])
        self.x = np.clip(np.array(x).T, -4., 4.)/2
        self.x[:WARMUP] = 0
        self.ready = (np.arange(bars.size) >= WARMUP) & (bars.hour >= 3) & (bars.hour <= 20)
        self.ready &= (bars.ts - lag(bars.ts,1) == 1)
        self.ready &= np.abs(bars.op / lag(bars.cl,1).clip(min=POINT) - 1)*BPS <= .5*vol


def targets(bars, inputs):
    # Purge the full longest horizon before the training boundary.
    end = int(np.searchsorted(bars.year, FIT_END))
    a = np.flatnonzero(inputs.ready & (np.arange(bars.size) + max(HORIZONS) < end))
    if len(a) < 2000:
        raise ValueError("Insufficient training history")
    steps = inputs.vol[a,None]*np.sqrt(DURATION)
    forward = np.log(bars.op[a[:,None]+DURATION]/bars.op[a,None])*BPS
    ret = np.clip(inputs.side[a,None] * forward/steps, -2., 2.)
    moves = np.abs(np.diff(np.log(bars.op))) * BPS
    future = mean_trailing(moves,96)[a+95]*1.25
    risk = np.log(np.maximum(future,5.)/inputs.vol[a]).clip(-1,1)
    return a, np.column_stack((ret, risk))


def init_state(model, path):
    # Fix initial weights as well as row order. CUDA layer defaults are randomized.
    model.configure(FEATURES,1,4, f'dense:{HIDDEN}:tanh:0:concat:-1')
    model.save(path)
    lines = path.read_text().splitlines()
    if lines[0] != "SEQMODEL_V4" or lines[10] != f"OUTPUT {HIDDEN} 4":
        raise ValueError("Unexpected DLL serialization")
    rng = np.random.default_rng(SEED)
    for row, n, scale in [(7,FEATURES*HIDDEN, .26), (11,HIDDEN*4, .04)]:
        lines[row] = ' '.join(map(str, rng.normal(0,scale,n).astype(np.float32)))
    path.write_text('\n'.join(lines)+'\n', encoding='ascii')
    model.load(path)


def gpu_fit(bars, inputs, out, dll):
    sys.path.insert(0,str(ROOT / 'external' / 'MQL5GPULibrary_LSTM' / 'python'))
    from mql5gpu import Library, Model
    lib = Library(dll)
    ix, y = targets(bars,inputs)
    perm = np.random.default_rng(SEED).permutation(len(ix))
    with Model(lib) as net:
        init_state(net,out/'initial.weights')
        info = net.fit(inputs.x[ix[perm]].tolist(), y[perm].tolist(), epochs=18,
                       batch_size=256, learning_rate=.001, weight_decay=.001)
        net.save(out/'model.weights')
        probe = inputs.x[ix[::19]]
        check = np.asarray(net.predict(probe.tolist()))
    diff = np.max(np.abs(check - predict(probe,out/'model.weights')))
    if diff > 1e-5:
        raise ValueError(f"GPU parity failure {diff}")
    info.update(samples=len(ix), first=str(bars.text[ix[0]]), last_label=str(bars.text[ix[-1]+max(HORIZONS)]),
                dll_sha256=digest(dll), dll_version=lib.api.DN_GetVersion(), gpu_max_error=float(diff))
    return info


def predict(x, weights):
    lines = Path(weights).read_text().splitlines()
    w, b, head, bias = (np.fromstring(lines[k], sep=' ') for k in (7,8,11,12))
    out = np.tanh(x @ w.reshape(HIDDEN,FEATURES).T + b) @ head.reshape(4,HIDDEN).T + bias
    if not np.isfinite(out).all():
        raise ValueError('Non-finite network forecast')
    return out


@dataclass(frozen=True)
class Policy:
    horizon: int
    stretch: float
    reversal: float
    gate: float | None
    stop: float = 2.0
    take: float = 2.0


def signal(inputs, forecasts, policy):
    score = forecasts[:,HORIZONS.index(policy.horizon)]
    eligible = inputs.ready & (np.abs(inputs.stretch) >= policy.stretch) & (inputs.turn >= policy.reversal)
    if policy.gate is not None:
        eligible &= score >= policy.gate
    # Shrink the neural volatility adjustment halfway to the causal 120-hour estimate.
    sigma = inputs.vol * np.exp(.5*forecasts[:,3].clip(-.7,.7)) * np.sqrt(policy.horizon)
    return np.flatnonzero(eligible), sigma, score


def execution_bps(bars,i,j):
    # H1 spread is only a proxy. Never assume a zero-spread fill.
    spread = max(bars.spread[i], bars.spread[j]) * POINT * BPS / bars.op[i]
    days = int(bars.day[j]-bars.day[i])
    return max(2., 1.+spread)+days, max(5.,3.+spread)+days


def replay(bars, inputs, forecasts, policy, start, end=None):
    """Model entries at BID open, barriers on BID, round-trip costs deducted once.
    end is exclusive. No entry requires a complete future path. Mark any open trade
    at the last available close, retaining its OPEN status in the trade ledger.
    """
    if end is None:
        end = bars.size
    candidates, sigma, score = signal(inputs, forecasts, policy)
    return simulate(bars,candidates,inputs.side,sigma,score,policy,start,end,execution_bps)


def simulate(bars,candidates,sides,sigma,score,policy,start,end,costs):
    result = []
    cursor = start
    for i in candidates[(candidates>=start) & (candidates<end)]:
        if i < cursor:
            continue
        side = sides[i]
        entry = bars.op[i]
        stop_bps = sigma[i]*policy.stop
        tp_bps = sigma[i]*policy.take
        size = min(.75, 50. / stop_bps)
        stop = entry*(1-side*stop_bps/BPS)
        tp = entry*(1+side*tp_bps/BPS)
        deadline = i + policy.horizon
        reason = "OPEN"
        fill = bars.cl[end-1]
        j = end-1
        for k in range(i, min(deadline+1, end)):
            price = bars.op[k]
            if side*(price-stop) <= 0:
                fill,j,reason = price,k,'GAP_SL'
                break
            if side*(price-tp) >= 0:
                fill,j,reason = tp,k,'GAP_TP'
                break
            if k == deadline:
                fill,j,reason = price,k,'TIME'
                break
            adverse = bars.lo[k] if side>0 else bars.hi[k]
            favorable = bars.hi[k] if side>0 else bars.lo[k]
            if side*(adverse-stop)<=0:
                fill,j,reason = stop,k,'BOTH_SL' if side*(favorable-tp)>=0 else 'SL'
                break
            if side*(favorable-tp)>=0:
                fill,j,reason = tp,k,'TP'
                break
        gross = side*(fill/entry-1.)*BPS
        cost,stress = costs(bars,i,j)
        result.append(dict(signal=str(bars.text[i-1]), entry_time=str(bars.text[i]),exit_bar=str(bars.text[j]),
                           side=int(side), entry=float(entry), stop=float(stop), target=float(tp),
                           fill=float(fill), reason=reason, exposure=float(size), forecast=float(score[i]),
                           volatility=float(sigma[i]), gross_bp=float(gross), cost_bp=float(cost),
                           stress_bp=float(stress), net=float(size*(gross-cost)/BPS),
                           stress=float(size*(gross-stress)/BPS)))
        cursor = j+1
    return result


def summarize(rows, key='net'):
    gain = np.array([r[key] for r in rows])
    equity = np.cumprod(np.r_[1.,1.+gain])
    wins = gain[gain>0].sum()
    losses = -gain[gain<0].sum()
    return dict(trades=len(rows),open=sum(r['reason']=='OPEN' for r in rows),
                wins=int(sum(gain>0)),net_pct=float((equity[-1]-1)*100),
                dd_pct=float((1.-equity/np.maximum.accumulate(equity)).max()*100),
                pf=float(wins/losses) if losses>0 else None)


def ledger(path, rows):
    with path.open('w', encoding='utf-8', newline='') as f:
        if rows:
            w = csv.DictWriter(f, fieldnames=rows[0].keys(), lineterminator='\n')
            w.writeheader()
            w.writerows(rows)


def select(bars, inputs, forecasts):
    start = int(np.searchsorted(bars.year,FIT_END))
    if max(bars.year) != TEST_START-1:
        raise ValueError("Selection requires development data ending in 2023")
    ranking = []
    for horizon in HORIZONS:
        for stretch in (1.25,1.5,1.75,2.0):
            for gate in (None,0.,.05,.10):
                p = Policy(horizon,stretch,.5,gate)
                trades = replay(bars,inputs,forecasts,p,start)
                stressed = summarize(trades,'stress')
                years = {str(y):summarize([r for r in trades if int(r['exit_bar'][:4])==y],
                                           'stress')['net_pct'] for y in range(FIT_END,TEST_START)}
                worst = min(years.values())
                ranking.append(dict(**asdict(p), **years, count=len(trades), worst=worst,
                                    base=summarize(trades)['net_pct'], stress=stressed['net_pct'],
                                    dd=stressed['dd_pct'], eligible=len(trades)>=40 and worst>0.))
    ranking.sort(key=lambda r:(r['eligible'], r['worst'], -r['dd']), reverse=True)
    if not ranking[0]['eligible']:
        raise ValueError("No policy cleared the validation filter")
    return Policy(**{k:ranking[0][k] for k in Policy.__annotations__}),ranking


def market_skill(bars, inputs, pred, start, end=None):
    # These are overlapping forecast origins, not independent observations.
    if end is None:
        end = bars.size
    i = np.flatnonzero(inputs.ready & (np.arange(bars.size)>=start)
                       & (np.arange(bars.size)+max(HORIZONS)<end))
    if not len(i):
        return None
    change = np.log(bars.op[i[:,None]+DURATION]/bars.op[i,None])*BPS
    actual = inputs.side[i,None]*change/(inputs.vol[i,None]*np.sqrt(DURATION))
    future = mean_trailing(np.abs(np.diff(np.log(bars.op)))*BPS,96)[i+95]*1.25
    risk = np.log(np.maximum(future,5.)/inputs.vol[i]).clip(-1,1)
    actual = np.column_stack((actual,risk))
    denominator = np.mean(actual**2,axis=0)
    score = 1.-np.mean((pred[i]-actual)**2,axis=0)/np.maximum(denominator,1e-20)
    return dict(observations=len(i),skill_pct=(100*score).tolist())


def train(files, out, dll):
    out.mkdir(parents=True, exist_ok=True)
    if (out/'lock.json').exists():
        raise FileExistsError('Keep the frozen model. Train in a new directory.')
    bars = Bars(files, before=TEST_START)
    inputs = Inputs(bars)
    info = gpu_fit(bars,inputs,out,dll)
    pred = predict(inputs.x,out/'model.weights')
    p,ranking = select(bars,inputs,pred)
    ledger(out/'validation.csv',ranking)
    start = int(np.searchsorted(bars.year,FIT_END))
    trades = replay(bars,inputs,pred,p,start)
    ledger(out/'validation-trades.csv',trades)
    lock = dict(version=1, symbol=SYMBOL, frame='H1', test_start='2024-01-01',
                fit=info, policy=asdict(p), candidates=len(ranking),
                criterion='At least 40 validation entries and positive stressed result in all four exit years. Maximize the weakest year, then minimize stressed drawdown.',
                validation=dict(net=summarize(trades),stress=summarize(trades,'stress'),
                                skill=market_skill(bars,inputs,pred,start)),
                weights=digest(out/'model.weights'),program=digest(__file__),
                source_sha256=[digest(f) for f in files])
    write_json(out/'lock.json',lock)
    print(json.dumps(lock, indent=2))


def evaluate(files,out):
    lock = json.loads((out/'lock.json').read_text(encoding='utf-8'))
    if lock['weights']!=digest(out/'model.weights') or lock['source_sha256']!=[digest(f) for f in files]:
        raise ValueError("Different weights or data from the frozen experiment")
    bars = Bars(files)
    inputs = Inputs(bars)
    pred = predict(inputs.x,out/'model.weights')
    p = Policy(**lock['policy'])
    start = int(np.searchsorted(bars.year, TEST_START))
    end = bars.size-1
    if end <= start:
        raise ValueError('No test data')
    report = dict(first=str(bars.text[start]), last=str(bars.text[end-1]), bars=end-start,
                  excluded=str(bars.text[end]), lock=digest(out/'lock.json'), program=digest(__file__),
                  skill=market_skill(bars,inputs,pred,start,end),results={})
    for name,policy,est in [('RFNN',p,pred),('without_gate',Policy(p.horizon,p.stretch,p.reversal,None),pred),
                            ('without_NN',Policy(p.horizon,p.stretch,p.reversal,None),np.zeros_like(pred))]:
        rows = replay(bars, inputs, est, policy, start,end)
        ledger(out/(name+'-trades.csv'),rows)
        report['results'][name] = dict(net=summarize(rows),stress=summarize(rows,'stress'),years={})
        for year in range(TEST_START,int(bars.year[end-1])+1):
            part = [r for r in rows if int(r['exit_bar'][:4])==year]
            report['results'][name]['years'][str(year)] = dict(net=summarize(part),stress=summarize(part,'stress'))
    write_json(out/'results.json',report)
    print(json.dumps(report['results']['RFNN'],indent=2))
    for name in ('without_gate','without_NN'):
        print(name,report['results'][name]['net'],report['results'][name]['stress'])


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('action',choices=['train','evaluate'])
    cli.add_argument('out',type=Path)
    cli.add_argument('history',nargs='+',type=Path)
    cli.add_argument('--dll',type=Path,default=ROOT/'mt5'/'RFNN'/'MQL5GPULibrary_LSTM.dll')
    args = cli.parse_args()
    if args.action=='train':
        train(args.history,args.out,args.dll)
    else:
        evaluate(args.history,args.out)


if __name__ == '__main__':
    main()
