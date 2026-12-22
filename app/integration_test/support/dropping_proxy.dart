import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Stands between a client and the server, and can lose answers: the server
/// has handled the request, and the client's connection breaks.
class DroppingProxy {
  DroppingProxy._(this._server, this._upstream) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final Uri _upstream;
  final _client = HttpClient()..autoUncompress = false;

  bool Function(http.Request request, int status)? _drop;

  /// `METHOD /path status` of everything the server answered.
  final log = <String>[];
  var dropped = 0;

  static Future<DroppingProxy> start(String upstream) async => DroppingProxy._(
    await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    Uri.parse(upstream),
  );

  String get url => 'http://127.0.0.1:${_server.port}';

  /// Loses the next answer for which [test] is true, and only that one. It is
  /// given the request, with its body, and the status the server answered.
  void dropNext(bool Function(http.Request request, int status) test) =>
      _drop = test;

  /// From now on nothing answers at [url], as when the server is down.
  Future<void> stop() async {
    await _server.close(force: true);
    _client.close(force: true);
  }

  Future<void> _handle(HttpRequest incoming) async {
    try {
      final body = await incoming.fold(<int>[], (all, part) => all..addAll(part));
      final outgoing = await _client.openUrl(
        incoming.method,
        _upstream.resolveUri(
          Uri(
            path: incoming.uri.path,
            query: incoming.uri.hasQuery ? incoming.uri.query : null,
          ),
        ),
      );
      const own = {'host', 'content-length', 'connection', 'transfer-encoding'};
      incoming.headers.forEach((name, values) {
        if (!own.contains(name)) outgoing.headers.set(name, values);
      });
      outgoing
        ..followRedirects = false
        ..contentLength = body.length
        ..add(body);
      final answer = await outgoing.close();
      final answerBody = await answer.fold(
        <int>[],
        (all, part) => all..addAll(part),
      );
      log.add('${incoming.method} ${incoming.uri.path} ${answer.statusCode}');

      final request = http.Request(incoming.method, incoming.requestedUri)
        ..bodyBytes = body;
      if (_drop?.call(request, answer.statusCode) ?? false) {
        _drop = null;
        dropped++;
        (await incoming.response.detachSocket(writeHeaders: false)).destroy();
        return;
      }
      answer.headers.forEach((name, values) {
        if (!own.contains(name)) incoming.response.headers.set(name, values);
      });
      incoming.response
        ..statusCode = answer.statusCode
        ..contentLength = answerBody.length
        ..add(answerBody);
      await incoming.response.close();
    } on IOException {
      // One side is gone: a test ended, or stop() was called.
    }
  }
}
