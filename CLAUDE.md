# Trade Manager Ecosystem Architecture

## Project Overview
A high-frequency trade position manager and execution ecosystem spanning:
1. `android_app/`: Android mobile interface (Flutter / Kotlin) featuring a floating overlay UI.
2. `vps_bridge/`: Node.js / Go middleware running on VPS, handling WSS WebSockets and HMAC authentication.
3. `mt5_ea/`: Native MQL5 Expert Advisor hosting a local socket server to execute trades on MetaTrader 5.

## Safety & Security Rules
- NEVER hardcode secrets or private keys in source files.
- ALWAYS sign WebSocket payloads using HMAC-SHA256 with timestamp + nonce (3-second expiration window).
- Enforce hard position-size limits (max lot size cap) inside the MQL5 EA directly.
- The EA must reject any order sent without a Stop Loss (SL).

## System Protocols
- Communication: WSS WebSockets (Port 443 via Nginx reverse proxy) -> Local TCP -> MT5 EA.
- Data Format: JSON payloads over socket.
- Trade Execution: Async order execution via MQL5 `OrderSendAsync()`.

## Core Features
- Account Profiling: Auto-detect broker properties (`AccountInfoString`, `SymbolInfoDouble`) for Exness, FTMO, JustMarkets.
- Fee-Inclusive Breakeven Lock (FIBL): Auto-adjust SL to `Entry + Spread + Commission + Swap + 1 Pip` when Tranche A hits TP1.
- Lot Splitting: Split position into 3 tranches (Scalp TP1, Structure TP2, Runner with Chandelier trail).
- Stealth / Virtual SL: Internal trigger on VPS to avoid broker stop-hunting, with a hard disaster backup SL on server.

## Code Standards
- Android: Clean Architecture with state management (BLoC or Provider/Riverpod).
- VPS Bridge: Asynchronous I/O, auto-reconnect loops, zero memory leaks.
- MQL5: Modular, tick-performant logic (<10ms processing time per tick loop).
