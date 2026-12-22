// Against a real server; start with tool/integration_test.sh.
// Longer than usual: the server may hold a sync for 30 seconds.
@Timeout(Duration(minutes: 3))
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:integration_test/integration_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:novrin_talk/core/group_state.dart';
import 'package:novrin_talk/core/rooms.dart';

import 'support/harness.dart';

const megolm = 'm.megolm.v1.aes-sha2';

class Person {
  Person(this.user) : rooms = TalkRooms(user.client) {
    addTearDown(rooms.dispose);
    addTearDown(rooms.chatList().listen((list) => chats = list).cancel);
  }

  final TestUser user;
  final TalkRooms rooms;
  List<ChatSummary> chats = const [];

  matrix.Client get raw => user.client.raw;
  String get id => raw.userID!;

  matrix.Room? room(String id) => raw.getRoomById(matrix.RoomId(id));
  ChatSummary? chat(String id) =>
      chats.where((chat) => chat.roomId == id).firstOrNull;

  Future<void> joined(String id) => waitFor(
    () => room(id)?.membership == matrix.Membership.join,
    what: '${user.name} to join',
  );

  Future<Map<String, Object?>> state(String id, String type) =>
      raw.getRoomStateWithKey(matrix.RoomId(id), type, '');

  Future<void> say(String id, String text) =>
      rooms.encryptedRoom(id).sendTextEvent(text);
}

Future<List<Person>> people(int count) async => [
  for (final user in await createUsers(count)) Person(user),
];

/// Notes the path of each request.
class Recorder extends http.BaseClient {
  Recorder(this.inner, this.paths);

  final http.Client inner;
  final List<String> paths;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    paths.add(request.url.path);
    return inner.send(request);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test('chats and groups are encrypted and joined on their own; admins and '
      'kicks work', () async {
    final [a, b, c] = await people(3);
    final direct = await a.rooms.startDirectChat(b.id);
    final group = await a.rooms.createGroup(
      name: 'Family',
      topic: 'Us',
      invite: [b.id, c.id],
    );
    for (final id in [direct, group]) {
      expect(a.room(id)!.encrypted, isTrue);
      await b.joined(id);
      expect((await b.state(id, 'm.room.encryption'))['algorithm'], megolm);
      expect(
        (await b.state(id, 'm.room.history_visibility'))['history_visibility'],
        'invited',
      );
      expect(
        (await b.state(id, 'm.room.guest_access'))['guest_access'],
        'forbidden',
      );
      // From the first moment on, not enabled afterwards.
      final first = await a.raw.getRoomEvents(
        matrix.RoomId(id),
        matrix.Direction.f,
        limit: 50,
      );
      final types = first.chunk.map((event) => event.type).toList();
      final firstInvite = first.chunk.indexWhere(
        (event) => event.content['membership'] == 'invite',
      );
      expect(types.indexOf('m.room.encryption'), isNonNegative);
      expect(types.indexOf('m.room.encryption'), lessThan(firstInvite));
    }
    await c.joined(group);

    await waitFor(
      () =>
          (a.raw.directChats[b.id]?.contains(direct) ?? false) &&
          (b.raw.directChats[a.id]?.contains(direct) ?? false),
      what: 'm.direct on both sides',
    );
    await waitFor(
      () =>
          a.chat(direct)?.title == b.user.name &&
          a.chat(group)?.isGroup == true,
      what: 'both chats in the list',
    );
    expect(a.chat(direct)!.isGroup, isFalse);
    expect(a.chat(group)!.title, 'Family');
    await expectLater(a.rooms.invite(direct, c.id), throwsA(isA<NotAGroup>()));

    await a.rooms.setAdmin(group, b.id, true);
    final levels = await a.state(group, 'm.room.power_levels');
    expect((levels['users']! as Map)[b.id], 100);
    await expectLater(
      c.rooms.setAdmin(group, c.id, true),
      throwsA(isA<NotAllowed>()),
    );
    final members = await a.rooms.members(group).first;
    expect(
      {for (final member in members) member.userId: member.isAdmin},
      {a.id: true, b.id: true, c.id: false},
    );

    await a.rooms.kick(group, c.id);
    await waitFor(() => c.room(group) == null, what: 'C to be removed');
    await waitFor(() => c.chat(group) == null, what: 'the row to go');
  });

  test(
    'simultaneous calls make one direct chat, which stays the one',
    () async {
      final [a, b] = await people(2);
      final ids = await Future.wait([
        a.rooms.startDirectChat(b.id),
        a.rooms.startDirectChat(b.id),
        a.rooms.startDirectChat(b.id),
      ]);
      expect(ids.toSet(), hasLength(1));
      final id = ids.first;
      expect(a.raw.rooms, hasLength(1));

      await b.joined(id);
      expect(await b.rooms.startDirectChat(a.id), id);

      await b.rooms.leaveGroup(id);
      expect(b.raw.directChats[a.id], isNull);
      await waitFor(
        () => a.room(id)!.summary.mJoinedMemberCount == 1,
        what: 'A to see that B left',
      );
      expect(await a.rooms.startDirectChat(b.id), id);
      await b.joined(id);

      await expectLater(
        a.rooms.startDirectChat('@nobody${b.user.name}:localhost'),
        throwsA(isA<UserNotFound>()),
      );
      expect(a.raw.rooms, hasLength(1));
    },
  );

  test('an invitation to an unencrypted room is not accepted', () async {
    final [a, b] = await people(2);
    final id = await a.raw.createRoom(
      name: 'Open',
      preset: matrix.CreateRoomPreset.privateChat,
      invite: [matrix.UserId(b.id)],
      isDirect: true,
    );
    await waitFor(
      () => b.chat(id)?.pendingInvite == PendingInvite.notEncrypted,
      what: 'the invitation to be reported',
    );
    // Something else in between, for which the invitations are looked at.
    final other = await a.rooms.startDirectChat(b.id);
    await b.joined(other);
    expect(b.room(id)!.membership, matrix.Membership.invite);
    await expectLater(
      b.rooms.acceptInvite(id),
      throwsA(isA<RoomNotEncrypted>()),
    );

    // Nor is anything sent there by whoever is in it.
    await a.joined(id);
    expect(() => a.rooms.encryptedRoom(id), throwsA(isA<RoomNotEncrypted>()));
    await expectLater(
      a.rooms.invite(id, b.id),
      throwsA(anyOf(isA<RoomNotEncrypted>(), isA<NotAGroup>())),
    );

    await b.rooms.declineInvite(id);
    await waitFor(() => b.chat(id) == null, what: 'the row to go');
  });

  test('nothing readable is sent to a room that is not encrypted', () async {
    final [a, b] = await people(2);
    final open = await a.raw.createRoom(
      name: 'Open',
      preset: matrix.CreateRoomPreset.privateChat,
    );
    await a.joined(open);
    final room = a.room(open)!;
    final created = await room.setName('Open house');

    final requests = <String>[];
    a.raw.httpClient = Recorder(a.raw.httpClient, requests);
    final file = matrix.MatrixFile(bytes: Uint8List(9), name: 'secret.txt');
    for (final MapEntry(key: what, value: send) in {
      'text': () => room.sendTextEvent('secret'),
      'text, not displayed': () =>
          room.sendTextEvent('secret', displayPendingEvent: false),
      'edit': () => room.sendTextEvent('secret', editEventId: created),
      'reaction': () => room.sendReaction(created, 'secret'),
      'file': () => room.sendFileEvent(file),
      'reason': () => room.redactEvent(created, reason: 'secret'),
      'reason, with edits': () =>
          a.raw.redactEventWithRelTypes(open, created, 'txn', reason: 'secret'),
      'request': () => a.raw.sendMessage(open, 'm.room.message', 'txn1', {
        'msgtype': 'm.text',
        'body': 'secret',
      }),
      'readable content called encrypted': () => a.raw.sendMessage(
        open,
        'm.room.encrypted',
        'txn2',
        {'body': 'secret'},
      ),
      'unknown room': () => a.raw.sendMessage(
        const matrix.RoomId('!unknown'),
        'm.room.message',
        'txn3',
        {'body': 'secret'},
      ),
    }.entries) {
      final watch = Stopwatch()..start();
      await expectLater(send(), throwsA(isA<RoomNotEncrypted>()), reason: what);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)), reason: what);
    }
    expect(requests.where((path) => path.contains('/upload')), isEmpty);

    // What holds no message is as before.
    await room.setTyping(false);
    final renamed = await room.setName('Still open');
    await a.raw.redactEvent(open, renamed, 'txn4');
    final events = await a.raw.getRoomEvents(
      open,
      matrix.Direction.b,
      limit: 50,
    );
    expect(jsonEncode(events.toJson()), isNot(contains('secret')));

    // In an encrypted one, only what is encrypted is sent.
    final id = await a.rooms.startDirectChat(b.id);
    await b.joined(id);
    final chat = a.rooms.encryptedRoom(id);
    final said = await chat.sendTextEvent('secret');
    await chat.sendReaction(matrix.EventId(said!), 'x');
    await chat.sendFileEvent(file);
    await expectLater(
      a.raw.sendMessage(chat.id, 'm.room.message', 'txn5', {'body': 'secret'}),
      throwsA(isA<RoomNotEncrypted>()),
    );
    await waitFor(
      () => b.chat(id)?.lastMessageKind == PreviewKind.file,
      what: 'the encrypted file',
    );
  });

  test('a group always keeps an admin', () async {
    final [a, b] = await people(2);
    final id = await a.rooms.createGroup(name: 'Family', invite: [b.id]);
    await b.joined(id);
    await expectLater(a.rooms.leaveGroup(id), throwsA(isA<LastAdmin>()));
    await expectLater(
      a.rooms.setAdmin(id, a.id, false),
      throwsA(isA<CreatorStaysAdmin>()),
    );
    expect(a.room(id)!.membership, matrix.Membership.join);

    await a.rooms.setAdmin(id, b.id, true);
    await a.rooms.leaveGroup(id);
    await waitFor(() => a.chat(id) == null, what: 'the row to go');
    // The creator has power for good, also after coming back.
    await b.rooms.invite(id, a.id);
    await a.joined(id);
    final back = await b.rooms.members(id).first;
    expect(back.singleWhere((member) => member.userId == a.id).isAdmin, isTrue);
    await a.rooms.leaveGroup(id);
    await expectLater(
      b.rooms.setAdmin(id, b.id, false),
      throwsA(isA<LastAdmin>()),
    );
    // Nobody is left behind now.
    await b.rooms.leaveGroup(id);
    expect(b.room(id), isNull);
  });

  test(
    'leaving a group nobody has joined takes its invitations back',
    () async {
      final [a] = await people(1);
      // Without the app's code, so nothing accepts the invitation.
      final [guest] = await createUsers(1);
      final id = await a.rooms.createGroup(
        name: 'Family',
        invite: [guest.client.userId!],
      );
      matrix.Room? invitation() =>
          guest.client.raw.getRoomById(matrix.RoomId(id));
      await waitFor(() => invitation() != null, what: 'the invitation');
      await a.rooms.leaveGroup(id);
      await waitFor(() => invitation() == null, what: 'it to be taken back');
    },
  );

  test('the last two admins cannot both leave at once', () async {
    final [a, b, c] = await people(3);
    for (var round = 0; round < 3; round++) {
      final id = await a.rooms.createGroup(
        name: 'Family',
        invite: [b.id, c.id],
      );
      await b.joined(id);
      await c.joined(id);
      await a.rooms.setAdmin(id, b.id, true);
      // The creator demoting or leaving, and the other admin leaving.
      Future<Object?> outcome(Future<void> leaving) =>
          leaving.then<Object?>((_) => null, onError: (Object e) => e);
      final outcomes = await Future.wait([
        outcome(a.rooms.leaveGroup(id)),
        outcome(
          round.isEven
              ? b.rooms.leaveGroup(id)
              : b.rooms.setAdmin(id, b.id, false),
        ),
      ]);
      expect(
        outcomes.nonNulls,
        everyElement(anyOf(isA<AdminsChangedMeanwhile>(), isA<LastAdmin>())),
      );
      final state = await c.raw.getRoomState(matrix.RoomId(id));
      final group = GroupState(state);
      expect(group.joined.where(group.isAdmin), isNotEmpty);
    }
  });

  test('someone who joins later reads what was sent since the invitation, '
      'and nothing older', () async {
    final [a, b] = await people(2);
    final [late] = await createUsers(1);
    final id = await a.rooms.createGroup(name: 'Family', invite: [b.id]);
    await b.joined(id);
    await a.say(id, 'before');
    await waitFor(
      () => b.chat(id)?.lastMessagePreview == 'before',
      what: 'the first message',
    );
    final before = a.room(id)!.lastEvent!.eventId;

    await a.rooms.invite(id, late.client.userId!);
    await a.say(id, 'between');
    // Now their phone is on.
    final c = Person(late);
    await c.joined(id);
    await a.say(id, 'after');
    await waitFor(
      () => c.chat(id)?.lastMessagePreview == 'after',
      what: 'the last message',
    );
    final timeline = await c.room(id)!.getTimeline();
    while (timeline.canRequestHistory) {
      await timeline.requestHistory();
    }
    final bodies = timeline.events.map((event) => event.body).toList();
    expect(bodies, containsAll(['after', 'between']));
    expect(bodies, isNot(contains('before')));
    // Not even its ciphertext.
    expect(
      timeline.events.map((event) => event.eventId as String),
      isNot(contains(before as String)),
    );
    await expectLater(
      c.raw.getOneRoomEvent(matrix.RoomId(id), before),
      throwsA(isA<matrix.MatrixException>()),
    );
  });

  test('chats created from both sides at once end up as one', () async {
    final [a, b] = await people(2);
    await Future.wait([
      a.rooms.startDirectChat(b.id),
      b.rooms.startDirectChat(a.id),
    ]);
    await waitFor(
      () => [a, b].every(
        (person) =>
            person.raw.rooms.length == a.raw.rooms.length &&
            person.raw.rooms.every(
              (room) =>
                  room.membership == matrix.Membership.join &&
                  room.summary.mJoinedMemberCount == 2,
            ),
      ),
      what: 'both to be in the same rooms',
    );
    expect(
      await a.rooms.startDirectChat(b.id),
      await b.rooms.startDirectChat(a.id),
    );
  });

  test('two admins changing roles at once lose nothing', () async {
    final [a, b, c, d] = await people(4);
    final id = await a.rooms.createGroup(
      name: 'Family',
      invite: [b.id, c.id, d.id],
    );
    for (final person in [b, c, d]) {
      await person.joined(id);
    }
    await a.rooms.setAdmin(id, b.id, true);
    // Only the creator can demote, so B always promotes.
    for (final (first, second) in [(c, d), (d, c), (c, d)]) {
      await Future.wait([
        a.rooms.setAdmin(id, first.id, true),
        b.rooms.setAdmin(id, second.id, true),
      ]);
      Future<Object?> users() async =>
          (await a.state(id, 'm.room.power_levels'))['users'];
      expect(await users(), {b.id: 100, c.id: 100, d.id: 100});
      await a.rooms.setAdmin(id, second.id, false);
      await Future.wait([
        a.rooms.setAdmin(id, first.id, false),
        b.rooms.setAdmin(id, second.id, true),
      ]);
      expect(await users(), {b.id: 100, first.id: 0, second.id: 100});
      await a.rooms.setAdmin(id, second.id, false);
    }
  });

  test('the list is sorted, counts unread messages and shows no more than '
      'the preview', () async {
    final [a, b] = await people(2);
    final group = await a.rooms.createGroup(name: 'Family', invite: [b.id]);
    final direct = await a.rooms.startDirectChat(b.id);
    await b.joined(group);
    await b.joined(direct);

    await a.say(direct, 'one');
    await a.say(direct, 'two');
    await waitFor(
      () =>
          b.chat(direct)?.lastMessagePreview == 'two' &&
          b.chat(direct)?.unread == 2,
      what: 'two unread messages',
    );
    expect(b.chats.first.roomId, direct);
    expect(b.chat(direct)!.lastMessageKind, PreviewKind.text);

    await a.say(group, 'three');
    await waitFor(
      () => b.chats.first.roomId == group && b.chat(group)!.unread == 1,
      what: 'the group to move to the top',
    );

    final room = b.room(direct)!;
    await room.setReadMarker(
      room.lastEvent!.eventId,
      mRead: room.lastEvent!.eventId,
    );
    await waitFor(() => b.chat(direct)!.unread == 0, what: 'read messages');

    await a.room(group)!.setName('Everyone');
    await waitFor(
      () => b.chat(group)!.title == 'Everyone',
      what: 'the new name',
    );

    final said = await a.rooms.encryptedRoom(direct).sendTextEvent('four');
    await waitFor(
      () =>
          b.chats.first.roomId == direct &&
          b.chat(direct)!.lastMessagePreview == 'four',
      what: 'the other chat to move back up',
    );
    await a.room(direct)!.redactEvent(matrix.EventId(said!));
    await waitFor(
      () => b.chat(direct)!.lastMessageKind == PreviewKind.deleted,
      what: 'the deletion',
    );
  });

  test('a message whose key comes later appears in the list then', () async {
    final [a, b] = await people(2);
    final id = await a.rooms.startDirectChat(b.id);
    await b.joined(id);
    await a.room(id)!.requestParticipants();
    await a.raw.updateUserDeviceKeys(additionalUsers: {matrix.UserId(b.id)});
    // Blocked devices don't get the key.
    for (final device in a.raw.userDeviceKeys[b.id]!.deviceKeys.values) {
      await device.setBlocked(true);
    }
    await a.say(id, 'late');
    await waitFor(
      () => b.chat(id)?.lastMessageKind == PreviewKind.undecryptable,
      what: 'the message without its key',
    );
    expect(b.chat(id)!.lastMessagePreview, isNot(contains('late')));

    final roomId = matrix.RoomId(id);
    final content = b.room(id)!.lastEvent!.content;
    final sessionId = content['session_id']! as String;
    final session = (await a.raw.encryption!.keyManager.loadInboundGroupSession(
      roomId,
      sessionId,
    ))!;
    await b.raw.encryption!.keyManager.setInboundGroupSession(
      roomId,
      sessionId,
      content['sender_key']! as String,
      {
        'algorithm': megolm,
        'room_id': id,
        'session_id': sessionId,
        'session_key': session.inboundGroupSession!.exportAtFirstKnownIndex(),
      },
      forwarded: true,
    );
    await waitFor(
      () => b.chat(id)?.lastMessagePreview == 'late',
      what: 'the message in the list',
    );
  });

  test(
    'finds people by exact username, and by name once they share a chat',
    () async {
      final [a, b] = await people(2);
      final found = await a.rooms.searchUsers('@${b.user.name}');
      expect(found.single.userId, b.id);
      expect(await a.rooms.searchUsers(a.user.name), isEmpty);
      final prefix = b.user.name.substring(0, b.user.name.length - 1);
      await b.joined(await a.rooms.startDirectChat(b.id));
      await waitFor(
        () async =>
            (await a.rooms.searchUsers(prefix))
                .any((user) => user.userId == b.id),
        what: 'the directory to know B',
      );
    },
  );
}
