//+------------------------------------------------------------------+
//| RFNN — Remind Fast Neural Network                                 |
//| Tomáš Bělák / REMIND.CZ                                            |
//| MQL5 + MQL5GPULibrary_LSTM                                         |
//+------------------------------------------------------------------+
#property copyright "Tomáš Bělák / REMIND.CZ"
#property link "https://www.remind.cz"
#property version "2.00"
#property description "RFNN: OHLCV sliding window, live price projection, background GPU training."
#property description "Gold = prediction; dark slate blue = observed change. Historical recalculation is not a backtest."
#property indicator_separate_window
#property indicator_buffers 9
#property indicator_plots 9
#property indicator_level1 0
#property indicator_levelcolor clrDimGray
#include "RFNN_RemindCore.mqh"

input string Directory="Remind_RFNN"; // Subfolder of MQL5/Files (not an absolute path)
input double TP=200;                   // Arrow threshold in SYMBOL points, not an order
input double MSEi=0;                   // Stop at normalized training MSE; 0 = manual stop
input int Inputs=100;                  // Number of complete OHLCV tuples in a window
input int nn_hidden1=250;
input int nn_hidden2=125;              // 0 = omit second hidden layer
input int FuturePredictionShift=2;
input int BarsTrain=3000;              // Training windows; 0 = all available closed targets
input int TMR=100;                     // UI / training polling interval, milliseconds
input bool Load=true;
input int TI=0;                        // Inspect an older input window; live forecast stays live
input color colorbackinp=clrGray;
input int XDIST=190;
input int YDIST=0;
input int SaveIteration=1000;          // Processed training samples between checkpoint saves
input ENUM_RFNN_NETWORK Network=RFNN_BPN;
input double LearningRate=0.001;
input int MiniBatch=32;
input int EpochsPerPass=1;
input bool AutoTrain=false;
input int MaxTrainingMemoryMB=256;     // Host batch budget; GPU workspace is additional
input string ModelSlot="main";        // Different slot for an independent model of the same shape
input int HistoryBars=500;
input bool IncludeCurrentBar=true;    // Live forming-bar preview; changes on every tick
input bool ShowSlidingWindow=true;
input bool ShowLiveOnChart=true;
input int PriceHistoryBars=120;       // Historical model projections on the PRICE chart; 0 = off
input bool ShowInputMomentum=false;   // Optional orange reference: already known H-bar change

double NNHIS1ow[],FuturePriceLine[],HIS1[],HIS2[],TestLine[],PredictedVal[],HILOLine[],TakeProfitLine[],PriceTarget[];
MqlRates market[],training_rates[];
double train_x[],train_y[];
int trainer=0,predictor=0,history_model=0,model_lock=INVALID_HANDLE,bar_count=0,inspect_shift=0;
int samples=0,prepared=0,history_cursor=1;
bool wanted=false,active=false,preparing=false,ready=false,reset_pending=false,window_visible=true;
long passes=0,since_save=0;
long display_chart=-1;
long model_revision=0,history_revision=-1;
ulong last_work_at=0;
double train_mse=0;
datetime last_bar=0,dataset_bar=0,trained_through=0,dataset_through=0;
string prefix,model_path,contract,short_name,status_text="READY",forecast_text="Waiting for a trained model";

string ObjectPrefix()
{
   // Templates also save chart objects. Stable names let a reloaded instance
   // replace its own drawing instead of leaving yesterday's target on the chart.
   string key=Directory+"|"+ModelSlot+"|"+IntegerToString((int)Network)+"|"+IntegerToString(Inputs)+"|"+
      IntegerToString(nn_hidden1)+"|"+IntegerToString(nn_hidden2)+"|"+IntegerToString(FuturePredictionShift);
   uint hash=2166136261;
   for(int i=0;i<StringLen(key);i++) hash=(hash^(uint)StringGetCharacter(key,i))*(uint)16777619;
   return "RFNN_"+StringFormat("%08X",hash)+"_";
}

void ClearAt(const int i)
{
   NNHIS1ow[i]=EMPTY_VALUE; FuturePriceLine[i]=EMPTY_VALUE; HIS1[i]=EMPTY_VALUE; HIS2[i]=EMPTY_VALUE;
   TestLine[i]=EMPTY_VALUE; PredictedVal[i]=EMPTY_VALUE; HILOLine[i]=EMPTY_VALUE;
   TakeProfitLine[i]=EMPTY_VALUE; PriceTarget[i]=EMPTY_VALUE;
}
void ClearBuffers()
{
   ArrayInitialize(NNHIS1ow,EMPTY_VALUE); ArrayInitialize(FuturePriceLine,EMPTY_VALUE);
   ArrayInitialize(HIS1,EMPTY_VALUE); ArrayInitialize(HIS2,EMPTY_VALUE); ArrayInitialize(TestLine,EMPTY_VALUE);
   ArrayInitialize(PredictedVal,EMPTY_VALUE); ArrayInitialize(HILOLine,EMPTY_VALUE);
   ArrayInitialize(TakeProfitLine,EMPTY_VALUE); ArrayInitialize(PriceTarget,EMPTY_VALUE);
}
void Fail(const string message)
{
   wanted=false; preparing=false; status_text="ERROR: "+message;
   Print("RFNN: ",message);
}
void Button(const string id,const string caption,const int y,const color background,const int x=0,const int width=410)
{
   string name=prefix+id;
   ObjectCreate(display_chart,name,OBJ_BUTTON,0,0,0);
   ObjectSetInteger(display_chart,name,OBJPROP_XDISTANCE,XDIST+x); ObjectSetInteger(display_chart,name,OBJPROP_YDISTANCE,YDIST+y);
   ObjectSetInteger(display_chart,name,OBJPROP_XSIZE,width); ObjectSetInteger(display_chart,name,OBJPROP_YSIZE,30);
   ObjectSetInteger(display_chart,name,OBJPROP_BGCOLOR,background); ObjectSetInteger(display_chart,name,OBJPROP_COLOR,clrWhite);
   ObjectSetInteger(display_chart,name,OBJPROP_FONTSIZE,9); ObjectSetInteger(display_chart,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(display_chart,name,OBJPROP_ZORDER,20); ObjectSetString(display_chart,name,OBJPROP_TEXT,caption);
}
void Label(const string id,const int y,const string text,const color ink=clrSilver)
{
   string name=prefix+id;
   if(ObjectFind(display_chart,name)<0) ObjectCreate(display_chart,name,OBJ_LABEL,0,0,0);
   ObjectSetInteger(display_chart,name,OBJPROP_XDISTANCE,XDIST); ObjectSetInteger(display_chart,name,OBJPROP_YDISTANCE,YDIST+y);
   ObjectSetInteger(display_chart,name,OBJPROP_COLOR,ink); ObjectSetInteger(display_chart,name,OBJPROP_FONTSIZE,9);
   ObjectSetInteger(display_chart,name,OBJPROP_SELECTABLE,false); ObjectSetString(display_chart,name,OBJPROP_TEXT,text);
}
void UserInterface()
{
   if(display_chart<0) return;
   string state=status_text;
   if(preparing) state="PREPARING WINDOWS "+IntegerToString(prepared)+" / "+IntegerToString(samples);
   else if(active) state=(wanted ? "LEARNING IN PROGRESS " : "STOPPING ")+DoubleToString(DN_GetProgressPercent(trainer),1)+" %";
   ObjectSetString(display_chart,prefix+"BUTON",OBJPROP_TEXT,(wanted ? "PAUSE TRAINING" : "RUN TRAINING"));
   ObjectSetInteger(display_chart,prefix+"BUTON",OBJPROP_BGCOLOR,(wanted ? clrGreen : clrRed));
   ObjectSetString(display_chart,prefix+"RESET-NN",OBJPROP_TEXT,"RESET.ANN  passes: "+IntegerToString(passes)+"  MSE: "+DoubleToString(train_mse,7));
   ObjectSetString(display_chart,prefix+"TI+",OBJPROP_TEXT,"<  -"+IntegerToString(inspect_shift));
   ObjectSetString(display_chart,prefix+"WINDOW",OBJPROP_TEXT,(window_visible ? "INPUT WINDOW: ON" : "INPUT WINDOW: OFF"));
   Label("brand",18,"NeuralMt4Chart - remind.cz  /  RFNN "+RFNNNetworkName(Network),clrGold);
   Label("status",38,state); Label("forecast",58,forecast_text,clrGold);
   Label("note",246,"Thin gold history = recalculated snapshot; not an out-of-sample test.");
}
void ResolveDisplay()
{
   if(display_chart>=0) return;
   // iCustom may be created by a script on ANOTHER symbol. Chart 0 is its caller,
   // not necessarily the chart to which ChartIndicatorAdd attaches this instance.
   for(long chart=ChartFirst();chart>=0;chart=ChartNext(chart))
   {
      if(ChartSymbol(chart)!=_Symbol || ChartPeriod(chart)!=_Period) continue;
      for(int w=1;w<(int)ChartGetInteger(chart,CHART_WINDOWS_TOTAL);w++)
         for(int k=0;k<ChartIndicatorsTotal(chart,w);k++)
            if(ChartIndicatorName(chart,w,k)==short_name) { display_chart=chart; break; }
      if(display_chart>=0) break;
   }
   if(display_chart<0) return;
   history_cursor=1;
   ObjectsDeleteAll(display_chart,prefix);
   Button("BUTON","RUN TRAINING",90,clrRed);
   Button("SAVENN","SAVE."+_Symbol+"  [5x"+IntegerToString(Inputs)+"] *"+IntegerToString(nn_hidden1)+" *"+
      IntegerToString(nn_hidden2)+" *1  +"+IntegerToString(FuturePredictionShift),130,clrBlue);
   Button("RESET-NN","RESET.ANN",170,clrOrange);
   Button("TI+","<",210,clrBlue,0,80); Button("TI-",">",210,clrBlue,85,80);
   Button("WINDOW","INPUT WINDOW: ON",210,clrDimGray,170,240);
   UserInterface();
}
datetime TargetTime(const int origin)
{
   if(origin>=FuturePredictionShift) return market[origin-FuturePredictionShift].time;
   // Future sessions are not known. The axis projection uses nominal bar duration.
   return market[0].time+(datetime)((FuturePredictionShift-origin)*PeriodSeconds(_Period));
}
void Segment(const string id,const datetime a,const double pa,const datetime b,const double pb,
             const color ink,const int width,const ENUM_LINE_STYLE style)
{
   string name=prefix+id;
   if(ObjectFind(display_chart,name)<0) ObjectCreate(display_chart,name,OBJ_TREND,0,a,pa,b,pb);
   else { ObjectMove(display_chart,name,0,a,pa); ObjectMove(display_chart,name,1,b,pb); }
   ObjectSetInteger(display_chart,name,OBJPROP_RAY_RIGHT,false); ObjectSetInteger(display_chart,name,OBJPROP_RAY_LEFT,false);
   ObjectSetInteger(display_chart,name,OBJPROP_COLOR,ink); ObjectSetInteger(display_chart,name,OBJPROP_WIDTH,width);
   ObjectSetInteger(display_chart,name,OBJPROP_STYLE,style); ObjectSetInteger(display_chart,name,OBJPROP_SELECTABLE,false);
   ObjectSetInteger(display_chart,name,OBJPROP_BACK,false);
}
bool RefreshMarket()
{
   if(bar_count<Inputs+FuturePredictionShift+2) return false;
   int needed=(int)MathMin(bar_count,Inputs+MathMax(HistoryBars+FuturePredictionShift,inspect_shift+1)+2);
   int copied=CopyRates(_Symbol,_Period,0,needed,market); ArraySetAsSeries(market,true);
   return copied>=Inputs+FuturePredictionShift+2;
}
bool PredictAt(const int origin,double &price,double &points)
{
   if(!ready || predictor<=0 || origin<0 || origin>=bar_count) return false;
   double x[],y[1],lo,span;
   if(ArrayResize(x,Inputs*RFNN_FEATURES)!=Inputs*RFNN_FEATURES || !RFNNWindow(market,origin,Inputs,x,0,lo,span)) return false;
   if(DN_PredictBatch(predictor,x,1,ArraySize(x),0,y)!=1) { Fail("Prediction: "+RFNNLibraryError()); return false; }
   points=y[0]*span/_Point; price=market[origin].close+y[0]*span;
   return MathIsValidNumber(price) && MathIsValidNumber(points);
}
void WindowMark()
{
   if(display_chart<0) return;
   string name=prefix+"Input";
   if(!window_visible || ArraySize(market)<Inputs) { ObjectDelete(display_chart,name); return; }
   inspect_shift=(int)MathMin(inspect_shift,ArraySize(market)-Inputs);
   double lo=market[inspect_shift].low,hi=market[inspect_shift].high;
   for(int k=inspect_shift;k<inspect_shift+Inputs;k++) { lo=MathMin(lo,market[k].low); hi=MathMax(hi,market[k].high); }
   datetime first=market[inspect_shift+Inputs-1].time,last=market[inspect_shift].time;
   if(ObjectFind(display_chart,name)<0) ObjectCreate(display_chart,name,OBJ_RECTANGLE,0,first,hi,last,lo);
   else { ObjectMove(display_chart,name,0,first,hi); ObjectMove(display_chart,name,1,last,lo); }
   ObjectSetInteger(display_chart,name,OBJPROP_COLOR,colorbackinp); ObjectSetInteger(display_chart,name,OBJPROP_STYLE,STYLE_DASH);
   ObjectSetInteger(display_chart,name,OBJPROP_FILL,false); ObjectSetInteger(display_chart,name,OBJPROP_BACK,true);
   ObjectSetInteger(display_chart,name,OBJPROP_SELECTABLE,false);
   ObjectSetString(display_chart,name,OBJPROP_TOOLTIP,"RFNN INPUT / "+IntegerToString(Inputs)+" bars / OHLC + tick volume");
}
void LiveProjection()
{
   WindowMark();
   int origin=(IncludeCurrentBar ? 0 : 1);
   double price,points;
   if(!PredictAt(origin,price,points)) return;
   PriceTarget[origin]=price; FuturePriceLine[origin]=points;
   TestLine[origin]=(points < -TP ? points : EMPTY_VALUE);
   TakeProfitLine[origin]=(points > TP ? points : EMPTY_VALUE);
   if(IncludeCurrentBar) NNHIS1ow[0]=points;
   forecast_text=(IncludeCurrentBar ? "LIVE " : "CLOSED BAR ")+"+"+IntegerToString(FuturePredictionShift)+"  "+
      DoubleToString(price,_Digits)+"  ("+DoubleToString(points,1)+" points)";
   if(ShowLiveOnChart && display_chart>=0)
   {
      datetime target=TargetTime(origin);
      Segment("live",market[origin].time,market[origin].close,target,price,clrGold,2,STYLE_SOLID);
      ObjectSetString(display_chart,prefix+"live",OBJPROP_TOOLTIP,"Projection to one NN target; the connecting line is not a multi-step forecast");
      string name=prefix+"target";
      if(ObjectFind(display_chart,name)<0) ObjectCreate(display_chart,name,OBJ_TEXT,0,target,price);
      else ObjectMove(display_chart,name,0,target,price);
      ObjectSetString(display_chart,name,OBJPROP_TEXT,"●"); ObjectSetString(display_chart,name,OBJPROP_FONT,"Arial");
      ObjectSetInteger(display_chart,name,OBJPROP_ANCHOR,ANCHOR_CENTER); ObjectSetInteger(display_chart,name,OBJPROP_COLOR,clrGold);
      ObjectSetInteger(display_chart,name,OBJPROP_FONTSIZE,14); ObjectSetInteger(display_chart,name,OBJPROP_SELECTABLE,false);
      ObjectSetString(display_chart,name,OBJPROP_TOOLTIP,forecast_text);
   }
   ArrayInitialize(PredictedVal,EMPTY_VALUE);
   if(inspect_shift==origin) PredictedVal[inspect_shift]=points;
   else if(PredictAt(inspect_shift,price,points)) PredictedVal[inspect_shift]=points;
   if(display_chart>=0) Label("forecast",58,forecast_text,clrGold);
}
void RestartHistory()
{
   history_cursor=1; ArrayInitialize(FuturePriceLine,EMPTY_VALUE); ArrayInitialize(PriceTarget,EMPTY_VALUE);
   ArrayInitialize(TestLine,EMPTY_VALUE); ArrayInitialize(TakeProfitLine,EMPTY_VALUE);
   if(display_chart>=0) ObjectsDeleteAll(display_chart,prefix+"history_");
}
void HistoryChunk()
{
   if(!ready || ArraySize(market)<Inputs) return;
   int last=(int)MathMin(HistoryBars,ArraySize(market)-Inputs);
   // Finish one historical sweep with one set of weights. Fast training must
   // not keep erasing the left-hand side before the renderer reaches it.
   if(history_model<=0 || ((history_cursor>last || history_cursor==1) && history_revision!=model_revision))
   {
      int next_history=RFNNClone(predictor);
      if(next_history<=0) { Fail("History snapshot: "+RFNNLibraryError()); return; }
      if(history_model>0) DN_Free(history_model);
      history_model=next_history; history_revision=model_revision; RestartHistory();
   }
   int count=(int)MathMin(16,last-history_cursor+1); if(count<1) return;
   double x[],y[],spans[],lo;
   int width=Inputs*RFNN_FEATURES;
   if(ArrayResize(x,count*width)!=count*width || ArrayResize(y,count)!=count || ArrayResize(spans,count)!=count) return;
   for(int k=0;k<count;k++) if(!RFNNWindow(market,history_cursor+k,Inputs,x,k*width,lo,spans[k])) return;
   if(DN_PredictBatch(history_model,x,count,width,0,y)!=1) { Fail("History: "+RFNNLibraryError()); return; }
   for(int k=0;k<count;k++)
   {
      int i=history_cursor+k; double points=y[k]*spans[k]/_Point,price=market[i].close+y[k]*spans[k];
      if(!MathIsValidNumber(points) || !MathIsValidNumber(price)) continue;
      FuturePriceLine[i]=points; PriceTarget[i]=price;
      TestLine[i]=(points < -TP ? points : EMPTY_VALUE);
      TakeProfitLine[i]=(points > TP ? points : EMPTY_VALUE);
      if(ShowLiveOnChart && display_chart>=0 && i>1 && i<=PriceHistoryBars && PriceTarget[i-1]!=EMPTY_VALUE)
      {
         string name="history_"+IntegerToString(i);
         Segment(name,TargetTime(i),price,TargetTime(i-1),PriceTarget[i-1],clrGold,1,STYLE_DOT);
         ObjectSetString(display_chart,prefix+name,OBJPROP_TOOLTIP,"Historical recalculation with one weight snapshot / may include training samples");
      }
   }
   history_cursor+=count;
}
void ObservedValues()
{
   int last=(int)MathMin(HistoryBars,ArraySize(market)-FuturePredictionShift-1);
   for(int i=0;i<=last;i++)
   {
      if(i>FuturePredictionShift)
      {
         HIS1[i]=(market[i-FuturePredictionShift].close-market[i].close)/_Point;
         HIS2[i]=(NNHIS1ow[i]!=EMPTY_VALUE ? NNHIS1ow[i]-HIS1[i] : EMPTY_VALUE);
      }
      if(ShowInputMomentum) HILOLine[i]=(market[i].close-market[i+FuturePredictionShift].close)/_Point;
   }
}
void ReleaseBatch()
{
   ArrayFree(train_x); ArrayFree(train_y); ArrayFree(training_rates); preparing=false;
}
bool BeginBatch()
{
   int available=Bars(_Symbol,_Period);
   int requested=(BarsTrain==0 ? available : (int)MathMin(available,(long)BarsTrain+Inputs+FuturePredictionShift));
   if(requested<Inputs+FuturePredictionShift+2) { status_text="Waiting for price history"; return false; }
   int rows=requested-Inputs-FuturePredictionShift;
   long cells=(long)rows*Inputs*RFNN_FEATURES,bytes=cells*8+(long)rows*8+(long)requested*64;
   if(cells>2147483647 || bytes>(long)MaxTrainingMemoryMB*1024*1024)
   { Fail("Batch exceeds MaxTrainingMemoryMB. Reduce BarsTrain / Inputs or raise the explicit limit."); return false; }
   int copied=CopyRates(_Symbol,_Period,0,requested,training_rates); ArraySetAsSeries(training_rates,true);
   if(copied<Inputs+FuturePredictionShift+2) { status_text="Waiting for price history"; return false; }
   samples=copied-Inputs-FuturePredictionShift;
   if(ArrayResize(train_x,samples*Inputs*RFNN_FEATURES)!=samples*Inputs*RFNN_FEATURES || ArrayResize(train_y,samples)!=samples)
   { ReleaseBatch(); Fail("Cannot allocate training batch"); return false; }
   prepared=0; preparing=true; dataset_bar=training_rates[0].time; dataset_through=training_rates[1].time;
   return true;
}
void StartPass()
{
   if(DN_TrainAsync(trainer,EpochsPerPass,MSEi,LearningRate,0)!=1) { Fail("Training: "+RFNNLibraryError()); return; }
   active=true; status_text="LEARNING IN PROGRESS";
}
void PrepareChunk()
{
   int end=(int)MathMin(samples,prepared+32),width=Inputs*RFNN_FEATURES;
   for(;prepared<end;prepared++)
   {
      int origin=ArraySize(training_rates)-Inputs-prepared; double lo,span;
      if(!RFNNWindow(training_rates,origin,Inputs,train_x,prepared*width,lo,span) ||
         !RFNNTarget(training_rates,origin,FuturePredictionShift,span,train_y[prepared]))
      { ReleaseBatch(); dataset_bar=0; Fail("Invalid OHLCV training window"); return; }
   }
   if(prepared<samples) return;
   int result=DN_LoadBatch(trainer,train_x,train_y,samples,width,1,0);
   string error=(result==1 ? "" : RFNNLibraryError()); ReleaseBatch();
   if(result!=1) { dataset_bar=0; Fail("Load batch: "+error); return; }
   StartPass();
}
void SaveModel()
{
   if(!ready) { status_text="No trained model to save"; return; }
   string error;
   if(!RFNNSave(model_path,predictor,contract,passes,train_mse,trained_through,error)) { status_text=error; Print("RFNN: ",error); return; }
   since_save=0; status_text="SAVED / "+model_path;
   if(display_chart>=0) ObjectSetInteger(display_chart,prefix+"SAVENN",OBJPROP_BGCOLOR,clrGreen);
}
void ResetModel()
{
   int replacement=RFNNCreate(Network,Inputs,nn_hidden1,nn_hidden2,MiniBatch);
   if(replacement<=0) { reset_pending=false; Fail("Reset: "+RFNNLibraryError()); return; }
   if(trainer>0) DN_Free(trainer); trainer=replacement;
   if(predictor>0) DN_Free(predictor); predictor=0;
   if(history_model>0) DN_Free(history_model); history_model=0; history_revision=-1;
   ready=false; reset_pending=false; passes=0; train_mse=0; dataset_bar=0; since_save=0;
   ReleaseBatch(); ClearBuffers(); RestartHistory();
   if(display_chart>=0) { ObjectDelete(display_chart,prefix+"live"); ObjectDelete(display_chart,prefix+"target"); }
   forecast_text="Waiting for a trained model"; status_text="RESET / saved checkpoint retained until next save";
}
void PollTraining()
{
   if(!active) return;
   int state=DN_GetTrainingStatus(trainer); if(state==1) return;
   active=false;
   if(state!=2) { Fail("GPU worker: "+RFNNLibraryError()); return; }
   double mse; int epochs; DN_GetTrainingResult(trainer,mse,epochs);
   if(reset_pending) return;
   if(!MathIsValidNumber(mse) || mse<0) { Fail("GPU worker returned invalid MSE"); return; }
   if(epochs<1) { status_text="PAUSED / no completed epoch"; return; }
   int snapshot=RFNNClone(trainer);
   if(snapshot<=0) { Fail("Prediction snapshot: "+RFNNLibraryError()); return; }
   // The live model is immutable. A running optimiser gets its own desk.
   if(predictor>0) DN_Free(predictor); predictor=snapshot; ready=true;
   model_revision++;
   passes+=epochs; since_save+=(long)samples*epochs; train_mse=mse; trained_through=dataset_through;
   status_text=(wanted ? "PASS COMPLETE" : "PAUSED / live prediction continues");
   if(MSEi>0 && mse<=MSEi) { wanted=false; status_text="TRAINING MSE TARGET REACHED"; }
   if(SaveIteration>0 && since_save>=SaveIteration) SaveModel();
}
void BackgroundStep()
{
   ulong now=GetTickCount64(); if(now-last_work_at<(ulong)TMR) return;
   last_work_at=now;
   PollTraining();
   if(reset_pending && !active) ResetModel();
   if(wanted && !active)
   {
      if(preparing) PrepareChunk();
      else if(dataset_bar==0 || dataset_bar!=iTime(_Symbol,_Period,0)) BeginBatch();
      else StartPass();
   }
   HistoryChunk(); ObservedValues(); UserInterface();
}

int OnInit()
{
   if(!MQLInfoInteger(MQL_DLLS_ALLOWED)) { Print("RFNN: enable DLL imports in indicator settings."); return INIT_FAILED; }
   if(Network<RFNN_BPN || Network>RFNN_RNN || Inputs<2 || Inputs>4096 || nn_hidden1<1 || nn_hidden1>2048 || nn_hidden2<0 || nn_hidden2>2048 ||
      FuturePredictionShift<1 || FuturePredictionShift>4096 || BarsTrain<0 || TMR<50 || TMR>60000 ||
      MiniBatch<1 || MiniBatch>1024 || EpochsPerPass<1 || EpochsPerPass>1000 || LearningRate<=0 || LearningRate>1 ||
      !MathIsValidNumber(LearningRate) || !MathIsValidNumber(MSEi) || MSEi<0 || !MathIsValidNumber(TP) || TP<0 ||
      MaxTrainingMemoryMB<1 || MaxTrainingMemoryMB>8192 || HistoryBars<1 || HistoryBars>10000 ||
      PriceHistoryBars<0 || PriceHistoryBars>HistoryBars || TI<0 || TI>100000 || SaveIteration<0 ||
      !RFSafeComponent(Directory) || !RFSafeComponent(ModelSlot) || _Point<=0) return INIT_PARAMETERS_INCORRECT;
   if(DN_GetVersion()<20300) { Print("RFNN requires REMIND.CZ DLL 2.3.0 or later."); return INIT_FAILED; }
   SetIndexBuffer(0,NNHIS1ow,INDICATOR_DATA); SetIndexBuffer(1,FuturePriceLine,INDICATOR_DATA);
   SetIndexBuffer(2,HIS1,INDICATOR_DATA); SetIndexBuffer(3,HIS2,INDICATOR_DATA);
   SetIndexBuffer(4,TestLine,INDICATOR_DATA); SetIndexBuffer(5,PredictedVal,INDICATOR_DATA);
   SetIndexBuffer(6,HILOLine,INDICATOR_DATA); SetIndexBuffer(7,TakeProfitLine,INDICATOR_DATA);
   SetIndexBuffer(8,PriceTarget,INDICATOR_DATA);
   ArraySetAsSeries(NNHIS1ow,true); ArraySetAsSeries(FuturePriceLine,true); ArraySetAsSeries(HIS1,true);
   ArraySetAsSeries(HIS2,true); ArraySetAsSeries(TestLine,true); ArraySetAsSeries(PredictedVal,true);
   ArraySetAsSeries(HILOLine,true); ArraySetAsSeries(TakeProfitLine,true); ArraySetAsSeries(PriceTarget,true);
   color inks[9]={clrGold,clrGold,clrDarkSlateBlue,clrDarkSlateBlue,clrAliceBlue,clrDarkSlateBlue,clrOrange,clrRed,clrGold};
   int widths[9]={3,1,4,1,1,5,1,1,1};
   string labels[9]={"NNHIS1ow / online forecast [pt]","FuturePriceLine / historical recalculation [pt]",
      "HIS1 / observed target [pt]","HIS2 / online error [pt]","Tline / below -TP",
      "NN-predict / selected window","HILOLine / known momentum [pt]","In line / above +TP","Target price"};
   for(int i=0;i<9;i++)
   {
      ENUM_DRAW_TYPE style=DRAW_LINE;
      if(i==3) style=DRAW_HISTOGRAM; if(i==4 || i==5 || i==7) style=DRAW_ARROW; if(i==8) style=DRAW_NONE;
      PlotIndexSetInteger(i,PLOT_DRAW_TYPE,style); PlotIndexSetInteger(i,PLOT_LINE_COLOR,inks[i]);
      PlotIndexSetInteger(i,PLOT_LINE_WIDTH,widths[i]); PlotIndexSetInteger(i,PLOT_SHIFT,(i==5 || i==6 || i==8 ? 0 : FuturePredictionShift));
      PlotIndexSetDouble(i,PLOT_EMPTY_VALUE,EMPTY_VALUE); PlotIndexSetString(i,PLOT_LABEL,labels[i]);
   }
   PlotIndexSetInteger(4,PLOT_ARROW,226); PlotIndexSetInteger(5,PLOT_ARROW,164); PlotIndexSetInteger(7,PLOT_ARROW,225);
   IndicatorSetInteger(INDICATOR_DIGITS,1);
   prefix=ObjectPrefix();
   short_name="RFNN / REMIND.CZ / "+RFNNNetworkName(Network)+" ["+IntegerToString(Inputs)+":"+IntegerToString(nn_hidden1)+":"+
      IntegerToString(nn_hidden2)+"] +"+IntegerToString(FuturePredictionShift)+" / "+ModelSlot;
   IndicatorSetString(INDICATOR_SHORTNAME,short_name);
   contract=RFNNContract(_Symbol,_Period,Network,Inputs,nn_hidden1,nn_hidden2,FuturePredictionShift);
   FolderCreate(Directory);
   model_path=Directory+"\\"+ModelSlot+"_"+RFNNFileSymbol(_Symbol)+"_"+IntegerToString((int)_Period)+"_"+
      IntegerToString((int)Network)+"_"+IntegerToString(Inputs)+"_"+IntegerToString(nn_hidden1)+"_"+
      IntegerToString(nn_hidden2)+"_"+IntegerToString(FuturePredictionShift)+".rfnn";
   model_lock=FileOpen(model_path+".lock",FILE_READ|FILE_WRITE|FILE_BIN);
   if(model_lock==INVALID_HANDLE) { Print("RFNN: model slot is in use, or directory is not writable. Select another ModelSlot."); return INIT_FAILED; }
   if(Load && FileIsExist(model_path))
   {
      string error;
      trainer=RFNNLoad(model_path,contract,Network,Inputs,passes,train_mse,trained_through,error);
      if(trainer<=0) { Print("RFNN: ",error," / ",model_path); return INIT_FAILED; }
      predictor=RFNNClone(trainer); if(predictor<=0) return INIT_FAILED;
      ready=true; status_text="LOADED / live prediction ready";
      DN_SetMiniBatchSize(trainer,MiniBatch); DN_SetGradClip(trainer,5);
   }
   else trainer=RFNNCreate(Network,Inputs,nn_hidden1,nn_hidden2,MiniBatch);
   if(trainer<=0) return INIT_FAILED;
   inspect_shift=TI; wanted=AutoTrain; window_visible=ShowSlidingWindow;
   if(!EventSetMillisecondTimer(TMR)) return INIT_FAILED;
   UserInterface(); return INIT_SUCCEEDED;
}
int OnCalculate(const int rates_total,const int prev_calculated,const datetime &time[],const double &open[],
                const double &high[],const double &low[],const double &close[],const long &tick_volume[],
                const long &volume[],const int &spread[])
{
   ArraySetAsSeries(time,true); bar_count=rates_total; ResolveDisplay();
   if(prev_calculated==0) { ClearBuffers(); last_bar=0; RestartHistory(); }
   else for(int i=0;i<(int)MathMin(rates_total,rates_total-prev_calculated);i++) ClearAt(i);
   if(!RefreshMarket()) return 0;
   bool new_bar=(last_bar!=market[0].time);
   if(new_bar)
   {
      // Only a bar observed live may enter the online archive. Backfill is a different curve.
      if(last_bar!=0 && market[1].time==last_bar && ready)
      {
         double price,points; if(PredictAt(1,price,points)) NNHIS1ow[1]=points;
      }
      else if(bar_count>1) NNHIS1ow[1]=EMPTY_VALUE;
      last_bar=market[0].time; history_cursor=1; ObservedValues();
   }
   // MT5 does not deliver timer events to iCustom dependants. Ticks also service
   // the bounded work queue, so their live buffers and training still advance.
   BackgroundStep(); LiveProjection(); return rates_total;
}
void OnTimer()
{
   ResolveDisplay();
   if(RefreshMarket() && market[0].time==last_bar) { BackgroundStep(); LiveProjection(); }
   UserInterface(); if(display_chart>=0) ChartRedraw(display_chart);
}
void OnChartEvent(const int id,const long &lparam,const double &dparam,const string &sparam)
{
   if(id!=CHARTEVENT_OBJECT_CLICK || StringFind(sparam,prefix)!=0) return;
   ObjectSetInteger(display_chart,sparam,OBJPROP_STATE,false);
   string button=StringSubstr(sparam,StringLen(prefix));
   if(button=="BUTON")
   {
      wanted=!wanted;
      if(!wanted)
      {
         if(active) DN_StopTraining(trainer);
         if(preparing) { ReleaseBatch(); dataset_bar=0; }
         status_text="PAUSED / live prediction continues";
      }
      else status_text="STARTING";
   }
   else if(button=="SAVENN") SaveModel();
   else if(button=="RESET-NN")
   {
      wanted=false; reset_pending=true; if(active) DN_StopTraining(trainer);
      if(!active) ResetModel();
   }
   else if(button=="TI+") inspect_shift=(int)MathMin(inspect_shift+1,MathMax(0,bar_count-Inputs));
   else if(button=="TI-") inspect_shift=(int)MathMax(0,inspect_shift-1);
   else if(button=="WINDOW") window_visible=!window_visible;
   if(RefreshMarket()) { BackgroundStep(); LiveProjection(); }
   UserInterface(); if(display_chart>=0) ChartRedraw(display_chart);
}
void OnDeinit(const int reason)
{
   EventKillTimer();
   if(trainer>0) { DN_StopTraining(trainer); DN_Free(trainer); trainer=0; }
   // Save only a fully published snapshot, never the unfinished worker.
   if(ready && model_lock!=INVALID_HANDLE && reason!=REASON_INITFAILED && since_save>0) SaveModel();
   if(predictor>0) { DN_Free(predictor); predictor=0; }
   if(history_model>0) { DN_Free(history_model); history_model=0; }
   if(model_lock!=INVALID_HANDLE) { FileClose(model_lock); model_lock=INVALID_HANDLE; }
   if(prefix!="" && display_chart>=0) ObjectsDeleteAll(display_chart,prefix);
}
