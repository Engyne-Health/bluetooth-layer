import 'dart:typed_data';

import '../protocol/zenith_protocol.dart';
import 'zenith_transport.dart';

/// How to recognise the glasses while scanning. The advertisement carries only the 16-bit UUID `0x8FE4`, the name
/// `C01` and the MAC as manufacturer data, not the full 128-bit service UUID, so a filter on the 128-bit UUID may
/// miss them; the probe tries each of these to find what works on both platforms (plan section 2).
enum ZenithScanStrategy {
  /// (a) Platform-level filter on the 128-bit service UUID.
  serviceUuid,

  /// (b) Unfiltered; accept the advertised 16-bit UUID `0x8FE4`, the 128-bit UUID, or the name `C01`.
  nameOrUuid16,

  /// (c) Unfiltered; accept a MAC (device id on Android, or in manufacturer data) starting `50:C0:F0`. iOS never
  /// exposes the MAC, so there only the manufacturer data can match.
  macPrefix,
}

/// Normalise a UUID string for comparison: lower case, no dashes, no braces.
String zenithNormaliseUuid(String uuid) => uuid.toLowerCase().replaceAll(RegExp(r'[-{} ]'), '');

/// True when [uuid] is the Zenith service UUID, as the full 128-bit form or the advertised 16-bit prefix `8fe4`.
bool zenithIsServiceUuid(String uuid, {bool allow16Bit = true}) {
  final n = zenithNormaliseUuid(uuid);
  if (n == zenithNormaliseUuid(ZenithProtocol.serviceUuid)) return true;
  return allow16Bit && n == ZenithProtocol.advertisedUuid16.toRadixString(16);
}

/// True when [macOrId] is a MAC address starting with the Zenith OUI `50:C0:F0` (any case, `:` or `-` separators).
bool zenithMacHasOui(String macOrId) {
  final digits = macOrId.replaceAll(RegExp(r'[^0-9a-fA-F]'), '').toLowerCase();
  // A MAC is exactly 12 hex digits; anything longer (an iOS UUID has 32) is not one.
  if (digits.length != 12) return false;
  final oui = ZenithProtocol.macOui.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return digits.startsWith(oui);
}

/// True when [data] contains the OUI bytes `50 C0 F0` (or reversed, as some stacks list a MAC little-endian) as a
/// contiguous run, which is how the page's "manufacturer data = MAC" advert would look once the company id is skipped.
bool zenithManufacturerDataHasOui(Uint8List data) {
  final oui = ZenithProtocol.macOui;
  bool at(int i, List<int> seq) {
    for (var k = 0; k < seq.length; k++) {
      if (data[i + k] != seq[k]) return false;
    }
    return true;
  }

  final reversed = oui.reversed.toList();
  for (var i = 0; i + oui.length <= data.length; i++) {
    if (at(i, oui) || at(i, reversed)) return true;
  }
  return false;
}

/// Whether [result] is accepted by [strategy]. Pure so it can be unit-tested; the transports use it, and the
/// platform filter for [ZenithScanStrategy.serviceUuid] is applied on top of it.
bool zenithScanMatches(ZenithScanStrategy strategy, ZenithScanResult result) {
  switch (strategy) {
    case ZenithScanStrategy.serviceUuid:
      return result.serviceUuids.any((u) => zenithIsServiceUuid(u, allow16Bit: false));
    case ZenithScanStrategy.nameOrUuid16:
      return result.name == ZenithProtocol.advertisedName || result.serviceUuids.any(zenithIsServiceUuid);
    case ZenithScanStrategy.macPrefix:
      return zenithMacHasOui(result.id) || zenithManufacturerDataHasOui(result.manufacturerData);
  }
}
