import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'session.dart';
import 'store.dart';
import 'talk_client.dart';

final sessionSourceProvider = Provider<SessionSource>(
  (ref) => const TalkClientSource(),
);

/// Opens the app's one session, owns it and closes it. Nothing else may open
/// or dispose of a [TalkClient].
final bootProvider = NotifierProvider<BootNotifier, BootState>(
  BootNotifier.new,
);

/// The open client, for rooms, messages and devices. Never null while the app
/// is [SignedIn].
final talkClientProvider = Provider<TalkClient?>((ref) {
  ref.watch(bootProvider);
  final session = ref.read(bootProvider.notifier).session;
  return session is TalkClientSession ? session.client : null;
});

/// Which of its faces the app shows.
@immutable
sealed class BootState {
  const BootState();
}

class Opening extends BootState {
  const Opening();
}

class NeedsOnboarding extends BootState {
  const NeedsOnboarding();
}

/// With or without a connection.
class SignedIn extends BootState {
  const SignedIn(this.userId);

  final String userId;
}

/// See [SessionState.signedOutByServer].
class SignedOutByServer extends BootState {
  const SignedOutByServer(this.userId);

  final String userId;
}

/// Signing out, or starting afresh, deletes what is stored on this device.
class Deleting extends BootState {
  const Deleting();
}

/// The store or the session in it can't be used.
class Blocked extends BootState {
  const Blocked(
    this.problem, {
    this.canStartAfresh = false,
    this.mayHaveDeleted = false,
  });

  final Object problem;

  /// Whether [BootNotifier.startAfresh] can help. Only after trying again did
  /// not.
  final bool canStartAfresh;

  /// Whether signing out or starting afresh has got as far as deleting, so that
  /// the messages may be gone.
  final bool mayHaveDeleted;

  /// Says nothing about whether anything was deleted, unless that is the
  /// [problem]: see [mayHaveDeleted].
  String get message => switch (problem) {
    // The messages of these two say that nothing was, which is only so while
    // nobody asked for it.
    StorageUnavailable() =>
      "Novrin Talk can't use its storage. The disk may be full, or the app "
          'may not have access to it. Try again after checking that.',
    SessionUnreadable() =>
      "Your account on this device can't be opened. Close Novrin Talk and try "
          'again.',
    TalkStoreError(:final message) || TalkAuthError(:final message) => message,
    _ =>
      "Novrin Talk can't open what it keeps on this device. Check that there "
          'is free space, then try again.',
  };
}

class BootNotifier extends Notifier<BootState> {
  TalkSession? _session;
  StreamSubscription<SessionState>? _changes;

  /// The kind of problem the last start ended with.
  Type? _lastProblem;

  /// See [Blocked.mayHaveDeleted]. Stays until a start succeeds.
  var _mayHaveDeleted = false;

  /// Null until the store is open.
  TalkSession? get session => _session;

  @override
  BootState build() {
    ref.onDispose(close);
    unawaited(_start());
    return const Opening();
  }

  /// Closes the store. The account stays signed in.
  Future<void> close() async {
    final session = _session;
    _session = null;
    unawaited(_changes?.cancel());
    _changes = null;
    await session?.dispose();
  }

  /// Starts again, after finishing a deletion that stopped halfway.
  Future<void> tryAgain() async {
    final blocked = state;
    if (blocked is! Blocked) return;
    final unfinished = blocked.problem is StoreNotDeleted;
    state = unfinished ? const Deleting() : const Opening();
    await _start(delete: unfinished ? blocked.problem : null);
  }

  /// Deletes everything stored on this device and begins as if newly
  /// installed. Ask the person first, saying what is lost.
  Future<void> startAfresh() async {
    final blocked = state;
    if (blocked is! Blocked || !blocked.canStartAfresh) return;
    state = const Deleting();
    await _start(delete: blocked.problem);
  }

  /// Deletes everything stored on this device, whether or not the server can
  /// be told. Ask the person first, saying what is lost.
  Future<void> signOut() async {
    if (state is! SignedIn && state is! SignedOutByServer) return;
    state = const Deleting();
    // It does not say how far it got when it fails.
    _mayHaveDeleted = true;
    try {
      await _session!.logout();
      _mayHaveDeleted = false;
      if (ref.mounted) _follow();
    } catch (e) {
      if (ref.mounted) _block(e);
    }
  }

  /// With [delete], the problem of a store that is to be deleted first.
  Future<void> _start({Object? delete}) async {
    // A provider can't change its state while it is being built.
    await null;
    try {
      // The one that failed is no longer of use, but holds the store.
      await close();
      final source = ref.read(sessionSourceProvider);
      if (delete != null && delete is! SessionUnreadable) {
        await source.deleteStore();
        _mayHaveDeleted = true;
      }
      final session = await source.open();
      if (!ref.mounted) return await session.dispose();
      _session = session;
      // The store opens, so the session can delete what is in it, as long as
      // it does so before trying to continue.
      if (delete is SessionUnreadable) {
        _mayHaveDeleted = true;
        await session.logout();
      }
      await session.restore();
      if (!ref.mounted) return;
      _lastProblem = null;
      _mayHaveDeleted = false;
      _changes = session.onSessionState.listen((_) => _follow());
      _follow();
    } catch (e) {
      if (ref.mounted) _block(e);
    }
  }

  void _follow() {
    final session = _session;
    if (session == null) return;
    state = switch (session.sessionState) {
      SessionState.signedIn => SignedIn(session.userId!),
      SessionState.signedOutByServer => SignedOutByServer(session.userId!),
      SessionState.signedOut => const NeedsOnboarding(),
    };
  }

  void _block(Object problem) {
    final again = problem.runtimeType == _lastProblem;
    _lastProblem = problem.runtimeType;
    if (problem is StoreNotDeleted) _mayHaveDeleted = true;
    state = Blocked(
      problem,
      canStartAfresh: again && _deletingHelps(problem),
      mayHaveDeleted: _mayHaveDeleted,
    );
  }

  /// Not when the keystore or the app itself is at fault: the messages can be
  /// read again once that is put right.
  bool _deletingHelps(Object problem) =>
      problem is SessionUnreadable ||
      problem is StoreKeyMissing ||
      problem is StoreKeyUnreadable ||
      problem is StoreKeyWrong;
}
