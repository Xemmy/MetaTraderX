/// Terminal provisioning (vps_bridge's terminals/terminalProvisioner.ts):
/// MT5 accounts the bridge launched a terminal for because this app asked it
/// to (ADD_ACCOUNT), rather than ones somebody started by hand on the VPS.
///
/// One MT5 terminal can only be logged into one account, so adding an
/// account always means the bridge starting another terminal -- the account
/// then shows up in the ordinary account list once its EA connects, exactly
/// like a hand-started one. These models only track the provisioning side:
/// whether it worked, and whether the bridge can restart it.
library;

/// vps_bridge's `ManagedTerminalState`. An unrecognised value from a newer
/// bridge reads as [notConnected] -- the honest "not known to be running"
/// state, never one that claims health.
enum ManagedTerminalState {
  starting,
  running,
  notConnected,
  stopped,
  failed;

  static ManagedTerminalState fromWire(String? value) => switch (value) {
        'starting' => ManagedTerminalState.starting,
        'running' => ManagedTerminalState.running,
        'stopped' => ManagedTerminalState.stopped,
        'failed' => ManagedTerminalState.failed,
        _ => ManagedTerminalState.notConnected,
      };

  String get label => switch (this) {
        ManagedTerminalState.starting => 'Starting',
        ManagedTerminalState.running => 'Running',
        ManagedTerminalState.notConnected => 'Not connected',
        ManagedTerminalState.stopped => 'Stopped',
        ManagedTerminalState.failed => 'Failed',
      };
}

/// Which step a "starting" terminal is on (vps_bridge's `ManagedTerminalStage`),
/// in the order the bridge goes through them. A value from a newer bridge
/// reads as null on [ManagedTerminal.stage], i.e. a plain "Starting".
enum ManagedTerminalStage {
  cloning,
  configuring,
  launching,
  loggingIn;

  static ManagedTerminalStage? fromWire(String? value) => switch (value) {
        'cloning' => ManagedTerminalStage.cloning,
        'configuring' => ManagedTerminalStage.configuring,
        'launching' => ManagedTerminalStage.launching,
        'logging_in' => ManagedTerminalStage.loggingIn,
        _ => null,
      };

  String get label => switch (this) {
        ManagedTerminalStage.cloning => 'Copying terminal…',
        ManagedTerminalStage.configuring => 'Applying preset…',
        ManagedTerminalStage.launching => 'Launching MetaTrader 5…',
        ManagedTerminalStage.loggingIn => 'Logging in…',
      };

  /// 1-based position, for "Step 2 of 4".
  int get step => index + 1;

  static const int total = 4;
}

/// One bridge-managed terminal (vps_bridge's `ManagedTerminalPayload`). The
/// bridge never sends the password back, so there is none here.
class ManagedTerminal {
  const ManagedTerminal({
    required this.login,
    required this.server,
    required this.preset,
    required this.state,
    required this.addedAt,
    this.lastError,
    this.stage,
    this.progress,
    this.standby = false,
    this.removed = false,
  });

  factory ManagedTerminal.fromJson(Map<String, dynamic> json) {
    return ManagedTerminal(
      login: json['login'] as String? ?? '',
      server: json['server'] as String? ?? '',
      preset: json['preset'] as String? ?? '',
      state: ManagedTerminalState.fromWire(json['state'] as String?),
      addedAt: DateTime.fromMillisecondsSinceEpoch((json['addedAt'] as num?)?.toInt() ?? 0, isUtc: true),
      lastError: json['lastError'] as String?,
      stage: ManagedTerminalStage.fromWire(json['stage'] as String?),
      progress: (json['progress'] as num?)?.clamp(0, 100).toInt(),
      standby: json['standby'] == true,
      removed: json['removed'] == true,
    );
  }

  final String login;
  final String server;
  final String preset;
  final ManagedTerminalState state;
  final DateTime addedAt;

  /// Why it isn't running, when the bridge knows. Null while healthy.
  final String? lastError;

  /// The step a [ManagedTerminalState.starting] terminal is on; null otherwise
  /// (or for a step this app doesn't know).
  final ManagedTerminalStage? stage;

  /// 0-100 while [stage] is [ManagedTerminalStage.cloning]; null for the other steps.
  final int? progress;

  /// Powered off on purpose (STOP_TERMINAL): [state] is then
  /// [ManagedTerminalState.stopped] with no error. False from a bridge that
  /// predates standby.
  final bool standby;

  /// Set on the final push after DELETE_TERMINAL; the app drops the entry.
  final bool removed;

  /// 0.0-1.0 across all steps while starting with a known [stage]; null when
  /// there is nothing to show (the row then falls back to a spinner).
  double? get startProgress {
    final current = stage;
    if (state != ManagedTerminalState.starting || current == null) return null;
    final within = current == ManagedTerminalStage.cloning ? (progress ?? 0) / 100 : 0.5;
    return ((current.index + within) / ManagedTerminalStage.total).clamp(0.0, 1.0);
  }
}

/// The bridge's MANAGED_TERMINALS reply.
///
/// [available] false means the bridge cannot add accounts at all (not on
/// Windows, or no template terminal configured) -- the app hides "Add
/// account" rather than offering a button that can only fail. [reason] says
/// which, for the settings-minded trader.
class ManagedTerminals {
  const ManagedTerminals({
    required this.available,
    this.reason,
    required this.maxTerminals,
    required this.terminals,
  });

  factory ManagedTerminals.fromJson(Map<String, dynamic> json) {
    final raw = json['terminals'];
    return ManagedTerminals(
      available: json['available'] == true,
      reason: json['reason'] as String?,
      maxTerminals: (json['maxTerminals'] as num?)?.toInt() ?? 0,
      terminals: raw is List
          ? [
              for (final entry in raw)
                if (entry is Map) ManagedTerminal.fromJson(entry.cast<String, dynamic>()),
            ]
          : const [],
    );
  }

  final bool available;
  final String? reason;
  final int maxTerminals;
  final List<ManagedTerminal> terminals;
}

/// The presets ADD_ACCOUNT accepts -- vps_bridge's addAccount.schema.ts
/// enum, i.e. mt5_ea/configs/*.set.
enum AccountPreset {
  standardAccount('Standard_Account', 'Standard account'),
  ftmoChallenge('FTMO_Challenge', 'FTMO / prop challenge');

  const AccountPreset(this.wireValue, this.label);

  final String wireValue;
  final String label;

  /// The preset a [ManagedTerminal.preset] names; null for one this app
  /// doesn't know (a newer bridge), so a caller falls back to its default.
  static AccountPreset? fromWire(String? value) {
    for (final preset in values) {
      if (preset.wireValue == value) return preset;
    }
    return null;
  }
}

/// An ADD_ACCOUNT payload. Built from the Add Account form and handed
/// straight to the WebSocket service; never persisted, so the password only
/// ever lives in memory for the length of one send.
class AddAccountRequest {
  const AddAccountRequest({
    required this.login,
    required this.server,
    required this.password,
    required this.preset,
    this.chartSymbol,
    this.chartPeriod,
  });

  final String login;
  final String server;
  final String password;
  final AccountPreset preset;

  /// Broker-native spelling of the chart BridgeEA attaches to. Null lets the
  /// bridge default it (EURUSD / M15, same as run-headless.ps1).
  final String? chartSymbol;
  final String? chartPeriod;

  Map<String, Object?> toJson() => {
        'login': login,
        'server': server,
        'password': password,
        'preset': preset.wireValue,
        if (chartSymbol != null && chartSymbol!.isNotEmpty) 'chartSymbol': chartSymbol,
        if (chartPeriod != null) 'chartPeriod': chartPeriod,
      };

  /// Mirrors the bridge schema's patterns, so the form can say what's wrong
  /// before sending rather than after an INVALID_PAYLOAD round trip. The
  /// bridge still re-validates: this is convenience, not the guard.
  static String? validateLogin(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter the MT5 login number';
    if (!RegExp(r'^[0-9]{1,20}$').hasMatch(v)) return 'Digits only';
    return null;
  }

  /// A server name exactly as MT5 spells it, or (bridge 1.45+) the server's
  /// address as host:port, which logs in without the broker being in any
  /// server list on the VPS.
  static String? validateServer(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return 'Enter the broker server, e.g. Exness-MT5Real8';
    if (v.contains(':')) {
      if (!RegExp(r'^[A-Za-z0-9.-]{1,64}:[0-9]{1,5}$').hasMatch(v)) {
        return 'An address is host:port, e.g. 185.97.160.18:443';
      }
      return null;
    }
    if (!RegExp(r'^[A-Za-z0-9 ._()-]{1,64}$').hasMatch(v)) return 'Letters, digits, spaces and . _ - ( ) only';
    return null;
  }

  static String? validatePassword(String? value) {
    final v = value ?? '';
    if (v.isEmpty) return 'Enter the account password';
    if (v.length > 64) return 'At most 64 characters';
    if (RegExp(r'[\x00-\x1F\x7F]').hasMatch(v)) return 'The password contains an unsupported character';
    return null;
  }

  static String? validateChartSymbol(String? value) {
    final v = value?.trim() ?? '';
    if (v.isEmpty) return null;
    if (!RegExp(r'^[A-Za-z0-9._#-]{1,32}$').hasMatch(v)) return 'Use the broker\'s own symbol name, e.g. XAUUSDm';
    return null;
  }

  static const List<String> chartPeriods = ['M1', 'M5', 'M15', 'M30', 'H1', 'H4', 'D1', 'W1', 'MN1'];
}
