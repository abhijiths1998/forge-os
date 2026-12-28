// The permission broker (de/crates/touchstone), spoken to as an administrator
// of permissions. Smelter has that role only as /usr/lib/smelter/smelter, the
// window's program. Frames are a 4-byte little-endian length and MessagePack.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'base.dart';

/// What runs an app in its box.
const touchstonePath = '/usr/bin/touchstone';

const touchstoneMissing = 'Touchstone (the permission system) is not installed, so this cannot be started '
    'safely. Nothing was opened.';
const brokerDown = 'Touchstone (the permission service) is not answering, so this cannot be started safely. '
    'Nothing was opened.';
const wrongPassword = 'That password is not right.';

/// An id Touchstone gives a program file. Also safe as a folder name.
final boxIdPattern = RegExp(r'^(file|unpacked)\.[A-Za-z0-9_-]{1,60}\.h[0-9a-f]{16}$');

/// The broker will not forget an app that is running in its box.
class AppRunning extends Refused {
  AppRunning() : super('Close it first.');
}

/// What the broker remembers of one app.
class BoxRecord {
  BoxRecord({this.kind, this.downloaded = false, this.grants = const {}});
  final String? kind;
  final bool downloaded;
  final Map<String, String> grants;
}

abstract class Broker {
  Future<Map<String, BoxRecord>> apps();
  Future<void> set(String app, String permission, String setting);

  /// [password] is wiped once sent.
  Future<void> setKind(String app, String kind, Uint8List? password);

  /// Takes back everything about [app]. Answers with the folder of its box's
  /// own files, if there is one: the broker leaves it where it is.
  Future<String?> forget(String app);
  void close();
}

typedef Connect = Future<Broker> Function(Env env);

Future<Broker> connectBroker(Env env) async {
  final runtime = env.vars['XDG_RUNTIME_DIR'];
  if (runtime == null || !runtime.startsWith('/')) throw Refused(brokerDown);
  try {
    final socket = await Socket.connect(
        InternetAddress('$runtime/touchstone.sock', type: InternetAddressType.unix), 0,
        timeout: const Duration(seconds: 5));
    final b = _Socketed(socket);
    await b._hello();
    return b;
  } on SocketException {
    throw Refused(brokerDown);
  } on TimeoutException {
    throw Refused(brokerDown);
  }
}

class _Socketed implements Broker {
  _Socketed(this._socket) : _in = StreamIterator(_socket) {
    // A write to a broker that left is noticed by the read that follows.
    _socket.done.catchError((_) {});
  }
  final Socket _socket;
  final StreamIterator<Uint8List> _in;
  final _buffer = <int>[];
  int _token = 0, _next = 1;

  Future<void> _send(Object message) async {
    final body = pack(message);
    final frame = Uint8List(4 + body.length)..setAll(4, body);
    ByteData.sublistView(frame).setUint32(0, body.length, Endian.little);
    try {
      _socket.add(frame);
      await _socket.flush();
    } finally {
      // It may have carried a password.
      body.fillRange(0, body.length, 0);
      frame.fillRange(0, frame.length, 0);
    }
  }

  Future<Object?> _read() async {
    Future<void> need(int n) async {
      while (_buffer.length < n) {
        if (!await _in.moveNext().timeout(const Duration(seconds: 30))) throw Refused(brokerDown);
        _buffer.addAll(_in.current);
      }
    }

    await need(4);
    final length = ByteData.sublistView(Uint8List.fromList(_buffer.sublist(0, 4))).getUint32(0, Endian.little);
    if (length > 1 << 20) throw Refused(brokerDown);
    await need(4 + length);
    final body = Uint8List.fromList(_buffer.sublist(4, 4 + length));
    _buffer.removeRange(0, 4 + length);
    return unpack(body);
  }

  Future<T> _guard<T>(Future<T> Function() talk) async {
    try {
      return await talk();
    } on Refused {
      rethrow;
    } catch (_) {
      // Gone, silent, or speaking something else.
      throw Refused(brokerDown);
    }
  }

  Future<void> _hello() => _guard(() async {
        await _send({
          'Hello': {'name': 'smelter', 'version': 1}
        });
        final welcome = (await _read() as Map)['Welcome'] as Map;
        if (welcome['version'] != 1) throw Refused(brokerDown);
        _token = welcome['token'] as int;
      });

  Future<Object?> _request(Object request) => _guard(() async {
        final id = _next++;
        await _send({
          'Request': {'id': id, 'token': U64(_token), 'req': request}
        });
        while (true) {
          final reply = (await _read() as Map)['Reply'];
          if (reply is! Map || reply['id'] != id) continue;
          final result = reply['result'] as Map;
          final error = result['Err'];
          if (error != null) {
            if ('$error'.contains('close the app first')) throw AppRunning();
            throw Refused(_why('$error'));
          }
          return result['Ok'];
        }
      });

  static String _why(String error) {
    if (error.contains("needs the user's password")) return wrongPassword;
    if (error.contains('too many wrong passwords')) return 'Too many wrong passwords. Wait a minute, then try again.';
    if (error.contains('may not ask')) return 'The permission service does not take orders from this copy of Smelter.';
    return 'The permission service refused: ${clean(error, 300)}';
  }

  @override
  Future<Map<String, BoxRecord>> apps() async {
    final ok = await _request('Apps');
    return _guard(() async => {
          for (final a in ((ok as Map)['Apps'] as Map)['apps'] as List)
            (a as Map)['app'] as String: BoxRecord(
              kind: (a['record'] as Map)['kind'] as String?,
              downloaded: (a['record'] as Map)['downloaded'] == true,
              grants: ((a['record'] as Map)['grants'] as Map? ?? const {}).cast<String, String>(),
            ),
        });
  }

  @override
  Future<void> set(String app, String permission, String setting) => _request({
        'Set': {'app': app, 'permission': permission, 'setting': setting}
      });

  @override
  Future<void> setKind(String app, String kind, Uint8List? password) async {
    try {
      // The broker's Secret is a list of bytes.
      await _request({
        'SetKind': {'app': app, 'kind': kind, 'password': password}
      });
    } finally {
      password?.fillRange(0, password.length, 0);
    }
  }

  @override
  Future<String?> forget(String app) async {
    final ok = await _request({
      'Forget': {'app': app}
    });
    return _guard(() async => ((ok as Map)['Forgotten'] as Map)['data_kept'] as String?);
  }

  @override
  void close() => _socket.destroy();
}

// --- MessagePack, as much of it as the broker speaks ---------------------------

/// A number the other side reads as unsigned 64-bit.
class U64 {
  const U64(this.bits);
  final int bits;
}

/// A [Uint8List] goes as a list of numbers, which is how the broker reads bytes.
Uint8List pack(Object? value) {
  var out = Uint8List(256);
  var length = 0;
  void byte(int b) {
    if (length == out.length) {
      final bigger = Uint8List(out.length * 2)..setAll(0, out);
      out.fillRange(0, out.length, 0);
      out = bigger;
    }
    out[length++] = b;
  }

  void be(int v, int n) {
    for (var i = n - 1; i >= 0; i--) {
      byte((v >> (8 * i)) & 0xff);
    }
  }

  void head(int count, int fix, int fixMax, int wide) {
    if (count <= fixMax) {
      byte(fix | count);
    } else {
      byte(wide);
      be(count, 2);
    }
  }

  void put(Object? v) {
    switch (v) {
      case null:
        byte(0xc0);
      case final bool b:
        byte(b ? 0xc3 : 0xc2);
      case final U64 u:
        byte(0xcf);
        be(u.bits, 8);
      case final int n when n >= 0 && n < 128:
        byte(n);
      case final int n when n >= 0 && n < 256:
        byte(0xcc);
        byte(n);
      case final int n when n >= 0:
        byte(0xce);
        be(n, 4);
      case final String s:
        final b = utf8.encode(s);
        if (b.length < 32) {
          byte(0xa0 | b.length);
        } else {
          byte(0xda);
          be(b.length, 2);
        }
        b.forEach(byte);
      case final List<Object?> l:
        head(l.length, 0x90, 15, 0xdc);
        l.forEach(put);
      case final Map<Object?, Object?> m:
        head(m.length, 0x80, 15, 0xde);
        for (final e in m.entries) {
          put(e.key);
          put(e.value);
        }
      default:
        throw ArgumentError('not for the broker');
    }
  }

  put(value);
  final packed = Uint8List.fromList(Uint8List.sublistView(out, 0, length));
  out.fillRange(0, out.length, 0);
  return packed;
}

Object? unpack(Uint8List bytes) {
  var at = 0;
  final data = ByteData.sublistView(bytes);
  Never bad() => throw const FormatException('not MessagePack');
  int uint(int n) {
    if (at + n > bytes.length) bad();
    var v = 0;
    for (var i = 0; i < n; i++) {
      v = (v << 8) | bytes[at++];
    }
    return v;
  }

  Object? value(int depth) {
    if (depth > 16) bad();
    Uint8List take(int n) {
      if (n > bytes.length - at) bad();
      return Uint8List.sublistView(bytes, at, at += n);
    }

    String text(int n) => utf8.decode(take(n));
    List<Object?> list(int n) => [for (var i = 0; i < n; i++) value(depth + 1)];
    Map<String, Object?> map(int n) => {for (var i = 0; i < n; i++) value(depth + 1) as String: value(depth + 1)};
    int signed(int n) {
      if (at + n > bytes.length) bad();
      final v = switch (n) { 1 => data.getInt8(at), 2 => data.getInt16(at), 4 => data.getInt32(at), _ => data.getInt64(at) };
      at += n;
      return v;
    }

    final t = uint(1);
    if (t < 0x80) return t;
    if (t >= 0xe0) return t - 256;
    if (t & 0xf0 == 0x80) return map(t & 0x0f);
    if (t & 0xf0 == 0x90) return list(t & 0x0f);
    if (t & 0xe0 == 0xa0) return text(t & 0x1f);
    return switch (t) {
      0xc0 => null,
      0xc2 => false,
      0xc3 => true,
      0xc4 => take(uint(1)),
      0xc5 => take(uint(2)),
      0xc6 => take(uint(4)),
      0xcc => uint(1),
      0xcd => uint(2),
      0xce => uint(4),
      0xcf => uint(8),
      0xd0 => signed(1),
      0xd1 => signed(2),
      0xd2 => signed(4),
      0xd3 => signed(8),
      0xd9 => text(uint(1)),
      0xda => text(uint(2)),
      0xdb => text(uint(4)),
      0xdc => list(uint(2)),
      0xdd => list(uint(4)),
      0xde => map(uint(2)),
      0xdf => map(uint(4)),
      _ => bad(),
    };
  }

  return value(0);
}
