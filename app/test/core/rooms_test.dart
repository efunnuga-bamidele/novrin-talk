// What needs a server is in integration_test/rooms_test.dart.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:novrin_talk/core/chat_list.dart';
import 'package:novrin_talk/core/group_state.dart';
import 'package:novrin_talk/core/talk_room_error.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const ada = '@ada:localhost', bea = '@bea:localhost', cem = '@cem:localhost';

GroupState group({
  String version = '12',
  Map<String, Object?> levels = const {},
  List<String> joined = const [ada, bea],
}) {
  matrix.StrippedStateEvent state(
    String type,
    Map<String, Object?> content, [
    String key = '',
  ]) => matrix.StrippedStateEvent(
    type: type,
    content: content,
    senderId: const matrix.UserId(ada),
    stateKey: key,
  );
  return GroupState([
    state('m.room.create', {'room_version': version}),
    state('m.room.power_levels', levels),
    for (final user in joined)
      state('m.room.member', {'membership': 'join'}, user),
  ]);
}

ChatSummary row(String id, int ts, {int unread = 0}) => ChatSummary(
  roomId: id,
  title: id,
  lastTs: DateTime.fromMillisecondsSinceEpoch(ts),
  unread: unread,
  isGroup: true,
  isEncrypted: true,
);

void main() {
  groupState();
  powerLevels();
  feed();
  previews();
}

void groupState() {
  test('the creator is an admin for good from room version 12 on', () {
    final state = group();
    expect(state.isAdmin(ada), isTrue);
    expect(state.isLastAdmin(ada), isTrue);
    expect(
      () => state.withAdmin(const {}, ada, admin: false),
      throwsA(isA<CreatorStaysAdmin>()),
    );
    // The server refuses a list with the creator in it.
    expect(state.withAdmin(const {}, ada, admin: true), isEmpty);
  });

  test('changes one level and nothing else', () {
    final levels = {
      'invite': 100,
      'users': {cem: 50},
    };
    expect(group().withAdmin(levels, bea, admin: true), {
      'invite': 100,
      'users': {cem: 50, bea: 100},
    });
  });

  test('the last admin cannot be demoted, one of two can', () {
    final one = {
      'users': {bea: 100},
    };
    final two = {
      'users': {ada: 100, bea: 100},
    };
    final state = group(version: '11', levels: two);
    expect(
      () => state.withAdmin(one, bea, admin: false),
      throwsA(isA<LastAdmin>()),
    );
    expect(state.withAdmin(two, bea, admin: false)['users'], {
      ada: 100,
      bea: 0,
    });
    // An admin who has left doesn't count.
    expect(
      () =>
          group(version: '11', joined: [bea]).withAdmin(two, bea, admin: false),
      throwsA(isA<LastAdmin>()),
    );
  });
}

void powerLevels() {
  test('a concurrent change of the power levels is not lost', () async {
    final start = {'users': <String, Object?>{}};
    final theirs = {
      'users': {cem: 100},
    };
    // As the server has them. It takes both as made at once, and keeps one.
    final changes = <PowerLevelsChange>[
      (id: 'start', before: const {}, after: start),
    ];
    await editPowerLevels(
      id: 'start',
      levels: start,
      edit: (levels) => group().withAdmin(levels, bea, admin: true),
      write: (levels) async {
        if (changes.length == 1) {
          changes.add((id: 'theirs', before: start, after: theirs));
          changes.add((id: 'ours', before: start, after: levels));
        } else {
          final before = changes.last.after;
          changes.add((id: 'merged', before: before, after: levels));
        }
        return changes.last.id;
      },
      changesSince: (id) async => changes
          .skip(changes.indexWhere((change) => change.id == id) + 1)
          .toList(),
    );
    expect(changes.last.after['users'], {bea: 100, cem: 100});
  });
}

void feed() {
  test('a storm of changes makes the list once, from what changed', () {
    fakeAsync((async) {
      final rows = {for (var i = 0; i < 50; i++) '!$i': row('!$i', i)};
      var made = 0;
      final feed = ChatListFeed(
        roomIds: () => rows.keys,
        summarize: (id) async {
          made++;
          return rows[id];
        },
      )..allChanged();
      final lists = <List<ChatSummary>>[];
      feed.stream.listen(lists.add);
      async.elapse(const Duration(seconds: 1));
      expect(lists.single.first.roomId, '!49');
      expect(made, 50);

      made = 0;
      rows['!3'] = row('!3', 100, unread: 1);
      for (var i = 0; i < 1000; i++) {
        feed.changed(['!3']);
      }
      async.elapse(const Duration(seconds: 1));
      expect(made, 1);
      expect(lists, hasLength(2));
      expect(lists.last.first.roomId, '!3');

      feed.changed(['!3']);
      async.elapse(const Duration(seconds: 1));
      expect(lists, hasLength(2), reason: 'nothing is different');

      rows.remove('!3');
      feed.changed(['!3']);
      async.elapse(const Duration(seconds: 1));
      List<ChatSummary>? late;
      feed.stream.listen((list) => late = list);
      async.flushMicrotasks();
      expect(late, hasLength(49), reason: 'a new listener gets the list');
      feed.close();
    });
  });
}

void previews() {
  test('a preview names the kind and never shows ciphertext', () async {
    final client = matrix.Client(
      'preview',
      database: await matrix.MatrixSdkDatabase.init(
        'preview',
        database: await databaseFactoryFfi.openDatabase(inMemoryDatabasePath),
      ),
    );
    addTearDown(client.dispose);
    final room = matrix.Room(id: const matrix.RoomId('!r'), client: client);
    ({PreviewKind kind, String text}) preview(
      Map<String, Object?> content, [
      String type = 'm.room.message',
    ]) => previewOf(
      matrix.Event(
        room: room,
        type: type,
        content: content,
        eventId: const matrix.EventId(r'$e'),
        senderId: const matrix.UserId(ada),
        originServerTs: DateTime(2026),
      ),
    );

    expect(previewOf(null), (kind: PreviewKind.none, text: ''));
    expect(
      preview({
        'algorithm': 'm.megolm.v1.aes-sha2',
        'ciphertext': 'AwgA',
      }, 'm.room.encrypted'),
      (kind: PreviewKind.undecryptable, text: "Waiting for this message's key"),
    );
    expect(preview({'msgtype': 'm.text', 'body': 'Hello'}), (
      kind: PreviewKind.text,
      text: 'Hello',
    ));
    expect(
      preview({
        'msgtype': 'm.text',
        'body': '* Hello',
        'm.new_content': {'msgtype': 'm.text', 'body': 'Bye'},
        'm.relates_to': {'rel_type': 'm.replace', 'event_id': r'$x'},
      }).text,
      'Bye',
    );
    expect(
      preview({'msgtype': 'm.image', 'body': 'IMG_1.jpg'}).kind,
      PreviewKind.photo,
    );
    expect(
      preview({'msgtype': 'm.file', 'body': 'a.pdf'}).kind,
      PreviewKind.file,
    );
  });
}
