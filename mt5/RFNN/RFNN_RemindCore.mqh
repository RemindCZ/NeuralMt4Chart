#ifndef RFNN_REMIND_CORE_MQH
#define RFNN_REMIND_CORE_MQH
#include "MQL5GPULibrary.mqh"

enum ENUM_RFNN_NETWORK { RFNN_BPN=0, RFNN_LSTM=1, RFNN_GRU=2, RFNN_RNN=3 };
#define RFNN_FEATURES 5
#define RFNN_FILE_MAGIC 1380339249
#define RFNN_FILE_VERSION 1
#define RFNN_MAX_STATE (128*1024*1024)

string RFNNLibraryError()
{
   short message[1024]; DN_GetError(message,1024);
   string result="";
   for(int k=0;k<1024 && message[k]!=0;k++) result+=ShortToString((ushort)message[k]);
   return result;
}
string RFNNNetworkName(const ENUM_RFNN_NETWORK kind)
{
   if(kind==RFNN_LSTM) return "LSTM";
   if(kind==RFNN_GRU) return "GRU";
   if(kind==RFNN_RNN) return "Elman RNN";
   return "BPN / Dense";
}

// rates[] MUST be a series: 0 is the forming bar. The DLL sees oldest -> newest.
// Bounds and volume scaling belong to THIS window. Tomorrow does not normalize today.
bool RFNNWindow(const MqlRates &rates[],const int origin,const int bars,
                double &x[],const int offset,double &lo,double &span)
{
   int total=ArraySize(rates);
   if(origin<0 || bars<1 || origin>total-bars || offset<0 ||
      (long)offset+(long)bars*RFNN_FEATURES>ArraySize(x)) return false;
   lo=rates[origin].low; double hi=rates[origin].high,volume_scale=1;
   for(int k=origin;k<origin+bars;k++)
   {
      if(!MathIsValidNumber(rates[k].open) || !MathIsValidNumber(rates[k].high) ||
         !MathIsValidNumber(rates[k].low) || !MathIsValidNumber(rates[k].close) ||
         rates[k].low>rates[k].high || rates[k].tick_volume<0) return false;
      lo=MathMin(lo,rates[k].low); hi=MathMax(hi,rates[k].high);
      volume_scale=MathMax(volume_scale,MathLog(1.0+(double)rates[k].tick_volume));
   }
   span=MathMax(hi-lo,MathMax(1e-12,MathAbs(rates[origin].close)*1e-8));
   for(int t=0;t<bars;t++)
   {
      int i=origin+bars-1-t,b=offset+t*RFNN_FEATURES;
      x[b]=(rates[i].open-lo)/span; x[b+1]=(rates[i].high-lo)/span;
      x[b+2]=(rates[i].low-lo)/span; x[b+3]=(rates[i].close-lo)/span;
      x[b+4]=MathLog(1.0+(double)rates[i].tick_volume)/volume_scale;
   }
   return true;
}
bool RFNNTarget(const MqlRates &rates[],const int origin,const int horizon,
                const double span,double &target)
{
   // shift 0 has not closed. A training target must be known completely.
   if(horizon<1 || origin-horizon<1 || origin>=ArraySize(rates) || span<=0) return false;
   target=(rates[origin-horizon].close-rates[origin].close)/span;
   return MathIsValidNumber(target);
}

int RFNNCreate(const ENUM_RFNN_NETWORK kind,const int bars,const int hidden1,
               const int hidden2,const int minibatch)
{
   int h=DN_Create(); if(h<=0) return 0;
   int features=(kind==RFNN_BPN ? bars*RFNN_FEATURES : RFNN_FEATURES);
   int sequence=(kind==RFNN_BPN ? 1 : bars);
   int node_type=3,activation=1;
   if(kind!=RFNN_BPN) { node_type=(int)kind-1; activation=0; }
   int parents[1]={-1};
   bool ok=(DN_BeginGraph(h,features,sequence)==1);
   int node=-1;
   if(ok) node=DN_AddGraphNode(h,node_type,hidden1,activation,0,parents,1,0);
   ok=ok && node>=0;
   if(ok && hidden2>0)
   {
      parents[0]=node;
      node=DN_AddGraphNode(h,node_type,hidden2,activation,0,parents,1,0); ok=(node>=0);
   }
   if(ok) ok=(DN_SetGraphOutput(h,node,1)==1 && DN_SetMiniBatchSize(h,minibatch)==1 && DN_SetGradClip(h,5)==1);
   if(!ok) { Print("RFNN create: ",RFNNLibraryError()); DN_Free(h); return 0; }
   return h;
}
bool RFNNState(const int handle,char &state[])
{
   int count=DN_SaveState(handle);
   if(count<2 || count>RFNN_MAX_STATE || ArrayResize(state,count)!=count) return false;
   if(DN_GetState(handle,state,count)!=1) return false;
   return state[count-1]==0;
}
int RFNNClone(const int handle)
{
   char state[]; if(!RFNNState(handle,state)) return 0;
   int clone=DN_Create(); if(clone<=0) return 0;
   if(DN_LoadState(clone,state)!=1) { DN_Free(clone); return 0; }
   return clone;
}
// The contract binds preprocessing, market, period, architecture AND horizon.
string RFNNContract(const string symbol,const ENUM_TIMEFRAMES frame,const ENUM_RFNN_NETWORK kind,
                     const int bars,const int hidden1,const int hidden2,const int horizon)
{
   return "RFNN1|OHLC_WINDOW_0_1_LOG_TICKVOLUME|DELTA_CLOSE_OVER_SPAN|OLDEST_FIRST|"+
          symbol+"|"+IntegerToString((int)frame)+"|"+IntegerToString((int)kind)+"|"+
          IntegerToString(bars)+"|"+IntegerToString(hidden1)+"|"+IntegerToString(hidden2)+"|"+IntegerToString(horizon);
}
bool RFSafeComponent(const string name)
{
   if(StringLen(name)<1 || StringLen(name)>80 || name=="." || name=="..") return false;
   for(int i=0;i<StringLen(name);i++)
   {
      ushort c=StringGetCharacter(name,i);
      if(c<32 || StringFind("\\/:*?\"<>|",ShortToString(c))>=0) return false;
   }
   return StringGetCharacter(name,StringLen(name)-1)!='.' && StringGetCharacter(name,StringLen(name)-1)!=' ';
}
string RFNNFileSymbol(string symbol)
{
   for(int k=0;k<StringLen(symbol);k++)
      if(StringFind("\\/:*?\"<>|",StringSubstr(symbol,k,1))>=0) StringSetCharacter(symbol,k,'_');
   return symbol;
}

bool RFNNSave(const string path,const int handle,const string model_contract,const long total_passes,
              const double mse,const datetime model_through,string &error)
{
   char state[]; if(!RFNNState(handle,state)) { error="Serializace: "+RFNNLibraryError(); return false; }
   uchar meta[]; int meta_size=StringToCharArray(model_contract,meta,0,-1,CP_UTF8);
   string temp=path+".writing";
   int f=FileOpen(temp,FILE_WRITE|FILE_BIN);
   if(f==INVALID_HANDLE) { error="Nelze zapsat "+temp+" / "+IntegerToString(GetLastError()); return false; }
   bool ok=(FileWriteInteger(f,RFNN_FILE_MAGIC,INT_VALUE)==4 && FileWriteInteger(f,RFNN_FILE_VERSION,INT_VALUE)==4 &&
            FileWriteInteger(f,meta_size,INT_VALUE)==4 && FileWriteArray(f,meta,0,meta_size)==(uint)meta_size &&
            FileWriteLong(f,total_passes)==8 && FileWriteDouble(f,mse)==8 && FileWriteLong(f,(long)model_through)==8 &&
            FileWriteInteger(f,ArraySize(state),INT_VALUE)==4 && FileWriteArray(f,state,0,ArraySize(state))==(uint)ArraySize(state));
   FileFlush(f); FileClose(f);
   if(!ok) { error="Neuplny zapis checkpointu"; return false; }
   if(FileIsExist(path) && !FileCopy(path,0,path+".bak",FILE_REWRITE))
      { error="Nelze vytvorit zalohu modelu"; return false; }
   if(!FileMove(temp,0,path,FILE_REWRITE)) { error="Nelze dokoncit zapis modelu"; return false; }
   return true;
}
int RFNNLoad(const string path,const string model_contract,const ENUM_RFNN_NETWORK kind,const int bars,
             long &total_passes,double &mse,datetime &model_through,string &error)
{
   int f=FileOpen(path,FILE_READ|FILE_BIN); if(f==INVALID_HANDLE) { error="Nelze otevrit "+path; return 0; }
   bool ok=(FileReadInteger(f,INT_VALUE)==RFNN_FILE_MAGIC && FileReadInteger(f,INT_VALUE)==RFNN_FILE_VERSION);
   int meta_size=FileReadInteger(f,INT_VALUE); uchar meta[];
   ok=ok && meta_size>1 && meta_size<4096;
   if(ok) { ArrayResize(meta,meta_size); ok=(FileReadArray(f,meta,0,meta_size)==(uint)meta_size); }
   if(ok) ok=(CharArrayToString(meta,0,meta_size-1,CP_UTF8)==model_contract && meta[meta_size-1]==0);
   long read_passes=0,read_time=0; double read_mse=0; char state[];
   if(ok)
   {
      read_passes=FileReadLong(f); read_mse=FileReadDouble(f); read_time=FileReadLong(f);
      int count=FileReadInteger(f,INT_VALUE);
      ok=(read_passes>0 && MathIsValidNumber(read_mse) && read_mse>=0 && read_time>0 && count>1 && count<=RFNN_MAX_STATE &&
          (long)FileSize(f)-(long)FileTell(f)==count);
      if(ok) { ArrayResize(state,count); ok=(FileReadArray(f,state,0,count)==(uint)count && state[count-1]==0); }
   }
   FileClose(f);
   if(!ok) { error="Poskozeny model nebo jiny trh / timeframe / topologie / normalizace"; return 0; }
   int h=DN_Create();
   if(h<=0 || DN_LoadState(h,state)!=1)
   { if(h>0) DN_Free(h); error="Nacteni DLL stavu: "+RFNNLibraryError(); return 0; }
   int features=(kind==RFNN_BPN ? bars*RFNN_FEATURES : RFNN_FEATURES),sequence=(kind==RFNN_BPN ? 1 : bars);
   if(DN_GetInputDim(h)!=features || DN_GetSequenceLength(h)!=sequence || DN_GetOutputDim(h)!=1)
   { DN_Free(h); error="Nesouhlasi rozmery ulozene site"; return 0; }
   total_passes=read_passes; mse=read_mse; model_through=(datetime)read_time;
   return h;
}
#endif
