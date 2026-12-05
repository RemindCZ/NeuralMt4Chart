#property copyright "Tomas Belak / remind.cz"
#property version   "1.00"
#property description "Read-only local market-data bridge for the NN-Remind Lazarus desktop. No trading functions."

input int InpHistoryBars=6000;
input int InpRefreshMilliseconds=250;
input string InpFolder="NNRemind";
datetime last_closed=0;
long last_tick_msc=0;
ulong last_tick_local=0;
bool observed_live_tick=false;
string history_token="";

bool WriteHistory()
{
   MqlRates rates[];
   ArraySetAsSeries(rates,false);
   int n=CopyRates(_Symbol,_Period,1,MathMax(400,InpHistoryBars),rates);
   if(n<400) return false;
   int f=FileOpen(InpFolder+"\\bars.tmp",FILE_WRITE|FILE_CSV|FILE_ANSI|FILE_COMMON,'\t',CP_UTF8);
   if(f==INVALID_HANDLE) return false;
   FileWrite(f,"<DATE>","<TIME>","<OPEN>","<HIGH>","<LOW>","<CLOSE>","<TICKVOL>","<VOL>","<SPREAD>");
   for(int i=0;i<n;i++)
      FileWrite(f,TimeToString(rates[i].time,TIME_DATE),TimeToString(rates[i].time,TIME_SECONDS),
                DoubleToString(rates[i].open,_Digits),DoubleToString(rates[i].high,_Digits),
                DoubleToString(rates[i].low,_Digits),DoubleToString(rates[i].close,_Digits),
                rates[i].tick_volume,rates[i].real_volume,rates[i].spread);
   FileFlush(f); FileClose(f);
   if(!FileMove(InpFolder+"\\bars.tmp",FILE_COMMON,InpFolder+"\\bars.csv",FILE_COMMON|FILE_REWRITE)) return false;
   last_closed=rates[n-1].time;
   history_token=_Symbol+"_"+IntegerToString((int)_Period)+"_"+IntegerToString(last_closed)+"_"+IntegerToString(n);
   return true;
}

void Publish()
{
   MqlTick tick;
   MqlRates current[];
   if(!SymbolInfoTick(_Symbol,tick) || CopyRates(_Symbol,_Period,0,1,current)!=1) return;
   if(tick.time_msc!=last_tick_msc) {
      if(last_tick_msc!=0) observed_live_tick=true;
      last_tick_msc=tick.time_msc; last_tick_local=GetTickCount64();
   }
   if(last_closed!=iTime(_Symbol,_Period,1) || history_token=="") if(!WriteHistory()) return;
   int f=FileOpen(InpFolder+"\\quote.tmp",FILE_WRITE|FILE_TXT|FILE_ANSI|FILE_COMMON,0,CP_UTF8);
   if(f==INVALID_HANDLE) return;
   string s="[bridge]\r\nformat=NNREMIND-1\r\nsymbol="+_Symbol+"\r\ntimeframe="+EnumToString(_Period)+
      "\r\nperiod_seconds="+IntegerToString(PeriodSeconds(_Period))+
      "\r\nconnected="+IntegerToString((int)TerminalInfoInteger(TERMINAL_CONNECTED))+
      "\r\ndemo="+IntegerToString(AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_DEMO ? 1:0)+
      "\r\nhistory_file=bars.csv\r\nhistory_token="+history_token+
      "\r\n[quote]\r\nbid="+DoubleToString(tick.bid,_Digits)+"\r\nask="+DoubleToString(tick.ask,_Digits)+
      "\r\nage_seconds="+DoubleToString(observed_live_tick ? (GetTickCount64()-last_tick_local)/1000.0 : 99999.0,3)+
      "\r\n[bar]\r\ntime="+IntegerToString(current[0].time)+
      "\r\nopen="+DoubleToString(current[0].open,_Digits)+"\r\nhigh="+DoubleToString(current[0].high,_Digits)+
      "\r\nlow="+DoubleToString(current[0].low,_Digits)+"\r\nclose="+DoubleToString(current[0].close,_Digits)+
      "\r\nvolume="+IntegerToString(current[0].tick_volume)+"\r\nspread="+IntegerToString(current[0].spread)+"\r\n";
   FileWriteString(f,s); FileFlush(f); FileClose(f);
   FileMove(InpFolder+"\\quote.tmp",FILE_COMMON,InpFolder+"\\quote.ini",FILE_COMMON|FILE_REWRITE);
   Comment("NN-Remind / read-only bridge\n",_Symbol," ",EnumToString(_Period),
           "\n",TerminalInfoString(TERMINAL_COMMONDATA_PATH),"\\Files\\",InpFolder,
           "\nClosed bars + current quote. No orders.");
}

int OnInit()
{
   if(StringFind(InpFolder,"..")>=0 || StringFind(InpFolder,"/")>=0 || StringFind(InpFolder,"\\")>=0) return INIT_PARAMETERS_INCORRECT;
   FolderCreate(InpFolder,FILE_COMMON);
   last_tick_local=GetTickCount64();
   EventSetMillisecondTimer(MathMax(100,InpRefreshMilliseconds));
   Publish();
   return INIT_SUCCEEDED;
}
void OnTimer() { Publish(); }
void OnTick() { }
void OnDeinit(const int reason) { EventKillTimer(); Comment(""); }
