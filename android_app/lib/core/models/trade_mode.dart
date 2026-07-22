/// Execution mode selected on the dashboard's mode toggle.
enum TradeMode {
  manualExecution('Manual Execution'),
  autoStrategy('Auto-Strategy');

  const TradeMode(this.label);

  final String label;
}
