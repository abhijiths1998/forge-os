import 'package:forge_bridge/forge_bridge.dart';

Toplevel window(int id, {String app = 'a', int workspace = 1, bool focused = false, bool minimized = false, bool attention = false, String? boxed}) => Toplevel(
      id: id,
      appId: app,
      title: 'w$id',
      workspace: workspace,
      focused: focused,
      minimized: minimized,
      maximized: false,
      fullscreen: false,
      xwayland: false,
      attention: attention, boxed: boxed,
    );

DesktopApp desktop(String id) => DesktopApp(
      id: id,
      name: id,
      genericName: '',
      comment: '',
      exec: id,
      iconPath: '',
      keywords: const [],
      categories: const [],
      terminal: false,
      wmClass: '',
    );
