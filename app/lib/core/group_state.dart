import 'dart:convert';

import 'package:matrix/matrix.dart' as matrix;

import 'talk_room_error.dart';

/// Who is in a room and who its admins are, as of one moment.
///
/// An admin has power level 100. From room version 12 on, whoever created the
/// room has more than that, for good, and must not be in the list of levels.
class GroupState {
  GroupState(Iterable<matrix.StrippedStateEvent> events) {
    for (final event in events) {
      switch (event.type) {
        case matrix.EventTypes.RoomCreate:
          final version = event.content['room_version'];
          if ((int.tryParse('$version') ?? 0) < 12) break;
          creators.add(event.senderId);
          final others = event.content['additional_creators'];
          if (others is List) creators.addAll(others.whereType<String>());
        case matrix.EventTypes.RoomPowerLevels:
          powerLevels = event.content;
          if (event is matrix.MatrixEvent) powerLevelsId = event.eventId;
        case matrix.EventTypes.RoomMember:
          final user = event.stateKey;
          if (user == null) break;
          if (event.content['membership'] == 'join') joined.add(user);
          if (event.content['membership'] == 'invite') invited.add(user);
      }
    }
  }

  static const adminLevel = 100;

  final creators = <String>{};
  final joined = <String>{};
  final invited = <String>{};
  Map<String, Object?> powerLevels = const {};
  String? powerLevelsId;

  bool isAdmin(String userId) =>
      creators.contains(userId) || _level(powerLevels, userId) >= adminLevel;

  /// Whether nobody could manage the group any more without [userId].
  bool isLastAdmin(String userId) =>
      isAdmin(userId) &&
      !joined.any((other) => other != userId && isAdmin(other));

  /// [levels] with [userId] made an admin or not, and nothing else changed.
  ///
  /// Throws [CreatorStaysAdmin], or [LastAdmin] if no member would be one.
  Map<String, Object?> withAdmin(
    Map<String, Object?> levels,
    String userId, {
    required bool admin,
  }) {
    if (creators.contains(userId)) {
      if (admin) return levels;
      throw const CreatorStaysAdmin();
    }
    if (admin == _level(levels, userId) >= adminLevel) return levels;
    final users = levels['users'];
    final changed = {
      ...levels,
      'users': {
        if (users is Map) ...users.cast<String, Object?>(),
        userId: admin ? adminLevel : 0,
      },
    };
    if (!joined.any(
      (user) => creators.contains(user) || _level(changed, user) >= adminLevel,
    )) {
      throw const LastAdmin();
    }
    return changed;
  }

  static int _level(Map<String, Object?> levels, String userId) {
    final users = levels['users'];
    final level = users is Map ? users[userId] : null;
    if (level is int) return level;
    final fallback = levels['users_default'];
    return fallback is int ? fallback : 0;
  }
}

typedef PowerLevelsChange = ({
  String id,
  Map<String, Object?> before,
  Map<String, Object?> after,
});

/// Changes the power levels without losing what someone else changed at the
/// same moment. Matrix only offers to overwrite the whole list, and of two
/// writes at once the server keeps either. So each write is followed by a look
/// at the changes made since the list was read ([changesSince], oldest first).
/// If there are others, all of them are written once more, together.
///
/// Throws [AdminsChangedMeanwhile] when that isn't possible.
Future<void> editPowerLevels({
  required String? id,
  required Map<String, Object?> levels,
  required Map<String, Object?> Function(Map<String, Object?> levels) edit,
  required Future<String> Function(Map<String, Object?> levels) write,
  required Future<List<PowerLevelsChange>> Function(String? id) changesSince,
}) async {
  var next = edit(levels);
  if (identical(next, levels)) return;
  var base = levels;
  var baseId = id;
  for (var attempt = 0; attempt < 5; attempt++) {
    final String written;
    try {
      written = await write(next);
    } on matrix.MatrixException {
      if (attempt == 0) rethrow;
      // The first write took away the right to repair it.
      throw const AdminsChangedMeanwhile();
    }
    final changes = await changesSince(baseId);
    final others = changes.where((change) => change.id != written);
    // Nothing is lost if every write says the same, whichever counts.
    if (others.every((change) => _same(change.after, next))) return;
    var merged = base;
    for (final change in others) {
      merged = _replay(change, merged);
    }
    base = next;
    baseId = changes.last.id;
    try {
      next = edit(merged);
    } on TalkRoomError {
      throw const AdminsChangedMeanwhile();
    }
  }
  throw const AdminsChangedMeanwhile();
}

Map<String, Object?> _users(Map<String, Object?> levels) {
  final users = levels['users'];
  return users is Map ? users.cast<String, Object?>() : const {};
}

Map<String, Object?> _replay(
  PowerLevelsChange change,
  Map<String, Object?> onto,
) {
  Map<String, Object?> apply(
    Map<String, Object?> before,
    Map<String, Object?> after,
    Map<String, Object?> onto,
  ) => {
    for (final key in {...onto.keys, ...after.keys})
      if (jsonEncode(before[key]) == jsonEncode(after[key])) ...{
        if (onto.containsKey(key)) key: onto[key],
      } else if (after.containsKey(key))
        key: after[key],
  };
  return {
    ...apply(change.before, change.after, onto),
    'users': apply(_users(change.before), _users(change.after), _users(onto)),
  };
}

bool _same(Map<String, Object?> a, Map<String, Object?> b) {
  bool equal(Map<String, Object?> a, Map<String, Object?> b) => {
    ...a.keys,
    ...b.keys,
  }.every((key) => jsonEncode(a[key]) == jsonEncode(b[key]));
  return equal(_users(a), _users(b)) &&
      equal({...a, 'users': null}, {...b, 'users': null});
}
