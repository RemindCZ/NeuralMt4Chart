#ifndef RFNN_TREND_CORE
#define RFNN_TREND_CORE

// EURAUD H1 training, January 2011 to December 2019. The 96-bar risk
// estimate sizes a position. The direction comes from three closed returns.
#define RT_WARMUP 2424
#define RT_HORIZON 96
#define RT_THRESHOLD 2.0
#define RT_FEATURES 14

struct RTTrade
{
   int side;
   int origin;
   double entry;
   double stop;
   double take;
   double exposure;
};

// Arrays run from past to present. Prefix element i excludes bar i.
double RTP[],RTSum[],RTMove[],RTFourier24[120],RTFourier48[120];

void RTSetup()
{
   for(int k=0;k<120;k++)
   {
      RTFourier24[k]=0; RTFourier48[k]=0;
      for(int j=1;j<=3;j++)
      {
         double f=2*3.141592653589793*j/120;
         double last=MathCos(f*(k-119));
         RTFourier24[k]+=(MathCos(f*(k-119-24))-last)/60;
         RTFourier48[k]+=(MathCos(f*(k-119-48))-last)/60;
      }
   }
}

bool RTReserve(const int count)
{
   return ArrayResize(RTP,count)==count && ArrayResize(RTSum,count+1)==count+1 &&
          ArrayResize(RTMove,count+1)==count+1;
}

void RTAppend(const int i,const double price)
{
   if(i==0) { RTSum[0]=0; RTMove[0]=0; }
   RTP[i]=MathLog(price)*10000;
   RTSum[i+1]=RTSum[i]+RTP[i];
   RTMove[i+1]=RTMove[i]+(i==0 ? 0.0 : MathAbs(RTP[i]-RTP[i-1]));
}

double RTMean(const int i,const int k) { return (RTSum[i]-RTSum[i-k])/k; }
double RTScale(const int i,const int k,const double floorValue)
{
   return MathMax(floorValue,1.25*(RTMove[i]-RTMove[i-k])/k);
}

double RTChange(const int i,const int k) { return (RTP[i-1]-RTP[i-1-k])/MathSqrt(k); }

int RTDirection(const int i,const int hour,const bool continuous,const double opening,
                const double previous,double &rating)
{
   double a=RTChange(i,120), b=RTChange(i,480), c=RTChange(i,1200);
   rating=(a+b+c)/(3*RTScale(i,480,5.0));
   if(!continuous || hour<3 || hour>20 ||
      MathAbs(opening/previous-1)*10000>0.5*RTScale(i,120,5.0)) return 0;
   if(rating>=RT_THRESHOLD && a>0 && b>0 && c>0) return 1;
   if(rating<=-RT_THRESHOLD && a<0 && b<0 && c<0) return -1;
   return 0;
}

double RTFeatures(const int i,double &x[])
{
   double vol=RTScale(i,120,5.0);
   double stretch=(RTP[i-25]-RTMean(i-24,2400))/(RTScale(i-24,120,5.0)*MathSqrt(800.0));
   double orientation=(stretch>=0 ? -1.0 : 1.0);
   int changes[5]={6,24,96,240,1200};
   int averages[3]={240,1200,2400};
   for(int j=0;j<5;j++) x[j]=orientation*RTChange(i,changes[j])/vol;
   for(int j=0;j<3;j++)
   {
      int width=averages[j];
      x[5+j]=orientation*(RTP[i-1]-RTMean(i,width))/(vol*MathSqrt(width/3.0));
   }
   x[8]=MathAbs(stretch);
   double a=0,b=0;
   for(int k=0;k<120;k++) { a+=RTP[i-120+k]*RTFourier24[k]; b+=RTP[i-120+k]*RTFourier48[k]; }
   x[9]=orientation*a/(vol*MathSqrt(24.0));
   x[10]=orientation*b/(vol*MathSqrt(48.0));
   x[11]=MathLog(vol/10);
   x[12]=MathLog(RTScale(i,24,2.0)/vol);
   x[13]=MathLog(RTScale(i,480,2.0)/vol);
   for(int j=0;j<RT_FEATURES;j++) x[j]=MathMax(-4.0,MathMin(4.0,x[j]))/2;
   return orientation;
}

double RTDistance(const int i,const double adjustment)
{
   return RTScale(i,120,5.0)*MathExp(.5*MathMax(-.7,MathMin(.7,adjustment)))*MathSqrt(RT_HORIZON);
}

void RTEnter(RTTrade &pos,const int i,const int direction,const double entry,const double distance)
{
   pos.origin=i; pos.side=direction; pos.entry=entry;
   pos.stop=entry*(1-direction*distance/10000);
   pos.take=entry*(1+3*direction*distance/10000);
   pos.exposure=MathMin(.75,50.0/distance);
}

// Gaps at the stop fill at the first bid, TP receives no windfall.
// On a double touch the stop wins. Optimism is not a tick history.
int RTExit(const RTTrade &pos,const int i,const double opening,const double high,
           const double low,double &fill)
{
   int d=pos.side;
   if(d==0) return 0;
   if(d*(opening-pos.stop)<=0) { fill=opening; return -1; }
   if(d*(opening-pos.take)>=0) { fill=pos.take; return 1; }
   if(i-pos.origin>=RT_HORIZON) { fill=opening; return 2; }
   if(d*((d>0 ? low : high)-pos.stop)<=0) { fill=pos.stop; return -1; }
   if(d*((d>0 ? high : low)-pos.take)>=0) { fill=pos.take; return 1; }
   return 0;
}
#endif
