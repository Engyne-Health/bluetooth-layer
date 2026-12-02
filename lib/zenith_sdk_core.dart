/// The pure-Dart parts of the Zenith protocol layer: no Flutter, no Bluetooth plugin, no widgets.
///
/// This is what the browser simulator server (`tool/zenith_simulator/server.dart`) imports, so `dart run` works on it.
/// An app imports `package:zenith_sdk/zenith_sdk.dart` instead, which includes all of this plus the client, the
/// transports and the Flutter simulator view. [ZenithSimulatorServer] uses `dart:io`, so this library is for the
/// Dart VM only (not the web).
library;

export 'src/protocol/zenith_crc16.dart';
export 'src/protocol/zenith_frame.dart';
export 'src/protocol/zenith_messages.dart';
export 'src/protocol/zenith_protocol.dart';
export 'src/simulator/zenith_simulator_server.dart';
export 'src/transport/zenith_scan_strategy.dart';
export 'src/transport/zenith_transport.dart';
export 'src/virtual/zenith_nav_icon_names.dart';
export 'src/virtual/zenith_virtual_device.dart';
export 'src/virtual/zenith_virtual_layout.dart';
export 'src/virtual/zenith_virtual_state.dart';
