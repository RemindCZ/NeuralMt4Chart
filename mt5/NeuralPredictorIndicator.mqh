#property strict
#property indicator_chart_window
#property indicator_buffers 2
#property indicator_plots 2
#property indicator_type1 DRAW_LINE
#property indicator_type2 DRAW_LINE
#property indicator_color1 clrSteelBlue
#property indicator_color2 clrDarkSeaGreen
#property indicator_label1 "Model / historical recalculation"
#property indicator_label2 "Moving average / observed"
#property version "1.00"
#property description "NeuralMt4Chart - remind.cz | frozen champion, tick-driven inference"
enum NNDisplay { PriceTarget=0, SMAProjection=1, EMAProjection=2 };
input NNDisplay Display=NNDefaultMode;
input int MAPeriod=NNDefaultPeriod;
input bool IncludeCurrentBar=true;
input bool UseRealVolume=false;
input int HistoryBars=300;
input string Instance="main";
input string TrainedSymbol=NNExpectedSymbol;
input ENUM_TIMEFRAMES TrainedPeriod=NNExpectedPeriod;
input bool AllowDifferentMarket=false;
double ModelBuffer[],MABuffer[];
string prefix;
datetime lastOrigin=0;
double lastPrice=0;
int OnInit() {
   if(MAPeriod<1 || MAPeriod>5000 || HistoryBars<0 || HistoryBars>100000) return INIT_PARAMETERS_INCORRECT;
   if(!AllowDifferentMarket && ((TrainedSymbol!="" && TrainedSymbol!=_Symbol) ||
      (TrainedPeriod!=PERIOD_CURRENT && TrainedPeriod!=_Period))) {
      Print("NeuralMt4Chart: choose the trained symbol/timeframe, or explicitly allow a different market. ",NNSource);
      return INIT_PARAMETERS_INCORRECT;
   }
   SetIndexBuffer(0,ModelBuffer,INDICATOR_DATA); SetIndexBuffer(1,MABuffer,INDICATOR_DATA);
   ArraySetAsSeries(ModelBuffer,false); ArraySetAsSeries(MABuffer,false);
   PlotIndexSetDouble(0,PLOT_EMPTY_VALUE,EMPTY_VALUE); PlotIndexSetDouble(1,PLOT_EMPTY_VALUE,EMPTY_VALUE);
   IndicatorSetString(INDICATOR_SHORTNAME,"NeuralMt4Chart - remind.cz / #"+IntegerToString(NNChampion));
   prefix="NNC_"+IntegerToString(ChartID())+"_"+Instance+"_";
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { ObjectsDeleteAll(0,prefix); }
void NNFeatures(int origin,const double &open[],const double &high[],const double &low[],const double &close[],const long &tickvol[],const long &volume[],double &x[]) {
   ArrayResize(x,NNWindow*5);
   for(int k=0;k<NNWindow;k++) {
      int i=origin-NNWindow+1+k; double p=close[i-1];
      x[k*5]=NNClamp(MathLog(close[i]/p)/NNPriceScale,-8.0,8.0);
      x[k*5+1]=NNClamp((close[i]-open[i])/p/NNPriceScale,-8.0,8.0);
      x[k*5+2]=NNClamp((high[i]-low[i])/p/NNPriceScale,-8.0,8.0);
      double v=(UseRealVolume?(double)volume[i]:(double)tickvol[i]);
      double pv=(UseRealVolume?(double)volume[i-1]:(double)tickvol[i-1]);
      x[k*5+3]=NNClamp(MathLog((v+1)/(pv+1))/NNVolumeScale,-8.0,8.0);
      x[k*5+4]=NNClamp((close[i]-low[i])/MathMax(1e-12,high[i]-low[i])-0.5,-8.0,8.0);
   }
}
void NNSegment(int id,datetime t0,double y0,datetime t1,double y1) {
   string name=prefix+IntegerToString(id);
   if(ObjectFind(0,name)<0) ObjectCreate(0,name,OBJ_TREND,0,t0,y0,t1,y1);
   else { ObjectMove(0,name,0,t0,y0); ObjectMove(0,name,1,t1,y1); }
   ObjectSetInteger(0,name,OBJPROP_RAY_RIGHT,false); ObjectSetInteger(0,name,OBJPROP_RAY_LEFT,false);
   ObjectSetInteger(0,name,OBJPROP_COLOR,clrGold); ObjectSetInteger(0,name,OBJPROP_WIDTH,2);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false); ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
   ObjectSetString(0,name,OBJPROP_TOOLTIP,"MA / price projection from the current model horizon target");
}
int OnCalculate(const int total,const int prev,const datetime &time[],const double &open[],const double &high[],const double &low[],const double &close[],const long &tickvol[],const long &volume[],const int &spread[]) {
   ArraySetAsSeries(time,false); ArraySetAsSeries(open,false); ArraySetAsSeries(high,false);
   ArraySetAsSeries(low,false); ArraySetAsSeries(close,false); ArraySetAsSeries(tickvol,false); ArraySetAsSeries(volume,false);
   int origin=total-1-(IncludeCurrentBar?0:1),first=NNWindow;
   if(Display!=PriceTarget) first=(int)MathMax(first,MAPeriod-1);
   if(origin<first) { ObjectsDeleteAll(0,prefix); return 0; }
   if(prev==0) { ArrayInitialize(ModelBuffer,EMPTY_VALUE); ArrayInitialize(MABuffer,EMPTY_VALUE); lastOrigin=0; }
   if(total>prev) for(int i=(int)MathMax(0,prev);i<total;i++) { ModelBuffer[i]=EMPTY_VALUE; MABuffer[i]=EMPTY_VALUE; }
   double x[],curve[];
   if(Display!=PriceTarget) {
      double alpha=2.0/(MAPeriod+1);
      int maStart=(prev==0?MAPeriod-1:(int)MathMax(MAPeriod-1,prev-1));
      for(int i=maStart;i<=origin;i++) {
         if(Display==EMAProjection && i>=MAPeriod) MABuffer[i]=alpha*close[i]+(1-alpha)*MABuffer[i-1];
         else {
            double sum=0; for(int j=i-MAPeriod+1;j<=i;j++) sum+=close[j];
            MABuffer[i]=sum/MAPeriod;
         }
      }
   }
   int start=(prev==0?(int)MathMax(first,origin-NNHorizon-HistoryBars+1):(int)MathMax(first,prev-1-NNHorizon));
   if(HistoryBars>0 && (prev==0 || total>prev)) for(int i=start;i<=origin-NNHorizon;i++) {
      NNFeatures(i,open,high,low,close,tickvol,volume,x); double r=NNPredict(x)*NNPriceScale;
      if(!MathIsValidNumber(r)) return 0;
      NNProject(close,i,NNHorizon,MAPeriod,(int)Display,r,curve,(Display==PriceTarget?0.0:MABuffer[i]));
      ModelBuffer[i+NNHorizon]=curve[NNHorizon];
   }
   // Closed-bar mode stays fixed intrabar; current-bar mode deliberately updates every tick.
   if(IncludeCurrentBar || time[origin]!=lastOrigin || close[origin]!=lastPrice || prev==0) {
      NNFeatures(origin,open,high,low,close,tickvol,volume,x); double r=NNPredict(x)*NNPriceScale;
      if(!MathIsValidNumber(r)) return 0;
      NNProject(close,origin,NNHorizon,MAPeriod,(int)Display,r,curve,(Display==PriceTarget?0.0:MABuffer[origin]));
      int seconds=PeriodSeconds(_Period),segments=NNHorizon*8;
      for(int s=0;s<segments;s++) {
         int i=s/8; double t=(s%8)/8.0;
         NNSegment(s,time[origin]+(datetime)((double)s*seconds/8),NNCurveValue(curve,i,t),
            time[origin]+(datetime)((double)(s+1)*seconds/8),NNCurveValue(curve,i,t+0.125));
      }
      string label=prefix+"label";
      if(ObjectFind(0,label)<0) ObjectCreate(0,label,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,label,OBJPROP_XDISTANCE,12); ObjectSetInteger(0,label,OBJPROP_YDISTANCE,28);
      ObjectSetInteger(0,label,OBJPROP_COLOR,clrGold); ObjectSetInteger(0,label,OBJPROP_FONTSIZE,9);
      ObjectSetString(0,label,OBJPROP_TEXT,"NeuralMt4Chart - remind.cz | "+EnumToString(Display)+" +"+IntegerToString(NNHorizon)+
         " | "+(IncludeCurrentBar?"forming bar":"closed bar")+" | trained: "+NNSource);
      lastOrigin=time[origin]; lastPrice=close[origin]; ChartRedraw();
   }
   return total;
}
