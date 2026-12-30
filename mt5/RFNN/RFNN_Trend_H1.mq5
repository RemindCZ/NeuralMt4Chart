//+------------------------------------------------------------------+
//| RFNN Trend H1                                          REMIND.CZ |
//| A frozen decision, an independent live preview and a paper ledger.  |
//+------------------------------------------------------------------+
#property copyright "Tomáš Bělák / REMIND.CZ"
#property link "https://remind.cz"
#property version "1.00"
#property indicator_chart_window
#property indicator_buffers 10
#property indicator_plots 10
#property description "RFNN Trend H1 / BTCUSD and USDJPY / simulation only"
#property description "Closed-bar momentum, CUDA risk estimate. Gold preview is independent of the entry rule."
#include "MQL5GPULibrary.mqh"
#include "RFNN_TrendCore.mqh"
#include "RFNN_TrendWeights.mqh"

input bool ShowProjection=true;  // Live 48, 96 and 144 H1 estimates
input bool ShowPanel=true;       // RFNN status and price levels
input bool RecordPaper=true;     // Record observed entries and exits in MQL5/Files
input bool ReserveSpace=true;    // Make room for the preview at the right edge
input int PanelX=16;
input int PanelY=24;

double LongArrow[],ShortArrow[],CloseDot[],Entry[],Stop[],Target[],Rating[],Exposure[],Forecast[],Signal[];
RTTrade closed_state;
int net=0;
string prefix="RFNN_TR1_", title="RFNN Trend H1";
datetime last_entry=0,last_exit=0,last_time=0;
bool attached=false,projection=true;
bool shifted=false,previous_shift=false,fixture=false;
double previous_margin=0,margin=0;
int last_total=0;

void PreviewSpace()
{
   if(!attached || !ReserveSpace) return;
   if(!projection)
   {
      if(shifted && ChartGetInteger(0,CHART_SHIFT) && MathAbs(ChartGetDouble(0,CHART_SHIFT_SIZE)-margin)<.1)
      {
         ChartSetDouble(0,CHART_SHIFT_SIZE,previous_margin);
         ChartSetInteger(0,CHART_SHIFT,previous_shift);
      }
      shifted=false;
      return;
   }
   if(shifted) return;
   previous_shift=(bool)ChartGetInteger(0,CHART_SHIFT);
   previous_margin=ChartGetDouble(0,CHART_SHIFT_SIZE);
   double bars=(double)ChartGetInteger(0,CHART_WIDTH_IN_BARS);
   margin=MathMax(previous_shift ? previous_margin : 0.,MathMax(26.,MathMin(50.,21000./MathMax(1.,bars))));
   ChartSetInteger(0,CHART_SHIFT,true);
   ChartSetDouble(0,CHART_SHIFT_SIZE,margin);
   shifted=true;
}

bool Network(const int i,double &out[],double &orientation)
{
   double x[RT_FEATURES];
   orientation=RTFeatures(i,x);
   if(DN_PredictBatch(net,x,1,RT_FEATURES,0,out)!=1) return false;
   for(int k=0;k<4;k++) if(!MathIsValidNumber(out[k])) return false;
   return true;
}

void Label(const string id,const int dy,const string text,const color ink,const int size=9)
{
   string name=prefix+id;
   if(ObjectFind(0,name)<0)
   {
      ObjectCreate(0,name,OBJ_LABEL,0,0,0);
      ObjectSetInteger(0,name,OBJPROP_XDISTANCE,PanelX+12);
      ObjectSetInteger(0,name,OBJPROP_YDISTANCE,PanelY+dy);
      ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
      ObjectSetInteger(0,name,OBJPROP_FONTSIZE,size);
      ObjectSetString(0,name,OBJPROP_FONT,"Consolas");
   }
   ObjectSetInteger(0,name,OBJPROP_COLOR,ink);
   ObjectSetString(0,name,OBJPROP_TEXT,text);
}

void BindChart()
{
   if(attached || ChartSymbol(0)!=_Symbol || ChartPeriod(0)!=_Period) return;
   for(int k=0;k<ChartIndicatorsTotal(0,0);k++)
      if(ChartIndicatorName(0,0,k)==title) { attached=true; break; }
   if(!attached) return;
   ObjectsDeleteAll(0,prefix);
   PreviewSpace();
   if(!ShowPanel) return;
   string panel=prefix+"panel";
   ObjectCreate(0,panel,OBJ_RECTANGLE_LABEL,0,0,0);
   ObjectSetInteger(0,panel,OBJPROP_XDISTANCE,PanelX);
   ObjectSetInteger(0,panel,OBJPROP_YDISTANCE,PanelY);
   ObjectSetInteger(0,panel,OBJPROP_XSIZE,408);
   ObjectSetInteger(0,panel,OBJPROP_YSIZE,169);
   ObjectSetInteger(0,panel,OBJPROP_BGCOLOR,C'14,20,29');
   ObjectSetInteger(0,panel,OBJPROP_BORDER_TYPE,BORDER_FLAT);
   ObjectSetInteger(0,panel,OBJPROP_COLOR,clrDarkSlateBlue);
   ObjectSetInteger(0,panel,OBJPROP_SELECTABLE,false);
   Label("title",8,fixture ? "RFNN   /   H1     SYNTHETIC TEST" : "RFNN   /   "+_Symbol+" H1     PAPER",clrGold,11);
   Label("brand",142,"NeuralMt4Chart - remind.cz",clrSilver,8);
   string name=prefix+"toggle";
   ObjectCreate(0,name,OBJ_BUTTON,0,0,0);
   ObjectSetInteger(0,name,OBJPROP_XDISTANCE,PanelX+276);
   ObjectSetInteger(0,name,OBJPROP_YDISTANCE,PanelY+139);
   ObjectSetInteger(0,name,OBJPROP_XSIZE,120);
   ObjectSetInteger(0,name,OBJPROP_YSIZE,22);
   ObjectSetInteger(0,name,OBJPROP_COLOR,clrWhite);
   ObjectSetInteger(0,name,OBJPROP_BGCOLOR,clrDarkSlateBlue);
   ObjectSetInteger(0,name,OBJPROP_SELECTABLE,false);
   ObjectSetString(0,name,OBJPROP_TEXT,projection ? "LIVE NN  ON" : "LIVE NN  OFF");
}

void Project(const int k,const datetime x1,const double y1,const datetime x2,const double y2)
{
   string id=prefix+"curve"+IntegerToString(k);
   if(ObjectFind(0,id)<0)
   {
      ObjectCreate(0,id,OBJ_TREND,0,x1,y1,x2,y2);
      ObjectSetInteger(0,id,OBJPROP_RAY_LEFT,false);
      ObjectSetInteger(0,id,OBJPROP_RAY_RIGHT,false);
      ObjectSetInteger(0,id,OBJPROP_COLOR,clrGold);
      ObjectSetInteger(0,id,OBJPROP_WIDTH,2);
      ObjectSetInteger(0,id,OBJPROP_SELECTABLE,false);
      ObjectSetString(0,id,OBJPROP_TOOLTIP,"Live NN preview / independent of trade levels");
   }
   ObjectMove(0,id,0,x1,y1); ObjectMove(0,id,1,x2,y2);
   string point=id+"_pt";
   if(ObjectFind(0,point)<0)
   {
      ObjectCreate(0,point,OBJ_TEXT,0,x2,y2);
      ObjectSetString(0,point,OBJPROP_TEXT,"●");
      ObjectSetString(0,point,OBJPROP_FONT,"Arial");
      ObjectSetInteger(0,point,OBJPROP_FONTSIZE,12);
      ObjectSetInteger(0,point,OBJPROP_COLOR,clrGold);
      ObjectSetInteger(0,point,OBJPROP_ANCHOR,ANCHOR_CENTER);
      ObjectSetInteger(0,point,OBJPROP_SELECTABLE,false);
   }
   ObjectMove(0,point,0,x2,y2);
   ObjectSetString(0,point,OBJPROP_TOOLTIP,"NN +"+IntegerToString((k+1)*48)+" H1  "+DoubleToString(y2,_Digits));
}

void Record(const string event,const datetime stamp,const RTTrade &pos,const double price)
{
   if(!RecordPaper || !attached || fixture) return;
   string name="RFNN_Trend_"+_Symbol+"_H1.csv";
   int f=FileOpen(name,FILE_READ|FILE_WRITE|FILE_CSV|FILE_ANSI|FILE_SHARE_READ,';');
   if(f==INVALID_HANDLE) { Print("RFNN paper log unavailable ",GetLastError()); return; }
   if(FileSize(f)==0) FileWrite(f,"observed_server","bar","event","direction","entry","stop","target","exposure","model_fill","bid","ask");
   FileSeek(f,0,SEEK_END);
   MqlTick tick; ZeroMemory(tick); SymbolInfoTick(_Symbol,tick);
   FileWrite(f,TimeToString(TimeCurrent(),TIME_DATE|TIME_SECONDS),TimeToString(stamp),event,pos.side,pos.entry,
             pos.stop,pos.take,pos.exposure,price,tick.bid,tick.ask);
   FileClose(f);
}

int OnInit()
{
   fixture=SymbolInfoInteger(_Symbol,SYMBOL_CUSTOM)!=0 && StringFind(_Symbol,"RFNN_QA_")==0;
   if(_Period!=PERIOD_H1 || (!fixture && _Symbol!="BTCUSD" && _Symbol!="USDJPY"))
   { Print("RFNN Trend requires BTCUSD H1 or USDJPY H1."); return INIT_PARAMETERS_INCORRECT; }
   if(!MQLInfoInteger(MQL_DLLS_ALLOWED) || DN_GetVersion()<20300) return INIT_FAILED;
   char state[];
   string frozen=RTModelText();
   int n=StringLen(frozen);
   if(n<100 || ArrayResize(state,n+1)!=n+1) return INIT_FAILED;
   for(int i=0;i<n;i++) state[i]=(char)StringGetCharacter(frozen,i);
   state[n]=0;
   net=DN_Create();
   if(net<=0 || DN_LoadState(net,state)!=1 || DN_GetInputDim(net)!=14 || DN_GetSequenceLength(net)!=1 ||
      DN_GetOutputDim(net)!=4) { Print("RFNN Trend cannot load frozen GPU model"); return INIT_FAILED; }
   IndicatorSetString(INDICATOR_SHORTNAME,title);
   IndicatorSetInteger(INDICATOR_DIGITS,_Digits);
   SetIndexBuffer(0,LongArrow,INDICATOR_DATA); SetIndexBuffer(1,ShortArrow,INDICATOR_DATA);
   SetIndexBuffer(2,CloseDot,INDICATOR_DATA); SetIndexBuffer(3,Entry,INDICATOR_DATA);
   SetIndexBuffer(4,Stop,INDICATOR_DATA); SetIndexBuffer(5,Target,INDICATOR_DATA);
   SetIndexBuffer(6,Rating,INDICATOR_DATA); SetIndexBuffer(7,Exposure,INDICATOR_DATA);
   SetIndexBuffer(8,Forecast,INDICATOR_DATA); SetIndexBuffer(9,Signal,INDICATOR_DATA);
   color ink[10]={clrAliceBlue,clrRed,clrGold,clrDodgerBlue,clrTomato,clrLimeGreen,clrSilver,clrSilver,clrGold,clrSilver};
   string names[10]={"Long","Short","Exit","Entry","Stop","Take profit","Trend","Exposure","NN preview +96","Entry side"};
   for(int i=0;i<10;i++)
   {
      PlotIndexSetInteger(i,PLOT_DRAW_TYPE,(i<3 ? DRAW_ARROW : i<6 ? DRAW_LINE : DRAW_NONE));
      PlotIndexSetInteger(i,PLOT_LINE_COLOR,ink[i]);
      PlotIndexSetInteger(i,PLOT_LINE_WIDTH,(i<3 ? 2 : 1));
      PlotIndexSetString(i,PLOT_LABEL,names[i]);
      PlotIndexSetDouble(i,PLOT_EMPTY_VALUE,EMPTY_VALUE);
   }
   PlotIndexSetInteger(0,PLOT_ARROW,225); PlotIndexSetInteger(1,PLOT_ARROW,226); PlotIndexSetInteger(2,PLOT_ARROW,159);
   PlotIndexSetInteger(0,PLOT_ARROW_SHIFT,12); PlotIndexSetInteger(1,PLOT_ARROW_SHIFT,-12);
   projection=ShowProjection; RTSetup(); ZeroMemory(closed_state);
   return INIT_SUCCEEDED;
}

void ClearBar(const int i)
{
   LongArrow[i]=EMPTY_VALUE; ShortArrow[i]=EMPTY_VALUE; CloseDot[i]=EMPTY_VALUE;
   Entry[i]=EMPTY_VALUE; Stop[i]=EMPTY_VALUE; Target[i]=EMPTY_VALUE;
   Rating[i]=EMPTY_VALUE; Exposure[i]=EMPTY_VALUE; Forecast[i]=EMPTY_VALUE; Signal[i]=EMPTY_VALUE;
}

int OnCalculate(const int total,const int prev,const datetime &time[],const double &open[],
                const double &high[],const double &low[],const double &close[],const long &tick_volume[],
                const long &volume[],const int &spread[])
{
   ArraySetAsSeries(time,false); ArraySetAsSeries(open,false); ArraySetAsSeries(high,false);
   ArraySetAsSeries(low,false); ArraySetAsSeries(close,false);
   BindChart();
   if(total<=RT_WARMUP)
   {
      for(int i=0;i<total;i++) ClearBar(i);
      if(attached) ObjectsDeleteAll(0,prefix+"curve");
      last_time=0; last_total=0;
      if(attached && ShowPanel) Label("state",33,"Waiting for 2425 H1 bars",clrOrange);
      return 0;
   }
   if(!RTReserve(total)) return 0;
   int last=total-1;
   bool rebuild=(prev==0 || prev!=last_total || prev>total || time[prev-1]!=last_time);
   int begin=(rebuild ? 0 : prev-1);
   if(rebuild) ZeroMemory(closed_state);
   RTTrade pos=closed_state;
   double y[4],orient=0,price=0;
   int event=0;
   bool fresh=(last_time!=0 && time[last-1]==last_time && time[last]!=last_time);
   for(int i=begin;i<total;i++)
   {
      if(IsStopped() || close[i]<=0) return 0;
      RTAppend(i,close[i]); ClearBar(i);
      if(i<RT_WARMUP || time[i]<D'2024.01.01') continue;
      if(i==last) closed_state=pos;
      double rating=0;
      int hour=(int)((time[i]/3600)%24);
      int direction=RTDirection(i,hour,time[i]-time[i-1]==3600,open[i],close[i-1],rating);
      Rating[i]=rating; Signal[i]=0;
      // The forecast for a forming candle can move. A trade uses only closed inputs.
      if(pos.side==0 && direction!=0)
      {
         if(!Network(i,y,orient)) { Print("RFNN Trend: GPU inference failed"); return 0; }
         RTEnter(pos,i,direction,open[i],RTDistance(i,y[3]));
         Signal[i]=direction;
         if(direction>0) LongArrow[i]=open[i]; else ShortArrow[i]=open[i];
         if(i==last && fresh && last_entry!=time[i])
         { Record("ENTRY",time[i],pos,open[i]); last_entry=time[i]; }
      }
      event=0;
      if(pos.side!=0)
      {
         Entry[i]=pos.entry; Stop[i]=pos.stop; Target[i]=pos.take; Exposure[i]=pos.exposure;
         event=RTExit(pos,i,open[i],high[i],low[i],price);
         if(event!=0)
         {
            CloseDot[i]=price;
            if(i==last && last_exit!=time[i])
            {
               // Do not turn a historical exit into a live one on the next tick.
               if(fresh || time[i]==last_time)
                  Record(event<0 ? "SL" : event==1 ? "TP" : "TIME",time[i],pos,price);
               last_exit=time[i];
            }
            pos.side=0;
         }
      }
   }
   last_total=total; last_time=time[last];
   if(!Network(total,y,orient)) return 0;
   double base=RTScale(total,120,5.),from=close[last];
   string line="NN";
   for(int j=0;j<3;j++)
   {
      int steps=(j+1)*48;
      double to=close[last]*MathExp(y[j]*orient*base*MathSqrt(steps)/10000);
      if(j==1) Forecast[last]=to;
      if(attached && projection)
         Project(j,time[last]+(steps-48)*3600,from,time[last]+steps*3600,to);
      line+="  +"+IntegerToString(steps)+" "+DoubleToString(to,_Digits);
      from=to;
   }
   if(attached && ShowPanel)
   {
      string status=(pos.side>0 ? "LONG" : pos.side<0 ? "SHORT" : "WAIT");
      if(event!=0) status=(event<0 ? "EXIT SL" : event==1 ? "EXIT TP" : "EXIT TIME");
      Label("state",33,status+"    Trend "+DoubleToString(Rating[last],2)+" / +/-2.00",pos.side==0 ? clrSilver : clrGold,10);
      Label("levels",58,pos.side==0 ? "No open paper position" :
         "IN "+DoubleToString(pos.entry,_Digits)+"  SL "+DoubleToString(pos.stop,_Digits)+"  TP "+DoubleToString(pos.take,_Digits),clrAliceBlue);
      Label("risk",82,pos.side==0 ? "Closed H1 inputs   /   120 + 480 + 1200" :
         "Exposure "+DoubleToString(100*pos.exposure,1)+"% of sleeve   /   "+IntegerToString(last-pos.origin)+" of 96 bars",clrSilver);
      Label("preview",109,line,clrGold,8);
   }
   return total;
}

void OnChartEvent(const int id,const long &l,const double &d,const string &object)
{
   if(id!=CHARTEVENT_OBJECT_CLICK || object!=prefix+"toggle") return;
   projection=!projection;
   PreviewSpace();
   ObjectSetInteger(0,object,OBJPROP_STATE,false);
   ObjectSetString(0,object,OBJPROP_TEXT,projection ? "LIVE NN  ON" : "LIVE NN  OFF");
   if(!projection) ObjectsDeleteAll(0,prefix+"curve");
   ChartRedraw(0);
}

void OnDeinit(const int reason)
{
   projection=false; PreviewSpace();
   if(attached) ObjectsDeleteAll(0,prefix);
   if(net>0) DN_Free(net);
   net=0;
}
