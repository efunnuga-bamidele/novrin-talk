import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'talk_auth_error.dart';

final _hostName = RegExp(r'^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$');

/// The address of the server the user typed: a name, which means https, or a
/// full `https://` address. Plain http is for a server on this same machine.
///
/// Throws [ServerAddressInvalid] or [ServerNotSecure].
Uri parseServerAddress(String input) {
  final text = input.trim();
  final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
  if (uri == null ||
      !(uri.isScheme('https') || uri.isScheme('http')) ||
      // Uri has checked an IPv6 address, the only host with a colon.
      !(_hostName.hasMatch(uri.host) || uri.host.contains(':')) ||
      uri.userInfo.isNotEmpty ||
      !(uri.path.isEmpty || uri.path == '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const ServerAddressInvalid();
  }
  if (!_isSecure(uri)) throw const ServerNotSecure();
  return Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  );
}

/// What is sent to [uri] can't be read or changed on the way: https, or a
/// connection that does not leave this machine.
bool _isSecure(Uri uri) =>
    uri.isScheme('https') ||
    (uri.isScheme('http') &&
        const {'127.0.0.1', '::1', 'localhost'}.contains(uri.host));

/// Finds the homeserver for the server name [server] through
/// `.well-known/matrix/client`; without a usable answer it is [server] itself.
///
/// The Matrix SDK can do this too, but contacts the address it finds before
/// the app could refuse it. Throws [ServerNotSecure] if any step leads away
/// from https.
Future<Uri> discoverHomeserver(Uri server, http.Client client) async {
  if (!server.isScheme('https')) {
    if (_isSecure(server)) return server;
    throw const ServerNotSecure();
  }
  final Object? answer;
  try {
    final response = await _getOverHttps(
      server.replace(path: '/.well-known/matrix/client'),
      client,
    ).timeout(_answerLimit);
    if (response.statusCode != 200) return server;
    answer = jsonDecode(utf8.decode(response.bodyBytes));
  } on TalkAuthError {
    rethrow;
  } on Exception {
    return server;
  }

  if (answer case {'m.homeserver': {'base_url': final String baseUrl}}) {
    final Uri found;
    try {
      found = parseServerAddress(baseUrl);
    } on ServerAddressInvalid {
      return server;
    }
    if (!found.isScheme('https')) throw const ServerNotSecure();
    return found;
  }
  return server;
}

/// Follows redirects itself, because `dart:io` would follow one to http.
Future<http.Response> _getOverHttps(Uri uri, http.Client client) async {
  for (var redirects = 0; redirects <= 5; redirects++) {
    if (!uri.isScheme('https')) throw const ServerNotSecure();
    final request = http.Request('GET', uri)..followRedirects = false;
    final response = await http.Response.fromStream(await client.send(request));
    final location = response.headers['location'];
    if (!const {301, 302, 303, 307, 308}.contains(response.statusCode) ||
        location == null) {
      return response;
    }
    uri = uri.resolve(location);
  }
  throw http.ClientException('Too many redirects', uri);
}

/// How long a server may take to start answering.
const _answerLimit = Duration(seconds: 60);

/// The only HTTP client the app hands to the Matrix SDK. It refuses plain http
/// with [ServerNotSecure] before anything is sent, and never follows a
/// redirect, which would send the request and its access token elsewhere.
///
/// A server that does not start answering ends in a [TimeoutException], which
/// the SDK has no limit for. It is not known then whether the request arrived.
class SecureHttpClient extends http.BaseClient {
  SecureHttpClient([http.Client? inner])
    : _inner =
          inner ??
          IOClient(
            HttpClient()..connectionTimeout = const Duration(seconds: 15),
          );

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (!_isSecure(request.url)) throw const ServerNotSecure();
    request.followRedirects = false;
    final response = _inner.send(request);
    // An upload is answered only once all of it is sent, however long it takes.
    if (request.url.path.contains('/media/')) return response;
    // A sync names how long the server may hold it when nothing happens.
    final held = int.tryParse(request.url.queryParameters['timeout'] ?? '');
    return response.timeout(_answerLimit + Duration(milliseconds: held ?? 0));
  }

  @override
  void close() => _inner.close();
}
