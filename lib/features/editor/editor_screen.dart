import 'dart:async';

import 'package:fleather/fleather.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/app_snackbar.dart';
import '../../core/constants.dart';
import '../../core/date_format.dart';
import '../../core/note_colors.dart';
import '../../core/note_share.dart';
import '../../core/theme.dart';
import '../../data/models/attachment.dart';
import '../../data/models/checklist_item.dart';
import '../../data/models/note.dart';
import '../../providers/providers.dart';
import '../common/keyboard_shortcuts.dart';
import '../reminders/reminder_sheet.dart';
import 'attachment_picker.dart';
import 'attachment_section.dart';
import 'checklist_body.dart';
import 'color_picker.dart';
import 'note_document.dart';
import 'ruled_lines_painter.dart';

class EditorScreen extends ConsumerStatefulWidget {
  const EditorScreen({
    super.key,
    required this.noteId,
    required this.isNew,
    required this.type,
    this.folderId,
  });

  final String noteId;
  final bool isNew;
  final NoteType type;

  /// Folder a freshly-created note should be filed into (the folder being
  /// viewed when "+" was tapped). Null = unfiled.
  final String? folderId;

  @override
  ConsumerState<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends ConsumerState<EditorScreen> {
  /// Line-height multiplier for the note body. Shared by the body text style
  /// and the ruled-line painter so the rules stay aligned with each text row.
  static const _bodyLineHeightFactor = 1.4;

  /// Max width of the text column on wide windows; the note colour still
  /// fills the whole window, the content just centres.
  static const _maxContentWidth = 760.0;

  /// Horizontal padding for the content at [width]: the normal 20 px gutter,
  /// widened on wide windows so the text column centres at
  /// [_maxContentWidth]. Applied as padding (not a ConstrainedBox) so the
  /// margins still scroll the editor and the ruled lines track the text.
  static double _hPad(double width) =>
      width > _maxContentWidth + 40 ? (width - _maxContentWidth) / 2 : 20;

  late Note _note;
  bool _loaded = false;
  bool _showTitle = false;

  final _titleController = TextEditingController();
  final _bodyFocus = FocusNode();
  FleatherController? _body;
  StreamSubscription? _docChanges;
  Timer? _debounce;

  /// True once the user actually changes something. Prevents merely opening a
  /// note (then leaving) from bumping its `updatedAt` / re-syncing it.
  bool _dirty = false;

  /// Title/body as last loaded or saved. Compared at flush time so
  /// serialization-neutral edits (whitespace in an empty body, undo back to
  /// the saved state) don't bump `updatedAt` or trigger a sync push.
  String _savedBody = '';
  String _savedTitle = '';

  /// True when a non-text field changed (color, pin, checklist items,
  /// attachments) — those aren't visible in the title/body comparison.
  bool _metaDirty = false;

  /// Scrolls the note body. The [FleatherEditor] owns its own scroll
  /// (`scrollable: true`) so long-press-drag to extend a selection — and the
  /// auto-scroll when the drag reaches the edge — work natively on Android
  /// (they don't fight an outer scroll view). The ruled painter reads this
  /// controller so the lines scroll with, and stay aligned to, the text.
  final _bodyScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    // Show the formatting toolbar only while the body is focused.
    _bodyFocus.addListener(_onBodyFocusChange);
    _init();
  }

  void _onBodyFocusChange() {
    if (mounted) setState(() {});
  }

  Future<void> _init() async {
    final repo = ref.read(noteRepositoryProvider);
    if (widget.isNew) {
      final defaultColor = ref.read(settingsControllerProvider).defaultColor;
      _note = repo.newDraft(widget.type,
          id: widget.noteId, color: defaultColor, folderId: widget.folderId);
      // Checklist titles are required, so the field is shown from the start.
      _showTitle = widget.type == NoteType.checklist;
    } else {
      final existing = await repo.getNote(widget.noteId);
      if (existing == null) {
        if (mounted) Navigator.of(context).pop();
        return;
      }
      _note = existing;
      _showTitle = _note.hasTitle || _note.isChecklist;
    }
    _titleController.text = _note.title ?? '';
    _savedTitle = _titleController.text;
    final controller = FleatherController(document: documentFromBody(_note.body));
    _savedBody = bodyFromDocument(controller.document) ?? '';
    // Content mutations only (selection moves don't emit here), so merely
    // moving the caret never marks the note dirty. Serialization is deferred
    // to the debounced flush — nothing walks the document per keystroke.
    _docChanges = controller.document.changes.listen((_) => _scheduleSave());
    _body = controller;
    setState(() => _loaded = true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _docChanges?.cancel();
    _bodyFocus.removeListener(_onBodyFocusChange);
    _bodyFocus.dispose();
    _titleController.dispose();
    _bodyScroll.dispose();
    _body?.dispose();
    super.dispose();
  }

  // ---- persistence ----

  String _currentBody() => bodyFromDocument(_body!.document) ?? '';

  /// Marks the note dirty and (re)arms the autosave debounce. Title and body
  /// are only serialized into [_note] at flush/exit time — nothing walks the
  /// document per keystroke.
  void _scheduleSave() {
    _dirty = true;
    _debounce?.cancel();
    _debounce = Timer(AppConfig.autosaveDebounce, _flush);
  }

  Future<void> _flush() async {
    _debounce?.cancel();
    final title = _titleController.text;
    final body = _currentBody();
    _note = _note.copyWith(title: title, body: body);
    if (_shouldDiscard) return; // don't persist invalid/empty drafts
    if (!_dirty) return; // nothing changed — don't bump updatedAt
    // Edits that serialize back to the saved state are no-ops.
    if (!_metaDirty && body == _savedBody && title == _savedTitle) return;
    await ref.read(noteRepositoryProvider).save(_note);
    _savedBody = body;
    _savedTitle = title;
    _metaDirty = false;
    _dirty = false;
  }

  /// A new note with no content, or any checklist left without its required
  /// title, should not be persisted. An attachment always counts as content:
  /// discarding would silently delete the just-imported file.
  bool get _shouldDiscard {
    if (_note.hasAttachments) return false;
    if (_note.isEmpty) return true;
    if (_note.isChecklist && !_note.hasTitle) return true;
    return false;
  }

  /// Set once the editor starts leaving, so a second back press / Esc while
  /// the exit save is in flight can't run [_onExit] twice or pop the route
  /// underneath this one.
  bool _exiting = false;

  Future<void> _exitAndPop() async {
    if (_exiting) return;
    _exiting = true;
    final nav = Navigator.of(context);
    await _onExit();
    if (mounted) nav.pop();
  }

  Future<void> _onExit() async {
    await _flush();
    if (_shouldDiscard) {
      await ref.read(noteRepositoryProvider).discardDraft(_note.id);
    }
  }

  // ---- checklist mutations ----

  void _updateItems(List<ChecklistItem> items) {
    setState(() => _note = _note.copyWith(items: items));
    _metaDirty = true;
    _scheduleSave();
  }

  ChecklistItem _newItem() => ref.read(noteRepositoryProvider).newItem();

  // ---- rich-text formatting ----

  bool _hasAttr(ParchmentAttribute attr) =>
      _body!.getSelectionStyle().containsSame(attr);

  /// Toggles an inline/block attribute on the current selection (or, when the
  /// selection is collapsed, on the text typed next).
  void _toggleAttr(ParchmentAttribute attr) {
    _body!.formatSelection(_hasAttr(attr) ? attr.unset : attr);
    _bodyFocus.requestFocus();
  }

  // ---- menu actions ----

  /// Move the note to Trash (recoverable) and leave the editor.
  Future<void> _delete() async {
    _debounce?.cancel();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(noteRepositoryProvider);
    if (!widget.isNew) {
      await repo.moveToTrash(_note.id);
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(
        content: const Text('Moved to Trash'),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
            label: 'Undo', onPressed: () => repo.restore(_note.id)),
      ));
    }
    nav.pop();
  }

  /// Archive the note and leave the editor.
  Future<void> _archive() async {
    _debounce?.cancel();
    final nav = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final repo = ref.read(noteRepositoryProvider);
    // Persist current edits before archiving so nothing is lost.
    await _flush();
    if (!_shouldDiscard) {
      await repo.archive(_note.id);
      messenger.clearSnackBars();
      messenger.showSnackBar(SnackBar(
        content: const Text('Archived'),
        duration: const Duration(seconds: 3),
        action: SnackBarAction(
            label: 'Undo', onPressed: () => repo.unarchive(_note.id)),
      ));
    }
    nav.pop();
  }

  void _pickColor() {
    ColorPickerSheet.show(
      context,
      selected: _note.color,
      onPick: (c) {
        setState(() => _note = _note.copyWith(color: c));
        _metaDirty = true;
        _scheduleSave();
      },
    );
  }

  void _togglePin() {
    setState(() => _note = _note.copyWith(pinned: !_note.pinned));
    _metaDirty = true;
    _scheduleSave();
  }

  /// Persist current edits, then open the reminder sheet so the row exists for
  /// [NoteRepository.setReminder] to update.
  Future<void> _openReminder() async {
    await _flush();
    if (_shouldDiscard || !mounted) return;
    await ReminderSheet.show(context, ref, _note);
  }

  Future<void> _share() async {
    final messenger = ScaffoldMessenger.of(context);
    // Fold in unflushed edits so Share exports what's on screen, not the
    // last-autosaved state.
    _note = _note.copyWith(title: _titleController.text, body: _currentBody());
    final shared = await shareNote(_note);
    if (!shared) {
      messenger.clearSnackBars();
      messenger.showSnackBar(
          const SnackBar(content: Text('Copied to clipboard')));
    }
  }

  // ---- attachments ----

  /// Pick (file / scan / camera per platform), import into the attachment
  /// store, and persist immediately — the binary is already on disk, so the
  /// metadata must not sit in the debounce window.
  Future<void> _addAttachment() async {
    final store = ref.read(attachmentStoreProvider);
    try {
      final added = await pickAttachments(context, store, _note.id);
      if (added.isEmpty) return;
      if (!mounted) {
        // Editor is gone — remove the just-imported copies rather than
        // leaving orphaned files under a live note id.
        for (final attachment in added) {
          unawaited(store.remove(_note.id, attachment));
        }
        return;
      }
      setState(() => _note =
          _note.copyWith(attachments: [..._note.attachments, ...added]));
      _dirty = true;
      _metaDirty = true;
      await _flush();
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Could not attach file: $e');
    }
  }

  /// Confirm, then drop the attachment from the note and delete its file
  /// (there is no undo — the binary is gone).
  Future<void> _removeAttachment(NoteAttachment attachment) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove attachment?'),
        content: Text('"${attachment.name}" will be deleted from this note.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _note = _note.copyWith(
        attachments:
            _note.attachments.where((a) => a.id != attachment.id).toList()));
    _dirty = true;
    _metaDirty = true;
    await _flush();
    await ref.read(attachmentStoreProvider).remove(_note.id, attachment);
  }

  @override
  Widget build(BuildContext context) {
    if (!_loaded) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final theme = Theme.of(context);
    final bg = NoteColors.background(_note.color, theme.brightness);
    final onBg = ThemeData.estimateBrightnessForColor(bg) == Brightness.dark
        ? Colors.white
        : const Color(0xFF1E1E22);
    // select() so unrelated settings changes (e.g. the post-sync lastSyncedAt
    // refresh that lands seconds after every autosave) don't rebuild the editor.
    final ruled =
        ref.watch(settingsControllerProvider.select((s) => s.ruledLines));

    final hPad = _hPad(MediaQuery.sizeOf(context).width);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_exitAndPop());
      },
      child: Hero(
        tag: 'note-${_note.id}',
        child: Material(
          color: bg,
          // Esc = the back button (same PopScope exit path, so edits are
          // flushed / empty drafts discarded); Ctrl/⌘+S saves immediately.
          // Autofocus the scope unless the body editor will take focus
          // itself, so the shortcuts work before anything is clicked.
          child: KeyboardShortcutScope(
            autofocus: !(widget.isNew && !_note.isChecklist),
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () =>
                  Navigator.of(context).maybePop(),
              primaryShortcut(LogicalKeyboardKey.keyS): () =>
                  unawaited(_flush()),
            },
            child: Scaffold(
            backgroundColor: bg,
            appBar: AppBar(
              backgroundColor: bg,
              foregroundColor: onBg,
              leading: BackButton(
                color: onBg,
                onPressed: _exitAndPop,
              ),
              actions: [
                IconButton(
                  tooltip: 'Attach',
                  icon: Icon(Icons.attach_file, color: onBg),
                  onPressed: _addAttachment,
                ),
                IconButton(
                  tooltip: _note.pinned ? 'Unpin' : 'Pin',
                  icon: Icon(
                    _note.pinned
                        ? Icons.push_pin
                        : Icons.push_pin_outlined,
                    color: onBg,
                  ),
                  onPressed: _togglePin,
                ),
                IconButton(
                  tooltip: 'Color',
                  icon: Icon(Icons.palette_outlined, color: onBg),
                  onPressed: _pickColor,
                ),
                PopupMenuButton<String>(
                  icon: Icon(Icons.more_vert, color: onBg),
                  onSelected: (value) {
                    switch (value) {
                      case 'add_title':
                        setState(() => _showTitle = true);
                      case 'reminder':
                        _openReminder();
                      case 'share':
                        _share();
                      case 'archive':
                        _archive();
                      case 'delete':
                        _delete();
                    }
                  },
                  itemBuilder: (context) => [
                    if (!_showTitle)
                      const PopupMenuItem(
                        value: 'add_title',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.title),
                          title: Text('Add title'),
                        ),
                      ),
                    // Reminders only fire for active notes.
                    if (!_note.isArchived)
                      PopupMenuItem(
                        value: 'reminder',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(_note.hasReminder
                              ? Icons.notifications_active_outlined
                              : Icons.notifications_outlined),
                          title: Text(_note.hasReminder
                              ? 'Edit reminder…'
                              : 'Reminder…'),
                        ),
                      ),
                    const PopupMenuItem(
                      value: 'share',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.share_outlined),
                        title: Text('Share'),
                      ),
                    ),
                    if (!widget.isNew)
                      const PopupMenuItem(
                        value: 'archive',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.archive_outlined),
                          title: Text('Archive'),
                        ),
                      ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(Icons.delete_outline),
                        title: Text('Delete'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            body: Column(
              children: [
                // Title is a fixed header (it doesn't scroll with the body) so
                // the body editor below can own its own scroll.
                if (_showTitle)
                  Padding(
                    padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 0),
                    child: _titleField(theme, onBg),
                  ),
                Expanded(
                  child: _note.isChecklist
                      // Checklist rows are individual TextFields; a normal
                      // scroll view with the footer inline is fine here.
                      ? SingleChildScrollView(
                          padding: EdgeInsets.fromLTRB(hPad, 8, hPad,
                              24 + MediaQuery.viewPaddingOf(context).bottom),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              ChecklistBody(
                                items: _note.items,
                                onBg: onBg,
                                onChanged: _updateItems,
                                newItem: _newItem,
                              ),
                              if (_note.hasAttachments) ...[
                                const SizedBox(height: 24),
                                AttachmentSection(
                                  noteId: _note.id,
                                  attachments: _note.attachments,
                                  store: ref.read(attachmentStoreProvider),
                                  onBg: onBg,
                                  onRemove: _removeAttachment,
                                ),
                              ],
                              const SizedBox(height: 24),
                              _metadata(theme, onBg),
                            ],
                          ),
                        )
                      // The Fleather editor owns its scroll (scrollable: true)
                      // so Android selection drag-to-extend works natively, and
                      // the ruled lines fill + scroll with the viewport.
                      : _noteBody(theme, onBg, ruled, hPad),
                ),
                // Notes: pin attachments + the created/edited line as a footer so
                // they stay visible (the editor above scrolls independently).
                if (!_note.isChecklist) _noteFooter(theme, onBg, hPad),
                // Formatting toolbar — notes only, shown while the body is focused.
                if (!_note.isChecklist && _bodyFocus.hasFocus)
                  _formattingBar(onBg, bg, hPad),
              ],
            ),
          ),
          ),
        ),
      ),
    );
  }

  /// Small muted footer showing when the note was created and last edited.
  Widget _metadata(ThemeData theme, Color onBg) {
    return Text(
      'Created ${fullDate(_note.createdAt)} · Edited ${relativeTime(_note.updatedAt)}',
      style: theme.textTheme.bodySmall
          ?.copyWith(color: onBg.withValues(alpha: 0.5)),
    );
  }

  Widget _titleField(ThemeData theme, Color onBg) {
    final required = _note.isChecklist && !_note.hasTitle;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: _titleController,
        onChanged: (_) => _scheduleSave(),
        textCapitalization: TextCapitalization.sentences,
        spellCheckConfiguration: _spellCheck,
        style: theme.textTheme.headlineSmall
            ?.copyWith(color: onBg, fontWeight: FontWeight.w700),
        decoration: AppTheme.inlineDecoration(
          hintText: _note.isChecklist ? 'Title (required)' : 'Title',
          hintStyle: theme.textTheme.headlineSmall?.copyWith(
            color: required
                ? theme.colorScheme.error.withValues(alpha: 0.8)
                : onBg.withValues(alpha: 0.4),
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  /// Pinned footer for a note: attachments + the created/edited line. Kept out
  /// of the editor's scroll so it never scrolls off / gets clipped (the bug
  /// where the metadata was cut off at the bottom in view mode).
  Widget _noteFooter(ThemeData theme, Color onBg, double hPad) {
    // Clear the Android system nav bar when the keyboard/toolbar isn't up.
    final bottomInset =
        _bodyFocus.hasFocus ? 0.0 : MediaQuery.viewPaddingOf(context).bottom;
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 8 + bottomInset),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_note.hasAttachments) ...[
            AttachmentSection(
              noteId: _note.id,
              attachments: _note.attachments,
              store: ref.read(attachmentStoreProvider),
              onBg: onBg,
              onRemove: _removeAttachment,
            ),
            const SizedBox(height: 12),
          ],
          _metadata(theme, onBg),
        ],
      ),
    );
  }

  Widget _noteBody(ThemeData theme, Color onBg, bool ruled, double hPad) {
    final baseStyle = theme.textTheme.bodyLarge!
        .copyWith(color: onBg, height: _bodyLineHeightFactor);
    final padding = EdgeInsets.fromLTRB(hPad, 8, hPad, 24);

    // DefaultTextStyle drives FleatherEditor's base paragraph style (it derives
    // its theme from the ambient text style), so this sets the body font/colour.
    // scrollable: true → the editor owns its scroll, which is what makes
    // long-press-drag selection (and edge auto-scroll) work on Android.
    final fleatherEditor = FleatherEditor(
      controller: _body!,
      focusNode: _bodyFocus,
      scrollController: _bodyScroll,
      scrollable: true,
      autofocus: widget.isNew,
      padding: padding,
      spellCheckConfiguration: _spellCheck,
    );

    // On ruled paper the text must sit on a uniform line grid. Fleather's
    // fallback theme otherwise forces paragraph line-height to 1.3 (not our
    // 1.4) and wraps every paragraph in VerticalSpacing(top: 6, bottom: 10) —
    // so text starts 6px low and each paragraph break drifts ~16px off the
    // grid, overlapping the rules. Override the paragraph block to use our line
    // height with no extra spacing so paragraphs land exactly on the grid the
    // painter draws. (Plain notes keep Fleather's default comfortable spacing.)
    final Widget body = ruled
        ? Builder(
            builder: (context) {
              final base = FleatherThemeData.fallback(context);
              return FleatherTheme(
                data: base.copyWith(
                  paragraph: TextBlockTheme(
                    style: baseStyle,
                    spacing: const VerticalSpacing.zero(),
                  ),
                ),
                child: fleatherEditor,
              );
            },
          )
        : fleatherEditor;

    final editor = DefaultTextStyle(style: baseStyle, child: body);

    // "Note" placeholder, shown only while the document is empty. Aligned to
    // where the editor's text starts (its content padding).
    final hint = Positioned(
      left: padding.left,
      top: padding.top,
      child: ListenableBuilder(
        listenable: _body!,
        builder: (context, _) {
          // An empty Parchment document is a single '\n' (length 1) — checking
          // the length avoids materializing the full plain text per keystroke.
          if (_body!.document.length > 1) {
            return const SizedBox.shrink();
          }
          return IgnorePointer(
            child: Text('Note',
                style: baseStyle.copyWith(color: onBg.withValues(alpha: 0.4))),
          );
        },
      ),
    );

    final stacked = Stack(children: [editor, hint]);
    if (!ruled) return stacked;

    // Ruled "paper" lines behind the text, filling the whole editor viewport.
    // Spacing equals the editor's *actual* rendered line height (measured the
    // way Fleather lays out a line, not fontSize×height, so rules don't drift),
    // and the grid is offset by the editor's scroll position ([_bodyScroll]) so
    // the lines scroll with — and stay aligned to — the text. Inset to match
    // the editor's horizontal text padding.
    final lineHeight = _measuredLineHeight(context, baseStyle);
    return Stack(
      children: [
        Positioned.fill(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: padding.left),
            child: CustomPaint(
              painter: RuledLinesPainter(
                lineHeight: lineHeight,
                color: onBg.withValues(alpha: 0.12),
                scroll: _bodyScroll,
                topPadding: padding.top,
              ),
            ),
          ),
        ),
        stacked,
      ],
    );
  }

  /// The exact rendered height of one body line, measured the way Fleather lays
  /// out a paragraph: a strut with `forceStrutHeight` plus the ambient text
  /// scaler (see text_line.dart in the fleather package). Computing this rather
  /// than `fontSize × height` is what keeps the ruled lines from drifting — the
  /// naive product overestimates the real metric by a fraction of a pixel per
  /// line, which accumulates into visible overlap further down the page.
  double _measuredLineHeight(BuildContext context, TextStyle style) {
    final painter = TextPainter(
      text: TextSpan(text: 'Ag', style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      strutStyle: StrutStyle.fromTextStyle(style, forceStrutHeight: true),
    )..layout();
    final height = painter.height;
    painter.dispose();
    return height;
  }

  /// Native OS spell-check (red squiggles + suggestions), enabled only where the
  /// platform actually provides a spell-check service (Android/iOS). On desktop
  /// there is no service, so we pass null (disabled) rather than trip
  /// EditableText's "no spell check service" error.
  SpellCheckConfiguration? get _spellCheck =>
      WidgetsBinding.instance.platformDispatcher.nativeSpellCheckServiceDefined
          ? SpellCheckConfiguration(
              misspelledTextStyle: TextField.materialMisspelledTextStyle,
            )
          : null;

  /// Slim formatting toolbar pinned above the keyboard.
  ///
  /// [TextFieldTapRegion] marks the bar as belonging to the body field, so
  /// tapping a button does NOT blur the editor. [ExcludeFocus] additionally
  /// stops the buttons from grabbing keyboard focus. The [ListenableBuilder]
  /// rebuilds the button states so active formatting is highlighted as the
  /// selection moves.
  Widget _formattingBar(Color onBg, Color bg, double hPad) {
    return TextFieldTapRegion(
      child: ExcludeFocus(
        child: Material(
          color: bg,
          child: Container(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(color: onBg.withValues(alpha: 0.12)),
              ),
            ),
            child: SafeArea(
              top: false,
              // Line the buttons up with the (centred) text column.
              minimum: EdgeInsets.only(left: hPad - 20),
              child: ListenableBuilder(
                listenable: _body!,
                builder: (context, _) => Row(
                  children: [
                    _fmtButton(onBg, Icons.format_bold, 'Bold',
                        _hasAttr(ParchmentAttribute.bold),
                        () => _toggleAttr(ParchmentAttribute.bold)),
                    _fmtButton(onBg, Icons.format_italic, 'Italic',
                        _hasAttr(ParchmentAttribute.italic),
                        () => _toggleAttr(ParchmentAttribute.italic)),
                    _fmtButton(onBg, Icons.format_underlined, 'Underline',
                        _hasAttr(ParchmentAttribute.underline),
                        () => _toggleAttr(ParchmentAttribute.underline)),
                    _fmtButton(onBg, Icons.format_list_bulleted, 'Bullet',
                        _hasAttr(ParchmentAttribute.ul),
                        () => _toggleAttr(ParchmentAttribute.ul)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _fmtButton(
    Color onBg,
    IconData icon,
    String tooltip,
    bool active,
    VoidCallback onPressed,
  ) {
    return IconButton(
      tooltip: tooltip,
      isSelected: active,
      icon: Icon(icon,
          color: active ? onBg : onBg.withValues(alpha: 0.6)),
      onPressed: onPressed,
    );
  }
}
