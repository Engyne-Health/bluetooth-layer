import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:zenith_sdk/zenith_sdk.dart';

enum LogKind { tx, rx, frame, event, error }

class LogEntry {
  final DateTime time;
  final LogKind kind;
  final String text;

  LogEntry(this.time, this.kind, this.text);

  String get line {
    final t = time;
    String two(int n) => n.toString().padLeft(2, '0');
    final ms = t.millisecond.toString().padLeft(3, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.$ms ${kind.name.toUpperCase().padRight(5)} $text';
  }
}

/// Everything the probe screens share: the BLE transport, the client, the scan list, the log and the settings.
class ProbeController extends ChangeNotifier {
  static const _notesKey = 'probe_notes';
  static const _gaugeResultsKey = 'probe_gauge_results';
  static const _maxLog = 3000;

  final FlutterReactiveBleTransport transport = FlutterReactiveBleTransport();
  late ZenithClient client;

  final List<LogEntry> log = [];
  final Map<String, ZenithScanResult> scanResults = {};
  StreamSubscription<ZenithScanResult>? _scanSub;
  StreamSubscription<ZenithConnectionState>? _stateSub;
  StreamSubscription<ZenithDeviceInfo>? _infoSub;

  ZenithScanStrategy strategy = ZenithScanStrategy.nameOrUuid16;
  bool showAllAdverts = false;
  bool scanning = false;
  String? scanError;

  /// The device chosen on the Scan tab (or typed on the Device tab).
  String deviceId = '';

  /// Send every command from the Commands tab with protocol version 3 instead of the negotiated one.
  bool sendVersion3 = false;

  ZenithTimeUnit timeUnit = ZenithTimeUnit.seconds;
  bool retryFailedConnect = false;
  bool syncTimeOnConnect = true;

  String notes = '';
  Timer? _notesSave;

  /// What each dashboard field ID showed on the gauges, typed by the tester on the Gauges tab: ID -> (left, right).
  final Map<int, ({String left, String right})> gaugeResults = {};
  Timer? _gaugeSave;

  ProbeController() {
    _buildClient();
    unawaited(_loadNotes());
    unawaited(_loadGaugeResults());
  }

  void setStrategy(ZenithScanStrategy value) {
    strategy = value;
    notifyListeners();
  }

  void setShowAllAdverts(bool value) {
    showAllAdverts = value;
    notifyListeners();
  }

  void setSendVersion3(bool value) {
    sendVersion3 = value;
    notifyListeners();
  }

  Future<void> setTimeUnit(ZenithTimeUnit value) async {
    timeUnit = value;
    await applyOptions();
  }

  ZenithConnectionState get state => client.state;
  ZenithDeviceInfo get info => client.info;

  void _buildClient() {
    _stateSub?.cancel();
    _infoSub?.cancel();
    client = ZenithClient(
      transport: transport,
      options: ZenithClientOptions(
        timeUnit: timeUnit,
        retryFailedConnect: retryFailedConnect,
        syncTimeOnConnect: syncTimeOnConnect,
        // Do not poll the battery behind the tester's back: every frame in the log should be one they asked for.
        pollBattery: false,
      ),
      onLog: _onClientLog,
    );
    _stateSub = client.connection.listen((s) {
      _add(LogKind.event, 'state ${s.phase.name}${s.reason == null ? '' : ' (${s.reason})'}'
          '${s.likelyAnotherController ? ' [likely another controller]' : ''}');
      notifyListeners();
    });
    _infoSub = client.infoChanges.listen((_) => notifyListeners());
  }

  /// Rebuild the client so changed options apply (only while disconnected).
  Future<void> applyOptions() async {
    await client.disconnect();
    _buildClient();
    notifyListeners();
  }

  void _onClientLog(String event, Map<String, Object?> data) {
    switch (event) {
      case 'tx':
        _add(LogKind.tx, '${data['hex']}  ${data['message'] ?? ''}');
      case 'rx':
        _add(LogKind.rx, '${data['hex']}');
      case 'frame':
        _add(LogKind.frame, 'v${data['version']} cmd 0x${(data['command'] as int).toRadixString(16)} '
            '${data['bytes']}B ${data['type']}');
      case 'crcError':
        _add(LogKind.error, 'CRC error (total ${data['total']})');
      case 'writeError':
        _add(LogKind.error, 'write error: ${data['error']}');
      default:
        _add(LogKind.event, '$event $data');
    }
  }

  void _add(LogKind kind, String text) {
    log.add(LogEntry(DateTime.now(), kind, text));
    if (log.length > _maxLog) log.removeRange(0, log.length - _maxLog);
    notifyListeners();
  }

  void note(String text) => _add(LogKind.event, text);

  void clearLog() {
    log.clear();
    notifyListeners();
  }

  String logText({Set<LogKind>? kinds}) =>
      log.where((e) => kinds == null || kinds.contains(e.kind)).map((e) => e.line).join('\n');

  // ---- Permissions and scanning ------------------------------------------------------------------------------

  Future<bool> ensurePermissions() async {
    final statuses = await [Permission.bluetoothScan, Permission.bluetoothConnect, Permission.locationWhenInUse].request();
    final ok = statuses.values.every((s) => s.isGranted || s.isLimited) ||
        // On iOS and old Android some of these report "denied" because they do not apply; the BLE call itself decides.
        statuses[Permission.bluetoothScan]?.isGranted == true ||
        defaultTargetPlatform == TargetPlatform.iOS;
    if (!ok) _add(LogKind.error, 'Bluetooth permissions not granted: $statuses');
    return ok;
  }

  Future<void> startScan() async {
    await stopScan();
    scanError = null;
    scanResults.clear();
    if (!await ensurePermissions()) {
      scanError = 'Bluetooth permissions not granted';
      notifyListeners();
      return;
    }
    scanning = true;
    _add(LogKind.event, 'scan start: ${strategy.name}, ${showAllAdverts ? 'all adverts' : 'matches only'}');
    notifyListeners();
    _scanSub = transport.scan(strategy, matchOnly: !showAllAdverts).listen(
      (r) {
        scanResults[r.id] = r;
        notifyListeners();
      },
      onError: (Object e) {
        scanError = '$e';
        scanning = false;
        _add(LogKind.error, 'scan error: $e');
      },
    );
  }

  Future<void> stopScan() async {
    await _scanSub?.cancel();
    _scanSub = null;
    if (scanning) _add(LogKind.event, 'scan stop (${scanResults.length} seen)');
    scanning = false;
    notifyListeners();
  }

  // ---- Connection --------------------------------------------------------------------------------------------

  Future<void> connect() async {
    if (deviceId.trim().isEmpty) return;
    await stopScan();
    if (!await ensurePermissions()) return;
    _add(LogKind.event, 'connect ${deviceId.trim()}');
    final outcome = await client.connect(deviceId.trim());
    _add(LogKind.event, 'connect outcome: $outcome');
  }

  Future<void> disconnect() => client.disconnect();

  // ---- Sending (every probe command goes out as one frame, no coalescing or rate floor) -----------------------

  void send(ZenithOutgoing message) {
    final ok = client.send(message, version: sendVersion3 ? 3 : null);
    if (!ok) _add(LogKind.error, 'not sent (not connected): $message');
  }

  void sendRaw(int command, List<int> data, {int? version}) {
    final ok = client.sendRaw(command, data, version: version ?? (sendVersion3 ? 3 : null));
    if (!ok) _add(LogKind.error, 'not sent (not connected): raw cmd 0x${command.toRadixString(16)}');
  }

  // ---- Notes -------------------------------------------------------------------------------------------------

  Future<void> _loadNotes() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      notes = prefs.getString(_notesKey) ?? '';
      notifyListeners();
    } catch (_) {}
  }

  void setNotes(String text) {
    notes = text;
    _notesSave?.cancel();
    _notesSave = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_notesKey, notes);
      } catch (_) {}
    });
  }

  // ---- Gauge results -----------------------------------------------------------------------------------------

  Future<void> _loadGaugeResults() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_gaugeResultsKey);
      if (raw == null) return;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      decoded.forEach((id, v) {
        final m = v as Map<String, dynamic>;
        final key = int.tryParse(id);
        if (key != null) gaugeResults[key] = (left: (m['l'] ?? '') as String, right: (m['r'] ?? '') as String);
      });
      notifyListeners();
    } catch (_) {}
  }

  /// Record what field [id] showed on the [left] / [right] gauge (empty strings clear it). Saved on the phone.
  void setGaugeResult(int id, {String? left, String? right}) {
    final old = gaugeResults[id] ?? (left: '', right: '');
    final next = (left: left ?? old.left, right: right ?? old.right);
    if (next.left.isEmpty && next.right.isEmpty) {
      gaugeResults.remove(id);
    } else {
      gaugeResults[id] = next;
    }
    _gaugeSave?.cancel();
    _gaugeSave = Timer(const Duration(milliseconds: 500), () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final json = {for (final e in gaugeResults.entries) '${e.key}': {'l': e.value.left, 'r': e.value.right}};
        await prefs.setString(_gaugeResultsKey, jsonEncode(json));
      } catch (_) {}
    });
  }

  /// The results as a plain-text table, for pasting into the probe checklist.
  String gaugeResultsText() {
    final ids = gaugeResults.keys.toList()..sort();
    final b = StringBuffer('ID (hex) | left gauge | right gauge\n');
    for (final id in ids) {
      final r = gaugeResults[id]!;
      b.writeln('$id (0x${id.toRadixString(16).padLeft(2, '0')}) | ${r.left} | ${r.right}');
    }
    return b.toString();
  }

  @override
  void dispose() {
    _gaugeSave?.cancel();
    _scanSub?.cancel();
    _stateSub?.cancel();
    _infoSub?.cancel();
    _notesSave?.cancel();
    client.dispose();
    super.dispose();
  }
}

String hex(List<int> bytes) => bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join(' ').toUpperCase();

/// Parse "E9 87 0A", "e9870a" or "0xE9,0x87" into bytes; null when it is not valid hex.
Uint8List? parseHex(String text) {
  final cleaned = text.replaceAll(RegExp(r'0x', caseSensitive: false), '').replaceAll(RegExp(r'[\s,:-]'), '');
  if (cleaned.isEmpty) return Uint8List(0);
  if (cleaned.length.isOdd || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned)) return null;
  return Uint8List.fromList([for (var i = 0; i < cleaned.length; i += 2) int.parse(cleaned.substring(i, i + 2), radix: 16)]);
}
