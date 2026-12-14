import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/note_sort.dart';
import '../../core/theme.dart';
import '../../providers/providers.dart';
import '../common/app_drawer.dart';
import '../common/desktop_shell.dart';
import '../common/keyboard_shortcuts.dart';

/// Common chrome for the Notes / Archive / Trash screens: a modal navigation
/// drawer (mobile only — the permanent desktop side panel lives in
/// [DesktopShell]), a collapsible search field, and a compact actions cluster.
/// The body (which watches the relevant notes provider) is supplied by each
/// screen so search/sort changes flow through automatically.
class NotesScaffold extends ConsumerStatefulWidget {
  const NotesScaffold({
    super.key,
    required this.route,
    required this.title,
    required this.body,
    this.extraActions = const [],
    this.floatingActionButton,
    this.onNewNote,
  });

  final String route;
  final String title;
  final Widget body;
  final List<Widget> extraActions;
  final Widget? floatingActionButton;

  /// Bound to Ctrl/⌘+N when set (Notes screen only).
  final VoidCallback? onNewNote;

  @override
  ConsumerState<NotesScaffold> createState() => _NotesScaffoldState();
}

class _NotesScaffoldState extends ConsumerState<NotesScaffold> {
  /// Delay between the last keystroke and filtering, so typing a word
  /// doesn't re-filter every note per character.
  static const _searchDebounce = Duration(milliseconds: 200);

  final _searchController = TextEditingController();
  final _searchFocus = FocusNode(debugLabel: 'search');
  final _shortcutFocus = FocusNode(debugLabel: 'notes-shortcuts');
  Timer? _searchTimer;
  bool _searching = false;

  @override
  void dispose() {
    _searchTimer?.cancel();
    _searchController.dispose();
    _searchFocus.dispose();
    _shortcutFocus.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    _searchTimer?.cancel();
    _searchTimer = Timer(_searchDebounce, () {
      if (mounted) ref.read(searchQueryProvider.notifier).set(value);
    });
  }

  void _openSearch() {
    if (!_searching) setState(() => _searching = true);
    // The field may not exist until the next frame (autofocus covers that
    // case); if it's already up, just move focus back into it.
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    _searchTimer?.cancel();
    setState(() {
      _searching = false;
      _searchController.clear();
    });
    ref.read(searchQueryProvider.notifier).set('');
    // The field is going away; keep keyboard focus on this screen so the
    // shortcuts keep working.
    _shortcutFocus.requestFocus();
  }

  void _toggleSearch() => _searching ? _closeSearch() : _openSearch();

  @override
  Widget build(BuildContext context) {
    final ctrl = ref.read(settingsControllerProvider.notifier);
    final sortMode =
        ref.watch(settingsControllerProvider.select((s) => s.sortMode));
    final viewStyle =
        ref.watch(settingsControllerProvider.select((s) => s.viewStyle));
    final isWide = MediaQuery.sizeOf(context).width >= kWideBreakpoint;

    const slash = CharacterActivator('/');
    return KeyboardShortcutScope(
      focusNode: _shortcutFocus,
      autofocus: true,
      bindings: {
        if (widget.onNewNote != null)
          primaryShortcut(LogicalKeyboardKey.keyN): widget.onNewNote!,
        primaryShortcut(LogicalKeyboardKey.keyF): _openSearch,
        slash: _openSearch,
        primaryShortcut(LogicalKeyboardKey.comma): () => context.push('/settings'),
        if (_searching)
          const SingleActivator(LogicalKeyboardKey.escape): _closeSearch,
      },
      skipWhileTyping: {slash},
      child: _scaffold(context, ctrl, sortMode, viewStyle, isWide),
    );
  }

  Widget _scaffold(BuildContext context, SettingsController ctrl,
      SortMode sortMode, ViewStyle viewStyle, bool isWide) {
    return Scaffold(
      // The permanent side panel (DesktopShell) hosts navigation on wide
      // layouts; only narrow layouts get the modal drawer.
      drawer: isWide ? null : AppDrawer(current: widget.route),
      appBar: AppBar(
        // No leading hamburger on wide, so give the title room off the divider.
        titleSpacing: isWide ? 20 : 0,
        title: _searching
            ? TextField(
                controller: _searchController,
                focusNode: _searchFocus,
                autofocus: true,
                decoration:
                    AppTheme.inlineDecoration(hintText: 'Search notes…'),
                onChanged: _onSearchChanged,
                // Enter applies immediately instead of waiting the debounce.
                onSubmitted: (v) {
                  _searchTimer?.cancel();
                  ref.read(searchQueryProvider.notifier).set(v);
                },
              )
            : Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.close : Icons.search),
            tooltip: _searching ? 'Close search' : 'Search',
            onPressed: _toggleSearch,
          ),
          ...widget.extraActions,
          // Sort + view collapsed into one overflow menu to keep the bar
          // uncrowded (so the title isn't clipped on narrow Android screens).
          PopupMenuButton<Object>(
            icon: const Icon(Icons.more_vert),
            tooltip: 'More',
            onSelected: (value) {
              if (value is SortMode) {
                ctrl.setSortMode(value);
              } else {
                ctrl.setViewStyle(viewStyle == ViewStyle.grid
                    ? ViewStyle.list
                    : ViewStyle.grid);
              }
            },
            itemBuilder: (_) => [
              const PopupMenuItem<Object>(
                enabled: false,
                child: Text('Sort by'),
              ),
              for (final m in SortMode.values)
                CheckedPopupMenuItem<Object>(
                  value: m,
                  checked: m == sortMode,
                  child: Text(m.label),
                ),
              const PopupMenuDivider(),
              PopupMenuItem<Object>(
                value: 'view',
                child: Row(
                  children: [
                    Icon(viewStyle == ViewStyle.grid
                        ? Icons.view_agenda_outlined
                        : Icons.grid_view_outlined),
                    const SizedBox(width: 12),
                    Text(viewStyle == ViewStyle.grid
                        ? 'List view'
                        : 'Grid view'),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
      body: widget.body,
      floatingActionButton: widget.floatingActionButton,
    );
  }
}
