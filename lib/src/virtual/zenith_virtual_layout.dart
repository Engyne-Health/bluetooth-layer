import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import 'zenith_virtual_state.dart';

/// Default module positions on the 640 x 480 screen for the virtual unit (Standard / Default mode).
///
/// The protocol page gives module sizes but not where the real glasses put them. The positions of the modules that
/// show in Cybersight's own app guide (Navigation, Direction Prompt, Track, Indicator Bar, Info Bar and Ride 1-4) are
/// **estimates measured from the thumbnails of its layout editor**, and every size there matches the page's module
/// sizes. All the others (the popups, radar, phone, AI, pause, low battery and the gauges) are **invented**. They
/// exist so the simulator has a plausible picture and so `0x09/0x01` (get module coordinates) has something to answer
/// with. Read the real positions from a unit with the probe (docs/probe-checklist.md) and replace these.
abstract final class ZenithVirtualLayout {
  static const Map<int, ZenithModulePlacement> defaults = {
    0x00: ZenithModulePlacement(0x00, true, 226, 380), // Low Battery 188x24 (invented)
    0x01: ZenithModulePlacement(0x01, true, 142, 424), // Ride 1 114x46 (measured)
    0x02: ZenithModulePlacement(0x02, true, 263, 424), // Ride 2 (measured)
    0x03: ZenithModulePlacement(0x03, true, 385, 424), // Ride 3 (measured)
    0x04: ZenithModulePlacement(0x04, true, 506, 424), // Ride 4 (measured)
    0x05: ZenithModulePlacement(0x05, true, 19, 424), // Info Bar 100x45 (measured)
    0x06: ZenithModulePlacement(0x06, true, 120, 190), // Goal Achieved 400x38 (invented)
    0x07: ZenithModulePlacement(0x07, true, 8, 158), // Indicator Bar 24x272 (measured)
    0x08: ZenithModulePlacement(0x08, true, 195, 240), // Message 250x80 (invented)
    0x09: ZenithModulePlacement(0x09, true, 282, 2), // Direction Prompt 74x36 (measured)
    0x0A: ZenithModulePlacement(0x0A, true, 610, 170), // Radar 22x220 (invented)
    0x0B: ZenithModulePlacement(0x0B, true, 210, 330), // Phone 220x36 (invented)
    0x0C: ZenithModulePlacement(0x0C, true, 0, 316), // AI 640x164 (invented)
    0x0D: ZenithModulePlacement(0x0D, true, 306, 44), // Pause 27x27 (invented)
    0x0E: ZenithModulePlacement(0x0E, true, 490, 31), // Track 150x120 (measured)
    0x0F: ZenithModulePlacement(0x0F, true, 19, 42), // Navigation 266x100 (measured)
    0x10: ZenithModulePlacement(0x10, true, 19, 300), // Left Gauge 150x100 (invented)
    0x11: ZenithModulePlacement(0x11, true, 471, 300), // Right Gauge 150x100 (invented)
    // Zenith Pro route map 130x80. Hidden until the app places it (it replaces the Track box on a Pro); the position
    // is where Cybersight's app puts it.
    0x12: ZenithModulePlacement(0x12, false, 504, 8),
  };

  /// Where [moduleId] is in [state]: the app's override for the current UI mode if there is one, else the default.
  static ZenithModulePlacement placement(ZenithVirtualState state, int moduleId) =>
      state.layoutOverrides[moduleId] ?? defaults[moduleId] ?? ZenithModulePlacement(moduleId, false, 0, 0);

  /// Whether [moduleId] is a module the page defines.
  static bool isKnownModule(int moduleId) => defaults.containsKey(moduleId);

  /// Size of [moduleId] on the screen, or null for an unknown module.
  static ZenithModule? module(int moduleId) {
    for (final m in ZenithModules.values) {
      if (m.id == moduleId) return m;
    }
    return null;
  }
}
