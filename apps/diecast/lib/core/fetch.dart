// The only thing in Diecast that talks to the network. Every request is
// capped in size, time and redirects, carries no cookies or credentials, and
// connects to exactly the address that was checked.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'urls.dart';

typedef Resolver = Future<List<InternetAddress>> Function(String host);

class Fetched {
  Fetched(this.url, this.bytes, this.contentType);

  /// Where it was found, after redirects.
  final Uri url;
  final Uint8List bytes;
  final ContentType? contentType;
}

const maxRedirects = 5;

class Fetcher {
  Fetcher({
    Resolver? resolver,
    this.dial,
    this.allowHttp = false,
    this.requestTimeout = const Duration(seconds: 10),
    this.totalTimeout = const Duration(seconds: 25),
  }) : resolve = resolver ?? InternetAddress.lookup;

  final Resolver resolve;

  /// For tests: where to really connect for a checked address.
  final InternetAddress Function(InternetAddress)? dial;

  /// The person accepted plain http for the address they typed.
  final bool allowHttp;
  final Duration requestTimeout, totalTimeout;

  /// The address as typed, once [start] has run.
  late Uri _typed;

  /// The person typed a local address: local ones may then be fetched.
  bool _localAllowed = false;
  late DateTime _deadline;

  /// Call once with what the person typed, before [get].
  Future<void> start(Uri typed) async {
    _typed = typed;
    _deadline = DateTime.now().add(totalTimeout);
    final addresses = await _lookup(typed.host);
    _localAllowed = isLoopbackHost(typed.host) || addresses.any(isLocalAddress);
  }

  Future<List<InternetAddress>> _lookup(String host) async {
    final literal = InternetAddress.tryParse(host);
    if (literal != null) return [literal];
    try {
      final found = await resolve(host).timeout(requestTimeout);
      if (found.isEmpty) throw Refused('$host could not be found.');
      return found;
    } on SocketException {
      throw Refused('$host could not be found.');
    } on TimeoutException {
      throw Refused('$host did not answer.');
    }
  }

  /// Why [url] may not be asked for, or the addresses it may be asked at.
  /// [first] is the request for what the person typed.
  Future<List<InternetAddress>> check(Uri url, {bool first = false}) async {
    if (url.scheme != 'https' && url.scheme != 'http') throw Refused('Only web addresses can be fetched.');
    if (url.userInfo.isNotEmpty) throw Refused('The page points to an address with a password in it.');
    if (url.scheme == 'http') {
      final ok = isLoopbackHost(url.host) && _localAllowed ||
          allowHttp && _typed.scheme == 'http' && url.host == _typed.host;
      if (!ok) throw Refused('The page points to a plain http address.', insecure: first);
    }
    final addresses = await _lookup(url.host);
    if (!_localAllowed && (isLoopbackHost(url.host) || addresses.any(isLocalAddress))) {
      throw Refused('${url.host} is on this computer or your local network, and a public page sent us there.');
    }
    return addresses;
  }

  /// GETs [url]. Over [maxBytes] the answer is cut there if [cut], else
  /// refused.
  Future<Fetched> get(Uri url, {required int maxBytes, bool cut = false}) async {
    var at = url;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final addresses = await check(at, first: hop == 0 && at == _typed);
      var left = _deadline.difference(DateTime.now());
      if (left > requestTimeout) left = requestTimeout;
      if (left <= Duration.zero) throw Refused('The site took too long.');
      HttpClient? client;
      try {
        // One name can have addresses that don't answer (an IPv6 route that
        // goes nowhere): each checked one is tried in turn.
        HttpClientResponse? answer;
        for (var i = 0; answer == null; i++) {
          final last = i == addresses.length - 1;
          final wait = last || left < const Duration(seconds: 4) ? left : const Duration(seconds: 4);
          final c = client = _client(dial?.call(addresses[i]) ?? addresses[i], wait);
          try {
            answer = await () async {
              final request = await c.getUrl(at);
              request.followRedirects = false;
              request.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0 (X11; Linux x86_64) Diecast/1.0');
              request.headers.set(HttpHeaders.acceptHeader, '*/*');
              return request.close();
            }()
                .timeout(wait);
          } on SocketException {
            if (last) rethrow;
            c.close(force: true);
          } on TimeoutException {
            if (last) rethrow;
            c.close(force: true);
          }
        }
        final response = answer;
        if (response.isRedirect || const [301, 302, 303, 307, 308].contains(response.statusCode)) {
          final to = response.headers.value(HttpHeaders.locationHeader);
          if (to == null || to.length > maxUrlLength) throw Refused('The site redirects nowhere.');
          final Uri next;
          try {
            next = at.resolve(to);
          } on FormatException {
            throw Refused('The site redirects nowhere.');
          }
          if (at.scheme == 'https' && next.scheme != 'https') {
            throw Refused('The site redirects from https to plain http.');
          }
          at = next;
          continue;
        }
        if (response.statusCode != 200) throw Refused('The site answered ${response.statusCode}.');
        if (!cut && response.contentLength > maxBytes) throw Refused('The file is too large.');
        final bytes = BytesBuilder(copy: false);
        await () async {
          await for (final chunk in response) {
            bytes.add(chunk);
            if (bytes.length > maxBytes) {
              if (!cut) throw Refused('The file is too large.');
              break;
            }
          }
        }()
            .timeout(left);
        var all = bytes.takeBytes();
        if (all.length > maxBytes) all = Uint8List.sublistView(all, 0, maxBytes);
        return Fetched(at, all, response.headers.contentType);
      } on TimeoutException {
        throw Refused('The site took too long.');
      } on HandshakeException {
        throw Refused('The secure connection to ${at.host} failed: its certificate is not trusted.');
      } on SocketException {
        throw Refused('Could not connect to ${at.host}.');
      } on HttpException {
        throw Refused('${at.host} sent a broken answer.');
      } on FormatException {
        throw Refused('${at.host} sent a broken answer.');
      } finally {
        client?.close(force: true);
      }
    }
    throw Refused('The site redirects too many times.');
  }

  HttpClient _client(InternetAddress address, Duration timeout) => HttpClient()
    ..connectionTimeout = timeout
    ..findProxy = ((_) => 'DIRECT')
    ..connectionFactory = (uri, proxyHost, proxyPort) async {
      final plain = await Socket.startConnect(address, uri.port);
      final socket = uri.scheme == 'https'
          // The certificate is checked against the name, not the address.
          ? plain.socket.then<Socket>((s) => SecureSocket.secure(s, host: uri.host))
          : plain.socket;
      return ConnectionTask.fromSocket(socket, plain.cancel);
    };
}
