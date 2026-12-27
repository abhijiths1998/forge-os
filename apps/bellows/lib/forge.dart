// Which window has the keyboard and whether the screen is locked, from
// hearth-comp (forge-ipc: a 4-byte length, then MessagePack).
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

class Window {
  const Window(this.id, this.appId);
  final int id;
  final String appId;
}

class DesktopState {
  const DesktopState({required this.locked, this.focused});
  final bool locked;

  /// The window with the keyboard, if one has it.
  final Window? focused;
}

abstract class Desktop {
  /// Null when it can't be told.
  Future<DesktopState?> state();
}

/// Just the MessagePack that forge-ipc's messages use.
void pack(Object? v, BytesBuilder out) {
  void head(int byte, int value, int size) {
    final d = ByteData(size + 1)..setUint8(0, byte);
    switch (size) {
      case 1:
        d.setUint8(1, value);
      case 2:
        d.setUint16(1, value);
      case 4:
        d.setUint32(1, value);
    }
    out.add(d.buffer.asUint8List());
  }

  if (v is int && v >= 0) {
    v < 128 ? out.addByte(v) : (v < 256 ? head(0xcc, v, 1) : (v < 65536 ? head(0xcd, v, 2) : head(0xce, v, 4)));
  } else if (v is String) {
    final b = utf8.encode(v);
    b.length < 32 ? out.addByte(0xa0 | b.length) : (b.length < 256 ? head(0xd9, b.length, 1) : head(0xda, b.length, 2));
    out.add(b);
  } else if (v is Map && v.length < 16) {
    out.addByte(0x80 | v.length);
    v.forEach((k, x) {
      pack(k, out);
      pack(x, out);
    });
  } else {
    throw ArgumentError('not packable: ${v.runtimeType}');
  }
}

class Unpacker {
  Unpacker(this.bytes) : _d = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData _d;
  int _at = 0;

  int _take(int n) {
    final at = _at;
    if (at + n > bytes.length) throw const FormatException('short message');
    _at += n;
    return at;
  }

  int _u(int n) => switch (n) {
        1 => _d.getUint8(_take(1)),
        2 => _d.getUint16(_take(2)),
        4 => _d.getUint32(_take(4)),
        _ => _d.getUint64(_take(8)),
      };

  String _str(int n) {
    final at = _take(n);
    return utf8.decode(Uint8List.sublistView(bytes, at, at + n));
  }

  List<Object?> _list(int n) => [for (var i = 0; i < n; i++) next()];
  Map<Object?, Object?> _map(int n) => {for (var i = 0; i < n; i++) next(): next()};

  Object? next() {
    final t = _u(1);
    if (t < 0x80) return t;
    if (t >= 0xe0) return t - 256;
    if (t & 0xf0 == 0x80) return _map(t & 0x0f);
    if (t & 0xf0 == 0x90) return _list(t & 0x0f);
    if (t & 0xe0 == 0xa0) return _str(t & 0x1f);
    return switch (t) {
      0xc0 => null,
      0xc2 => false,
      0xc3 => true,
      0xc4 || 0xc5 || 0xc6 => _take(_u(1 << (t - 0xc4))),
      0xca => _d.getFloat32(_take(4)),
      0xcb => _d.getFloat64(_take(8)),
      0xcc || 0xcd || 0xce || 0xcf => _u(1 << (t - 0xcc)),
      0xd0 => _d.getInt8(_take(1)),
      0xd1 => _d.getInt16(_take(2)),
      0xd2 => _d.getInt32(_take(4)),
      0xd3 => _d.getInt64(_take(8)),
      0xd9 || 0xda || 0xdb => _str(_u(1 << (t - 0xd9))),
      0xdc => _list(_u(2)),
      0xdd => _list(_u(4)),
      0xde => _map(_u(2)),
      0xdf => _map(_u(4)),
      _ => throw FormatException('unknown type $t'),
    };
  }
}

Uint8List frame(Object message) {
  final body = BytesBuilder();
  pack(message, body);
  final length = ByteData(4)..setUint32(0, body.length, Endian.little);
  return (BytesBuilder()
        ..add(length.buffer.asUint8List())
        ..add(body.takeBytes()))
      .takeBytes();
}

/// The reply to CompState, or null if [message] isn't one.
DesktopState? compState(Object? message) {
  if (message case {'Reply': {'result': {'Ok': {'Comp': final Map comp}}}}) {
    Window? focused;
    for (final t in comp['toplevels'] as List) {
      if (t case {'focused': true, 'id': final int id, 'app_id': final String appId}) focused = Window(id, appId);
    }
    return DesktopState(locked: comp['locked'] == true, focused: focused);
  }
  return null;
}

class ForgeDesktop implements Desktop {
  static String? get socketPath {
    final e = Platform.environment;
    final runtime = e['XDG_RUNTIME_DIR'];
    return e['FORGE_SOCK'] ?? (runtime == null ? null : '$runtime/forge.sock');
  }

  @override
  Future<DesktopState?> state() async {
    final path = socketPath;
    if (path == null) return null;
    Socket? socket;
    try {
      socket = await Socket.connect(InternetAddress(path, type: InternetAddressType.unix), 0)
          .timeout(const Duration(seconds: 1));
      socket.add(frame({
        'Hello': {'name': 'bellows', 'version': 1}
      }));
      socket.add(frame({
        'Request': {'id': 1, 'req': 'CompState'}
      }));
      final buffer = BytesBuilder();
      await for (final chunk in socket.timeout(const Duration(seconds: 2))) {
        buffer.add(chunk);
        var bytes = buffer.takeBytes();
        while (bytes.length >= 4) {
          final length = ByteData.sublistView(bytes).getUint32(0, Endian.little);
          if (length > 1 << 24) return null;
          if (bytes.length < 4 + length) break;
          final state = compState(Unpacker(Uint8List.sublistView(bytes, 4, 4 + length)).next());
          if (state != null) return state;
          bytes = Uint8List.sublistView(bytes, 4 + length);
        }
        buffer.add(bytes);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      socket?.destroy();
    }
  }
}
