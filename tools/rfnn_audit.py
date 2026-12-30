"""Audit the fixed RFNN Trend plan using exported MT5 H1 BID bars."""
import argparse
import json
from pathlib import Path
import numpy as np
from rfnn_euraud import BPS, digest, ledger, simulate, summarize, write_json
from rfnn_markets import Market, Trend, grid, freeze, friction, MARKETS


def account(market, rows, clock, policy, key='net', extra=0., carry_factor=1.):
    """Reconstruct fills from scratch, including an intrabar drawdown envelope.

    A trading hour may contain both extremes in either order. The envelope uses
    the favorable extreme before the adverse one, bounded by the exit levels.
    The close curve uses the market's last known mark during a trading break.
    """
    bars = market.bars
    reverse = {str(t):i for i,t in enumerate(bars.text)}
    offset = int(clock[0])
    curves = np.ones((3,len(clock)))
    balance = 1.
    free = 0
    for r in rows:
        a, b = reverse[r['entry_time']], reverse[r['exit_bar']]
        d = r['side']
        price = bars.op[a]
        if a<free or b<a or b>a+policy.horizon or abs(d)!=1 or price!=r['entry']:
            raise ValueError('Entry or overlap error')
        if bars.text[a-1]!=r['signal'] or bars.ts[a-1]+1!=bars.ts[a]:
            raise ValueError('Invalid event time')
        span = r['volatility']/BPS
        stop, target = price*(1-d*span*policy.stop), price*(1+d*span*policy.take)
        size = min(.75,.005/(span*policy.stop))
        np.testing.assert_allclose([stop,target,size],[r['stop'],r['target'],r['exposure']],rtol=1.e-10)
        cost = market.costs
        mark = balance
        t = bars.ts[a]-offset
        for j in range(a,b+1):
            q = bars.ts[j]-offset
            if q>t:
                curves[:,t:q] = mark
            t = q+1
            nights = int(bars.day[j]-bars.day[a])
            raw = max(bars.spread[a],bars.spread[j])*cost.point*BPS/price
            friction_bp = max(cost.floor,raw+1) if key=='net' else max(cost.stress,raw+3)
            fee = friction_bp+cost.carry*nights*carry_factor+extra
            first = (bars.op[j]-price)/price*d
            sl, tp = -span*policy.stop, span*policy.take
            lo,hi = sorted([d*(x-price)/price for x in (bars.hi[j],bars.lo[j])])
            at_open = first<=sl or first>=tp or j==a+policy.horizon
            done = at_open or lo<=sl or hi>=tp
            ret = min(first,tp) if at_open else (sl if lo<=sl else tp if hi>=tp else d*(bars.cl[j]-price)/price)
            if (j<b and done) or (j==b and done!=(r['reason']!='OPEN')):
                raise ValueError('Missed exit or unsubstantiated exit')
            if at_open:
                hi = lo = ret
            mark = balance*(1+size*(ret-fee/BPS))
            curves[:,q] = [mark, balance*(1+size*(min(hi,tp)-fee/BPS)),
                           balance*(1+size*((lo if at_open else max(lo,sl))-fee/BPS))]
        if not np.isclose(price*(1+d*ret),r['fill'],rtol=1.e-10):
            raise ValueError('Fill discrepancy')
        if not extra and carry_factor==1.:
            np.testing.assert_allclose(mark/balance-1,r[key],atol=1.e-12)
        balance=mark
        curves[:,t:]=balance
        free=b+1
    return curves


def statistics(curves, clock):
    eq,high,low=curves
    years=clock.astype('datetime64[h]').astype('datetime64[Y]').astype(int)+1970
    monthly=clock.astype('datetime64[h]').astype('datetime64[M]')
    ends=np.r_[monthly[1:]!=monthly[:-1],True]
    factors=np.diff(np.log(np.r_[1.,eq[ends]]))
    # Circular 3-month blocks keep short runs together. Descriptive only:
    # this resampling does not repeat the preceding market/model search.
    rng=np.random.default_rng(2015)
    starts=rng.integers(len(factors),size=(10000,int(np.ceil(len(factors)/3))))
    sample=factors[(starts[:,:,None]+np.arange(3))%len(factors)].reshape(len(starts),-1)
    interval=(np.exp(np.quantile(sample[:,:len(factors)].sum(axis=1),[.025,.975]))-1)*100
    s=dict(net_pct=float(100*(eq[-1]-1)),close_dd_pct=float(100*max(1-eq/np.maximum.accumulate(eq))),
           intrabar_dd_bound_pct=float(100*max(1-low/np.maximum.accumulate(np.maximum(high,1.)))),
           monthly_block_interval_pct=interval.tolist(),years={})
    prev=1.
    for year in np.unique(years):
        v=eq[years==year][-1]
        s['years'][str(year)]=float(100*(v/prev-1))
        prev=v
    return s


def audit(history, weights, plan_path, out):
    plan=json.loads(plan_path.read_text(encoding='utf-8'))
    policy=Trend(**plan['policy'])
    if (digest(weights)!=plan['weights_sha256'] or plan['markets']!=list(MARKETS)
            or any(plan['costs'][s]!=vars(friction(s)) for s in MARKETS)):
        raise ValueError("Frozen weights, costs or market list mismatch")
    out.mkdir(exist_ok=True,parents=True)
    clock=np.arange(int(np.datetime64(plan['start'],'h').astype(int)),
                    int(np.datetime64(plan['end_exclusive'],'h').astype(int)))
    result=dict(plan_sha256=digest(plan_path), markets={}, portfolio={}, scenarios=[])
    curves={k:[] for k in ('net','stress','double_funding','extra_10bp','no_network','one_hour_later')}
    neighbors=np.zeros(len(grid()))
    selected=plan['selected']
    for symbol in plan['markets']:
        path=history/f'{symbol}_H1_2017_20261230.csv'
        if digest(path)!=plan['data_sha256'][symbol]:
            raise ValueError(f'History mismatch for {symbol}')
        m=Market(symbol,path,weights)
        b=m.bars
        start=int(np.searchsorted(b.ts,clock[0]))
        if b.ts[-1]>clock[-1] or start<2424:
            raise ValueError('Incorrect evaluation dates or missing warm-up')
        rows=m.run(policy,start)
        ledger(out/(symbol+'-trades.csv'),rows)
        stats=dict(net=summarize(rows),stress=summarize(rows,'stress'),selected=symbol in selected)
        result['markets'][symbol]=stats
        if symbol not in selected:
            continue
        for key in ('net','stress'):
            curves[key].append(account(m,rows,clock,policy,key))
        curves['double_funding'].append(account(m,rows,clock,policy,'stress',carry_factor=2.))
        curves['extra_10bp'].append(account(m,rows,clock,policy,'stress',extra=10.))
        candidates,sides,risk,rating=m.trend(policy)
        stripped=simulate(b,candidates,sides,m.x.vol*np.sqrt(policy.horizon),rating,policy,start,b.size,m.costs)
        curves['no_network'].append(account(m,stripped,clock,policy))
        # Delay each candidate by one hour without peeking at that hour's move.
        delay=candidates[candidates<b.size-1]+1
        delay=delay[b.ts[delay]-b.ts[delay-1]==1]
        late=simulate(b,delay,np.roll(sides,1),np.roll(risk,1),np.roll(rating,1),policy,start,b.size,m.costs)
        curves['one_hour_later'].append(account(m,late,clock,policy))
        for i,p in enumerate(grid()):
            neighbors[i]+=summarize(m.run(p,start),'stress')['net_pct']/len(selected)
        stats['time_exit']=sum(x['reason']=='TIME' for x in rows)
        stats['ambiguous']=sum(x['reason']=='BOTH_SL' for x in rows)
        stats['gaps']=sum(x['reason'].startswith('GAP_') for x in rows)
        stats['net_without_best_trade_pct']=summarize(sorted(rows,key=lambda x:x['net'])[:-1])['net_pct']
    for key,pieces in curves.items():
        arr=np.mean(pieces,axis=0)
        result['portfolio'][key]=statistics(arr,clock)
    result['scenarios']=[dict(**vars(p),stress_pct=float(z)) for p,z in zip(grid(),neighbors)]
    result['trades']=sum(result['markets'][s]['net']['trades'] for s in selected)
    write_json(out/'audit.json',result)
    balance=np.mean(curves['net'],axis=0)[0]
    stress=np.mean(curves['stress'],axis=0)[0]
    dates=clock.astype('datetime64[h]').astype('datetime64[D]')
    dates_end=np.flatnonzero(np.r_[dates[1:]!=dates[:-1],True])
    ledger(out/'daily.csv',[dict(date=str(dates[i]),equity=balance[i]*10000,stress=stress[i]*10000,
                                    **{s:curves['net'][j][0,i]*10000 for j,s in enumerate(selected)}) for i in dates_end])
    print(json.dumps(result['portfolio'],indent=2))
    print('Stress return for each neighbour, %:',np.round(neighbors,3))
    return result


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('history',type=Path)
    cli.add_argument('weights',type=Path)
    cli.add_argument('plan',type=Path)
    cli.add_argument('out',type=Path)
    args=cli.parse_args()
    audit(args.history,args.weights,args.plan,args.out)
