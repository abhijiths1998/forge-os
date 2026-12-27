// The other end of `bellows toggle` and friends (runner/main.cc): a line with
// a command, a line back with the state.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

Future<ServerSocket> serve(String path, Future<String> Function(String) command) async {
  final server = await ServerSocket.bind(InternetAddress(path, type: InternetAddressType.unix), 0);
  server.listen((client) async {
    try {
      final line = await utf8.decoder
          .bind(client)
          .transform(const LineSplitter())
          .first
          .timeout(const Duration(seconds: 2));
      client.write('${await command(line)}\n');
      await client.flush();
    } catch (_) {
      // A client that hangs up or says nothing.
    } finally {
      client.destroy();
    }
  });
  return server;
}
