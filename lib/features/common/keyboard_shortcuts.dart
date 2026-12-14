import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// True where the platform's primary shortcut modifier is ⌘ (Apple).
bool get _usesMeta =>
    defaultTargetPlatform == TargetPlatform.macOS ||
    defaultTargetPlatform == TargetPlatform.iOS;

/// A shortcut on the platform's primary modifier: ⌘ on macOS, Ctrl elsewhere.
SingleActivator primaryShortcut(LogicalKeyboardKey key) =>
    SingleActivator(key, meta: _usesMeta, control: !_usesMeta);

/// Whether keyboard focus is currently inside an editable text field.
bool isTextInputFocused() {
  final context = FocusManager.instance.primaryFocus?.context;
  if (context == null) return false;
  return context.widget is EditableText ||
      context.findAncestorWidgetOfExactType<EditableText>() != null;
}

/// Screen-level keyboard shortcuts.
///
/// A plain [Focus] (rather than [CallbackShortcuts]) so bare-character
/// bindings listed in [skipWhileTyping] (e.g. `/`) fall through to a focused
/// text field instead of being swallowed — the key event bubbles here from
/// the focused descendant first, and returning `ignored` lets the field type
/// the character. Modifier chords (Ctrl/⌘+…) and Esc always fire.
///
/// [autofocus] makes the scope itself take focus when nothing else on the
/// route has it, so shortcuts work before the user clicks anything.
class KeyboardShortcutScope extends StatelessWidget {
  const KeyboardShortcutScope({
    super.key,
    required this.bindings,
    required this.child,
    this.skipWhileTyping = const {},
    this.focusNode,
    this.autofocus = false,
  });

  final Map<ShortcutActivator, VoidCallback> bindings;
  final Set<ShortcutActivator> skipWhileTyping;
  final FocusNode? focusNode;
  final bool autofocus;
  final Widget child;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    for (final entry in bindings.entries) {
      if (!entry.key.accepts(event, HardwareKeyboard.instance)) continue;
      if (skipWhileTyping.contains(entry.key) && isTextInputFocused()) {
        return KeyEventResult.ignored;
      }
      // Holding a chord auto-repeats; act once per press (holding Ctrl/⌘+N
      // must not open a stack of editors) but still consume the repeats.
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      entry.value();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: focusNode,
      autofocus: autofocus,
      // Not a visible control — keep it out of Tab traversal.
      skipTraversal: true,
      debugLabel: 'KeyboardShortcutScope',
      onKeyEvent: _onKey,
      child: child,
    );
  }
}
