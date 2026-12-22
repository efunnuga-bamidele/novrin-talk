import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:novrin_talk/core/server_address.dart';
import 'package:novrin_talk/core/talk_auth_error.dart';

void main() {
  group('parseServerAddress', () {
    test('a bare name uses https', () {
      expect(
        parseServerAddress(' talk.example.org '),
        Uri.parse('https://talk.example.org'),
      );
      expect(
        parseServerAddress('talk.example.org:8448'),
        Uri.parse('https://talk.example.org:8448'),
      );
      expect(
        parseServerAddress('https://talk.example.org/'),
        Uri.parse('https://talk.example.org'),
      );
    });

    test('plain http is allowed for loopback only', () {
      for (final address in [
        'http://127.0.0.1:8008',
        'http://localhost:8008',
        'http://[::1]:8008',
      ]) {
        expect(parseServerAddress(address), Uri.parse(address));
      }
      for (final address in [
        'http://talk.example.org',
        'HTTP://talk.example.org',
        'http://192.168.1.20:8008',
        'http://127.0.0.1.example.org',
        'http://localhost.example.org',
        'http://0.0.0.0:8008',
      ]) {
        expect(
          () => parseServerAddress(address),
          throwsA(isA<ServerNotSecure>()),
          reason: address,
        );
      }
    });

    test('anything that is not a server name is refused', () {
      for (final address in [
        '',
        '   ',
        'two words',
        'ftp://talk.example.org',
        'https://',
        'https://user:pw@talk.example.org',
        'https://talk.example.org/path',
        'https://talk.example.org?a=b',
        'talk.example.org#x',
        'talk.example.org:notaport',
      ]) {
        expect(
          () => parseServerAddress(address),
          throwsA(isA<ServerAddressInvalid>()),
          reason: address,
        );
      }
    });
  });

  group('discoverHomeserver', () {
    final name = Uri.parse('https://example.org');

    http.Client answering(http.Response Function(http.Request) answer) =>
        MockClient((request) async => answer(request));

    http.Response wellKnown(Object? baseUrl) => http.Response(
      jsonEncode({
        'm.homeserver': {'base_url': baseUrl},
      }),
      200,
    );

    test('uses the address from .well-known', () async {
      late Uri asked;
      final found = await discoverHomeserver(
        name,
        answering((request) {
          asked = request.url;
          return wellKnown('https://matrix.example.org/');
        }),
      );

      expect(asked, Uri.parse('https://example.org/.well-known/matrix/client'));
      expect(found, Uri.parse('https://matrix.example.org'));
    });

    test('follows redirects, over https only', () async {
      http.Client redirectingTo(String location) => answering(
        (request) => request.url.host == 'example.org'
            ? http.Response('', 301, headers: {'location': location})
            : wellKnown('https://matrix.example.org'),
      );

      expect(
        await discoverHomeserver(
          name,
          redirectingTo('https://www.example.org/client'),
        ),
        Uri.parse('https://matrix.example.org'),
      );
      await expectLater(
        discoverHomeserver(name, redirectingTo('http://www.example.org/')),
        throwsA(isA<ServerNotSecure>()),
      );
    });

    test('without a usable answer, the name itself is the server', () async {
      for (final response in [
        http.Response('', 404),
        http.Response('<html>', 200),
        http.Response('[]', 200),
        wellKnown(5),
      ]) {
        expect(
          await discoverHomeserver(name, answering((_) => response)),
          name,
        );
      }
      expect(
        await discoverHomeserver(
          name,
          MockClient((_) async => throw http.ClientException('no route')),
        ),
        name,
      );
    });

    test('never lets .well-known downgrade to plain http', () async {
      for (final url in [
        'http://matrix.example.org',
        'http://127.0.0.1:8008',
      ]) {
        await expectLater(
          discoverHomeserver(name, answering((_) => wellKnown(url))),
          throwsA(isA<ServerNotSecure>()),
          reason: url,
        );
      }
    });

    test('a loopback http server is used as it is', () async {
      final local = Uri.parse('http://127.0.0.1:8008');
      expect(
        await discoverHomeserver(
          local,
          answering((_) => fail('nothing to look up')),
        ),
        local,
      );
    });
  });

  group('SecureHttpClient', () {
    test('sends nothing to a plain http address', () async {
      var sent = 0;
      final client = SecureHttpClient(
        MockClient((_) async {
          sent++;
          return http.Response('', 200);
        }),
      );

      await expectLater(
        client.get(Uri.parse('http://talk.example.org/')),
        throwsA(isA<ServerNotSecure>()),
      );
      expect(sent, 0);
      await client.get(Uri.parse('https://talk.example.org/'));
      await client.get(Uri.parse('http://127.0.0.1:8008/'));
      expect(sent, 2);
    });

    test('does not follow redirects, which could leave https', () async {
      late bool follows;
      final client = SecureHttpClient(
        MockClient.streaming((request, _) async {
          follows = request.followRedirects;
          return http.StreamedResponse(const Stream.empty(), 302);
        }),
      );

      await client.get(Uri.parse('https://talk.example.org/'));

      expect(follows, isFalse);
    });

    testWidgets('gives up on a silent server, but not on an upload', (
      tester,
    ) async {
      final client = SecureHttpClient(
        MockClient((_) => Completer<http.Response>().future),
      );
      final failed = <String, Object>{};
      for (final path in ['login', 'sync?timeout=30000', 'media/v3/upload']) {
        client
            .get(Uri.parse('https://talk.example.org/_matrix/$path'))
            .then(
              (_) {},
              onError: (Object e) {
                failed[path] = e;
              },
            );
      }

      await tester.pump(const Duration(seconds: 61));
      expect(failed.keys, ['login']);
      expect(failed['login'], isA<TimeoutException>());
      await tester.pump(const Duration(seconds: 30));
      expect(failed.keys, ['login', 'sync?timeout=30000']);
      await tester.pump(const Duration(hours: 1));
      expect(failed, hasLength(2));
    });
  });
}
