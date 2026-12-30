import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/widgets/kb_layout_type_chooser.dart';
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../models/state_model.dart';
import '../../utils/scale.dart';
import '../shared_state.dart';
import '../widgets/toolbar.dart';

/// Immutable snapshot of all session capabilities, options, and active modes.
///
/// Populated proactively on session ready and refreshed on mutations so Tier 2
/// popovers and the Command Palette render synchronously with zero
/// [FutureBuilder] layout jitter.
class SessionCapabilitySnapshot {
  final String peerId;
  final ConnType connType;
  final bool isDesktopClient;
  final bool isMobileClient;
  final bool isWebClient;
  final bool isWebDesktopClient;
  final bool isMacOSClient;
  final bool isWindowsClient;
  final bool isLinuxClient;
  final bool isIOSClient;
  final bool isAndroidClient;
  final bool isLocalWayland;

  // Remote peer metadata
  final String peerPlatform;
  final String peerVersion;
  final bool isPeerWayland;
  final bool isPeerInstalled;
  final bool isPeerAndroid;
  final bool isSupportMultiDisplay;
  final int displaysCount;
  final int currentDisplay;
  final bool isMultiUiSession;
  final bool supportsPrivacyModeFeature;
  final List<List<String>> privacyModeImpls;
  final bool privacyModeImplsAdvertised;
  final bool supportsRustDeskIdd;
  final bool supportsAmyuniIdd;
  final int amyuniVirtualDisplayCount;
  final List<int> rustDeskVirtualDisplays;
  final bool supportsFileClipboard;
  final bool sasEnabled;
  final int peerSessionsCount;
  final bool isVirtualDisplayResolution;
  final int resolutionsCount;
  final bool isOriginalResolutionSet;
  final bool isOriginalResolution;
  final bool cursorEmbedded;
  final bool imageOverflow;
  final bool showElevationRequest;
  final bool isAccountDisabled;
  final bool hideRecordingButton;
  final bool showMonitorsToolbar;

  // Permissions
  final bool keyboardEnabled;
  final bool permAudio;
  final bool permClipboard;
  final bool permFile;
  final bool permRestart;
  final bool permRecording;
  final bool permBlockInput;
  final bool permPrivacyMode;

  // Async-preloaded & reactive session option states
  final String viewStyle;
  final int customScalePercent;
  final String scrollStyle;
  final int edgeScrollThickness;
  final String imageQuality;
  final String codecPreference;
  final String? activeCodecFormat;
  final bool codecVp8Supported;
  final bool codecAv1Supported;
  final bool codecH264Supported;
  final bool codecH265Supported;
  final String keyboardMode;
  final List<String> supportedKeyboardModes;
  final String localKeyboardPlatform;
  final List<List<String>> supportedInputSources;
  final String currentInputSource;
  final bool isMultiLocalScreens;
  final bool canAdjustWindow;
  final bool isScreenshotSupported;
  final int screenshotCooldownSeconds;
  final bool isVoiceCallSupported;

  // Live toggle/mode states (including Tier 1 Active Status Badges)
  final bool muted;
  final bool viewOnly;
  final bool showMyCursor;
  final String privacyModeActive;
  final bool blockInput;
  final bool disableClipboard;
  final bool enableFileCopyPaste;
  final bool lockAfterSessionEnd;
  final bool relativeMouseMode;
  final bool relativeMouseSupported;
  final bool isRecording;
  final VoiceCallStatus voiceCallStatus;
  final bool shortcutsPassThrough;
  final bool showQualityMonitor;
  final bool trueColor;
  final bool showRemoteCursor;
  final bool showRemoteCursorLocked;
  final bool followRemoteCursor;
  final bool followRemoteWindow;
  final bool zoomCursor;
  final bool swapCtrlCmd;
  final bool reverseMouseWheel;
  final bool swapLeftRightMouse;
  final bool displaysAsIndividualWindows;
  final bool useAllMyDisplays;
  final bool canvasLocked;
  final bool touchMode;
  final bool twoFingerScroll;
  final bool mobileActionsOverlayVisible;
  final bool waylandKeyboardResetVisible;
  final int unreadChatCount;
  final bool isFullscreen;
  final bool isHudPinned;

  /// Wall-clock start of the current recording / connected voice call, used
  /// for the live `mm:ss` timers on Tier 1 badges. Null when inactive.
  final DateTime? recordingStartedAt;
  final DateTime? voiceCallStartedAt;

  const SessionCapabilitySnapshot({
    this.peerId = '',
    this.connType = ConnType.defaultConn,
    this.isDesktopClient = true,
    this.isMobileClient = false,
    this.isWebClient = false,
    this.isWebDesktopClient = false,
    this.isMacOSClient = false,
    this.isWindowsClient = false,
    this.isLinuxClient = false,
    this.isIOSClient = false,
    this.isAndroidClient = false,
    this.isLocalWayland = false,
    this.peerPlatform = kPeerPlatformWindows,
    this.peerVersion = '1.5.3',
    this.isPeerWayland = false,
    this.isPeerInstalled = true,
    this.isPeerAndroid = false,
    this.isSupportMultiDisplay = true,
    this.displaysCount = 1,
    this.currentDisplay = 0,
    this.isMultiUiSession = false,
    this.supportsPrivacyModeFeature = false,
    this.privacyModeImpls = const [],
    this.privacyModeImplsAdvertised = false,
    this.supportsRustDeskIdd = false,
    this.supportsAmyuniIdd = false,
    this.amyuniVirtualDisplayCount = 0,
    this.rustDeskVirtualDisplays = const [],
    this.supportsFileClipboard = false,
    this.sasEnabled = true,
    this.peerSessionsCount = 1,
    this.isVirtualDisplayResolution = false,
    this.resolutionsCount = 0,
    this.isOriginalResolutionSet = false,
    this.isOriginalResolution = true,
    this.cursorEmbedded = false,
    this.imageOverflow = false,
    this.showElevationRequest = false,
    this.isAccountDisabled = false,
    this.hideRecordingButton = false,
    this.showMonitorsToolbar = false,
    this.keyboardEnabled = true,
    this.permAudio = true,
    this.permClipboard = true,
    this.permFile = true,
    this.permRestart = true,
    this.permRecording = true,
    this.permBlockInput = true,
    this.permPrivacyMode = true,
    this.viewStyle = kRemoteViewStyleAdaptive,
    this.customScalePercent = 100,
    this.scrollStyle = kRemoteScrollStyleAuto,
    this.edgeScrollThickness = 60,
    this.imageQuality = kRemoteImageQualityBalanced,
    this.codecPreference = 'auto',
    this.activeCodecFormat,
    this.codecVp8Supported = false,
    this.codecAv1Supported = false,
    this.codecH264Supported = false,
    this.codecH265Supported = false,
    this.keyboardMode = kKeyMapMode,
    this.supportedKeyboardModes = const [
      kKeyLegacyMode,
      kKeyMapMode,
      kKeyTranslateMode,
    ],
    this.localKeyboardPlatform = '',
    this.supportedInputSources = const [],
    this.currentInputSource = '',
    this.isMultiLocalScreens = false,
    this.canAdjustWindow = false,
    this.isScreenshotSupported = false,
    this.screenshotCooldownSeconds = 0,
    this.isVoiceCallSupported = true,
    this.muted = false,
    this.viewOnly = false,
    this.showMyCursor = false,
    this.privacyModeActive = '',
    this.blockInput = false,
    this.disableClipboard = false,
    this.enableFileCopyPaste = false,
    this.lockAfterSessionEnd = false,
    this.relativeMouseMode = false,
    this.relativeMouseSupported = false,
    this.isRecording = false,
    this.voiceCallStatus = VoiceCallStatus.notStarted,
    this.shortcutsPassThrough = false,
    this.showQualityMonitor = false,
    this.trueColor = false,
    this.showRemoteCursor = true,
    this.showRemoteCursorLocked = false,
    this.followRemoteCursor = false,
    this.followRemoteWindow = false,
    this.zoomCursor = false,
    this.swapCtrlCmd = false,
    this.reverseMouseWheel = false,
    this.swapLeftRightMouse = false,
    this.displaysAsIndividualWindows = false,
    this.useAllMyDisplays = false,
    this.canvasLocked = false,
    this.touchMode = false,
    this.twoFingerScroll = false,
    this.mobileActionsOverlayVisible = false,
    this.waylandKeyboardResetVisible = false,
    this.unreadChatCount = 0,
    this.isFullscreen = false,
    this.isHudPinned = false,
    this.recordingStartedAt,
    this.voiceCallStartedAt,
  });

  bool get isDefaultConn => connType == ConnType.defaultConn;

  bool get isPrivacyModeExplicitlyEmpty =>
      privacyModeImplsAdvertised && privacyModeImpls.isEmpty;

  bool get isLegacyPrivacyMode =>
      !privacyModeImplsAdvertised && privacyModeImpls.isEmpty;

  bool get hasAlternativeCodecs =>
      codecVp8Supported ||
      codecAv1Supported ||
      codecH264Supported ||
      codecH265Supported;

  bool get supportsTrueColor =>
      versionCmp(peerVersion, '1.2.4') >= 0 &&
      (activeCodecFormat == 'AV1' || activeCodecFormat == 'VP9');

  bool get supportsVirtualDisplay =>
      peerPlatform == kPeerPlatformWindows &&
      isPeerInstalled &&
      (supportsRustDeskIdd || supportsAmyuniIdd);

  bool get supportsDisplaySwitchNow {
    if (displaysCount <= 1) return false;
    if (privacyModeActive.isEmpty) return true;
    return peerPlatform == kPeerPlatformMacOS ||
        (peerPlatform == kPeerPlatformWindows &&
            (privacyModeActive == kPrivacyModeImplMag ||
                privacyModeActive == kPrivacyModeImplExcludeFromCapture) &&
            versionCmp(peerVersion, '1.4.8') >= 0);
  }

  bool get supportsSwapCtrlCmd =>
      (isMacOSClient && peerPlatform != kPeerPlatformMacOS) ||
      (!isMacOSClient && peerPlatform == kPeerPlatformMacOS);

  bool get supportsVirtualDesktopSwitch =>
      isDefaultConn &&
      !viewOnly &&
      keyboardEnabled &&
      (peerPlatform == kPeerPlatformMacOS ||
          peerPlatform == kPeerPlatformWindows);

  bool get supportsFollowRemoteCursor =>
      peerPlatform != kPeerPlatformAndroid &&
      !cursorEmbedded &&
      !isPeerWayland &&
      versionCmp(peerVersion, '1.2.4') >= 0 &&
      displaysCount > 1 &&
      currentDisplay != kAllDisplayValue &&
      !isMultiUiSession;

  SessionCapabilitySnapshot copyWith({
    bool? canAdjustWindow,
    String? viewStyle,
    int? customScalePercent,
    String? scrollStyle,
    int? edgeScrollThickness,
    String? imageQuality,
    String? codecPreference,
    String? activeCodecFormat,
    bool? codecVp8Supported,
    bool? codecAv1Supported,
    bool? codecH264Supported,
    bool? codecH265Supported,
    String? keyboardMode,
    bool? isMultiLocalScreens,
    bool? isVoiceCallSupported,
    int? screenshotCooldownSeconds,
    bool? muted,
    bool? viewOnly,
    bool? showMyCursor,
    String? privacyModeActive,
    bool? blockInput,
    bool? disableClipboard,
    bool? enableFileCopyPaste,
    bool? lockAfterSessionEnd,
    bool? relativeMouseMode,
    bool? isRecording,
    VoiceCallStatus? voiceCallStatus,
    bool? shortcutsPassThrough,
    bool? showQualityMonitor,
    bool? trueColor,
    bool? showRemoteCursor,
    bool? showRemoteCursorLocked,
    bool? followRemoteCursor,
    bool? followRemoteWindow,
    bool? zoomCursor,
    bool? swapCtrlCmd,
    bool? reverseMouseWheel,
    bool? swapLeftRightMouse,
    bool? displaysAsIndividualWindows,
    bool? useAllMyDisplays,
    bool? canvasLocked,
    bool? touchMode,
    bool? twoFingerScroll,
    bool? mobileActionsOverlayVisible,
    bool? waylandKeyboardResetVisible,
    int? unreadChatCount,
    bool? isFullscreen,
    bool? isHudPinned,
    int? currentDisplay,
    int? displaysCount,
    DateTime? recordingStartedAt,
    DateTime? voiceCallStartedAt,
  }) {
    return SessionCapabilitySnapshot(
      peerId: peerId,
      connType: connType,
      isDesktopClient: isDesktopClient,
      isMobileClient: isMobileClient,
      isWebClient: isWebClient,
      isWebDesktopClient: isWebDesktopClient,
      isMacOSClient: isMacOSClient,
      isWindowsClient: isWindowsClient,
      isLinuxClient: isLinuxClient,
      isIOSClient: isIOSClient,
      isAndroidClient: isAndroidClient,
      isLocalWayland: isLocalWayland,
      peerPlatform: peerPlatform,
      peerVersion: peerVersion,
      isPeerWayland: isPeerWayland,
      isPeerInstalled: isPeerInstalled,
      isPeerAndroid: isPeerAndroid,
      isSupportMultiDisplay: isSupportMultiDisplay,
      displaysCount: displaysCount ?? this.displaysCount,
      currentDisplay: currentDisplay ?? this.currentDisplay,
      isMultiUiSession: isMultiUiSession,
      supportsPrivacyModeFeature: supportsPrivacyModeFeature,
      privacyModeImpls: privacyModeImpls,
      privacyModeImplsAdvertised: privacyModeImplsAdvertised,
      supportsRustDeskIdd: supportsRustDeskIdd,
      supportsAmyuniIdd: supportsAmyuniIdd,
      amyuniVirtualDisplayCount: amyuniVirtualDisplayCount,
      rustDeskVirtualDisplays: rustDeskVirtualDisplays,
      supportsFileClipboard: supportsFileClipboard,
      sasEnabled: sasEnabled,
      peerSessionsCount: peerSessionsCount,
      isVirtualDisplayResolution: isVirtualDisplayResolution,
      resolutionsCount: resolutionsCount,
      isOriginalResolutionSet: isOriginalResolutionSet,
      isOriginalResolution: isOriginalResolution,
      cursorEmbedded: cursorEmbedded,
      imageOverflow: imageOverflow,
      showElevationRequest: showElevationRequest,
      isAccountDisabled: isAccountDisabled,
      hideRecordingButton: hideRecordingButton,
      showMonitorsToolbar: showMonitorsToolbar,
      keyboardEnabled: keyboardEnabled,
      permAudio: permAudio,
      permClipboard: permClipboard,
      permFile: permFile,
      permRestart: permRestart,
      permRecording: permRecording,
      permBlockInput: permBlockInput,
      permPrivacyMode: permPrivacyMode,
      viewStyle: viewStyle ?? this.viewStyle,
      customScalePercent: customScalePercent ?? this.customScalePercent,
      scrollStyle: scrollStyle ?? this.scrollStyle,
      edgeScrollThickness: edgeScrollThickness ?? this.edgeScrollThickness,
      imageQuality: imageQuality ?? this.imageQuality,
      codecPreference: codecPreference ?? this.codecPreference,
      activeCodecFormat: activeCodecFormat ?? this.activeCodecFormat,
      codecVp8Supported: codecVp8Supported ?? this.codecVp8Supported,
      codecAv1Supported: codecAv1Supported ?? this.codecAv1Supported,
      codecH264Supported: codecH264Supported ?? this.codecH264Supported,
      codecH265Supported: codecH265Supported ?? this.codecH265Supported,
      keyboardMode: keyboardMode ?? this.keyboardMode,
      supportedKeyboardModes: supportedKeyboardModes,
      localKeyboardPlatform: localKeyboardPlatform,
      supportedInputSources: supportedInputSources,
      currentInputSource: currentInputSource,
      isMultiLocalScreens: isMultiLocalScreens ?? this.isMultiLocalScreens,
      canAdjustWindow: canAdjustWindow ?? this.canAdjustWindow,
      isScreenshotSupported: isScreenshotSupported,
      screenshotCooldownSeconds:
          screenshotCooldownSeconds ?? this.screenshotCooldownSeconds,
      isVoiceCallSupported: isVoiceCallSupported ?? this.isVoiceCallSupported,
      muted: muted ?? this.muted,
      viewOnly: viewOnly ?? this.viewOnly,
      showMyCursor: showMyCursor ?? this.showMyCursor,
      privacyModeActive: privacyModeActive ?? this.privacyModeActive,
      blockInput: blockInput ?? this.blockInput,
      disableClipboard: disableClipboard ?? this.disableClipboard,
      enableFileCopyPaste: enableFileCopyPaste ?? this.enableFileCopyPaste,
      lockAfterSessionEnd: lockAfterSessionEnd ?? this.lockAfterSessionEnd,
      relativeMouseMode: relativeMouseMode ?? this.relativeMouseMode,
      relativeMouseSupported: relativeMouseSupported,
      isRecording: isRecording ?? this.isRecording,
      voiceCallStatus: voiceCallStatus ?? this.voiceCallStatus,
      shortcutsPassThrough: shortcutsPassThrough ?? this.shortcutsPassThrough,
      showQualityMonitor: showQualityMonitor ?? this.showQualityMonitor,
      trueColor: trueColor ?? this.trueColor,
      showRemoteCursor: showRemoteCursor ?? this.showRemoteCursor,
      showRemoteCursorLocked:
          showRemoteCursorLocked ?? this.showRemoteCursorLocked,
      followRemoteCursor: followRemoteCursor ?? this.followRemoteCursor,
      followRemoteWindow: followRemoteWindow ?? this.followRemoteWindow,
      zoomCursor: zoomCursor ?? this.zoomCursor,
      swapCtrlCmd: swapCtrlCmd ?? this.swapCtrlCmd,
      reverseMouseWheel: reverseMouseWheel ?? this.reverseMouseWheel,
      swapLeftRightMouse: swapLeftRightMouse ?? this.swapLeftRightMouse,
      displaysAsIndividualWindows:
          displaysAsIndividualWindows ?? this.displaysAsIndividualWindows,
      useAllMyDisplays: useAllMyDisplays ?? this.useAllMyDisplays,
      canvasLocked: canvasLocked ?? this.canvasLocked,
      touchMode: touchMode ?? this.touchMode,
      twoFingerScroll: twoFingerScroll ?? this.twoFingerScroll,
      mobileActionsOverlayVisible:
          mobileActionsOverlayVisible ?? this.mobileActionsOverlayVisible,
      waylandKeyboardResetVisible:
          waylandKeyboardResetVisible ?? this.waylandKeyboardResetVisible,
      unreadChatCount: unreadChatCount ?? this.unreadChatCount,
      isFullscreen: isFullscreen ?? this.isFullscreen,
      isHudPinned: isHudPinned ?? this.isHudPinned,
      recordingStartedAt: recordingStartedAt ?? this.recordingStartedAt,
      voiceCallStartedAt: voiceCallStartedAt ?? this.voiceCallStartedAt,
    );
  }
}

/// Reactive per-session capability & option cache.
///
/// Preloads all asynchronous session option queries once and updates reactively
/// so opening any Tier 2 popover or the Command Palette requires zero
/// [FutureBuilder]s and causes zero layout jitter.
class SessionCapabilityStore {
  static final Map<String, SessionCapabilityStore> _stores = {};

  final String id;
  final Rx<SessionCapabilitySnapshot> snapshot =
      const SessionCapabilitySnapshot().obs;

  int _refreshSerial = 0;
  DateTime? _screenshotCooldownEnd;
  Timer? _cooldownTicker;

  // Cached async-only fields so synchronous refreshes never revert them.
  String _cachedViewStyle = kRemoteViewStyleAdaptive;
  int _cachedCustomScalePercent = 100;
  String _cachedScrollStyle = kRemoteScrollStyleAuto;
  int _cachedEdgeThickness = 60;
  String _cachedImageQuality = kRemoteImageQualityBalanced;
  String _cachedCodecPref = 'auto';
  bool _cachedVp8 = false;
  bool _cachedAv1 = false;
  bool _cachedH264 = false;
  bool _cachedH265 = false;
  String _cachedKeyboardMode = kKeyMapMode;
  bool _cachedMultiLocalScreens = false;
  bool _cachedCanAdjustWindow = false;
  bool _cachedVoiceCallSupported = !isWeb && !isIOS;

  DateTime? _recordingStartedAt;
  DateTime? _voiceCallStartedAt;

  /// Most recently executed command IDs (newest first) for the Command
  /// Palette "Recently used" section.
  static const int kMaxRecentCommands = 5;
  final RxList<String> recentCommandIds = <String>[].obs;

  SessionCapabilityStore(this.id);

  void recordRecentCommand(String commandId) {
    final next = <String>[
      commandId,
      ...recentCommandIds.where((e) => e != commandId),
    ];
    if (next.length > kMaxRecentCommands) {
      next.removeRange(kMaxRecentCommands, next.length);
    }
    recentCommandIds.assignAll(next);
  }

  void _trackLiveTimers(bool isRecording, VoiceCallStatus voiceCallStatus) {
    if (isRecording) {
      _recordingStartedAt ??= DateTime.now();
    } else {
      _recordingStartedAt = null;
    }
    if (voiceCallStatus == VoiceCallStatus.connected) {
      _voiceCallStartedAt ??= DateTime.now();
    } else {
      _voiceCallStartedAt = null;
    }
  }

  static SessionCapabilityStore obtain(String id) {
    return _stores.putIfAbsent(id, () => SessionCapabilityStore(id));
  }

  static void release(String id) {
    final store = _stores.remove(id);
    store?.dispose();
  }

  void dispose() {
    ++_refreshSerial;
    _cooldownTicker?.cancel();
    _cooldownTicker = null;
  }

  void startScreenshotCooldown(FFI ffi, {int seconds = 30}) {
    _screenshotCooldownEnd = DateTime.now().add(Duration(seconds: seconds));
    _cooldownTicker?.cancel();
    _updateCooldown();
    _cooldownTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      _updateCooldown();
      if (_screenshotCooldownEnd == null) {
        _cooldownTicker?.cancel();
        _cooldownTicker = null;
      }
    });
  }

  void _updateCooldown() {
    final end = _screenshotCooldownEnd;
    if (end == null) return;
    final left = end.difference(DateTime.now()).inSeconds;
    if (left <= 0) {
      _screenshotCooldownEnd = null;
      snapshot.value = snapshot.value.copyWith(screenshotCooldownSeconds: 0);
    } else {
      snapshot.value = snapshot.value.copyWith(screenshotCooldownSeconds: left);
    }
  }

  void applyOptimistic(
    SessionCapabilitySnapshot Function(SessionCapabilitySnapshot current) fn,
  ) {
    final next = fn(snapshot.value);
    _cachedViewStyle = next.viewStyle;
    _cachedCustomScalePercent = next.customScalePercent;
    _cachedScrollStyle = next.scrollStyle;
    _cachedEdgeThickness = next.edgeScrollThickness;
    _cachedImageQuality = next.imageQuality;
    _cachedCodecPref = next.codecPreference;
    _cachedKeyboardMode = next.keyboardMode;
    _cachedCanAdjustWindow = next.canAdjustWindow;
    snapshot.value = next;
  }

  /// Synchronously reads all cheap/Rx session values without touching async FFI.
  void syncNow(
    FFI ffi, {
    bool? isHudPinned,
  }) {
    if (ffi.closed) return;
    final ffiModel = ffi.ffiModel;
    final pi = ffiModel.pi;
    final perms = ffiModel.permissions;
    final sessionId = ffi.sessionId;
    final isWaylandPeer = pi.platform == kPeerPlatformLinux && pi.isWayland;
    final isLocalWayland =
        isDesktop && isLinux && bind.mainCurrentIsWayland();

    // Parse privacy impls defensively.
    final rawPrivacyImpls =
        pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl];
    final privacyImpls = <List<String>>[];
    if (rawPrivacyImpls is List) {
      for (final e in rawPrivacyImpls) {
        if (e is List && e.length >= 2) {
          privacyImpls.add([e[0].toString(), e[1].toString()]);
        }
      }
    }

    // File copy-paste capability parity with legacy toolbarDisplayToggle.
    final isSupportIfPeer123 = versionCmp(pi.version, '1.2.4') < 0 &&
        isWindows &&
        pi.platform == kPeerPlatformWindows;
    final isSupportIfPeer124 = versionCmp(pi.version, '1.2.4') >= 0 &&
        bind.mainHasFileClipboard() &&
        pi.platformAdditions.containsKey(kPlatformAdditionsHasFileClipboard);

    // Supported keyboard modes.
    final supportedKbModes = <String>[];
    String? modeOnly;
    if (isInputSourceFlutter && isDesktop) {
      if (bind.sessionIsKeyboardModeSupported(
          sessionId: sessionId, mode: kKeyMapMode)) {
        modeOnly = kKeyMapMode;
      } else if (bind.sessionIsKeyboardModeSupported(
          sessionId: sessionId, mode: kKeyLegacyMode)) {
        modeOnly = kKeyLegacyMode;
      }
    }
    for (final mode in const [
      kKeyLegacyMode,
      kKeyMapMode,
      kKeyTranslateMode,
    ]) {
      if (modeOnly != null && mode != modeOnly) continue;
      if (!bind.sessionIsKeyboardModeSupported(
          sessionId: sessionId, mode: mode)) {
        continue;
      }
      if (pi.isWayland && mode != kKeyMapMode) continue;
      supportedKbModes.add(mode);
    }

    // Supported input sources.
    final inputSources = <List<String>>[];
    final rawInputSources = bind.mainSupportedInputSource();
    if (rawInputSources.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawInputSources);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is List && item.length >= 2) {
              inputSources.add([item[0].toString(), item[1].toString()]);
            }
          }
        }
      } catch (e) {
        debugPrint('Failed to decode supported input sources: $e');
      }
    }

    var reverseWheelStr =
        bind.sessionGetReverseMouseWheelSync(sessionId: sessionId) ?? '';
    if (reverseWheelStr.isEmpty) {
      reverseWheelStr =
          bind.mainGetUserDefaultOption(key: kKeyReverseMouseWheel);
    }

    final isMultiUi = bind.sessionIsMultiUiSession(sessionId: sessionId);
    final privacyActive = PrivacyModeState.find(id).value;
    final blockInput = BlockInputState.find(id).value;
    final showRemoteCursor = ShowRemoteCursorState.find(id).value;
    final showRemoteCursorLock = ShowRemoteCursorLockState.find(id);
    if (pi.currentDisplay == kAllDisplayValue || isMultiUi) {
      showRemoteCursorLock.value = false;
    }
    final followRemoteCursor = bind.sessionGetToggleOptionSync(
        sessionId: sessionId, arg: 'follow-remote-cursor');
    if (pi.platform != kPeerPlatformAndroid &&
        !ffi.canvasModel.cursorEmbedded &&
        !pi.isWayland &&
        versionCmp(pi.version, '1.2.4') >= 0 &&
        pi.displays.length > 1 &&
        pi.currentDisplay != kAllDisplayValue &&
        !isMultiUi) {
      showRemoteCursorLock.value = followRemoteCursor;
    }
    final followRemoteWindow = bind.sessionGetToggleOptionSync(
        sessionId: sessionId, arg: 'follow-remote-window');
    final zoomCursor = PeerBoolOption.find(id, kOptionZoomCursor).value;

    final isScreenshotSupported = isDesktop &&
        (ffi.connType == ConnType.defaultConn ||
            ffi.connType == ConnType.viewCamera) &&
        bind.sessionGetCommonSync(
                sessionId: sessionId,
                key: 'is_screenshot_supported',
                param: '') ==
            'true';

    final cooldownLeft = _screenshotCooldownEnd != null
        ? _screenshotCooldownEnd!
            .difference(DateTime.now())
            .inSeconds
            .clamp(0, 60)
        : (ffiModel.timerScreenshot != null ? 1 : 0);

    final waylandResetVisible = ffi.connType == ConnType.defaultConn &&
        isWaylandPeer &&
        (mainGetPeerBoolOptionSync(id, kPeerOptionAllowWaylandKeyboard) ||
            isWaylandKeyboardPromptSuppressedForConnection(
                sessionId.toString()));

    final currentDisplay = CurrentDisplayState.find(id).value;
    final isRecording = ffi.recordingModel.start;
    final voiceCallStatus = ffi.chatModel.voiceCallStatus.value;
    _trackLiveTimers(isRecording, voiceCallStatus);

    snapshot.value = SessionCapabilitySnapshot(
      peerId: id,
      connType: ffi.connType,
      isDesktopClient: isDesktop,
      isMobileClient: isMobile,
      isWebClient: isWeb,
      isWebDesktopClient: isWebDesktop,
      isMacOSClient: isMacOS,
      isWindowsClient: isWindows,
      isLinuxClient: isLinux,
      isIOSClient: isIOS,
      isAndroidClient: isAndroid,
      isLocalWayland: isLocalWayland,
      peerPlatform: pi.platform,
      peerVersion: pi.version,
      isPeerWayland: pi.isWayland,
      isPeerInstalled: pi.isInstalled,
      isPeerAndroid: ffiModel.isPeerAndroid,
      isSupportMultiDisplay: pi.isSupportMultiDisplay,
      displaysCount: pi.displays.length,
      currentDisplay: currentDisplay,
      isMultiUiSession: isMultiUi,
      supportsPrivacyModeFeature: pi.features.privacyMode,
      privacyModeImpls: privacyImpls,
      privacyModeImplsAdvertised: rawPrivacyImpls is List,
      supportsRustDeskIdd: pi.isRustDeskIdd,
      supportsAmyuniIdd: pi.isAmyuniIdd,
      amyuniVirtualDisplayCount: pi.amyuniVirtualDisplayCount,
      rustDeskVirtualDisplays: List<int>.of(pi.RustDeskVirtualDisplays),
      supportsFileClipboard: isSupportIfPeer123 || isSupportIfPeer124,
      sasEnabled: pi.sasEnabled,
      peerSessionsCount:
          bind.peerGetSessionsCount(id: id, connType: ffi.connType.index),
      isVirtualDisplayResolution: ffiModel.isVirtualDisplayResolution,
      resolutionsCount: pi.resolutions.length,
      isOriginalResolutionSet: ffiModel.isOriginalResolutionSet,
      isOriginalResolution: ffiModel.isOriginalResolution,
      cursorEmbedded: ffi.canvasModel.cursorEmbedded,
      imageOverflow: ffi.canvasModel.imageOverflow.value,
      showElevationRequest: ffi.elevationModel.showRequestMenu,
      isAccountDisabled: bind.isDisableAccount(),
      hideRecordingButton:
          bind.mainGetLocalOption(key: kOptionHideRecordingButton) == 'Y',
      showMonitorsToolbar:
          bind.mainGetUserDefaultOption(key: kKeyShowMonitorsToolbar) == 'Y',
      keyboardEnabled: ffiModel.keyboard,
      permAudio: perms['audio'] != false,
      permClipboard: perms['clipboard'] != false,
      permFile: perms['file'] != false,
      permRestart: perms['restart'] != false,
      permRecording: perms['recording'] != false,
      permBlockInput: perms['block_input'] != false,
      permPrivacyMode: perms['privacy_mode'] != false,
      viewStyle: _cachedViewStyle,
      customScalePercent: _cachedCustomScalePercent,
      scrollStyle: _cachedScrollStyle,
      edgeScrollThickness: _cachedEdgeThickness,
      imageQuality: _cachedImageQuality,
      codecPreference: _cachedCodecPref,
      activeCodecFormat: ffi.qualityMonitorModel.data.codecFormat,
      codecVp8Supported: _cachedVp8,
      codecAv1Supported: _cachedAv1,
      codecH264Supported: _cachedH264,
      codecH265Supported: _cachedH265,
      keyboardMode: _cachedKeyboardMode,
      supportedKeyboardModes: supportedKbModes,
      localKeyboardPlatform: getLocalPlatformForKBLayoutType(pi.platform),
      supportedInputSources: inputSources,
      currentInputSource: stateGlobal.getInputSource(),
      isMultiLocalScreens: _cachedMultiLocalScreens,
      canAdjustWindow: _cachedCanAdjustWindow,
      isScreenshotSupported: isScreenshotSupported,
      screenshotCooldownSeconds: cooldownLeft,
      isVoiceCallSupported: _cachedVoiceCallSupported,
      muted: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'disable-audio'),
      viewOnly: ffiModel.viewOnly,
      showMyCursor: ffiModel.showMyCursor,
      privacyModeActive: privacyActive,
      blockInput: blockInput,
      disableClipboard: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'disable-clipboard'),
      enableFileCopyPaste: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: kOptionEnableFileCopyPaste),
      lockAfterSessionEnd: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'lock-after-session-end'),
      relativeMouseMode: ffi.inputModel.relativeMouseMode.value,
      relativeMouseSupported: ffi.inputModel.isRelativeMouseModeSupported,
      isRecording: isRecording,
      voiceCallStatus: voiceCallStatus,
      shortcutsPassThrough: ShortcutModel.isPassThrough(),
      showQualityMonitor: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-quality-monitor'),
      trueColor:
          bind.sessionGetToggleOptionSync(sessionId: sessionId, arg: 'i444'),
      showRemoteCursor: showRemoteCursor,
      showRemoteCursorLocked: showRemoteCursorLock.value,
      followRemoteCursor: followRemoteCursor,
      followRemoteWindow: followRemoteWindow,
      zoomCursor: zoomCursor,
      swapCtrlCmd: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'allow_swap_key'),
      reverseMouseWheel: reverseWheelStr == 'Y',
      swapLeftRightMouse: bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'swap-left-right-mouse'),
      displaysAsIndividualWindows:
          bind.sessionGetDisplaysAsIndividualWindows(sessionId: sessionId) ==
              'Y',
      useAllMyDisplays: bind.sessionGetUseAllMyDisplaysForTheRemoteSession(
              sessionId: sessionId) ==
          'Y',
      canvasLocked: ffi.canvasModel.locked,
      touchMode: ffiModel.touchMode,
      twoFingerScroll: ffiModel.twoFingerScroll,
      mobileActionsOverlayVisible:
          ffi.dialogManager.mobileActionsOverlayVisible.value,
      waylandKeyboardResetVisible: waylandResetVisible,
      unreadChatCount: ffi.chatModel.mobileUnreadSum.value,
      isFullscreen: stateGlobal.fullscreen.value,
      isHudPinned: isHudPinned ?? snapshot.value.isHudPinned,
      recordingStartedAt: _recordingStartedAt,
      voiceCallStartedAt: _voiceCallStartedAt,
    );
  }

  /// Concurrently preloads all async session options and refreshes [snapshot].
  Future<void> refreshAsync(
    FFI ffi, {
    Future<bool> Function()? checkCanAdjustWindow,
    bool? isHudPinned,
  }) async {
    if (ffi.closed) return;
    final serial = ++_refreshSerial;
    final sessionId = ffi.sessionId;

    // Immediately sync fast local values first so UI is never stale.
    syncNow(ffi, isHudPinned: isHudPinned);

    try {
      final results = await Future.wait<dynamic>([
        bind.sessionGetViewStyle(sessionId: sessionId),
        getSessionCustomScalePercent(sessionId).catchError((_) => 100),
        bind.sessionGetScrollStyle(sessionId: sessionId),
        bind.sessionGetEdgeScrollEdgeThickness(sessionId: sessionId),
        bind.sessionGetImageQuality(sessionId: sessionId),
        bind.sessionAlternativeCodecs(sessionId: sessionId),
        bind.sessionGetOption(
            sessionId: sessionId, arg: kOptionCodecPreference),
        bind.sessionGetKeyboardMode(sessionId: sessionId),
        isWeb
            ? Future.value(false)
            : getScreenRectList()
                .then((list) => list.length > 1)
                .catchError((_) => false),
        checkCanAdjustWindow != null
            ? checkCanAdjustWindow().catchError((_) => false)
            : Future.value(_cachedCanAdjustWindow),
        isAndroid
            ? ffi
                .invokeMethod('get_value', 'KEY_IS_SUPPORT_VOICE_CALL')
                .then((v) => v == true)
                .catchError((_) => false)
            : Future.value(!isWeb && !isIOS),
      ]);

      if (ffi.closed || serial != _refreshSerial) return;

      _cachedViewStyle = (results[0] as String?) ?? kRemoteViewStyleAdaptive;
      _cachedCustomScalePercent = (results[1] as int?) ?? 100;
      _cachedScrollStyle = (results[2] as String?) ?? kRemoteScrollStyleAuto;
      _cachedEdgeThickness = (results[3] as int?) ?? 60;
      _cachedImageQuality =
          (results[4] as String?) ?? kRemoteImageQualityBalanced;

      final altRaw = (results[5] as String?) ?? '';
      _cachedVp8 = false;
      _cachedAv1 = false;
      _cachedH264 = false;
      _cachedH265 = false;
      if (altRaw.isNotEmpty) {
        try {
          final decoded = jsonDecode(altRaw);
          if (decoded is Map) {
            _cachedVp8 = decoded['vp8'] == true;
            _cachedAv1 = decoded['av1'] == true;
            _cachedH264 = decoded['h264'] == true;
            _cachedH265 = decoded['h265'] == true;
          }
        } catch (e) {
          debugPrint('Failed to parse alternative codecs: $e');
        }
      }

      final pref = (results[6] as String?) ?? '';
      _cachedCodecPref = pref.isEmpty ? 'auto' : pref;
      _cachedKeyboardMode = (results[7] as String?) ?? kKeyLegacyMode;
      _cachedMultiLocalScreens = results[8] == true;
      _cachedCanAdjustWindow = results[9] == true;
      _cachedVoiceCallSupported = results[10] == true;

      syncNow(ffi, isHudPinned: isHudPinned);
    } catch (e) {
      debugPrint('SessionCapabilityStore.refreshAsync failed: $e');
    }
  }
}
