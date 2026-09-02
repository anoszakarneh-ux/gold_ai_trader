//+------------------------------------------------------------------+
//|                                              gold_ai_trader.mq5   |
//|         Multi-timeframe trend + pullback EA (H4/H1/M15, XAUUSD)   |
//+------------------------------------------------------------------+
#property copyright "gold_ai_trader"
#property version   "2.00"

#include <Trade/Trade.mqh>

CTrade trade;

//==================================================================
//                          INPUTS
//==================================================================

//---- Risk Management
input double RiskPercent           = 0.5;   // Risk per trade, % of equity
input double DailyLossPercent      = 2.0;   // Max daily loss, % of day-start equity
input double RiskReward            = 1.5;   // Take-profit distance = SL distance * RiskReward
input int    MaxPositions          = 1;     // Max simultaneous EA-owned positions

//---- Stop-Loss Structure
input int    SwingLookback         = 10;    // Bars used to find the recent pullback swing point
input double ATR_SL_Buffer         = 0.5;   // Extra ATR buffer added beyond the swing point
input double ATR_SL_MinMultiplier  = 1.0;   // Floor: stop distance never smaller than this * ATR
input double ATR_SL_MaxMultiplier  = 4.0;   // Cap: stop distance never larger than this * ATR

//---- Indicators
input int    EMA_Fast_Period       = 50;    // Fast EMA period (M15 & H1)
input int    EMA_Slow_Period       = 200;   // Slow EMA period (M15, H1 & H4)
input int    RSI_Period            = 14;    // RSI period (M15)
input int    ATR_Period            = 14;    // ATR period (M15)

//---- Trade Management (optional, OFF by default)
input bool   UseBreakEven          = false; // Move SL to break-even after price moves BreakEvenTriggerR * risk
input double BreakEvenTriggerR     = 1.0;   // Trigger, in multiples of the original risk distance
input double BreakEvenBufferPoints = 20;    // Points beyond entry once break-even is applied
input bool   UseTrailingStop       = false; // Trail the stop using ATR once in profit
input double TrailingATRMultiplier = 2.5;   // Trailing distance = ATR * this multiplier

//---- Execution
input int    SlippagePoints        = 20;    // Max allowed slippage, in points
input ulong  MagicNumber           = 20260831;

//==================================================================
//                     INDICATOR HANDLES
//==================================================================

int emaFastM15;
int emaSlowM15;

int emaFastH1;
int emaSlowH1;

int emaSlowH4;

int rsiHandleM15;
int atrHandleM15;

//==================================================================
//                     GLOBAL STATE
//==================================================================

datetime LastBarTime     = 0;
double   DailyStartEquity = 0.0;
int      CurrentDay       = -1;

//==================================================================
//                          OnInit
//==================================================================

int OnInit()
{
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);

   // Pick a filling mode the broker actually supports for this symbol,
   // instead of assuming FOK/IOC/RETURN blindly.
   long fillingFlags = SymbolInfoInteger(_Symbol, SYMBOL_FILLING_MODE);

   if((fillingFlags & SYMBOL_FILLING_FOK) != 0)
      trade.SetTypeFilling(ORDER_FILLING_FOK);
   else if((fillingFlags & SYMBOL_FILLING_IOC) != 0)
      trade.SetTypeFilling(ORDER_FILLING_IOC);
   else
      trade.SetTypeFilling(ORDER_FILLING_RETURN);

   emaFastM15 = iMA(_Symbol, PERIOD_M15, EMA_Fast_Period, 0, MODE_EMA, PRICE_CLOSE);
   emaSlowM15 = iMA(_Symbol, PERIOD_M15, EMA_Slow_Period, 0, MODE_EMA, PRICE_CLOSE);

   emaFastH1  = iMA(_Symbol, PERIOD_H1, EMA_Fast_Period, 0, MODE_EMA, PRICE_CLOSE);
   emaSlowH1  = iMA(_Symbol, PERIOD_H1, EMA_Slow_Period, 0, MODE_EMA, PRICE_CLOSE);

   emaSlowH4  = iMA(_Symbol, PERIOD_H4, EMA_Slow_Period, 0, MODE_EMA, PRICE_CLOSE);

   rsiHandleM15 = iRSI(_Symbol, PERIOD_M15, RSI_Period, PRICE_CLOSE);
   atrHandleM15 = iATR(_Symbol, PERIOD_M15, ATR_Period);

   if(
      emaFastM15   == INVALID_HANDLE ||
      emaSlowM15   == INVALID_HANDLE ||
      emaFastH1    == INVALID_HANDLE ||
      emaSlowH1    == INVALID_HANDLE ||
      emaSlowH4    == INVALID_HANDLE ||
      rsiHandleM15 == INVALID_HANDLE ||
      atrHandleM15 == INVALID_HANDLE
   )
   {
      Print("Failed to create one or more indicator handles.");
      return(INIT_FAILED);
   }

   DailyStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);

   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);
   CurrentDay = dt.day;

   Print("Gold AI Trader initialized successfully.");

   return(INIT_SUCCEEDED);
}

//==================================================================
//                          OnDeinit
//==================================================================

void OnDeinit(const int reason)
{
   IndicatorRelease(emaFastM15);
   IndicatorRelease(emaSlowM15);

   IndicatorRelease(emaFastH1);
   IndicatorRelease(emaSlowH1);

   IndicatorRelease(emaSlowH4);

   IndicatorRelease(rsiHandleM15);
   IndicatorRelease(atrHandleM15);
}

//==================================================================
//                          OnTick
//==================================================================

void OnTick()
{
   UpdateDailyEquity();

   // Break-even / trailing run every tick so protective stops react promptly.
   ManagePositions();

   // New entries are only evaluated once per closed M15 candle.
   datetime currentBar = iTime(_Symbol, PERIOD_M15, 0);

   if(currentBar == LastBarTime)
      return;

   LastBarTime = currentBar;

   if(DailyLossReached())
   {
      Print("Daily loss limit reached. No new trades today.");
      return;
   }

   if(CountMyPositions() >= MaxPositions)
      return;

   int minBarsM15 = (int)MathMax(EMA_Slow_Period, SwingLookback) + 5;

   if(
      Bars(_Symbol, PERIOD_M15) < minBarsM15 ||
      Bars(_Symbol, PERIOD_H1)  < EMA_Slow_Period + 5 ||
      Bars(_Symbol, PERIOD_H4)  < EMA_Slow_Period + 5
   )
      return;

   if(BuySignal())
   {
      OpenPosition(true);
      return;
   }

   if(SellSignal())
   {
      OpenPosition(false);
      return;
   }
}

//==================================================================
//                          BuySignal
//==================================================================
// Concept: H4 trend up, H1 trend-aligned and above its fast EMA,
// M15 pulls back to its fast EMA, then a bullish break of the
// pullback candle's high confirms resumption, with RSI above 50.

bool BuySignal()
{
   double emaSlowH4Buf[];
   double emaFastH1Buf[];
   double emaSlowH1Buf[];
   double emaFastM15Buf[];
   double rsiBuf[];

   ArraySetAsSeries(emaSlowH4Buf, true);
   ArraySetAsSeries(emaFastH1Buf, true);
   ArraySetAsSeries(emaSlowH1Buf, true);
   ArraySetAsSeries(emaFastM15Buf, true);
   ArraySetAsSeries(rsiBuf, true);

   if(
      CopyBuffer(emaSlowH4, 0, 0, 3, emaSlowH4Buf) < 3 ||
      CopyBuffer(emaFastH1, 0, 0, 3, emaFastH1Buf) < 3 ||
      CopyBuffer(emaSlowH1, 0, 0, 3, emaSlowH1Buf) < 3 ||
      CopyBuffer(emaFastM15, 0, 0, 3, emaFastM15Buf) < 3 ||
      CopyBuffer(rsiHandleM15, 0, 0, 3, rsiBuf) < 3
   )
      return false;

   // Last closed M15 candle.
   double close1 = iClose(_Symbol, PERIOD_M15, 1);
   double high2  = iHigh(_Symbol, PERIOD_M15, 2);
   double low2   = iLow(_Symbol, PERIOD_M15, 2);

   double closeH4 = iClose(_Symbol, PERIOD_H4, 1);
   double closeH1 = iClose(_Symbol, PERIOD_H1, 1);

   // 1) H4 trend up.
   bool H4Bullish = closeH4 > emaSlowH4Buf[1];

   // 2) H1 trend aligned: price above its own fast EMA, and the fast
   //    EMA itself above the slow EMA (genuine trend-alignment, not
   //    a redundant double price check).
   bool H1Bullish = closeH1 > emaFastH1Buf[1] && emaFastH1Buf[1] > emaSlowH1Buf[1];

   // 3) M15 pullback touched the fast EMA.
   bool Pullback = low2 <= emaFastM15Buf[2];

   // 4) Bullish confirmation candle breaks the pullback candle's high.
   bool Confirmation = close1 > high2;

   // 5) Momentum filter.
   bool RSIConfirm = rsiBuf[1] > 50.0;

   return(H4Bullish && H1Bullish && Pullback && Confirmation && RSIConfirm);
}

//==================================================================
//                          SellSignal
//==================================================================
// Mirror image of BuySignal(). The confirmation candle must break
// BELOW the pullback candle's low (close1 < low2) to genuinely
// mirror the buy-side breakout logic.

bool SellSignal()
{
   double emaSlowH4Buf[];
   double emaFastH1Buf[];
   double emaSlowH1Buf[];
   double emaFastM15Buf[];
   double rsiBuf[];

   ArraySetAsSeries(emaSlowH4Buf, true);
   ArraySetAsSeries(emaFastH1Buf, true);
   ArraySetAsSeries(emaSlowH1Buf, true);
   ArraySetAsSeries(emaFastM15Buf, true);
   ArraySetAsSeries(rsiBuf, true);

   if(
      CopyBuffer(emaSlowH4, 0, 0, 3, emaSlowH4Buf) < 3 ||
      CopyBuffer(emaFastH1, 0, 0, 3, emaFastH1Buf) < 3 ||
      CopyBuffer(emaSlowH1, 0, 0, 3, emaSlowH1Buf) < 3 ||
      CopyBuffer(emaFastM15, 0, 0, 3, emaFastM15Buf) < 3 ||
      CopyBuffer(rsiHandleM15, 0, 0, 3, rsiBuf) < 3
   )
      return false;

   double close1 = iClose(_Symbol, PERIOD_M15, 1);
   double high2  = iHigh(_Symbol, PERIOD_M15, 2);
   double low2   = iLow(_Symbol, PERIOD_M15, 2);

   double closeH4 = iClose(_Symbol, PERIOD_H4, 1);
   double closeH1 = iClose(_Symbol, PERIOD_H1, 1);

   // 1) H4 trend down.
   bool H4Bearish = closeH4 < emaSlowH4Buf[1];

   // 2) H1 trend aligned bearish (price below its fast EMA, fast EMA below slow EMA).
   bool H1Bearish = closeH1 < emaFastH1Buf[1] && emaFastH1Buf[1] < emaSlowH1Buf[1];

   // 3) M15 pullback (rally) touched the fast EMA.
   bool Pullback = high2 >= emaFastM15Buf[2];

   // 4) Bearish confirmation candle breaks the pullback candle's low
   //    (mirrors the buy-side close1 > high2 breakout condition).
   bool Confirmation = close1 < low2;

   // 5) Momentum filter.
   bool RSIConfirm = rsiBuf[1] < 50.0;

   return(H4Bearish && H1Bearish && Pullback && Confirmation && RSIConfirm);
}

//==================================================================
//             Structural stop-loss distance
//==================================================================
// The stop is anchored to the most recent swing low/high (the
// actual pullback point that would invalidate the trade), plus an
// ATR buffer to absorb normal noise. The result is then clamped to
// a sensible ATR-multiple range and to the broker's minimum
// distance, so the stop can never be pathologically tiny or huge.

double ComputeStopDistance(bool isBuy, double entryPrice, double atrValue)
{
   int shift = isBuy
      ? iLowest(_Symbol, PERIOD_M15, MODE_LOW, SwingLookback, 1)
      : iHighest(_Symbol, PERIOD_M15, MODE_HIGH, SwingLookback, 1);

   double structuralDistance = 0.0;

   if(shift >= 0)
   {
      double swingPrice = isBuy
         ? iLow(_Symbol, PERIOD_M15, shift)
         : iHigh(_Symbol, PERIOD_M15, shift);

      structuralDistance = isBuy ? (entryPrice - swingPrice) : (swingPrice - entryPrice);
   }

   // Fallback if the swing lookup failed or returned a non-positive distance.
   if(structuralDistance <= 0.0)
      structuralDistance = atrValue * ATR_SL_MinMultiplier;

   double distance = structuralDistance + (atrValue * ATR_SL_Buffer);

   double minDist = atrValue * ATR_SL_MinMultiplier;
   double maxDist = atrValue * ATR_SL_MaxMultiplier;

   distance = MathMax(distance, minDist);
   distance = MathMin(distance, maxDist);

   // Never allow a distance smaller than what the broker requires.
   distance = MathMax(distance, GetMinStopDistance());

   return distance;
}

//==================================================================
//             Broker minimum stop distance
//==================================================================
// Combines SYMBOL_TRADE_STOPS_LEVEL and SYMBOL_TRADE_FREEZE_LEVEL
// (both expressed in points) into a price distance, with a small
// cushion for rounding.

double GetMinStopDistance()
{
   long stopsLevel  = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_STOPS_LEVEL);
   long freezeLevel = SymbolInfoInteger(_Symbol, SYMBOL_TRADE_FREEZE_LEVEL);
   long levelPoints = (long)MathMax((double)stopsLevel, (double)freezeLevel);

   return (double)(levelPoints + 2) * _Point;
}

//==================================================================
//             Round a price to the symbol's tick size
//==================================================================

double NormalizePrice(double price)
{
   double tickSize = SymbolInfoDouble(_Symbol, SYMBOL_TRADE_TICK_SIZE);

   if(tickSize <= 0.0)
      tickSize = _Point;

   double normalized = MathRound(price / tickSize) * tickSize;

   return NormalizeDouble(normalized, _Digits);
}

//==================================================================
//             Validate SL/TP against broker rules
//==================================================================

bool ValidateStopLevels(ENUM_ORDER_TYPE type, double entry, double sl, double tp)
{
   if(entry <= 0.0 || sl <= 0.0 || tp <= 0.0)
      return false;

   double minDist = GetMinStopDistance();

   if(type == ORDER_TYPE_BUY)
   {
      if(sl >= entry || tp <= entry)
         return false;

      if((entry - sl) < minDist || (tp - entry) < minDist)
         return false;
   }
   else
   {
      if(sl <= entry || tp >= entry)
         return false;

      if((sl - entry) < minDist || (entry - tp) < minDist)
         return false;
   }

   return true;
}

//==================================================================
//             Open a position (buy or sell)
//==================================================================

void OpenPosition(bool isBuy)
{
   double atrBuf[];
   ArraySetAsSeries(atrBuf, true);

   if(CopyBuffer(atrHandleM15, 0, 0, 3, atrBuf) < 3)
   {
      Print("OpenPosition: failed to read ATR buffer.");
      return;
   }

   double atrValue = atrBuf[1];

   if(atrValue <= 0.0)
   {
      Print("OpenPosition: invalid ATR value, trade skipped.");
      return;
   }

   MqlTick tick;

   if(!SymbolInfoTick(_Symbol, tick))
   {
      Print("OpenPosition: failed to read current tick.");
      return;
   }

   double entryPrice        = isBuy ? tick.ask : tick.bid;
   ENUM_ORDER_TYPE orderType = isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL;

   double stopDistance = ComputeStopDistance(isBuy, entryPrice, atrValue);

   if(stopDistance <= 0.0)
   {
      Print("OpenPosition: could not compute a valid stop distance.");
      return;
   }

   double sl = isBuy ? entryPrice - stopDistance : entryPrice + stopDistance;
   double tp = isBuy ? entryPrice + (stopDistance * RiskReward) : entryPrice - (stopDistance * RiskReward);

   sl = NormalizePrice(sl);
   tp = NormalizePrice(tp);

   if(!ValidateStopLevels(orderType, entryPrice, sl, tp))
   {
      Print("OpenPosition: SL/TP violates broker minimum stop distance. Trade skipped.");
      return;
   }

   double lot = CalculateLotSize(orderType, entryPrice, sl);

   if(lot <= 0.0)
   {
      Print("OpenPosition: lot size calculation returned zero. Trade skipped.");
      return;
   }

   bool result = isBuy
      ? trade.Buy(lot, _Symbol, entryPrice, sl, tp, "Gold AI Buy")
      : trade.Sell(lot, _Symbol, entryPrice, sl, tp, "Gold AI Sell");

   if(result)
   {
      Print(
         (isBuy ? "BUY" : "SELL"), " opened | Lot: ", lot,
         " | Entry: ", entryPrice,
         " | SL: ", sl,
         " | TP: ", tp,
         " | Stop distance: ", DoubleToString(stopDistance, _Digits)
      );
   }
   else
   {
      Print(
         (isBuy ? "BUY" : "SELL"), " failed | Retcode: ", trade.ResultRetcode(),
         " (", trade.ResultRetcodeDescription(), ")"
      );
   }
}

//==================================================================
//             Position sizing from actual risk distance
//==================================================================

double CalculateLotSize(ENUM_ORDER_TYPE type, double entry, double stopLoss)
{
   double equity    = AccountInfoDouble(ACCOUNT_EQUITY);
   double riskMoney = equity * (RiskPercent / 100.0);

   double lossPerLot = 0.0;

   if(!OrderCalcProfit(type, _Symbol, 1.0, entry, stopLoss, lossPerLot))
   {
      Print("CalculateLotSize: OrderCalcProfit failed, error=", GetLastError());
      return 0.0;
   }

   lossPerLot = MathAbs(lossPerLot);

   if(lossPerLot <= 0.0)
   {
      Print("CalculateLotSize: invalid loss-per-lot (stop distance too small).");
      return 0.0;
   }

   double lot = NormalizeVolume(riskMoney / lossPerLot);

   if(lot <= 0.0)
      return 0.0;

   // Defensive margin check so sizing never exceeds what the account can support.
   double marginRequired = 0.0;

   if(OrderCalcMargin(type, _Symbol, lot, entry, marginRequired))
   {
      double freeMargin = AccountInfoDouble(ACCOUNT_MARGIN_FREE);

      if(marginRequired > freeMargin)
      {
         Print("CalculateLotSize: insufficient free margin for the calculated lot size.");
         return 0.0;
      }
   }

   return lot;
}

//==================================================================
//             Normalize volume to broker limits
//==================================================================

double NormalizeVolume(double volume)
{
   double minLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MIN);
   double maxLot = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_MAX);
   double step   = SymbolInfoDouble(_Symbol, SYMBOL_VOLUME_STEP);

   if(step <= 0.0)
      return 0.0;

   volume = MathFloor(volume / step) * step;
   volume = MathMax(volume, minLot);
   volume = MathMin(volume, maxLot);

   int digits = 2;

   if(step == 0.1)
      digits = 1;

   if(step == 0.01)
      digits = 2;

   if(step == 0.001)
      digits = 3;

   return NormalizeDouble(volume, digits);
}

//==================================================================
//             Count this EA's own open positions
//==================================================================

int CountMyPositions()
{
   int count = 0;

   for(int i = 0; i < PositionsTotal(); i++)
   {
      ulong ticket = PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      string symbol = PositionGetString(POSITION_SYMBOL);
      ulong  magic  = (ulong)PositionGetInteger(POSITION_MAGIC);

      if(symbol == _Symbol && magic == MagicNumber)
         count++;
   }

   return count;
}

//==================================================================
//             Optional trade management: break-even + trailing
//==================================================================
// Both features are OFF by default (UseBreakEven / UseTrailingStop).
// Break-even only fires once (detected by SL already being at or
// beyond entry). Trailing only ever tightens the stop, never widens
// it, and always respects the broker's minimum stop distance.

void ManagePositions()
{
   if(!UseBreakEven && !UseTrailingStop)
      return;

   double atrBuf[];

   if(UseTrailingStop)
   {
      ArraySetAsSeries(atrBuf, true);

      if(CopyBuffer(atrHandleM15, 0, 0, 3, atrBuf) < 3)
         return;
   }

   double minDist = GetMinStopDistance();

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);

      if(ticket == 0)
         continue;

      if(!PositionSelectByTicket(ticket))
         continue;

      if(PositionGetString(POSITION_SYMBOL) != _Symbol)
         continue;

      if((ulong)PositionGetInteger(POSITION_MAGIC) != MagicNumber)
         continue;

      double currentSL = PositionGetDouble(POSITION_SL);

      if(currentSL <= 0.0)
         continue;

      double currentTP = PositionGetDouble(POSITION_TP);
      double openPrice = PositionGetDouble(POSITION_PRICE_OPEN);

      bool isBuy = (ENUM_POSITION_TYPE)PositionGetInteger(POSITION_TYPE) == POSITION_TYPE_BUY;

      MqlTick tick;

      if(!SymbolInfoTick(_Symbol, tick))
         continue;

      double currentPrice = isBuy ? tick.bid : tick.ask;
      double bestSL        = currentSL;

      // --- Break-even ---
      if(UseBreakEven)
      {
         bool alreadyAtBE = isBuy ? (currentSL >= openPrice) : (currentSL <= openPrice);

         if(!alreadyAtBE)
         {
            double originalRisk = isBuy ? (openPrice - currentSL) : (currentSL - openPrice);

            if(originalRisk > 0.0)
            {
               double moveDistance = isBuy ? (currentPrice - openPrice) : (openPrice - currentPrice);

               if(moveDistance >= originalRisk * BreakEvenTriggerR)
               {
                  double beSL = isBuy
                     ? openPrice + (BreakEvenBufferPoints * _Point)
                     : openPrice - (BreakEvenBufferPoints * _Point);

                  bool better = isBuy ? (beSL > bestSL) : (beSL < bestSL);

                  if(better)
                     bestSL = beSL;
               }
            }
         }
      }

      // --- ATR trailing stop ---
      if(UseTrailingStop)
      {
         double trailDistance = atrBuf[1] * TrailingATRMultiplier;
         double candidateSL   = isBuy ? (currentPrice - trailDistance) : (currentPrice + trailDistance);

         bool betterThanCurrent = isBuy ? (candidateSL > bestSL) : (candidateSL < bestSL);
         bool farEnoughFromPrice = isBuy
            ? (currentPrice - candidateSL >= minDist)
            : (candidateSL - currentPrice >= minDist);

         if(betterThanCurrent && farEnoughFromPrice)
            bestSL = candidateSL;
      }

      if(bestSL != currentSL)
      {
         bestSL = NormalizePrice(bestSL);

         if(!trade.PositionModify(ticket, bestSL, currentTP))
         {
            Print(
               "ManagePositions: modify failed for #", ticket,
               " | Retcode: ", trade.ResultRetcode(),
               " (", trade.ResultRetcodeDescription(), ")"
            );
         }
      }
   }
}

//==================================================================
//             Daily equity tracking
//==================================================================

void UpdateDailyEquity()
{
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(), dt);

   if(dt.day != CurrentDay)
   {
      CurrentDay = dt.day;
      DailyStartEquity = AccountInfoDouble(ACCOUNT_EQUITY);

      Print("New trading day. Starting equity: ", DailyStartEquity);
   }
}

//==================================================================
//             Daily loss limit check
//==================================================================

bool DailyLossReached()
{
   if(DailyStartEquity <= 0.0)
      return false;

   double equity = AccountInfoDouble(ACCOUNT_EQUITY);
   double lossPercent = ((DailyStartEquity - equity) / DailyStartEquity) * 100.0;

   return(lossPercent >= DailyLossPercent);
}
//+------------------------------------------------------------------+
