"""Read the two RFNN_Trend logs. Offline only, using the observed spread exactly once."""
import argparse
import csv
from datetime import datetime
import json
import math
from pathlib import Path


def summarize(path, symbol):
    result={'trades':0,'unpaired_exits':0,'open':False,'net_pct':None,'stress_pct':None}
    if not path.exists():
        return dict(result,status='no log')
    fee,add=(5,10) if symbol=='BTCUSD' else (1,3)
    balance=stress=1.
    prev=None
    last=None
    with path.open(encoding='ascii',newline='') as f:
        for i,r in enumerate(csv.DictReader(f,delimiter=';'),2):
            stamp=datetime.strptime(r['observed_server'],'%Y.%m.%d %H:%M:%S')
            bar=datetime.strptime(r['bar'],'%Y.%m.%d %H:%M')
            side=int(r['direction'])
            bid,ask,entry,stop,tp,size=[float(r[k]) for k in ('bid','ask','entry','stop','target','exposure')]
            key=(side,entry,stop,tp,size)
            if (not all(math.isfinite(x) and x>0 for x in (bid,ask,entry,stop,tp,size)) or
                    ask<bid or size>.75 or abs(side)!=1 or side*(entry-stop)<=0 or side*(tp-entry)<=0 or
                    stamp<bar or (stamp-bar).total_seconds()>=3600 or (last and stamp<last)):
                raise ValueError(f'{path.name} row {i}: invalid quote, position or timestamp')
            last=stamp
            if r['event']=='ENTRY':
                if prev:
                    raise ValueError(f'{path.name} row {i}: overlapping or duplicated paper entry')
                prev=(stamp,key,ask if side>0 else bid)
            elif r['event'] in ('SL','TP','TIME'):
                if not prev:
                    result['unpaired_exits']+=1
                    continue
                start,entry_key,first=prev
                if key!=entry_key:
                    raise ValueError(f'{path.name} row {i}: inconsistent position')
                nights=(stamp.date()-start.date()).days
                bp=side*((bid if side>0 else ask)-first)*10000/entry - fee*nights - 1
                balance*=1+size*bp/10000
                stress*=1+size*(bp-add)/10000
                result['trades']+=1
                prev=None
            else:
                raise ValueError(f'{path.name} row {i}: unexpected event')
    result['open']=prev is not None
    if result['trades']:
        result.update(net_pct=100*(balance-1),stress_pct=100*(stress-1))
    result['status']='incomplete' if result['open'] or result['unpaired_exits'] or not result['trades'] else 'paired'
    return result


def paper(folder):
    result={s:summarize(folder/f'RFNN_Trend_{s}_H1.csv',s) for s in ('USDJPY','BTCUSD')}
    if all(v['status']=='paired' for v in result.values()):
        result['equal_initial_capital']={k:sum(r[k] for r in result.values())/2 for k in ('net_pct','stress_pct')}
    return result


if __name__=='__main__':
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument('files',type=Path,help='MQL5/Files folder with both paper logs')
    print(json.dumps(paper(cli.parse_args().files),indent=2,allow_nan=False))
