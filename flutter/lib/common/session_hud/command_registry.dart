import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/widgets/kb_layout_type_chooser.dart';
import '../../desktop/widgets/remote_toolbar.dart' show ScreenAdjustor, ToolbarState;
import '../../desktop/widgets/tabbar_widget.dart' show DesktopTabController;
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/shortcut_model.dart';
import '../../models/state_model.dart';
import '../shared_state.dart';
import '../widgets/dialog.dart';
import '../widgets/keyboard_shortcuts/shortcut_actions.dart';
import '../widgets/login.dart';
import '../widgets/toolbar.dart';
import '../../utils/multi_window_manager.dart';
import 'capability_store.dart';
import 'hud_feedback.dart';

/// Mutually exclusive mental-model domains for the Canvas-First HUD.
enum CommandDomain {
  display,
  control,
  channels,
  tools,
  collab,
  security,
  danger,
  hudChrome,
}

/// Host/Guest responsibility boundary for a session command.
///
/// `client` = Local (only my view), `host` = Remote (acts on the peer),
/// `channel` = bidirectional data flow between both ends.
enum CommandBoundary {
  client,
  host,
  channel;

  static const local = client;
  static const remote = host;
}

/// Progressive disclosure tier for a command.
enum CommandTier { tier1, tier2, tier3 }

/// Slip-prevention risk classification.
enum CommandRisk { normal, caution, danger }

/// Semantic color tone for Tier 1 active status badges.
enum ActiveBadgeTone { danger, warning, success, accent, privacy, neutral }

/// Explicit availability result enforcing the "Hide vs. Disable-with-reason" rule.
sealed class CommandAvailability {
  const CommandAvailability();

  bool get isAvailable => this is CommandAvailable;
  bool get isDisabled => this is CommandDisabled;
  bool get isHidden => this is CommandHidden;
}

final class CommandAvailable extends CommandAvailability {
  const CommandAvailable();
}

final class CommandDisabled extends CommandAvailability {
  final String reasonKey;
  final String? quickFixCommandId;
  final String? detailSuffix;

  const CommandDisabled(
    this.reasonKey, {
    this.quickFixCommandId,
    this.detailSuffix,
  });
}

final class CommandHidden extends CommandAvailability {
  /// True when the peer (platform, version, or capability) can never support
  /// the command, so the popover footer can count it as "hidden by remote".
  final bool unsupportedByPeer;

  const CommandHidden({this.unsupportedByPeer = false});

  const CommandHidden.unsupported() : unsupportedByPeer = true;
}

/// Non-shortcut command IDs owned by the Single-Source Command Registry.
const kHudCommandAdjustWindow = 'hud_adjust_window';
const kHudCommandRotateScreen = 'hud_rotate_screen';
const kHudCommandLockCanvas = 'hud_lock_canvas';
const kHudCommandImageQualityCustom = 'hud_image_quality_custom';
const kHudCommandToggleDisplaysIndividualWindows =
    'hud_toggle_displays_individual_windows';
const kHudCommandToggleUseAllMyDisplays = 'hud_toggle_use_all_my_displays';
const kHudCommandOpenFileTransfer = 'hud_open_file_transfer';
const kHudCommandOpenViewCamera = 'hud_open_view_camera';
const kHudCommandOpenTerminal = 'hud_open_terminal';
const kHudCommandOpenTcpTunneling = 'hud_open_tcp_tunneling';
const kHudCommandOpenNote = 'hud_open_note';
const kHudCommandCopyFingerprint = 'hud_copy_fingerprint';
const kHudCommandRequestElevation = 'hud_request_elevation';
const kHudCommandOsPassword = 'hud_os_password';
const kHudCommandEditOsPassword = 'hud_edit_os_password';
const kHudCommandTrackpadSpeed = 'hud_trackpad_speed';
const kHudCommandLocalKeyboardType = 'hud_local_keyboard_type';
const kHudCommandResetWaylandKeyboard = 'hud_reset_wayland_keyboard';
const kHudCommandTogglePassThrough = 'hud_toggle_pass_through';
const kHudCommandExitPrivacyMode = 'hud_exit_privacy_mode';
const kHudCommandDisconnect = 'hud_disconnect';
const kHudCommandToggleMobileActionsOverlay = 'hud_toggle_mobile_actions';
const kHudCommandMobileBack = 'hud_mobile_back';
const kHudCommandMobileHome = 'hud_mobile_home';
const kHudCommandMobileApps = 'hud_mobile_apps';
const kHudCommandMobileVolUp = 'hud_mobile_vol_up';
const kHudCommandMobileVolDown = 'hud_mobile_vol_down';
const kHudCommandMobilePower = 'hud_mobile_power';
const kHudCommandSwitchToFirstDisplay = 'hud_switch_to_first_display';
const kHudCommandDesktopPrev = 'hud_desktop_prev';
const kHudCommandDesktopNext = 'hud_desktop_next';
const kHudCommandDesktopOverview = 'hud_desktop_overview';

/// Descriptor for one always-visible active session state badge.
class ActiveStatusBadgeDescriptor {
  final String id;
  final IconData icon;
  final String labelKey;
  final String? detail;
  final ActiveBadgeTone tone;
  final bool pulse;
  final String exitCommandId;
  final bool clickThroughOnly;

  /// Domain whose popover opens when the badge body is tapped.
  final CommandDomain ownerDomain;

  /// Whether exiting can be undone by re-running [exitCommandId]
  /// (false for recording and voice call, which end irreversibly).
  final bool reversible;

  /// Start time for the live `mm:ss` timer (recording / connected call).
  final DateTime? startedAt;

  /// Translation key for the exit action shown in tooltips and undo toasts.
  final String exitLabelKey;

  const ActiveStatusBadgeDescriptor({
    required this.id,
    required this.icon,
    required this.labelKey,
    required this.tone,
    required this.exitCommandId,
    this.detail,
    this.pulse = false,
    this.clickThroughOnly = false,
    this.ownerDomain = CommandDomain.control,
    this.reversible = true,
    this.startedAt,
    this.exitLabelKey = 'Exit',
  });

  bool get hasTimer => startedAt != null;
}

/// Formats an elapsed duration as `mm:ss` (or `h:mm:ss` past one hour).
String formatHudElapsed(Duration d) {
  final total = d.isNegative ? 0 : d.inSeconds;
  final h = total ~/ 3600;
  final m = (total % 3600) ~/ 60;
  final sec = total % 60;
  final mm = m.toString().padLeft(2, '0');
  final ss = sec.toString().padLeft(2, '0');
  return h > 0 ? '$h:$mm:$ss' : '$mm:$ss';
}

/// Computes the ordered list of active session mode badges that remain visible
/// across both expanded and collapsed HUD states to prevent mode errors.
List<ActiveStatusBadgeDescriptor> computeActiveStatusBadges(
  SessionCapabilitySnapshot snap,
) {
  final badges = <ActiveStatusBadgeDescriptor>[];

  if (snap.isRecording) {
    badges.add(ActiveStatusBadgeDescriptor(
      id: 'recording',
      icon: Icons.fiber_manual_record,
      labelKey: 'Recording',
      tone: ActiveBadgeTone.danger,
      pulse: true,
      exitCommandId: kShortcutActionToggleRecording,
      ownerDomain: CommandDomain.tools,
      reversible: false,
      startedAt: snap.recordingStartedAt,
      exitLabelKey: 'Stop session recording',
    ));
  }

  if (snap.voiceCallStatus == VoiceCallStatus.connected ||
      snap.voiceCallStatus == VoiceCallStatus.waitingForResponse) {
    badges.add(ActiveStatusBadgeDescriptor(
      id: 'voice_call',
      icon: snap.voiceCallStatus == VoiceCallStatus.connected
          ? Icons.call
          : Icons.ring_volume,
      labelKey: snap.voiceCallStatus == VoiceCallStatus.connected
          ? 'Voice call'
          : 'Waiting',
      tone: snap.voiceCallStatus == VoiceCallStatus.connected
          ? ActiveBadgeTone.success
          : ActiveBadgeTone.warning,
      pulse: snap.voiceCallStatus == VoiceCallStatus.waitingForResponse,
      exitCommandId: kShortcutActionToggleVoiceCall,
      ownerDomain: CommandDomain.collab,
      reversible: false,
      startedAt: snap.voiceCallStatus == VoiceCallStatus.connected
          ? snap.voiceCallStartedAt
          : null,
      exitLabelKey: 'Stop voice call',
    ));
  }

  if (snap.relativeMouseMode) {
    badges.add(ActiveStatusBadgeDescriptor(
      id: 'relative_mouse',
      icon: Icons.gamepad_outlined,
      labelKey: 'Relative mouse mode',
      tone: ActiveBadgeTone.accent,
      exitCommandId: kShortcutActionToggleRelativeMouseMode,
      clickThroughOnly: snap.isDesktopClient,
      exitLabelKey: 'Exit relative mouse mode',
    ));
  }

  if (snap.viewOnly) {
    badges.add(const ActiveStatusBadgeDescriptor(
      id: 'view_only',
      icon: Icons.visibility_outlined,
      labelKey: 'View Mode',
      tone: ActiveBadgeTone.warning,
      exitCommandId: kShortcutActionToggleViewOnly,
      exitLabelKey: 'Restore control',
    ));
  }

  if (snap.blockInput) {
    badges.add(const ActiveStatusBadgeDescriptor(
      id: 'block_input',
      icon: Icons.block,
      labelKey: 'Block user input',
      tone: ActiveBadgeTone.warning,
      exitCommandId: kShortcutActionToggleBlockInput,
      exitLabelKey: 'Unblock user input',
    ));
  }

  if (snap.muted) {
    badges.add(const ActiveStatusBadgeDescriptor(
      id: 'muted',
      icon: Icons.volume_off_outlined,
      labelKey: 'Mute',
      tone: ActiveBadgeTone.neutral,
      exitCommandId: kShortcutActionToggleMute,
      ownerDomain: CommandDomain.channels,
      exitLabelKey: 'Unmute',
    ));
  }

  if (snap.disableClipboard && !snap.viewOnly) {
    badges.add(const ActiveStatusBadgeDescriptor(
      id: 'disable_clipboard',
      icon: Icons.content_paste_off_outlined,
      labelKey: 'Disable clipboard',
      tone: ActiveBadgeTone.neutral,
      exitCommandId: kShortcutActionToggleDisableClipboard,
      ownerDomain: CommandDomain.channels,
      exitLabelKey: 'Enable clipboard',
    ));
  }

  if (snap.shortcutsPassThrough && snap.isDesktopClient) {
    badges.add(const ActiveStatusBadgeDescriptor(
      id: 'pass_through',
      icon: Icons.keyboard_tab,
      labelKey: 'Shortcuts pass-through',
      tone: ActiveBadgeTone.accent,
      exitCommandId: kHudCommandTogglePassThrough,
      exitLabelKey: 'Turn off shortcuts pass-through',
    ));
  }

  return badges;
}

/// Canonical metadata for every session command across Desktop HUD, Mobile HUD,
/// Command Palette, and Keyboard Shortcuts settings.
class SessionCommandDescriptor {
  final String id;
  final CommandDomain domain;
  final CommandBoundary boundary;
  final CommandTier tier;
  final CommandRisk risk;
  final IconData icon;
  final String labelKey;
  final List<String> searchAliases;
  final String? shortcutActionId;
  final String? shortcutSubgroupKey;
  final CommandAvailability Function(SessionCapabilitySnapshot snap) evaluate;
  final String? Function(SessionCapabilitySnapshot snap)? valueSummary;

  const SessionCommandDescriptor({
    required this.id,
    required this.domain,
    required this.boundary,
    required this.tier,
    this.risk = CommandRisk.normal,
    required this.icon,
    required this.labelKey,
    this.searchAliases = const [],
    this.shortcutActionId,
    this.shortcutSubgroupKey,
    required this.evaluate,
    this.valueSummary,
  });
}

/// Search hit returned by [SessionCommandRegistry.search].
class CommandSearchMatch {
  final SessionCommandDescriptor descriptor;
  final CommandAvailability availability;
  final String? valueSummary;

  const CommandSearchMatch({
    required this.descriptor,
    required this.availability,
    this.valueSummary,
  });
}

/// Runtime context passed when executing a command from UI or a shortcut.
class SessionCommandContext {
  final BuildContext? context;
  final String id;
  final FFI ffi;
  final SessionCapabilityStore store;
  final DesktopTabController? tabController;
  final ToolbarState? toolbarState;
  final ScreenAdjustor? screenAdjustor;
  final VoidCallback? onMobileTextChat;
  final VoidCallback? onRotateScreen;
  final VoidCallback? onDismissSurface;
  final bool fromShortcut;

  const SessionCommandContext({
    required this.id,
    required this.ffi,
    required this.store,
    this.context,
    this.tabController,
    this.toolbarState,
    this.screenAdjustor,
    this.onMobileTextChat,
    this.onRotateScreen,
    this.onDismissSurface,
    this.fromShortcut = false,
  });
}

/// Unified confirmation dialog for locking the remote screen from UI Danger Zone.
Future<void> showConfirmLockScreenDialog(
  SessionID sessionId,
  OverlayDialogManager dialogManager,
) async {
  final res = await dialogManager.show<bool>(
    (setState, close, context) => CustomAlertDialog(
      title: Row(children: [
        const Icon(Icons.lock_outline, color: Colors.orangeAccent, size: 26),
        Flexible(
          child: Text(translate('Insert Lock')).paddingOnly(left: 10),
        ),
      ]),
      content: Text(translate('Are you sure you want to lock the remote screen?')),
      actions: [
        dialogButton(
          'Cancel',
          icon: const Icon(Icons.close_rounded),
          onPressed: close,
          isOutline: true,
        ),
        dialogButton(
          'OK',
          icon: const Icon(Icons.done_rounded),
          onPressed: () => close(true),
        ),
      ],
      onCancel: close,
      onSubmit: () => close(true),
    ),
  );
  if (res == true) {
    bind.sessionLockScreen(sessionId: sessionId);
  }
}

/// Single-source registry driving Desktop HUD, Mobile HUD, Command Palette,
/// shortcut hints, and the Keyboard Shortcuts configuration page.
class SessionCommandRegistry {
  const SessionCommandRegistry._();

  static String domainTitleKey(CommandDomain domain) {
    switch (domain) {
      case CommandDomain.display:
        return 'Viewport & display';
      case CommandDomain.control:
        return 'Input & control';
      case CommandDomain.channels:
        return 'Shared channels';
      case CommandDomain.tools:
        return 'Tools';
      case CommandDomain.collab:
        return 'Collaboration';
      case CommandDomain.security:
        return 'Security & power';
      case CommandDomain.danger:
        return 'Danger zone';
      case CommandDomain.hudChrome:
        return 'Window & HUD';
    }
  }

  static String domainShortLabelKey(CommandDomain domain) {
    switch (domain) {
      case CommandDomain.display:
        return 'Display';
      case CommandDomain.control:
        return 'Input';
      case CommandDomain.channels:
        return 'Channels';
      case CommandDomain.tools:
        return 'Tools';
      case CommandDomain.collab:
        return 'Collaborate';
      case CommandDomain.security:
      case CommandDomain.danger:
        return 'Security';
      case CommandDomain.hudChrome:
        return 'More';
    }
  }

  static String domainCode(CommandDomain domain) {
    switch (domain) {
      case CommandDomain.display:
        return 'DISPLAY';
      case CommandDomain.control:
        return 'INPUT';
      case CommandDomain.channels:
        return 'CHANNELS';
      case CommandDomain.tools:
        return 'TOOLS';
      case CommandDomain.collab:
        return 'COLLAB';
      case CommandDomain.security:
      case CommandDomain.danger:
        return 'SECURITY';
      case CommandDomain.hudChrome:
        return 'MORE';
    }
  }

  static IconData domainIcon(CommandDomain domain) {
    switch (domain) {
      case CommandDomain.display:
        return Icons.monitor_outlined;
      case CommandDomain.control:
        return Icons.tune_outlined;
      case CommandDomain.channels:
        return Icons.volume_up_outlined;
      case CommandDomain.tools:
        return Icons.handyman_outlined;
      case CommandDomain.collab:
        return Icons.forum_outlined;
      case CommandDomain.security:
        return Icons.shield_outlined;
      case CommandDomain.danger:
        return Icons.warning_amber_rounded;
      case CommandDomain.hudChrome:
        return Icons.web_asset_outlined;
    }
  }

  static CommandAvailability _viewOnlyGate(SessionCapabilitySnapshot snap) {
    if (snap.viewOnly) {
      return const CommandDisabled(
        'Unavailable in View Mode',
        quickFixCommandId: kShortcutActionToggleViewOnly,
      );
    }
    return const CommandAvailable();
  }

  static String? _resolvePrivacyImplKey(
    SessionCapabilitySnapshot snap, {
    required String targetNameKey,
    bool allowLegacyFallback = false,
  }) {
    for (final e in snap.privacyModeImpls) {
      if (e.length >= 2 && e[1] == targetNameKey) {
        return e[0];
      }
    }
    if (allowLegacyFallback &&
        snap.privacyModeImpls.length == 1 &&
        snap.privacyModeImpls[0].length >= 2 &&
        snap.privacyModeImpls[0][1] !=
            'privacy_mode_impl_virtual_display_tip') {
      return snap.privacyModeImpls[0][0];
    }
    return null;
  }

  static bool _isPrivacyTargetActive(
    SessionCapabilitySnapshot snap, {
    required String targetNameKey,
    bool allowLegacyFallback = false,
  }) {
    if (snap.privacyModeActive.isEmpty) return false;
    final implKey = _resolvePrivacyImplKey(
      snap,
      targetNameKey: targetNameKey,
      allowLegacyFallback: allowLegacyFallback,
    );
    if (implKey != null) {
      return snap.privacyModeActive == implKey;
    }
    return allowLegacyFallback && snap.isLegacyPrivacyMode;
  }

  static CommandAvailability _privacyModeAvailability(
    SessionCapabilitySnapshot snap, {
    required String targetNameKey,
    bool allowLegacyFallback = false,
  }) {
    if (!snap.isDefaultConn) return const CommandHidden();
    final hasActive = snap.privacyModeActive.isNotEmpty;
    if (!snap.supportsPrivacyModeFeature && !hasActive) {
      return const CommandHidden.unsupported();
    }
    if (!snap.keyboardEnabled && !hasActive) {
      return const CommandHidden();
    }
    if (snap.isPrivacyModeExplicitlyEmpty && !hasActive) {
      return const CommandHidden.unsupported();
    }
    final implKey = _resolvePrivacyImplKey(
      snap,
      targetNameKey: targetNameKey,
      allowLegacyFallback: allowLegacyFallback,
    );
    final allowLegacy = allowLegacyFallback && snap.isLegacyPrivacyMode;
    if (implKey == null && !allowLegacy) {
      return const CommandHidden();
    }
    if (snap.viewOnly) return _viewOnlyGate(snap);
    final isThisImplActive = implKey != null
        ? snap.privacyModeActive == implKey
        : hasActive;
    if (!snap.permPrivacyMode && !isThisImplActive) {
      return const CommandDisabled('Disabled by remote permissions');
    }
    return const CommandAvailable();
  }

  static CommandAvailability _codecAvailability(
    SessionCapabilitySnapshot snap,
    String codec,
  ) {
    if (!snap.hasAlternativeCodecs) return const CommandHidden();
    switch (codec) {
      case 'vp8':
        return snap.codecVp8Supported
            ? const CommandAvailable()
            : const CommandHidden.unsupported();
      case 'av1':
        return snap.codecAv1Supported
            ? const CommandAvailable()
            : const CommandHidden.unsupported();
      case 'h264':
        return snap.codecH264Supported
            ? const CommandAvailable()
            : const CommandHidden.unsupported();
      case 'h265':
        return snap.codecH265Supported
            ? const CommandAvailable()
            : const CommandHidden.unsupported();
      default:
        return const CommandAvailable();
    }
  }

  static CommandAvailability _kbModeAvailability(
    SessionCapabilitySnapshot snap,
    String mode,
  ) {
    if (!snap.isDefaultConn || !snap.isDesktopClient || !snap.keyboardEnabled) {
      return const CommandHidden();
    }
    if (!snap.supportedKeyboardModes.contains(mode)) {
      return const CommandHidden();
    }
    return _viewOnlyGate(snap);
  }

  /// Complete ordered catalog of session commands (covers all 54 shortcut IDs
  /// plus all non-shortcut HUD commands).
  static final List<SessionCommandDescriptor> descriptors = [
    // ── 1. Display & Viewport ────────────────────────────────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionSwitchDisplayNext,
      shortcutActionId: kShortcutActionSwitchDisplayNext,
      shortcutSubgroupKey: 'Monitor',
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.skip_next_outlined,
      labelKey: 'Switch to next display',
      searchAliases: ['monitor', 'display', 'screen', 'next', '显示器', '下一屏'],
      evaluate: (s) {
        if (s.displaysCount <= 1) return const CommandHidden();
        if (!s.supportsDisplaySwitchNow) {
          return const CommandDisabled('Privacy mode');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.currentDisplay == kAllDisplayValue
          ? 'All'
          : '${s.currentDisplay + 1}/${s.displaysCount}',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSwitchDisplayPrev,
      shortcutActionId: kShortcutActionSwitchDisplayPrev,
      shortcutSubgroupKey: 'Monitor',
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.skip_previous_outlined,
      labelKey: 'Switch to previous display',
      searchAliases: ['monitor', 'display', 'screen', 'prev', '显示器', '上一屏'],
      evaluate: (s) {
        if (s.displaysCount <= 1) return const CommandHidden();
        if (!s.supportsDisplaySwitchNow) {
          return const CommandDisabled('Privacy mode');
        }
        return const CommandAvailable();
      },
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSwitchDisplayAll,
      shortcutActionId: kShortcutActionSwitchDisplayAll,
      shortcutSubgroupKey: 'Monitor',
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.view_carousel_outlined,
      labelKey: 'All monitors',
      searchAliases: ['monitor', 'all', 'merged', '全部显示器', '合并'],
      evaluate: (s) {
        if (!s.isDesktopClient ||
            !s.isSupportMultiDisplay ||
            s.displaysCount <= 1) {
          return const CommandHidden();
        }
        if (!s.supportsDisplaySwitchNow) {
          return const CommandDisabled('Privacy mode');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) =>
          s.currentDisplay == kAllDisplayValue ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kHudCommandSwitchToFirstDisplay,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.looks_one_outlined,
      labelKey: 'Switch to the first display',
      searchAliases: ['monitor 1', 'display 1', 'first', '显示器 1', 'xianshiqi'],
      evaluate: (s) => (s.displaysCount > 1 && s.currentDisplay == kAllDisplayValue)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandDesktopPrev,
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.chevron_left,
      labelKey: 'Previous desktop',
      searchAliases: ['previous desktop', 'prev desktop', 'space left', '上一桌面', '切换桌面'],
      evaluate: (s) => s.supportsVirtualDesktopSwitch
          ? const CommandAvailable()
          : const CommandHidden.unsupported(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandDesktopOverview,
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.grid_view_rounded,
      labelKey: 'Switch desktop',
      searchAliases: [
        'mission control',
        'task view',
        'spaces',
        'desktop overview',
        '调度中心',
        '任务视图',
        '切换桌面',
      ],
      evaluate: (s) => s.supportsVirtualDesktopSwitch
          ? const CommandAvailable()
          : const CommandHidden.unsupported(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandDesktopNext,
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.chevron_right,
      labelKey: 'Next desktop',
      searchAliases: ['next desktop', 'space right', '下一桌面', '切换桌面'],
      evaluate: (s) => s.supportsVirtualDesktopSwitch
          ? const CommandAvailable()
          : const CommandHidden.unsupported(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionViewModeOriginal,
      shortcutActionId: kShortcutActionViewModeOriginal,
      shortcutSubgroupKey: 'View Mode',
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.crop_original_outlined,
      labelKey: 'Scale original',
      searchAliases: ['scale', 'original', '100%', 'zoom', '原始比例', '缩放'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.viewStyle == kRemoteViewStyleOriginal ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionViewModeAdaptive,
      shortcutActionId: kShortcutActionViewModeAdaptive,
      shortcutSubgroupKey: 'View Mode',
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.fit_screen_outlined,
      labelKey: 'Scale adaptive',
      searchAliases: ['scale', 'adaptive', 'fit', 'zoom', '自适应', '缩放'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.viewStyle == kRemoteViewStyleAdaptive ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionViewModeCustom,
      shortcutActionId: kShortcutActionViewModeCustom,
      shortcutSubgroupKey: 'View Mode',
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.zoom_in_outlined,
      labelKey: 'Scale custom',
      searchAliases: ['scale', 'custom', 'zoom', 'percent', '自定义缩放'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) => s.viewStyle == kRemoteViewStyleCustom
          ? '${s.customScalePercent}%'
          : null,
    ),
    SessionCommandDescriptor(
      id: kHudCommandAdjustWindow,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.aspect_ratio_outlined,
      labelKey: 'Adjust Window',
      searchAliases: ['window', 'resize', 'fit', '适应窗口'],
      evaluate: (s) {
        if (!s.isDesktopClient || s.isWebClient) return const CommandHidden();
        if (s.isFullscreen) {
          return const CommandDisabled(
            'Unavailable in fullscreen',
            quickFixCommandId: kShortcutActionToggleFullscreen,
          );
        }
        return s.canAdjustWindow
            ? const CommandAvailable()
            : const CommandHidden();
      },
    ),
    SessionCommandDescriptor(
      id: kHudCommandRotateScreen,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.screen_rotation_outlined,
      labelKey: 'Rotate screen',
      searchAliases: ['rotate', 'orientation', 'portrait', 'landscape', '旋转'],
      evaluate: (s) =>
          s.isMobileClient ? const CommandAvailable() : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandLockCanvas,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.lock_outline,
      labelKey: 'Lock canvas',
      searchAliases: ['lock', 'canvas', 'pan', '锁定画布'],
      evaluate: (s) =>
          s.isMobileClient ? const CommandAvailable() : const CommandHidden(),
      valueSummary: (s) => s.canvasLocked ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionResetCanvas,
      shortcutActionId: kShortcutActionResetCanvas,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.center_focus_strong_outlined,
      labelKey: 'Reset canvas',
      searchAliases: ['reset', 'canvas', 'zoom', '重置画布'],
      evaluate: (s) => (s.isDefaultConn && s.isMobileClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionImageQualityBest,
      shortcutActionId: kShortcutActionImageQualityBest,
      shortcutSubgroupKey: 'Image Quality',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.hd_outlined,
      labelKey: 'Good image quality',
      searchAliases: ['quality', 'best', 'hd', '画质', '高画质'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.imageQuality == kRemoteImageQualityBest ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionImageQualityBalanced,
      shortcutActionId: kShortcutActionImageQualityBalanced,
      shortcutSubgroupKey: 'Image Quality',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.balance_outlined,
      labelKey: 'Balanced',
      searchAliases: ['quality', 'balanced', '画质', '均衡'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.imageQuality == kRemoteImageQualityBalanced ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionImageQualityLow,
      shortcutActionId: kShortcutActionImageQualityLow,
      shortcutSubgroupKey: 'Image Quality',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.speed_outlined,
      labelKey: 'Optimize reaction time',
      searchAliases: ['quality', 'fast', 'low latency', '延迟', '流畅'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.imageQuality == kRemoteImageQualityLow ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kHudCommandImageQualityCustom,
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.tune_outlined,
      labelKey: 'Custom',
      searchAliases: ['quality', 'bitrate', 'fps', '自定义画质'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) =>
          s.imageQuality == kRemoteImageQualityCustom ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionRefresh,
      shortcutActionId: kShortcutActionRefresh,
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.refresh_outlined,
      labelKey: 'Refresh',
      searchAliases: ['refresh', 'reload', 'video', '刷新'],
      evaluate: (s) => s.peerVersion.isNotEmpty
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecAuto,
      shortcutActionId: kShortcutActionCodecAuto,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.auto_awesome_outlined,
      labelKey: 'Auto',
      searchAliases: ['codec', 'auto', '编解码器', '自动'],
      evaluate: (s) => _codecAvailability(s, 'auto'),
      valueSummary: (s) => s.codecPreference == 'auto'
          ? (s.activeCodecFormat ?? 'ON')
          : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecVp8,
      shortcutActionId: kShortcutActionCodecVp8,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.video_settings_outlined,
      labelKey: 'VP8',
      searchAliases: ['codec', 'vp8', '编解码器'],
      evaluate: (s) => _codecAvailability(s, 'vp8'),
      valueSummary: (s) => s.codecPreference == 'vp8' ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecVp9,
      shortcutActionId: kShortcutActionCodecVp9,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.video_settings_outlined,
      labelKey: 'VP9',
      searchAliases: ['codec', 'vp9', '编解码器'],
      evaluate: (s) => _codecAvailability(s, 'vp9'),
      valueSummary: (s) => s.codecPreference == 'vp9' ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecAv1,
      shortcutActionId: kShortcutActionCodecAv1,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.video_settings_outlined,
      labelKey: 'AV1',
      searchAliases: ['codec', 'av1', '编解码器'],
      evaluate: (s) => _codecAvailability(s, 'av1'),
      valueSummary: (s) => s.codecPreference == 'av1' ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecH264,
      shortcutActionId: kShortcutActionCodecH264,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.video_settings_outlined,
      labelKey: 'H264',
      searchAliases: ['codec', 'h264', 'avc', '编解码器'],
      evaluate: (s) => _codecAvailability(s, 'h264'),
      valueSummary: (s) => s.codecPreference == 'h264' ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCodecH265,
      shortcutActionId: kShortcutActionCodecH265,
      shortcutSubgroupKey: 'Codec',
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.video_settings_outlined,
      labelKey: 'H265',
      searchAliases: ['codec', 'h265', 'hevc', '编解码器'],
      evaluate: (s) => _codecAvailability(s, 'h265'),
      valueSummary: (s) => s.codecPreference == 'h265' ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionPlugOutAllVirtualDisplays,
      shortcutActionId: kShortcutActionPlugOutAllVirtualDisplays,
      shortcutSubgroupKey: 'Virtual display',
      domain: CommandDomain.display,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.desktop_access_disabled_outlined,
      labelKey: 'Plug out all',
      searchAliases: ['virtual display', 'idd', 'plug out', '虚拟显示器'],
      evaluate: (s) {
        if (!s.isDefaultConn) return const CommandHidden();
        if (!s.supportsVirtualDisplay) {
          return const CommandHidden.unsupported();
        }
        if (s.privacyModeActive.isNotEmpty) {
          return const CommandDisabled('Privacy mode');
        }
        if (s.supportsAmyuniIdd && s.amyuniVirtualDisplayCount == 0) {
          return const CommandDisabled('Virtual display');
        }
        return const CommandAvailable();
      },
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleShowRemoteCursor,
      shortcutActionId: kShortcutActionToggleShowRemoteCursor,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.near_me_outlined,
      labelKey: 'Show remote cursor',
      searchAliases: ['cursor', 'mouse', 'pointer', '远程光标'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            s.peerPlatform == kPeerPlatformAndroid ||
            s.cursorEmbedded ||
            s.isPeerWayland) {
          return const CommandHidden();
        }
        if (s.viewOnly) return _viewOnlyGate(s);
        if (s.showRemoteCursorLocked) {
          return const CommandDisabled('Disabled by follow remote cursor');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.showRemoteCursor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleFollowRemoteCursor,
      shortcutActionId: kShortcutActionToggleFollowRemoteCursor,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.gps_fixed_outlined,
      labelKey: 'Follow remote cursor',
      searchAliases: ['follow', 'cursor', 'monitor', '跟随光标'],
      evaluate: (s) => (s.isDefaultConn && s.supportsFollowRemoteCursor)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.followRemoteCursor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleFollowRemoteWindow,
      shortcutActionId: kShortcutActionToggleFollowRemoteWindow,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.tab_outlined,
      labelKey: 'Follow remote window focus',
      searchAliases: ['follow', 'window', 'focus', '跟随窗口'],
      evaluate: (s) => (s.isDefaultConn && s.supportsFollowRemoteCursor)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.followRemoteWindow ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleZoomCursor,
      shortcutActionId: kShortcutActionToggleZoomCursor,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.zoom_out_map_outlined,
      labelKey: 'Zoom cursor',
      searchAliases: ['zoom', 'cursor', 'scale', '光标缩放'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            s.isMobileClient ||
            s.peerPlatform == kPeerPlatformAndroid) {
          return const CommandHidden();
        }
        if (s.viewStyle == kRemoteViewStyleOriginal) {
          return const CommandDisabled(
            'Unavailable at original scale',
            quickFixCommandId: kShortcutActionViewModeAdaptive,
          );
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.zoomCursor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleQualityMonitor,
      shortcutActionId: kShortcutActionToggleQualityMonitor,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.analytics_outlined,
      labelKey: 'Show quality monitor',
      searchAliases: ['fps', 'rtt', 'bitrate', 'telemetry', 'stats', '质量监控'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) => s.showQualityMonitor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleTrueColor,
      shortcutActionId: kShortcutActionToggleTrueColor,
      domain: CommandDomain.display,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.palette_outlined,
      labelKey: 'True color (4:4:4)',
      searchAliases: ['444', '4:4:4', 'i444', 'color', '真彩'],
      evaluate: (s) {
        if (s.supportsTrueColor) return const CommandAvailable();
        if (versionCmp(s.peerVersion, '1.2.4') < 0) {
          return const CommandHidden.unsupported();
        }
        if (s.activeCodecFormat == null || s.activeCodecFormat!.isEmpty) {
          return const CommandHidden();
        }
        return CommandDisabled(
          'Requires the AV1 or VP9 codec',
          quickFixCommandId: s.codecAv1Supported
              ? kShortcutActionCodecAv1
              : kShortcutActionCodecVp9,
          detailSuffix: s.activeCodecFormat,
        );
      },
      valueSummary: (s) => s.trueColor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kHudCommandToggleDisplaysIndividualWindows,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.open_in_new_outlined,
      labelKey: 'Show displays as individual windows',
      searchAliases: ['individual', 'windows', 'multi monitor', '独立窗口'],
      evaluate: (s) => (s.isDesktopClient &&
              !s.isWebClient &&
              s.isSupportMultiDisplay &&
              s.displaysCount > 1 &&
              s.supportsDisplaySwitchNow)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.displaysAsIndividualWindows ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kHudCommandToggleUseAllMyDisplays,
      domain: CommandDomain.display,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.desktop_windows_outlined,
      labelKey: 'Use all my displays for the remote session',
      searchAliases: ['all displays', 'multi screen', '全部显示器'],
      evaluate: (s) => (s.isDesktopClient &&
              !s.isWebClient &&
              s.isSupportMultiDisplay &&
              s.isMultiLocalScreens)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.useAllMyDisplays ? 'ON' : 'OFF',
    ),

    // ── 2. Input & Control ───────────────────────────────────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionKeyboardModeLegacy,
      shortcutActionId: kShortcutActionKeyboardModeLegacy,
      shortcutSubgroupKey: 'Keyboard mode',
      domain: CommandDomain.control,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.keyboard_outlined,
      labelKey: 'Legacy mode',
      searchAliases: ['keyboard', 'legacy', 'protocol', '传统模式'],
      evaluate: (s) => _kbModeAvailability(s, kKeyLegacyMode),
      valueSummary: (s) => s.keyboardMode == kKeyLegacyMode ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionKeyboardModeMap,
      shortcutActionId: kShortcutActionKeyboardModeMap,
      shortcutSubgroupKey: 'Keyboard mode',
      domain: CommandDomain.control,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.keyboard_outlined,
      labelKey: 'Map mode',
      searchAliases: ['keyboard', 'map', 'protocol', '映射模式'],
      evaluate: (s) => _kbModeAvailability(s, kKeyMapMode),
      valueSummary: (s) => s.keyboardMode == kKeyMapMode ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionKeyboardModeTranslate,
      shortcutActionId: kShortcutActionKeyboardModeTranslate,
      shortcutSubgroupKey: 'Keyboard mode',
      domain: CommandDomain.control,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier3,
      icon: Icons.translate_outlined,
      labelKey: 'Translate mode',
      searchAliases: ['keyboard', 'translate', 'protocol', '翻译模式'],
      evaluate: (s) => _kbModeAvailability(s, kKeyTranslateMode),
      valueSummary: (s) => s.keyboardMode == kKeyTranslateMode ? 'ON' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleViewOnly,
      shortcutActionId: kShortcutActionToggleViewOnly,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.visibility_outlined,
      labelKey: 'View Mode',
      searchAliases: ['view only', 'read only', '仅查看', '只读'],
      evaluate: (s) {
        if (!s.isDefaultConn) return const CommandHidden();
        if (versionCmp(s.peerVersion, '1.2.0') < 0 || !s.keyboardEnabled) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.viewOnly ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleShowMyCursor,
      shortcutActionId: kShortcutActionToggleShowMyCursor,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.mouse_outlined,
      labelKey: 'Show my cursor',
      searchAliases: ['my cursor', 'pointer', 'view mode', '我的光标'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            !s.isDesktopClient ||
            !s.keyboardEnabled ||
            ![
              kPeerPlatformWindows,
              kPeerPlatformMacOS,
              kPeerPlatformLinux,
            ].contains(s.peerPlatform)) {
          return const CommandHidden();
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.showMyCursor ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleBlockInput,
      shortcutActionId: kShortcutActionToggleBlockInput,
      domain: CommandDomain.control,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.block,
      labelKey: 'Block user input',
      searchAliases: ['block', 'lock input', 'remote keyboard', '禁用输入'],
      evaluate: (s) {
        if (!s.isDefaultConn) return const CommandHidden();
        if (s.peerPlatform != kPeerPlatformWindows) {
          return const CommandHidden.unsupported();
        }
        if (!s.keyboardEnabled || !s.permBlockInput) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        if (s.viewOnly && !s.blockInput) return _viewOnlyGate(s);
        return const CommandAvailable();
      },
      valueSummary: (s) => s.blockInput ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleRelativeMouseMode,
      shortcutActionId: kShortcutActionToggleRelativeMouseMode,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.gamepad_outlined,
      labelKey: 'Relative mouse mode',
      searchAliases: ['relative', 'gaming', 'fps', 'pointer lock', '相对鼠标'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            !s.isDesktopClient ||
            s.isWebClient ||
            s.isLocalWayland ||
            !s.keyboardEnabled ||
            !s.relativeMouseSupported) {
          return const CommandHidden();
        }
        if (s.viewOnly) return _viewOnlyGate(s);
        return const CommandAvailable();
      },
      valueSummary: (s) => s.relativeMouseMode ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleSwapCtrlCmd,
      shortcutActionId: kShortcutActionToggleSwapCtrlCmd,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.swap_horiz_outlined,
      labelKey: 'Swap control-command key',
      searchAliases: ['swap', 'ctrl', 'cmd', 'mac', '交换'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled || !s.supportsSwapCtrlCmd) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (s) => s.swapCtrlCmd ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleReverseMouseWheel,
      shortcutActionId: kShortcutActionToggleReverseMouseWheel,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.swap_vert_outlined,
      labelKey: 'Reverse mouse wheel',
      searchAliases: ['wheel', 'scroll', 'natural', '反转滚轮'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (s) => s.reverseMouseWheel ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleSwapLeftRightMouse,
      shortcutActionId: kShortcutActionToggleSwapLeftRightMouse,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.compare_arrows_outlined,
      labelKey: 'swap-left-right-mouse',
      searchAliases: ['mouse', 'left right', 'swap', '左右键'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (s) => s.swapLeftRightMouse ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kHudCommandTrackpadSpeed,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.touch_app_outlined,
      labelKey: 'Trackpad speed',
      searchAliases: ['trackpad', 'sensitivity', 'speed', '触控板速度'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.isDesktopClient || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
    ),
    SessionCommandDescriptor(
      id: kHudCommandLocalKeyboardType,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.language_outlined,
      labelKey: 'Local keyboard type',
      searchAliases: ['keyboard', 'layout', 'iso', 'ansi', 'jis', '键盘类型'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            !s.isDesktopClient ||
            !s.keyboardEnabled ||
            s.localKeyboardPlatform.isEmpty) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (_) => KBLayoutType.value,
    ),
    SessionCommandDescriptor(
      id: kHudCommandTogglePassThrough,
      domain: CommandDomain.control,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier3,
      icon: Icons.keyboard_tab,
      labelKey: 'Shortcuts pass-through',
      searchAliases: ['pass through', 'shortcuts', '直通', '透传'],
      evaluate: (s) =>
          s.isDesktopClient ? const CommandAvailable() : const CommandHidden(),
      valueSummary: (s) => s.shortcutsPassThrough ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kHudCommandResetWaylandKeyboard,
      domain: CommandDomain.control,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier3,
      icon: Icons.restart_alt_outlined,
      labelKey: 'wayland-keyboard-input-reset-choice-tip',
      searchAliases: ['wayland', 'keyboard', 'reset', 'consent'],
      evaluate: (s) => s.waylandKeyboardResetVisible
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandToggleMobileActionsOverlay,
      domain: CommandDomain.control,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      icon: Icons.smartphone_outlined,
      labelKey: 'Mobile Actions',
      searchAliases: ['android', 'mobile', 'navigation', 'back', 'home'],
      evaluate: (s) => (!s.isWebDesktopClient && s.isPeerAndroid)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.mobileActionsOverlayVisible ? 'ON' : 'OFF',
    ),

    // ── 3. Shared Peripheral Channels (Audio & Clipboard) ────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionToggleMute,
      shortcutActionId: kShortcutActionToggleMute,
      domain: CommandDomain.channels,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.volume_off_outlined,
      labelKey: 'Mute',
      searchAliases: ['mute', 'audio', 'sound', 'speaker', '静音', '声音'],
      evaluate: (s) {
        if (!s.isDefaultConn) return const CommandHidden();
        if (!s.permAudio) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.muted ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleDisableClipboard,
      shortcutActionId: kShortcutActionToggleDisableClipboard,
      domain: CommandDomain.channels,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier1,
      icon: Icons.content_paste_off_outlined,
      labelKey: 'Disable clipboard',
      searchAliases: ['clipboard', 'copy', 'paste', '剪贴板'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        if (!s.permClipboard) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (s) => (s.viewOnly || s.disableClipboard) ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleEnableFileCopyPaste,
      shortcutActionId: kShortcutActionToggleEnableFileCopyPaste,
      domain: CommandDomain.channels,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.file_copy_outlined,
      labelKey: 'Enable file copy and paste',
      searchAliases: ['file', 'clipboard', 'copy', 'paste', '文件复制'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.isDesktopClient || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        if (!s.supportsFileClipboard) return const CommandHidden.unsupported();
        if (!s.permFile) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        if (s.viewOnly) return _viewOnlyGate(s);
        if (s.disableClipboard) {
          return const CommandDisabled(
            'Requires the clipboard channel',
            quickFixCommandId: kShortcutActionToggleDisableClipboard,
          );
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.enableFileCopyPaste ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSendClipboardKeystrokes,
      shortcutActionId: kShortcutActionSendClipboardKeystrokes,
      domain: CommandDomain.channels,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.keyboard_return_outlined,
      labelKey: 'Send clipboard keystrokes',
      searchAliases: ['paste', 'type', 'clipboard', 'keystrokes', '按键发送', '粘贴'],
      evaluate: (s) {
        if (!s.isDefaultConn || s.peerPlatform == kPeerPlatformAndroid) {
          return const CommandHidden();
        }
        if (!s.keyboardEnabled) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return _viewOnlyGate(s);
      },
    ),

    // ── 4. Sub-session & Capture Tools ───────────────────────────────────────
    SessionCommandDescriptor(
      id: kHudCommandOpenFileTransfer,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.folder_open_outlined,
      labelKey: 'Transfer file',
      searchAliases: ['file', 'transfer', 'upload', 'download', '文件传输'],
      evaluate: (s) => (s.isDefaultConn && s.isDesktopClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandOpenTerminal,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.terminal_outlined,
      labelKey: 'Terminal',
      searchAliases: ['terminal', 'shell', 'cli', 'bash', '终端'],
      evaluate: (s) => (s.isDefaultConn && s.isDesktopClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandOpenTcpTunneling,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.hub_outlined,
      labelKey: 'TCP tunneling',
      searchAliases: ['tcp', 'tunnel', 'port forward', '隧道', '端口转发'],
      evaluate: (s) => (s.isDefaultConn && s.isDesktopClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandOpenViewCamera,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.videocam_outlined,
      labelKey: 'View camera',
      searchAliases: ['camera', 'webcam', '摄像头'],
      evaluate: (s) => (s.isDefaultConn && s.isDesktopClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleRecording,
      shortcutActionId: kShortcutActionToggleRecording,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.radio_button_checked_outlined,
      labelKey: 'Toggle session recording',
      searchAliases: ['record', 'video', 'rec', '录屏', '录制'],
      evaluate: (s) {
        if (s.isWebClient || s.isIOSClient || s.hideRecordingButton) {
          return const CommandHidden();
        }
        if (!s.permRecording && !s.isRecording) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return const CommandAvailable();
      },
      valueSummary: (s) => s.isRecording ? 'REC' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionScreenshot,
      shortcutActionId: kShortcutActionScreenshot,
      domain: CommandDomain.tools,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.camera_alt_outlined,
      labelKey: 'Take screenshot',
      searchAliases: ['screenshot', 'capture', 'snap', '截屏', '截图'],
      evaluate: (s) {
        if (!s.isDesktopClient || !s.isScreenshotSupported) {
          return const CommandHidden();
        }
        if (s.screenshotCooldownSeconds > 0) {
          return CommandDisabled(
            'Cooldown',
            detailSuffix: '${s.screenshotCooldownSeconds}s',
          );
        }
        return const CommandAvailable();
      },
    ),

    // ── 5. Collaboration & Comms ─────────────────────────────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionToggleChat,
      shortcutActionId: kShortcutActionToggleChat,
      domain: CommandDomain.collab,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier1,
      icon: Icons.chat_bubble_outline,
      labelKey: 'Text chat',
      searchAliases: ['chat', 'message', '聊天', '消息'],
      evaluate: (_) => const CommandAvailable(),
      valueSummary: (s) => s.unreadChatCount > 0 ? '${s.unreadChatCount}' : null,
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleVoiceCall,
      shortcutActionId: kShortcutActionToggleVoiceCall,
      domain: CommandDomain.collab,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier1,
      icon: Icons.call_outlined,
      labelKey: 'Voice call',
      searchAliases: ['voice', 'call', 'audio', 'mic', '语音通话'],
      evaluate: (s) => (!s.isWebClient && !s.isIOSClient && s.isVoiceCallSupported)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.voiceCallStatus == VoiceCallStatus.connected
          ? 'Live'
          : (s.voiceCallStatus == VoiceCallStatus.waitingForResponse
              ? 'Waiting'
              : null),
    ),
    SessionCommandDescriptor(
      id: kHudCommandOpenNote,
      domain: CommandDomain.collab,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.edit_note_outlined,
      labelKey: 'Note',
      searchAliases: ['note', 'audit', 'log', '备注'],
      evaluate: (s) => (s.isDefaultConn && !s.isAccountDisabled)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandCopyFingerprint,
      domain: CommandDomain.collab,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      icon: Icons.fingerprint_outlined,
      labelKey: 'Copy Fingerprint',
      searchAliases: ['fingerprint', 'verify', 'key', '指纹'],
      evaluate: (s) => !(s.isDesktopClient || s.isWebDesktopClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),

    // ── 6. Security, Privacy & Isolated Danger Zone ──────────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionPrivacyMode1,
      shortcutActionId: kShortcutActionPrivacyMode1,
      shortcutSubgroupKey: 'Privacy mode',
      domain: CommandDomain.security,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier1,
      risk: CommandRisk.caution,
      icon: Icons.visibility_off_outlined,
      labelKey: 'privacy_mode_impl_mag_tip',
      searchAliases: ['privacy', 'black screen', '黑屏', '隐私模式'],
      evaluate: (s) => _privacyModeAvailability(
        s,
        targetNameKey: 'privacy_mode_impl_mag_tip',
        allowLegacyFallback: true,
      ),
      valueSummary: (s) => _isPrivacyTargetActive(
        s,
        targetNameKey: 'privacy_mode_impl_mag_tip',
        allowLegacyFallback: true,
      )
          ? 'ON'
          : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionPrivacyMode2,
      shortcutActionId: kShortcutActionPrivacyMode2,
      shortcutSubgroupKey: 'Privacy mode',
      domain: CommandDomain.security,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      risk: CommandRisk.caution,
      icon: Icons.visibility_off_outlined,
      labelKey: 'privacy_mode_impl_virtual_display_tip',
      searchAliases: ['privacy', 'virtual display', '黑屏', '隐私模式'],
      evaluate: (s) => _privacyModeAvailability(
        s,
        targetNameKey: 'privacy_mode_impl_virtual_display_tip',
      ),
      valueSummary: (s) => _isPrivacyTargetActive(
        s,
        targetNameKey: 'privacy_mode_impl_virtual_display_tip',
      )
          ? 'ON'
          : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleLockAfterSessionEnd,
      shortcutActionId: kShortcutActionToggleLockAfterSessionEnd,
      domain: CommandDomain.security,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.lock_clock_outlined,
      labelKey: 'Lock after session end',
      searchAliases: ['lock', 'auto lock', 'session end', '结束后锁屏'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled || s.isPeerAndroid) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
      valueSummary: (s) => s.lockAfterSessionEnd ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kHudCommandRequestElevation,
      domain: CommandDomain.security,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.admin_panel_settings_outlined,
      labelKey: 'Request Elevation',
      searchAliases: ['elevation', 'uac', 'admin', '提权', '管理员'],
      evaluate: (s) =>
          (s.isDefaultConn && s.keyboardEnabled && s.showElevationRequest)
              ? const CommandAvailable()
              : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kHudCommandOsPassword,
      domain: CommandDomain.security,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      icon: Icons.password_outlined,
      labelKey: 'OS Password',
      searchAliases: ['password', 'login', 'os', '系统密码'],
      evaluate: (s) => (s.isDefaultConn && s.keyboardEnabled)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),

    // Danger Zone (Slip Prevention)
    SessionCommandDescriptor(
      id: kShortcutActionInsertLock,
      shortcutActionId: kShortcutActionInsertLock,
      domain: CommandDomain.danger,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      risk: CommandRisk.danger,
      icon: Icons.lock_outline,
      labelKey: 'Insert Lock',
      searchAliases: ['lock', 'screen lock', '锁屏'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        return _viewOnlyGate(s);
      },
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSendCtrlAltDel,
      shortcutActionId: kShortcutActionSendCtrlAltDel,
      domain: CommandDomain.danger,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      risk: CommandRisk.danger,
      icon: Icons.bolt_outlined,
      labelKey: 'Insert Ctrl + Alt + Del',
      searchAliases: ['cad', 'ctrl alt del', 'sas', 'task manager', '任务管理器'],
      evaluate: (s) {
        if (!s.isDefaultConn || !s.keyboardEnabled) {
          return const CommandHidden();
        }
        if (!(s.peerPlatform == kPeerPlatformLinux || s.sasEnabled)) {
          return const CommandHidden.unsupported();
        }
        return _viewOnlyGate(s);
      },
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSwitchSides,
      shortcutActionId: kShortcutActionSwitchSides,
      domain: CommandDomain.danger,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier2,
      risk: CommandRisk.danger,
      icon: Icons.swap_horizontal_circle_outlined,
      labelKey: 'Switch Sides',
      searchAliases: ['switch sides', 'reverse', '交换控制权'],
      evaluate: (s) {
        if (!s.isDefaultConn ||
            !s.isDesktopClient ||
            !s.keyboardEnabled ||
            s.peerSessionsCount != 1) {
          return const CommandHidden();
        }
        if (s.peerPlatform == kPeerPlatformAndroid ||
            versionCmp(s.peerVersion, '1.2.0') < 0) {
          return const CommandHidden.unsupported();
        }
        return _viewOnlyGate(s);
      },
    ),
    SessionCommandDescriptor(
      id: kShortcutActionRestartRemote,
      shortcutActionId: kShortcutActionRestartRemote,
      domain: CommandDomain.danger,
      boundary: CommandBoundary.host,
      tier: CommandTier.tier2,
      risk: CommandRisk.danger,
      icon: Icons.restart_alt_outlined,
      labelKey: 'Restart remote device',
      searchAliases: ['restart', 'reboot', 'power', '重启'],
      evaluate: (s) {
        if (!s.isDefaultConn) return const CommandHidden();
        if (!(s.peerPlatform == kPeerPlatformLinux ||
            s.peerPlatform == kPeerPlatformWindows ||
            s.peerPlatform == kPeerPlatformMacOS)) {
          return const CommandHidden.unsupported();
        }
        if (!s.permRestart) {
          return const CommandDisabled('Disabled by remote permissions');
        }
        return const CommandAvailable();
      },
    ),
    SessionCommandDescriptor(
      id: kHudCommandDisconnect,
      domain: CommandDomain.danger,
      boundary: CommandBoundary.channel,
      tier: CommandTier.tier1,
      risk: CommandRisk.danger,
      icon: Icons.power_settings_new_outlined,
      labelKey: 'Disconnect',
      searchAliases: ['disconnect', 'close', 'exit', '断开', '关闭'],
      evaluate: (_) => const CommandAvailable(),
    ),

    // ── 7. Window & HUD Chrome ───────────────────────────────────────────────
    SessionCommandDescriptor(
      id: kShortcutActionPinToolbar,
      shortcutActionId: kShortcutActionPinToolbar,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.push_pin_outlined,
      labelKey: 'Pin Toolbar',
      searchAliases: ['pin', 'unpin', 'toolbar', '固定'],
      evaluate: (s) => (s.isDesktopClient || s.isWebClient)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.isHudPinned ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleFullscreen,
      shortcutActionId: kShortcutActionToggleFullscreen,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.fullscreen_outlined,
      labelKey: 'Toggle fullscreen',
      searchAliases: ['fullscreen', 'window', '全屏'],
      evaluate: (s) => (s.isDesktopClient || s.isWebClient)
          ? const CommandAvailable()
          : const CommandHidden(),
      valueSummary: (s) => s.isFullscreen ? 'ON' : 'OFF',
    ),
    SessionCommandDescriptor(
      id: kShortcutActionToggleToolbar,
      shortcutActionId: kShortcutActionToggleToolbar,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.visibility_outlined,
      labelKey: 'Toggle toolbar',
      searchAliases: ['toolbar', 'hide', 'show', '隐藏工具栏'],
      evaluate: (s) => (s.isDesktopClient || s.isWebClient)
          ? const CommandAvailable()
          : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionCloseTab,
      shortcutActionId: kShortcutActionCloseTab,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier1,
      icon: Icons.close_outlined,
      labelKey: 'Close tab',
      searchAliases: ['close', 'tab', '关闭标签'],
      evaluate: (s) =>
          s.isDesktopClient ? const CommandAvailable() : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSwitchTabNext,
      shortcutActionId: kShortcutActionSwitchTabNext,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.arrow_forward_outlined,
      labelKey: 'Switch to next tab',
      searchAliases: ['tab', 'next', '下一标签'],
      evaluate: (s) =>
          s.isDesktopClient ? const CommandAvailable() : const CommandHidden(),
    ),
    SessionCommandDescriptor(
      id: kShortcutActionSwitchTabPrev,
      shortcutActionId: kShortcutActionSwitchTabPrev,
      domain: CommandDomain.hudChrome,
      boundary: CommandBoundary.client,
      tier: CommandTier.tier2,
      icon: Icons.arrow_back_outlined,
      labelKey: 'Switch to previous tab',
      searchAliases: ['tab', 'prev', '上一标签'],
      evaluate: (s) =>
          s.isDesktopClient ? const CommandAvailable() : const CommandHidden(),
    ),
  ];

  static final Map<String, SessionCommandDescriptor> _byId = {
    for (final d in descriptors) d.id: d,
  };

  static SessionCommandDescriptor? byId(String id) => _byId[id];

  /// Label for a one-click fix button next to a disabled reason.
  static String quickFixLabelKey(String commandId) {
    switch (commandId) {
      case kShortcutActionToggleViewOnly:
        return 'Restore control';
      case kShortcutActionToggleDisableClipboard:
        return 'Enable clipboard';
      case kShortcutActionCodecAv1:
        return 'Switch to AV1';
      case kShortcutActionCodecVp9:
        return 'Switch to VP9';
      case kHudCommandSwitchToFirstDisplay:
        return 'Switch to the first display';
      case kShortcutActionToggleFullscreen:
        return 'Exit fullscreen';
      case kShortcutActionViewModeAdaptive:
        return 'Scale adaptive';
    }
    return byId(commandId)?.labelKey ?? commandId;
  }

  /// Commands of [domain] that this peer can never support. Popovers show
  /// their count in a footer so hidden items stay discoverable.
  static List<SessionCommandDescriptor> unsupportedInDomain(
    CommandDomain domain,
    SessionCapabilitySnapshot snap,
  ) {
    final domains = domain == CommandDomain.security
        ? const [CommandDomain.security, CommandDomain.danger]
        : [domain];
    return [
      for (final d in descriptors)
        if (domains.contains(d.domain))
          if (d.evaluate(snap) case CommandHidden(unsupportedByPeer: true)) d,
    ];
  }

  /// One-line "current value" summary shown in Tier 2 popover headers.
  static String domainSummary(
    CommandDomain domain,
    SessionCapabilitySnapshot snap, {
    DateTime? now,
    String Function(String key)? translator,
  }) {
    final tr = translator ?? translate;
    final at = now ?? DateTime.now();
    final parts = <String>[];
    switch (domain) {
      case CommandDomain.display:
        if (snap.displaysCount >= 1) {
          parts.add(snap.currentDisplay == kAllDisplayValue
              ? tr('All monitors')
              : '${tr('Monitor')} ${snap.currentDisplay + 1}');
        }
        parts.add(snap.viewStyle == kRemoteViewStyleCustom
            ? '${snap.customScalePercent}%'
            : tr(snap.viewStyle == kRemoteViewStyleOriginal
                ? 'Original 1:1'
                : 'Adaptive'));
        parts.add(tr(snap.imageQuality == kRemoteImageQualityBest
            ? 'Quality'
            : snap.imageQuality == kRemoteImageQualityLow
                ? 'Low latency'
                : snap.imageQuality == kRemoteImageQualityCustom
                    ? 'Custom'
                    : 'Balanced'));
        break;
      case CommandDomain.control:
        parts.add(tr(snap.viewOnly ? 'View Mode' : 'Full control'));
        if (snap.relativeMouseMode) parts.add(tr('Relative mouse mode'));
        if (snap.blockInput) parts.add(tr('Block user input'));
        if (snap.isDesktopClient && snap.supportedKeyboardModes.isNotEmpty) {
          parts.add(tr(snap.keyboardMode == kKeyLegacyMode
              ? 'Legacy mode'
              : snap.keyboardMode == kKeyTranslateMode
                  ? 'Translate mode'
                  : 'Map mode'));
        }
        break;
      case CommandDomain.channels:
        parts.add(tr(snap.muted ? 'Mute' : 'Audio'));
        parts.add(tr(snap.viewOnly || snap.disableClipboard
            ? 'Disable clipboard'
            : 'Clipboard'));
        break;
      case CommandDomain.tools:
        final rec = snap.recordingStartedAt;
        if (snap.isRecording) {
          parts.add(rec != null
              ? '${tr('Recording')} ${formatHudElapsed(at.difference(rec))}'
              : tr('Recording'));
        } else {
          parts.add(tr('Opens in a new window'));
        }
        break;
      case CommandDomain.collab:
        final call = snap.voiceCallStartedAt;
        if (snap.voiceCallStatus == VoiceCallStatus.connected) {
          parts.add(call != null
              ? '${tr('Voice call')} ${formatHudElapsed(at.difference(call))}'
              : tr('Voice call'));
        } else if (snap.voiceCallStatus == VoiceCallStatus.waitingForResponse) {
          parts.add(tr('Waiting'));
        } else {
          parts.add(tr('Text chat'));
        }
        if (snap.unreadChatCount > 0) parts.add('${snap.unreadChatCount}');
        break;
      case CommandDomain.security:
      case CommandDomain.danger:
        parts.add(tr(snap.privacyModeActive.isNotEmpty
            ? 'Privacy mode'
            : 'Danger zone'));
        if (snap.lockAfterSessionEnd) parts.add(tr('Lock after session end'));
        break;
      case CommandDomain.hudChrome:
        parts.add(tr('More'));
        break;
    }
    return parts.join(' · ');
  }

  /// Extra search terms (pinyin, initials, common synonyms) merged into
  /// [search] without repeating them in every descriptor.
  static const Map<String, List<String>> _pinyinAliases = {
    kShortcutActionToggleMute: ['jingyin', 'jy', 'yinpin', 'shengyin'],
    kShortcutActionToggleViewOnly: ['jinchakan', 'zhidu', 'jck', 'chakan'],
    kShortcutActionToggleBlockInput: ['jinyongshuru', 'jysr', 'suoding'],
    kShortcutActionToggleRelativeMouseMode: ['xiangduishubiao', 'xdsb', 'youxi'],
    kShortcutActionToggleDisableClipboard: ['jianqieban', 'jqb', 'fuzhi', 'zhantie'],
    kShortcutActionToggleEnableFileCopyPaste: ['wenjianfuzhi', 'wjfz'],
    kShortcutActionSendClipboardKeystrokes: ['anjianshuru', 'zhantie'],
    kShortcutActionToggleRecording: ['luping', 'lp', 'luzhi'],
    kShortcutActionScreenshot: ['jietu', 'jt', 'jieping'],
    kShortcutActionToggleVoiceCall: ['yuyin', 'tonghua', 'yyth'],
    kShortcutActionToggleChat: ['liaotian', 'lt', 'xiaoxi'],
    kShortcutActionPrivacyMode1: ['yinsi', 'heiping', 'ys'],
    kShortcutActionPrivacyMode2: ['yinsi', 'heiping', 'xuni', 'ys'],
    kHudCommandExitPrivacyMode: ['yinsi', 'tuichu'],
    kShortcutActionInsertLock: ['suoping', 'sp', 'suoding'],
    kShortcutActionSendCtrlAltDel: ['anquan', 'renwuguanliqi'],
    kShortcutActionSwitchSides: ['jiaohuan', 'kongzhiquan', 'jhkzq'],
    kShortcutActionRestartRemote: ['chongqi', 'cq', 'reboot'],
    kHudCommandDisconnect: ['duankai', 'dk', 'jieshu', 'guanbi'],
    kShortcutActionSwitchDisplayNext: ['xianshiqi', 'xiayige', 'qiehuan'],
    kShortcutActionSwitchDisplayPrev: ['xianshiqi', 'shangyige', 'qiehuan'],
    kShortcutActionSwitchDisplayAll: ['quanbu', 'xianshiqi', 'hebing'],
    kHudCommandDesktopPrev: ['shangyizhuomian', 'zhuomian', 'qiehuanzhuomian', 'kongjian'],
    kHudCommandDesktopOverview: ['diaoduzhongxin', 'renwushitu', 'zhuomian', 'qiehuanzhuomian'],
    kHudCommandDesktopNext: ['xiayizhuomian', 'zhuomian', 'qiehuanzhuomian', 'kongjian'],
    kShortcutActionViewModeOriginal: ['yuanshi', 'suofang', 'bili'],
    kShortcutActionViewModeAdaptive: ['zishiying', 'suofang', 'zsy'],
    kShortcutActionViewModeCustom: ['zidingyi', 'suofang', 'bili'],
    kShortcutActionImageQualityBest: ['huazhi', 'gaoqing', 'hz'],
    kShortcutActionImageQualityBalanced: ['huazhi', 'junheng'],
    kShortcutActionImageQualityLow: ['yanchi', 'liuchang', 'diyanchi'],
    kShortcutActionToggleTrueColor: ['zhencai', 'secai'],
    kShortcutActionToggleQualityMonitor: ['zhiliang', 'jiankong', 'yaoce'],
    kShortcutActionToggleShowRemoteCursor: ['guangbiao', 'yuancheng'],
    kShortcutActionToggleFollowRemoteCursor: ['gensui', 'guangbiao'],
    kShortcutActionToggleFollowRemoteWindow: ['gensui', 'chuangkou'],
    kShortcutActionToggleZoomCursor: ['guangbiao', 'suofang'],
    kShortcutActionToggleSwapCtrlCmd: ['jiaohuan', 'ctrl', 'cmd'],
    kShortcutActionToggleReverseMouseWheel: ['gunlun', 'fanzhuan'],
    kShortcutActionToggleSwapLeftRightMouse: ['zuoyoujian', 'jiaohuan'],
    kShortcutActionToggleLockAfterSessionEnd: ['suoding', 'jieshu'],
    kShortcutActionToggleFullscreen: ['quanping', 'qp'],
    kShortcutActionPinToolbar: ['guding', 'gongjulan'],
    kShortcutActionToggleToolbar: ['yincang', 'gongjulan'],
    kHudCommandOpenFileTransfer: ['wenjianchuanshu', 'wjcs'],
    kHudCommandOpenTerminal: ['zhongduan', 'zd', 'mingling'],
    kHudCommandOpenTcpTunneling: ['suidao', 'duankou', 'zhuanfa'],
    kHudCommandOpenViewCamera: ['shexiangtou', 'sxt'],
    kHudCommandOpenNote: ['beizhu', 'bz'],
    kHudCommandCopyFingerprint: ['zhiwen', 'zw'],
    kHudCommandRequestElevation: ['tiquan', 'guanliyuan'],
    kHudCommandOsPassword: ['mima', 'denglu'],
    kHudCommandAdjustWindow: ['tiaozheng', 'chuangkou'],
  };

  static List<String> aliasesFor(SessionCommandDescriptor d) => [
        ...d.searchAliases,
        ...?_pinyinAliases[d.id],
      ];

  static int _matchScore(String q, String label, String key, String hay) {
    final l = label.toLowerCase();
    final k = key.toLowerCase();
    if (l.startsWith(q)) return 0;
    if (l.contains(q)) return 1;
    if (k.startsWith(q)) return 2;
    if (k.contains(q)) return 3;
    return 4;
  }

  /// Generates the canonical shortcut settings groups directly from this
  /// Single-Source Registry so settings, hints, palette, and HUD never drift.
  static List<KeyboardShortcutActionGroup> buildShortcutActionGroups() {
    const groupOrder = <(String, List<CommandDomain>)>[
      ('Display', [CommandDomain.display]),
      ('Input & control', [CommandDomain.control]),
      ('Shared channels', [CommandDomain.channels]),
      ('Tools', [CommandDomain.tools]),
      ('Collaboration', [CommandDomain.collab]),
      ('Security & power', [CommandDomain.security, CommandDomain.danger]),
      ('Window & HUD', [CommandDomain.hudChrome]),
    ];

    final groups = <KeyboardShortcutActionGroup>[];
    for (final (titleKey, domains) in groupOrder) {
      final matching = descriptors
          .where((d) =>
              d.shortcutActionId != null && domains.contains(d.domain))
          .toList();
      if (matching.isEmpty) continue;

      final children = <KeyboardShortcutActionGroupChild>[];
      final subgroupBuckets = <String, List<KeyboardShortcutActionEntry>>{};
      final subgroupInserted = <String>{};

      for (final d in matching) {
        final subKey = d.shortcutSubgroupKey;
        if (subKey != null) {
          subgroupBuckets.putIfAbsent(subKey, () => []).add(
                KeyboardShortcutActionEntry(d.shortcutActionId!, d.labelKey),
              );
        }
      }

      for (final d in matching) {
        final subKey = d.shortcutSubgroupKey;
        if (subKey != null) {
          if (subgroupInserted.add(subKey)) {
            children.add(
              KeyboardShortcutActionSubgroup(subKey, subgroupBuckets[subKey]!),
            );
          }
        } else {
          children.add(
            KeyboardShortcutActionEntry(d.shortcutActionId!, d.labelKey),
          );
        }
      }

      if (children.isNotEmpty) {
        groups.add(KeyboardShortcutActionGroup(titleKey, children));
      }
    }
    return groups;
  }

  /// Searches all non-hidden commands by localized label, domain name, ID, and
  /// cross-language aliases. Available matches sort ahead of disabled matches.
  static List<CommandSearchMatch> search(
    String query,
    SessionCapabilitySnapshot snap, {
    String Function(String key)? translator,
  }) {
    final tr = translator ?? translate;
    final q = query.trim().toLowerCase();
    final tokens =
        q.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final availableMatches = <(int, int, CommandSearchMatch)>[];
    final disabledMatches = <(int, int, CommandSearchMatch)>[];

    var order = 0;
    for (final d in descriptors) {
      final availability = d.evaluate(snap);
      if (availability is CommandHidden) continue;

      final label = tr(d.labelKey);
      var score = 0;
      if (tokens.isNotEmpty) {
        final domainLabel = tr(domainTitleKey(d.domain));
        final haystack = [
          label,
          d.labelKey,
          domainLabel,
          d.id,
          ...aliasesFor(d),
        ].join(' ').toLowerCase();
        if (!tokens.every(haystack.contains)) continue;
        score = _matchScore(q, label, d.labelKey, haystack);
      }

      final match = CommandSearchMatch(
        descriptor: d,
        availability: availability,
        valueSummary: d.valueSummary?.call(snap),
      );
      final entry = (score, order++, match);
      if (availability is CommandAvailable) {
        availableMatches.add(entry);
      } else {
        disabledMatches.add(entry);
      }
    }

    int cmp((int, int, CommandSearchMatch) a, (int, int, CommandSearchMatch) b) {
      final byScore = a.$1.compareTo(b.$1);
      return byScore != 0 ? byScore : a.$2.compareTo(b.$2);
    }

    availableMatches.sort(cmp);
    disabledMatches.sort(cmp);
    return [
      for (final e in availableMatches) e.$3,
      for (final e in disabledMatches) e.$3,
    ];
  }

  /// Executes any registered session command, updating [SessionCapabilityStore]
  /// optimistically and routing to the underlying Rust/FFI API.
  static Future<void> execute(
    String commandId,
    SessionCommandContext ctx, {
    Object? arg,
  }) async {
    final ffi = ctx.ffi;
    if (ffi.closed) return;
    final ffiModel = ffi.ffiModel;
    final pi = ffiModel.pi;
    final sessionId = ffi.sessionId;
    final id = ctx.id;
    final store = ctx.store;
    if (!ctx.fromShortcut && _byId.containsKey(commandId)) {
      store.recordRecentCommand(commandId);
    }

    Future<bool> confirmDanger() async {
      final spec = HudDangerConfirmSpec.forCommand(
        commandId,
        store.snapshot.value,
        peerLabel: pi.hostname.isNotEmpty
            ? '${pi.username}@${pi.hostname} ($id)'
            : id,
      );
      if (spec == null) return true;
      return showHudDangerConfirmDialog(ffi.dialogManager, spec);
    }

    void openDisplay(int display, {bool updateCursorPos = true}) {
      if (isDesktop &&
          pi.isSupportMultiDisplay &&
          bind.sessionGetDisplaysAsIndividualWindows(sessionId: sessionId) ==
              'Y') {
        openMonitorInNewTabOrWindow(display, id, pi);
      } else {
        openMonitorInTheSameTab(
          display,
          ffi,
          pi,
          updateCursorPos: updateCursorPos,
        );
      }
    }

    void switchDisplayBy(int delta) {
      final privacyMode = PrivacyModeState.find(id).value;
      if (privacyMode.isNotEmpty &&
          !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
        return;
      }
      final count = pi.displays.length;
      if (count <= 1) return;
      final current = pi.currentDisplay;
      final next = current == kAllDisplayValue
          ? (delta > 0 ? 0 : count - 1)
          : ((current + delta) % count + count) % count;
      openDisplay(next, updateCursorPos: isMobile);
    }

    Future<void> setViewStyle(String value) async {
      store.applyOptimistic((s) => s.copyWith(viewStyle: value));
      await bind.sessionSetViewStyle(sessionId: sessionId, value: value);
      await ffi.canvasModel.updateViewStyle();
      if (ctx.screenAdjustor != null) {
        final canAdjust = await ctx.screenAdjustor!
            .isWindowCanBeAdjusted(ctx.context)
            .catchError((_) => false);
        store.applyOptimistic((s) => s.copyWith(canAdjustWindow: canAdjust));
      }
      store.syncNow(ffi);
    }

    Future<void> setImageQuality(String value) async {
      store.applyOptimistic((s) => s.copyWith(imageQuality: value));
      await bind.sessionSetImageQuality(sessionId: sessionId, value: value);
      store.syncNow(ffi);
    }

    Future<void> setCodec(String value) async {
      store.applyOptimistic((s) => s.copyWith(codecPreference: value));
      await bind.sessionPeerOption(
        sessionId: sessionId,
        name: kOptionCodecPreference,
        value: value,
      );
      bind.sessionChangePreferCodec(sessionId: sessionId);
      store.syncNow(ffi);
    }

    Future<void> setKeyboardMode(String mode) async {
      if (!ffiModel.keyboard ||
          ffiModel.viewOnly ||
          !bind.sessionIsKeyboardModeSupported(
              sessionId: sessionId, mode: mode) ||
          (pi.isWayland && mode != kKeyMapMode)) {
        return;
      }
      if (isInputSourceFlutter && isDesktop) {
        final modeOnly = bind.sessionIsKeyboardModeSupported(
                sessionId: sessionId, mode: kKeyMapMode)
            ? kKeyMapMode
            : kKeyLegacyMode;
        if (mode != modeOnly) return;
      }
      store.applyOptimistic((s) => s.copyWith(keyboardMode: mode));
      await bind.sessionSetKeyboardMode(sessionId: sessionId, value: mode);
      await ffi.inputModel.updateKeyboardMode();
      store.syncNow(ffi);
    }

    void togglePrivacyImpl(
      String? preferredNameKey, {
      bool allowSingleFallback = false,
    }) {
      final privacyModeState = PrivacyModeState.find(id);
      final hasPerm = ffiModel.permissions['privacy_mode'] != false;
      final impls =
          pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
              as List<dynamic>?;

      bool checkDisplayAllowed(String implKey, bool turnOn) {
        if (!turnOn ||
            allowDisplaySwitchInPrivacyMode(pi, implKey) ||
            (pi.currentDisplay == 0 &&
                !bind.sessionIsMultiUiSession(sessionId: sessionId))) {
          return true;
        }
        msgBox(sessionId, 'custom-nook-nocancel-hasclose', 'info',
            'Please switch to Display 1 first', '', ffi.dialogManager);
        return false;
      }

      if (ffi.connType != ConnType.defaultConn || ffiModel.viewOnly) return;
      if (privacyModeState.isEmpty &&
          (!pi.features.privacyMode || !ffiModel.keyboard || !hasPerm)) {
        return;
      }

      if (impls == null) {
        final turnOn = privacyModeState.isEmpty;
        if (!checkDisplayAllowed(kPrivacyModeImplMag, turnOn)) return;
        togglePrivacyModeTime = DateTime.now();
        bind.sessionToggleOption(sessionId: sessionId, value: 'privacy-mode');
        return;
      }
      if (impls.isEmpty) return;

      String? targetKey;
      if (arg is String && arg.isNotEmpty) {
        targetKey = arg;
      } else if (preferredNameKey != null) {
        for (final e in impls) {
          if (e is List && e.length >= 2 && e[1] == preferredNameKey) {
            targetKey = e[0].toString();
            break;
          }
        }
      }
      if (targetKey == null &&
          allowSingleFallback &&
          impls.length == 1 &&
          impls[0] is List &&
          (impls[0] as List).length >= 2 &&
          (impls[0] as List)[1] != 'privacy_mode_impl_virtual_display_tip') {
        targetKey = (impls[0] as List)[0].toString();
      }
      if (targetKey == null) return;

      final turnOn = privacyModeState.value != targetKey;
      if (turnOn && !hasPerm) return;
      if (!checkDisplayAllowed(targetKey, turnOn)) return;
      togglePrivacyModeTime = DateTime.now();
      bind.sessionTogglePrivacyMode(
        sessionId: sessionId,
        implKey: targetKey,
        on: turnOn,
      );
    }

    switch (commandId) {
      case kShortcutActionSwitchDisplayNext:
        switchDisplayBy(1);
        break;
      case kShortcutActionSwitchDisplayPrev:
        switchDisplayBy(-1);
        break;
      case kShortcutActionSwitchDisplayAll:
        final privacyMode = PrivacyModeState.find(id).value;
        if (privacyMode.isNotEmpty &&
            !allowDisplaySwitchInPrivacyMode(pi, privacyMode)) {
          return;
        }
        if (!pi.isSupportMultiDisplay || pi.displays.length <= 1) return;
        if (pi.currentDisplay == kAllDisplayValue) return;
        openDisplay(kAllDisplayValue);
        break;
      case kShortcutActionViewModeOriginal:
        await setViewStyle(kRemoteViewStyleOriginal);
        break;
      case kShortcutActionViewModeAdaptive:
        await setViewStyle(kRemoteViewStyleAdaptive);
        break;
      case kShortcutActionViewModeCustom:
        await setViewStyle(kRemoteViewStyleCustom);
        break;
      case kHudCommandSwitchToFirstDisplay:
        if (pi.displays.length <= 1 || pi.currentDisplay != kAllDisplayValue) {
          return;
        }
        openDisplay(0, updateCursorPos: isMobile);
        store.applyOptimistic((s) => s.copyWith(currentDisplay: 0));
        break;
      case kHudCommandAdjustWindow:
        ctx.onDismissSurface?.call();
        await ctx.screenAdjustor?.doAdjustWindow(ctx.context);
        break;
      case kHudCommandRotateScreen:
        ctx.onDismissSurface?.call();
        ctx.onRotateScreen?.call();
        break;
      case kHudCommandLockCanvas:
        final next = !ffi.canvasModel.locked;
        ffi.canvasModel.setLocked(next);
        store.applyOptimistic((s) => s.copyWith(canvasLocked: next));
        break;
      case kShortcutActionResetCanvas:
        ffi.cursorModel.reset();
        break;
      case kShortcutActionImageQualityBest:
        await setImageQuality(kRemoteImageQualityBest);
        break;
      case kShortcutActionImageQualityBalanced:
        await setImageQuality(kRemoteImageQualityBalanced);
        break;
      case kShortcutActionImageQualityLow:
        await setImageQuality(kRemoteImageQualityLow);
        break;
      case kHudCommandImageQualityCustom:
        ctx.onDismissSurface?.call();
        await setImageQuality(kRemoteImageQualityCustom);
        customImageQualityDialog(sessionId, id, ffi);
        break;
      case kShortcutActionRefresh:
        if (pi.version.isNotEmpty) {
          sessionRefreshVideo(sessionId, pi);
        }
        break;
      case kShortcutActionCodecAuto:
        await setCodec('auto');
        break;
      case kShortcutActionCodecVp8:
        await setCodec('vp8');
        break;
      case kShortcutActionCodecVp9:
        await setCodec('vp9');
        break;
      case kShortcutActionCodecAv1:
        await setCodec('av1');
        break;
      case kShortcutActionCodecH264:
        await setCodec('h264');
        break;
      case kShortcutActionCodecH265:
        await setCodec('h265');
        break;
      case kShortcutActionPlugOutAllVirtualDisplays:
        if (ffi.connType != ConnType.defaultConn ||
            !showVirtualDisplayMenu(ffi) ||
            PrivacyModeState.find(id).value.isNotEmpty ||
            (pi.isAmyuniIdd && pi.amyuniVirtualDisplayCount == 0)) {
          return;
        }
        bind.sessionToggleVirtualDisplay(
          sessionId: sessionId,
          index: kAllVirtualDisplay,
          on: false,
        );
        break;
      case kShortcutActionToggleShowRemoteCursor:
        if (ffiModel.viewOnly || ShowRemoteCursorLockState.find(id).value) {
          return;
        }
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'show-remote-cursor');
        ShowRemoteCursorState.find(id).value = bind.sessionGetToggleOptionSync(
            sessionId: sessionId, arg: 'show-remote-cursor');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleFollowRemoteCursor:
        const opt = 'follow-remote-cursor';
        const showOpt = 'show-remote-cursor';
        final showState = ShowRemoteCursorState.find(id);
        final lockState = ShowRemoteCursorLockState.find(id);
        final wasShowOn =
            bind.sessionGetToggleOptionSync(sessionId: sessionId, arg: showOpt);
        await bind.sessionToggleOption(sessionId: sessionId, value: opt);
        final next =
            bind.sessionGetToggleOptionSync(sessionId: sessionId, arg: opt);
        lockState.value = next;
        if (next && !wasShowOn) {
          await bind.sessionToggleOption(sessionId: sessionId, value: showOpt);
          showState.value = bind.sessionGetToggleOptionSync(
              sessionId: sessionId, arg: showOpt);
        }
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleFollowRemoteWindow:
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'follow-remote-window');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleZoomCursor:
        await bind.sessionToggleOption(
            sessionId: sessionId, value: kOptionZoomCursor);
        PeerBoolOption.find(id, kOptionZoomCursor).value =
            bind.sessionGetToggleOptionSync(
                sessionId: sessionId, arg: kOptionZoomCursor);
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleQualityMonitor:
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'show-quality-monitor');
        ffi.qualityMonitorModel.checkShowQualityMonitor(sessionId);
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleTrueColor:
        await bind.sessionToggleOption(sessionId: sessionId, value: 'i444');
        bind.sessionChangePreferCodec(sessionId: sessionId);
        store.syncNow(ffi);
        break;
      case kHudCommandToggleDisplaysIndividualWindows:
        final next = !store.snapshot.value.displaysAsIndividualWindows;
        await bind.sessionSetDisplaysAsIndividualWindows(
            sessionId: sessionId, value: next ? 'Y' : 'N');
        store.applyOptimistic(
            (s) => s.copyWith(displaysAsIndividualWindows: next));
        break;
      case kHudCommandToggleUseAllMyDisplays:
        final next = !store.snapshot.value.useAllMyDisplays;
        await bind.sessionSetUseAllMyDisplaysForTheRemoteSession(
            sessionId: sessionId, value: next ? 'Y' : 'N');
        store.applyOptimistic((s) => s.copyWith(useAllMyDisplays: next));
        break;
      case kShortcutActionKeyboardModeLegacy:
        await setKeyboardMode(kKeyLegacyMode);
        break;
      case kShortcutActionKeyboardModeMap:
        await setKeyboardMode(kKeyMapMode);
        break;
      case kShortcutActionKeyboardModeTranslate:
        await setKeyboardMode(kKeyTranslateMode);
        break;
      case kShortcutActionToggleViewOnly:
        if (versionCmp(pi.version, '1.2.0') < 0 || !ffiModel.keyboard) return;
        await bind.sessionToggleOption(
            sessionId: sessionId, value: kOptionToggleViewOnly);
        final viewOnly = await bind.sessionGetToggleOption(
                sessionId: sessionId, arg: kOptionToggleViewOnly) ??
            !ffiModel.viewOnly;
        ffiModel.setViewOnly(id, viewOnly);
        final showMyCursor = await bind.sessionGetToggleOption(
                sessionId: sessionId, arg: kOptionToggleShowMyCursor) ??
            ffiModel.showMyCursor;
        ffiModel.setShowMyCursor(showMyCursor);
        if (viewOnly && ffi.inputModel.relativeMouseMode.value) {
          ffi.inputModel.setRelativeMouseMode(false);
        }
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleShowMyCursor:
        await bind.sessionToggleOption(
            sessionId: sessionId, value: kOptionToggleShowMyCursor);
        final showMyCursor = await bind.sessionGetToggleOption(
                sessionId: sessionId, arg: kOptionToggleShowMyCursor) ??
            false;
        ffiModel.setShowMyCursor(showMyCursor);
        if (showMyCursor && !ffiModel.viewOnly) {
          await bind.sessionToggleOption(
              sessionId: sessionId, value: kOptionToggleViewOnly);
          final viewOnly = await bind.sessionGetToggleOption(
                  sessionId: sessionId, arg: kOptionToggleViewOnly) ??
              false;
          ffiModel.setViewOnly(id, viewOnly);
        }
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleBlockInput:
        if (ffi.connType != ConnType.defaultConn ||
            !ffiModel.keyboard ||
            ffiModel.permissions['block_input'] == false ||
            pi.platform != kPeerPlatformWindows) {
          return;
        }
        final blockInput = BlockInputState.find(id);
        if (ffiModel.viewOnly && !blockInput.value) {
          return;
        }
        await bind.sessionToggleOption(
          sessionId: sessionId,
          value: '${blockInput.value ? 'un' : ''}block-input',
        );
        blockInput.value = !blockInput.value;
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleRelativeMouseMode:
        if (!isDesktop || isWeb) return;
        ctx.onDismissSurface?.call();
        ffi.inputModel.toggleRelativeMouseMode();
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleSwapCtrlCmd:
        if (!ffiModel.keyboard || ffiModel.viewOnly) return;
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'allow_swap_key');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleReverseMouseWheel:
        if (!ffiModel.keyboard || ffiModel.viewOnly) return;
        var cur =
            bind.sessionGetReverseMouseWheelSync(sessionId: sessionId) ?? '';
        if (cur.isEmpty) {
          cur = bind.mainGetUserDefaultOption(key: kKeyReverseMouseWheel);
        }
        await bind.sessionSetReverseMouseWheel(
            sessionId: sessionId, value: cur == 'Y' ? 'N' : 'Y');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleSwapLeftRightMouse:
        if (!ffiModel.keyboard || ffiModel.viewOnly) return;
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'swap-left-right-mouse');
        store.syncNow(ffi);
        break;
      case kHudCommandTrackpadSpeed:
        if (ffiModel.viewOnly) return;
        ctx.onDismissSurface?.call();
        trackpadSpeedDialog(sessionId, ffi);
        break;
      case kHudCommandLocalKeyboardType:
        if (ffiModel.viewOnly) return;
        final lp = getLocalPlatformForKBLayoutType(pi.platform);
        if (lp.isNotEmpty) {
          ctx.onDismissSurface?.call();
          showKBLayoutTypeChooser(lp, ffi.dialogManager);
        }
        break;
      case kHudCommandTogglePassThrough:
        final next = !ShortcutModel.isPassThrough();
        await ShortcutModel.setPassThrough(next);
        store.applyOptimistic((s) => s.copyWith(shortcutsPassThrough: next));
        break;
      case kHudCommandResetWaylandKeyboard:
        var persistedCleared = false;
        try {
          await bind.mainSetPeerOption(
            id: id,
            key: kPeerOptionAllowWaylandKeyboard,
            value: bool2option(kPeerOptionAllowWaylandKeyboard, false),
          );
          persistedCleared = true;
        } catch (e) {
          debugPrint('Failed to clear Wayland keyboard permission: $e');
        } finally {
          clearWaylandKeyboardPromptSuppressedForConnection(
              sessionId.toString());
          ffi.inputModel.keyboardInputAllowed = false;
          if (isMobile) {
            await ffi.invokeMethod('enable_soft_keyboard', false);
          }
        }
        showToast(translate(persistedCleared ? 'Successful' : 'Failed'));
        store.syncNow(ffi);
        break;
      case kHudCommandToggleMobileActionsOverlay:
        ffi.dialogManager.setMobileActionsOverlayVisible(
            !ffi.dialogManager.mobileActionsOverlayVisible.value);
        store.syncNow(ffi);
        break;
      case kHudCommandMobileBack:
        ffi.inputModel.onMobileBack();
        break;
      case kHudCommandMobileHome:
        ffi.inputModel.onMobileHome();
        break;
      case kHudCommandMobileApps:
        ffi.inputModel.onMobileApps();
        break;
      case kHudCommandMobileVolUp:
        ffi.inputModel.onMobileVolumeUp();
        break;
      case kHudCommandMobileVolDown:
        ffi.inputModel.onMobileVolumeDown();
        break;
      case kHudCommandMobilePower:
        ffi.inputModel.onMobilePower();
        break;
      case kShortcutActionToggleMute:
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.permissions['audio'] == false) {
          return;
        }
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'disable-audio');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleDisableClipboard:
        if (ffi.connType != ConnType.defaultConn ||
            !ffiModel.keyboard ||
            ffiModel.permissions['clipboard'] == false ||
            ffiModel.viewOnly) {
          return;
        }
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'disable-clipboard');
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleEnableFileCopyPaste:
        if (ffi.connType != ConnType.defaultConn ||
            !ffiModel.keyboard ||
            ffiModel.permissions['file'] == false ||
            ffiModel.viewOnly) {
          return;
        }
        await bind.sessionToggleOption(
            sessionId: sessionId, value: kOptionEnableFileCopyPaste);
        store.syncNow(ffi);
        break;
      case kShortcutActionSendClipboardKeystrokes:
        if (ffi.connType != ConnType.defaultConn ||
            pi.platform == kPeerPlatformAndroid ||
            ffiModel.permissions['keyboard'] == false ||
            ffiModel.viewOnly) {
          return;
        }
        ctx.onDismissSurface?.call();
        Future<void> sendText() async {
          final data = await Clipboard.getData(Clipboard.kTextPlain);
          if (data?.text != null) {
            bind.sessionInputString(
                sessionId: sessionId, value: data!.text ?? '');
          }
        }
        final isWaylandPeer =
            pi.platform == kPeerPlatformLinux && pi.isWayland;
        final allowWaylandKeyboard =
            mainGetPeerBoolOptionSync(id, kPeerOptionAllowWaylandKeyboard);
        if (shouldShowWaylandKeyboardPrompt(
          connectionId: sessionId.toString(),
          isWaylandPeer: isWaylandPeer,
          allowWaylandKeyboardRemembered: allowWaylandKeyboard,
        )) {
          ffi.inputModel.keyboardInputAllowed = false;
          showWaylandKeyboardInputWarningDialog(
            id: id,
            connectionId: sessionId.toString(),
            ffi: ffi,
            onEnable: sendText,
          );
          return;
        }
        await sendText();
        break;
      case kHudCommandOpenFileTransfer:
      case kHudCommandOpenViewCamera:
      case kHudCommandOpenTerminal:
      case kHudCommandOpenTcpTunneling:
        if (ctx.context == null) return;
        ctx.onDismissSurface?.call();
        final connToken = bind.sessionGetConnToken(sessionId: sessionId);
        connect(
          ctx.context!,
          id,
          loginMethod: bind.sessionGetCommonSync(
                  sessionId: sessionId, key: 'login_method', param: '') ??
              '',
          isFileTransfer: commandId == kHudCommandOpenFileTransfer,
          isViewCamera: commandId == kHudCommandOpenViewCamera,
          isTerminal: commandId == kHudCommandOpenTerminal,
          isTcpTunneling: commandId == kHudCommandOpenTcpTunneling,
          connToken: connToken,
        );
        break;
      case kShortcutActionToggleRecording:
        if (isWeb || isIOS) return;
        if (!ffi.recordingModel.start &&
            ffiModel.permissions['recording'] == false) {
          return;
        }
        ffi.recordingModel.toggle();
        store.syncNow(ffi);
        break;
      case kShortcutActionScreenshot:
        if (!isDesktop || ffiModel.timerScreenshot != null) return;
        if (bind.sessionGetCommonSync(
                sessionId: sessionId,
                key: 'is_screenshot_supported',
                param: '') !=
            'true') {
          return;
        }
        ctx.onDismissSurface?.call();
        if (pi.currentDisplay == kAllDisplayValue) {
          msgBox(
            sessionId,
            'custom-nook-nocancel-hasclose-info',
            'Take screenshot',
            'screenshot-merged-screen-not-supported-tip',
            '',
            ffi.dialogManager,
          );
        } else {
          bind.sessionTakeScreenshot(
              sessionId: sessionId, display: pi.currentDisplay);
          ffiModel.timerScreenshot = Timer(const Duration(seconds: 30), () {
            ffiModel.timerScreenshot = null;
            store.syncNow(ffi);
          });
          store.startScreenshotCooldown(ffi, seconds: 30);
        }
        break;
      case kShortcutActionToggleChat:
        ctx.onDismissSurface?.call();
        if (ctx.onMobileTextChat != null) {
          ctx.onMobileTextChat!();
        } else {
          ffi.chatModel
              .changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
          ffi.chatModel.toggleChatOverlay();
        }
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleVoiceCall:
        if (isWeb || isIOS) return;
        final status = ffi.chatModel.voiceCallStatus.value;
        if (status == VoiceCallStatus.connected ||
            status == VoiceCallStatus.waitingForResponse) {
          bind.sessionCloseVoiceCall(sessionId: sessionId);
        } else {
          bind.sessionRequestVoiceCall(sessionId: sessionId);
        }
        store.syncNow(ffi);
        break;
      case kHudCommandOpenNote:
        ctx.onDismissSurface?.call();
        final isLogin = bind.mainGetLocalOption(key: 'access_token').isNotEmpty;
        if (!isLogin) {
          final res = await loginDialog();
          if (res != true) return;
          if (isDesktop) {
            rustDeskWinManager.call(
                WindowType.Main, kWindowRefreshCurrentUser, '');
          }
        }
        showAuditDialog(ffi);
        break;
      case kHudCommandCopyFingerprint:
        ctx.onDismissSurface?.call();
        onCopyFingerprint(FingerprintState.find(id).value);
        break;
      case kShortcutActionPrivacyMode1:
        togglePrivacyImpl(
          arg is String ? null : 'privacy_mode_impl_mag_tip',
          allowSingleFallback: true,
        );
        store.syncNow(ffi);
        break;
      case kShortcutActionPrivacyMode2:
        togglePrivacyImpl('privacy_mode_impl_virtual_display_tip');
        store.syncNow(ffi);
        break;
      case kHudCommandExitPrivacyMode:
        final privacyModeState = PrivacyModeState.find(id);
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.viewOnly ||
            privacyModeState.isEmpty) {
          return;
        }
        final impls =
            pi.platformAdditions[kPlatformAdditionsSupportedPrivacyModeImpl]
                as List<dynamic>?;
        togglePrivacyModeTime = DateTime.now();
        if (impls == null) {
          bind.sessionToggleOption(sessionId: sessionId, value: 'privacy-mode');
        } else {
          bind.sessionTogglePrivacyMode(
            sessionId: sessionId,
            implKey: privacyModeState.value,
            on: false,
          );
        }
        store.syncNow(ffi);
        break;
      case kShortcutActionToggleLockAfterSessionEnd:
        if (ffi.connType != ConnType.defaultConn ||
            !ffiModel.keyboard ||
            ffiModel.isPeerAndroid ||
            ffiModel.viewOnly) {
          return;
        }
        await bind.sessionToggleOption(
            sessionId: sessionId, value: 'lock-after-session-end');
        store.syncNow(ffi);
        break;
      case kHudCommandRequestElevation:
        ctx.onDismissSurface?.call();
        showRequestElevationDialog(sessionId, ffi.dialogManager);
        break;
      case kHudCommandOsPassword:
        ctx.onDismissSurface?.call();
        await handleOsPasswordAction(sessionId, ffi.dialogManager);
        break;
      case kHudCommandEditOsPassword:
        ctx.onDismissSurface?.call();
        handleOsPasswordEditIcon(sessionId, ffi.dialogManager);
        break;
      case kShortcutActionInsertLock:
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.viewOnly ||
            !ffiModel.keyboard) {
          return;
        }
        ctx.onDismissSurface?.call();
        if (ctx.fromShortcut || await confirmDanger()) {
          bind.sessionLockScreen(sessionId: sessionId);
        }
        break;
      case kShortcutActionSendCtrlAltDel:
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.viewOnly ||
            !ffiModel.keyboard ||
            !(pi.platform == kPeerPlatformLinux || pi.sasEnabled)) {
          return;
        }
        ctx.onDismissSurface?.call();
        if (ctx.fromShortcut || await confirmDanger()) {
          bind.sessionCtrlAltDel(sessionId: sessionId);
        }
        break;
      case kHudCommandDesktopPrev:
      case kHudCommandDesktopNext:
      case kHudCommandDesktopOverview:
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.viewOnly ||
            !ffiModel.keyboard ||
            (pi.platform != kPeerPlatformMacOS &&
                pi.platform != kPeerPlatformWindows)) {
          return;
        }
        if (commandId == kHudCommandDesktopOverview) {
          ctx.onDismissSurface?.call();
        }
        final keyName = commandId == kHudCommandDesktopPrev
            ? 'DESKTOP_PREV'
            : (commandId == kHudCommandDesktopNext
                ? 'DESKTOP_NEXT'
                : 'DESKTOP_OVERVIEW');
        bind.sessionInputKey(
          sessionId: sessionId,
          name: keyName,
          down: true,
          press: false,
          alt: false,
          ctrl: false,
          shift: false,
          command: false,
        );
        break;
      case kShortcutActionSwitchSides:
        if (ffi.connType != ConnType.defaultConn ||
            !isDesktop ||
            !ffiModel.keyboard ||
            pi.platform == kPeerPlatformAndroid ||
            versionCmp(pi.version, '1.2.0') < 0 ||
            bind.peerGetSessionsCount(
                    id: id, connType: ffi.connType.index) !=
                1) {
          return;
        }
        ctx.onDismissSurface?.call();
        if (await confirmDanger()) {
          await bind.sessionSwitchSides(sessionId: sessionId);
          closeConnection(id: id);
        }
        break;
      case kShortcutActionRestartRemote:
        if (ffi.connType != ConnType.defaultConn ||
            ffiModel.permissions['restart'] == false ||
            !(pi.platform == kPeerPlatformLinux ||
                pi.platform == kPeerPlatformWindows ||
                pi.platform == kPeerPlatformMacOS)) {
          return;
        }
        ctx.onDismissSurface?.call();
        if (await confirmDanger()) {
          bind.sessionRestartRemoteDevice(sessionId: sessionId);
        }
        break;
      case kHudCommandDisconnect:
        ctx.onDismissSurface?.call();
        if (isMobile) {
          clientClose(sessionId, ffi);
        } else {
          if (!ctx.fromShortcut && !await confirmDanger()) return;
          if (await showConnEndAuditDialogCloseCanceled(ffi: ffi)) {
            return;
          }
          closeConnection(id: id);
        }
        break;
      case kShortcutActionPinToolbar:
        ctx.toolbarState?.switchPin();
        break;
      case kShortcutActionToggleFullscreen:
        if (isDesktop || isWeb) {
          stateGlobal.setFullscreen(!stateGlobal.fullscreen.value);
          store.syncNow(ffi);
        }
        break;
      case kShortcutActionToggleToolbar:
        ctx.toolbarState?.switchHide(sessionId);
        break;
      case kShortcutActionCloseTab:
        final tc = ctx.tabController;
        if (tc != null) {
          if (await desktopTryShowTabAuditDialogCloseCancelled(
            id: id,
            tabController: tc,
          )) {
            return;
          }
          tc.closeBy(id);
        }
        break;
      case kShortcutActionSwitchTabNext:
      case kShortcutActionSwitchTabPrev:
        final tc = ctx.tabController;
        if (tc != null) {
          final tabs = tc.state.value.tabs;
          if (tabs.length <= 1) return;
          final cur = tabs.indexWhere((t) => t.key == id);
          if (cur < 0) return;
          final delta = commandId == kShortcutActionSwitchTabNext ? 1 : -1;
          final next = (cur + delta + tabs.length) % tabs.length;
          tc.jumpTo(next);
        }
        break;
    }
  }

  /// Registers all shortcut-capable commands on [ffi.shortcutModel] directly
  /// from this registry, replacing UI-building side-effect registration.
  static void bindToShortcutModel({
    required BuildContext context,
    required String id,
    required FFI ffi,
    DesktopTabController? tabController,
    ToolbarState? toolbarState,
    VoidCallback? onMobileTextChat,
  }) {
    final store = SessionCapabilityStore.obtain(id);
    for (final d in descriptors) {
      final actionId = d.shortcutActionId;
      if (actionId == null) continue;
      if (actionId == kShortcutActionToggleFullscreen &&
          !(isDesktop || isWeb)) {
        continue;
      }
      if (actionId == kShortcutActionToggleVoiceCall && (isWeb || isIOS)) {
        continue;
      }
      if (actionId == kShortcutActionToggleRelativeMouseMode &&
          (!isDesktop || isWeb)) {
        continue;
      }
      if ((actionId == kShortcutActionSwitchTabNext ||
              actionId == kShortcutActionSwitchTabPrev ||
              actionId == kShortcutActionCloseTab) &&
          tabController == null) {
        continue;
      }
      if ((actionId == kShortcutActionToggleToolbar ||
              actionId == kShortcutActionPinToolbar) &&
          toolbarState == null) {
        continue;
      }

      ffi.shortcutModel.register(actionId, () async {
        if (ffi.closed) return;
        store.syncNow(ffi);
        await execute(
          d.id,
          SessionCommandContext(
            context: context.mounted ? context : null,
            id: id,
            ffi: ffi,
            store: store,
            tabController: tabController,
            toolbarState: toolbarState,
            onMobileTextChat: onMobileTextChat,
            fromShortcut: true,
          ),
        );
      });
    }
  }
}
