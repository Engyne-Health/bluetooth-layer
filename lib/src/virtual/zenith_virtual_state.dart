import 'package:meta/meta.dart';

import '../protocol/zenith_messages.dart';

/// What the activity clock on the glasses is doing (device state byte of `0x02/0x05`).
enum ZenithActivityState { ended, started, paused }

/// Which way a log entry travelled. [note] is for things the virtual unit itself did (display cleared, link dropped).
enum ZenithVirtualDirection { fromApp, toApp, note }

/// One line of the virtual unit's frame log: a decoded frame (as hex, rebuilt with its CRC) and a short summary.
class ZenithVirtualLogEntry {
  final DateTime time;
  final ZenithVirtualDirection direction;
  final String hex;
  final String summary;

  const ZenithVirtualLogEntry({required this.time, required this.direction, required this.hex, required this.summary});

  @override
  bool operator ==(Object other) =>
      other is ZenithVirtualLogEntry &&
      other.time == time &&
      other.direction == direction &&
      other.hex == hex &&
      other.summary == summary;

  @override
  int get hashCode => Object.hash(time, direction, hex, summary);

  @override
  String toString() => '${direction.name} $summary';
}

/// A goal-achieved popup the unit is showing. The view hides it about five seconds after [shownAt]; the state keeps it.
class ZenithVirtualPopup {
  final String text;
  final DateTime shownAt;

  const ZenithVirtualPopup(this.text, this.shownAt);

  @override
  bool operator ==(Object other) => other is ZenithVirtualPopup && other.text == text && other.shownAt == shownAt;

  @override
  int get hashCode => Object.hash(text, shownAt);
}

/// A notification popup (`0x05`): an app name and a title. The view hides it about six seconds after [shownAt].
class ZenithVirtualNotification {
  final String appName;
  final String title;
  final DateTime shownAt;

  const ZenithVirtualNotification(this.appName, this.title, this.shownAt);

  @override
  bool operator ==(Object other) =>
      other is ZenithVirtualNotification &&
      other.appName == appName &&
      other.title == title &&
      other.shownAt == shownAt;

  @override
  int get hashCode => Object.hash(appName, title, shownAt);
}

/// An AI reminder (`0x03/0x0A` or `0x0B`): a field name, a value and an up/down/same indicator (0, 1, 2).
class ZenithVirtualReminder {
  final String? name;
  final String? value;
  final int status;
  final bool auto;
  final DateTime shownAt;

  const ZenithVirtualReminder({
    required this.name,
    required this.value,
    required this.status,
    required this.auto,
    required this.shownAt,
  });

  @override
  bool operator ==(Object other) =>
      other is ZenithVirtualReminder &&
      other.name == name &&
      other.value == value &&
      other.status == status &&
      other.auto == auto &&
      other.shownAt == shownAt;

  @override
  int get hashCode => Object.hash(name, value, status, auto, shownAt);
}

/// The two dashboard fields of `0x02/0x02` (Gauge mode): a field ID and a float value each.
class ZenithVirtualDashboard {
  final int leftFieldId;
  final double leftValue;
  final int rightFieldId;
  final double rightValue;

  const ZenithVirtualDashboard({
    required this.leftFieldId,
    required this.leftValue,
    required this.rightFieldId,
    required this.rightValue,
  });

  @override
  bool operator ==(Object other) =>
      other is ZenithVirtualDashboard &&
      other.leftFieldId == leftFieldId &&
      other.leftValue == leftValue &&
      other.rightFieldId == rightFieldId &&
      other.rightValue == rightValue;

  @override
  int get hashCode => Object.hash(leftFieldId, leftValue, rightFieldId, rightValue);
}

const Object _unset = Object();

/// Everything the virtual glasses currently show or have been told, plus counters and the frame log. Immutable: the
/// unit replaces it on every change, so a [ValueListenable] of it notifies on each frame.
@immutable
class ZenithVirtualState {
  /// Whether the unit accepts connections (false = out of range or switched off; see `setConnected`).
  final bool available;

  /// Whether a link is currently open.
  final bool linked;

  // ---- Data fields -----------------------------------------------------------------------------------------------

  /// The latest `0x02/0x06` switch-field set, in order (Ride 1 to 4 show the first four).
  final List<ZenithField> switchFields;

  /// The latest `0x02/0x00` field values (null = not displayed).
  final List<String?> fieldValues;

  /// `0x02/0x04`, 0 to 100, or null before any is received.
  final int? progressPercent;

  // ---- Activity clock --------------------------------------------------------------------------------------------

  final ZenithActivityState activityState;
  final int elapsedSeconds;

  /// When the activity time arrived, so a view can tick the clock locally (it only syncs every 30 s).
  final DateTime? activityReceivedAt;

  // ---- Navigation ------------------------------------------------------------------------------------------------

  final bool navActive;

  /// The route count announced by the nav start (one byte; 0 when none).
  final int navExpectedPoints;
  final List<ZenithPoint> routePoints;
  final int passedCount;
  final ZenithPoint? lastPassed;
  final String? routeText;
  final String? positionText;
  final int? turnIconId;
  final String? turnText;

  // ---- Popups and reminders --------------------------------------------------------------------------------------

  final ZenithVirtualPopup? popup;
  final ZenithVirtualNotification? notification;
  final ZenithVirtualReminder? aiReminder;
  final ZenithVirtualDashboard? dashboard;

  /// The six indicators of `0x02/0x03` (variable fields 1-4, dashboard fields 1-2): 0 none, 1 up, 2 down.
  final List<int> averageStatus;

  /// When the last `0x02/0x03` arrived. The page says the indicators show briefly and then hide, so a viewer shows
  /// them for a few seconds after this.
  final DateTime? averageStatusAt;

  // ---- Device settings -------------------------------------------------------------------------------------------

  final int brightness;
  final int volume;

  /// 0, 1 or 2 (set names Default, Gauge, Minimal; read names Standard, Dashboard, Focus).
  final int uiMode;
  final int displayStatusBits;
  final int battery;
  final bool charging;

  /// The Unix time the app last synced, as received (seconds or milliseconds: the page does not say), and when.
  final int? syncedUnixTime;
  final DateTime? timeSyncedAt;

  /// Layout overrides per UI mode: mode, then module ID.
  final Map<int, Map<int, ZenithModulePlacement>> layoutByMode;

  /// The last button press the app sent with `0x06/0x00` (`left`, `right` or `power`) and when.
  final String? lastAppButton;
  final DateTime? lastAppButtonAt;

  // ---- Counters, warnings, log -----------------------------------------------------------------------------------

  final int framesReceived;
  final int bytesReceived;
  final int crcErrors;
  final DateTime? lastFrameAt;

  /// Spec violations and things a real unit would object to, newest last (capped at 100).
  final List<String> warnings;

  /// Frame log, newest last (capped at 200).
  final List<ZenithVirtualLogEntry> log;

  const ZenithVirtualState({
    this.available = true,
    this.linked = false,
    this.switchFields = const [],
    this.fieldValues = const [],
    this.progressPercent,
    this.activityState = ZenithActivityState.ended,
    this.elapsedSeconds = 0,
    this.activityReceivedAt,
    this.navActive = false,
    this.navExpectedPoints = 0,
    this.routePoints = const [],
    this.passedCount = 0,
    this.lastPassed,
    this.routeText,
    this.positionText,
    this.turnIconId,
    this.turnText,
    this.popup,
    this.notification,
    this.aiReminder,
    this.dashboard,
    this.averageStatus = const [0, 0, 0, 0, 0, 0],
    this.averageStatusAt,
    this.brightness = 50,
    this.volume = 40,
    this.uiMode = 0,
    this.displayStatusBits = 0,
    this.battery = 80,
    this.charging = false,
    this.syncedUnixTime,
    this.timeSyncedAt,
    this.layoutByMode = const {},
    this.lastAppButton,
    this.lastAppButtonAt,
    this.framesReceived = 0,
    this.bytesReceived = 0,
    this.crcErrors = 0,
    this.lastFrameAt,
    this.warnings = const [],
    this.log = const [],
  });

  /// Layout overrides for the current UI mode (module ID to placement). Empty = every module at its default.
  Map<int, ZenithModulePlacement> get layoutOverrides => layoutByMode[uiMode] ?? const {};

  /// Copy with changes. Nullable fields use a sentinel so passing `null` clears them and omitting keeps them.
  ZenithVirtualState copyWith({
    bool? available,
    bool? linked,
    List<ZenithField>? switchFields,
    List<String?>? fieldValues,
    Object? progressPercent = _unset,
    ZenithActivityState? activityState,
    int? elapsedSeconds,
    Object? activityReceivedAt = _unset,
    bool? navActive,
    int? navExpectedPoints,
    List<ZenithPoint>? routePoints,
    int? passedCount,
    Object? lastPassed = _unset,
    Object? routeText = _unset,
    Object? positionText = _unset,
    Object? turnIconId = _unset,
    Object? turnText = _unset,
    Object? popup = _unset,
    Object? notification = _unset,
    Object? aiReminder = _unset,
    Object? dashboard = _unset,
    List<int>? averageStatus,
    Object? averageStatusAt = _unset,
    int? brightness,
    int? volume,
    int? uiMode,
    int? displayStatusBits,
    int? battery,
    bool? charging,
    Object? syncedUnixTime = _unset,
    Object? timeSyncedAt = _unset,
    Map<int, Map<int, ZenithModulePlacement>>? layoutByMode,
    Object? lastAppButton = _unset,
    Object? lastAppButtonAt = _unset,
    int? framesReceived,
    int? bytesReceived,
    int? crcErrors,
    Object? lastFrameAt = _unset,
    List<String>? warnings,
    List<ZenithVirtualLogEntry>? log,
  }) {
    T? pick<T>(Object? value, T? current) => identical(value, _unset) ? current : value as T?;
    return ZenithVirtualState(
      available: available ?? this.available,
      linked: linked ?? this.linked,
      switchFields: switchFields ?? this.switchFields,
      fieldValues: fieldValues ?? this.fieldValues,
      progressPercent: pick<int>(progressPercent, this.progressPercent),
      activityState: activityState ?? this.activityState,
      elapsedSeconds: elapsedSeconds ?? this.elapsedSeconds,
      activityReceivedAt: pick<DateTime>(activityReceivedAt, this.activityReceivedAt),
      navActive: navActive ?? this.navActive,
      navExpectedPoints: navExpectedPoints ?? this.navExpectedPoints,
      routePoints: routePoints ?? this.routePoints,
      passedCount: passedCount ?? this.passedCount,
      lastPassed: pick<ZenithPoint>(lastPassed, this.lastPassed),
      routeText: pick<String>(routeText, this.routeText),
      positionText: pick<String>(positionText, this.positionText),
      turnIconId: pick<int>(turnIconId, this.turnIconId),
      turnText: pick<String>(turnText, this.turnText),
      popup: pick<ZenithVirtualPopup>(popup, this.popup),
      notification: pick<ZenithVirtualNotification>(notification, this.notification),
      aiReminder: pick<ZenithVirtualReminder>(aiReminder, this.aiReminder),
      dashboard: pick<ZenithVirtualDashboard>(dashboard, this.dashboard),
      averageStatus: averageStatus ?? this.averageStatus,
      averageStatusAt: pick<DateTime>(averageStatusAt, this.averageStatusAt),
      brightness: brightness ?? this.brightness,
      volume: volume ?? this.volume,
      uiMode: uiMode ?? this.uiMode,
      displayStatusBits: displayStatusBits ?? this.displayStatusBits,
      battery: battery ?? this.battery,
      charging: charging ?? this.charging,
      syncedUnixTime: pick<int>(syncedUnixTime, this.syncedUnixTime),
      timeSyncedAt: pick<DateTime>(timeSyncedAt, this.timeSyncedAt),
      layoutByMode: layoutByMode ?? this.layoutByMode,
      lastAppButton: pick<String>(lastAppButton, this.lastAppButton),
      lastAppButtonAt: pick<DateTime>(lastAppButtonAt, this.lastAppButtonAt),
      framesReceived: framesReceived ?? this.framesReceived,
      bytesReceived: bytesReceived ?? this.bytesReceived,
      crcErrors: crcErrors ?? this.crcErrors,
      lastFrameAt: pick<DateTime>(lastFrameAt, this.lastFrameAt),
      warnings: warnings ?? this.warnings,
      log: log ?? this.log,
    );
  }

  List<Object?> get _props => [
    available,
    linked,
    switchFields,
    fieldValues,
    progressPercent,
    activityState,
    elapsedSeconds,
    activityReceivedAt,
    navActive,
    navExpectedPoints,
    routePoints,
    passedCount,
    lastPassed,
    routeText,
    positionText,
    turnIconId,
    turnText,
    popup,
    notification,
    aiReminder,
    dashboard,
    averageStatus,
    averageStatusAt,
    brightness,
    volume,
    uiMode,
    displayStatusBits,
    battery,
    charging,
    syncedUnixTime,
    timeSyncedAt,
    layoutByMode,
    lastAppButton,
    lastAppButtonAt,
    framesReceived,
    bytesReceived,
    crcErrors,
    lastFrameAt,
    warnings,
    log,
  ];

  static bool _same(Object? a, Object? b) {
    if (identical(a, b)) return true;
    if (a is List && b is List) {
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (!_same(a[i], b[i])) return false;
      }
      return true;
    }
    if (a is Map && b is Map) {
      if (a.length != b.length) return false;
      for (final key in a.keys) {
        if (!b.containsKey(key) || !_same(a[key], b[key])) return false;
      }
      return true;
    }
    return a == b;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ZenithVirtualState) return false;
    final mine = _props;
    final theirs = other._props;
    for (var i = 0; i < mine.length; i++) {
      if (!_same(mine[i], theirs[i])) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
    _props.map((p) => p is List ? Object.hashAll(p) : (p is Map ? Object.hashAllUnordered(p.keys) : p)),
  );
}
