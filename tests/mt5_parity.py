"""Compile the exported MQL inference body as C++ and compare Pascal fixtures.

Usage: python tests/mt5_parity.py bin/<test-build>/test-data build/mt5-parity
Requires CMake and a C++ compiler. Only array syntax/API adapters are substituted;
the inference, gate equations, indexing and MA interpolation body are unchanged.
Compile the full .mq5 separately with MetaEditor to verify the MQL integration.
"""
from pathlib import Path
import csv
import re
import subprocess
import sys

fixtures, output = map(lambda s: Path(s).resolve(), sys.argv[1:3])
output.mkdir(parents=True, exist_ok=True)
header = r'''
#include <vector>
#include <algorithm>
#include <cmath>
#include <iostream>
#include <stdexcept>
double MathMax(double a,double b){return std::max(a,b);}
double MathMin(double a,double b){return std::min(a,b);}
double MathExp(double a){return std::exp(a);}
double MathLog(double a){return std::log(a);}
double MathSin(double a){return std::sin(a);}
double MathCos(double a){return std::cos(a);}
double MathArccos(double a){return std::acos(a);}
double MathSqrt(double a){return std::sqrt(a);}
double MathAbs(double a){return std::abs(a);}
double MathFloor(double a){return std::floor(a);}
bool MathIsValidNumber(double a){return std::isfinite(a);}
template<class T> void ArrayResize(std::vector<T>&a,int n){a.resize(n);}
template<class T> void ArrayInitialize(std::vector<T>&a,T v){std::fill(a.begin(),a.end(),v);}
template<class T> void ArrayCopy(std::vector<T>&a,const std::vector<T>&b){a=b;}
template<class T> int ArraySize(const std::vector<T>&a){return (int)a.size();}
int checks=0;
'''
parts, calls = [header], []
bars_path = fixtures/'feature-bars.csv'
if bars_path.exists():
    with bars_path.open(encoding='utf-8-sig') as f:
        bars = list(csv.reader(f, delimiter=';'))
    for column, name in enumerate(('rawOpen','rawHigh','rawLow','rawClose','rawVolume','rawMinutes','rawDays')):
        parts.append('std::vector<double> '+name+'={'+','.join(row[column] for row in bars)+'};\n')
for path in sorted(fixtures.glob('portable-*.mqh')):
    number = path.stem.split('-')[1]
    source = path.read_text(encoding='utf-8-sig')
    macros = re.findall(r'^#define (\w+)', source, re.M)
    gpu = '#define NNGPU true' in source
    source = re.sub(r'const double &(\w+)\[\]', r'const std::vector<double> &\1', source)
    source = re.sub(r'double &(\w+)\[\]', r'std::vector<double> &\1', source)
    source = re.sub(r'\b(int|double) ((?:\w+\[\](?:=\{[^}]*\})?,?\s*)+);',
                    lambda m: 'std::vector<'+m[1]+'> '+m[2].replace('[]','')+';', source)
    # NNWeights is the only multi-line initialized array.
    source = source.replace('double NNWeights[]={','std::vector<double> NNWeights={')
    source = source.replace('double NPWeights[]={','std::vector<double> NPWeights={')
    source = source.replace(',prices[];', '; std::vector<double> prices;')
    body = [f'namespace case{number} {{\n', source, '\nvoid test(){ double error=0;\n']
    with path.with_suffix('.csv').open(encoding='utf-8-sig') as f:
        rows = list(csv.reader(f, delimiter=';'))
    decoded_path = path.with_suffix('.decoded.csv')
    decoded = []
    if decoded_path.exists():
        if not bars_path.exists(): raise SystemExit('Missing raw feature fixture')
        with decoded_path.open(encoding='utf-8-sig') as f:
            decoded = list(csv.reader(f, delimiter=';'))
        if len(decoded) != len(rows): raise SystemExit('Decoded fixture count mismatch')
    for index, row in enumerate(rows):
        expected, *inputs = row
        body.append('{ std::vector<double> x={' + ','.join(inputs) + '};')
        if decoded:
            origin, decoded_return = decoded[index]
            body.append(f' std::vector<double> actual; NNBuildFeatures({origin},rawOpen,rawHigh,rawLow,rawClose,rawVolume,rawMinutes,rawDays,actual);'
                        ' if(actual.size()!=x.size()) throw std::runtime_error("Input width mismatch");'
                        ' for(size_t i=0;i<x.size();++i) if(std::abs(x[i]-actual[i])>1e-10) throw std::runtime_error("Window feature mismatch"); ++checks;'
                        f' if(std::abs(NNOutputReturn({origin},rawHigh,rawLow,rawClose,{expected})-({decoded_return}))>1e-10)'
                        ' throw std::runtime_error("Window target decode mismatch"); ++checks;')
        body.append(f' double value=NNPredict(x); if(!std::isfinite(value)) throw std::runtime_error("Non-finite prediction");'
                    f' error=std::max(error,std::abs(value-({expected}))); ++checks; }}\n')
    tolerance = '1e-5' if gpu else '1e-11'
    body.append(f' std::cout << "portable-{number} max error=" << error << "\\n";'
                f' if(error>{tolerance}) throw std::runtime_error("MT5 parity case {number}");\n')
    if '#define NNInputMode 2' not in source:
        body.append('std::vector<double> close={1,2,3,4,5,6,7,8},curve;'
                    'NNProject(close,7,12,3,1,0,curve);'
                    'if(std::abs(curve[1]-23.0/3)>1e-12 || curve[12]!=8) throw std::runtime_error("SMA projection"); ++checks;\n')
    curve_path = path.with_suffix('.curve.csv')
    if curve_path.exists():
        with curve_path.open(encoding='utf-8-sig') as f:
            for origin, mode, *values in csv.reader(f, delimiter=';'):
                body.append('{ std::vector<double> x,curve,expected={' + ','.join(values) + '};'
                            f' NNBuildFeatures({origin},rawOpen,rawHigh,rawLow,rawClose,rawVolume,rawMinutes,rawDays,x);'
                            f' NNProject(rawClose,{origin},NNHorizon,20,{mode},0,curve);'
                            ' for(int j=0;j<(int)expected.size();j++) {'
                            ' int interval=std::min(j/8,NNHorizon-1); double t=(j-interval*8)/8.0;'
                            f' if(std::abs(NNProjectedValue(curve,{mode},interval,t)-expected[j])>1e-9)'
                            ' throw std::runtime_error("FT/MA curve mismatch"); ++checks; } }\n')
    policy_path = path.with_suffix('.policy.csv')
    if policy_path.exists():
        with policy_path.open(encoding='utf-8-sig') as f:
            for origin, quality, action, score, *values in csv.reader(f, delimiter=';'):
                features, predictions = values[:24], values[24:]
                if len(features)!=24 or len(predictions)!=18: raise SystemExit('Policy fixture width mismatch')
                body.append('{ std::vector<double> qx,x,y,expected={' + ','.join(features) + '},expectedY={' + ','.join(predictions) + '};'
                            f' NNBuildFeatures({origin},rawOpen,rawHigh,rawLow,rawClose,rawVolume,rawMinutes,rawDays,qx);'
                            f' NPBuildFeatures({origin},rawOpen,rawHigh,rawLow,rawClose,rawVolume,rawMinutes,rawDays,{quality},x);'
                            ' for(int j=0;j<24;j++) { if(std::abs(x[j]-expected[j])>1e-9) throw std::runtime_error("Policy input mismatch"); ++checks; }'
                            ' NPPredict(x,y); for(int j=0;j<18;j++) { if(std::abs(y[j]-expectedY[j])>1e-10) throw std::runtime_error("Policy output mismatch"); ++checks; }'
                            ' double score; int action=NPChoose(x,score);'
                            f' if(action!={action} || std::abs(score-({score}))>1e-10) throw std::runtime_error("Policy choice mismatch"); ++checks;'
                            ' for(int j=0;j<18;j++) { if(NPTP(j)!=(1+(j%9)/3)*NPDistanceScale || NPSL(j)!=(j%3==0?0.75:(j%3==1?1.0:1.5))*NPDistanceScale)'
                            ' throw std::runtime_error("Policy barriers mismatch"); ++checks; } }\n')
    body.append('}\n}\n' + '\n'.join('#undef '+m for m in macros) + '\n')
    parts.append(''.join(body))
    calls.append(f'case{number}::test();')
if not calls:
    raise SystemExit('No exported fixtures; run core_tests first.')
parts.append('int main(){try{'+''.join(calls)+'std::cout<<"PASS: "<<checks<<" portable checks\\n";return 0;}'
             'catch(const std::exception&e){std::cerr<<e.what();return 1;}}')
(output/'parity.cpp').write_text(''.join(parts), encoding='utf-8')
(output/'CMakeLists.txt').write_text('cmake_minimum_required(VERSION 3.15)\nproject(parity LANGUAGES CXX)\n'
                                    'add_executable(parity parity.cpp)\ntarget_compile_features(parity PRIVATE cxx_std_17)\n'
                                    'if(MSVC)\n target_compile_options(parity PRIVATE /EHsc)\nendif()\n', encoding='utf-8')
subprocess.run(['cmake','-S',str(output),'-B',str(output/'build')], check=True)
subprocess.run(['cmake','--build',str(output/'build'),'--config','Release'], check=True)
binary = output/'build'/'Release'/'parity.exe'
if not binary.exists(): binary = output/'build'/'parity'
subprocess.run([str(binary)], check=True)
