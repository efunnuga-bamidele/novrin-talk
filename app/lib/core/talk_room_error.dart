import 'package:matrix/matrix.dart' show MatrixException;

import 'talk_auth_error.dart';

/// Why something with a chat failed, with a [message] that can be shown to the
/// user as it is.
sealed class TalkRoomError implements Exception {
  const TalkRoomError(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Everyone on the way could read what is sent in this room. Novrin Talk
/// neither joins it nor sends anything there.
class RoomNotEncrypted extends TalkRoomError {
  const RoomNotEncrypted()
    : super("This chat isn't encrypted, so Novrin Talk doesn't use it.");
}

class NotInRoom extends TalkRoomError {
  const NotInRoom() : super("You're not in this chat any more.");
}

class UserNotFound extends TalkRoomError {
  const UserNotFound() : super('There is nobody with this username here.');
}

/// A group without an admin can never get one again.
class LastAdmin extends TalkRoomError {
  const LastAdmin()
    : super(
        "You're the only admin of this group. Make someone else an admin "
        'first.',
      );
}

/// The Matrix server gives whoever created a group all rights for good.
class CreatorStaysAdmin extends TalkRoomError {
  const CreatorStaysAdmin()
    : super('Whoever created the group is always an admin of it.');
}

/// Someone else changed the admins at the same moment, and the two changes
/// could not be brought together.
class AdminsChangedMeanwhile extends TalkRoomError {
  const AdminsChangedMeanwhile()
    : super(
        'Someone else changed the admins at the same time. Look at the list of '
        'members and try again if needed.',
      );
}

/// A chat between two people has no other members and no admins to choose.
class NotAGroup extends TalkRoomError {
  const NotAGroup()
    : super('This is a chat between two people. Create a group instead.');
}

/// It was withdrawn, or everybody has left the room.
class InviteGone extends TalkRoomError {
  const InviteGone() : super("This invitation isn't valid any more.");
}

class NotAllowed extends TalkRoomError {
  const NotAllowed() : super("You're not allowed to do this in this chat.");
}

class TooManyRequests extends TalkRoomError {
  const TooManyRequests()
    : super('That was too much at once. Wait a few minutes and try again.');
}

class RoomServerUnreachable extends TalkRoomError {
  const RoomServerUnreachable()
    : super(
        "The server can't be reached. Check your connection and try again.",
      );
}

/// A refusal without a class of its own.
class RoomRefused extends TalkRoomError {
  const RoomRefused(this.code) : super('The server refused this ($code).');

  /// The Matrix error code, such as `M_TOO_LARGE`.
  final String code;
}

TalkRoomError mapRoomError(MatrixException e) => switch (e.errcode) {
  'M_FORBIDDEN' => const NotAllowed(),
  'M_LIMIT_EXCEEDED' => const TooManyRequests(),
  // It cleans the code, which can be any text.
  _ => switch (mapAuthError(e)) {
    AuthRefused(:final code) => RoomRefused(code),
    _ => const RoomRefused('M_UNKNOWN'),
  },
};
