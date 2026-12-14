/// One release's user-facing changes, in plain words.
class WhatsNewEntry {
  const WhatsNewEntry({required this.version, required this.items});

  final String version;
  final List<String> items;
}

/// Newest first. Only what a trader can see or use: no internal refactors.
/// Wording follows the rest of the Help text: nothing promises profit.
const List<WhatsNewEntry> kWhatsNew = [
  WhatsNewEntry(version: '2.79', items: [
    'When the daily loss limit blocks an order, the Positions card has a Reset Daily Limit button (asks first). It clears the bridge\'s record of today\'s losses for that account so new orders are allowed again; your drawdown, margin and grid-risk protections still apply. Needs bridge 1.47.',
    'Managed Terminals has a Restart Bridge button (asks first), so you can restart the bridge without remote desktop. It only works when the bridge runs under npm run supervise; otherwise it says so. Needs bridge 1.47.',
    'Adding or restarting an account now opens only that account\'s own chart, not the default four-pair layout.',
  ]),
  WhatsNewEntry(version: '2.78', items: [
    'The on-chart order builder and the floating trade bar size lots from the real distance to your stop. On 5-digit and 3-digit symbols they used to send about ten times the lot, and the confirm step now shows the loss for the lot that is actually sent.',
    'Scale In shows the new risk correctly, refuses a stop on the wrong side of price, and waits for a live price before sending.',
    'App Lock now covers every screen, dialog and sheet, not only the home screen.',
    'PANIC, Time Exit, Basket Target, Equity Trail, Cancel Pendings and Scale Out say which positions they act on, following your Basket Command Scope, and PANIC names the account.',
    'Hedge All states the abort limit your EA actually uses. Positions and the Dashboard say when the EA has not reported yet instead of showing nothing open, and count hand-opened trades and pending orders.',
    'Buy and Sell labels, the safety-lockout banner and swipe actions are readable in every look. Each managed position has a Close button as well as the swipe, and screen readers can use the PIN keys and the bid/ask cells.',
    'Number fields read a decimal comma (0,5) as a point, and the Grid form checks the fields in collapsed sections too.',
  ]),
  WhatsNewEntry(version: '2.77', items: [
    "Adding an account no longer needs its broker set up in the VPS template first: the bridge looks for a server list on the VPS that already knows the server (another account at the same broker, or the broker's own MetaTrader 5 installed there) and uses it. If an add still cannot log in, the message says where it looked and what to try next. Needs bridge 1.45.",
    "The Server field also takes the server's address as host:port (for example 185.97.160.18:443), which logs in without any server list. Your broker can give you the address.",
  ]),
  WhatsNewEntry(version: '2.76', items: [
    'The Structure Map shows Fair Value Gaps: for each timeframe (M5, M15, H1, H4 and D1 by default) the nearest unfilled gap above and below price, how far away it is and how much of it price has already traded into. Needs bridge 1.44 and EA 4.50.',
  ]),
  WhatsNewEntry(version: '2.75', items: [
    'X Grid has a Fixed lot mode: type the lot per order (for example 0.05) and your max loss at the Outer SL, and the app places as many orders across the range as fit, while the account still reaches the SL without a broker stop-out. Half (50%) and Full (100%) are offered with an extra confirmation; Full pauses the kill switch until the grid is closed. Needs bridge 1.43 and EA 4.49.',
    'The take-profit ladder can split into four parts with the last one open: TP1, TP2 and TP3 each get a quarter and the last quarter runs with no take profit.',
  ]),
  WhatsNewEntry(version: '2.74', items: [
    'Zones (turn on under Settings, then Execution): mark a Buy or Sell price band and place a ladder of limit orders inside it, with one stop loss, one take profit (Scalp Small, Mid or Big, which you can edit) and a risk percent. Optional reentries re-place the limits after each take profit; a stop loss ends the zone. Needs bridge 1.42 and EA 4.46 or later.',
    'The drawdown kill switch now measures from your best closed balance, so giving back open profit on a winning day no longer closes your trades. Needs EA 4.48.',
    'An optional alert tells you when price gets close to a zone and when a limit fills. The Dashboard shows one quiet line while a zone is close or filled.',
  ]),
  WhatsNewEntry(version: '2.71', items: [
    'Trading plan under Settings: set your own daily and weekly loss limit, entries per day, a pause after losses, trading hours and risk per order. The bridge refuses new entries past a limit. Needs bridge 1.39 or later.',
    'The order ticket and Dashboard show the room your plan leaves today, and say when it is locked and until when.',
  ]),
  WhatsNewEntry(version: '2.70', items: [
    "New What's new screen under Settings (this one).",
  ]),
  WhatsNewEntry(version: '2.69', items: [
    'The empty Dashboard now shows what it is waiting for, step by step.',
  ]),
  WhatsNewEntry(version: '2.68', items: [
    'Scan a QR code on the Setup screen to pair with your bridge. On the VPS, run issue-token with --url and --qr.',
  ]),
  WhatsNewEntry(version: '2.67', items: [
    'Try the app with sample data from the first Setup screen. Nothing is sent from demo mode.',
  ]),
  WhatsNewEntry(version: '2.66', items: [
    'On tablets and in landscape, screens now stay at a readable width.',
  ]),
  WhatsNewEntry(version: '2.65', items: [
    'Settings marks every switch you changed from its default, and each section can be reset.',
  ]),
  WhatsNewEntry(version: '2.64', items: [
    'Info icons can open the matching entry in Help & glossary.',
  ]),
  WhatsNewEntry(version: '2.63', items: [
    'Setup has a Check connection button that tests the address, certificate, token, signature and phone clock, one step at a time.',
  ]),
  WhatsNewEntry(version: '2.62', items: [
    'New Help & glossary under Settings, with search.',
  ]),
  WhatsNewEntry(version: '2.61', items: [
    'Pair with one pasted connection string instead of typing three fields.',
  ]),
  WhatsNewEntry(version: '2.60', items: [
    'Trade history screen under Activity: totals, win rate, by day and by symbol, and CSV export.',
  ]),
];
