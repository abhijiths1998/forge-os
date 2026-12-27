// The GTK runner's side (linux/runner): commands from `tongs …`, showing and
// hiding the overlay.
import 'package:flutter/services.dart';

class Native {
  static const _channel = MethodChannel('forge/tongs');

  /// [onCommand] gets "toggle", "clipboard", "emoji", "symbols" or "hide";
  /// the returned command is the one Tongs was started with ("" for none).
  static Future<String> listen(void Function(String command) onCommand) async {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'command') onCommand(call.arguments as String);
    });
    return await _channel.invokeMethod<String>('ready') ?? '';
  }

  static Future<void> present() => _channel.invokeMethod('present');

  /// Gives the keyboard back while the picture is still there, which is how
  /// hearth-comp knows to fade it out.
  static Future<void> release() => _channel.invokeMethod('release');
  static Future<void> hide() => _channel.invokeMethod('hide');

  /// Whether any of these font families is installed.
  static Future<bool> hasFont(List<String> families) async =>
      await _channel.invokeMethod<bool>('hasFont', families) ?? true;

  /// Which of [emoji] the system's emoji font can draw.
  static Future<List<bool>> supported(List<String> emoji) async =>
      (await _channel.invokeListMethod<bool>('supported', emoji)) ?? List.filled(emoji.length, true);
}
