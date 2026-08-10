/**
 * MetaTraderX — Dashboard design reference
 * =========================================
 *
 * THIS IS A DESIGN SPEC, NOT SHIPPED CODE.
 *
 * The product is the Flutter app in `android_app/`. This file exists so there
 * is one place to *look at* when a Flutter widget's colour, spacing or
 * hierarchy is in question. It is not built, bundled, linted or tested by CI
 * (all three workflows are `paths:`-filtered to `android_app/**` and
 * `vps_bridge/**`, so nothing under `docs/` triggers them).
 *
 * SOURCE OF TRUTH FOR COLOUR: `android_app/lib/core/theme/app_colors.dart`.
 * The TOKENS object below transcribes it verbatim. They are held together by
 * `android_app/test/design_token_parity_test.dart`, which fails the Flutter
 * suite if the two drift apart — so if you change a hex here, change it there
 * too, or the build tells you.
 *
 * Deliberately NOT using Tailwind's palette names (`amber-500`, `emerald-500`,
 * …). They only approximate these values, and approximate is how a design
 * system drifts. Colour comes from CSS custom properties fed by TOKENS;
 * Tailwind is used for layout and spacing only.
 *
 * The data below is representative of real wire payloads — BASKET_STATUS,
 * ACCOUNT_INFO, SYMBOL_EXPOSURE, REGIME_SNAPSHOT — not lorem ipsum. Field
 * names match the Dart models in `android_app/lib/core/models/`.
 */

import React, { useState, useMemo } from 'react';
import {
  LayoutDashboard, ListOrdered, Zap, LineChart, Sparkles,
  Sun, Moon, TrendingUp, TrendingDown, ShieldAlert, Wifi, Settings, AlertTriangle,
} from 'lucide-react';

/* ------------------------------------------------------------------ tokens */

const TOKENS = {
  dark: {
    background:    '#0A0B10',
    surface:       '#141620',
    surfaceRaised: '#1C1F2E',
    border:        '#2A2E42',
    textPrimary:   '#FFFFFF',
    textSecondary: '#8E95A5',
    brand:         '#F59E0B',
    positive:      '#10B981',
    negative:      '#F43F5E',
  },
  light: {
    background:    '#F6F8FA',
    surface:       '#FFFFFF',
    surfaceRaised: '#FFFFFF',
    border:        '#E2E8F0',
    textPrimary:   '#0F172A',
    textSecondary: '#64748B',
    brand:         '#D97706',
    positive:      '#0D9488',
    negative:      '#E11D48',
  },
};

/** Matches AppTokens.fillOf / strokeOf: light mode tints more weakly, because
 *  the same alpha over white reads louder than over obsidian. */
const fillOf   = (hex, isDark) => hex + (isDark ? '1F' : '14'); // 12% / 8%
const strokeOf = (hex, isDark) => hex + (isDark ? '61' : '47'); // 38% / 28%

/** Matches AppTokens.pnl(): exactly zero is secondary text, not green.
 *  A basket sitting flat is not a winning one. */
const pnlColor = (v, t) => (v > 0 ? t.positive : v < 0 ? t.negative : t.textSecondary);

const money = (v, ccy = 'USD') =>
  `${v < 0 ? '−' : ''}${Math.abs(v).toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 })} ${ccy}`;
const signed = (v) => `${v > 0 ? '+' : v < 0 ? '−' : ''}${Math.abs(v).toFixed(2)}`;

/* -------------------------------------------------------------------- data */

const ACCOUNT = {
  broker: 'Exness-MT5Real8',
  currency: 'USD',
  balance: 24_812.40,
  equity: 24_600.00,
  marginLevelEstimate: 842.6,
  latencyMs: 38,
  connection: 'connected',
};

/** RecommendationRiskBudget — maxAccountDrawdownPercent defaults to 20. */
const RISK = { maxAccountDrawdownPercent: 20, usedDrawdownPercent: 6.4 };

/** BasketStatusPayload.totalFloatingPnl is EA-owned legs only; hand-opened
 *  positions are reported separately as unmanagedFloatingPnl. */
const BASKET = { totalFloatingPnl: -212.40, unmanagedFloatingPnl: 46.10 };

/** SymbolExposureEntry[] */
const EXPOSURE = [
  { symbol: 'XAUUSD', openLots: 0.60, pendingLots: 0.20, activeRiskUsd: 412.0 },
  { symbol: 'EURUSD', openLots: 0.30, pendingLots: 0.00, activeRiskUsd: 186.5 },
  { symbol: 'GBPJPY', openLots: 0.15, pendingLots: 0.10, activeRiskUsd: 98.2 },
];

/** BasketPosition[] — tranche is one of A-Scalp / B-Structure / C-Runner / Grid-Ln */
const POSITIONS = [
  { ticket: 418_224_901, symbol: 'XAUUSD', tranche: 'C-Runner',   direction: 'BUY',  volume: 0.30, openPrice: 2_338.12, currentPrice: 2_331.90, floatingPnl: -186.60 },
  { ticket: 418_224_887, symbol: 'EURUSD', tranche: 'B-Structure', direction: 'SELL', volume: 0.30, openPrice: 1.08640, currentPrice: 1.08512, floatingPnl:   38.40 },
  { ticket: 418_223_115, symbol: 'GBPJPY', tranche: 'A-Scalp',    direction: 'BUY',  volume: 0.15, openPrice: 197.412, currentPrice: 197.106, floatingPnl:  -64.20 },
];

/** Equity samples from the session-local EquityHistory ring buffer. */
const EQUITY_SERIES = [
  24_940, 24_902, 24_955, 24_880, 24_812, 24_768, 24_795, 24_710,
  24_664, 24_702, 24_648, 24_590, 24_612, 24_558, 24_600,
];

/** StrategyRecommendation */
const NUDGE = {
  symbol: 'XAUUSD',
  regime: 'TRENDING',
  adxValue: 31.4,
  message:
    'XAUUSD has been trending for 40 minutes and your runner is 186.60 down against it. ' +
    'Grid deploys are blocked while the market trends.',
};

/* ------------------------------------------------------------------ charts */

/** Concentric ring progress. Two rings: drawdown used, and margin level. */
function RingChart({ rings, size = 172, t }) {
  const stroke = 12;
  const gap = 6;
  return (
    <svg width={size} height={size} viewBox={`0 0 ${size} ${size}`} role="img">
      {rings.map((ring, i) => {
        const r = size / 2 - stroke / 2 - i * (stroke + gap);
        const circumference = 2 * Math.PI * r;
        const pct = Math.max(0, Math.min(1, ring.value / ring.max));
        return (
          <g key={ring.label} transform={`rotate(-90 ${size / 2} ${size / 2})`}>
            <circle
              cx={size / 2} cy={size / 2} r={r} fill="none"
              stroke={t.border} strokeWidth={stroke}
            />
            <circle
              cx={size / 2} cy={size / 2} r={r} fill="none"
              stroke={ring.color} strokeWidth={stroke} strokeLinecap="round"
              strokeDasharray={`${circumference * pct} ${circumference}`}
            />
          </g>
        );
      })}
    </svg>
  );
}

/** Smooth gradient line. Catmull-Rom → cubic, with a vertical fade fill. */
function GradientLine({ series, width = 320, height = 72, color, id }) {
  const path = useMemo(() => {
    const min = Math.min(...series);
    const max = Math.max(...series);
    const span = max - min || 1;
    const pts = series.map((v, i) => [
      (i / (series.length - 1)) * width,
      height - ((v - min) / span) * (height - 8) - 4,
    ]);
    // Catmull-Rom control points, expressed as cubic Béziers.
    let d = `M ${pts[0][0]} ${pts[0][1]}`;
    for (let i = 0; i < pts.length - 1; i++) {
      const p0 = pts[i - 1] || pts[i];
      const p1 = pts[i];
      const p2 = pts[i + 1];
      const p3 = pts[i + 2] || p2;
      d += ` C ${p1[0] + (p2[0] - p0[0]) / 6} ${p1[1] + (p2[1] - p0[1]) / 6},` +
           ` ${p2[0] - (p3[0] - p1[0]) / 6} ${p2[1] - (p3[1] - p1[1]) / 6},` +
           ` ${p2[0]} ${p2[1]}`;
    }
    return { d, fill: `${d} L ${width} ${height} L 0 ${height} Z` };
  }, [series, width, height]);

  return (
    <svg width="100%" height={height} viewBox={`0 0 ${width} ${height}`} preserveAspectRatio="none" role="img">
      <defs>
        <linearGradient id={id} x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stopColor={color} stopOpacity="0.28" />
          <stop offset="100%" stopColor={color} stopOpacity="0" />
        </linearGradient>
      </defs>
      <path d={path.fill} fill={`url(#${id})`} />
      <path d={path.d} fill="none" stroke={color} strokeWidth="2" strokeLinecap="round" />
    </svg>
  );
}

/** Segmented horizontal bar, one segment per symbol. */
function SegmentedBar({ segments, t }) {
  const total = segments.reduce((s, x) => s + x.value, 0) || 1;
  const palette = [t.brand, t.positive, t.textSecondary];
  return (
    <div>
      <div className="flex h-2.5 w-full gap-1 overflow-hidden">
        {segments.map((s, i) => (
          <div
            key={s.label}
            className="h-full rounded-full"
            style={{ width: `${Math.max(4, (s.value / total) * 100)}%`, background: palette[i % palette.length] }}
          />
        ))}
      </div>
      <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1.5">
        {segments.map((s, i) => (
          <div key={s.label} className="flex items-center gap-1.5">
            <span className="h-2 w-2 rounded-full" style={{ background: palette[i % palette.length] }} />
            <span className="text-xs" style={{ color: t.textSecondary }}>{s.label}</span>
            <span className="text-xs tabular-nums" style={{ color: t.textPrimary }}>{s.display}</span>
          </div>
        ))}
      </div>
    </div>
  );
}

/* -------------------------------------------------------------------- atoms */

function Card({ children, className = '', t, isDark, raised = false }) {
  return (
    <div
      className={`rounded-2xl p-4 ${className}`}
      style={{
        background: raised ? t.surfaceRaised : t.surface,
        border: `1px solid ${t.border}`,
        // Dark mode separates surfaces with a border; light mode with a
        // shadow. A shadow on an obsidian ground is invisible.
        boxShadow: isDark ? 'none' : '0 1px 3px rgba(15,23,42,0.08)',
      }}
    >
      {children}
    </div>
  );
}

function Label({ children, t }) {
  return <div className="text-xs font-medium tracking-wide" style={{ color: t.textSecondary }}>{children}</div>;
}

function StatusPill({ icon: Icon, label, tone, t, isDark }) {
  return (
    <div
      className="inline-flex items-center gap-1.5 rounded-full px-2.5 py-1"
      style={{ background: fillOf(tone, isDark), border: `1px solid ${strokeOf(tone, isDark)}` }}
    >
      <Icon size={13} style={{ color: tone }} />
      <span className="text-xs font-medium" style={{ color: tone }}>{label}</span>
    </div>
  );
}

/* --------------------------------------------------------------- dashboard */

export default function MetaTraderXDashboard() {
  const [isDarkMode, setIsDarkMode] = useState(true);
  const t = isDarkMode ? TOKENS.dark : TOKENS.light;

  const accountPnl = BASKET.totalFloatingPnl + BASKET.unmanagedFloatingPnl;
  const remaining = RISK.maxAccountDrawdownPercent - RISK.usedDrawdownPercent;

  // Drawdown ring warms from brand toward negative as the ceiling nears.
  const drawdownColor = RISK.usedDrawdownPercent / RISK.maxAccountDrawdownPercent > 0.6 ? t.negative : t.brand;

  return (
    <div className="min-h-screen w-full pb-24" style={{ background: t.background, color: t.textPrimary }}>
      <div className="mx-auto max-w-md px-4 pt-5">

        {/* header ------------------------------------------------------- */}
        <header className="mb-4 flex items-center justify-between">
          <div>
            <div className="text-xl font-semibold">Dashboard</div>
            <div className="text-xs" style={{ color: t.textSecondary }}>{ACCOUNT.broker}</div>
          </div>
          <div className="flex items-center gap-2">
            <button
              className="rounded-full p-2"
              style={{ background: t.surface, border: `1px solid ${t.border}` }}
              onClick={() => setIsDarkMode((v) => !v)}
              aria-label={isDarkMode ? 'Switch to light mode' : 'Switch to dark mode'}
            >
              {isDarkMode ? <Sun size={16} style={{ color: t.brand }} /> : <Moon size={16} style={{ color: t.brand }} />}
            </button>
            <button className="rounded-full p-2" style={{ background: t.surface, border: `1px solid ${t.border}` }} aria-label="Settings">
              <Settings size={16} style={{ color: t.textSecondary }} />
            </button>
            {/* PANIC is always visible and always enabled, on every screen. */}
            <button
              className="rounded-full p-2"
              style={{ background: fillOf(t.negative, isDarkMode), border: `1px solid ${strokeOf(t.negative, isDarkMode)}` }}
              aria-label="PANIC: close all positions"
            >
              <ShieldAlert size={16} style={{ color: t.negative }} />
            </button>
          </div>
        </header>

        <div className="mb-4 flex items-center gap-2">
          <StatusPill icon={Wifi} label="Connected" tone={t.positive} t={t} isDark={isDarkMode} />
          <span className="text-xs tabular-nums" style={{ color: t.textSecondary }}>{ACCOUNT.latencyMs} ms</span>
        </div>

        {/* hero --------------------------------------------------------- */}
        <Card t={t} isDark={isDarkMode} className="mb-3">
          <Label t={t}>EQUITY</Label>
          <div className="mt-1 text-3xl font-semibold tabular-nums tracking-tight">
            {money(ACCOUNT.equity, ACCOUNT.currency)}
          </div>
          <div className="mt-1 flex items-center gap-2">
            <span className="text-sm font-medium tabular-nums" style={{ color: pnlColor(accountPnl, t) }}>
              {signed(accountPnl)} {ACCOUNT.currency}
            </span>
            <span className="text-xs" style={{ color: t.textSecondary }}>floating · all legs</span>
          </div>
          <div className="mt-3">
            <GradientLine
              series={EQUITY_SERIES}
              color={pnlColor(EQUITY_SERIES.at(-1) - EQUITY_SERIES[0], t)}
              id="equity-gradient"
            />
            <div className="mt-1 text-[11px]" style={{ color: t.textSecondary }}>
              This session only — equity history is not stored between launches.
            </div>
          </div>
        </Card>

        {/* rings -------------------------------------------------------- */}
        <Card t={t} isDark={isDarkMode} className="mb-3">
          <div className="flex items-center gap-4">
            <div className="relative shrink-0">
              <RingChart
                t={t}
                rings={[
                  { label: 'drawdown', value: RISK.usedDrawdownPercent, max: RISK.maxAccountDrawdownPercent, color: drawdownColor },
                  { label: 'margin', value: Math.min(ACCOUNT.marginLevelEstimate, 1000), max: 1000, color: t.positive },
                ]}
              />
              <div className="absolute inset-0 flex flex-col items-center justify-center">
                <div className="text-2xl font-semibold tabular-nums">{remaining.toFixed(1)}%</div>
                <div className="text-[10px]" style={{ color: t.textSecondary }}>headroom</div>
              </div>
            </div>
            <div className="flex-1 space-y-3">
              <div>
                <Label t={t}>DRAWDOWN USED</Label>
                <div className="text-base font-semibold tabular-nums" style={{ color: drawdownColor }}>
                  {RISK.usedDrawdownPercent.toFixed(1)}% of {RISK.maxAccountDrawdownPercent}%
                </div>
              </div>
              <div>
                <Label t={t}>MARGIN LEVEL</Label>
                <div className="text-base font-semibold tabular-nums" style={{ color: t.positive }}>
                  {ACCOUNT.marginLevelEstimate.toFixed(0)}%
                </div>
              </div>
              <div>
                <Label t={t}>BALANCE</Label>
                <div className="text-base font-semibold tabular-nums">{money(ACCOUNT.balance, ACCOUNT.currency)}</div>
              </div>
            </div>
          </div>
        </Card>

        {/* AI nudge ----------------------------------------------------- */}
        <div
          className="mb-3 rounded-2xl p-4"
          style={{ background: fillOf(t.brand, isDarkMode), border: `1px solid ${strokeOf(t.brand, isDarkMode)}` }}
        >
          <div className="mb-1.5 flex items-center gap-2">
            <Sparkles size={15} style={{ color: t.brand }} />
            <span className="text-sm font-semibold" style={{ color: t.brand }}>Smart nudge</span>
            <span className="ml-auto text-[10px] tabular-nums" style={{ color: t.textSecondary }}>
              ADX {NUDGE.adxValue}
            </span>
          </div>
          <p className="text-sm leading-relaxed">{NUDGE.message}</p>
          <div className="mt-2 text-[11px]" style={{ color: t.textSecondary }}>
            Read from your live risk and regime data. It never places or closes a trade.
          </div>
        </div>

        {/* exposure ----------------------------------------------------- */}
        <Card t={t} isDark={isDarkMode} className="mb-3">
          <div className="mb-3 flex items-center justify-between">
            <Label t={t}>EXPOSURE BY SYMBOL</Label>
            <span className="text-xs tabular-nums" style={{ color: t.textSecondary }}>
              {EXPOSURE.reduce((s, e) => s + e.activeRiskUsd, 0).toFixed(0)} USD at risk
            </span>
          </div>
          <SegmentedBar
            t={t}
            segments={EXPOSURE.map((e) => ({
              label: e.symbol,
              value: e.activeRiskUsd,
              display: `${e.openLots.toFixed(2)} lots`,
            }))}
          />
        </Card>

        {/* positions ---------------------------------------------------- */}
        <Card t={t} isDark={isDarkMode} className="mb-3">
          <div className="mb-3 flex items-center justify-between">
            <Label t={t}>OPEN POSITIONS</Label>
            <span className="text-xs" style={{ color: t.brand }}>See all {POSITIONS.length}</span>
          </div>
          <div className="space-y-2.5">
            {POSITIONS.map((p) => {
              const up = p.direction === 'BUY';
              return (
                <div key={p.ticket} className="flex items-center gap-3">
                  <div
                    className="flex h-8 w-8 shrink-0 items-center justify-center rounded-xl"
                    style={{ background: fillOf(up ? t.positive : t.negative, isDarkMode) }}
                  >
                    {up
                      ? <TrendingUp size={15} style={{ color: t.positive }} />
                      : <TrendingDown size={15} style={{ color: t.negative }} />}
                  </div>
                  <div className="min-w-0 flex-1">
                    <div className="truncate text-sm font-medium">
                      {p.symbol} <span style={{ color: t.textSecondary }}>· {p.volume.toFixed(2)}</span>
                    </div>
                    <div className="text-[11px]" style={{ color: t.textSecondary }}>
                      {p.tranche} · #{p.ticket}
                    </div>
                  </div>
                  <div className="text-sm font-semibold tabular-nums" style={{ color: pnlColor(p.floatingPnl, t) }}>
                    {signed(p.floatingPnl)}
                  </div>
                </div>
              );
            })}
          </div>
        </Card>

        {/* a warning card, showing the negative tone in context ---------- */}
        <div
          className="mb-3 flex items-start gap-2.5 rounded-2xl p-3.5"
          style={{ background: fillOf(t.negative, isDarkMode), border: `1px solid ${strokeOf(t.negative, isDarkMode)}` }}
        >
          <AlertTriangle size={16} className="mt-0.5 shrink-0" style={{ color: t.negative }} />
          <p className="text-xs leading-relaxed">
            A hedge does not reduce this loss — it freezes it, and costs spread, commission and swap to do so.
          </p>
        </div>
      </div>

      {/* bottom nav with docked glowing FAB ------------------------------ */}
      <nav
        className="fixed inset-x-0 bottom-0 mx-auto flex h-16 max-w-md items-center justify-around px-2"
        style={{ background: t.surface, borderTop: `1px solid ${t.border}` }}
      >
        <NavItem icon={LayoutDashboard} label="Dashboard" active t={t} />
        <NavItem icon={ListOrdered} label="Positions" t={t} />

        {/* The centre slot is Execution. Elevated out of the bar and glowing,
            because it is the only destructive-capable action in the nav. */}
        <div className="relative -mt-8 flex w-16 justify-center">
          <button
            className="flex h-14 w-14 items-center justify-center rounded-full"
            style={{
              background: t.brand,
              color: isDarkMode ? '#000000' : '#FFFFFF',
              boxShadow: `0 0 ${isDarkMode ? 24 : 16}px 2px ${t.brand}${isDarkMode ? '73' : '47'}`,
            }}
            aria-label="Execution"
          >
            <Zap size={22} />
          </button>
        </div>

        <NavItem icon={LineChart} label="Analytics" t={t} />
        <NavItem icon={Sparkles} label="Assistant" t={t} />
      </nav>
    </div>
  );
}

function NavItem({ icon: Icon, label, active = false, t }) {
  const color = active ? t.brand : t.textSecondary;
  return (
    <button className="flex w-16 flex-col items-center gap-1" aria-current={active ? 'page' : undefined}>
      <Icon size={19} style={{ color }} />
      {/* Labels stay visible on all four non-centre items: the Flutter widget
          tests tap these by text, and an icon-only bar is also worse for
          anyone who does not recognise the glyphs. */}
      <span className="text-[10px] font-medium" style={{ color }}>{label}</span>
    </button>
  );
}
