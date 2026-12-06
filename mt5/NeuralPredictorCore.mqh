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
   if(NNInputMode==1) {
      NNWindowBounds(origin,high,low,close,lo,span);
      for(int i=origin-NNWindow+1;i<=origin;i++) volScale=MathMax(volScale,MathLog(1.0+volume[i]));
   }
   for(int k=0;k<NNWindow;k++) {
      int i=origin-NNWindow+1+k,b=k*NNFeatureCount;
      if(NNInputMode==1) {
         x[b]=(open[i]-lo)/span; x[b+1]=(high[i]-lo)/span;
         x[b+2]=(low[i]-lo)/span; x[b+3]=(close[i]-lo)/span;
         double ha=6.2831853071795864769*clockMinutes[i]/1440.0;
         double da=6.2831853071795864769*weekdays[i]/7.0;
         x[b+4]=MathSin(ha); x[b+5]=MathCos(ha); x[b+6]=MathSin(da); x[b+7]=MathCos(da);
         x[b+8]=MathLog(1.0+volume[i])/volScale;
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
   double lo,span; NNWindowBounds(origin,high,low,close,lo,span);
   return MathLog(MathMax(lo+output*span,close[origin]*1e-12)/close[origin]);
}

// Price path is log-linear between the observed close and the NN horizon target.
// MA is calculated on this path and real historical closes; no future quote is read.
void NNProject(const double &close[],int origin,int horizon,int period,int mode,double logret,double &curve[],double knownMA=0.0) {
   double sum=0.0,ema=0.0,alpha=2.0/(period+1),prices[];
   ArrayResize(prices,horizon+1); ArrayResize(curve,horizon+1);
   prices[0]=close[origin]; curve[0]=prices[0];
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
