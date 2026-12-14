import '../data/models/note.dart';

/// How the notes grid is ordered.
enum SortMode { updated, created, titleAsc, color }

/// How the notes grid is laid out.
enum ViewStyle { grid, list }

extension SortModeLabel on SortMode {
  String get label => switch (this) {
        SortMode.updated => 'Last edited',
        SortMode.created => 'Date created',
        SortMode.titleAsc => 'Title (A–Z)',
        SortMode.color => 'Color',
      };
}

SortMode sortModeFromName(String? name) =>
    SortMode.values.firstWhere((m) => m.name == name,
        orElse: () => SortMode.updated);

ViewStyle viewStyleFromName(String? name) =>
    ViewStyle.values.firstWhere((v) => v.name == name,
        orElse: () => ViewStyle.grid);

/// Returns a new list sorted by [mode]. Pinned notes always come first; ties
/// fall back to most-recently-updated so ordering stays stable and sensible.
List<Note> sortNotes(List<Note> notes, SortMode mode) {
  int byUpdated(Note a, Note b) => b.updatedAt.compareTo(a.updatedAt);

  // The database already returns pinned-first, newest-first. In the default
  // mode, a linear check usually proves the order holds and skips the copy and
  // the O(n log n) sort on every list emission.
  if (mode == SortMode.updated && _isSorted(notes, byUpdated)) return notes;

  // Lowercase titles once, not inside the comparator (O(n log n) allocations).
  final titleKeys = mode == SortMode.titleAsc
      ? <Note, String>{
          for (final n in notes) n: (n.title ?? '').toLowerCase(),
        }
      : const <Note, String>{};

  final sorted = [...notes];
  sorted.sort((a, b) {
    if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
    final cmp = switch (mode) {
      SortMode.updated => byUpdated(a, b),
      SortMode.created => b.createdAt.compareTo(a.createdAt),
      SortMode.titleAsc => titleKeys[a]!.compareTo(titleKeys[b]!),
      SortMode.color => a.color.compareTo(b.color),
    };
    return cmp != 0 ? cmp : byUpdated(a, b);
  });
  return sorted;
}

bool _isSorted(List<Note> notes, int Function(Note, Note) byUpdated) {
  for (var i = 1; i < notes.length; i++) {
    final a = notes[i - 1], b = notes[i];
    if (a.pinned != b.pinned) {
      if (!a.pinned) return false;
      continue;
    }
    if (byUpdated(a, b) > 0) return false;
  }
  return true;
}
