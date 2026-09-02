#include <Trade/Trade.mqh>

CTrade trade;

//==================================================
//                 إعدادات الروبوت
//==================================================

input double RiskPercent       = 0.5;   // نسبة المخاطرة لكل صفقة
input double DailyLossPercent  = 2.0;   // الحد الأقصى للخسارة اليومية
input double RiskReward       = 1.2;
input double ATR_Multiplier   = 0.2;
input int    MaxPositions     = 1;

input int    EMA_Fast_Period  = 30;
input int    EMA_Slow_Period  = 145;
input int    RSI_Period       = 8;
input int    ATR_Period       = 18;

input ulong MagicNumber        = 20260831;

//==================================================
//                 Handles المؤشرات
//==================================================

int ema50_M15;
int ema200_M15;

int ema50_H1;
int ema200_H1;

int ema200_H4;

int rsi_M15;
int atr_M15;

//==================================================
//                 متغيرات عامة
//==================================================

datetime LastBarTime = 0;

double DailyStartEquity = 0.0;
int CurrentDay = -1;

//==================================================
//                 OnInit
//==================================================

int OnInit()
{
   trade.SetExpertMagicNumber(MagicNumber);

   // EMA 50 - M15
   ema50_M15 = iMA(
      _Symbol,
      PERIOD_M15,
      EMA_Fast_Period,
      0,
      MODE_EMA,
      PRICE_CLOSE
   );

   // EMA 200 - M15
   ema200_M15 = iMA(
      _Symbol,
      PERIOD_M15,
      EMA_Slow_Period,
      0,
      MODE_EMA,
      PRICE_CLOSE
   );

   // EMA 50 - H1
   ema50_H1 = iMA(
      _Symbol,
      PERIOD_H1,
      EMA_Fast_Period,
      0,
      MODE_EMA,
      PRICE_CLOSE
   );

   // EMA 200 - H1
   ema200_H1 = iMA(
      _Symbol,
      PERIOD_H1,
      EMA_Slow_Period,
      0,
      MODE_EMA,
      PRICE_CLOSE
   );

   // EMA 200 - H4
   ema200_H4 = iMA(
      _Symbol,
      PERIOD_H4,
      EMA_Slow_Period,
      0,
      MODE_EMA,
      PRICE_CLOSE
   );

   // RSI - M15
   rsi_M15 = iRSI(
      _Symbol,
      PERIOD_M15,
      RSI_Period,
      PRICE_CLOSE
   );

   // ATR - M15
   atr_M15 = iATR(
      _Symbol,
      PERIOD_M15,
      ATR_Period
   );

   if(
      ema50_M15  == INVALID_HANDLE ||
      ema200_M15 == INVALID_HANDLE ||
      ema50_H1   == INVALID_HANDLE ||
      ema200_H1  == INVALID_HANDLE ||
      ema200_H4  == INVALID_HANDLE ||
      rsi_M15    == INVALID_HANDLE ||
      atr_M15    == INVALID_HANDLE
   )
   {
      Print("خطأ في إنشاء المؤشرات.");
      return(INIT_FAILED);
   }

   DailyStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   CurrentDay = dt.day;

   Print("Gold AI Trader initialized successfully.");

   return(INIT_SUCCEEDED);
}

//==================================================
//                 OnDeinit
//==================================================

void OnDeinit(const int reason)
{
   IndicatorRelease(ema50_M15);
   IndicatorRelease(ema200_M15);

   IndicatorRelease(ema50_H1);
   IndicatorRelease(ema200_H1);

   IndicatorRelease(ema200_H4);

   IndicatorRelease(rsi_M15);
   IndicatorRelease(atr_M15);
}

//==================================================
//                 OnTick
//==================================================

void OnTick()
{
   UpdateDailyEquity();

   // لا نبحث عن صفقة جديدة إلا عند بداية شمعة M15 جديدة
   datetime currentBar = iTime(_Symbol, PERIOD_M15, 0);

   if(currentBar == LastBarTime)
      return;

   LastBarTime = currentBar;

   // فحص الحد اليومي للخسارة
   if(DailyLossReached())
   {
      Print("Daily loss limit reached. No new trades today.");
      return;
   }

   // فحص عدد الصفقات
   if(CountMyPositions() >= MaxPositions)
      return;

   // التأكد من وجود بيانات كافية
   if(
      Bars(_Symbol, PERIOD_M15) < EMA_Slow_Period ||
      Bars(_Symbol, PERIOD_H1)  < EMA_Slow_Period ||
      Bars(_Symbol, PERIOD_H4)  < EMA_Slow_Period
   )
      return;

   // محاولة شراء
   if(BuySignal())
   {
      OpenBuy();
      return;
   }

   // محاولة بيع
   if(SellSignal())
   {
      OpenSell();
      return;
   }
}

//==================================================
//                 إشارة الشراء
//==================================================

bool BuySignal()
{
   double ema200H4[];
   double ema50H1[];
   double ema200H1[];
   double ema50M15[];
   double rsi[];

   ArraySetAsSeries(ema200H4, true);
   ArraySetAsSeries(ema50H1, true);
   ArraySetAsSeries(ema200H1, true);
   ArraySetAsSeries(ema50M15, true);
   ArraySetAsSeries(rsi, true);

   if(
      CopyBuffer(ema200_H4, 0, 0, 3, ema200H4) < 3 ||
      CopyBuffer(ema50_H1, 0, 0, 3, ema50H1) < 3 ||
      CopyBuffer(ema200_H1, 0, 0, 3, ema200H1) < 3 ||
      CopyBuffer(ema50_M15, 0, 0, 3, ema50M15) < 3 ||
      CopyBuffer(rsi_M15, 0, 0, 3, rsi) < 3
   )
      return false;

   // الشمعة المغلقة الأخيرة على M15
   double close1 = iClose(_Symbol, PERIOD_M15, 1);
   double high1  = iHigh(_Symbol, PERIOD_M15, 1);

   // الشمعة السابقة لها
   double close2 = iClose(_Symbol, PERIOD_M15, 2);
   double high2  = iHigh(_Symbol, PERIOD_M15, 2);
   double low2   = iLow(_Symbol, PERIOD_M15, 2);

   // إغلاق H4 الأخير
   double closeH4 = iClose(_Symbol, PERIOD_H4, 1);

   // إغلاق H1 الأخير
   double closeH1 = iClose(_Symbol, PERIOD_H1, 1);

   //================================================
   // 1 - الاتجاه العام صاعد
   //================================================

   bool H4Bullish =
      closeH4 > ema200H4[1];

   //================================================
   // 2 - تأكيد H1
   //================================================

   bool H1Bullish =
      closeH1 > ema50H1[1] &&
      closeH1 > ema200H1[1];

   //================================================
   // 3 - التصحيح على M15
   //================================================

   bool Pullback =
      low2 <= ema50M15[2];

   //================================================
   // 4 - شمعة تأكيد صاعدة
   //================================================

   bool Confirmation =
      close1 > high2;

   //================================================
   // 5 - RSI فوق 50
   //================================================

   bool RSIConfirm =
      rsi[1] > 50.0;

   return(
      H4Bullish &&
      H1Bullish &&
      Pullback &&
      Confirmation &&
      RSIConfirm
   );
}

//==================================================
//                 إشارة البيع
//==================================================

bool SellSignal()
{
   double ema200H4[];
   double ema50H1[];
   double ema200H1[];
   double ema50M15[];
   double rsi[];

   ArraySetAsSeries(ema200H4, true);
   ArraySetAsSeries(ema50H1, true);
   ArraySetAsSeries(ema200H1, true);
   ArraySetAsSeries(ema50M15, true);
   ArraySetAsSeries(rsi, true);

   if(
      CopyBuffer(ema200_H4, 0, 0, 3, ema200H4) < 3 ||
      CopyBuffer(ema50_H1, 0, 0, 3, ema50H1) < 3 ||
      CopyBuffer(ema200_H1, 0, 0, 3, ema200H1) < 3 ||
      CopyBuffer(ema50_M15, 0, 0, 3, ema50M15) < 3 ||
      CopyBuffer(rsi_M15, 0, 0, 3, rsi) < 3
   )
      return false;

   double close1 = iClose(_Symbol, PERIOD_M15, 1);

   double high2  = iHigh(_Symbol, PERIOD_M15, 2);
   double low2   = iLow(_Symbol, PERIOD_M15, 2);

   double closeH4 = iClose(_Symbol, PERIOD_H4, 1);
   double closeH1 = iClose(_Symbol, PERIOD_H1, 1);

   // الاتجاه العام هابط
   bool H4Bearish =
      closeH4 < ema200H4[1];

   // تأكيد H1
   bool H1Bearish =
      closeH1 < ema50H1[1] &&
      closeH1 < ema200H1[1];

   // تصحيح صاعد
   bool Pullback =
    high2 >= ema50M15[2] ;

   // شمعة تأكيد هابطة
    bool Confirmation =
    close1 < iClose(_Symbol, PERIOD_M15, 2);

   // RSI تحت 50
   bool RSIConfirm =
      rsi[1] < 50.0;

  return(
    H4Bearish &&
    H1Bearish &&
    Pullback &&
    Confirmation &&
    RSIConfirm
);
}

//==================================================
//                 فتح شراء
//==================================================

void OpenBuy()
{
   double atr[];

   ArraySetAsSeries(atr, true);

   if(CopyBuffer(atr_M15, 0, 0, 3, atr) < 3)
      return;

   double ask =
      SymbolInfoDouble(_Symbol, SYMBOL_ASK);

   double stopDistance =
      atr[1] * ATR_Multiplier;

   double sl =
      ask - stopDistance;

   double tp =
      ask + (stopDistance * RiskReward);

   double lot =
      CalculateLotSize(
         ORDER_TYPE_BUY,
         ask,
         sl
      );

   if(lot <= 0)
      return;

   sl = NormalizeDouble(
      sl,
      _Digits
   );

   tp = NormalizeDouble(
      tp,
      _Digits
   );

   bool result =
      trade.Buy(
         lot,
         _Symbol,
         ask,
         sl,
         tp,
         "Gold AI Buy"
      );

   if(result)
   {
      Print(
         "BUY opened | Lot: ",
         lot,
         " | Entry: ",
         ask,
         " | SL: ",
         sl,
         " | TP: ",
         tp
      );
   }
   else
   {
      Print(
         "BUY failed: ",
         trade.ResultRetcodeDescription()
      );
   }
}

//==================================================
//                 فتح بيع
//==================================================

void OpenSell()
{
   double atr[];

   ArraySetAsSeries(atr, true);

   if(CopyBuffer(atr_M15, 0, 0, 3, atr) < 3)
      return;

   double bid =
      SymbolInfoDouble(_Symbol, SYMBOL_BID);

   double stopDistance =
      atr[1] * ATR_Multiplier;

   double sl =
      bid + stopDistance;

   double tp =
      bid - (stopDistance * RiskReward);

   double lot =
      CalculateLotSize(
         ORDER_TYPE_SELL,
         bid,
         sl
      );

   if(lot <= 0)
      return;

   sl = NormalizeDouble(
      sl,
      _Digits
   );

   tp = NormalizeDouble(
      tp,
      _Digits
   );

   bool result =
      trade.Sell(
         lot,
         _Symbol,
         bid,
         sl,
         tp,
         "Gold AI Sell"
      );

   if(result)
   {
      Print(
         "SELL opened | Lot: ",
         lot,
         " | Entry: ",
         bid,
         " | SL: ",
         sl,
         " | TP: ",
         tp
      );
   }
   else
   {
      Print(
         "SELL failed: ",
         trade.ResultRetcodeDescription()
      );
   }
}

//==================================================
//             حساب حجم الصفقة
//==================================================

double CalculateLotSize(
   ENUM_ORDER_TYPE type,
   double entry,
   double stopLoss
)
{
   double equity =
      AccountInfoDouble(ACCOUNT_EQUITY);

   double riskMoney =
      equity * (RiskPercent / 100.0);

   double profit = 0.0;

   if(!OrderCalcProfit(
      type,
      _Symbol,
      1.0,
      entry,
      stopLoss,
      profit
   ))
   {
      Print("Could not calculate position risk.");
      return 0.0;
   }

   double lossPerLot =
      MathAbs(profit);

   if(lossPerLot <= 0)
      return 0.0;

   double lot =
      riskMoney / lossPerLot;

   return NormalizeVolume(lot);
}

//==================================================
//             ضبط حجم اللوت
//==================================================

double NormalizeVolume(double volume)
{
   double minLot =
      SymbolInfoDouble(
         _Symbol,
         SYMBOL_VOLUME_MIN
      );

   double maxLot =
      SymbolInfoDouble(
         _Symbol,
         SYMBOL_VOLUME_MAX
      );

   double step =
      SymbolInfoDouble(
         _Symbol,
         SYMBOL_VOLUME_STEP
      );

   if(step <= 0)
      return 0.0;

   volume =
      MathFloor(volume / step) * step;

   volume =
      MathMax(volume, minLot);

   volume =
      MathMin(volume, maxLot);

   int digits = 2;

   if(step == 0.1)
      digits = 1;

   if(step == 0.01)
      digits = 2;

   if(step == 0.001)
      digits = 3;

   return NormalizeDouble(
      volume,
      digits
   );
}

//==================================================
//             عدد صفقات الروبوت
//==================================================

int CountMyPositions()
{
   int count = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket =
         PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      string symbol =
         PositionGetString(POSITION_SYMBOL);

      ulong magic =
         (ulong)PositionGetInteger(
            POSITION_MAGIC
         );

      if(
         symbol == _Symbol &&
         magic == MagicNumber
      )
      {
         count++;
      }
   }

   return count;
}

//==================================================
//             تحديث اليوم
//==================================================

void UpdateDailyEquity()
{
   MqlDateTime dt;

   TimeToStruct(
      TimeCurrent(),
      dt
   );

   if(dt.day != CurrentDay)
   {
      CurrentDay = dt.day;

      DailyStartEquity =
         AccountInfoDouble(
            ACCOUNT_EQUITY
         );

      Print(
         "New trading day. Starting equity: ",
         DailyStartEquity
      );
   }
}

//==================================================
//             الحد اليومي للخسارة
//==================================================

bool DailyLossReached()
{
   if(DailyStartEquity <= 0)
      return false;

   double equity =
      AccountInfoDouble(
         ACCOUNT_EQUITY
      );

   double lossPercent =
      ((DailyStartEquity - equity)
      / DailyStartEquity) * 100.0;

   return(
      lossPercent >= DailyLossPercent
   );
}