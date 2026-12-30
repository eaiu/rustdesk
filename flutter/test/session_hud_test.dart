import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/session_hud/capability_store.dart';
import 'package:flutter_hbb/common/session_hud/command_registry.dart';
import 'package:flutter_hbb/common/session_hud/hud_visibility.dart';
import 'package:flutter_hbb/common/session_hud/hud_widgets.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/widgets/keyboard_shortcuts/shortcut_actions.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/generated_bridge.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart'
    show
        computeKeyHelpBarPadding,
        shouldMobileDisableAndroidSoftKeyboardOnHide,
        shouldMobileFocusHiddenSoftKeyboard;
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart'
    show
        CanvasModel,
        ConnType,
        ElevationModel,
        FFI,
        FfiModel,
        QualityMonitorModel,
        RecordingModel,
        Resolution,
        computeMobileCanvasAdjustY,
        computeMobileCanvasSize,
        isMobileKeyHelpAtTop;
import 'package:flutter_hbb/models/platform_model.dart';
import 'package:uuid/uuid.dart';

class _HudFakeFFI extends Fake implements FFI {
  @override
  bool closed = false;
  @override
  final String id;
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  ConnType connType = ConnType.defaultConn;
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));
  @override
  late final ElevationModel elevationModel = ElevationModel(WeakReference(this));
  @override
  late final QualityMonitorModel qualityMonitorModel =
      QualityMonitorModel(WeakReference(this));
  @override
  late final RecordingModel recordingModel = RecordingModel(WeakReference(this));
  @override
  late final InputModel inputModel = InputModel(WeakReference(this));
  @override
  late final ChatModel chatModel = ChatModel(WeakReference(this));
  @override
  late final OverlayDialogManager dialogManager = OverlayDialogManager();

  _HudFakeFFI(this.id);
}

class _HudTestBinding extends Fake implements RustdeskImpl {
  final List<(String implKey, bool on)> privacyToggleCalls = [];
  final List<String> optionToggleCalls = [];
  String mainDisplayJson = '';

  @override
  String translate(
          {required String name, required String locale, dynamic hint}) =>
      name;

  @override
  String mainGetLocalOption({required String key, dynamic hint}) => '';

  @override
  String mainGetUserDefaultOption({required String key, dynamic hint}) => '';

  @override
  String mainGetPeerOptionSync(
          {required String id, required String key, dynamic hint}) =>
      '';

  @override
  String mainGetMainDisplay({dynamic hint}) => mainDisplayJson;

  @override
  String mainSupportedInputSource({dynamic hint}) => '';

  @override
  String mainGetInputSource({dynamic hint}) => '';

  @override
  bool mainHasFileClipboard({dynamic hint}) => true;

  @override
  bool mainCurrentIsWayland({dynamic hint}) => false;

  @override
  bool isDisableAccount({dynamic hint}) => false;

  @override
  int peerGetSessionsCount(
          {required String id, required int connType, dynamic hint}) =>
      1;

  @override
  bool sessionIsMultiUiSession({required UuidValue sessionId, dynamic hint}) =>
      false;

  @override
  bool sessionIsKeyboardModeSupported(
          {required UuidValue sessionId,
          required String mode,
          dynamic hint}) =>
      true;

  @override
  bool sessionGetToggleOptionSync(
          {required UuidValue sessionId, required String arg, dynamic hint}) =>
      false;

  @override
  String? sessionGetCommonSync(
          {required UuidValue sessionId,
          required String key,
          required String param,
          dynamic hint}) =>
      '';

  @override
  String? sessionGetReverseMouseWheelSync(
          {required UuidValue sessionId, dynamic hint}) =>
      '';

  @override
  String? sessionGetDisplaysAsIndividualWindows(
          {required UuidValue sessionId, dynamic hint}) =>
      '';

  @override
  String? sessionGetUseAllMyDisplaysForTheRemoteSession(
          {required UuidValue sessionId, dynamic hint}) =>
      '';

  @override
  Future<void> sessionTogglePrivacyMode(
      {required UuidValue sessionId,
      required String implKey,
      required bool on,
      dynamic hint}) async {
    privacyToggleCalls.add((implKey, on));
  }

  @override
  Future<void> sessionToggleOption(
      {required UuidValue sessionId,
      required String value,
      dynamic hint}) async {
    optionToggleCalls.add(value);
  }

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

      expect(find.text('+1'), findsOneWidget);
      expect(find.byIcon(Icons.fiber_manual_record), findsOneWidget);

      await tester.tap(find.byIcon(Icons.fiber_manual_record));
      await tester.pump();
      expect(tapped, ['recording']);

      await tester.tap(find.text('+1'));
      await tester.pump();
      expect(overflowTapped, isTrue);
    });

    testWidgets('HudRelativeMouseEscapePill is IgnorePointer with OS exit hints',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HudRelativeMouseEscapePill(
              shortcutHint: 'Cmd+Option+Shift+R',
              isMacOSOverride: true,
            ),
          ),
        ),
      );

      expect(find.byType(IgnorePointer), findsWidgets);
      expect(find.byIcon(Icons.gamepad_outlined), findsOneWidget);
      expect(
        find.textContaining('Cmd+Option+Shift+R / Cmd+G / Cmd+Tab'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HudRelativeMouseEscapePill(
              isMacOSOverride: false,
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Ctrl+Alt / Alt+Tab'),
        findsOneWidget,
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: HudRelativeMouseEscapePill(
              shortcutHint: 'Ctrl+Alt+Shift+R',
              isMacOSOverride: false,
            ),
          ),
        ),
      );
      expect(
        find.textContaining('Ctrl+Alt+Shift+R / Ctrl+Alt / Alt+Tab'),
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

  group('Windows HUD parity', () {
    const win11PrivacyImpls = [
      [kPrivacyModeImplExcludeFromCapture, 'privacy_mode_impl_mag_tip'],
      ['privacy_mode_impl_virtual_display', 'privacy_mode_impl_virtual_display_tip'],
    ];

    test('Windows privacy mode descriptors track active impl and permissions independently',
        () {
      const mode1Active = SessionCapabilitySnapshot(
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: win11PrivacyImpls,
        privacyModeImplsAdvertised: true,
        privacyModeActive: kPrivacyModeImplExcludeFromCapture,
        permPrivacyMode: false,
      );
      final mode1 = SessionCommandRegistry.byId(kShortcutActionPrivacyMode1)!;
      final mode2 = SessionCommandRegistry.byId(kShortcutActionPrivacyMode2)!;

      // Only the active Windows impl reports ON and remains available to turn OFF
      // when remote privacy_mode permission is revoked.
      expect(mode1.valueSummary!(mode1Active), 'ON');
      expect(mode2.valueSummary!(mode1Active), 'OFF');
      expect(mode1.evaluate(mode1Active), isA<CommandAvailable>());
      expect(mode2.evaluate(mode1Active), isA<CommandDisabled>());

      const mode2Active = SessionCapabilitySnapshot(
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: win11PrivacyImpls,
        privacyModeImplsAdvertised: true,
        privacyModeActive: 'privacy_mode_impl_virtual_display',
        permPrivacyMode: false,
      );
      expect(mode1.valueSummary!(mode2Active), 'OFF');
      expect(mode2.valueSummary!(mode2Active), 'ON');
      expect(mode1.evaluate(mode2Active), isA<CommandDisabled>());
      expect(mode2.evaluate(mode2Active), isA<CommandAvailable>());

      // Privacy mode never spawns a standalone floating capsule badge on the canvas.
      for (final activeImpl in const [
        kPrivacyModeImplExcludeFromCapture,
        kPrivacyModeImplMag,
        'privacy_mode_impl_virtual_display',
      ]) {
        final badges = computeActiveStatusBadges(
          SessionCapabilitySnapshot(privacyModeActive: activeImpl),
        );
        expect(badges.where((b) => b.id == 'privacy_mode'), isEmpty);
      }

      // Explicitly empty [] hides privacy mode; legacy absent (unadvertised) falls back.
      const explicitlyEmpty = SessionCapabilitySnapshot(
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: [],
        privacyModeImplsAdvertised: true,
      );
      expect(mode1.evaluate(explicitlyEmpty), isA<CommandHidden>());
      expect(mode2.evaluate(explicitlyEmpty), isA<CommandHidden>());

      const legacyPeer = SessionCapabilitySnapshot(
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: [],
        privacyModeImplsAdvertised: false,
      );
      expect(mode1.evaluate(legacyPeer), isA<CommandAvailable>());
      expect(mode2.evaluate(legacyPeer), isA<CommandHidden>());
    });

    test('Windows privacy mode execution switches and exits active impl cleanly',
        () async {
      final binding = _HudTestBinding();
      platformFFI.setBindingForTesting(binding);
      const peerId = 'win11-privacy-test';
      initSharedStates(peerId);
      final ffi = _HudFakeFFI(peerId);
      final store = SessionCapabilityStore.obtain(peerId);
      addTearDown(() {
        SessionCapabilityStore.release(peerId);
        removeSharedStates(peerId);
      });

      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.version = '1.5.3';
      ffi.ffiModel.pi.features.privacyMode = true;
      ffi.ffiModel.pi.platformAdditions = {
        kPlatformAdditionsSupportedPrivacyModeImpl: win11PrivacyImpls,
      };

      final ctx = SessionCommandContext(id: peerId, ffi: ffi, store: store);

      // Mode 1 on Windows 11 turns ON privacy_mode_impl_exclude_from_capture.
      await SessionCommandRegistry.execute(kShortcutActionPrivacyMode1, ctx);
      expect(binding.privacyToggleCalls.last,
          (kPrivacyModeImplExcludeFromCapture, true));

      // Mode 2 switches to privacy_mode_impl_virtual_display.
      PrivacyModeState.find(peerId).value = kPrivacyModeImplExcludeFromCapture;
      await SessionCommandRegistry.execute(kShortcutActionPrivacyMode2, ctx);
      expect(binding.privacyToggleCalls.last,
          ('privacy_mode_impl_virtual_display', true));

      // Active status badge exit turns OFF Mode 2 even if permission was revoked.
      PrivacyModeState.find(peerId).value = 'privacy_mode_impl_virtual_display';
      ffi.ffiModel.permissions['privacy_mode'] = false;
      await SessionCommandRegistry.execute(kHudCommandExitPrivacyMode, ctx);
      expect(binding.privacyToggleCalls.last,
          ('privacy_mode_impl_virtual_display', false));

      // Mode 2 shortcut on portable Win11 (without virtual display) is a no-op.
      ffi.ffiModel.permissions['privacy_mode'] = true;
      ffi.ffiModel.pi.platformAdditions = {
        kPlatformAdditionsSupportedPrivacyModeImpl: [
          [kPrivacyModeImplExcludeFromCapture, 'privacy_mode_impl_mag_tip'],
        ],
      };
      PrivacyModeState.find(peerId).value = kPrivacyModeImplExcludeFromCapture;
      final beforeCount = binding.privacyToggleCalls.length;
      await SessionCommandRegistry.execute(kShortcutActionPrivacyMode2, ctx);
      expect(binding.privacyToggleCalls.length, beforeCount);
    });

    test('Windows-only session features evaluate accurately by capability', () {
      const winPeer = SessionCapabilitySnapshot(
        isDesktopClient: true,
        isWindowsClient: true,
        peerPlatform: kPeerPlatformWindows,
        peerVersion: '1.5.3',
        sasEnabled: true,
        showElevationRequest: true,
        supportsAmyuniIdd: true,
        amyuniVirtualDisplayCount: 0,
        supportsFileClipboard: true,
        keyboardEnabled: true,
        permBlockInput: true,
        permFile: true,
        permRestart: true,
      );

      expect(
        SessionCommandRegistry.byId(kShortcutActionSendCtrlAltDel)!
            .evaluate(winPeer),
        isA<CommandAvailable>(),
      );
      expect(
        SessionCommandRegistry.byId(kHudCommandRequestElevation)!
            .evaluate(winPeer),
        isA<CommandAvailable>(),
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleBlockInput)!
            .evaluate(winPeer),
        isA<CommandAvailable>(),
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleEnableFileCopyPaste)!
            .evaluate(winPeer),
        isA<CommandAvailable>(),
      );
      // Amyuni count 0 disables Plug out all; count > 0 enables it.
      expect(
        SessionCommandRegistry.byId(kShortcutActionPlugOutAllVirtualDisplays)!
            .evaluate(winPeer),
        isA<CommandDisabled>(),
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionPlugOutAllVirtualDisplays)!
            .evaluate(const SessionCapabilitySnapshot(
          peerPlatform: kPeerPlatformWindows,
          supportsAmyuniIdd: true,
          amyuniVirtualDisplayCount: 2,
        )),
        isA<CommandAvailable>(),
      );

      // Non-SAS Windows peer hides Ctrl+Alt+Del; macOS peer hides Block input.
      expect(
        SessionCommandRegistry.byId(kShortcutActionSendCtrlAltDel)!.evaluate(
            const SessionCapabilitySnapshot(
                peerPlatform: kPeerPlatformWindows, sasEnabled: false)),
        isA<CommandHidden>(),
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleBlockInput)!.evaluate(
            const SessionCapabilitySnapshot(peerPlatform: kPeerPlatformMacOS)),
        isA<CommandHidden>(),
      );

      // Block user input stays available to unblock even while in View Mode.
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleBlockInput)!.evaluate(
            const SessionCapabilitySnapshot(
          peerPlatform: kPeerPlatformWindows,
          viewOnly: true,
          blockInput: true,
        )),
        isA<CommandAvailable>(),
      );
      expect(
        SessionCommandRegistry.byId(kShortcutActionToggleBlockInput)!.evaluate(
            const SessionCapabilitySnapshot(
          peerPlatform: kPeerPlatformWindows,
          viewOnly: true,
          blockInput: false,
        )),
        isA<CommandDisabled>(),
      );
    });

    testWidgets(
        'Security popover displays all Windows privacy modes with active checkmark and permission feedback',
        (tester) async {
      final binding = _HudTestBinding();
      platformFFI.setBindingForTesting(binding);
      const peerId = 'win11-security-popover';
      initSharedStates(peerId);
      final ffi = _HudFakeFFI(peerId);
      final store = SessionCapabilityStore.obtain(peerId);
      addTearDown(() {
        SessionCapabilityStore.release(peerId);
        removeSharedStates(peerId);
      });

      ffi.ffiModel.pi.platform = kPeerPlatformWindows;
      ffi.ffiModel.pi.features.privacyMode = true;
      ffi.ffiModel.pi.platformAdditions = {
        kPlatformAdditionsSupportedPrivacyModeImpl: win11PrivacyImpls,
      };

      store.snapshot.value = const SessionCapabilitySnapshot(
        isDesktopClient: true,
        isWindowsClient: true,
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: win11PrivacyImpls,
        privacyModeImplsAdvertised: true,
        privacyModeActive: kPrivacyModeImplExcludeFromCapture,
        permPrivacyMode: true,
        showElevationRequest: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: HudDomainPopoverContent(
                domain: CommandDomain.security,
                id: peerId,
                ffi: ffi,
                store: store,
                contextFactory: ({dismissAfter = false}) =>
                    SessionCommandContext(id: peerId, ffi: ffi, store: store),
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('privacy_mode_impl_mag_tip'), findsOneWidget);
      expect(
          find.text('privacy_mode_impl_virtual_display_tip'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
      expect(find.text('Request Elevation'), findsOneWidget);
      expect(find.text('OS Password'), findsOneWidget);

      // Tapping Mode 2 switches privacy mode to virtual display.
      await tester.tap(find.text('privacy_mode_impl_virtual_display_tip'));
      await tester.pump();
      expect(binding.privacyToggleCalls.last,
          ('privacy_mode_impl_virtual_display', true));

      // When permission is revoked while off, show disabled reason instead of empty card.
      store.snapshot.value = const SessionCapabilitySnapshot(
        isDesktopClient: true,
        isWindowsClient: true,
        peerPlatform: kPeerPlatformWindows,
        supportsPrivacyModeFeature: true,
        privacyModeImpls: win11PrivacyImpls,
        privacyModeImplsAdvertised: true,
        privacyModeActive: '',
        permPrivacyMode: false,
      );
      await tester.pump();
      expect(find.text('Disabled by remote permissions'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsNothing);
    });
  });

  group('Opus 5.5 HUD Redesign (dual-zone badges, danger specs, quick fixes)',
      () {
    testWidgets(
        'HudActiveBadgesStrip separates body tap (open domain) from close icon (exit)',
        (tester) async {
      final bodyTaps = <CommandDomain>[];
      final exitTaps = <String>[];
      final badges = computeActiveStatusBadges(
        const SessionCapabilitySnapshot(
          viewOnly: true,
          muted: true,
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: HudActiveBadgesStrip(
              badges: badges,
              maxVisible: 3,
              onTapBadgeBody: (b) => bodyTaps.add(b.ownerDomain),
              onExitBadge: (b) => exitTaps.add(b.id),
            ),
          ),
        ),
      );

      // Tapping the label body opens the owning domain without exiting.
      await tester.tap(find.text('View Mode'));
      await tester.pump();
      expect(bodyTaps, [CommandDomain.control]);
      expect(exitTaps, isEmpty);

      // Tapping the trailing close icon exits the mode without opening popover.
      await tester.tap(find.byIcon(Icons.close).first);
      await tester.pump();
      expect(exitTaps, ['view_only']);
      expect(bodyTaps, [CommandDomain.control]);
    });

    test(
        'HudDangerConfirmSpec builds dynamic consequences from live session state',
        () {
      const snap = SessionCapabilitySnapshot(
        isRecording: true,
        voiceCallStatus: VoiceCallStatus.connected,
        lockAfterSessionEnd: true,
      );
      final spec = HudDangerConfirmSpec.forCommand(
        kHudCommandDisconnect,
        snap,
        peerLabel: 'studio-mac (123 456 789)',
      )!;
      final texts = spec.consequences.map((c) => c.text).toList();
      expect(spec.titleKey, 'End this session?');
      expect(texts, contains('studio-mac (123 456 789)'));
      expect(texts, contains('Recording will stop and be saved locally'));
      expect(texts, contains('The voice call will be hung up'));
      expect(texts, contains('The remote device will lock after disconnecting'));
    });

    test('Pinyin search and channel/codec quick-fix rules work end-to-end', () {
      const snap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        isDesktopClient: true,
        supportsFileClipboard: true,
        keyboardEnabled: true,
        permAudio: true,
        permClipboard: true,
        permFile: true,
        disableClipboard: true,
        codecPreference: 'h264',
        activeCodecFormat: 'H264',
        codecAv1Supported: true,
        peerVersion: '1.3.0',
        peerPlatform: kPeerPlatformWindows,
      );

      final pinyinMute = SessionCommandRegistry.search('jingyin', snap);
      expect(
        pinyinMute.any((m) => m.descriptor.id == kShortcutActionToggleMute),
        isTrue,
      );

      final fileCopy = SessionCommandRegistry.byId(
        kShortcutActionToggleEnableFileCopyPaste,
      )!
          .evaluate(snap) as CommandDisabled;
      expect(fileCopy.reasonKey, 'Requires the clipboard channel');
      expect(
        fileCopy.quickFixCommandId,
        kShortcutActionToggleDisableClipboard,
      );

      final i444 =
          SessionCommandRegistry.byId(kShortcutActionToggleTrueColor)!
              .evaluate(snap) as CommandDisabled;
      expect(i444.reasonKey, 'Requires the AV1 or VP9 codec');
      expect(i444.quickFixCommandId, kShortcutActionCodecAv1);
    });

    testWidgets(
        'Display popover renders Opus 5.5 header, quick cards, inline resolutions, and cursor toggles',
        (tester) async {
      final binding = _HudTestBinding();
      platformFFI.setBindingForTesting(binding);
      const peerId = 'opus55-display-popover';
      initSharedStates(peerId);
      final ffi = _HudFakeFFI(peerId);
      final store = SessionCapabilityStore.obtain(peerId);
      addTearDown(() {
        SessionCapabilityStore.release(peerId);
        removeSharedStates(peerId);
      });

      var rotated = false;
      ffi.ffiModel.pi.resolutions = [
        Resolution(1280, 720),
        Resolution(1920, 1080),
      ];
      store.snapshot.value = const SessionCapabilitySnapshot(
        isMobileClient: true,
        displaysCount: 2,
        currentDisplay: 0,
        peerVersion: '1.5.3',
        resolutionsCount: 2,
        keyboardEnabled: true,
        viewStyle: kRemoteViewStyleAdaptive,
        imageQuality: kRemoteImageQualityBalanced,
        showRemoteCursor: true,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: [
                  HudDomainPopoverHeader(
                    domain: CommandDomain.display,
                    store: store,
                  ),
                  HudDomainPopoverContent(
                    domain: CommandDomain.display,
                    id: peerId,
                    ffi: ffi,
                    store: store,
                    contextFactory: ({dismissAfter = false}) =>
                        SessionCommandContext(
                      id: peerId,
                      ffi: ffi,
                      store: store,
                      onRotateScreen: () => rotated = true,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Viewport & display'), findsOneWidget);
      expect(find.text('Monitor 1 · Adaptive · Balanced'), findsOneWidget);
      expect(find.text('Rotate screen'), findsOneWidget);
      expect(find.text('Lock canvas'), findsOneWidget);
      expect(find.text('Reset canvas'), findsOneWidget);
      expect(find.text('1280\u00d7720'), findsOneWidget);
      expect(find.text('1920\u00d71080'), findsOneWidget);
      expect(find.text('Show remote cursor'), findsOneWidget);
      expect(find.text('Follow remote cursor'), findsOneWidget);

      await tester.tap(find.text('Rotate screen'));
      await tester.pump();
      expect(rotated, isTrue);
    });

    test(
        'bottom-docked KeyHelpTools keeps adjustY at 0 and preserves upper canvas height above soft keyboard',
        () {
      const bottomKeyHelp = Rect.fromLTWH(0, 474, 390, 46);
      expect(isMobileKeyHelpAtTop(bottomKeyHelp, 36), isFalse);
      expect(
        computeMobileCanvasAdjustY(
          keyHelpRect: bottomKeyHelp,
          topPadding: 36,
        ),
        0.0,
      );

      final portraitOpen = computeMobileCanvasSize(
        screenSize: const Size(390, 860),
        padding: const EdgeInsets.only(top: 36),
        viewInsets: const EdgeInsets.only(bottom: 340),
        keyHelpRect: bottomKeyHelp,
      );
      expect(portraitOpen, const Size(390, 438));

      const expandedKeyHelp = Rect.fromLTWH(0, 432, 390, 88);
      final portraitExpanded = computeMobileCanvasSize(
        screenSize: const Size(390, 860),
        padding: const EdgeInsets.only(top: 36),
        viewInsets: const EdgeInsets.only(bottom: 340),
        keyHelpRect: expandedKeyHelp,
      );
      expect(portraitExpanded, const Size(390, 396));

      final landscapeOpen = computeMobileCanvasSize(
        screenSize: const Size(860, 390),
        padding: const EdgeInsets.only(top: 24, left: 36, right: 36),
        viewInsets: const EdgeInsets.only(bottom: 200),
        keyHelpRect: const Rect.fromLTWH(36, 144, 788, 46),
      );
      expect(landscapeOpen, const Size(788, 120));

      final landscapeFloating = computeMobileCanvasSize(
        screenSize: const Size(860, 390),
        padding: const EdgeInsets.only(top: 24, left: 36),
        viewInsets: EdgeInsets.zero,
        keyHelpRect: const Rect.fromLTWH(36, 322, 824, 68),
      );
      expect(landscapeFloating, const Size(824, 298));

      final portraitClosed = computeMobileCanvasSize(
        screenSize: const Size(390, 860),
        padding: const EdgeInsets.only(top: 36),
        viewInsets: EdgeInsets.zero,
        keyHelpRect: null,
      );
      expect(portraitClosed, const Size(390, 824));
    });

    test(
        'computeKeyHelpBarPadding clears landscape right gesture zone and floating bottom bar',
        () {
      final landscapeFloating = computeKeyHelpBarPadding(
        isLandscape: true,
        viewPadding: const EdgeInsets.fromLTRB(36, 24, 0, 20),
        viewInsets: EdgeInsets.zero,
        systemGestureInsets: const EdgeInsets.fromLTRB(36, 24, 30, 20),
      );
      expect(landscapeFloating.left, 14.0);
      expect(landscapeFloating.right, 30.0);
      expect(landscapeFloating.bottom, 20.0);

      final landscapeDocked = computeKeyHelpBarPadding(
        isLandscape: true,
        viewPadding: const EdgeInsets.fromLTRB(36, 24, 0, 20),
        viewInsets: const EdgeInsets.only(bottom: 180),
        systemGestureInsets: const EdgeInsets.fromLTRB(36, 24, 20, 20),
      );
      expect(landscapeDocked.right, 24.0);
      expect(landscapeDocked.bottom, 0.0);

      final portraitDocked = computeKeyHelpBarPadding(
        isLandscape: false,
        viewPadding: const EdgeInsets.fromLTRB(0, 36, 0, 24),
        viewInsets: const EdgeInsets.only(bottom: 340),
        systemGestureInsets: const EdgeInsets.fromLTRB(24, 36, 24, 24),
      );
      expect(portraitDocked, const EdgeInsets.fromLTRB(6.0, 0.0, 8.0, 0.0));
    });

    test('virtual desktop commands are available on macOS/Windows and hidden otherwise', () {
      const macSnap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        keyboardEnabled: true,
        viewOnly: false,
        peerPlatform: kPeerPlatformMacOS,
      );
      const winSnap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        keyboardEnabled: true,
        viewOnly: false,
        peerPlatform: kPeerPlatformWindows,
      );
      const linuxSnap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        keyboardEnabled: true,
        viewOnly: false,
        peerPlatform: kPeerPlatformLinux,
      );
      const viewOnlyMacSnap = SessionCapabilitySnapshot(
        connType: ConnType.defaultConn,
        keyboardEnabled: true,
        viewOnly: true,
        peerPlatform: kPeerPlatformMacOS,
      );

      expect(macSnap.supportsVirtualDesktopSwitch, isTrue);
      expect(winSnap.supportsVirtualDesktopSwitch, isTrue);
      expect(linuxSnap.supportsVirtualDesktopSwitch, isFalse);
      expect(viewOnlyMacSnap.supportsVirtualDesktopSwitch, isFalse);

      for (final id in [
        kHudCommandDesktopPrev,
        kHudCommandDesktopOverview,
        kHudCommandDesktopNext,
      ]) {
        final desc = SessionCommandRegistry.byId(id)!;
        expect(desc.evaluate(macSnap), isA<CommandAvailable>());
        expect(desc.evaluate(winSnap), isA<CommandAvailable>());
        expect(desc.evaluate(linuxSnap), isA<CommandHidden>());
        expect(desc.evaluate(viewOnlyMacSnap), isA<CommandHidden>());
      }

      final hits = SessionCommandRegistry.search('diaoduzhongxin', macSnap);
      expect(
        hits.any((m) => m.descriptor.id == kHudCommandDesktopOverview),
        isTrue,
      );
    });
  });
}
