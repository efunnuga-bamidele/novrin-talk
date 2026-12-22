import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:matrix/matrix.dart' as matrix;

/// What the last message of a chat is.
enum PreviewKind {
  none,
  text,
  photo,
  video,
  audio,
  file,
  call,
  deleted,

  /// Its key hasn't arrived yet.
  undecryptable,
  other,
}

/// Why an invitation was not accepted on its own.
enum PendingInvite {
  /// It can only be declined: the room isn't encrypted.
  notEncrypted,

  /// It comes from someone on another server.
  otherServer,

  /// The server refused, for example because it was withdrawn.
  joinFailed,
}

/// A row of the chat list.
@immutable
class ChatSummary {
  const ChatSummary({
    required this.roomId,
    required this.title,
    required this.lastTs,
    required this.isGroup,
    required this.isEncrypted,
    this.avatarUrl,
    this.lastMessagePreview = '',
    this.lastMessageKind = PreviewKind.none,
    this.lastSenderId,
    this.unread = 0,
    this.pendingInvite,
  });

  final String roomId;
  final String title;

  /// An `mxc:` address, which needs the account's token to load.
  final Uri? avatarUrl;

  /// To be shown as it is. Empty if there is no message yet.
  final String lastMessagePreview;
  final PreviewKind lastMessageKind;
  final String? lastSenderId;

  /// When the last message was sent, or the chat created.
  final DateTime lastTs;
  final int unread;
  final bool isGroup;
  final bool isEncrypted;

  /// Set if this is an invitation that waits for the user's decision.
  final PendingInvite? pendingInvite;

  Object get _fields => (
    (roomId, title, avatarUrl, lastTs, unread),
    (lastMessagePreview, lastMessageKind, lastSenderId),
    (isGroup, isEncrypted, pendingInvite),
  );

  @override
  bool operator ==(Object other) =>
      other is ChatSummary && other._fields == _fields;

  @override
  int get hashCode => _fields.hashCode;

  @override
  String toString() => 'ChatSummary$_fields';
}

/// What to show of [event] in the chat list. Never its ciphertext.
({PreviewKind kind, String text}) previewOf(matrix.Event? event) {
  if (event == null) return (kind: PreviewKind.none, text: '');
  if (event.redacted) {
    return (kind: PreviewKind.deleted, text: 'Message deleted');
  }
  switch (event.type) {
    case matrix.EventTypes.Encrypted:
      return (
        kind: PreviewKind.undecryptable,
        text: "Waiting for this message's key",
      );
    case matrix.EventTypes.Sticker:
      return (kind: PreviewKind.other, text: 'Sticker');
    case matrix.EventTypes.Message:
      break;
    // The SDK's stand-in until it has fetched the last event.
    case matrix.EventTypes.refreshingLastEvent:
      return (kind: PreviewKind.none, text: '');
    default:
      return event.type.contains('call')
          ? (kind: PreviewKind.call, text: 'Call')
          : (kind: PreviewKind.none, text: '');
  }
  return switch (event.messageType) {
    matrix.MessageTypes.Image => (kind: PreviewKind.photo, text: 'Photo'),
    matrix.MessageTypes.Video => (kind: PreviewKind.video, text: 'Video'),
    matrix.MessageTypes.Audio => (kind: PreviewKind.audio, text: 'Audio'),
    matrix.MessageTypes.File => (kind: PreviewKind.file, text: 'File'),
    matrix.MessageTypes.BadEncrypted => (
      kind: PreviewKind.undecryptable,
      text: "Waiting for this message's key",
    ),
    _ => (
      kind: PreviewKind.text,
      text: event.calcUnlocalizedBody(
        hideReply: true,
        hideEdit: true,
        plaintextBody: true,
      ),
    ),
  };
}

/// Keeps the sorted chat list. However many changes arrive within [window],
/// the list is made once, and only from the chats that changed.
class ChatListFeed {
  ChatListFeed({required this.roomIds, required this.summarize});

  static const window = Duration(milliseconds: 100);

  /// All rooms there are now.
  final Iterable<String> Function() roomIds;

  /// The row of a room, or null if it doesn't belong in the list.
  final Future<ChatSummary?> Function(String roomId) summarize;

  final _summaries = <String, ChatSummary>{};
  final _changed = <String>{};
  var _all = false;
  List<ChatSummary>? _current;
  final _updates = StreamController<List<ChatSummary>>.broadcast();
  Timer? _timer;
  var _busy = false;

  /// Each listener first gets the current list.
  Stream<List<ChatSummary>> get stream => Stream.multi((listener) {
    final current = _current;
    if (current != null) listener.add(current);
    final updates = _updates.stream.listen(
      listener.add,
      onDone: listener.close,
    );
    listener.onCancel = updates.cancel;
  });

  void changed(Iterable<String> roomIds) {
    _changed.addAll(roomIds);
    _schedule();
  }

  void allChanged() {
    _all = true;
    _schedule();
  }

  void close() {
    _timer?.cancel();
    unawaited(_updates.close());
  }

  void _schedule() {
    if (_busy || _updates.isClosed || !(_all || _changed.isNotEmpty)) return;
    // Not restarted by later changes, or a steady stream would starve it.
    _timer ??= Timer(window, () => unawaited(_rebuild()));
  }

  Future<void> _rebuild() async {
    _timer = null;
    _busy = true;
    final ids = {..._changed};
    if (_all) {
      ids
        ..addAll(_summaries.keys)
        ..addAll(roomIds());
    }
    _all = false;
    _changed.clear();
    for (final id in ids) {
      try {
        final summary = await summarize(id);
        if (summary == null) {
          _summaries.remove(id);
        } else {
          _summaries[id] = summary;
        }
      } catch (e, s) {
        // One bad room, or the store being closed, must not end the list.
        matrix.Logs().w('Unable to update a row of the chat list', e, s);
      }
    }
    _busy = false;
    if (_updates.isClosed) return;
    final list = List<ChatSummary>.unmodifiable(
      _summaries.values.toList()..sort((a, b) {
        final byTime = b.lastTs.compareTo(a.lastTs);
        return byTime != 0 ? byTime : a.roomId.compareTo(b.roomId);
      }),
    );
    if (!listEquals(list, _current)) _updates.add(_current = list);
    _schedule();
  }
}
