import '../protocol/zenith_messages.dart';
import '../protocol/zenith_protocol.dart';
import 'zenith_virtual_state.dart';

/// Default module positions on the 640 x 480 screen for the virtual unit.
///
/// **These are invented.** The protocol page gives module sizes but not where the real glasses put them. They exist so
/// the simulator has a plausible picture and so `0x09/0x01` (get module coordinates) has something to answer with.
/// Read the real positions from a unit with the probe (docs/probe-checklist.md) and replace these.
abstract final class ZenithVirtualLayout {
  static const Map<int, ZenithModulePlacement> defaults = {
    0x00: ZenithModulePlacement(0x00, true, 226, 8), // Low Battery 188x24
    0x01: ZenithModulePlacement(0x01, true, 16, 40), // Ride 1 114x46
    0x02: ZenithModulePlacement(0x02, true, 16, 96), // Ride 2
    0x03: ZenithModulePlacement(0x03, true, 16, 152), // Ride 3
    0x04: ZenithModulePlacement(0x04, true, 16, 208), // Ride 4
    0x05: ZenithModulePlacement(0x05, true, 270, 8), // Info Bar 100x45
    0x06: ZenithModulePlacement(0x06, true, 120, 64), // Goal Achieved 400x38
    0x07: ZenithModulePlacement(0x07, true, 604, 104), // Indicator Bar 24x272
    0x08: ZenithModulePlacement(0x08, true, 195, 150), // Message 250x80
    0x09: ZenithModulePlacement(0x09, true, 16, 300), // Direction Prompt 74x36
    0x0A: ZenithModulePlacement(0x0A, true, 574, 104), // Radar 22x220
    0x0B: ZenithModulePlacement(0x0B, true, 210, 250), // Phone 220x36
    0x0C: ZenithModulePlacement(0x0C, true, 0, 316), // AI 640x164
    0x0D: ZenithModulePlacement(0x0D, true, 306, 84), // Pause 27x27
    0x0E: ZenithModulePlacement(0x0E, true, 474, 340), // Track 150x120
    0x0F: ZenithModulePlacement(0x0F, true, 187, 372), // Navigation 266x100
    0x10: ZenithModulePlacement(0x10, true, 16, 340), // Left Gauge 150x100
    0x11: ZenithModulePlacement(0x11, true, 474, 340), // Right Gauge 150x100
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
