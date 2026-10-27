/// A pre-written question the trader can tap to fill the Assistant's text
/// box, rather than typing from scratch. Purely a starting point now --
/// every question, canned or free-form, is answered by the LLM behind
/// Q_ASSISTANT (assistant_tab.dart), not resolved locally.
enum AssistantQuery {
  drawdown('Where is my drawdown?'),
  costingMe('What is costing me most?'),
  // The empty state shows the first four, so the two lookups-backed
  // questions (trade history, market structure) sit ahead of the rest.
  lostThisWeek('What lost me money this week?'),
  structure('Where is price in the market structure?'),
  regime('Is this market trending?'),
  exposure('What is my biggest exposure?'),
  standing('What rules are armed?');

  const AssistantQuery(this.label);

  final String label;
}
