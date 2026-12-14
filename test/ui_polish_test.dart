import 'dart:io';

import 'package:drift/native.dart';
import 'package:fleather/fleather.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:papernote/app.dart';
import 'package:papernote/data/attachments/attachment_store.dart';
import 'package:papernote/data/local/database.dart';
import 'package:papernote/data/models/note.dart';
import 'package:papernote/data/settings_service.dart';
import 'package:papernote/features/common/keyboard_shortcuts.dart';
import 'package:papernote/features/editor/editor_screen.dart';
import 'package:papernote/features/notes_list/notes_scaffold.dart';
import 'package:papernote/providers/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<void> _ctrl(WidgetTester tester, LogicalKeyboardKey key) async {
  // Tests run as Android → the primary modifier is Ctrl.
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(key);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

void main() {
  group('combineTextScaler', () {
    test('multiplies the OS scale by the in-app font scale', () {
      final s = combineTextScaler(const TextScaler.linear(1.5), 1.2);
      expect(s.scale(10), closeTo(18, 1e-9));
    });

    test('keeps the OS scale when the app scale is 1.0', () {
      final s = combineTextScaler(const TextScaler.linear(1.3), 1.0);
      expect(s.scale(10), closeTo(13, 1e-9));
    });

    test('clamps the combined scale', () {
      final s = combineTextScaler(const TextScaler.linear(2.0), 1.5);
      expect(s.scale(10), closeTo(10 * kMaxTextScale, 1e-9));
    });
  });

  group('KeyboardShortcutScope', () {
    testWidgets('bare "/" is not stolen from a focused text field',
        (tester) async {
      var fired = 0;
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: KeyboardShortcutScope(
            autofocus: true,
            bindings: {const CharacterActivator('/'): () => fired++},
            skipWhileTyping: {const CharacterActivator('/')},
            child: TextField(controller: controller),
          ),
        ),
      ));
      await tester.pump();

      // Scope focused, no text field → fires.
      await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
      expect(fired, 1);

      // Text field focused → falls through.
      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '/');
      expect(fired, 1);
    });
  });

  group('NotesScaffold shortcuts', () {
    Widget harness({required VoidCallback onNewNote}) => ProviderScope(
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
          ],
          child: MaterialApp(
            home: NotesScaffold(
              route: '/',
              title: 'Notes',
              body: const SizedBox.shrink(),
              onNewNote: onNewNote,
            ),
          ),
        );

    testWidgets('Ctrl+N triggers new note', (tester) async {
      var created = 0;
      await tester.pumpWidget(harness(onNewNote: () => created++));
      await tester.pump();
      await _ctrl(tester, LogicalKeyboardKey.keyN);
      expect(created, 1);
    });

    testWidgets('Ctrl+F opens search (debounced); Esc closes and clears',
        (tester) async {
      await tester.pumpWidget(harness(onNewNote: () {}));
      await tester.pump();
      final container = ProviderScope.containerOf(
          tester.element(find.byType(NotesScaffold)));

      await _ctrl(tester, LogicalKeyboardKey.keyF);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'abc');
      expect(container.read(searchQueryProvider), '',
          reason: 'debounced — not applied yet');
      await tester.pump(const Duration(milliseconds: 250));
      expect(container.read(searchQueryProvider), 'abc');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(container.read(searchQueryProvider), '');

      // Shortcuts still work after the field went away.
      await _ctrl(tester, LogicalKeyboardKey.keyF);
      await tester.pump();
      expect(find.byType(TextField), findsOneWidget);
    });
  });

  group('Editor shortcuts', () {
    late AppDatabase db;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase.forTesting(NativeDatabase.memory());
    });

    tearDown(() async {
      await db.close();
    });

    Future<void> openEditor(WidgetTester tester) async {
      await db.upsertNote(
        const Note(
          id: 'n1',
          type: NoteType.note,
          title: 'Old',
          body: '[{"insert":"body\\n"}]',
          createdAt: 1,
          updatedAt: 1,
        ),
        dirty: false,
      );
      await tester.pumpWidget(ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          attachmentStoreProvider.overrideWithValue(
              AttachmentStore(Directory.systemTemp.createTempSync('att'))),
        ],
        child: MaterialApp(
          localizationsDelegates: const [FleatherLocalizations.delegate],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const EditorScreen(
                      noteId: 'n1', isNew: false, type: NoteType.note),
                )),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(find.byType(EditorScreen), findsOneWidget);
    }

    testWidgets('Ctrl+S saves immediately from the title field',
        (tester) async {
      await openEditor(tester);
      await tester.enterText(find.byType(TextField).first, 'New title');
      await _ctrl(tester, LogicalKeyboardKey.keyS);
      await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 50)));
      final saved = await tester.runAsync(() => db.getNote('n1'));
      expect(saved?.title, 'New title');
      // Drain the (now cancelled) autosave timer.
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('Esc in the body editor exits through the save path',
        (tester) async {
      await openEditor(tester);
      await tester.tap(find.byType(FleatherEditor));
      await tester.pump();
      await tester.enterText(find.byType(TextField).first, 'Via esc');
      await tester.tap(find.byType(FleatherEditor));
      await tester.pump();
      expect(
          FocusManager.instance.primaryFocus?.context
              ?.findAncestorWidgetOfExactType<FleatherEditor>(),
          isNotNull,
          reason: 'Esc must work while typing in the body');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.runAsync(() => Future<void>.delayed(
          const Duration(milliseconds: 50)));
      await tester.pumpAndSettle();

      expect(find.byType(EditorScreen), findsNothing);
      final saved = await tester.runAsync(() => db.getNote('n1'));
      expect(saved?.title, 'Via esc');
    });
  });
}
