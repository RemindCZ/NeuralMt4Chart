// NeuralMt4Chart - remind.cz / causal FT quality and TP-SL policy.
// NNBuildFeatures must prepare the Fourier fit at the same origin first.
int NPSide(double close) {
   if(FTFuture[NNHorizon]>close) return 1;
   if(FTFuture[NNHorizon]<close) return -1;
   return 0;
}
double NPTP(int action) { return (1+(action%9)/3)*NPDistanceScale; }
double NPSL(int action) {
   int n=action%3; if(n==0) return 0.75*NPDistanceScale; if(n==1) return NPDistanceScale; return 1.5*NPDistanceScale;
}
void NPBuildFeatures(int origin,const double &open[],const double &high[],const double &low[],const double &close[],
   const double &volume[],const double &minutes[],const double &days[],double quality,double &x[]) {
   ArrayResize(x,NPFeatures); ArrayInitialize(x,0.0);
   double c=close[origin],a=FTScale,mn=c,mx=c,path=0,variance=0,range=0,vol=0;
   x[0]=NNClamp(quality,0.0,1.0); x[1]=NPSide(c);
   x[2]=(FTFuture[NNHorizon]-c)/a; x[3]=(FTFuture[(int)MathMax(1,NNHorizon/2)]-c)/a;
   for(int i=1;i<=NNHorizon;i++) {
      mn=MathMin(mn,FTFuture[i]); mx=MathMax(mx,FTFuture[i]); path+=MathAbs(FTFuture[i]-FTFuture[i-1])/a;
   }
   x[4]=(mx-c)/a; x[5]=(mn-c)/a; x[6]=path/NNHorizon; x[7]=FTRMSE;
   x[8]=FTDominant/3.14159265358979323846; x[9]=(c-FTFuture[0])/a;
   x[10]=(c-open[origin])/a; x[11]=(high[origin]-low[origin])/a;
   x[12]=(c-close[origin-3])/a; x[13]=(c-close[origin-12])/a; x[14]=(c-close[origin-24])/a;
   for(int i=origin-23;i<=origin;i++) {
      double r=(close[i]-close[i-1])/a; variance+=r*r/24;
      range+=(high[i]-low[i])/a/24; vol+=MathLog(1+volume[i])/24;
   }
   x[15]=MathSqrt(variance); x[16]=range; x[17]=MathLog(1+volume[origin])-vol; x[18]=100*a/c;
   double t=minutes[origin]/1440.0; x[19]=MathSin(t*6.2831853071795864769); x[20]=MathCos(t*6.2831853071795864769);
   t=days[origin]/7.0; x[21]=MathSin(t*6.2831853071795864769); x[22]=MathCos(t*6.2831853071795864769);
   x[23]=(c-low[origin])/MathMax(1e-12,high[origin]-low[origin]);
   for(int i=0;i<NPFeatures;i++) x[i]=NNClamp(x[i],-8.0,8.0);
}
void NPPredict(const double &x[],double &y[]) {
   double h[]; ArrayResize(h,NPHidden); ArrayResize(y,NPActions);
   for(int i=0;i<NPHidden;i++) {
      int b=i*(NPFeatures+1); double s=NPWeights[b+NPFeatures];
      for(int j=0;j<NPFeatures;j++) s+=x[j]*NPWeights[b+j];
      h[i]=NNTanh(s);
   }
   for(int i=0;i<NPActions;i++) {
      int b=NPHidden*(NPFeatures+1)+i*(NPHidden+1); double s=NPWeights[b+NPHidden];
      for(int j=0;j<NPHidden;j++) s+=h[j]*NPWeights[b+j];
      y[i]=s;
   }
}
int NPChoose(const double &x[],double &expectedR) {
   double y[]; NPPredict(x,y); expectedR=0;
   if(x[0]<NPQuality || x[1]==0) return -1;
   expectedR=-1e100; int action=-1;
   for(int i=0;i<NPActions;i++) if((NPMask & (1<<i))!=0 && y[i]>expectedR) { expectedR=y[i]; action=i; }
   double penalty=0;
   if(NPCalibrated!=0) {
      if(NPCalReady==0) { expectedR=0; return -1; }
      expectedR=NPCalOffset+NPCalSlope*NNClamp(expectedR,NPCalLow,NPCalHigh);
      penalty=NPCalPenalty;
   }
   if(!MathIsValidNumber(expectedR) || expectedR-penalty<=NPMargin) return -1;
   return action;
}
double NPRiskExposure(double entry,int action) {
   if(entry<=0 || action<0) return 0;
   return MathMin(NPExposure,NPRisk/(NPSL(action)*FTScale/entry));
}
