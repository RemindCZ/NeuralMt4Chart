// REMIND.CZ / isolated H1 chart and synthetic ticks. No orders.
#property version "1.00"
string folder="RFNN_TrendTest",symbol;
int file=INVALID_HANDLE,checks=0,failures=0;
void Check(const bool ok,const string message)
{
   checks++; if(!ok) failures++;
   FileWrite(file,(ok ? "PASS " : "FAIL ")+message); FileFlush(file);
}
void Run()
{
   symbol="RFNN_QA_"+IntegerToString((long)GetTickCount64());
   Check(CustomSymbolCreate(symbol,"RFNN tests"),"isolated symbol");
   CustomSymbolSetInteger(symbol,SYMBOL_DIGITS,3);
   CustomSymbolSetDouble(symbol,SYMBOL_POINT,.001);
   CustomSymbolSetDouble(symbol,SYMBOL_TRADE_TICK_SIZE,.001);
   MqlRates r[]; int n=3011; ArrayResize(r,n); ZeroMemory(r);
   for(int i=0;i<n;i++)
   {
      r[i].time=D'2025.01.01'+i*3600; r[i].open=(i==0 ? 100 : r[i-1].close);
      r[i].close=NormalizeDouble(100+.012*i+.37*MathSin(i*.083)+.25*MathSin(i*.161)+.09*MathSin(i*.63),3);
      r[i].high=MathMax(r[i].open,r[i].close)+.04; r[i].low=MathMin(r[i].open,r[i].close)-.04;
      r[i].tick_volume=150; r[i].spread=10;
   }
   Check(CustomRatesReplace(symbol,0,LONG_MAX,r)==n,"3011 OHLC observations");
   Check(SymbolSelect(symbol,true),"synthetic feed");
   long chart=ChartOpen(symbol,PERIOD_H1);
   Check(chart>0,"new H1 chart"); if(chart==0) return;
   ChartSetInteger(chart,CHART_MODE,CHART_CANDLES); ChartSetInteger(chart,CHART_SCALE,1);
   ChartSetInteger(chart,CHART_SHOW_GRID,false); ChartSetInteger(chart,CHART_SHOW_TRADE_LEVELS,false);
   ChartSetInteger(chart,CHART_SHOW_VOLUMES,CHART_VOLUME_HIDE);
   ChartSetInteger(chart,CHART_COLOR_BACKGROUND,C'14,20,29'); ChartSetInteger(chart,CHART_COLOR_FOREGROUND,clrSilver);
   ChartSetInteger(chart,CHART_COLOR_CHART_UP,clrMediumAquamarine); ChartSetInteger(chart,CHART_COLOR_CHART_DOWN,clrSalmon);
   ChartSetInteger(chart,CHART_COLOR_CANDLE_BULL,clrMediumAquamarine); ChartSetInteger(chart,CHART_COLOR_CANDLE_BEAR,clrSalmon);
   int h=iCustom(symbol,PERIOD_H1,"RFNN\\RFNN_Trend_H1",true,true,false);
   Check(h!=INVALID_HANDLE,"load EX5"); if(h==INVALID_HANDLE) return;
   Check(ChartIndicatorAdd(chart,0,h),"attach to main chart");
   double live[1]; bool ok=false;
   for(int j=0;j<160 && !IsStopped() && !ok;j++)
   {
      Sleep(100);
      ok=CopyBuffer(h,8,0,1,live)==1 && live[0]!=EMPTY_VALUE && live[0]>0 && MathIsValidNumber(live[0]);
   }
   Check(ok,"first CUDA forecast"); if(!ok) return;
   double was=live[0],entry[],sl[],tp[],risk[],sig[],rating[1];
   ok=CopyBuffer(h,3,0,n,entry)==n && CopyBuffer(h,4,0,n,sl)==n && CopyBuffer(h,5,0,n,tp)==n &&
      CopyBuffer(h,7,0,n,risk)==n && CopyBuffer(h,9,0,n,sig)==n && CopyBuffer(h,6,0,1,rating)==1;
   Check(ok,"paper buffers"); if(!ok) return;
   bool levels=true; int count=0;
   for(int i=2424;i<n;i++) if(sig[i]==1 || sig[i]==-1)
   {
      count++;
      if(entry[i]!=r[i].open || risk[i]>.75 || risk[i]<=0 || sl[i]>=entry[i] ||
         MathAbs((tp[i]-entry[i])/(entry[i]-sl[i])-3)>1.e-7) levels=false;
   }
   Check(count>0 && levels,"long entries with 1 to 3 levels and bounded exposure");
   MqlTick t[1]; ZeroMemory(t);
   t[0].time=r[n-1].time+900; t[0].time_msc=(long)t[0].time*1000;
   t[0].bid=r[n-1].close+.08; t[0].ask=t[0].bid+.01; t[0].last=t[0].bid;
   t[0].volume=1; t[0].volume_real=1; t[0].flags=TICK_FLAG_BID|TICK_FLAG_ASK|TICK_FLAG_LAST|TICK_FLAG_VOLUME;
   Check(CustomTicksAdd(symbol,t)==1,"one tick in current H1");
   ok=false;
   for(int j=0;j<80 && !IsStopped() && !ok;j++)
   { Sleep(100); ok=CopyBuffer(h,8,0,1,live)==1 && live[0]!=EMPTY_VALUE && MathAbs(live[0]-was)>1.e-7; }
   Check(ok,"forecast updates on tick");
   double now[1]; Check(CopyBuffer(h,6,0,1,now)==1 && now[0]==rating[0],"closed trend frozen on tick");
   Check(ChartSaveTemplate(chart,"RFNN_Trend_Test_View.tpl"),"save layout");
   IndicatorRelease(h);
   Check(ChartApplyTemplate(chart,"RFNN_Trend_Test_View.tpl"),"reload as chart indicator");
   for(int j=0;j<120 && !IsStopped() && ObjectFind(chart,"RFNN_TR1_curve2_pt")<0;j++) Sleep(100);
   Check(ObjectFind(chart,"RFNN_TR1_panel")==0 && ObjectFind(chart,"RFNN_TR1_toggle")==0,"status panel and button");
   Check(ObjectFind(chart,"RFNN_TR1_curve0")==0 && ObjectFind(chart,"RFNN_TR1_curve1")==0 &&
         ObjectFind(chart,"RFNN_TR1_curve2_pt")==0,"all three projections");
   ChartRedraw(chart); Sleep(400);
   Check(ChartScreenShot(chart,folder+"\\preview.png",1440,800,ALIGN_RIGHT),"capture preview");
   Sleep(700);
   ChartClose(chart); Sleep(400);
   SymbolSelect(symbol,false); CustomSymbolDelete(symbol);
}
void OnStart()
{
   FolderCreate(folder); file=FileOpen(folder+"\\report.txt",FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(file==INVALID_HANDLE) return;
   Run();
   FileWrite(file,"RESULT checks="+IntegerToString(checks)+" failures="+IntegerToString(failures));
   FileClose(file);
}
