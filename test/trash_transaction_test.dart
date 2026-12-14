import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papernote/data/local/database.dart';
import 'package:papernote/data/models/note.dart';
import 'package:papernote/data/repositories/note_repository.dart';

void main() {
  // Regression: emptyTrash batches its deletes in a drift transaction. Side
  // effects (onChanged → debounced sync Timer) must not run inside it — a Timer
  // created there inherits the transaction's zone and its DB calls later fail
  // with "A transaction was used after being closed".
  test('onChanged after emptyTrash runs outside the closed transaction',
      () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    Object? err;
    var changes = 0;
    final done = Completer<void>();
    var armed = false;
    final repo = NoteRepository(db, onChanged: () {
      if (!armed) return;
      changes++;
      Timer(const Duration(milliseconds: 20), () async {
        try {
          await db.trashedNotes();
        } catch (e) {
          err = e;
        }
        if (!done.isCompleted) done.complete();
      });
    });

    for (final title in ['a', 'b']) {
      final n = repo.newDraft(NoteType.note);
      await repo.save(n.copyWith(title: title));
      await repo.moveToTrash(n.id);
    }
    armed = true;
    await repo.emptyTrash();
    await done.future;

    expect(err, isNull);
    expect(changes, 1, reason: 'one sync signal per batch, not per note');
    expect(await db.trashedNotes(), isEmpty);
  });

  test('autoEmptyTrash only removes notes past retention', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = NoteRepository(db);
    final n = repo.newDraft(NoteType.note);
    await repo.save(n.copyWith(title: 'fresh'));
    await repo.moveToTrash(n.id);
    await repo.autoEmptyTrash(30);
    expect(await db.trashedNotes(), hasLength(1));
  });
}
