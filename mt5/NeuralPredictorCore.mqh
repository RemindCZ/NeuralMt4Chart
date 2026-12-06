// NeuralMt4Chart - remind.cz
// Inference only. Array layout follows the saved CPU or CUDA model exactly.
double NNClamp(double x,double lo,double hi) { return MathMax(lo,MathMin(hi,x)); }
double NNSigmoid(double x) { if(x>=0) return 1.0/(1.0+MathExp(-x)); double e=MathExp(x); return e/(1.0+e); }
double NNTanh(double x) { return 2.0*NNSigmoid(2.0*x)-1.0; }
double NNActivate(double x,int a) {
   if(a==0) return NNTanh(x);
   if(a==1) return NNSigmoid(x);
   if(a==2) return MathMax(0.0,x);
   if(a==4 && x<0) return 0.01*x;
   return x;
}
double NNAffine(int l,int gate,int n,const double &features[],const double &prev[],const double &reset[],bool candidate) {
   int h=NNWidth[l], w=NNInput[l], r=(NNKind[l]==0?0:h), b=NNBase[l];
   double v;
   if(NNGPU) {
      int gates=(NNKind[l]==2?2:(NNKind[l]==3?4:1));
      int row=b+(gate*h+n)*(w+r);
      v=NNWeights[b+gates*h*(w+r)+gate*h+n];
      for(int k=0;k<w;k++) v+=NNWeights[row+r+k]*features[k];
      for(int k=0;k<r;k++) v+=NNWeights[row+k]*prev[k];
   } else {
      b+=gate*h*(w+r+1); v=NNWeights[b+h*(w+r)+n];
      for(int k=0;k<w;k++) v+=NNWeights[b+n*w+k]*features[k];
      for(int k=0;k<r;k++) v+=NNWeights[b+h*w+n*h+k]*prev[k]*(candidate?reset[k]:1.0);
   }
   return v;
}
double NNPredict(const double &x[]) {
   double seq[],next[],features[],prev[],state[],cell[],z[],reset[];
   ArrayCopy(seq,x); int steps=(NNFlat?1:NNWindow);
   for(int l=0;l<NNLayers;l++) {
      int h=NNWidth[l],w=NNInput[l],kind=NNKind[l];
      ArrayResize(next,steps*h); ArrayResize(features,w);
      ArrayResize(prev,h); ArrayInitialize(prev,0.0);
      ArrayResize(cell,h); ArrayInitialize(cell,0.0);
      ArrayResize(state,h); ArrayResize(z,h); ArrayResize(reset,h);
      for(int t=0;t<steps;t++) {
         for(int k=0;k<w;k++) features[k]=seq[t*w+k];
         if(kind==2) for(int n=0;n<h;n++) {
            z[n]=NNSigmoid(NNAffine(l,0,n,features,prev,reset,false));
            reset[n]=NNSigmoid(NNAffine(l,1,n,features,prev,reset,false));
         }
         for(int n=0;n<h;n++) {
            if(kind<2) state[n]=NNActivate(NNAffine(l,0,n,features,prev,reset,false),NNAct[l]);
            if(kind==2) {
               double v;
               if(NNGPU) {
                  int b=NNBase[l]+2*h*(w+h+1);
                  double a=NNWeights[b+h*w+h*h+n],c=NNWeights[b+h*w+h*h+h+n];
                  for(int k=0;k<w;k++) a+=NNWeights[b+n*w+k]*features[k];
                  for(int k=0;k<h;k++) c+=NNWeights[b+h*w+n*h+k]*prev[k];
                  v=NNTanh(a+reset[n]*c);
                  state[n]=(1-z[n])*prev[n]+z[n]*v;
               } else {
                  v=NNTanh(NNAffine(l,2,n,features,prev,reset,true));
                  state[n]=z[n]*prev[n]+(1-z[n])*v;
               }
            }
            if(kind==3) {
               int gi=(NNGPU?1:0),gf=(NNGPU?0:1),go=(NNGPU?3:2),gg=(NNGPU?2:3);
               double ig=NNSigmoid(NNAffine(l,gi,n,features,prev,reset,false));
               double fg=NNSigmoid(NNAffine(l,gf,n,features,prev,reset,false));
               double og=NNSigmoid(NNAffine(l,go,n,features,prev,reset,false));
               double cg=NNTanh(NNAffine(l,gg,n,features,prev,reset,false));
               cell[n]=fg*cell[n]+ig*cg; state[n]=og*NNTanh(cell[n]);
            }
         }
         for(int n=0;n<h;n++) { next[t*h+n]=state[n]; prev[n]=state[n]; }
      }
      ArrayCopy(seq,next);
      ArrayResize(seq,steps*h);
   }
   int h=NNWidth[NNLayers-1]; double result=NNWeights[NNOutput+h];
   for(int n=0;n<h;n++) result+=NNWeights[NNOutput+n]*seq[(steps-1)*h+n];
   return result;
}

// Weighted Fourier-PatternStat extraction. Age zero is the last KNOWN candle.
double FTAnchor=0.0,FTScale=1.0,FTOffset=0.0,FTRMSE=0.0,FTDominant=0.0;
double FTFrequency[],FTCosine[],FTSine[],FTFuture[];
double NNFTValue(double age) {
   double value=FTOffset;
   for(int j=0;j<ArraySize(FTFrequency);j++) value+=FTCosine[j]*MathCos(FTFrequency[j]*age)+FTSine[j]*MathSin(FTFrequency[j]*age);
   return FTAnchor+FTScale*value;
}
void NNFTSegment(double age,double step,int count,double &values[]) {
   ArrayResize(values,count); ArrayInitialize(values,FTOffset);
   for(int j=0;j<ArraySize(FTFrequency);j++) {
      double c=MathCos(FTFrequency[j]*age),s=MathSin(FTFrequency[j]*age);
      double cw=MathCos(FTFrequency[j]*step),sw=MathSin(FTFrequency[j]*step);
      for(int i=0;i<count;i++) {
         values[i]+=FTCosine[j]*c+FTSine[j]*s;
         double nc=c*cw-s*sw; s=s*cw+c*sw; c=nc;
      }
   }
   for(int i=0;i<count;i++) values[i]=FTAnchor+FTScale*values[i];
}
void NNFTTrigFit(const double &x[],const double &base[],const double &w[],double frequency,double &m,double &a,double &b) {
   double sc=0,ss=0,scc=0,sss=0,scs=0,sx=0,sxc=0,sxs=0,total=0,c=1,s=0,cw=MathCos(frequency),sw=MathSin(frequency);
   for(int i=0;i<ArraySize(x);i++) {
      double dx=x[i]-base[i],wi=w[i];
      sc+=wi*c; ss+=wi*s; scc+=wi*c*c; sss+=wi*s*s; scs+=wi*c*s;
      sx+=wi*dx; sxc+=wi*dx*c; sxs+=wi*dx*s; total+=wi;
      double nc=c*cw-s*sw; s=s*cw+c*sw; c=nc;
   }
   sc/=total; ss/=total; scc/=total; sss/=total; scs/=total; sx/=total; sxc/=total; sxs/=total;
   double cc=scc-sc*sc,s2=sss-ss*ss,cs=scs-sc*ss,dc=sxc-sx*sc,ds=sxs-sx*ss,det=cc*s2-cs*cs;
   if(MathAbs(det)<=1e-14) { m=sx; a=0; b=0; return; }
   a=(dc*s2-ds*cs)/det; b=(ds*cc-dc*cs)/det; m=sx-a*sc-b*ss;
}
void NNFTPrepare(int origin,const double &open[],const double &high[],const double &low[],const double &close[]) {
   int n=NNFTHistory; double x[],base[],w[],z[];
   ArrayResize(x,n); ArrayResize(base,n); ArrayResize(w,n); ArrayResize(z,n);
   ArrayResize(FTFrequency,0); ArrayResize(FTCosine,0); ArrayResize(FTSine,0);
   FTAnchor=(open[origin]+high[origin]+low[origin]+close[origin])/4.0;
   FTScale=0; FTOffset=0; FTRMSE=0; FTDominant=0;
   for(int i=0;i<14;i++) {
      int j=origin-i; double prev=close[(int)MathMax(0,j-1)];
      FTScale+=MathMax(high[j]-low[j],MathMax(MathAbs(high[j]-prev),MathAbs(low[j]-prev)))/14.0;
   }
   FTScale=MathMax(FTScale,MathMax(1e-12,MathAbs(FTAnchor)*1e-8)); double total=0;
   for(int i=0;i<n;i++) {
      int j=origin-i; x[i]=((open[j]+high[j]+low[j]+close[j])/4.0-FTAnchor)/FTScale;
      FTOffset+=x[i]/n; double t=(double)i/(n-1); w[i]=1;
      if(NNFTWeight==1) w[i]=MathExp(-MathLog(2.0)*i/NNFTHalfLife);
      if(NNFTWeight==2) w[i]=0.5*(1-MathCos(6.2831853071795864769*t));
      if(NNFTWeight==3) w[i]=0.54-0.46*MathCos(6.2831853071795864769*t);
      if(NNFTWeight==4) w[i]=1-0.75*t;
      total+=w[i];
   }
   for(int i=0;i<n;i++) { w[i]*=n/total; base[i]=FTOffset; }
   int used=0; double bestAmp=0;
   for(int j=0;j<(int)MathMin(NNFTHarmonics,n/3);j++) {
      double alpha=0,beta=2; z[0]=(x[0]-base[0])*w[0];
      for(int iter=1;iter<=NNFTIterations;iter++) {
         if(MathAbs(alpha-beta)<=1e-6) break;
         alpha=beta; z[1]=(x[1]-base[1])*w[1]+alpha*z[0];
         double num=w[0]*z[0]*z[1],den=w[0]*z[0]*z[0];
         for(int i=2;i<n;i++) {
            z[i]=(x[i]-base[i])*w[i]+alpha*z[i-1]-z[i-2];
            num+=w[i-1]*z[i-1]*(z[i]+z[i-2]); den+=w[i-1]*z[i-1]*z[i-1];
         }
         if(den<=1e-24 || !MathIsValidNumber(num) || !MathIsValidNumber(den)) break;
         beta=NNClamp(num/den,-1.999999,1.999999);
      }
      double frequency=MathArccos(NNClamp(beta/2,-0.9999995,0.9999995)),m,a,b;
      NNFTTrigFit(x,base,w,frequency,m,a,b); double amp=MathSqrt(a*a+b*b);
      if(!MathIsValidNumber(amp) || !MathIsValidNumber(m) || amp<1e-7) break;
      ArrayResize(FTFrequency,used+1); ArrayResize(FTCosine,used+1); ArrayResize(FTSine,used+1);
      FTFrequency[used]=frequency; FTCosine[used]=a; FTSine[used]=b; FTOffset+=m; used++;
      if(amp>bestAmp) { bestAmp=amp; FTDominant=frequency; }
      double c=1,s=0,cw=MathCos(frequency),sw=MathSin(frequency);
      for(int i=0;i<n;i++) { base[i]+=m+a*c+b*s; double nc=c*cw-s*sw; s=s*cw+c*sw; c=nc; }
   }
   for(int i=0;i<n;i++) FTRMSE+=w[i]*(x[i]-base[i])*(x[i]-base[i])/n;
   FTRMSE=MathSqrt(FTRMSE); NNFTSegment(0,-1,NNHorizon+1,FTFuture);
}

// Bounds use the input window only, with ten percent padding on each side.
void NNWindowBounds(int origin,const double &high[],const double &low[],const double &close[],double &lo,double &span) {
   int first=origin-NNWindow+1; lo=low[first]; double hi=high[first];
   for(int i=first;i<=origin;i++) { lo=MathMin(lo,low[i]); hi=MathMax(hi,high[i]); }
   double range=MathMax(hi-lo,MathMax(1e-12,close[origin]*1e-6));
   lo-=0.1*range; span=hi+0.1*range-lo;
}
void NNBuildFeatures(int origin,const double &open[],const double &high[],const double &low[],const double &close[],
   const double &volume[],const double &clockMinutes[],const double &weekdays[],double &x[]) {
   ArrayResize(x,NNWindow*NNFeatureCount);
   double lo=0.0,span=1.0,volScale=1.0;
   if(NNInputMode!=0) {
      NNWindowBounds(origin,high,low,close,lo,span);
      for(int i=origin-NNWindow+1;i<=origin;i++) volScale=MathMax(volScale,MathLog(1.0+volume[i]));
   }
   double ftPast[];
   if(NNInputMode==2) { NNFTPrepare(origin,open,high,low,close); NNFTSegment(NNWindow-1,-1,NNWindow,ftPast); }
   for(int k=0;k<NNWindow;k++) {
      int i=origin-NNWindow+1+k,b=k*NNFeatureCount;
      if(NNInputMode!=0) {
         x[b]=(open[i]-lo)/span; x[b+1]=(high[i]-lo)/span;
         x[b+2]=(low[i]-lo)/span; x[b+3]=(close[i]-lo)/span;
         double ha=6.2831853071795864769*clockMinutes[i]/1440.0;
         double da=6.2831853071795864769*weekdays[i]/7.0;
         x[b+4]=MathSin(ha); x[b+5]=MathCos(ha); x[b+6]=MathSin(da); x[b+7]=MathCos(da);
         x[b+8]=MathLog(1.0+volume[i])/volScale;
         if(NNInputMode==2) {
            double actual=(open[i]+high[i]+low[i]+close[i])/4.0,p=(double)k*NNHorizon/(NNWindow-1);
            int at=(int)MathFloor(p),next=(int)MathMin(NNHorizon,at+1); double fraction=p-at;
            x[b+9]=NNClamp((ftPast[k]-lo)/span,-8.0,8.0);
            x[b+10]=NNClamp((actual-ftPast[k])/FTScale,-8.0,8.0);
            x[b+11]=NNClamp((FTFuture[at]*(1-fraction)+FTFuture[next]*fraction-FTAnchor)/FTScale,-8.0,8.0);
            x[b+12]=NNClamp((FTFuture[next]-FTFuture[(int)MathMax(0,next-1)])/FTScale,-8.0,8.0);
            x[b+13]=NNClamp(FTRMSE,0.0,8.0); x[b+14]=(double)ArraySize(FTFrequency)/NNFTHarmonics;
            x[b+15]=FTDominant/3.14159265358979323846;
         }
      } else {
         double p=close[i-1];
         x[b]=NNClamp(MathLog(close[i]/p)/NNPriceScale,-8.0,8.0);
         x[b+1]=NNClamp((close[i]-open[i])/p/NNPriceScale,-8.0,8.0);
         x[b+2]=NNClamp((high[i]-low[i])/p/NNPriceScale,-8.0,8.0);
         x[b+3]=NNClamp(MathLog((volume[i]+1)/(volume[i-1]+1))/NNVolumeScale,-8.0,8.0);
         x[b+4]=NNClamp((close[i]-low[i])/MathMax(1e-12,high[i]-low[i])-0.5,-8.0,8.0);
      }
   }
}
double NNOutputReturn(int origin,const double &high[],const double &low[],const double &close[],double output) {
   if(NNInputMode==0) return output*NNPriceScale;
   if(NNInputMode==2) return MathLog(MathMax(1e-12,FTFuture[NNHorizon])/close[origin]);
   double lo,span; NNWindowBounds(origin,high,low,close,lo,span);
   return MathLog(MathMax(lo+output*span,close[origin]*1e-12)/close[origin]);
}

// Price path is log-linear between the observed close and the NN horizon target.
// MA is calculated on this path and real historical closes; no future quote is read.
void NNProject(const double &close[],int origin,int horizon,int period,int mode,double logret,double &curve[],double knownMA=0.0) {
   double sum=0.0,ema=0.0,alpha=2.0/(period+1),prices[];
   ArrayResize(prices,horizon+1); ArrayResize(curve,horizon+1);
   prices[0]=close[origin]; curve[0]=prices[0];
   if(NNInputMode==2 && mode==0) curve[0]=FTFuture[0];
   if(mode==1) {
      for(int i=origin-period+1;i<=origin;i++) sum+=close[i];
      curve[0]=sum/period;
   }
   if(mode==2 && knownMA>0) curve[0]=knownMA;
   if(mode==2 && knownMA<=0) {
      for(int i=0;i<=origin;i++) {
         sum+=close[i]; if(i>=period) sum-=close[i-period];
         if(i==period-1) ema=sum/period;
         else if(i>=period) ema=alpha*close[i]+(1-alpha)*ema;
      }
      curve[0]=ema;
   }
   for(int i=1;i<=horizon;i++) {
      prices[i]=prices[0]*MathExp(NNClamp(logret,-20.0,20.0)*i/horizon);
      if(NNInputMode==2) prices[i]=FTFuture[i];
      if(mode==0) curve[i]=prices[i];
      if(mode==2) curve[i]=alpha*prices[i]+(1-alpha)*curve[i-1];
      if(mode==1) { sum+=prices[i]; sum-=(i<=period?close[origin+i-period]:prices[i-period]); curve[i]=sum/period; }
   }
}
double NNCurveValue(const double &v[],int interval,double t) {
   int last=ArraySize(v)-1; double d=v[interval+1]-v[interval],m0=d,m1=d;
   if(interval>0) { double p=v[interval]-v[interval-1]; m0=(p*d<=0?0:2*p*d/(p+d)); }
   if(interval+1<last) { double n=v[interval+2]-v[interval+1]; m1=(n*d<=0?0:2*n*d/(n+d)); }
   double t2=t*t,t3=t2*t;
   return (2*t3-3*t2+1)*v[interval]+(t3-2*t2+t)*m0+(-2*t3+3*t2)*v[interval+1]+(t3-t2)*m1;
}
double NNProjectedValue(const double &v[],int mode,int interval,double t) {
   if(NNInputMode==2 && mode==0) return NNFTValue(-interval-t);
   return NNCurveValue(v,interval,t);
}
