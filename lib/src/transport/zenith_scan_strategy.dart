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
  if (!allow16Bit) return false;
  // A 16-bit UUID arrives short ("e48f") or expanded onto the Bluetooth base UUID ("0000e48f-0000-1000-8000-
  // 00805f9b34fb"), and a real unit sends the bytes the other way round to the page.
  const baseSuffix = '00001000800000805f9b34fb';
  final short = n.length == 4
      ? n
      : (n.length == 32 && n.startsWith('0000') && n.endsWith(baseSuffix) ? n.substring(4, 8) : null);
  if (short == null) return false;
  String hex(int v) => v.toRadixString(16).padLeft(4, '0');
  return short == hex(ZenithProtocol.advertisedUuid16) || short == hex(ZenithProtocol.advertisedUuid16Swapped);
}

/// True when [name] is the page's `C01` or starts with `Zenith` (a real unit shows "Zenith Pro").
bool zenithIsAdvertisedName(String name) =>
    name == ZenithProtocol.advertisedName ||
    name.toLowerCase().startsWith(ZenithProtocol.advertisedNamePrefix.toLowerCase());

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
      return zenithIsAdvertisedName(result.name) || result.serviceUuids.any(zenithIsServiceUuid);
    case ZenithScanStrategy.macPrefix:
      return zenithMacHasOui(result.id) || zenithManufacturerDataHasOui(result.manufacturerData);
  }
}
