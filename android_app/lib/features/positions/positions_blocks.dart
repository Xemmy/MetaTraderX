import 'package:flutter/material.dart';

import '../../core/layout/block_layout.dart';
import '../../core/layout/block_layout_providers.dart';

/// The Positions screen's block ids. Persisted -- never rename one.
abstract final class PositionsBlocks {
  static const summary = 'summary';
  static const exposure = 'exposure';
  static const alerts = 'alerts';
  static const emergency = 'emergency';
  static const basket = 'basket';
  static const averages = 'averages';
  static const positions = 'positions';
  static const handOpened = 'hand_opened';
}

/// Every block the Positions screen can show, in default order.
///
/// Out of the box: a P&L summary, exposure, alerts, the positions list and
/// hand-opened positions. Emergency, Basket and Averages per pair are one tap
/// away in Customize > Add blocks (PANIC stays in the top bar regardless).
/// Emergency and Basket are half-width tiles by default, so added together
/// they share a row and open full-width underneath.
const kPositionsScreen = BlockScreenConfig(
  key: 'positions',
  title: 'Positions',
  specs: [
    BlockSpec(
      id: PositionsBlocks.summary,
      title: 'P&L summary',
      description: 'Floating P&L, open lots and counts at a glance',
      icon: Icons.account_balance_outlined,
      sizes: [BlockSize.small, BlockSize.medium],
      defaultSize: BlockSize.medium,
    ),
    BlockSpec(
      id: PositionsBlocks.exposure,
      title: 'Exposure',
      description: 'BUY / SELL / net lots per symbol',
      icon: Icons.balance,
    ),
    BlockSpec(
      id: PositionsBlocks.alerts,
      title: 'Parked & blocked',
      description: 'Dormant grids and refused commands (shows only when there are some)',
      icon: Icons.notification_important_outlined,
    ),
    BlockSpec(
      id: PositionsBlocks.emergency,
      title: 'Emergency',
      description: 'Close all, nuke all, reverse, panic breakeven',
      icon: Icons.warning_amber_rounded,
      sizes: [BlockSize.small, BlockSize.medium],
      defaultSize: BlockSize.small,
      defaultVisible: false,
    ),
    BlockSpec(
      id: PositionsBlocks.basket,
      title: 'Basket',
      description: 'Basket target, equity trail, time exit, scale out',
      icon: Icons.tune,
      sizes: [BlockSize.small, BlockSize.medium],
      defaultSize: BlockSize.small,
      defaultVisible: false,
    ),
    BlockSpec(
      id: PositionsBlocks.averages,
      title: 'Averages per pair',
      description: 'Average entry, SL/TP and close-at-profit per symbol',
      icon: Icons.functions,
      defaultVisible: false,
    ),
    BlockSpec(
      id: PositionsBlocks.positions,
      title: 'Positions',
      description: 'Your grids and orders. M = one line each, L = opened out',
      icon: Icons.list_alt,
      sizes: [BlockSize.medium, BlockSize.large],
    ),
    BlockSpec(
      id: PositionsBlocks.handOpened,
      title: 'Hand-opened',
      description: 'Trades opened outside the EA. M = grouped, L = every position',
      icon: Icons.back_hand_outlined,
      sizes: [BlockSize.medium, BlockSize.large],
    ),
  ],
);
