import '../../session_hud/command_registry.dart';
import 'shortcut_constants.dart';
import 'shortcut_utils.dart';

/// Marker for the union of [KeyboardShortcutActionEntry] /
/// [KeyboardShortcutActionSubgroup] — anything a top-level
/// [KeyboardShortcutActionGroup] can directly contain. Sealed so renderers
/// and filters can `switch` on it without a default branch.
sealed class KeyboardShortcutActionGroupChild {
  const KeyboardShortcutActionGroupChild();
}

/// One configurable action — id + i18n key for its label.
class KeyboardShortcutActionEntry extends KeyboardShortcutActionGroupChild {
  final String id;
  final String labelKey;
  const KeyboardShortcutActionEntry(this.id, this.labelKey);
}

/// A nested subgroup (e.g. "View Mode" under "Display"). Renders with extra
/// indent so its items are visually distinguished from the parent group's
/// direct items.
class KeyboardShortcutActionSubgroup extends KeyboardShortcutActionGroupChild {
  final String titleKey;
  final List<KeyboardShortcutActionEntry> entries;
  const KeyboardShortcutActionSubgroup(this.titleKey, this.entries);
}

/// A top-level group ("Display", "Keyboard", "Chat", …). `children` is an
/// *ordered* mix of direct entries and subgroups, so layouts like
/// "subgroups first → direct items → trailing subgroup" — exactly the
/// shape `_DisplayMenu` uses (Privacy mode lives after the cursor / display
/// toggles direct items) — are first-class instead of needing a wrapper
/// "Display Settings" subgroup just to insert the items.
class KeyboardShortcutActionGroup {
  final String titleKey;
  final List<KeyboardShortcutActionGroupChild> children;
  const KeyboardShortcutActionGroup(this.titleKey, this.children);
}

/// Canonical action group definitions used by both the desktop and mobile
/// configuration pages, generated directly from the Single-Source
/// [SessionCommandRegistry] so the HUD, Command Palette, shortcut hints, and
/// settings page always stay aligned on the same mental-model taxonomy.
final List<KeyboardShortcutActionGroup> kKeyboardShortcutActionGroups =
    SessionCommandRegistry.buildShortcutActionGroups();

/// Walk the (filtered or unfiltered) group tree and yield every
/// [KeyboardShortcutActionEntry], regardless of whether it sits as a direct
/// child of a top-level group or inside a subgroup. Useful for label
/// lookups, ghost-action tests, and any consumer that just wants the flat
/// list of action ids.
Iterable<KeyboardShortcutActionEntry> allActionEntries(
  Iterable<KeyboardShortcutActionGroup> groups,
) sync* {
  for (final group in groups) {
    for (final child in group.children) {
      switch (child) {
        case KeyboardShortcutActionEntry():
          yield child;
        case KeyboardShortcutActionSubgroup():
          yield* child.entries;
      }
    }
  }
}

/// Return [kKeyboardShortcutActionGroups] with actions that aren't supported
/// on the current platform stripped out. Subgroups whose every entry was
/// filtered are dropped; top-level groups whose every child (direct entry
/// or subgroup) was dropped are themselves dropped.
///
/// Mirrors the capability flags used by [filterDefaultBindingsForPlatform]
/// so the configuration UI shows only what the matcher can actually
/// dispatch on this platform.
///
/// Note: callers should still walk the unfiltered
/// [kKeyboardShortcutActionGroups] for label lookups (e.g. conflict
/// warnings about a stale cross-platform binding), so an action bound on
/// desktop and carried over to mobile still has a human-readable name in
/// dialogs.
List<KeyboardShortcutActionGroup> filterKeyboardShortcutActionGroupsForPlatform(
  ShortcutPlatformCapabilities cap,
) {
  bool allowed(String id) {
    if (cap.excludedActions.contains(id)) return false;
    if (!cap.includeFullscreenShortcut &&
        id == kShortcutActionToggleFullscreen) {
      return false;
    }
    if (!cap.includeScreenshotShortcut && id == kShortcutActionScreenshot) {
      return false;
    }
    if (!cap.includeRelativeMouseModeShortcut &&
        id == kShortcutActionToggleRelativeMouseMode) {
      return false;
    }
    if (!cap.includeTabShortcuts && isSwitchTabShortcutAction(id)) return false;
    if (!cap.includeToolbarShortcut && id == kShortcutActionToggleToolbar) {
      return false;
    }
    if (!cap.includeCloseTabShortcut && id == kShortcutActionCloseTab) {
      return false;
    }
    if (!cap.includeSwitchSidesShortcut && id == kShortcutActionSwitchSides) {
      return false;
    }
    if (!cap.includeRecordingShortcut && id == kShortcutActionToggleRecording) {
      return false;
    }
    if (!cap.includeResetCanvasShortcut && id == kShortcutActionResetCanvas) {
      return false;
    }
    if (!cap.includePinToolbarShortcut && id == kShortcutActionPinToolbar) {
      return false;
    }
    if (!cap.includeViewModeShortcut &&
        (id == kShortcutActionViewModeOriginal ||
            id == kShortcutActionViewModeAdaptive ||
            id == kShortcutActionViewModeCustom)) {
      return false;
    }
    if (!cap.includeVoiceCallShortcut && id == kShortcutActionToggleVoiceCall) {
      return false;
    }
    return true;
  }

  final out = <KeyboardShortcutActionGroup>[];
  for (final group in kKeyboardShortcutActionGroups) {
    final filteredChildren = <KeyboardShortcutActionGroupChild>[];
    for (final child in group.children) {
      switch (child) {
        case KeyboardShortcutActionEntry():
          if (allowed(child.id)) filteredChildren.add(child);
        case KeyboardShortcutActionSubgroup():
          final entries =
              child.entries.where((e) => allowed(e.id)).toList();
          if (entries.isNotEmpty) {
            filteredChildren.add(
                KeyboardShortcutActionSubgroup(child.titleKey, entries));
          }
      }
    }
    if (filteredChildren.isNotEmpty) {
      out.add(KeyboardShortcutActionGroup(group.titleKey, filteredChildren));
    }
  }
  return out;
}
