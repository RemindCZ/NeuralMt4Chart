"""Plot daily close equity from the RFNN Trend hourly audit."""
from pathlib import Path
import argparse
import json
from datetime import datetime
import csv
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.ticker import FuncFormatter
from matplotlib.lines import Line2D


def pct(v):
    return f'{v:+.2f} %'.replace('.',',').replace('-','−')


def plot(folder):
    with (folder/'daily.csv').open() as f:
        rows=list(csv.DictReader(f))
    metrics=json.loads((folder/'audit.json').read_text())
    p=metrics['portfolio']
    x=[datetime.fromisoformat(r['date']) for r in rows]
    ink,dim,base,grid='#edf3f7','#a1b4c6','#101924','#293746'
    green,gold,blue,red='#58d8ba','#f7be64','#8dc5fb','#fb938a'
    plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'text.color':ink,
        'xtick.color':dim,'ytick.color':dim,'axes.facecolor':base,'axes.spines.top':False,
        'axes.spines.bottom':False,'axes.spines.left':False,'axes.spines.right':False})
    fig=plt.figure(figsize=(14,8),dpi=120,facecolor=base)
    fig.text(.055,.939,'RFNN  /  TREND H1      •      REMIND.CZ',fontsize=11,color=green,weight='bold')
    fig.text(.945,.939,'SIMULACE     /     1. 1. 2024 – 29. 12. 2026',ha='right',color=dim)
    fig.text(.055,.872,'Vývoj kapitálu po započtení nákladů',fontsize=23,weight='bold')
    fig.text(.055,.830,'Na začátku připadá polovina kapitálu na každý trh. Výsledek portfolia se do zisku vrátil v roce 2026.',color=dim,fontsize=12)
    def panel(y,height,ticks):
        a=fig.add_axes([.09,y,.738,height])
        a.set_xlim(x[0],x[-1])
        a.set_yticks(ticks)
        a.yaxis.set_major_formatter(FuncFormatter(lambda u,_: f'{u:g} %'.replace('-','−')))
        a.tick_params(axis='both',length=0,pad=10)
        a.grid(axis='y',color=grid,linewidth=.7)
        a.axhline(0,color='#687b8f',lw=.8)
        a.set_xticks([])
        for year in [2025,2026]:
            a.axvline(datetime(year,1,1),color=grid,lw=1)
        return a
    def series(a,field,label,color,width,dash='-'):
        z=np.array([float(r[field])/100-100 for r in rows])
        a.plot(x,z,linewidth=width,color=color,ls=dash)
        a.scatter(x[-1],z[-1],s=22,color=color,clip_on=False,zorder=3)
        a.annotate(label+'   '+pct(z[-1]),(x[-1],z[-1]),xytext=(12,0),
                   textcoords='offset points',va='center',color=color,fontsize=10,weight='bold')
    top=panel(.493,.28,[-2,-1,0,1,2])
    series(top,'stress','Zátěž',gold,1.3,'--')
    series(top,'equity','Základ',green,1.8)
    top.set_ylim(-2.05,2.1)
    for k,(year,v) in enumerate(p['net']['years'].items()):
        mid=.09+.738*(k+.5)/3
        fig.text(mid,.447,year+'    '+pct(v),ha='center',weight='bold',color=green if v>0 else red,fontsize=11)
    fig.add_artist(Line2D([.055,.945],[.412,.412],color=grid,lw=1))
    fig.text(.055,.364,'Jednotlivé trhy',weight='bold',fontsize=15)
    fig.text(.945,.364,'Každá křivka je přepočtena na vlastní počáteční kapitál.',color=dim,ha='right')
    bottom=panel(.135,.194,[-3,0,3,6])
    series(bottom,'BTCUSD','BTCUSD',blue,1.35)
    series(bottom,'USDJPY','USDJPY',red,1.35)
    bottom.set_ylim(-3.6,6.6)
    bottom.set_xticks([datetime(y,m,1) for y in range(2024,2027) for m in (1,7)],
                      [f'{name} {y}' for y in range(2024,2027) for name in ('leden','červenec')])
    fig.text(.055,.034,f"Denní závěry  /  {metrics['trades']} obchodů  /  Největší pokles z hodinových závěrů {pct(-p['net']['close_dd_pct'])}",color=dim)
    fig.text(.945,.034,'Zdroj dat   MT5 H1   •   Spread a financování jsou modelované.',color=dim,ha='right')
    fig.savefig(folder/'equity.png')
    plt.close(fig)


if __name__=='__main__':
    args=argparse.ArgumentParser(description=__doc__)
    args.add_argument('results',type=Path)
    plot(args.parse_args().results)
