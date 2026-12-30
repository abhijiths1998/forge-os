// Everything the shell shows, kept live from hearth-comp and hearth-daemon's
// event streams (nothing polls). Surfaces listen to it and rebuild.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show FocusManager;
import 'package:forge_bridge/forge_bridge.dart' hide Rect;
import 'package:forge_ui/forge_ui.dart';
import 'package:forge_ui/legacy.dart';

import '../widgets/common.dart';
import '../widgets/presence.dart';
import 'access.dart';
import 'catalog.dart';
import 'dock_model.dart';
import 'focus.dart';
import 'net_speed.dart';
import 'start_pins.dart';
import 'stats_history.dart';

/// What's open on the overlay surface.
enum Popup { none, launcher, start, apps, shortcuts, quickSettings, notifications, power, widgets, dockMenu, calendar, inUse, focusAsk }

/// Which dock icon's menu is open, and where (logical px: the icon's centre,
/// and how far the dock reaches up from the bottom).
class DockMenuState {
  DockMenuState(this.id, this.x, this.above);
  final String id;
  final double x, above;
}

class Toast {
  Toast(this.notification);
  final Notification notification;
  final DateTime shown = DateTime.now();
}

const shareFailedWords = "Couldn't share. Try again.";

class OsdInfo {
  OsdInfo(this.kind, this.value, this.muted, this.label);

  /// Null: a line of the shell's own.
  final OsdKind? kind;
  final int value;
  final bool muted;
  final String label;
}

class ShellState extends ChangeNotifier {
  /// The window that last landed in the dock (hearth-comp's window motion).
  final landed = ValueNotifier<({int window, int ms, int seq})?>(null);

  ShellState._() {
    Access.instance.addListener(_accessChanged);
  }
  static final ShellState instance = ShellState._();

  static const _surfaces = MethodChannel('forge/surfaces');

  // ---- compositor ----
  List<Workspace> workspaces = const [];
  int activeWorkspace = 1;
  List<Toplevel> toplevels = const [];
  List<OutputInfo> outputs = const [];
  bool locked = false;
  /// Keep awake: no lock, screen off or sleep until turned off.
  bool keepAwake = false;
  bool compConnected = false;

  // ---- daemon ----
  DaemonState? system;
  bool daemonConnected = false;
  final List<Toast> toasts = [];
  OsdInfo? osd;
  Timer? _osdTimer;

  /// The daemon state the panel last drew (ticks are measured against it, so
  /// slow drift still shows), and a count of those draws, for surfaces.dart.
  DaemonState? _painted;
  int statsSerial = 0;

  /// The load figures alone redraw the desktop no more often than this: each
  /// draw is a frame of every surface, on a machine that may be doing nothing.
  @visibleForTesting
  Duration statsPace = const Duration(seconds: 5);
  final _sincePaint = Stopwatch();

  void _paintStats(DaemonState state) {
    _painted = state;
    statsSerial++;
    _sincePaint
      ..reset()
      ..start();
    NetSpeed.instance.markPainted();
  }

  @visibleForTesting
  void daemonEvent(DaemonState state) => _onEvent(Event.daemon(state: state));

  @visibleForTesting
  void compEvent(Event e) => _onEvent(e);

  // ---- config, theme, apps ----
  Config? config;
  /// How light the wallpaper is, screen by screen (hearth-comp says).
  List<ScreenBackdrop> backdrop = const [];
  ForgePalette palette = ForgePalette.current();
  List<DesktopApp> apps = const [];

  Popup popup = Popup.none;
  DockMenuState? dockMenu;

  // ---- Focus ----
  /// The question before a distracting app, while it is up.
  FocusAsk? focusAsk;
  /// Quick settings should open on their Focus page.
  bool quickFocus = false;
  /// Apps "Open anyway" was said to, for this session.
  final _focusAllowed = <String>{};
  /// The apps hearth-comp was last told to hold windows of.
  List<String> _gate = const [];
  /// Each app's window that had the focus last (for the dock's click).
  final _lastUsed = <String, int>{};
  /// When `system.media` last changed, to carry its position forward.
  DateTime mediaAt = DateTime.now();
  /// The window the shortcut panel acts on (focused when it opened).
  int? shortcutTarget;

  StreamSubscription<Event>? _comp;
  StreamSubscription<Event>? _daemon;
  StreamSubscription<AccessEvent>? _access;

  /// The view of the question's surface, while there is one.
  final askView = ValueNotifier<int?>(null);
  bool _askUp = false;
  int _askSeq = 0;

  /// What is open may take an Escape for itself (the launcher stops an
  /// answer before it closes).
  bool Function()? holdEscape;

  /// Escape closes whatever is open. Not left to focus: the surfaces share one
  /// focus tree, and the overlay's `autofocus` only fires the first time.
  bool _onKey(KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape || popup == Popup.none) return false;
    if (holdEscape?.call() ?? false) return true;
    dismissPopup();
    return true;
  }

  Future<void> start() async {
    HardwareKeyboard.instance.addHandler(_onKey);
    _surfaces.setMethodCallHandler((call) async {
      if (call.method == 'widgetsBlur') widgetsBlur.value++;
    });
    config = await loadConfig();
    _startPins = loadStartPins(startPinsFile);
    _applyPace();
    _comp = compEvents().listen(_onEvent, onError: (Object e) => stderr.writeln('comp stream: $e'));
    _daemon = daemonEvents().listen(_onEvent, onError: (Object e) => stderr.writeln('daemon stream: $e'));
    _access = accessEvents().listen(Access.instance.apply, onError: (Object e) => stderr.writeln('touchstone stream: $e'));
    _watchTheme();
    unawaited(reloadApps());
    // The first state, in case the streams are slow to connect.
    unawaited(compRequest(req: const Request.compState()).then((r) {
      if (r case Reply_Comp(field0: final s)) {
        _applyComp(s);
      }
    }).catchError((_) {}));
    unawaited(daemonRequest(req: const Request.daemonState()).then((r) {
      if (r case Reply_Daemon(field0: final s)) {
        system = s;
        StatsHistory.instance.add(s);
        NetSpeed.instance.sample();
        _paintStats(s);
        daemonConnected = true;
        notifyListeners();
      }
    }).catchError((_) {}));
  }

  Future<void> reloadApps() async {
    apps = await desktopApps(iconTheme: config?.appearance.iconTheme ?? 'Papirus-Dark');
    notifyListeners();
  }

  /// For the launcher as it opens: apps installed or removed since. Nothing is
  /// drawn again when the list is the same.
  Future<void> refreshApps() async {
    final now = await desktopApps(iconTheme: config?.appearance.iconTheme ?? 'Papirus-Dark');
    if (sameApps(apps, now)) return;
    apps = now;
    notifyListeners();
  }

  static bool sameApps(List<DesktopApp> a, List<DesktopApp> b) {
    String key(DesktopApp x) => [x.id, x.name, x.genericName, x.exec, x.iconPath, x.wmClass, ...x.keywords].join('\n');
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (key(a[i]) != key(b[i])) return false;
    }
    return true;
  }

  void _watchTheme() {
    final dir = ForgeTheme.currentFile.parent;
    if (!dir.existsSync()) return;
    dir.watch().listen((e) async {
      final name = e.path.split('/').last;
      if (ForgeTheme.isThemeChange(e)) {
        palette = ForgePalette.current();
        _applyPace();
        notifyListeners();
      } else if (name == 'forge.toml') {
        config = await loadConfig();
        _applyPace();
        notifyListeners();
      }
    });
  }

  void _applyPace() {
    Object? theme;
    try {
      theme = (jsonDecode(ForgeTheme.currentFile.readAsStringSync()) as Map)['animations'];
    } catch (_) {}
    slowdown = slowdownFor(theme, config?.effects.animations ?? true, config?.effects.animationSpeed ?? 1);
  }

  void _applyComp(CompState s) {
    workspaces = s.workspaces;
    activeWorkspace = s.activeWorkspace;
    toplevels = s.toplevels;
    outputs = s.outputs;
    locked = s.locked;
    Access.instance.locked = s.locked;
    keepAwake = s.keepAwake;
    compConnected = true;
    // A new compositor knows nothing.
    _gate = const [];
    _syncGate();
    notifyListeners();
  }

  void _onEvent(Event e) {
    if (Platform.environment.containsKey('FORGE_SHELL_DEBUG')) stderr.writeln('event: ${e.runtimeType}');
    switch (e) {
      case Event_Workspaces(:final active, workspaces: final ws):
        activeWorkspace = active;
        workspaces = ws;
        compConnected = true;
      case Event_Toplevels(toplevels: final t):
        toplevels = t;
        _noteFocus();
      case Event_Outputs(outputs: final o):
        outputs = o;
      case Event_Backdrop(:final screens):
        backdrop = screens;
      case Event_Locked(locked: final l):
        locked = l;
        if (l) closePopup();
        Access.instance.locked = l;
      case Event_KeepAwake(:final enabled):
        keepAwake = enabled;
      // Nothing in the shell shows the wallpaper yet; the accent it may
      // bring arrives through theme.json.
      case Event_WallpaperChanged():
        return;
      // Only the icon it landed in moves: no repaint of anything else.
      case Event_DockLanded(:final window, :final ms):
        landed.value = (window: window, ms: ms, seq: (landed.value?.seq ?? 0) + 1);
        return;
      case Event_FocusAsk(:final window):
        _askAboutWindow(window);
      case Event_IconsChanged():
        iconsChanged();
        // Also picks up icons that appeared where there was none before.
        unawaited(reloadApps());
      case Event_ConfigReloaded():
        loadConfig().then((c) {
          config = c;
          notifyListeners();
        });
      case Event_Shell(:final action):
        _shellAction(action);
      case Event_Daemon(:final state):
        StatsHistory.instance.add(state);
        NetSpeed.instance.sample();
        final panel = config?.panel;
        // These show the numbers or the player's progress as they move. Any
        // other popup doesn't, and a repaint of the shell under open glass
        // blurs it again.
        const live = {Popup.quickSettings, Popup.widgets, Popup.notifications};
        final quiet = popup == Popup.none
            ? _sameOnScreen(_painted, state, stats: panel?.showSystemStats ?? true, temps: panel?.showTemperature ?? true)
            // Under open glass the panel's CPU figure can wait.
            : !live.contains(popup) && system != null && _glance(system!) == _glance(state);
        if (state.media != system?.media) mediaAt = DateTime.now();
        // Only figures moved, and too soon after the last draw: they are
        // measured against what was drawn, so a later tick shows them.
        final soon = popup == Popup.none && _painted != null && _sincePaint.elapsed < statsPace && _glance(_painted!) == _glance(state);
        _noteMode(system?.focus, state.focus);
        system = state;
        daemonConnected = true;
        _syncGate();
        // Only the stats ticked, by less than the panel shows: no repaint.
        if (quiet || soon) return;
        _paintStats(state);
      case Event_Notification(:final notification):
        _toast(notification);
      case Event_NotificationClosed(:final id):
        toasts.removeWhere((t) => t.notification.id == id);
      case Event_Osd(:final kind, :final value, :final muted, :final label):
        _showOsd(OsdInfo(kind, value, muted, label));
    }
    syncOverlay();
    notifyListeners();
  }

  void _shellAction(ShellAction a) {
    switch (a) {
      // Super+Space is the search, Super alone the app launcher.
      case ShellAction.toggleLauncher:
        toggle(Popup.launcher);
      case ShellAction.superTap:
        toggle(Popup.apps);
      case ShellAction.toggleShortcutPanel:
        toggle(Popup.shortcuts);
      case ShellAction.toggleQuickSettings:
        toggle(Popup.quickSettings);
      case ShellAction.toggleNotifications:
        toggle(Popup.notifications);
      case ShellAction.toggleWidgets:
        toggle(Popup.widgets);
      case ShellAction.togglePowerMenu:
        toggle(Popup.power);
    }
  }

  void _toast(Notification n) {
    toasts.insert(0, Toast(n));
    if (toasts.length > 4) toasts.removeLast();
    // Focus's summary waits to be seen (0: never leaves by itself).
    final stays = n.urgency >= 2 || (n.appIcon == 'forge-focus' && n.timeoutMs == 0);
    final ms = n.timeoutMs > 0 ? n.timeoutMs : (stays ? 0 : 6000);
    if (ms > 0) {
      Timer(Duration(milliseconds: ms), () {
        toasts.removeWhere((t) => t.notification.id == n.id);
        syncOverlay();
        notifyListeners();
      });
    }
  }

  void dismissToast(int id) {
    toasts.removeWhere((t) => t.notification.id == id);
    syncOverlay();
    notifyListeners();
  }

  void _showOsd(OsdInfo o, [Duration hold = const Duration(milliseconds: 1600)]) {
    osd = o;
    _osdTimer?.cancel();
    _osdTimer = Timer(hold, () {
      osd = null;
      syncOverlay();
      notifyListeners();
    });
  }

  // ---- Touchstone ----

  void _accessChanged() {
    final access = Access.instance;
    if (popup == Popup.inUse && !access.inUse && access.said == null) popup = Popup.none;
    syncAsk();
    // Longer than a volume step: it is read, not glanced at.
    if (access.takeShareFailed()) _showOsd(OsdInfo(null, 0, false, shareFailedWords), const Duration(seconds: 6));
    syncOverlay();
    notifyListeners();
  }

  /// Puts the question's surface up while there is a question, and back to its
  /// 1x1 corner the moment there is none (while it is larger, the compositor
  /// holds back synthetic input).
  void syncAsk() {
    final want = Access.instance.shown != null;
    if (want == _askUp) return;
    _askUp = want;
    final seq = ++_askSeq;
    if (!want) {
      askView.value = null;
      _surfaces.invokeMethod('ask', {'visible': false}).catchError((_) {});
      return;
    }
    // Nothing else may hold the keyboard or a half-typed field.
    closePopup();
    FocusManager.instance.primaryFocus?.unfocus();
    final screen = focusedOutput();
    _surfaces.invokeMethod<int>('ask', {'visible': true, 'x': screen?.x ?? -1, 'y': screen?.y ?? -1}).then((view) {
      if (seq == _askSeq) askView.value = view;
    }).catchError((Object e) => debugPrint('ask surface: $e'));
  }

  /// The screen the person is at: the focused window's, else the active
  /// workspace's, else the primary one.
  OutputInfo? focusedOutput() {
    final workspace = focused?.workspace ?? activeWorkspace;
    final name = workspaces.where((w) => w.id == workspace).firstOrNull?.output;
    return outputs.where((o) => o.name == name).firstOrNull ?? outputs.where((o) => o.primary).firstOrNull ?? outputs.firstOrNull;
  }

  // ---- popups and the overlay surface ----

  Toplevel? get focused => toplevels.where((t) => t.focused).firstOrNull;

  void toggle(Popup p) {
    // Nothing opens under a question: its keys would reach that too.
    if (_askUp) return;
    if (popup == p) {
      closePopup();
      return;
    }
    if (popup == Popup.inUse) Access.instance.dismiss();
    if (p == Popup.inUse) unawaited(Access.instance.refreshApps());
    if (p == Popup.shortcuts) shortcutTarget = focused?.id;
    popup = p;
    syncOverlay();
    notifyListeners();
  }

  void closePopup() {
    if (popup == Popup.none) return;
    if (popup == Popup.inUse) Access.instance.dismiss();
    popup = Popup.none;
    syncOverlay();
    notifyListeners();
  }

  /// Escape or a click outside: for Focus's question that means "Back".
  void dismissPopup() => popup == Popup.focusAsk ? focusBack() : closePopup();

  // ---- Focus ----

  /// Whether opening this app should be asked about first.
  bool _focusAsks(String key, Iterable<String?> ids) {
    final f = system?.focus;
    return f != null && !f.onBreak && !_focusAllowed.contains(key) && isDistracting(f.distracting, ids);
  }

  void _askFocus(FocusAsk ask) {
    // Never over Touchstone's question or the lock: the window just stays.
    if (_askUp || locked) return;
    final old = focusAsk;
    if (old != null && old.key == ask.key) {
      old.windows.addAll(ask.windows.where((w) => !old.windows.contains(w)));
      return;
    }
    // One question at a time: what waited on the earlier one is shown.
    for (final w in old?.windows ?? const <int>[]) {
      comp(Request.focusAnswer(window: w, open: true));
    }
    if (popup == Popup.inUse) Access.instance.dismiss();
    focusAsk = ask;
    popup = Popup.focusAsk;
    syncOverlay();
    notifyListeners();
  }

  /// "Open anyway".
  Future<void> focusOpen() async {
    final ask = focusAsk;
    if (ask == null) return;
    // Taken: closing the panel must not answer it a second time.
    focusAsk = null;
    _focusAllowed.add(ask.key);
    closePopup();
    if (ask.app != null) unawaited(launch(ask.app!));
    // The compositor hears that the app is allowed before anything of it is
    // brought up.
    await _syncGate();
    for (final w in ask.windows) {
      await comp(Request.focusAnswer(window: w, open: true));
    }
    if (ask.raise != null) await comp(Request.focusWindow(window: ask.raise!));
  }

  /// "Back": a held launch doesn't happen; a window that opened by itself
  /// stays minimised. Nothing is closed.
  void focusBack() {
    final ask = focusAsk;
    focusAsk = null;
    closePopup();
    for (final w in ask?.windows ?? const <int>[]) {
      comp(Request.focusAnswer(window: w, open: false));
    }
  }

  /// The question went away unanswered (another panel, the lock, a break):
  /// what waited on it is shown.
  void _dropFocusAsk() {
    final ask = focusAsk;
    if (ask == null || popup == Popup.focusAsk) return;
    focusAsk = null;
    for (final w in ask.windows) {
      comp(Request.focusAnswer(window: w, open: true));
    }
  }

  void _noteMode(FocusMode? before, FocusMode? now) {
    if (now == null || now.profile != before?.profile) _focusAllowed.clear();
    if ((now == null || now.onBreak) && popup == Popup.focusAsk) closePopup();
  }

  /// Tells hearth-comp whose windows to hold until asked about.
  Future<void> _syncGate() async {
    final f = system?.focus;
    final gate = f == null || f.onBreak ? const <String>[] : gateApps(f.distracting, _focusAllowed, apps);
    if (listEquals(gate, _gate)) return;
    _gate = gate;
    await comp(Request.focusGate(apps: gate));
  }

  /// hearth-comp holds a window until it is asked about (a new one, or one
  /// something wants brought forward).
  void _askAboutWindow(int id) {
    final t = toplevels.where((t) => t.id == id).firstOrNull;
    final app = t == null ? null : appFor(t);
    final key = app?.id ?? t?.boxed ?? t?.appId ?? '';
    // A boxed window's app id is its own word.
    final ids = t == null ? const <String?>[] : (t.boxed != null ? [app?.id, t.boxed] : [t.appId, app?.id, app?.wmClass]);
    // Never over Touchstone's question or the lock.
    if (t == null || _askUp || locked || !_focusAsks(key, ids)) {
      comp(Request.focusAnswer(window: id, open: true));
      return;
    }
    comp(Request.focusAnswer(window: id));
    _askFocus(FocusAsk(key, windowName(t, app), windows: [id]));
  }

  /// Toast rectangles (logical px, overlay coordinates), set by the overlay.
  List<Rect> toastRects = const [];
  String _lastOverlay = '';
  bool _overlayShown = false;
  Timer? _overlayHide;

  /// How long the overlay stays after its last panel is dismissed: the
  /// compositor's fade, with the content still painted (widgets/presence.dart).
  static const _fade = Duration(milliseconds: 260);

  /// Shows or hides the overlay surface and tells it what takes clicks: the
  /// whole screen while a popup is open (a click outside closes it), else
  /// only the toasts. Hidden when there's nothing on it at all.
  void syncOverlay() {
    _dropFocusAsk();
    final present = popup != Popup.none || toasts.isNotEmpty || osd != null;
    if (present) {
      _overlayHide?.cancel();
      _overlayHide = null;
      _overlayShown = true;
    } else if (_overlayShown) {
      _overlayHide ??= Timer(_fade * slowdown, () {
        _overlayHide = null;
        _overlayShown = false;
        syncOverlay();
      });
    }
    final visible = _overlayShown;
    // A popup takes the keyboard at once, so Escape works without a click.
    final keyboard = popup == Popup.none ? 'none' : 'exclusive';
    final regions = popup != Popup.none
        ? [
            [0, 0, 100000, 100000],
          ]
        : [
            for (final r in toastRects) [r.left.floor(), r.top.floor(), r.width.ceil(), r.height.ceil()],
          ];
    final key = '$visible $keyboard $regions';
    if (key == _lastOverlay) return;
    _lastOverlay = key;
    _surfaces.invokeMethod('overlay', {'visible': visible, 'keyboard': keyboard, 'regions': regions}).catchError((_) {});
  }

  void setToastRects(List<Rect> rects) {
    toastRects = rects;
    syncOverlay();
  }

  String _lastPanelParts = '';

  /// The panel's pills (logical px, panel coordinates), set by the panel
  /// after each frame. Only they take clicks, and hearth-comp draws a glass
  /// capsule behind each. Empty: the whole bar (the classic style).
  void setPanelParts(List<Rect> rects, int height) {
    final regions = [
      for (final r in rects) [r.left.round(), r.top.round(), r.width.round(), r.height.round()],
    ];
    final key = '$height $regions';
    if (key == _lastPanelParts) return;
    _lastPanelParts = key;
    _surfaces.invokeMethod('panel', {'height': height, 'regions': regions}).catchError((_) {});
  }

  String _lastWidgets = '';
  Map<String, Object> _widgets = const {'visible': false, 'front': false, 'regions': <List<int>>[]};
  bool _widgetsTyping = false;

  /// The keyboard left the desktop's widgets (a click elsewhere).
  final widgetsBlur = ValueNotifier<int>(0);

  /// The desktop widget layer: shown while there are widgets, over the
  /// windows in edit mode (`front`), and only `rects` (its cards, logical
  /// px) take clicks; hearth-comp draws a glass card behind each. In edit
  /// mode `rects` also holds one rect over the whole layer (input only).
  void setWidgetsSurface({required bool visible, required bool front, required List<Rect> rects}) {
    final regions = [
      for (final r in rects) [r.left.round(), r.top.round(), r.width.round(), r.height.round()],
    ];
    _widgets = {'visible': visible, 'front': front, 'regions': regions};
    _sendWidgets();
  }

  /// A text field on the desktop is in use. Otherwise that layer has no
  /// keyboard, so a click on a widget doesn't take it from the window.
  void setWidgetsTyping(bool on) {
    _widgetsTyping = on;
    _sendWidgets();
  }

  void _sendWidgets() {
    // Edit mode takes it for Esc and the options' fields.
    final keyboard = _widgetsTyping || _widgets['front'] == true ? 'on_demand' : 'none';
    final key = '$keyboard $_widgets';
    if (key == _lastWidgets) return;
    _lastWidgets = key;
    _surfaces.invokeMethod('widgets', {..._widgets, 'keyboard': keyboard}).catchError((_) {});
  }

  // ---- the start menu's pins ----

  /// start-menu.json; tests put it elsewhere.
  File startPinsFile = defaultStartPinsFile();
  List<String>? _startPins;

  /// Reads the file again (tests, and a hand edit).
  void loadPins() => _startPins = loadStartPins(startPinsFile);

  /// The pinned apps that are installed, in order.
  List<DesktopApp> startApps() {
    final byId = {for (final a in apps) a.id: a};
    return [for (final id in _startPins ?? defaultStartPins) if (byId[id] != null) byId[id]!];
  }

  bool startPinned(String id) => (_startPins ?? defaultStartPins).contains(id);

  void startPin(String id, bool pin) {
    final now = _startPins ?? [for (final a in startApps()) a.id];
    _startPins = [...now.where((x) => x != id), if (pin) id];
    saveStartPins(startPinsFile, _startPins!);
    notifyListeners();
  }

  // ---- the dock ----

  List<String> get dockPinned => config?.dock.pinned ?? defaultPinned(apps.map((a) => a.id));

  List<DockEntry> dockEntriesNow() => dockEntries(dockPinned, apps, toplevels, appFor);

  void _noteFocus() {
    final f = focused;
    if (f != null) _lastUsed[dockId(f, appFor(f))] = f.id;
  }

  void dockClicked(DockEntry e) {
    closePopup();
    // The dock doesn't rebuild for a change of focus: decide from the windows
    // as they are now, not as they were drawn.
    e = dockEntriesNow().where((x) => x.id == e.id).firstOrNull ?? e;
    switch (dockClick(e.windows, lastUsed: _lastUsed[e.id])) {
      case LaunchApp():
        dockNewWindow(e);
      case FocusWindow(:final window):
        final key = e.app?.id ?? e.id;
        if (_focusAsks(key, [e.id, e.app?.id, e.app?.wmClass])) {
          _askFocus(FocusAsk(key, e.app?.name ?? e.id, raise: window));
        } else {
          comp(Request.focusWindow(window: window));
        }
      case MinimiseWindow(:final window):
        comp(Request.minimizeWindow(window: window));
    }
  }

  void dockNewWindow(DockEntry e) {
    final app = e.app;
    if (app != null) launch(app);
  }

  void dockClose(DockEntry e) {
    for (final t in e.windows) {
      comp(Request.closeWindow(window: t.id));
    }
  }

  void dockPin(String id, bool pin) => _savePinned([...dockPinned.where((x) => x != id), if (pin) id]);

  /// Drag and drop: only pinned places can be dropped on.
  void dockReorder(String moved, String target) {
    if (!dockPinned.contains(target) || !apps.any((a) => a.id == moved)) return;
    _savePinned(reorder(dockPinned, moved, target));
  }

  void _savePinned(List<String> pinned) {
    final c = config;
    if (c == null) return;
    c.dock.pinned = pinned;
    notifyListeners();
    saveConfig(config: c).catchError((Object e) => debugPrint('forge.toml: $e'));
  }

  void openDockMenu(DockEntry e, double x, double above) {
    if (_askUp) return;
    dockMenu = DockMenuState(e.id, x, above);
    popup = Popup.dockMenu;
    syncOverlay();
    notifyListeners();
  }

  // ---- actions ----

  Future<void> comp(Request r) async {
    try {
      await compRequest(req: r);
    } catch (e) {
      debugPrint('hearth-comp: $e');
    }
  }

  Future<void> daemon(Request r) async {
    try {
      await daemonRequest(req: r);
    } catch (e) {
      debugPrint('hearth-daemon: $e');
    }
  }

  Future<void> launch(DesktopApp app) async {
    if (_focusAsks(app.id, [app.id, app.wmClass])) {
      _askFocus(FocusAsk(app.id, app.name, app: app));
      return;
    }
    closePopup();
    try {
      await launchApp(app: app, terminal: config?.defaultApps.terminal ?? 'meniscus');
    } catch (e) {
      debugPrint('launch: $e');
    }
  }

  Future<void> run(String command) async {
    closePopup();
    await comp(Request.launch(command: '$command >/dev/null 2>&1'));
  }

  /// Opens the app for a role ("terminal", "files"…): the compositor runs
  /// the configured one, or an installed fallback when it's missing.
  Future<void> runRole(String role) async {
    closePopup();
    await comp(Request.launch(command: role));
  }

  /// The configured app for a role ("terminal", "files", "thermal"…).
  String defaultApp(String role) {
    final d = config?.defaultApps;
    // No config yet: the apps' own commands, as forge.toml's defaults have them.
    if (d == null) {
      const own = {
        'terminal': 'meniscus',
        'browser': 'prospector',
        'files': 'ingot',
        'editor': 'smithy',
        'settings': 'temper',
        'thermal': 'quench',
        'theming': 'patina',
        'wallpapers': 'patina --page wallpapers',
        'games': 'firebrand',
        'arcade': 'cinder',
        'screenshot': 'hearthctl screenshot',
      };
      return own[role] ?? 'forge-$role';
    }
    return switch (role) {
      'terminal' => d.terminal,
      'browser' => d.browser,
      'files' => d.files,
      'editor' => d.editor,
      'settings' => d.settings,
      'monitor' => d.monitor,
      'thermal' => d.thermal,
      'theming' => d.theming,
      'wallpapers' => d.wallpapers,
      'games' => d.games,
      'arcade' => d.arcade,
      _ => role,
    };
  }

  /// The app for a running window (by app id, wm class or desktop id); for a
  /// window from a box, only by the box's own app id.
  DesktopApp? appFor(Toplevel t) {
    final boxed = t.boxed;
    if (boxed != null) return boxedApp(apps, boxed);
    // A window of a binary from before 2.0 still says the old id.
    final id = currentAppId(t.appId).toLowerCase();
    if (id.isEmpty) return null;
    for (final a in apps) {
      if (a.id.toLowerCase() == id || a.wmClass.toLowerCase() == id) return a;
    }
    for (final a in apps) {
      final last = a.id.toLowerCase().split('.').last;
      if (last == id || id.endsWith('.$last') || a.exec.toLowerCase().split(' ').first.split('/').last == id) return a;
    }
    return null;
  }

  @override
  void dispose() {
    _comp?.cancel();
    _daemon?.cancel();
    _access?.cancel();
    super.dispose();
  }
}

/// A file icon path as an ImageProvider-friendly check.
bool iconUsable(String path) => path.isNotEmpty && (path.endsWith('.png') || path.endsWith('.svg')) && File(path).existsSync();

/// The desktop would look the same. With the load figures on the panel
/// ([stats]), they may have moved by less than it's worth repainting for
/// (idle CPU budget); hidden, they don't count at all. The rest is compared
/// by what is shown (frb's == compares lists by identity).
bool _sameOnScreen(DaemonState? a, DaemonState b, {required bool stats, required bool temps}) {
  if (a == null) return false;
  if (stats) {
    final sa = a.system, sb = b.system;
    if ((sa.cpuPercent - sb.cpuPercent).abs() >= 3) return false;
    if (((sa.gpuPercent ?? -1) - (sb.gpuPercent ?? -1)).abs() >= 3) return false;
    if ((sa.memUsedMb - sb.memUsedMb).abs() >= 100) return false;
    if (temps) {
      if (((a.thermal.cpuTemp ?? 0) - (b.thermal.cpuTemp ?? 0)).abs() >= 2) return false;
      if (((a.thermal.gpuTemp ?? 0) - (b.thermal.gpuTemp ?? 0)).abs() >= 2) return false;
    }
    if (NetSpeed.instance.changedSincePaint) return false;
  }
  return _glance(a) == _glance(b);
}

String _glance(DaemonState s) {
  final n = s.network, b = s.bluetooth, a = s.audio, bat = s.battery, m = s.media;
  return [
    n.available, n.wifiEnabled, n.wired, n.ssid, n.signal ~/ 34, n.busy,
    b.available, b.enabled, b.devices.where((d) => d.connected).map((d) => d.name).join(','),
    a.available, a.volume, a.muted, a.micMuted,
    s.brightness.percent,
    bat.available, bat.percent, bat.charging, bat.plugged,
    s.power.active, s.thermal.profile, s.thermal.heldByGame,
    m?.title, m?.playing, m?.artist, m?.player, m?.artUrl, m?.lengthMs,
    // Playing, the card carries the position forward itself.
    if (m != null && !m.playing) m.positionMs,
    s.dnd, s.dark, s.notifications.length, focusKey(s.focus),
  ].join('|');
}
