"""Run the actual MQL decision functions via C++ and the same CUDA DLL as MT5."""
import argparse
import ctypes as C
import json
from pathlib import Path
import re
import subprocess
import sys
import numpy as np

ROOT=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(ROOT/'tools'),str(ROOT/'external'/'MQL5GPULibrary_LSTM'/'python')]
from rfnn_markets import Market,Trend
from mql5gpu import Library, Model

ADAPTER=r'''
#include <algorithm>
#include <vector>
#include <cmath>
using std::abs;
#define MathMax std::max
#define MathMin std::min
#define MathSqrt std::sqrt
#define MathAbs std::abs
#define MathExp std::exp
#define MathLog std::log
#define MathCos std::cos
int ArrayResize(std::vector<double>& x,int n){x.resize(n);return n;}
'''
BRIDGE=r'''
extern "C" __declspec(dllexport) void build(int n,double *c,double *o,int *hours,int *cont,
    double *features,double *score,int *side) {
    RTSetup(); RTReserve(n);
    for(int i=0;i<n;++i) {
        RTAppend(i,c[i]);
        if(i<RT_WARMUP) continue;
        side[i]=RTDirection(i,hours[i],cont[i]!=0,o[i],c[i-1],score[i]);
        RTFeatures(i,features+RT_FEATURES*i);
    }
}
extern "C" __declspec(dllexport) void replay(int n,int first,double *o,double *h,double *l,
    int *side,double *adj,double *results) {
    RTTrade trade{};
    for(int i=first;i<n;i++) {
        if(!trade.side && side[i]) RTEnter(trade,i,side[i],o[i],RTDistance(i,adj[i]));
        if(!trade.side) continue;
        double *p=results+i*6;
        p[0]=trade.origin==i ? trade.side : 0;
        p[1]=trade.entry; p[2]=trade.stop; p[3]=trade.take; p[4]=trade.exposure;
        double fill=0;
        if(RTExit(trade,i,o[i],h[i],l[i],fill)) {p[5]=fill;trade.side=0;}
    }
}
'''


def verify(history,work,dll):
    folder=ROOT/'mt5'/'RFNN'
    src=(folder/'RFNN_TrendCore.mqh').read_text(encoding='utf-8-sig')
    src=src.replace('double RTP[],RTSum[],RTMove[],RTFourier24[120],RTFourier48[120];',
                    'std::vector<double> RTP,RTSum,RTMove; double RTFourier24[120],RTFourier48[120];')
    src=src.replace('double &x[]','double *x')
    text=(folder/'RFNN_TrendWeights.mqh').read_text(encoding='ascii')
    state=''.join(json.loads(s) for s in re.findall(r'data\+=(".*?");',text))
    weights=folder/'RFNN_Trend.weights'
    if state.encode('ascii')!=weights.read_bytes():
        raise ValueError('Embedded state differs from frozen checkpoint')
    work.mkdir(parents=True,exist_ok=True)
    (work/'test.cpp').write_text(ADAPTER+src+BRIDGE,encoding='utf-8')
    (work/'CMakeLists.txt').write_text('cmake_minimum_required(VERSION 3.15)\nproject(rfnn LANGUAGES CXX)\n'
         'add_library(trend SHARED test.cpp)\ntarget_compile_features(trend PRIVATE cxx_std_17)\n',encoding='utf-8')
    subprocess.run(['cmake','-S',str(work),'-B',str(work/'build'),'-A','x64'],check=True)
    subprocess.run(['cmake','--build',str(work/'build'),'--config','Release'],check=True)
    core=C.CDLL(str((work/'build'/'Release'/'trend.dll').resolve()))
    core.build.argtypes=[C.c_int]+[C.c_void_p]*7
    core.replay.argtypes=[C.c_int,C.c_int]+[C.c_void_p]*6
    core.build.restype=core.replay.restype=None
    plan=json.loads((folder/'trend-results'/'plan.json').read_text())
    policy=Trend(**plan['policy'])
    lib=Library(dll)
    for symbol in plan['selected']:
        m=Market(symbol,history/f'{symbol}_H1_2017_20261230.csv',weights)
        b=m.bars
        n=b.size
        features=np.zeros((n,14))
        score=np.zeros(n)
        direction=np.zeros(n,dtype=np.int32)
        data=[np.ascontiguousarray(a) for a in (b.cl,b.op,b.hour.astype(np.int32),
              (np.diff(b.ts,prepend=0)==1).astype(np.int32),features,score,direction)]
        core.build(n,*(a.ctypes.data for a in data))
        candidates,sides,sigma,rating=m.trend(policy)
        np.testing.assert_array_equal(np.flatnonzero(direction),candidates)
        np.testing.assert_allclose(direction[candidates],sides[candidates])
        np.testing.assert_allclose(score[2424:],rating[2424:],atol=2e-8)
        np.testing.assert_allclose(features,m.x.x,atol=2e-8)
        with Model(lib) as net:
            net.load(weights)
            inferred=np.array(net.predict(features[candidates].tolist()))
        np.testing.assert_allclose(inferred,m.pred[candidates],atol=1.e-5)
        adj=np.zeros(n)
        adj[candidates]=inferred[:,3]
        first=int(np.searchsorted(b.year,2024))
        result=np.zeros((n,6))
        runner=[np.ascontiguousarray(a) for a in (b.op,b.hi,b.lo,direction,adj,result)]
        core.replay(n,first,*(a.ctypes.data for a in runner))
        tr=m.run(policy,first)
        entries=np.flatnonzero(result[:,0])
        exits=np.flatnonzero(result[:,5])
        if len(entries)!=len(tr) or len(exits)!=len(tr):
            raise ValueError('Trade count mismatch')
        for r,i,j in zip(tr,entries,exits):
            if r['entry_time']!=b.text[i] or r['exit_bar']!=b.text[j]:
                raise ValueError('Time mismatch')
            np.testing.assert_allclose(result[i,:5],[r[k] for k in ('side','entry','stop','target','exposure')],rtol=2e-6)
            np.testing.assert_allclose(result[j,5],r['fill'],rtol=2e-6)
        print(f"PASS {symbol}: {n-2424} windows, {len(candidates)} GPU signals, {len(tr)} completed trades, "
              f"max CUDA error {np.max(abs(inferred-m.pred[candidates])):.3g}")


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('history',type=Path)
    parser.add_argument('work',type=Path)
    parser.add_argument('--dll',type=Path,default=ROOT/'mt5'/'RFNN'/'MQL5GPULibrary_LSTM.dll')
    verify(**vars(parser.parse_args()))
