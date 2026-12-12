#property copyright "REMIND.CZ"
#property version "1.00"
#include "..\RFNN_RemindCore.mqh"

int failures=0,checks=0,report=INVALID_HANDLE;
string test_dir="RFNN_Smoke",test_symbol="RFNN_CHECK";
void Check(bool ok,string name)
{
   checks++; if(!ok) failures++;
   string line=(ok ? "PASS " : "FAIL ")+name;
   Print(line); if(report!=INVALID_HANDLE) { FileWrite(report,line); FileFlush(report); }
}
void Features()
{
   MqlRates r[]; ArrayResize(r,16); ArraySetAsSeries(r,true);
   for(int i=0;i<16;i++)
   {
      r[i].open=100+i; r[i].high=102+i; r[i].low=99+i; r[i].close=101+i; r[i].tick_volume=100+i;
   }
   double x[],again[],lo,span,lo2,span2,target;
   ArrayResize(x,20); ArrayResize(again,20);
   Check(RFNNWindow(r,4,4,x,0,lo,span),"four complete OHLCV tuples");
   Check(MathAbs(x[0]-(r[7].open-lo)/span)<1e-12 && MathAbs(x[18]-(r[4].close-lo)/span)<1e-12,"oldest-first layout and last close");
   Check(x[4]>0 && x[9]>0 && x[14]>0 && x[19]>0,"volume is not truncated to zero");
   Check(RFNNTarget(r,4,2,span,target) && MathAbs(target+2/span)<1e-12,"target delta and horizon");
   Check(!RFNNTarget(r,2,2,span,target),"forming target is excluded");
   r[0].high=999999; r[1].low=-99999; r[2].close=555;
   Check(RFNNWindow(r,4,4,again,0,lo2,span2),"window after future perturbation");
   bool same=(lo==lo2 && span==span2);
   for(int k=0;k<20;k++) same=same && x[k]==again[k];
   Check(same,"no future data in inputs or normalization");
   for(int i=0;i<16;i++) { r[i].open=1; r[i].high=1; r[i].low=1; r[i].close=1; r[i].tick_volume=0; }
   Check(RFNNWindow(r,4,4,x,0,lo,span) && span>0,"flat zero-volume window");
   same=true; for(int k=0;k<20;k++) same=same && MathIsValidNumber(x[k]);
   Check(same,"flat-window outputs finite");
   Check(!RFNNWindow(r,14,4,x,0,lo,span),"history bounds checked");
   Check(!RFNNWindow(r,4,4,x,1,lo,span),"destination bounds checked");
   Check(!RFSafeComponent("..") && !RFSafeComponent("C:\\NN") && RFSafeComponent("models"),"sandbox path validation");
}
void NetworkTest(const ENUM_RFNN_NETWORK kind)
{
   string label=RFNNNetworkName(kind); int width=20,n=48;
   double x[],target[],before[],after[]; ArrayResize(x,n*width); ArrayResize(target,n); ArrayResize(before,n); ArrayResize(after,n);
   for(int i=0;i<n;i++)
   {
      for(int j=0;j<width;j++) x[i*width+j]=0.5+0.35*MathSin(i*0.17+j*0.2);
      target[i]=0.2*x[i*width+18]-0.1;
   }
   int h=RFNNCreate(kind,4,8,0,16); Check(h>0,label+" create"); if(h<=0) return;
   Check(DN_PredictBatch(h,x,n,width,0,before)==1,label+" initial inference");
   Check(DN_LoadBatch(h,x,target,n,width,1,0)==1,label+" load batch");
   int live=RFNNClone(h); Check(live>0,label+" immutable live snapshot");
   if(live<=0) { DN_Free(h); return; }
   Check(DN_TrainAsync(h,100,0,0.005,0)==1,label+" async training");
   ulong started=GetTickCount64();
   Check(DN_PredictBatch(live,x,n,width,0,after)==1,label+" live prediction during worker execution");
   Check(GetTickCount64()-started<5000,label+" live call returns promptly");
   bool stable=true; for(int i=0;i<n;i++) stable=stable && MathAbs(before[i]-after[i])<1e-8;
   Check(stable,label+" worker cannot mutate live weights");
   while(DN_GetTrainingStatus(h)==1 && GetTickCount64()-started<60000 && !IsStopped()) Sleep(10);
   Check(DN_GetTrainingStatus(h)==2,label+" async completion");
   if(DN_GetTrainingStatus(h)!=2) { DN_StopTraining(h); DN_Free(h); DN_Free(live); return; }
   double mse; int epochs; DN_GetTrainingResult(h,mse,epochs);
   Check(epochs>0 && MathIsValidNumber(mse),label+" completed epoch and finite MSE");
   Check(DN_PredictBatch(h,x,n,width,0,after)==1,label+" trained inference");
   double first=0,last=0;
   for(int i=0;i<n;i++) { first+=MathPow(before[i]-target[i],2); last+=MathPow(after[i]-target[i],2); }
   Check(last<first,label+" learned synthetic relation (not a trading test)");
   DN_Free(live); live=RFNNClone(h);
   Check(live>0 && DN_PredictBatch(live,x,n,width,0,before)==1,label+" publish trained snapshot");
   stable=true; for(int i=0;i<n;i++) stable=stable && MathAbs(before[i]-after[i])<1e-8;
   Check(stable,label+" snapshot prediction parity");
   string schema=RFNNContract(test_symbol,PERIOD_H1,kind,4,8,0,2),error;
   string path=test_dir+"\\visual_"+test_symbol+"_16385_"+IntegerToString((int)kind)+"_4_8_0_2.rfnn";
   Check(RFNNSave(path,h,schema,epochs,mse,D'2026.01.05',error),label+" save checkpoint "+error);
   long saved_passes=0; double saved_mse=0; datetime saved_time=0;
   int restored=RFNNLoad(path,schema,kind,4,saved_passes,saved_mse,saved_time,error);
   Check(restored>0 && saved_passes==epochs && saved_time==D'2026.01.05',label+" load checkpoint and provenance");
   if(restored>0)
   {
      Check(DN_PredictBatch(restored,x,n,width,0,before)==1,label+" restored inference");
      stable=true; for(int i=0;i<n;i++) stable=stable && MathAbs(before[i]-after[i])<1e-8;
      Check(stable,label+" restored prediction parity"); DN_Free(restored);
   }
   restored=RFNNLoad(path,schema+"wrong horizon",kind,4,saved_passes,saved_mse,saved_time,error);
   Check(restored==0,label+" wrong model contract rejected"); if(restored>0) DN_Free(restored);
   if(live>0) DN_Free(live); DN_Free(h);
}
void IndicatorTest()
{
   if(!SymbolInfoInteger(test_symbol,SYMBOL_CUSTOM)) Check(CustomSymbolCreate(test_symbol,"RFNN tests"),"custom test symbol");
   CustomSymbolSetInteger(test_symbol,SYMBOL_DIGITS,5); CustomSymbolSetDouble(test_symbol,SYMBOL_POINT,0.00001);
   CustomSymbolSetDouble(test_symbol,SYMBOL_TRADE_TICK_SIZE,0.00001);
   MqlRates r[]; ArrayResize(r,360);
   for(int i=0;i<360;i++)
   {
      r[i].time=D'2026.01.05'+i*3600; r[i].open=(i==0 ? 1.5 : r[i-1].close);
      r[i].close=1.5+0.002*MathSin(i*0.17)+0.001*MathSin(i*0.041);
      r[i].high=MathMax(r[i].open,r[i].close)+0.0002; r[i].low=MathMin(r[i].open,r[i].close)-0.0002;
      r[i].tick_volume=100+i%30; r[i].spread=10;
   }
   Check(CustomRatesReplace(test_symbol,0,LONG_MAX,r)==360,"360 synthetic OHLC bars");
   Check(SymbolSelect(test_symbol,true),"select test symbol");
   long chart=ChartOpen(test_symbol,PERIOD_H1); Check(chart>0,"open isolated test chart"); if(chart==0) return;
   ChartSetInteger(chart,CHART_MODE,CHART_CANDLES); ChartSetInteger(chart,CHART_SHIFT,true);
   ChartSetDouble(chart,CHART_SHIFT_SIZE,30); ChartSetInteger(chart,CHART_SHOW_GRID,false);
   ChartSetInteger(chart,CHART_COLOR_BACKGROUND,clrBlack); ChartSetInteger(chart,CHART_COLOR_FOREGROUND,clrSilver);
   ChartSetInteger(chart,CHART_COLOR_CANDLE_BULL,clrLime); ChartSetInteger(chart,CHART_COLOR_CANDLE_BEAR,clrWhite);
   int indicator=iCustom(test_symbol,PERIOD_H1,"RFNN\\RFNN_Remind",test_dir,200.0,0.0,4,8,0,2,64,100,true,0,clrGray,
      20,0,0,RFNN_BPN,0.003,16,2,false,16,"visual",120,true,true,true,80,false);
   Check(indicator!=INVALID_HANDLE,"indicator handle"); if(indicator==INVALID_HANDLE) return;
   Check(ChartIndicatorAdd(chart,1,indicator),"attach original separate-window presentation");
   double price[1]; bool got=false; ulong start=GetTickCount64();
   while(!got && GetTickCount64()-start<20000 && !IsStopped())
   { Sleep(100); got=CopyBuffer(indicator,8,0,1,price)==1 && price[0]!=EMPTY_VALUE && MathIsValidNumber(price[0]); }
   Check(got,"initial live price buffer with training paused");
   double old=(got ? price[0] : 0);
   MqlTick tick[1]; ZeroMemory(tick);
   tick[0].time=r[359].time+1800; tick[0].time_msc=(long)tick[0].time*1000;
   tick[0].bid=r[359].close+0.0003; tick[0].ask=tick[0].bid+0.0001; tick[0].last=tick[0].bid;
   tick[0].volume=1; tick[0].volume_real=1; tick[0].flags=TICK_FLAG_BID|TICK_FLAG_ASK|TICK_FLAG_LAST|TICK_FLAG_VOLUME;
   Check(CustomTicksAdd(test_symbol,tick)==1,"new market tick");
   bool moved=false; start=GetTickCount64();
   while(!moved && GetTickCount64()-start<10000 && !IsStopped())
   { Sleep(100); moved=CopyBuffer(indicator,8,0,1,price)==1 && price[0]!=EMPTY_VALUE && MathAbs(price[0]-old)>1e-9; }
   Check(moved,"live prediction changes on a new tick while training is paused");
   tick[0].time+=3600; tick[0].time_msc=(long)tick[0].time*1000;
   tick[0].bid+=0.0002; tick[0].ask=tick[0].bid+0.0001; tick[0].last=tick[0].bid;
   Check(CustomTicksAdd(test_symbol,tick)==1,"tick opens a new bar");
   double archived[1]; bool captured=false; start=GetTickCount64();
   while(!captured && GetTickCount64()-start<10000 && !IsStopped())
   { Sleep(100); captured=CopyBuffer(indicator,0,-1,1,archived)==1 && archived[0]!=EMPTY_VALUE; }
   Check(captured,"closed-bar forecast captured in online archive (plot shift respected)");
   double frozen=(captured ? archived[0] : 0);
   tick[0].time+=30; tick[0].time_msc=(long)tick[0].time*1000;
   tick[0].bid+=0.0002; tick[0].ask=tick[0].bid+0.0001; tick[0].last=tick[0].bid;
   Check(CustomTicksAdd(test_symbol,tick)==1,"another tick in the current bar"); Sleep(300);
   Check(CopyBuffer(indicator,0,-1,1,archived)==1 && captured && archived[0]==frozen,"closed online forecast remains frozen");
   bool line=false,point=false,window=false;
   for(int k=ObjectsTotal(chart)-1;k>=0;k--)
   {
      string name=ObjectName(chart,k);
      if(StringFind(name,"RFNN_")!=0) continue;
      if(StringSubstr(name,StringLen(name)-5)=="_live") line=true;
      if(StringSubstr(name,StringLen(name)-7)=="_target") point=true;
      if(StringSubstr(name,StringLen(name)-6)=="_Input") window=true;
   }
   Check(line && point && window,"live gold projection, target and input window on price chart");
   // Native chart attachment also verifies the timer independently of market ticks.
   Check(ChartSaveTemplate(chart,"RFNN_Port_Test_View.tpl"),"save native indicator view");
   IndicatorRelease(indicator);
   Check(ChartApplyTemplate(chart,"RFNN_Port_Test_View.tpl"),"reattach as a native chart indicator");
   bool history_complete=false; start=GetTickCount64();
   while(!history_complete && GetTickCount64()-start<10000 && !IsStopped())
   {
      Sleep(100);
      for(int k=ObjectsTotal(chart)-1;k>=0;k--)
      {
         string name=ObjectName(chart,k);
         if(StringFind(name,"RFNN_")==0 && StringFind(name,"_history_80")>0) history_complete=true;
      }
   }
   Check(history_complete,"native timer completes price history with no new ticks");
   int targets=0,buttons=0;
   for(int k=ObjectsTotal(chart)-1;k>=0;k--)
   {
      string name=ObjectName(chart,k); if(StringFind(name,"RFNN_")!=0) continue;
      if(StringSubstr(name,StringLen(name)-7)=="_target") targets++;
      if(StringSubstr(name,StringLen(name)-6)=="_BUTON") buttons++;
   }
   Check(targets==1 && buttons==1,"template reload leaves exactly one target and one control panel");
   ChartRedraw(chart); Sleep(300);
   Check(ChartScreenShot(chart,test_dir+"\\RFNN-preview.png",1280,800,ALIGN_RIGHT),"visual preview capture");
   // Keep the chart for manual review; this fixture never sends an order.
}
void OnStart()
{
   // Close only charts created by an earlier run of this synthetic fixture.
   for(long c=ChartFirst();c>=0;)
   { long next=ChartNext(c); if(StringFind(ChartSymbol(c),"RFNN_CHECK")==0) ChartClose(c); c=next; }
   Sleep(300);
   // Each run owns a fresh tick sequence; CustomTicksAdd forbids replaying older
   // ticks over a prior run's last quote, even when OHLC history was replaced.
   test_symbol="RFNN_CHECK_"+IntegerToString((long)GetTickCount64());
   FolderCreate(test_dir); report=FileOpen(test_dir+"\\report.txt",FILE_WRITE|FILE_TXT|FILE_ANSI);
   Check(DN_GetVersion()>=20300,"REMIND.CZ DLL version");
   Features();
   for(int family=0;family<4 && !IsStopped();family++) NetworkTest((ENUM_RFNN_NETWORK)family);
   IndicatorTest();
   string summary="RESULT checks="+IntegerToString(checks)+" failures="+IntegerToString(failures);
   Print(summary); if(report!=INVALID_HANDLE) { FileWrite(report,summary); FileClose(report); }
}
