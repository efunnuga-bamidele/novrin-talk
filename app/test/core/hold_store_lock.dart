// Run by store_test.dart as a process of its own: takes the lock on the file
// given and keeps it until it is killed.
import 'dart:io';

import 'package:novrin_talk/core/store_lock.dart';

StoreLock? lock;

Future<void> main(List<String> arguments) async {
  lock = StoreLock.tryAcquire(arguments.single);
  if (lock == null) {
    stderr.write('in use');
    return;
  }
  stdout.writeln('held');
  await Future<void>.delayed(const Duration(minutes: 1));
}
