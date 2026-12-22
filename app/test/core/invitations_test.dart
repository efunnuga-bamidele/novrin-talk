// Invitations the dev server can't make: from another server, and withdrawn.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:novrin_talk/core/rooms.dart';
import 'package:novrin_talk/core/talk_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const me = '@me:home.test';

class FakeTalkClient extends Fake implements TalkClient {
  FakeTalkClient(this.raw);

  @override
  final matrix.Client raw;

  @override
  Stream<matrix.SyncUpdate> get onSync => raw.onSync.stream;

  @override
  Stream<SessionState> get onSessionState => const Stream.empty();

  @override
  SessionState get sessionState => SessionState.signedIn;
}

Map<String, Object?> invitation(String from) => {
  'invite_state': {
    'events': [
      for (final (type, key, content) in [
        ('m.room.create', '', {'room_version': '12'}),
        ('m.room.encryption', '', {'algorithm': 'm.megolm.v1.aes-sha2'}),
        ('m.room.member', me, {'membership': 'invite'}),
      ])
        {'type': type, 'state_key': key, 'sender': from, 'content': content},
    ],
  },
};

void main() {
  test('an invitation from another server waits for a decision, one that '
      'the server refuses is reported', () async {
    final joins = <String>[];
    var syncs = 0;
    final raw = matrix.Client(
      'invitations',
      database: await matrix.MatrixSdkDatabase.init(
        'invitations',
        database: await databaseFactoryFfi.openDatabase(inMemoryDatabasePath),
      ),
      httpClient: MockClient((request) async {
        final path = request.url.path;
        Object? answer = const {'filter_id': 'f'};
        var status = 200;
        if (path.endsWith('/sync')) {
          if (syncs++ > 0) await Future<void>.delayed(const Duration(days: 1));
          answer = {
            'next_batch': 's1',
            'rooms': {
              'invite': {
                '!other': invitation('@ada:elsewhere.test'),
                '!gone': invitation('@bea:home.test'),
              },
            },
          };
        } else if (path.contains('join')) {
          joins.add(Uri.decodeComponent(path));
          status = 403;
          answer = {'errcode': 'M_FORBIDDEN', 'error': 'not invited'};
        }
        return http.Response(jsonEncode(answer), status);
      }),
    );
    await raw.init(
      newToken: 'token',
      newUserID: const matrix.UserId(me),
      newHomeserver: Uri.parse('https://home.test'),
      newDeviceID: const matrix.DeviceId('D'),
      newDeviceName: 'test',
      waitForFirstSync: false,
    );
    addTearDown(raw.dispose);
    final rooms = TalkRooms(FakeTalkClient(raw));
    addTearDown(rooms.dispose);

    final list = await rooms
        .chatList()
        .firstWhere((list) => list.length == 2)
        .timeout(const Duration(seconds: 10));
    expect(
      {for (final chat in list) chat.roomId: chat.pendingInvite},
      {'!other': PendingInvite.otherServer, '!gone': PendingInvite.joinFailed},
    );
    expect(joins, hasLength(1));
    expect(joins.single, contains('!gone'));
  });
}
