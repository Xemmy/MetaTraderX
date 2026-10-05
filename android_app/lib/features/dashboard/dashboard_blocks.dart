import 'package:flutter/material.dart';

import '../../core/layout/block_layout.dart';
import '../../core/layout/block_layout_providers.dart';

/// The Dashboard's block ids. Persisted -- never rename one once shipped.
abstract final class DashboardBlocks {
  static const connection = 'connection';
  static const accounts = 'accounts';
  static const equity = 'equity';
  static const risk = 'risk';
  static const nudge = 'nudge';
  static const workingSet = 'working_set';
  static const exposure = 'exposure';
  static const sessions = 'sessions';
  static const automation = 'automation';
  static const liveMonitor = 'live_monitor';
  static const quickTrade = 'quick_trade';
  static const bankPartial = 'bank_partial';
}

/// Every block the Dashboard can show, in default order. Out of the box only
/// the essentials are on: connection, accounts, equity, risk + open
/// positions (two half-width tiles sharing a row), and automation. The rest
/// are one tap away in Customize > Add blocks.
const kDashboardScreen = BlockScreenConfig(
  key: 'dashboard',
  title: 'Dashboard',
  specs: [
    BlockSpec(
      id: DashboardBlocks.connection,
      title: 'Connection',
      description: 'Bridge connection status, with reconnect',
      icon: Icons.wifi_tethering,
    ),
    BlockSpec(
      id: DashboardBlocks.accounts,
      title: 'Accounts',
      description: 'Every account in one vertical list -- tap to switch (shows with 2+ accounts)',
      icon: Icons.account_balance_wallet_outlined,
      sizes: [BlockSize.medium, BlockSize.large],
    ),
    BlockSpec(
      id: DashboardBlocks.equity,
      title: 'Equity',
      description: 'Equity, floating P&L, balance and the session curve',
      icon: Icons.show_chart,
      sizes: [BlockSize.small, BlockSize.medium, BlockSize.large],
      defaultSize: BlockSize.large,
    ),
    BlockSpec(
      id: DashboardBlocks.risk,
      title: 'Risk',
      description: 'How much of the drawdown ceiling is used',
      icon: Icons.donut_large,
      sizes: [BlockSize.small, BlockSize.medium],
      defaultSize: BlockSize.small,
    ),
    BlockSpec(
      id: DashboardBlocks.workingSet,
      title: 'Open positions',
      description: 'EA-owned, hand-opened and pending counts',
      icon: Icons.stacked_line_chart,
      sizes: [BlockSize.small, BlockSize.medium],
      defaultSize: BlockSize.small,
    ),
    BlockSpec(
      id: DashboardBlocks.exposure,
      title: 'Exposure by symbol',
      description: 'Money at risk per symbol',
      icon: Icons.pie_chart_outline,
      defaultVisible: false,
    ),
    BlockSpec(
      id: DashboardBlocks.nudge,
      title: 'Smart tip',
      description: 'A heads-up when drawdown runs high or the market trends',
      icon: Icons.auto_awesome,
      defaultVisible: false,
    ),
    BlockSpec(
      id: DashboardBlocks.sessions,
      title: 'Market sessions',
      description: 'Which trading sessions are open',
      icon: Icons.public,
      defaultVisible: false,
    ),
    BlockSpec(
      id: DashboardBlocks.liveMonitor,
      title: 'Live monitor',
      description: 'VWAP against price and the open legs by tranche (read-only)',
      icon: Icons.monitor_heart_outlined,
    ),
    BlockSpec(
      id: DashboardBlocks.quickTrade,
      title: 'Quick trade',
      description: 'Market Buy / Sell with a required stop loss',
      icon: Icons.bolt,
    ),
    BlockSpec(
      id: DashboardBlocks.bankPartial,
      title: 'Bank partial',
      description: 'Scale Out 25 / 50 / 75% of every open position',
      icon: Icons.savings_outlined,
    ),
    BlockSpec(
      id: DashboardBlocks.automation,
      title: 'Automation',
      description: 'Global breakeven, trail and Auto-Strategy switches',
      icon: Icons.smart_toy_outlined,
    ),
  ],
);
