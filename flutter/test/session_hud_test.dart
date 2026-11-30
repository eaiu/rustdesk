import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/session_hud/capability_store.dart';
import 'package:flutter_hbb/common/session_hud/command_registry.dart';
import 'package:flutter_hbb/common/session_hud/hud_visibility.dart';
import 'package:flutter_hbb/common/session_hud/hud_widgets.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_actions.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show
        shouldMobileDisableAndroidSoftKeyboardOnHide,
        shouldMobileFocusHiddenSoftKeyboard;
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/model.dart' show ConnType;
import 'package:flutter_hbb/models/platform_model.dart';

class _HudTestBinding extends Fake implements RustdeskImpl {
  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  int versionToNumber({required String v, dynamic hint}) {
    final parts = v.split('.');
    int out = 0;
    for (var i = 0; i < 3; i++) {
      final n = i < parts.length ? (int.tryParse(parts[i]) ?? 0) : 0;
      out = out * 1000 + n;
    }
    return out;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    platformFFI.setBindingForTesting(_HudTestBinding());
  });

  group('HudVisibilityMachine', () {
    test('maps legacy pin/collapse/hide flags to single valid state', () {
      expect(
        HudVisibilityMachine.fromLegacyFlags(
            pin: true, collapse: true, hide: true),
        HudVisibilityState.zenHidden,
      );
      expect(
        HudVisibilityMachine.fromLegacyFlags(
            pin: true, collapse: true, hide: false),
        HudVisibilityState.collapsedPill,
      );
      expect(
        HudVisibilityMachine.fromLegacyFlags(
            pin: true, collapse: false, hide: false),
        HudVisibilityState.expandedPinned,
      );
      expect(
        HudVisibilityMachine.fromLegacyFlags(
            pin: false, collapse: false, hide: false),
        HudVisibilityState.expandedTransient,
      );
    });

    test('auto-collapse only fires in expandedTransient when idle over canvas',
        () {
      expect(
        HudVisibilityMachine.onAutoCollapseTimeout(
          HudVisibilityState.expandedTransient,
          hasOpenSurface: false,
          isDragging: false,
          cursorOverCanvas: true,
        ),
        HudVisibilityState.collapsedPill,
      );
      // Opening a Tier 2 popover pauses auto-collapse.
      expect(
        HudVisibilityMachine.onAutoCollapseTimeout(
          HudVisibilityState.expandedTransient,
          hasOpenSurface: true,
          isDragging: false,
          cursorOverCanvas: true,
        ),
        HudVisibilityState.expandedTransient,
      );
      // Pinned state never auto-collapses.
      expect(
        HudVisibilityMachine.onAutoCollapseTimeout(
          HudVisibilityState.expandedPinned,
          hasOpenSurface: false,
          isDragging: false,
          cursorOverCanvas: true,
        ),
        HudVisibilityState.expandedPinned,
      );
    });
  });

  group('Corner exclusion & Priority+ dynamic overflow', () {
    test('clamps docked HUD away from 64px screen corners', () {
      final minClamped = clampHudFractionWithCornerExclusion(
        fraction: 0.0,
        parentExtent: 1200,
        hudExtent: 400,
        cornerMarginPx: 64,
      );
      final maxClamped = clampHudFractionWithCornerExclusion(
        fraction: 1.0,
        parentExtent: 1200,
        hudExtent: 400,
        cornerMarginPx: 64,
      );
      expect(minClamped, greaterThanOrEqualTo(64 / 800 - 1e-6));
      expect(maxClamped, lessThanOrEqualTo(1 - 64 / 800 + 1e-6));
    });

    test('Priority+ admits high-priority items and preserves visual order', () {
      final items = const [
        PriorityHudItem(item: 'display', priority: 1, extent: 80, order: 0),
        PriorityHudItem(item: 'control', priority: 1, extent: 80, order: 1),
        PriorityHudItem(item: 'channels', priority: 2, extent: 80, order: 2),
        PriorityHudItem(item: 'tools', priority: 3, extent: 80, order: 3),
        PriorityHudItem(item: 'collab', priority: 3, extent: 80, order: 4),
        PriorityHudItem(item: 'security', priority: 3, extent: 80, order: 5),
      ];

      final wide = computePriorityOverflow(
        items: items,
        availableExtent: 600,
        overflowTriggerExtent: 40,
        gap: 4,
      );
      expect(wide.visible, hasLength(6));
      expect(wide.overflow, isEmpty);

      final narrow = computePriorityOverflow(
        items: items,
        availableExtent: 295,
        overflowTriggerExtent: 40,
        gap: 4,
      );
      expect(narrow.visible, ['display', 'control', 'channels']);
      expect(narrow.overflow, ['tools', 'collab', 'security']);
    });
  });

  group('Single-Source Command Registry & Capability Rules', () {
    test('shortcut settings groups contain all 55 unique shortcut actions', () {
      final entries = allActionEntries(kKeyboardShortcutActionGroups).toList();
      final ids = entries.map((e) => e.id).toSet();
      expect(ids.length, entries.length,
          reason: 'duplicate shortcut action ID in registry');
      expect(ids.length, 55);
    });

    test('Hide vs Disable-with-reason preserves spatial memory cleanly', () {
      const viewOnlySnap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        viewOnly: true,
        keyboardEnabled: true,
        permClipboard: true,
        permAudio: true,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: [
          ['mag', 'privacy_mode_impl_mag_tip'],
        ],
      );

      final disableClip = SessionCommandRegistry.byId(
        kShortcutActionToggleDisableClipboard,
      )!
          .evaluate(viewOnlySnap);
      expect(disableClip, isA<CommandDisabled>());
      final dis = disableClip as CommandDisabled;
      expect(dis.reasonKey, 'Unavailable in View Mode');
      expect(dis.quickFixCommandId, kShortcutActionToggleViewOnly);

      // ViewCamera hides input/control commands completely.
      const camSnap = SessionCapabilitySnapshot(
        connType: ConnType.viewCamera,
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleViewOnly)!
            .evaluate(camSnap),
        isA<CommandHidden>(),
      );

      // Revoked privacy permission disables turning ON, but keeps turning OFF
      // enabled if privacy screen is already active.
      const revokedOff = SessionCapabilitySnapshot(
        supportsPrivacyModeFeature: true,
        permPrivacyMode: false,
        privacyModeActive: '',
        privacyModeImpls: [
          ['mag', 'privacy_mode_impl_mag_tip'],
        ],
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionPrivacyMode1)!
            .evaluate(revokedOff),
        isA<CommandDisabled>(),
      );

      const revokedActive = SessionCapabilitySnapshot(
        supportsPrivacyModeFeature: true,
        permPrivacyMode: false,
        privacyModeActive: 'mag',
        privacyModeImpls: [
          ['mag', 'privacy_mode_impl_mag_tip'],
        ],
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionPrivacyMode1)!
            .evaluate(revokedActive),
        isA<CommandAvailable>(),
      );
    });

    test('computeActiveStatusBadges surfaces all critical active modes', () {
      const snap = SessionCapabilitySnapshot(
        isDesktopClient: true,
        isRecording: true,
        voiceCallStatus: VoiceCallStatus.connected,
        privacyModeActive: 'mag',
        relativeMouseMode: true,
        viewOnly: true,
        blockInput: true,
        muted: true,
        disableClipboard: true,
        shortcutsPassThrough: true,
      );
      final badges = computeActiveStatusBadges(snap);
      final ids = badges.map((b) => b.id).toList();
      expect(
        ids,
        [
          'recording',
          'voice_call',
          'privacy_mode',
          'relative_mouse',
          'view_only',
          'block_input',
          'muted',
          'pass_through',
        ],
      );
      // Desktop relative mouse badge stays click-through to avoid stealing pointer.
      expect(
        badges.firstWhere((b) => b.id == 'relative_mouse').clickThroughOnly,
        isTrue,
      );
    });

    test('Command Palette search supports cross-language aliases & sorts available first',
        () {
      const snap = SessionCapabilitySnapshot(
        viewOnly: true,
        permAudio: true,
        permClipboard: true,
        keyboardEnabled: true,
      );
      final muteHits = SessionCommandRegistry.search('静音', snap);
      expect(
        muteHits.any((m) => m.descriptor.id == kShortcutActionToggleMute),
        isTrue,
      );

      final allHits = SessionCommandRegistry.search('', snap);
      final firstDisabledIdx =
          allHits.indexWhere((m) => m.availability is CommandDisabled);
      final lastAvailableIdx =
          allHits.lastIndexWhere((m) => m.availability is CommandAvailable);
      if (firstDisabledIdx != -1) {
        expect(lastAvailableIdx, lessThan(firstDisabledIdx));
      }
    });
  });

  group('HUD Widgets (zero-emoji vector iconography & escape hatch)', () {
    testWidgets('HudActiveBadgesStrip triggers 1-click exit and +N overflow',
        (tester) async {
      final tapped = <String>[];
      var overflowTapped = false;
      final badges = computeActiveStatusBadges(
        const SessionCapabilitySnapshot(
          isRecording: true,
          muted: true,
          viewOnly: true,
          privacyModeActive: 'mag',
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HudActiveBadgesStrip(
              badges: badges,
              maxVisible: 2,
              onTapBadge: (b) => tapped.add(b.id),
              onTapOverflowCount: () => overflowTapped = true,
            ),
          ),
        ),
      );

      expect(find.text('+2'), findsOneWidget);
      expect(find.byIcon(Icons.fiber_manual_record), findsOneWidget);

      await tester.tap(find.byIcon(Icons.fiber_manual_record));
      await tester.pump();
      expect(tapped, ['recording']);

      await tester.tap(find.text('+2'));
      await tester.pump();
      expect(overflowTapped, isTrue);
    });

    testWidgets('HudRelativeMouseEscapePill is IgnorePointer with exit hint',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HudRelativeMouseEscapePill(
              shortcutHint: 'Cmd+Option+Shift+R',
            ),
          ),
        ),
      );

      expect(find.byType(IgnorePointer), findsWidgets);
      expect(find.byIcon(Icons.gamepad_outlined), findsOneWidget);
      expect(
        find.textContaining('Cmd+Option+Shift+R / Alt+Tab'),
        findsOneWidget,
      );
    });

    testWidgets('HudCommandPaletteDialog filters live and dismisses on Esc',
        (tester) async {
      final store = SessionCapabilityStore('test-palette');
      store.snapshot.value = const SessionCapabilitySnapshot(
        isDesktopClient: true,
        permAudio: true,
      );
      var closed = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HudCommandPaletteDialog(
              store: store,
              contextFactory: ({dismissAfter = false}) =>
                  throw UnimplementedError(),
              onClose: () => closed = true,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), 'mute');
      await tester.pump();
      expect(find.text('Mute'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closed, isTrue);
      store.dispose();
    });
  });

  group('Mobile soft keyboard & overlay dialog coordination', () {
    test('prevents hidden editor focus steal while a dialog or palette is open',
        () {
      expect(
        shouldMobileFocusHiddenSoftKeyboard(
          showEdit: true,
          hasActiveDialog: false,
          hudAllowsSoftKeyboard: false,
        ),
        isTrue,
      );
      expect(
        shouldMobileFocusHiddenSoftKeyboard(
          showEdit: true,
          hasActiveDialog: true,
          hudAllowsSoftKeyboard: false,
        ),
        isFalse,
      );
      expect(
        shouldMobileFocusHiddenSoftKeyboard(
          showEdit: true,
          hasActiveDialog: false,
          hudAllowsSoftKeyboard: true,
        ),
        isFalse,
      );
      expect(
        shouldMobileFocusHiddenSoftKeyboard(
          showEdit: false,
          hasActiveDialog: false,
          hudAllowsSoftKeyboard: false,
        ),
        isFalse,
      );

      expect(
        shouldMobileDisableAndroidSoftKeyboardOnHide(
          openingSoftKeyboard: false,
          hasChatOverlay: false,
          hasActiveDialog: false,
          hudAllowsSoftKeyboard: false,
          peerReady: true,
        ),
        isTrue,
      );
      expect(
        shouldMobileDisableAndroidSoftKeyboardOnHide(
          openingSoftKeyboard: true,
          hasChatOverlay: false,
          hasActiveDialog: false,
          hudAllowsSoftKeyboard: false,
          peerReady: true,
        ),
        isFalse,
      );
      expect(
        shouldMobileDisableAndroidSoftKeyboardOnHide(
          openingSoftKeyboard: false,
          hasChatOverlay: false,
          hasActiveDialog: true,
          hudAllowsSoftKeyboard: false,
          peerReady: true,
        ),
        isFalse,
      );
    });

    testWidgets('OverlayDialogManager tracks activeDialogCount reactively',
        (tester) async {
      final dm = OverlayDialogManager();
      final state = OverlayKeyState();
      dm.setOverlayState(state);

      await tester.pumpWidget(
        MaterialApp(
          home: Overlay(key: state.key),
        ),
      );

      expect(dm.hasActiveDialog, isFalse);
      expect(dm.activeDialogCount.value, 0);

      dm.show(
        (setState, close, context) =>
            const CustomAlertDialog(content: SizedBox.shrink()),
        tag: 'privacy-msg',
      );
      await tester.pumpAndSettle();
      expect(dm.hasActiveDialog, isTrue);
      expect(dm.activeDialogCount.value, 1);

      dm.dismissByTag('privacy-msg');
      await tester.pumpAndSettle();
      expect(dm.hasActiveDialog, isFalse);
      expect(dm.activeDialogCount.value, 0);

      dm.show(
        (setState, close, context) =>
            const CustomAlertDialog(content: SizedBox.shrink()),
        tag: 'd1',
      );
      dm.show(
        (setState, close, context) =>
            const CustomAlertDialog(content: SizedBox.shrink()),
        tag: 'd2',
      );
      await tester.pumpAndSettle();
      expect(dm.activeDialogCount.value, 2);

      dm.dismissAll();
      await tester.pumpAndSettle();
      expect(dm.hasActiveDialog, isFalse);
      expect(dm.activeDialogCount.value, 0);
    });
  });
}
