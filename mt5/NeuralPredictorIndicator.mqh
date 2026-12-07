#property strict
#property indicator_chart_window
#ifdef NNPolicy
#property indicator_buffers 7
#property indicator_plots 7
#property indicator_type4 DRAW_NONE
#property indicator_type5 DRAW_NONE
#property indicator_type6 DRAW_NONE
#property indicator_type7 DRAW_NONE
#property indicator_label4 "Policy / expected net R"
#property indicator_label5 "Policy / take profit from signal close"
#property indicator_label6 "Policy / stop loss from signal close"
#property indicator_label7 "Policy / direction"
#else
#property indicator_buffers 3
#property indicator_plots 3
#endif
#property indicator_type1 DRAW_LINE
#property indicator_type2 DRAW_LINE
#property indicator_type3 DRAW_NONE
#property indicator_label3 "NN / FT quality 0-100"
#property indicator_color1 clrSteelBlue
#property indicator_color2 clrDarkSeaGreen
#property indicator_label1 "Model / historical recalculation"
#property indicator_label2 "Moving average / observed"
#property version "1.00"
#property description "NeuralMt4Chart - remind.cz | frozen champion, tick-driven inference"
enum NNDisplay { PriceTarget=0, SMAProjection=1, EMAProjection=2 };
input NNDisplay Display=NNDefaultMode;
input int MAPeriod=NNDefaultPeriod;
#ifdef NNPolicy
input bool IncludeCurrentBar=false;
#else
input bool IncludeCurrentBar=true;
#endif
input bool ShowSlidingWindow=true;
input bool UseRealVolume=false;
input int HistoryBars=300;
input string Instance="main";
input string TrainedSymbol=NNExpectedSymbol;
input ENUM_TIMEFRAMES TrainedPeriod=NNExpectedPeriod;
input bool AllowDifferentMarket=false;
double ModelBuffer[],MABuffer[],QualityBuffer[];
double NNVolumes[],NNMinutes[],NNDays[];
#ifdef NNPolicy
double ExpectedRBuffer[],TPBuffer[],SLBuffer[],DirectionBuffer[];
int NPFillBuffers(int origin,const double &open[],const double &high[],const double &low[],const double &close[],double quality) {
   double x[],score; NPBuildFeatures(origin,open,high,low,close,NNVolumes,NNMinutes,NNDays,quality,x);
   int action=NPChoose(x,score); ExpectedRBuffer[origin]=score;
   TPBuffer[origin]=EMPTY_VALUE; SLBuffer[origin]=EMPTY_VALUE; DirectionBuffer[origin]=0;
   if(action>=0) {
      int side=NPSide(close[origin])*(action>=9?-1:1); DirectionBuffer[origin]=side;
      TPBuffer[origin]=close[origin]+side*NPTP(action)*FTScale;
      SLBuffer[origin]=close[origin]-side*NPSL(action)*FTScale;
   }
   return action;
}
void NPLevel(string suffix,double price,color shade) {
   string name=prefix+suffix;
   if(price==EMPTY_VALUE) { ObjectDelete(0,name); return; }
   if(ObjectFind(0,name)<0) ObjectCreate(0,name,OBJ_HLINE,0,0,price);
   else ObjectSetDouble(0,name,OBJPROP_PRICE,price);
   ObjectSetInteger(0,name,OBJPROP_COLOR,shade); ObjectSetInteger(0,name,OBJPROP_STYLE,STYLE_DASH);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetString(0,name,OBJPROP_TOOLTIP,"NN "+suffix+" / distance from signal close; execution uses next open");
}
#endif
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
   SetIndexBuffer(2,QualityBuffer,INDICATOR_DATA); ArraySetAsSeries(QualityBuffer,false);
#ifdef NNPolicy
   SetIndexBuffer(3,ExpectedRBuffer,INDICATOR_DATA); SetIndexBuffer(4,TPBuffer,INDICATOR_DATA);
   SetIndexBuffer(5,SLBuffer,INDICATOR_DATA); SetIndexBuffer(6,DirectionBuffer,INDICATOR_DATA);
   ArraySetAsSeries(ExpectedRBuffer,false); ArraySetAsSeries(TPBuffer,false);
   ArraySetAsSeries(SLBuffer,false); ArraySetAsSeries(DirectionBuffer,false);
   for(int p=3;p<7;p++) PlotIndexSetDouble(p,PLOT_EMPTY_VALUE,EMPTY_VALUE);
#endif
   PlotIndexSetDouble(2,PLOT_EMPTY_VALUE,EMPTY_VALUE);
   ArraySetAsSeries(ModelBuffer,false); ArraySetAsSeries(MABuffer,false);
   PlotIndexSetDouble(0,PLOT_EMPTY_VALUE,EMPTY_VALUE); PlotIndexSetDouble(1,PLOT_EMPTY_VALUE,EMPTY_VALUE);
   IndicatorSetString(INDICATOR_SHORTNAME,"NeuralMt4Chart - remind.cz / #"+IntegerToString(NNChampion));
   prefix="NNC_"+IntegerToString(ChartID())+"_"+Instance+"_";
   return INIT_SUCCEEDED;
}
void OnDeinit(const int reason) { ObjectsDeleteAll(0,prefix); }
void NNWindowMark(int origin,const datetime &time[],const double &high[],const double &low[],const double &close[],double price) {
   string name=prefix+"window",target=prefix+"target";
   if(!ShowSlidingWindow) { ObjectDelete(0,name); ObjectDelete(0,target); return; }
   double lo,span; NNWindowBounds(origin,high,low,close,lo,span);
   datetime first=time[origin-NNWindow+1],last=time[origin];
   if(ObjectFind(0,name)<0) ObjectCreate(0,name,OBJ_RECTANGLE,0,first,lo,last,lo+span);
   else { ObjectMove(0,name,0,first,lo); ObjectMove(0,name,1,last,lo+span); }
   ObjectSetInteger(0,name,OBJPROP_COLOR,clrSeaGreen); ObjectSetInteger(0,name,OBJPROP_BACK,true);
   ObjectSetInteger(0,name,OBJPROP_FILL,false); ObjectSetInteger(0,name,OBJPROP_WIDTH,2);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetString(0,name,OBJPROP_TOOLTIP,"INPUT WINDOW / "+IntegerToString(NNWindow)+" bars / "+IntegerToString(NNFeatureCount)+" features");
   datetime future=last+(datetime)(NNHorizon*PeriodSeconds(_Period));
   if(ObjectFind(0,target)<0) ObjectCreate(0,target,OBJ_ARROW,0,future,price);
   else ObjectMove(0,target,0,future,price);
   ObjectSetInteger(0,target,OBJPROP_ARROWCODE,159); ObjectSetInteger(0,target,OBJPROP_COLOR,clrGold);
   ObjectSetInteger(0,target,OBJPROP_WIDTH,3); ObjectSetInteger(0,target,OBJPROP_SELECTABLE,false);
   ObjectSetString(0,target,OBJPROP_TOOLTIP,"MODEL TARGET / +"+IntegerToString(NNHorizon)+" bars");
}
void NNSegment(int id,datetime t0,double y0,datetime t1,double y1) {
   string name=prefix+IntegerToString(id);
   if(ObjectFind(0,name)<0) ObjectCreate(0,name,OBJ_TREND,0,t0,y0,t1,y1);
   else { ObjectMove(0,name,0,t0,y0); ObjectMove(0,name,1,t1,y1); }
   ObjectSetInteger(0,name,OBJPROP_RAY_RIGHT,false); ObjectSetInteger(0,name,OBJPROP_RAY_LEFT,false);
   ObjectSetInteger(0,name,OBJPROP_COLOR,clrGold); ObjectSetInteger(0,name,OBJPROP_WIDTH,2);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false); ObjectSetInteger(0,name,OBJPROP_HIDDEN,true);
   ObjectSetString(0,name,OBJPROP_TOOLTIP,(NNInputMode==2?"Fourier curve / NN quality does not alter its shape":"MA / price projection from the current model horizon target"));
}
int OnCalculate(const int total,const int prev,const datetime &time[],const double &open[],const double &high[],const double &low[],const double &close[],const long &tickvol[],const long &volume[],const int &spread[]) {
   ArraySetAsSeries(time,false); ArraySetAsSeries(open,false); ArraySetAsSeries(high,false);
   ArraySetAsSeries(low,false); ArraySetAsSeries(close,false); ArraySetAsSeries(tickvol,false); ArraySetAsSeries(volume,false);
   int origin=total-1-(IncludeCurrentBar?0:1),first=NNWindow;
   if(NNInputMode==2) first=(int)MathMax(first,NNFTHistory-1);
   if(Display!=PriceTarget) first=(int)MathMax(first,MAPeriod-1);
   if(origin<first) { ObjectsDeleteAll(0,prefix); return 0; }
   if(prev==0) { ArrayInitialize(ModelBuffer,EMPTY_VALUE); ArrayInitialize(MABuffer,EMPTY_VALUE); ArrayInitialize(QualityBuffer,EMPTY_VALUE); lastOrigin=0; }
#ifdef NNPolicy
   if(prev==0) {
      ArrayInitialize(ExpectedRBuffer,EMPTY_VALUE); ArrayInitialize(TPBuffer,EMPTY_VALUE);
      ArrayInitialize(SLBuffer,EMPTY_VALUE); ArrayInitialize(DirectionBuffer,EMPTY_VALUE);
   }
   if(total>prev) for(int i=(int)MathMax(0,prev);i<total;i++) {
      ExpectedRBuffer[i]=EMPTY_VALUE; TPBuffer[i]=EMPTY_VALUE; SLBuffer[i]=EMPTY_VALUE; DirectionBuffer[i]=EMPTY_VALUE;
   }
#endif
   if(total>prev) for(int i=(int)MathMax(0,prev);i<total;i++) { ModelBuffer[i]=EMPTY_VALUE; MABuffer[i]=EMPTY_VALUE; QualityBuffer[i]=EMPTY_VALUE; }
   ArrayResize(NNVolumes,total); ArrayResize(NNMinutes,total); ArrayResize(NNDays,total);
   for(int i=(prev==0?0:(int)MathMax(0,prev-1));i<total;i++) {
      MqlDateTime stamp; TimeToStruct(time[i],stamp);
      NNVolumes[i]=(UseRealVolume?(double)volume[i]:(double)tickvol[i]);
      NNMinutes[i]=stamp.hour*60+stamp.min; NNDays[i]=stamp.day_of_week;
   }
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
      NNBuildFeatures(i,open,high,low,close,NNVolumes,NNMinutes,NNDays,x);
      double raw=NNPredict(x),r=NNOutputReturn(i,high,low,close,raw);
      if(NNInputMode==2) QualityBuffer[i]=100*NNSigmoid(raw);
#ifdef NNPolicy
      NPFillBuffers(i,open,high,low,close,NNSigmoid(raw));
#endif
      if(!MathIsValidNumber(r)) return 0;
      NNProject(close,i,NNHorizon,MAPeriod,(int)Display,r,curve,(Display==PriceTarget?0.0:MABuffer[i]));
      ModelBuffer[i+NNHorizon]=curve[NNHorizon];
   }
   // Closed-bar mode stays fixed intrabar; current-bar mode deliberately updates every tick.
   if(IncludeCurrentBar || time[origin]!=lastOrigin || close[origin]!=lastPrice || prev==0) {
      NNBuildFeatures(origin,open,high,low,close,NNVolumes,NNMinutes,NNDays,x);
      double raw=NNPredict(x),r=NNOutputReturn(origin,high,low,close,raw);
      if(NNInputMode==2) QualityBuffer[origin]=100*NNSigmoid(raw);
#ifdef NNPolicy
      int action=NPFillBuffers(origin,open,high,low,close,NNSigmoid(raw));
      NPLevel("TP",TPBuffer[origin],clrDarkSeaGreen); NPLevel("SL",SLBuffer[origin],clrIndianRed);
#endif
      if(!MathIsValidNumber(r)) return 0;
      NNProject(close,origin,NNHorizon,MAPeriod,(int)Display,r,curve,(Display==PriceTarget?0.0:MABuffer[origin]));
      NNWindowMark(origin,time,high,low,close,curve[NNHorizon]);
      int seconds=PeriodSeconds(_Period),segments=NNHorizon*8;
      for(int s=0;s<segments;s++) {
         int i=s/8; double t=(s%8)/8.0;
         NNSegment(s,time[origin]+(datetime)((double)s*seconds/8),NNProjectedValue(curve,(int)Display,i,t),
            time[origin]+(datetime)((double)(s+1)*seconds/8),NNProjectedValue(curve,(int)Display,i,t+0.125));
      }
      string label=prefix+"label";
      if(ObjectFind(0,label)<0) ObjectCreate(0,label,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,label,OBJPROP_XDISTANCE,12); ObjectSetInteger(0,label,OBJPROP_YDISTANCE,28);
      ObjectSetInteger(0,label,OBJPROP_COLOR,clrGold); ObjectSetInteger(0,label,OBJPROP_FONTSIZE,9);
      string quality="";
      if(NNInputMode==2) quality=" | FT "+IntegerToString(NNFTHistory)+" bars | NN quality "+DoubleToString(QualityBuffer[origin],1)+
         "/100 | "+(NNSigmoid(raw)>=NNFTThreshold?"ACCEPTED":"BELOW THRESHOLD");
#ifdef NNPolicy
      quality=" | FT "+IntegerToString(NNFTHistory)+" bars | NN quality "+DoubleToString(QualityBuffer[origin],1)+
         "/100 | expected "+DoubleToString(ExpectedRBuffer[origin],3)+" R | "+
         (action<0?"NO POSITION":(DirectionBuffer[origin]>0?"LONG":"SHORT")+" TP/SL "+DoubleToString(NPTP(action)/NPSL(action),2));
#endif
      ObjectSetString(0,label,OBJPROP_TEXT,"NeuralMt4Chart - remind.cz | "+EnumToString(Display)+" +"+IntegerToString(NNHorizon)+quality+
         " | "+(IncludeCurrentBar?"forming bar":"closed bar")+" | trained: "+NNSource);
      lastOrigin=time[origin]; lastPrice=close[origin]; ChartRedraw();
   }
   return total;
}
