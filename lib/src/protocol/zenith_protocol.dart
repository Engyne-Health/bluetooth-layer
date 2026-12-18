// Constants only. Source: docs/zenith-ble-protocol-v1.0.md. Names are internal; never user-facing.

/// GATT UUIDs, framing constants and command IDs.
abstract final class ZenithProtocol {
  static const String serviceUuid = '8FE4E987-0824-8B2C-2E59-22C7287395C3';
  static const String writeCharacteristicUuid = '8FE4E988-0824-8B2C-2E59-22C7287395C3';
  static const String notifyCharacteristicUuid = '8FE4E989-0824-8B2C-2E59-22C7287395C3';

  /// The advertisement carries only the first two bytes of the service UUID.
  static const int advertisedUuid16 = 0x8FE4;

  /// What a real unit advertises (probe, 2026-12-03): the same two bytes read the other way round, `0xE48F`, so a
  /// scanner must accept both. Android shows it expanded as `0000e48f-0000-1000-8000-00805f9b34fb`.
  static const int advertisedUuid16Swapped = 0xE48F;

  /// The page says `C01`; a real unit advertises `Zenith Pro`. Accept the exact page name or any name starting
  /// [advertisedNamePrefix] (case-insensitive).
  static const String advertisedName = 'C01';
  static const String advertisedNamePrefix = 'Zenith';
  static const List<int> macOui = [0x50, 0xC0, 0xF0];

  static const int protocolId = 0xE987;
  static const int protocolIdHigh = 0xE9;
  static const int protocolIdLow = 0x87;
  static const int headerSize = 8;

  /// Current version per the page's header table; the page's worked examples use 0x03 (see plan 9.1).
  static const int version = 0x04;

  /// Device-to-host packets are split into chunks of at most this many bytes.
  static const int maxDeviceToHostChunk = 17;

  // Commands.
  static const int cmdGetDeviceInfo = 0x00;
  static const int cmdSetDeviceInfo = 0x01;
  static const int cmdActivityData = 0x02;
  static const int cmdAiData = 0x03;
  static const int cmdAccessory = 0x04;
  static const int cmdNotification = 0x05;
  static const int cmdVirtualButton = 0x06;
  static const int cmdContactLookup = 0x07;
  static const int cmdNavigation = 0x08;
  static const int cmdLayout = 0x09;
  static const int cmdTest = 0xFF;

  // Get device info: request types and reply type bytes.
  static const int infoAll = 0x00;
  static const int infoVersion = 0x01;
  static const int infoBattery = 0x02;
  static const int infoBrightness = 0x03;
  static const int infoVolume = 0x04;
  static const int infoSerial = 0x05;
  static const int infoDisplayStatus = 0x06;
  static const int infoUiMode = 0x07;
  static const int infoSleepTimeout = 0x08;
  static const int infoActivation = 0x09;
  static const int infoAccessoryBinding = 0x0A;
  static const int infoUnitSystem = 0x0B;

  // Set device info sub-commands.
  static const int setVolume = 0x00;
  static const int setBrightness = 0x01;
  static const int setTime = 0x02;
  static const int setFactoryReset = 0x03;
  static const int setDisplayStatus = 0x04;
  static const int setEnterAdfu = 0x05;
  static const int setUiMode = 0x06;

  // UI modes. The page names them differently for read and write; the values are what matter.
  static const int uiMode1 = 0x00; // read: Standard, write: Default
  static const int uiMode2 = 0x01; // read: Dashboard, write: Gauge
  static const int uiMode3 = 0x02; // read: Focus, write: Minimal

  // Activity data sub-commands.
  static const int activityFieldValue = 0x00;
  static const int activityGoalPopup = 0x01;
  static const int activityDashboardFields = 0x02;
  static const int activityAverageUpdate = 0x03;
  static const int activityProgress = 0x04;
  static const int activityTime = 0x05;
  static const int activitySwitchField = 0x06;

  // Activity states.
  static const int activityEnded = 0x00;
  static const int activityStarted = 0x01;
  static const int activityPaused = 0x02;

  // Limits.
  static const int switchFieldNameMax = 25;
  static const int switchFieldUnitMax = 10;
  static const int switchFieldValueMax = 10;
  static const int fieldValueMax = 10;

  /// Notification popup (0x05) caps. The page gives no limits: these are guesses (plan 9.1), kept small enough for
  /// the 250 x 80 Message module, and the builder truncates to them on a character boundary.
  static const int notificationAppNameMax = 24;
  static const int notificationTitleMax = 64;
  static const int lengthNotDisplayed = 0xFF;

  // AI data statuses (normal / fast).
  static const int aiStart = 0x00;
  static const int aiEnd = 0x01;
  static const int aiStartVoice = 0x02;
  static const int aiLoadAnswer = 0x03;
  static const int aiContent = 0x04;
  static const int aiStartFast = 0x05;
  static const int aiEndFast = 0x06;
  static const int aiStartVoiceFast = 0x07;
  static const int aiLoadAnswerFast = 0x08;
  static const int aiContentFast = 0x09;
  static const int aiReminderButton = 0x0A;
  static const int aiReminderAuto = 0x0B;

  // Accessory sub-commands.
  static const int accessoryCamera = 0x00;
  static const int accessoryRemoteSignal = 0x01;
  static const int accessoryRadar = 0x02;
  static const int accessoryPair = 0x03;

  // Virtual button.
  static const int buttonFromApp = 0x00;
  static const int buttonFromDevice = 0x01;
  static const int appButtonLeft = 0x01;
  static const int appButtonRight = 0x02;
  static const int appButtonPower = 0x03;
  static const int deviceLeftPressed = 0x01;
  static const int deviceLeftReleased = 0x02;
  static const int deviceRightPressed = 0x03;
  static const int deviceRightReleased = 0x04;

  // Navigation sub-commands and display area.
  static const int navStartEnd = 0x00;
  static const int navFullRoute = 0x01;
  static const int navPassedRoute = 0x02;
  static const int navRouteText = 0x03;
  static const int navPositionText = 0x04;
  static const int navInfo = 0x05;
  static const int navWidth = 130;
  static const int navHeight = 80;
  static const int navMaxPoints = 1024;

  // Layout sub-commands and screen size.
  static const int layoutSet = 0x00;
  static const int layoutGet = 0x01;
  static const int layoutReset = 0x02;
  static const int screenWidth = 640;
  static const int screenHeight = 480;

  // Display status bit masks (set and get).
  static const int displayMusic = 1 << 0;
  static const int displayCall = 1 << 1;
  static const int displayMessage = 1 << 2;
  static const int displayLeftGauge = 1 << 3; // "Left Dashboard" on read
  static const int displayRightGauge = 1 << 4; // "Right Dashboard" on read
}

/// A layout module and its size on the 640 x 480 screen.
class ZenithModule {
  final int id;
  final String name;
  final int width;
  final int height;
  const ZenithModule(this.id, this.name, this.width, this.height);
}

/// Module IDs from the layout section.
abstract final class ZenithModules {
  static const int all = 0xFF;
  static const lowBattery = ZenithModule(0x00, 'Low Battery', 188, 24);
  static const ride1 = ZenithModule(0x01, 'Ride 1', 114, 46);
  static const ride2 = ZenithModule(0x02, 'Ride 2', 114, 46);
  static const ride3 = ZenithModule(0x03, 'Ride 3', 114, 46);
  static const ride4 = ZenithModule(0x04, 'Ride 4', 114, 46);
  static const infoBar = ZenithModule(0x05, 'Info Bar', 100, 45);
  static const goalAchieved = ZenithModule(0x06, 'Goal Achieved', 400, 38);
  static const indicatorBar = ZenithModule(0x07, 'Indicator Bar', 24, 272);
  static const message = ZenithModule(0x08, 'Message', 250, 80);
  static const directionPrompt = ZenithModule(0x09, 'Direction Prompt', 74, 36);
  static const radar = ZenithModule(0x0A, 'Radar', 22, 220);
  static const phone = ZenithModule(0x0B, 'Phone', 220, 36);
  static const ai = ZenithModule(0x0C, 'AI', 640, 164);
  static const pause = ZenithModule(0x0D, 'Pause', 27, 27);
  static const track = ZenithModule(0x0E, 'Track', 150, 120);
  static const navigation = ZenithModule(0x0F, 'Navigation', 266, 100);
  static const leftGauge = ZenithModule(0x10, 'Left Gauge', 150, 100);
  static const rightGauge = ZenithModule(0x11, 'Right Gauge', 150, 100);

  /// The Zenith Pro's route map. Not in the protocol page's table: the ID is what the Cybersight app writes to move it
  /// (seen in a Bluetooth capture), and the size is the page's 130 x 80 navigation area.
  static const map = ZenithModule(0x12, 'Map', 130, 80);

  static const List<ZenithModule> values = [
    lowBattery,
    ride1,
    ride2,
    ride3,
    ride4,
    infoBar,
    goalAchieved,
    indicatorBar,
    message,
    directionPrompt,
    radar,
    phone,
    ai,
    pause,
    track,
    navigation,
    leftGauge,
    rightGauge,
    map,
  ];
}

/// Activity field IDs (0x01 duration is deprecated).
abstract final class ZenithFieldId {
  static const int empty = 0x00;
  static const int durationDeprecated = 0x01;
  static const int distance = 0x02;
  static const int speed = 0x03;
  static const int cadence = 0x04;
  static const int heartRate = 0x05;
  static const int power = 0x06;
  static const int altitudeClimb = 0x07;
  static const int calories = 0x08;
  static const int slope = 0x09;
  static const int incline = 0x0A;
  static const int acceleration = 0x0B;
  static const int heading = 0x0C;
}

/// Navigation icon IDs (Mapbox directions-icons naming: type + modifier). The page lists 57 of the 87 files and
/// leaves gaps (1, 6, 13, 27-33, 37-39, 42-44, 52, 74-86). [notificationSharpRightTypo] is ID 45, which the page
/// spells "notificaiton" in both the table and the file name (almost certainly "notification_sharp_right").
abstract final class ZenithNavIcon {
  static const int arriveLeft = 2;
  static const int arriveRight = 3;
  static const int arriveStraight = 4;
  static const int close = 5;
  static const int continueLeft = 7;
  static const int continueRight = 8;
  static const int continueSlightLeft = 9;
  static const int continueSlightRight = 10;
  static const int continueStraight = 11;
  static const int continueUturn = 12;
  static const int departLeft = 14;
  static const int departRight = 15;
  static const int departStraight = 16;
  static const int endOfRoadLeft = 17;
  static const int endOfRoadRight = 18;
  static const int flag = 19;
  static const int fork = 20;
  static const int forkLeft = 21;
  static const int forkRight = 22;
  static const int forkSlightLeft = 23;
  static const int forkSlightRight = 24;
  static const int forkStraight = 25;
  static const int invalid = 26;
  static const int mergeRight = 34;
  static const int mergeSlightLeft = 35;
  static const int mergeSlightRight = 36;
  static const int newNameSharpLeft = 40;
  static const int newNameSharpRight = 41;
  static const int notificationSharpRightTypo = 45;
  static const int notificationLeft = 46;
  static const int notificationRight = 47;
  static const int notificationSharpLeft = 48;
  static const int notificationSlightLeft = 49;
  static const int notificationSlightRight = 50;
  static const int notificationStraight = 51;
  static const int offRampRight = 53;
  static const int offRampSlightLeft = 54;
  static const int offRampSlightRight = 55;
  static const int onRampLeft = 56;
  static const int onRampRight = 57;
  static const int onRampSharpLeft = 58;
  static const int onRampSharpRight = 59;
  static const int onRampSlightLeft = 60;
  static const int onRampSlightRight = 61;
  static const int onRampStraight = 62;
  static const int rotary = 63;
  static const int rotaryLeft = 64;
  static const int rotaryRight = 65;
  static const int rotarySharpLeft = 66;
  static const int rotarySharpRight = 67;
  static const int rotarySlightLeft = 68;
  static const int rotarySlightRight = 69;
  static const int rotaryStraight = 70;
  static const int roundabout = 71;
  static const int roundaboutLeft = 72;
  static const int roundaboutRight = 73;
  static const int uturn = 87;

  /// Every ID the page lists (57).
  static const List<int> listed = [
    arriveLeft,
    arriveRight,
    arriveStraight,
    close,
    continueLeft,
    continueRight,
    continueSlightLeft,
    continueSlightRight,
    continueStraight,
    continueUturn,
    departLeft,
    departRight,
    departStraight,
    endOfRoadLeft,
    endOfRoadRight,
    flag,
    fork,
    forkLeft,
    forkRight,
    forkSlightLeft,
    forkSlightRight,
    forkStraight,
    invalid,
    mergeRight,
    mergeSlightLeft,
    mergeSlightRight,
    newNameSharpLeft,
    newNameSharpRight,
    notificationSharpRightTypo,
    notificationLeft,
    notificationRight,
    notificationSharpLeft,
    notificationSlightLeft,
    notificationSlightRight,
    notificationStraight,
    offRampRight,
    offRampSlightLeft,
    offRampSlightRight,
    onRampLeft,
    onRampRight,
    onRampSharpLeft,
    onRampSharpRight,
    onRampSlightLeft,
    onRampSlightRight,
    onRampStraight,
    rotary,
    rotaryLeft,
    rotaryRight,
    rotarySharpLeft,
    rotarySharpRight,
    rotarySlightLeft,
    rotarySlightRight,
    rotaryStraight,
    roundabout,
    roundaboutLeft,
    roundaboutRight,
    uturn,
  ];
}
