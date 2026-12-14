import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papernote/core/note_sort.dart';
import 'package:papernote/data/crypto/encryption_service.dart';
import 'package:papernote/data/local/database.dart';
import 'package:papernote/data/models/note.dart';
import 'package:papernote/data/repositories/note_repository.dart';

Note _note(String id, {String body = 'b', int updatedAt = 1, bool pinned = false}) =>
    Note(
      id: id,
      type: NoteType.note,
      body: body,
      createdAt: 1,
      updatedAt: updatedAt,
      pinned: pinned,
    );

/// Collects emissions of [stream] and lets the test wait for the next one.
class _Recorder {
  _Recorder(Stream<List<Note>> stream) {
    _sub = stream.listen(emissions.add);
  }
  final emissions = <List<Note>>[];
  late final StreamSubscription<List<Note>> _sub;

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 150));
  Future<void> cancel() => _sub.cancel();
}

void main() {
  group('watchActive row memo', () {
    late AppDatabase db;
    setUp(() => db = AppDatabase.forTesting(NativeDatabase.memory()));
    tearDown(() => db.close());

    test('sync-metadata writes do not re-emit the list', () async {
      await db.upsertNote(_note('a'), dirty: true);
      final rec = _Recorder(db.watchActive());
      await rec.settle();
      expect(rec.emissions, hasLength(1));

      await db.setSyncMeta('a',
          driveFileId: 'f1', remoteModifiedTime: 't1', dirty: false);
      await rec.settle();
      expect(rec.emissions, hasLength(1),
          reason: 'driveFileId/dirty are invisible to the UI');
      await rec.cancel();
    });

    test('editing one note re-decodes only that note', () async {
      await db.upsertNote(_note('a', updatedAt: 1), dirty: true);
      await db.upsertNote(_note('b', updatedAt: 2), dirty: true);
      final rec = _Recorder(db.watchActive());
      await rec.settle();
      final first = rec.emissions.last;

      await db.upsertNote(_note('a', body: 'changed', updatedAt: 3), dirty: true);
      await rec.settle();
      expect(rec.emissions, hasLength(2));
      final second = rec.emissions.last;
      final aBefore = first.firstWhere((n) => n.id == 'a');
      final bBefore = first.firstWhere((n) => n.id == 'b');
      final aAfter = second.firstWhere((n) => n.id == 'a');
      final bAfter = second.firstWhere((n) => n.id == 'b');
      expect(identical(bBefore, bAfter), isTrue, reason: 'unchanged row reused');
      expect(identical(aBefore, aAfter), isFalse);
      expect(aAfter.body, 'changed');
      await rec.cancel();
    });

    test('a crypto key change invalidates memoized plaintext', () async {
      final crypto = EncryptionService();
      final edb =
          AppDatabase.forTesting(NativeDatabase.memory(), crypto: crypto);
      addTearDown(edb.close);
      final key = EncryptionService.generateMasterKey();
      crypto.unlock(key);
      await edb.upsertNote(_note('a', body: 'secret'), dirty: true);

      final rec = _Recorder(edb.watchActive());
      await rec.settle();
      expect(rec.emissions.last.single.body, 'secret');

      crypto.lock();
      // Any write re-runs the query; the locked row must now degrade (null
      // body), not be served from the memo as cleartext.
      await edb.upsertNote(_note('z', body: 'other', updatedAt: 0), dirty: true);
      await rec.settle();
      final a = rec.emissions.last.firstWhere((n) => n.id == 'a');
      expect(a.body, isNull);
      await rec.cancel();
    });
  });

  group('search & sort', () {
    test('searchNotes matches title, body and checklist text, case-insensitively',
        () {
      final notes = [
        _note('1', body: 'Buy MILK'),
        const Note(
            id: '2',
            type: NoteType.note,
            title: 'Groceries',
            createdAt: 1,
            updatedAt: 1),
      ];
      expect(searchNotes(notes, 'milk').map((n) => n.id), ['1']);
      expect(searchNotes(notes, 'grocer').map((n) => n.id), ['2']);
      expect(searchNotes(notes, 'zzz'), isEmpty);
    });

    test('updated sort returns already-ordered input unchanged', () {
      final notes = [
        _note('p', updatedAt: 1, pinned: true),
        _note('a', updatedAt: 9),
        _note('b', updatedAt: 5),
      ];
      expect(identical(sortNotes(notes, SortMode.updated), notes), isTrue);
    });

    test('updated sort still sorts out-of-order input', () {
      final notes = [_note('a', updatedAt: 1), _note('b', updatedAt: 9)];
      expect(sortNotes(notes, SortMode.updated).map((n) => n.id), ['b', 'a']);
    });
  });
}
