import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:uuid/uuid.dart';

import '../../core/app_snackbar.dart';
import '../../data/models/note.dart';
import '../../providers/providers.dart';
import 'notes_empty.dart';
import 'notes_scaffold.dart';
import 'notes_view.dart';

class NotesListScreen extends ConsumerStatefulWidget {
  const NotesListScreen({super.key});

  @override
  ConsumerState<NotesListScreen> createState() => _NotesListScreenState();
}

class _NotesListScreenState extends ConsumerState<NotesListScreen> {
  /// Error message last surfaced as a snackbar. Auto-sync retries that keep
  /// failing the same way don't re-show it; it resets after a success.
  String? _lastShownSyncError;

  void _openNew(NoteType type) {
    // Pre-generate the id so the editor owns a real, unique note from the start.
    final id = const Uuid().v4();
    // New notes inherit the folder currently being viewed (if any).
    final folderId = ref.read(selectedFolderProvider);
    final folderParam = folderId == null ? '' : '&folder=$folderId';
    context.push('/editor/$id?new=1&type=${type.name}$folderParam');
  }

  void _syncNow() =>
      unawaited(ref.read(syncControllerProvider.notifier).syncNow());

  void _onSyncStatus(SyncStatus? previous, SyncStatus next) {
    if (next.phase == SyncPhase.success) _lastShownSyncError = null;
    final entered =
        next.phase == SyncPhase.error && previous?.phase != SyncPhase.error;
    if (!entered) return;
    final message = next.message ?? 'Sync failed';
    if (message == _lastShownSyncError) return;
    _lastShownSyncError = message;
    showAppSnackBar(
      context,
      message,
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: 'Retry', onPressed: _syncNow),
    );
  }

  @override
  Widget build(BuildContext context) {
    final notes = ref.watch(filteredNotesProvider);
    final isLoading =
        ref.watch(activeNotesProvider.select((a) => a.isLoading)) &&
            notes.isEmpty;
    final searching = ref.watch(searchQueryProvider).isNotEmpty;
    final folder = ref.watch(selectedFolderObjectProvider);

    // Manual cloud-sync action, shown only when Drive is connected.
    final driveConnected = ref.watch(settingsControllerProvider
        .select((s) => s.syncEnabled && s.signedIn));
    // Phase plus (only while failing) the error text for the tooltip, so
    // progress-message churn during a sync doesn't rebuild the screen.
    final (syncPhase, syncErrorMessage) = ref.watch(syncControllerProvider
        .select((s) =>
            (s.phase, s.phase == SyncPhase.error ? s.message : null)));
    final syncing = syncPhase == SyncPhase.running;
    final syncError = syncPhase == SyncPhase.error;
    ref.listen(syncControllerProvider, _onSyncStatus);

    return NotesScaffold(
      route: '/',
      title: folder?.name ?? 'PaperNotes',
      onNewNote: () => _openNew(NoteType.note),
      extraActions: [
        if (driveConnected)
          IconButton(
            tooltip: syncing
                ? 'Syncing…'
                : syncError
                    ? '${syncErrorMessage ?? 'Sync failed'} — tap to retry'
                    : 'Sync now',
            onPressed: syncing ? null : _syncNow,
            icon: syncing
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : syncError
                    ? Badge(
                        child: Icon(Icons.sync_problem,
                            color: Theme.of(context).colorScheme.error),
                      )
                    : const Icon(Icons.cloud_sync_outlined),
          ),
      ],
      floatingActionButton: _CreateFab(onSelect: _openNew),
      body: isLoading
          ? const Center(child: CircularProgressIndicator())
          : notes.isEmpty
              ? NotesEmpty(
                  icon: searching
                      ? Icons.search_off_rounded
                      : (folder != null
                          ? Icons.folder_open_outlined
                          : Icons.note_alt_outlined),
                  title: searching
                      ? 'No matching notes'
                      : (folder != null
                          ? 'No notes in "${folder.name}"'
                          : 'No notes yet'),
                  subtitle: searching
                      ? null
                      : (folder != null
                          ? 'Tap + to add one, or move notes into this folder'
                          : 'Tap + to create your first note'),
                )
              : NotesView(notes: notes, mode: NotesViewMode.active),
    );
  }
}

/// Expandable FAB offering "New note" and "New checklist".
class _CreateFab extends StatelessWidget {
  const _CreateFab({required this.onSelect});
  final void Function(NoteType) onSelect;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        FloatingActionButton.small(
          heroTag: 'fab-checklist',
          tooltip: 'New checklist',
          onPressed: () => onSelect(NoteType.checklist),
          child: const Icon(Icons.checklist_rounded),
        ),
        const SizedBox(height: 12),
        FloatingActionButton.extended(
          heroTag: 'fab-note',
          onPressed: () => onSelect(NoteType.note),
          icon: const Icon(Icons.edit_outlined),
          label: const Text('Note'),
        ),
      ],
    );
  }
}
