"""Offline guards for timing, execution and report consistency. No terminal needed."""
import json
from pathlib import Path
import sys
from types import SimpleNamespace
import unittest
import tempfile
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'tools'))
from rfnn_euraud import Inputs, digest, predict, simulate, targets
from rfnn_markets import Trend
from rfnn_tick_audit import check_fill
from rfnn_paper import paper

FOLDER=ROOT/'mt5'/'RFNN'
WEIGHTS=FOLDER/'RFNN_Trend.weights'


class Research(unittest.TestCase):
    def test_paper_log(self):
        hdr='observed_server;bar;event;direction;entry;stop;target;exposure;model_fill;bid;ask\n'
        a='2026.01.01 10:00:02;2026.01.01 10:00;ENTRY;1;100;99;103;0.5;100;100;100.01\n'
        z='2026.01.02 04:32:18;2026.01.02 04:00;TP;1;100;99;103;0.5;103;103;103.01\n'
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)
            for s in ('USDJPY','BTCUSD'):
                f=path/f'RFNN_Trend_{s}_H1.csv'
                f.write_text(hdr+a+z)
            self.assertAlmostEqual(paper(path)['equal_initial_capital']['net_pct'],1.475)
            for rows in (a,z):
                f.write_text(hdr+rows)
                self.assertNotIn('equal_initial_capital',paper(path))
            f.write_text(hdr+a+a+z)
            with self.assertRaises(ValueError):
                paper(path)

    def test_artifacts(self):
        plan=json.loads((FOLDER/'trend-results'/'plan.json').read_text())
        audit=json.loads((FOLDER/'trend-results'/'audit.json').read_text())
        self.assertEqual(digest(WEIGHTS),plan['weights_sha256'])
        self.assertEqual(digest(FOLDER/'trend-results'/'plan.json'),audit['plan_sha256'])
        for name,key in [('rfnn_markets','program_sha256'),('rfnn_euraud','core_sha256')]:
            self.assertEqual(digest(ROOT/'tools'/(name+'.py')),plan[key])
        self.assertEqual(plan['selected'],['USDJPY','BTCUSD'])
        self.assertEqual(audit['trades'],65)
        estimate=sum(audit['markets'][s]['net']['net_pct'] for s in plan['selected'])/2
        self.assertAlmostEqual(estimate,audit['portfolio']['net']['net_pct'])
        self.assertAlmostEqual(estimate,1.49700678377,places=7)

    def test_future_changes(self):
        n=7000
        ts=np.arange(n)
        op=np.exp(.001*np.sin(ts/24))
        b=SimpleNamespace(ts=ts,hour=ts%24,size=n,op=op,cl=np.roll(op,-1),year=np.where(ts<6000,2019,2020))
        x=Inputs(b)
        row,target=targets(b,x)
        self.assertLess(max(row)+144,6000)
        b.op[6000:]*=1.6
        b.cl[5999:]*=.7
        y=Inputs(b)
        np.testing.assert_array_equal(x.x[:6000],y.x[:6000])
        np.testing.assert_array_equal(x.ready[:6000],y.ready[:6000])
        np.testing.assert_array_equal(predict(x.x[:6000],WEIGHTS),predict(y.x[:6000],WEIGHTS))
        np.testing.assert_array_equal(target,targets(b,y)[1])

    @staticmethod
    def play(op,hi,lo,side=1,horizon=3,events=(1,)):
        n=len(op)
        b=SimpleNamespace(text=list(map(str,range(n))),op=np.array(op,dtype=float),cl=np.array(op),hi=hi,lo=lo)
        return simulate(b,np.array(events),np.full(n,side),np.full(n,100.),np.zeros(n),
                        Trend(2.,horizon,1.,3.,1200),1,n,lambda b,i,j:(2.,5.))

    def test_double_touch_and_size(self):
        for d in (1,-1):
            t=self.play([100,100],[100,104],[100,96],d)[0]
            self.assertEqual(t['reason'],'BOTH_SL')
            self.assertEqual(t['fill'],100-d)
            self.assertAlmostEqual(t['net'],-.0051)
            self.assertLess(t['stress'],t['net'])

    def test_gaps_and_overlap(self):
        for price,reason,fill in [(97,'GAP_SL',97),(108,'GAP_TP',103)]:
            data=[100,100,price,104]
            t=self.play(data,data,data,events=(1,2,3))
            self.assertEqual(len(t),2)
            self.assertEqual((t[0]['reason'],t[0]['fill']),(reason,fill))
            self.assertEqual(t[1]['reason'],'OPEN')

    def test_timeout_precedes_intra_bar_extreme(self):
        t=self.play([100,100,100],[100,100,108],[100,100,94],horizon=1)[0]
        self.assertEqual((t['reason'],t['fill']),('TIME',100))

    def test_tick_only_stop_cannot_be_ignored(self):
        b=SimpleNamespace(text=['a','b'],ts=np.array([0,2]),day=np.array([0,0]),
                          op=np.array([100.,100.]),hi=np.array([100.,100.]),lo=np.array([100.,98.]))
        rec=dict(entry_time='a',exit_bar='b',reason='SL',side=1,entry=100,exposure=.5,stop=99,target=103)
        times=np.array([0,2,3600,7200,7201,7202])
        quotes=np.zeros(len(times),dtype=[('time','i8'),('time_msc','i8'),('bid','f8'),('ask','f8')])
        quotes['time']=times
        quotes['time_msc']=times*1000
        quotes['bid']=[100,100,98,100,99,98]
        quotes['ask']=quotes['bid']+.01
        api=SimpleNamespace(COPY_TICKS_ALL=0,copy_ticks_range=lambda *args:quotes)
        with self.assertRaisesRegex(ValueError,'First tick crossing'):
            check_fill(api,'BTCUSD',b,rec)
        quotes['bid'][2]=100
        quotes['ask'][2]=100.01
        result=check_fill(api,'BTCUSD',b,rec)
        self.assertEqual(result['tick_only_hours'],1)
        self.assertAlmostEqual(result['entry_fill'],100.01)
        self.assertAlmostEqual(result['exit_fill'],98)
        self.assertAlmostEqual(result['net'],-.0101)


if __name__=='__main__':
    unittest.main()
