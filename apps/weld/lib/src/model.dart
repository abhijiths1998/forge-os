// What Weld knows about the devices KDE Connect knows.
import 'kconfig.dart';

/// KDE Connect's PairState, in its order.
enum Pairing { none, requested, requestedByPeer, paired }

class PhoneNotification {
  const PhoneNotification(
      {required this.id,
      required this.app,
      required this.title,
      required this.text,
      required this.dismissable,
      required this.replyable});

  final String id, app, title, text;
  final bool dismissable, replyable;
}

class NowPlaying {
  const NowPlaying(
      {required this.players,
      required this.player,
      required this.title,
      required this.artist,
      required this.playing,
      required this.volume});

  final List<String> players;

  /// The chosen one, as the device names it (sent back unchanged).
  final String player;
  final String title, artist;
  final bool playing;
  final int volume;
}

class Sink {
  const Sink(
      {required this.name, required this.label, required this.volume, required this.max, required this.muted});

  /// As the device names it (sent back unchanged).
  final String name;
  final String label;
  final int volume, max;
  final bool muted;
}

class Device {
  Device(this.id);

  final String id;
  String name = '';
  String type = 'phone';
  bool reachable = false;
  Pairing pairing = Pairing.none;

  /// Only while pairing: both sides must show the same.
  String key = '';
  List<String> addresses = const [];
  Set<String> supported = const {};
  Set<String> loaded = const {};
  Set<String> enabled = const {};

  /// 0-100, or null when the device hasn't said.
  int? battery;
  bool charging = false;
  List<PhoneNotification> notifications = const [];
  NowPlaying? playing;
  List<Sink> sinks = const [];
  List<Command> theirCommands = const [];
  List<Command> ourCommands = const [];
  bool autoClipboard = false;
  bool mounted = false;
  String? mountError;
  String? pairingError;

  bool get paired => pairing == Pairing.paired;
  bool has(String plugin) => loaded.contains(plugin);
}

enum TransferState { sending, done, failed, handedOff }

class Transfer {
  Transfer(this.deviceId, this.names, this.total);

  final String deviceId;
  final List<String> names;
  int total;
  int sent = 0;
  TransferState state = TransferState.sending;
  String? error;

  double? get fraction => total > 0 ? (sent / total).clamp(0.0, 1.0) : null;
}

/// A file or link a device sent.
class Received {
  const Received(this.deviceId, this.url, this.label);

  final String deviceId;
  final String url;
  final String label;
}
