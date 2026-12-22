import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as matrix;

import 'chat_list.dart';
import 'group_state.dart';
import 'talk_client.dart';
import 'talk_room_error.dart';

export 'chat_list.dart' show ChatSummary, PendingInvite, PreviewKind;
export 'talk_room_error.dart';

/// Someone found by [TalkRooms.searchUsers].
typedef FoundUser = ({String userId, String displayName, Uri? avatarUrl});

/// Someone in a chat, or invited to it.
typedef ChatMember = ({
  String userId,
  String displayName,
  Uri? avatarUrl,
  bool isAdmin,

  /// Created the group, and so is an admin of it for good.
  bool isCreator,

  /// False while the invitation has not been accepted.
  bool joined,
});

/// The chats of the signed-in user. Create one per [TalkClient], and [dispose]
/// it before the client.
///
/// Every room is created encrypted, closed to guests and to other servers.
/// Members can read what was sent since they were invited, not since they
/// joined: a phone that is off accepts its invitation later, and what is
/// written until then is meant for it too. Nothing older can be read.
///
/// The server can read the names, topics and pictures of groups, who is in
/// them and who writes when. Matrix encrypts messages only.
///
/// Methods throw a [TalkRoomError]. Those that change something run one after
/// the other.
class TalkRooms {
  TalkRooms(this._client) {
    _subscriptions = [
      _client.onSync.listen(_onSync),
      _client.onSessionState.listen((_) => _onSync(null)),
    ];
    _onSync(null);
  }

  static const _algorithm = matrix.AlgorithmTypes.megolmV1AesSha2;

  /// In the content of `m.room.create`: whom a chat between two people was
  /// created for. Unlike `m.direct`, which is written afterwards and by each
  /// side for itself, it can't be missing.
  static const _directKey = 'com.bjtm.novrin.talk.direct';

  static const _syncTimeout = Duration(seconds: 40);

  final TalkClient _client;
  matrix.Client get _raw => _client.raw;
  late final List<StreamSubscription<void>> _subscriptions;

  late final _feed = ChatListFeed(
    roomIds: () => _raw.rooms.map((room) => room.id),
    summarize: _summarize,
  );

  /// Invitations that are being accepted or were refused by the server.
  final _joining = <String>{};
  final _joinFailed = <String>{};
  final _inviteSeen = <String, DateTime>{};

  Future<void> _lastCall = Future.value();
  var _recordingDirect = false;
  var _disposed = false;

  void dispose() {
    _disposed = true;
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _feed.close();
  }

  /// The chats, the one with the latest message first. Includes invitations
  /// that need a decision ([ChatSummary.pendingInvite]). Emits the current
  /// list when listened to and a new one when something in it changed.
  Stream<List<ChatSummary>> chatList() => _feed.stream;

  /// Returns the chat with [userId], and creates it if there is none.
  ///
  /// It is the same room for as long as this user stays in it: also while the
  /// other person has not accepted yet, and after they left, in which case
  /// they are invited again. That keeps the conversation in one place.
  Future<String> startDirectChat(String userId) async {
    final partner = _localUser(userId);
    // Opening a chat must work without a connection.
    final open = _directChatWith(partner);
    if (open != null && open.rank < _Partner.left) return open.room.id;
    return _exclusive(() async {
      final existing = _directChatWith(partner);
      if (existing != null && existing.rank < _Partner.left) {
        return existing.room.id;
      }
      for (final room in _raw.rooms.toList()) {
        if (room.membership == matrix.Membership.invite &&
            _inviteProblem(room) == null &&
            _directPartner(room) == partner) {
          await _join(room);
          return room.id;
        }
      }
      if (existing != null) {
        try {
          await _inviteTo(existing.room, partner);
          return existing.room.id;
        } on matrix.MatrixException catch (e) {
          if (e.errcode != 'M_FORBIDDEN') rethrow;
        }
      }
      await _requireUser(partner);
      final id = await _createRoom(
        preset: matrix.CreateRoomPreset.trustedPrivateChat,
        invite: {partner},
        directWith: partner,
      );
      await _recordDirectChats();
      return id;
    });
  }

  /// Creates a group with this user as its admin and invites [invite].
  /// The server can read [name], [topic] and [avatar].
  Future<String> createGroup({
    required String name,
    List<String> invite = const [],
    Uint8List? avatar,
    String? topic,
  }) async {
    if (name.trim().isEmpty) throw ArgumentError.value(name, 'name');
    final users = invite.map(_localUser).toSet();
    return _exclusive(() async {
      for (final user in users) {
        await _requireUser(user);
      }
      return _createRoom(
        preset: matrix.CreateRoomPreset.privateChat,
        invite: users,
        name: name.trim(),
        topic: topic,
        avatar: avatar == null
            ? null
            : await _raw.uploadContent(avatar, filename: 'avatar'),
      );
    });
  }

  /// Invites [userId] to a group. Only admins can.
  Future<void> invite(String roomId, String userId) async {
    final user = _localUser(userId);
    return _exclusive(() async {
      final room = _group(roomId);
      await _requireUser(user);
      await _inviteTo(room, user);
    });
  }

  /// Removes [userId] from a group, or takes back their invitation. Only
  /// admins can, and only its creator can remove another admin.
  Future<void> kick(String roomId, String userId) => _exclusive(() async {
    final room = _group(roomId);
    if (userId == _raw.userID) return _leave(room);
    await _removeFrom(room, matrix.UserId(userId));
  });

  /// Makes [userId] an admin of a group (power level 100) or not (0). Only its
  /// creator can take that from another admin.
  ///
  /// Throws [LastAdmin] if no member would be an admin any more, and
  /// [CreatorStaysAdmin] for the creator.
  Future<void> setAdmin(String roomId, String userId, bool admin) =>
      _exclusive(() async {
        final room = _group(roomId);
        if (!admin) await _markLeavingAdmin(room.id, userId);
        try {
          final state = await _fetchState(room.id);
          await editPowerLevels(
            id: state.powerLevelsId,
            levels: state.powerLevels,
            edit: (levels) => state.withAdmin(levels, userId, admin: admin),
            write: (levels) => _raw.setRoomStateWithKey(
              room.id,
              matrix.EventTypes.RoomPowerLevels,
              '',
              levels,
            ),
            changesSince: (id) => _powerLevelsSince(room.id, id),
          );
        } finally {
          if (!admin) await _unmarkLeavingAdmin(room.id);
        }
      });

  /// Leaves a group or a chat with one person.
  ///
  /// The last admin can't leave the other members behind and gets [LastAdmin].
  /// If nobody else has joined, open invitations are taken back instead, as
  /// they would lead to a group without anyone to manage it. Of the last two
  /// admins, leaving in the same moment, one or both get
  /// [AdminsChangedMeanwhile] and can try again.
  ///
  /// Whoever created the group can leave like any other admin. The group goes
  /// on with the admins it has, and they are an admin again if invited back.
  Future<void> leaveGroup(String roomId) =>
      _exclusive(() => _leave(_joinedRoom(roomId)));

  /// The members, by name, then the invited ones. Emits the current list when
  /// listened to, and an empty one when this user is no longer in the chat.
  Stream<List<ChatMember>> members(String roomId) => Stream.multi((listener) {
    List<ChatMember>? last;
    Future<void> update() async {
      try {
        final now = await _members(roomId);
        if (!listEquals(now, last)) listener.add(last = now);
      } catch (e, s) {
        listener.addError(e, s);
      }
    }

    var updates = update();
    final syncs = _client.onSync.listen((sync) {
      final rooms = sync.rooms;
      if ((rooms?.join?.containsKey(roomId) ?? false) ||
          (rooms?.leave?.containsKey(roomId) ?? false)) {
        updates = updates.then((_) => update());
      }
    }, onDone: listener.close);
    listener.onCancel = syncs.cancel;
  });

  /// People whose username or name starts with [query], without this user.
  ///
  /// The server's directory only knows those who share a room with this user,
  /// unless it is set to `search_all_users`. An exact username is always found.
  Future<List<FoundUser>> searchUsers(String query) => _mapErrors(() async {
    final term = query.trim();
    if (term.isEmpty) return const [];
    final found = <String, FoundUser>{};
    void add(String id, String? name, Uri? avatar) {
      if (id == _raw.userID || !_isLocal(id)) return;
      final user = matrix.UserId(id);
      found[id] ??= (
        userId: id,
        displayName: name ?? user.localpart,
        avatarUrl: avatar,
      );
    }

    final exact = matrix.UserId.tryParse(
      term.startsWith('@') && term.contains(':')
          ? term
          : '@${term.replaceFirst('@', '').toLowerCase()}:$_serverName',
    );
    if (exact != null && _isLocal(exact)) {
      try {
        final profile = await _raw.getUserProfile(exact);
        add(exact, profile.displayname, profile.avatarUrl);
      } on matrix.MatrixException catch (e) {
        if (!_noSuchUser(e)) rethrow;
      }
    }
    final directory = await _raw.searchUserDirectory(term, limit: 30);
    for (final user in directory.results) {
      add(user.userId, user.displayName, user.avatarUrl);
    }
    return found.values.toList();
  });

  /// Accepts an invitation from [chatList]. Throws [RoomNotEncrypted] if
  /// others could read along there.
  Future<void> acceptInvite(String roomId) =>
      _exclusive(() => _join(_invitation(roomId)));

  Future<void> declineInvite(String roomId) => _exclusive(() async {
    _invitation(roomId);
    await _raw.leaveRoom(matrix.RoomId(roomId));
    await _untilSynced(() => _raw.getRoomById(matrix.RoomId(roomId)) == null);
  });

  /// The room to send something to. Everything that sends must take the room
  /// from here: in a room without encryption the SDK sends readable text.
  ///
  /// Throws [RoomNotEncrypted] or [NotInRoom].
  matrix.Room encryptedRoom(String roomId) {
    final room = _joinedRoom(roomId);
    if (!_isEncrypted(room)) throw const RoomNotEncrypted();
    return room;
  }

  // Rooms

  /// The only place that creates a room.
  Future<String> _createRoom({
    required matrix.CreateRoomPreset preset,
    required Set<matrix.UserId> invite,
    matrix.UserId? directWith,
    String? name,
    String? topic,
    Uri? avatar,
  }) async {
    matrix.StateEvent state(String type, Map<String, Object?> content) =>
        matrix.StateEvent(type: type, stateKey: '', content: content);

    final id = await _raw.createRoom(
      preset: preset,
      visibility: matrix.Visibility.private,
      invite: invite.where((user) => user != _raw.userID).toList(),
      isDirect: directWith != null,
      name: name,
      topic: topic,
      creationContent: {'m.federate': false, _directKey: ?directWith},
      // The presets of the server let every member invite others.
      powerLevelContentOverride: {'invite': GroupState.adminLevel},
      initialState: [
        state(matrix.EventTypes.Encryption, {'algorithm': _algorithm}),
        state(matrix.EventTypes.HistoryVisibility, {
          'history_visibility': matrix.HistoryVisibility.invited.text,
        }),
        // The presets let guests in.
        state(matrix.EventTypes.GuestAccess, {
          'guest_access': matrix.GuestAccess.forbidden.text,
        }),
        if (avatar != null)
          state(matrix.EventTypes.RoomAvatar, {'url': '$avatar'}),
      ],
    );
    await _untilSynced(() {
      final room = _raw.getRoomById(id);
      return room?.membership == matrix.Membership.join && _isEncrypted(room!);
    });
    return id;
  }

  Future<void> _inviteTo(matrix.Room room, matrix.UserId user) =>
      encryptedRoom(room.id)
          .invite(user, waitForSync: true)
          .timeout(_syncTimeout);

  Future<void> _removeFrom(matrix.Room room, matrix.UserId user) async {
    final there = await room.requestParticipants();
    if (!there.any((member) => member.id == user)) return;
    // Until the sync has it, messages would still be encrypted for them.
    final gone = _raw.onSync.stream
        .firstWhere((sync) {
          final update = sync.rooms?.join?[room.id];
          return [...?update?.timeline?.events, ...?update?.state].any(
            (event) =>
                event.type == matrix.EventTypes.RoomMember &&
                event.stateKey == user,
          );
        })
        .timeout(_syncTimeout);
    // Also if the request fails, and then nobody waits for it.
    gone.ignore();
    await _raw.kick(room.id, user);
    await gone;
  }

  Future<void> _leave(matrix.Room room) async {
    final me = _raw.userID!;
    var state = await _fetchState(room.id);
    if (state.isAdmin(me) && state.joined.any((user) => user != me)) {
      state.requireAdmin(state.adminsBesides(me));
      await _markLeavingAdmin(room.id, me);
      try {
        state = await _fetchState(room.id);
        state.requireAdmin(state.adminsBesides(me));
      } on TalkRoomError {
        await _unmarkLeavingAdmin(room.id);
        rethrow;
      }
    } else if (state.isAdmin(me)) {
      for (final user in state.invited) {
        await _removeFrom(room, matrix.UserId(user));
      }
    }
    await _raw.leaveRoom(room.id);
    await _untilSynced(() => _raw.getRoomById(room.id) == null);
    if (_raw.directChats.values.any((rooms) => rooms.contains(room.id))) {
      await _editDirectChats((chats) {
        for (final rooms in chats.values) {
          rooms.remove(room.id);
        }
      });
    }
  }

  matrix.Room _joinedRoom(String roomId) {
    final room = _raw.getRoomById(matrix.RoomId(roomId));
    if (room == null || room.membership != matrix.Membership.join) {
      throw const NotInRoom();
    }
    return room;
  }

  matrix.Room _group(String roomId) {
    final room = _joinedRoom(roomId);
    if (_directPartner(room) != null) throw const NotAGroup();
    return room;
  }

  static bool _isEncrypted(matrix.Room room) =>
      room.encryptionAlgorithm == _algorithm;

  Future<GroupState> _fetchState(matrix.RoomId id) async =>
      GroupState(await _raw.getRoomState(id), me: _raw.userID);

  /// See [GroupState.leavingAdminType].
  Future<void> _markLeavingAdmin(matrix.RoomId room, String? user) =>
      _raw.setRoomStateWithKey(
        room,
        GroupState.leavingAdminType,
        _raw.userID!,
        {'user': ?user},
      );

  Future<void> _unmarkLeavingAdmin(matrix.RoomId room) async {
    try {
      await _markLeavingAdmin(room, null);
    } on Exception catch (e, s) {
      // It is ignored after a minute.
      matrix.Logs().w('Unable to take back a mark', e, s);
    }
  }

  Future<List<PowerLevelsChange>> _powerLevelsSince(
    matrix.RoomId room,
    String? id,
  ) async {
    final latest = await _raw.getRoomEvents(
      room,
      matrix.Direction.b,
      limit: 20,
      filter: jsonEncode({
        'types': [matrix.EventTypes.RoomPowerLevels],
      }),
    );
    return [
      for (final event in latest.chunk.takeWhile(
        (event) => event.eventId != id,
      ))
        (
          id: event.eventId as String,
          before: switch (event.unsigned?['prev_content']) {
            final Map<String, Object?> before => before,
            _ => const <String, Object?>{},
          },
          after: event.content,
        ),
    ].reversed.toList();
  }

  Future<List<ChatMember>> _members(String roomId) async {
    final room = _raw.getRoomById(matrix.RoomId(roomId));
    if (room == null || room.membership != matrix.Membership.join) return [];
    final users = await room.requestParticipants(const [
      matrix.Membership.join,
      matrix.Membership.invite,
    ]);
    await room.postLoad();
    final state = GroupState([
      for (final type in const [
        matrix.EventTypes.RoomCreate,
        matrix.EventTypes.RoomPowerLevels,
      ])
        ?room.getState(type),
    ]);
    final members = [
      for (final user in users)
        (
          userId: user.id as String,
          displayName: user.displayName ?? user.id.localpart,
          avatarUrl: user.avatarUrl,
          isAdmin: state.isAdmin(user.id),
          isCreator: state.creators.contains(user.id),
          joined: user.membership == matrix.Membership.join,
        ),
    ];
    return members..sort((a, b) {
      if (a.joined != b.joined) return a.joined ? -1 : 1;
      final byName = a.displayName.toLowerCase().compareTo(
        b.displayName.toLowerCase(),
      );
      return byName != 0 ? byName : a.userId.compareTo(b.userId);
    });
  }

  // Users

  String get _serverName => matrix.UserId(_raw.userID!).domain!;

  bool _isLocal(String userId) =>
      matrix.UserId(userId).domain == _raw.userID?.domain;

  matrix.UserId _localUser(String userId) {
    final user = matrix.UserId.tryParse(userId.trim());
    if (user == null || !_isLocal(user) || user == _raw.userID) {
      throw const UserNotFound();
    }
    return user;
  }

  /// The server would create the room and invite someone who doesn't exist.
  Future<void> _requireUser(matrix.UserId user) async {
    try {
      await _raw.getUserProfile(user);
    } on matrix.MatrixException catch (e) {
      throw _noSuchUser(e) ? const UserNotFound() : e;
    }
  }

  /// Synapse answers M_UNKNOWN for a name that was never registered.
  static bool _noSuchUser(matrix.MatrixException e) =>
      const {'M_NOT_FOUND', 'M_UNKNOWN'}.contains(e.errcode);

  // Chats between two people

  /// The other person if [room] is a chat between two people. A room with more
  /// members never is one, whatever it claims, so nobody can listen unseen.
  matrix.UserId? _directPartner(matrix.Room room) {
    final me = _raw.userID;
    final create = room.getState(matrix.EventTypes.RoomCreate);
    final madeFor = create?.content[_directKey];
    final partner = madeFor is String && create!.senderId == me
        ? matrix.UserId.tryParse(madeFor)
        : madeFor == me && me != null
        ? create!.senderId
        : room.directChatMatrixID;
    if (partner == null || partner == me) return null;
    final members =
        (room.summary.mJoinedMemberCount ?? 0) +
        (room.summary.mInvitedMemberCount ?? 0);
    return members > 2 ? null : partner;
  }

  /// If there are several, because both sides created one at the same moment,
  /// the order of the room ids makes both sides choose the same one.
  ({matrix.Room room, int rank})? _directChatWith(matrix.UserId partner) {
    ({matrix.Room room, int rank})? best;
    for (final room in _raw.rooms) {
      if (room.membership != matrix.Membership.join ||
          !_isEncrypted(room) ||
          _directPartner(room) != partner) {
        continue;
      }
      // Members that are not loaded are in the summary all the same.
      final rank = (room.summary.mJoinedMemberCount ?? 0) > 1
          ? _Partner.joined
          : (room.summary.mInvitedMemberCount ?? 0) > 0
          ? _Partner.invited
          : _Partner.left;
      if (best == null ||
          rank < best.rank ||
          rank == best.rank && room.id.compareTo(best.room.id) < 0) {
        best = (room: room, rank: rank);
      }
    }
    return best;
  }

  /// Adds the chats this app created to `m.direct`, for other Matrix apps. An
  /// attempt that fails is made again after the next sync.
  Future<void> _recordDirectChats() async {
    final missing = <String, List<String>>{};
    for (final room in _raw.rooms) {
      if (room.membership != matrix.Membership.join) continue;
      final create = room.getState(matrix.EventTypes.RoomCreate);
      if (create?.content[_directKey] == null) continue;
      final partner = _directPartner(room);
      if (partner == null ||
          (_raw.directChats[partner]?.contains(room.id) ?? false)) {
        continue;
      }
      (missing[partner] ??= []).add(room.id);
    }
    if (missing.isEmpty) return;
    try {
      await _editDirectChats((chats) {
        for (final MapEntry(key: partner, value: rooms) in missing.entries) {
          chats[partner] = {...?chats[partner], ...rooms}.toList();
        }
      });
    } on Exception catch (e, s) {
      matrix.Logs().w('Unable to record direct chats', e, s);
    }
  }

  /// Based on what the server has, as another device may have changed it.
  Future<void> _editDirectChats(
    void Function(Map<String, List<String>> chats) edit,
  ) async {
    const type = 'm.direct';
    final me = _raw.userID!;
    var stored = const <String, Object?>{};
    try {
      stored = await _raw.getAccountData(me, type);
    } on matrix.MatrixException catch (e) {
      if (e.errcode != 'M_NOT_FOUND') rethrow;
    }
    final chats = {
      for (final MapEntry(:key, :value) in stored.entries)
        if (value is List) key: value.whereType<String>().toList(),
    };
    edit(chats);
    chats.removeWhere((_, rooms) => rooms.isEmpty);
    await _raw.setAccountData(me, type, chats);
    await _untilSynced(
      () => mapEquals(
        _raw.directChats.map((user, rooms) => MapEntry(user, rooms.join(' '))),
        chats.map((user, rooms) => MapEntry(user, rooms.join(' '))),
      ),
    );
  }

  // Invitations

  matrix.Room _invitation(String roomId) {
    final room = _raw.getRoomById(matrix.RoomId(roomId));
    if (room == null || room.membership != matrix.Membership.invite) {
      throw const InviteGone();
    }
    return room;
  }

  matrix.UserId? _inviter(matrix.Room room) =>
      room.getState(matrix.EventTypes.RoomMember, _raw.userID!)?.senderId;

  /// Null if the invitation may be accepted without asking.
  PendingInvite? _inviteProblem(matrix.Room room) {
    if (!_isEncrypted(room)) return PendingInvite.notEncrypted;
    final inviter = _inviter(room);
    if (inviter == null || !_isLocal(inviter)) return PendingInvite.otherServer;
    return _joinFailed.contains(room.id) ? PendingInvite.joinFailed : null;
  }

  Future<void> _join(matrix.Room room) async {
    if (room.membership != matrix.Membership.invite) return;
    // The invitation says this, and what follows doesn't.
    final partner = _directPartner(room);
    if (!_isEncrypted(room)) throw const RoomNotEncrypted();
    try {
      await _raw.joinRoomById(room.id);
    } on matrix.MatrixException catch (e) {
      if (e.errcode == 'M_LIMIT_EXCEEDED') rethrow;
      _joinFailed.add(room.id);
      throw const InviteGone();
    }
    await _untilSynced(
      () => _raw.getRoomById(room.id)?.membership == matrix.Membership.join,
    );
    if (partner != null &&
        !(_raw.directChats[partner]?.contains(room.id) ?? false)) {
      await _editDirectChats(
        (chats) => chats[partner] = {...?chats[partner], room.id}.toList(),
      );
    }
  }

  void _onSync(matrix.SyncUpdate? sync) {
    final rooms = sync?.rooms;
    // Which chats are direct is in the account data.
    if (sync == null ||
        (sync.accountData ?? []).any((data) => data.type == 'm.direct')) {
      _feed.allChanged();
    } else {
      _feed.changed([
        ...?rooms?.join?.keys,
        ...?rooms?.invite?.keys,
        ...?rooms?.leave?.keys,
      ]);
    }
    if (_client.sessionState != SessionState.signedIn) return;

    final invitations = {
      for (final room in _raw.rooms)
        if (room.membership == matrix.Membership.invite)
          room.id as String: room,
    };
    _joinFailed.retainAll(invitations.keys);
    _inviteSeen.removeWhere((id, _) => !invitations.containsKey(id));
    for (final MapEntry(key: id, value: room) in invitations.entries) {
      if (_inviteProblem(room) != null || !_joining.add(id)) continue;
      unawaited(
        // An attempt without a connection is repeated after the next sync.
        _exclusive(() => _join(room))
            .then((_) {}, onError: (_) {})
            .whenComplete(() {
              _joining.remove(id);
              if (!_disposed) _feed.changed([id]);
            }),
      );
    }
    if (!_recordingDirect) {
      _recordingDirect = true;
      unawaited(
        _exclusive(_recordDirectChats)
            .then((_) {}, onError: (_) {})
            .whenComplete(() => _recordingDirect = false),
      );
    }
  }

  // Chat list

  Future<ChatSummary?> _summarize(String roomId) async {
    final room = _raw.getRoomById(matrix.RoomId(roomId));
    if (room == null || room.isSpace) return null;
    final invited = room.membership == matrix.Membership.invite;
    if (!invited && room.membership != matrix.Membership.join) return null;
    final problem = invited ? _inviteProblem(room) : null;
    // It is a chat in a moment.
    if (invited && problem == null) return null;

    final partner = _directPartner(room);
    final other = partner ?? (invited ? _inviter(room) : null);
    // From the store only: the list must not wait for the network.
    final user = other == null
        ? null
        : await room.requestUser(
            other,
            ignoreErrors: true,
            requestState: false,
            requestProfile: false,
          );
    var otherName = user?.displayName ?? other?.localpart;
    if (partner != null && user?.displayName == null) {
      // The server drops the name of someone who left.
      final profile = await _raw.database.getUserProfile(partner);
      otherName = profile?.displayname ?? otherName;
    }
    final create = room.getState(matrix.EventTypes.RoomCreate);
    final last = invited ? null : room.lastEvent;
    final preview = previewOf(last);
    return ChatSummary(
      roomId: roomId,
      title: partner == null && room.name.isNotEmpty
          ? room.name
          : otherName ?? 'Group',
      avatarUrl: partner == null ? room.avatar : user?.avatarUrl,
      lastMessagePreview: preview.text,
      lastMessageKind: preview.kind,
      lastSenderId: last?.senderId,
      lastTs:
          last?.originServerTs ??
          // An invitation doesn't say when it was made.
          (invited
              ? _inviteSeen[roomId] ??= DateTime.now()
              : create is matrix.MatrixEvent
              ? create.originServerTs
              : DateTime.fromMillisecondsSinceEpoch(0)),
      unread: room.notificationCount,
      isGroup: partner == null,
      isEncrypted: _isEncrypted(room),
      pendingInvite: problem,
    );
  }

  // Calls

  /// Completes when [condition] holds, which it may after a sync.
  Future<void> _untilSynced(bool Function() condition) async {
    if (condition()) return;
    await _raw.onSync.stream
        .firstWhere((_) => condition())
        .timeout(_syncTimeout);
  }

  /// Runs [action] when the calls before it have ended.
  Future<T> _exclusive<T>(Future<T> Function() action) {
    final result = _lastCall.then((_) {
      if (_disposed || _client.sessionState != SessionState.signedIn) {
        throw StateError('not signed in');
      }
      return _mapErrors(action);
    });
    _lastCall = result.then((_) {}, onError: (_) {});
    return result;
  }

  static Future<T> _mapErrors<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on TalkRoomError {
      rethrow;
    } on matrix.MatrixException catch (e) {
      throw mapRoomError(e);
    } on Exception {
      // No connection, or no answer in time.
      throw const RoomServerUnreachable();
    }
  }
}

/// Ranks a chat by where the other person is, the best first.
abstract final class _Partner {
  static const joined = 0, invited = 1, left = 2;
}
