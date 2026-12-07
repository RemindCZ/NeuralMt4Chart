"""Read OHLC history from an already connected MT5 terminal; never sends orders.

No login, account switch or account credentials are accepted. Run this only
against the terminal whose public quotes are intended as the data source.
"""
import argparse
import csv
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import sys


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--terminal', required=True)
    p.add_argument('--packages', type=Path)
    p.add_argument('--symbol', default='EURAUD')
    p.add_argument('--start', required=True)
    p.add_argument('--end', required=True)
    p.add_argument('--output', type=Path, required=True)
    a = p.parse_args()
    if a.packages:
        sys.path.insert(0, str(a.packages.resolve()))
    import MetaTrader5 as mt
    begin = datetime.fromisoformat(a.start).replace(tzinfo=timezone.utc)
    end = datetime.fromisoformat(a.end).replace(tzinfo=timezone.utc)
    if begin >= end or a.output.exists():
        raise ValueError('Invalid interval or existing destination')
    if not mt.initialize(a.terminal, timeout=15000):
        raise RuntimeError('MT5 connection failed: ' + str(mt.last_error()))
    try:
        if not mt.terminal_info().connected:
            raise RuntimeError('MT5 is disconnected')
        rows = mt.copy_rates_range(a.symbol, mt.TIMEFRAME_H1, begin, end)
        if rows is None or not len(rows):
            raise RuntimeError('History unavailable: ' + str(mt.last_error()))
        rows = [r for r in rows if int(r['time']) >= begin.timestamp() and int(r['time'])+3600 <= end.timestamp()]
        if not rows:
            raise RuntimeError('No complete hourly bars')
        a.output.parent.mkdir(exist_ok=True, parents=True)
        temp = a.output.with_suffix('.tmp')
        with temp.open('w', encoding='utf-8', newline='') as f:
            writer = csv.writer(f, delimiter='\t')
            writer.writerow(['<DATE>', '<TIME>', '<OPEN>', '<HIGH>', '<LOW>', '<CLOSE>', '<TICKVOL>', '<VOL>', '<SPREAD>'])
            for r in rows:
                t = datetime.fromtimestamp(int(r['time']), timezone.utc)
                writer.writerow([t.strftime('%Y.%m.%d'), t.strftime('%H:%M:%S'),
                                 *[format(float(r[k]), '.10g') for k in ('open', 'high', 'low', 'close')],
                                 int(r['tick_volume']), int(r['real_volume']), int(r['spread'])])
        temp.replace(a.output)
        metadata = {'symbol': a.symbol, 'timeframe': 'H1', 'rows': len(rows),
                    'first_utc': datetime.fromtimestamp(int(rows[0]['time']), timezone.utc).isoformat(),
                    'last_utc': datetime.fromtimestamp(int(rows[-1]['time']), timezone.utc).isoformat(),
                    'requested_start': begin.isoformat(), 'requested_end': end.isoformat(),
                    'sha256': hashlib.sha256(a.output.read_bytes()).hexdigest(),
                    'origin': 'MT5 copy_rates_range; completed bars; tick volume; no account data'}
        a.output.with_suffix('.json').write_text(json.dumps(metadata, indent=2), encoding='utf-8')
        print(json.dumps(metadata, indent=2), flush=True)
    finally:
        mt.shutdown()


if __name__ == '__main__':
    main()
