import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../common.dart';
import '../../../common/session_hud/capability_store.dart';
import '../../../common/session_hud/command_registry.dart';
import '../../../common/session_hud/hud_visibility.dart';
import '../../../common/session_hud/hud_widgets.dart';
import '../../../common/shared_state.dart';
import '../../../consts.dart';
import '../../../models/chat_model.dart';
import '../../../models/model.dart';
import '../../screen_rotation.dart';

enum _MobileBarSlotKind {
  keyboard,
  desktops,
  rotate,
  domain,
}

class _MobileBarSlot {
  final _MobileBarSlotKind kind;
  final CommandDomain? domain;

  const _MobileBarSlot.keyboard()
      : kind = _MobileBarSlotKind.keyboard,
        domain = null;

  const _MobileBarSlot.desktops()
      : kind = _MobileBarSlotKind.desktops,
        domain = null;

  const _MobileBarSlot.rotate()
      : kind = _MobileBarSlotKind.rotate,
        domain = null;

  const _MobileBarSlot.domain(CommandDomain this.domain)
      : kind = _MobileBarSlotKind.domain;
}

/// Canvas-First Mobile HUD Control Surface (Opus redesign).
///
/// Layout zones:
/// - Portrait & Landscape frosted-glass Workbench (`HudSurfaceLevel.glass`,
///   radius 22, >=48dp touch targets, Priority+ zero-scroll slots, semantic
///   active-state dots, and isolated 2-step 3s disconnect confirmation).
/// - Bottom-left thumb-zone status lane (`Alignment.bottomLeft`) in both
///   expanded and collapsed states, never entering top-center or colliding
///   with top-right `QualityMonitor`.
/// - Left-edge vertical frosted-glass status beacon (`Alignment.centerLeft`)
///   while soft keyboard or gesture help is visible, keeping active modes
///   visible and 1-tap exitable with zero occlusion over `KeyHelpTools`.
/// - Portrait bottom drawer (max 66% height) & Landscape right floating drawer
///   (width 420dp) using `HudSurfaceLevel.glassStrong`.
class MobileHudOverlay extends StatefulWidget {
  final String id;
  final FFI ffi;
  final bool expanded;
  final bool keyboardVisible;
  final bool gestureHelpVisible;
  final MobileScreenRotationController screenRotation;
  final VoidCallback onToggleExpanded;
  final VoidCallback onOpenKeyboard;
  final VoidCallback onCloseKeyboardOrGestureHelp;
  final VoidCallback onToggleGestureHelp;
  final VoidCallback onToggleTouchMode;
  final ValueChanged<bool> onTwoFingerScrollChanged;
  final VoidCallback onOpenTextChat;
  final VoidCallback onRequestRotateSheet;
  final VoidCallback onRequestDisconnect;
  final void Function({bool allowSoftKeyboard})? onPrepareOverlayInteraction;
  final VoidCallback? onOverlayInteractionClosed;

  const MobileHudOverlay({
    Key? key,
    required this.id,
    required this.ffi,
    required this.expanded,
    required this.keyboardVisible,
    required this.gestureHelpVisible,
    required this.screenRotation,
    required this.onToggleExpanded,
    required this.onOpenKeyboard,
    required this.onCloseKeyboardOrGestureHelp,
    required this.onToggleGestureHelp,
    required this.onToggleTouchMode,
    required this.onTwoFingerScrollChanged,
    required this.onOpenTextChat,
    required this.onRequestRotateSheet,
    required this.onRequestDisconnect,
    this.onPrepareOverlayInteraction,
    this.onOverlayInteractionClosed,
  }) : super(key: key);

  @override
  State<MobileHudOverlay> createState() => _MobileHudOverlayState();
}

class _MobileHudOverlayState extends State<MobileHudOverlay>
    with SingleTickerProviderStateMixin {
  static const Duration _kDisconnectArmWindow = Duration(seconds: 3);

  late final SessionCapabilityStore _store;
  late final AnimationController _disconnectController;

  CommandDomain? _openDomain;
  bool _openedViaOverflow = false;
  List<CommandDomain> _lastOverflowDomains = const [];
  bool _rotateOverflowed = false;
  bool _paletteOpen = false;
  bool _disconnectArmed = false;
  bool _edgeBeaconExpanded = false;

  Worker? _privacyWorker;
  Worker? _displayWorker;
  Worker? _blockInputWorker;
  Worker? _voiceWorker;
  Worker? _piSetWorker;

  @override
  void initState() {
    super.initState();
    _store = SessionCapabilityStore.obtain(widget.id);
    _disconnectController = AnimationController(
      vsync: this,
      duration: _kDisconnectArmWindow,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed &&
            mounted &&
            _disconnectArmed) {
          setState(() => _disconnectArmed = false);
        }
      });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_store.refreshAsync(widget.ffi));
    });
    _privacyWorker =
        ever(PrivacyModeState.find(widget.id), (_) => _syncSnapshot());
    _displayWorker = ever(CurrentDisplayState.find(widget.id), (_) {
      _syncSnapshot();
      unawaited(_store.refreshAsync(widget.ffi));
    });
    _blockInputWorker =
        ever(BlockInputState.find(widget.id), (_) => _syncSnapshot());
    _voiceWorker =
        ever(widget.ffi.chatModel.voiceCallStatus, (_) => _syncSnapshot());
    _piSetWorker = ever(widget.ffi.ffiModel.pi.isSet, (ready) {
      if (ready) unawaited(_store.refreshAsync(widget.ffi));
    });
    widget.ffi.ffiModel.addListener(_syncSnapshot);
    widget.ffi.recordingModel.addListener(_syncSnapshot);
    widget.ffi.canvasModel.addListener(_syncSnapshot);
  }

  @override
  void didUpdateWidget(covariant MobileHudOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expanded && !widget.expanded) {
      final wasPaletteOpen = _paletteOpen;
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
      _disarmDisconnect(notify: false);
      if (wasPaletteOpen) {
        widget.onOverlayInteractionClosed?.call();
      }
    }
    if ((widget.keyboardVisible || widget.gestureHelpVisible) &&
        !(oldWidget.keyboardVisible || oldWidget.gestureHelpVisible)) {
      _openDomain = null;
      _openedViaOverflow = false;
      _disarmDisconnect(notify: false);
    } else if (widget.keyboardVisible && _openDomain != null) {
      _openDomain = null;
      _openedViaOverflow = false;
    }
    if (!widget.keyboardVisible &&
        !widget.gestureHelpVisible &&
        (oldWidget.keyboardVisible || oldWidget.gestureHelpVisible)) {
      _edgeBeaconExpanded = false;
    }
  }

  @override
  void dispose() {
    _disconnectController.dispose();
    _privacyWorker?.dispose();
    _displayWorker?.dispose();
    _blockInputWorker?.dispose();
    _voiceWorker?.dispose();
    _piSetWorker?.dispose();
    widget.ffi.ffiModel.removeListener(_syncSnapshot);
    widget.ffi.recordingModel.removeListener(_syncSnapshot);
    widget.ffi.canvasModel.removeListener(_syncSnapshot);
    super.dispose();
  }

  void _syncSnapshot() {
    if (!mounted || widget.ffi.closed) return;
    _store.syncNow(widget.ffi);
  }

  void _armDisconnect() {
    final wasPaletteOpen = _paletteOpen;
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
      _disconnectArmed = true;
    });
    if (wasPaletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
    _disconnectController.forward(from: 0.0);
  }

  void _disarmDisconnect({bool notify = true}) {
    if (!_disconnectArmed && !_disconnectController.isAnimating) return;
    _disconnectController.stop();
    _disconnectController.reset();
    if (notify && mounted) {
      setState(() => _disconnectArmed = false);
    } else {
      _disconnectArmed = false;
    }
  }

  void _onTapDisconnect() {
    if (!_disconnectArmed) {
      _armDisconnect();
      return;
    }
    _disarmDisconnect(notify: false);
    _dismissSurfaces();
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    widget.onRequestDisconnect();
  }

  void _dismissSurfaces() {
    if (_openDomain == null &&
        !_paletteOpen &&
        !_disconnectArmed &&
        !_edgeBeaconExpanded) {
      return;
    }
    final wasPaletteOpen = _paletteOpen;
    _disarmDisconnect(notify: false);
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
      _edgeBeaconExpanded = false;
    });
    if (wasPaletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
  }

  void _toggleDomain(CommandDomain domain, {bool viaOverflow = false}) {
    _store.syncNow(widget.ffi);
    _disarmDisconnect(notify: false);
    final closing = _openDomain == domain;
    final wasPaletteOpen = _paletteOpen;
    if (wasPaletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
    if (!closing) {
      widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    }
    setState(() {
      _paletteOpen = false;
      _edgeBeaconExpanded = false;
      if (closing) {
        _openDomain = null;
        _openedViaOverflow = false;
      } else {
        _openDomain = domain;
        _openedViaOverflow = viaOverflow;
      }
    });
  }

  void _openDomainFromBadge(CommandDomain domain) {
    _store.syncNow(widget.ffi);
    _disarmDisconnect(notify: false);
    final wasPaletteOpen = _paletteOpen;
    if (wasPaletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    if (!widget.expanded) {
      widget.onToggleExpanded();
    }
    setState(() {
      _paletteOpen = false;
      _edgeBeaconExpanded = false;
      _openDomain = domain;
      _openedViaOverflow = false;
    });
  }

  void _openDomainFromInputBeacon(CommandDomain domain) {
    _store.syncNow(widget.ffi);
    _disarmDisconnect(notify: false);
    setState(() {
      _edgeBeaconExpanded = false;
      _openDomain = domain;
      _openedViaOverflow = false;
    });
    widget.onCloseKeyboardOrGestureHelp();
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    if (!widget.expanded) {
      widget.onToggleExpanded();
    }
  }

  void _openPalette() {
    _store.syncNow(widget.ffi);
    _disarmDisconnect(notify: false);
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: true);
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _edgeBeaconExpanded = false;
      _paletteOpen = true;
    });
  }

  void _onTapRotate() {
    _disarmDisconnect(notify: false);
    _dismissSurfaces();
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    widget.onRequestRotateSheet();
  }

  SessionCommandContext _buildCommandContext({bool dismissAfter = false}) {
    return SessionCommandContext(
      context: mounted ? context : null,
      id: widget.id,
      ffi: widget.ffi,
      store: _store,
      onMobileTextChat: widget.onOpenTextChat,
      onRotateScreen: () {
        widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
        widget.onRequestRotateSheet();
      },
      onDismissSurface: dismissAfter ? _dismissSurfaces : null,
    );
  }

  Future<void> _execCommand(String commandId, {bool dismiss = false}) async {
    _disarmDisconnect(notify: false);
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    await SessionCommandRegistry.execute(
      commandId,
      _buildCommandContext(dismissAfter: dismiss),
    );
    _syncSnapshot();
  }

  Future<void> _execBadgeExit(ActiveStatusBadgeDescriptor badge) async {
    _disarmDisconnect(notify: false);
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    await exitHudBadgeWithUndo(
      context,
      badge,
      run: (commandId) async {
        await SessionCommandRegistry.execute(
          commandId,
          _buildCommandContext(),
        );
        _syncSnapshot();
      },
    );
  }

  /// Resolves the highest-priority semantic dot `(color, pulse)` for [domain],
  /// or `null` when that domain is in its default state.
  (Color color, bool pulse)? _domainIndicator(
    CommandDomain domain,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
    HudSurfacePalette palette,
  ) {
    for (final badge in badges) {
      if (badge.ownerDomain == domain) {
        return (palette.toneFg(badge.tone), badge.pulse);
      }
    }
    if (domain == CommandDomain.collab && snap.unreadChatCount > 0) {
      return (palette.accent, false);
    }
    if (domain == CommandDomain.security && snap.privacyModeActive.isNotEmpty) {
      return (palette.privacyFg, false);
    }
    return null;
  }

  /// Resolves the semantic dot `(color, pulse)` for the "More" button by
  /// scanning all domains currently housed inside the "More" drawer.
  (Color color, bool pulse)? _moreIndicator(
    List<CommandDomain> moreDomains,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
    HudSurfacePalette palette,
  ) {
    for (final badge in badges) {
      if (moreDomains.contains(badge.ownerDomain)) {
        return (palette.toneFg(badge.tone), badge.pulse);
      }
    }
    if (moreDomains.contains(CommandDomain.security) &&
        snap.privacyModeActive.isNotEmpty) {
      return (palette.privacyFg, false);
    }
    if (moreDomains.contains(CommandDomain.collab) &&
        snap.unreadChatCount > 0) {
      return (palette.accent, false);
    }
    return null;
  }

  List<CommandDomain> _computeMoreDomains(List<CommandDomain> overflowDomains) {
    final result = <CommandDomain>[...overflowDomains];
    if (!result.contains(CommandDomain.security)) {
      result.add(CommandDomain.security);
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ThemeData.dark(),
      child: Builder(builder: (context) {
        return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width;
      final height = constraints.maxHeight.isFinite
          ? constraints.maxHeight
          : MediaQuery.sizeOf(context).height;
      final isLandscape = width > height;

      return Obx(() {
        final snap = _store.snapshot.value;
        final ready =
            widget.ffi.ffiModel.pi.displays.isNotEmpty || snap.displaysCount > 0;
        if (!ready) return const SizedBox.shrink();

        final badges = computeActiveStatusBadges(snap);
        final palette = HudSurfacePalette.of(context);
        final inputOverlayActive =
            widget.keyboardVisible || widget.gestureHelpVisible;
        final showDrawer = _openDomain != null && !inputOverlayActive;
        final needLightDismissBackdrop = showDrawer ||
            _disconnectArmed ||
            (inputOverlayActive && _edgeBeaconExpanded && badges.isNotEmpty);

        // Compute Priority+ workbench layout synchronously so both the
        // workbench and the "More" drawer read identical overflow domains.
        final partition = _partitionWorkbench(
          snap: snap,
          badges: badges,
          viewportWidth: width,
          isLandscape: isLandscape,
        );
        final moreDomains = _computeMoreDomains(partition.overflowDomains);
        _lastOverflowDomains = partition.overflowDomains;
        _rotateOverflowed = partition.rotateOverflowed;

        // Status lane sits on bottom-left:
        // - Collapsed: peer to bottom-right collapsed pill (same row).
        // - Landscape wide expanded: peer to bottom-right workbench when both
        //   fit cleanly on the bottom edge; steps 10dp above workbench on
        //   narrower landscape viewports.
        // - Portrait expanded: 10dp above the 62dp bottom workbench.
        final double statusLaneBottom;
        if (!widget.expanded) {
          statusLaneBottom = 18;
        } else if (isLandscape && partition.sideBySideStatusFits) {
          statusLaneBottom = 16;
        } else {
          final barH = isLandscape ? 56.0 : 62.0;
          statusLaneBottom = 12.0 + barH + 10.0;
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            // Light-dismiss backdrop for open drawer, armed disconnect, or
            // expanded left-edge status flyout.
            if (needLightDismissBackdrop)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _dismissSurfaces,
                  child: const SizedBox.expand(),
                ),
              ),

            // Bottom-left thumb-zone status lane (both expanded & collapsed,
            // clear of top-center forbidden zone and top-right QualityMonitor).
            if (badges.isNotEmpty && !inputOverlayActive && !showDrawer)
              SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      isLandscape ? 16 : 12,
                      0,
                      widget.expanded ? 12 : 96,
                      statusLaneBottom,
                    ),
                    child: _buildStatusLane(
                      palette: palette,
                      badges: badges,
                      maxWidth: math.max(
                        120.0,
                        width -
                            (isLandscape ? 16.0 : 12.0) -
                            (widget.expanded
                                ? (isLandscape &&
                                        partition.sideBySideStatusFits
                                    ? width - 220.0
                                    : 12.0)
                                : 96.0),
                      ),
                    ),
                  ),
                ),
              ),

            // Main bottom HUD surface: left-edge status beacon while keyboard
            // KeyHelpTools / GestureHelp is active, collapsed corner pill, or
            // expanded frosted-glass Workbench.
            if (inputOverlayActive) ...[
              if (badges.isNotEmpty)
                _buildLeftEdgeStatusBeacon(palette, badges, width),
            ] else if (!widget.expanded)
              _buildCollapsedFloatingPill(palette, badges)
            else
              _buildWorkbench(
                context: context,
                palette: palette,
                snap: snap,
                badges: badges,
                visibleSlots: partition.visibleSlots,
                moreDomains: moreDomains,
                isLandscape: isLandscape,
              ),

            // Portrait bottom drawer (<=66% height) or Landscape right
            // floating drawer (420dp wide).
            if (showDrawer)
              _buildDomainDrawer(
                context: context,
                palette: palette,
                snap: snap,
                badges: badges,
                moreDomains: moreDomains,
                viewportWidth: width,
                viewportHeight: height,
                isLandscape: isLandscape,
              ),

            // Tier 3 searchable Command Palette.
            if (_paletteOpen)
              Positioned.fill(
                child: HudCommandPaletteDialog(
                  store: _store,
                  contextFactory: _buildCommandContext,
                  onClose: _dismissSurfaces,
                ),
              ),
          ],
        );
      });
    });
      }),
    );
  }

  // ── 1. Bottom-Left Thumb-Zone Status Lane ─────────────────────────────────

  Widget _buildStatusLane({
    required HudSurfacePalette palette,
    required List<ActiveStatusBadgeDescriptor> badges,
    required double maxWidth,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: HudGlassSurface(
            level: HudSurfaceLevel.glass,
            borderRadius: BorderRadius.circular(999),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
            child: HudActiveBadgesStrip(
              badges: badges,
              compact: false,
              maxVisible: 2,
              onTapBadgeBody: (b) => _openDomainFromBadge(b.ownerDomain),
              onExitBadge: _execBadgeExit,
              onTapOverflowCount: () =>
                  _openDomainFromBadge(CommandDomain.hudChrome),
            ),
          ),
        ),
      ),
    );
  }

  // ── 2. Soft-Keyboard / Gesture-Help State: Left-Edge Status Beacon ────────

  Widget _buildLeftEdgeStatusBeacon(
    HudSurfacePalette palette,
    List<ActiveStatusBadgeDescriptor> badges,
    double viewportWidth,
  ) {
    final visibleDots = badges.take(5).toList(growable: false);
    final extraDots = badges.length - visibleDots.length;

    final tab = Tooltip(
      message: translate('Active modes'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () =>
            setState(() => _edgeBeaconExpanded = !_edgeBeaconExpanded),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minWidth: 32, minHeight: 48),
          child: HudGlassSurface(
            level: HudSurfaceLevel.glassStrong,
            borderRadius: const BorderRadius.horizontal(
              right: Radius.circular(HudTokens.radiusLg),
            ),
            padding: const EdgeInsets.fromLTRB(7, 10, 8, 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < visibleDots.length; i++) ...[
                  if (i > 0) const SizedBox(height: 7),
                  _buildBeaconDot(palette, visibleDots[i]),
                ],
                if (extraDots > 0) ...[
                  const SizedBox(height: 5),
                  Text(
                    '+$extraDots',
                    style: TextStyle(
                      color: palette.mutedFg,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Icon(
                  _edgeBeaconExpanded
                      ? Icons.chevron_left
                      : Icons.chevron_right,
                  size: 14,
                  color: palette.mutedFg,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return SafeArea(
      right: false,
      child: Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          // Slight downward offset clears top KeyHelpTools on compact screens.
          padding: const EdgeInsets.only(top: 20),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              tab,
              if (_edgeBeaconExpanded) ...[
                const SizedBox(width: 8),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {},
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: math.max(180.0, viewportWidth - 68.0),
                    ),
                    child: HudGlassSurface(
                      level: HudSurfaceLevel.glassStrong,
                      borderRadius: BorderRadius.circular(HudTokens.radiusLg),
                      padding: const EdgeInsets.all(6),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (var i = 0; i < badges.length; i++) ...[
                            if (i > 0) const SizedBox(height: 5),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: HudActiveBadgesStrip(
                                badges: [badges[i]],
                                compact: false,
                                maxVisible: 1,
                                onTapBadgeBody: (b) =>
                                    _openDomainFromInputBeacon(b.ownerDomain),
                                onExitBadge: _execBadgeExit,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBeaconDot(
    HudSurfacePalette palette,
    ActiveStatusBadgeDescriptor badge,
  ) {
    final color = palette.toneFg(badge.tone);
    if (badge.pulse) {
      return HudBreathingDot(color: color, size: 8);
    }
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }

  // ── 3. Collapsed Bottom-Right Pill ────────────────────────────────────────

  Widget _buildCollapsedFloatingPill(
    HudSurfacePalette palette,
    List<ActiveStatusBadgeDescriptor> badges,
  ) {
    final topTone = badges.isNotEmpty ? palette.toneFg(badges.first.tone) : null;
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Tooltip(
            message: translate('Expand toolbar'),
            child: HudGlassSurface(
              level: HudSurfaceLevel.glass,
              borderRadius: BorderRadius.circular(999),
              borderColor: topTone?.withOpacity(0.45),
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: widget.onToggleExpanded,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 56,
                      minHeight: 48,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.tune, size: 18, color: palette.accent),
                          const SizedBox(width: 4),
                          Icon(Icons.expand_less, size: 18, color: palette.fg),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── 4. Portrait & Landscape Frosted-Glass Workbench ───────────────────────

  _WorkbenchPartition _partitionWorkbench({
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required double viewportWidth,
    required bool isLandscape,
  }) {
    final canInput = !snap.isWebDesktopClient &&
        !snap.viewOnly &&
        snap.keyboardEnabled;
    final slotWidth = isLandscape ? 54.0 : 50.0;
    final desktopSlotWidth = isLandscape ? 102.0 : 82.0;
    const gap = 2.0;

    final candidates = <PriorityHudItem<_MobileBarSlot>>[];
    var order = 0;

    // Order in Portrait: Keyboard · Input · Display · [Desktops] (· More || Disconnect).
    // In Landscape, ample width brings Channels · Rotate · Tools · Collaborate back automatically.
    if (canInput) {
      candidates.add(PriorityHudItem(
        item: const _MobileBarSlot.keyboard(),
        priority: 1,
        extent: slotWidth,
        order: order++,
      ));
    }
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.control),
      priority: 1,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.display),
      priority: 1,
      extent: slotWidth,
      order: order++,
    ));
    if (snap.supportsVirtualDesktopSwitch) {
      candidates.add(PriorityHudItem(
        item: const _MobileBarSlot.desktops(),
        priority: 1,
        extent: desktopSlotWidth,
        order: order++,
      ));
    }
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.channels),
      priority: 2,
      extent: slotWidth,
      order: order++,
    ));
    if (isMobile || snap.isMobileClient) {
      candidates.add(PriorityHudItem(
        item: const _MobileBarSlot.rotate(),
        priority: 3,
        extent: slotWidth,
        order: order++,
      ));
    }
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.tools),
      priority: 3,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.collab),
      priority: 4,
      extent: slotWidth,
      order: order++,
    ));

    final outerMargin = isLandscape ? 32.0 : 24.0;
    const innerPadding = 12.0;
    final moreWidth = slotWidth;
    const separatorWidth = 11.0;
    final disconnectWidth = _disconnectArmed
        ? math.min(162.0, math.max(126.0, viewportWidth * 0.40))
        : (isLandscape ? 56.0 : 52.0);
    final fixedRightExtent = moreWidth + separatorWidth + disconnectWidth;

    // Portrait caps bar width so the 6-slot workbench stays compact & centered;
    // Landscape reserves room on the bottom-left when badges share the row.
    final badgeReserve =
        (isLandscape && badges.isNotEmpty) ? 236.0 : 0.0;
    final sideBySideFits =
        isLandscape && (viewportWidth - outerMargin - badgeReserve) >= 340.0;
    final maxBarWidth = isLandscape
        ? (viewportWidth - outerMargin - (sideBySideFits ? badgeReserve : 0.0))
        : math.min(viewportWidth - outerMargin, 384.0);

    final availableForCandidates = math.max(
      0.0,
      maxBarWidth - innerPadding - fixedRightExtent,
    );

    final partition = computePriorityOverflow<_MobileBarSlot>(
      items: candidates,
      availableExtent: availableForCandidates,
      // "More" is permanently shown on mobile (owns Palette + Security), so its
      // width is already accounted for in fixedRightExtent; 0 reserves the 2dp
      // gap right before "More" when overflowing, and we subtract one gap for
      // the non-overflow fast path.
      overflowTriggerExtent: 0.0,
      gap: gap,
    );

    // Ensure the fast-path (when overflow is empty) also leaves the 2dp gap
    // before the permanent "More" button.
    final totalCandidatesExtent =
        candidates.fold<double>(0.0, (sum, c) => sum + c.extent) +
            candidates.length * gap;
    final resolved = partition.overflow.isEmpty &&
            candidates.isNotEmpty &&
            totalCandidatesExtent > availableForCandidates
        ? computePriorityOverflow<_MobileBarSlot>(
            items: candidates,
            availableExtent: math.max(0.0, availableForCandidates - gap),
            overflowTriggerExtent: 0.0,
            gap: gap,
          )
        : partition;

    final overflowDomains = <CommandDomain>[];
    var rotateOverflowed = false;
    for (final s in resolved.overflow) {
      if (s.kind == _MobileBarSlotKind.domain && s.domain != null) {
        overflowDomains.add(s.domain!);
      } else if (s.kind == _MobileBarSlotKind.rotate) {
        rotateOverflowed = true;
      }
    }

    return _WorkbenchPartition(
      visibleSlots: resolved.visible,
      overflowDomains: overflowDomains,
      rotateOverflowed: rotateOverflowed,
      sideBySideStatusFits: !badges.isNotEmpty || sideBySideFits,
    );
  }

  Widget _buildWorkbench({
    required BuildContext context,
    required HudSurfacePalette palette,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required List<_MobileBarSlot> visibleSlots,
    required List<CommandDomain> moreDomains,
    required bool isLandscape,
  }) {
    final barHeight = isLandscape ? 56.0 : 62.0;
    final slotWidth = isLandscape ? 54.0 : 50.0;
    final slotHeight = isLandscape ? 48.0 : 50.0;
    final moreActive = _openDomain == CommandDomain.hudChrome ||
        (_openDomain != null && moreDomains.contains(_openDomain));
    final moreDot = _moreIndicator(moreDomains, snap, badges, palette);

    return SafeArea(
      top: false,
      child: Align(
        alignment: isLandscape ? Alignment.bottomRight : Alignment.bottomCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            isLandscape ? 16 : 12,
            0,
            isLandscape ? 16 : 12,
            12,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () {},
            onVerticalDragEnd: (details) {
              final vy = details.primaryVelocity ?? 0;
              if (vy > 260 && !widget.ffi.ffiModel.waitForFirstImage.isTrue) {
                _dismissSurfaces();
                widget.onToggleExpanded();
              }
            },
            child: HudGlassSurface(
              level: HudSurfaceLevel.glass,
              borderRadius: BorderRadius.circular(HudTokens.radius2xl),
              padding: EdgeInsets.symmetric(
                horizontal: 6,
                vertical: isLandscape ? 4 : 6,
              ),
              child: SizedBox(
                height: slotHeight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < visibleSlots.length; i++) ...[
                      if (i > 0) const SizedBox(width: 2),
                      _buildSlotButton(
                        palette: palette,
                        slot: visibleSlots[i],
                        snap: snap,
                        badges: badges,
                        width: visibleSlots[i].kind ==
                                _MobileBarSlotKind.desktops
                            ? (isLandscape ? 102.0 : 82.0)
                            : slotWidth,
                        height: slotHeight,
                      ),
                    ],
                    if (visibleSlots.isNotEmpty) const SizedBox(width: 2),
                    _buildWorkbenchButton(
                      palette: palette,
                      icon: Icons.more_horiz,
                      label: translate('More'),
                      tooltip: translate('More'),
                      width: slotWidth,
                      height: slotHeight,
                      active: moreActive,
                      indicator: moreDot,
                      onTap: () => _toggleDomain(CommandDomain.hudChrome),
                    ),
                    Container(
                      width: 1,
                      height: barHeight * 0.46,
                      margin: const EdgeInsets.symmetric(horizontal: 5),
                      color: palette.border,
                    ),
                    _buildDisconnectButton(
                      palette: palette,
                      height: slotHeight,
                      unarmedWidth: isLandscape ? 56.0 : 52.0,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlotButton({
    required HudSurfacePalette palette,
    required _MobileBarSlot slot,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required double width,
    required double height,
  }) {
    switch (slot.kind) {
      case _MobileBarSlotKind.keyboard:
        return _buildWorkbenchButton(
          palette: palette,
          icon: Icons.keyboard_alt_outlined,
          label: translate('Keyboard'),
          tooltip: translate('Keyboard'),
          width: width,
          height: height,
          onTap: () {
            _disarmDisconnect(notify: false);
            _dismissSurfaces();
            widget.onOpenKeyboard();
          },
        );
      case _MobileBarSlotKind.desktops:
        return _buildDesktopSwitcherSlot(
          palette: palette,
          snap: snap,
          width: width,
          height: height,
        );
      case _MobileBarSlotKind.rotate:
        return AnimatedBuilder(
          animation: widget.screenRotation,
          builder: (_, __) => _buildWorkbenchButton(
            palette: palette,
            icon:
                iconForMobileScreenOrientationMode(widget.screenRotation.mode),
            label: translate('Rotate'),
            tooltip: translate('Rotate screen'),
            width: width,
            height: height,
            onTap: _onTapRotate,
          ),
        );
      case _MobileBarSlotKind.domain:
        final d = slot.domain!;
        final icon = d == CommandDomain.control
            ? (snap.isPeerAndroid
                ? Icons.smartphone_outlined
                : (snap.touchMode
                    ? Icons.touch_app_outlined
                    : Icons.mouse_outlined))
            : SessionCommandRegistry.domainIcon(d);
        return _buildWorkbenchButton(
          palette: palette,
          icon: icon,
          label: translate(SessionCommandRegistry.domainShortLabelKey(d)),
          tooltip: translate(SessionCommandRegistry.domainTitleKey(d)),
          width: width,
          height: height,
          active: _openDomain == d,
          indicator: _domainIndicator(d, snap, badges, palette),
          onTap: () => _toggleDomain(d),
        );
    }
  }

  Widget _buildDesktopSwitcherSlot({
    required HudSurfacePalette palette,
    required SessionCapabilitySnapshot snap,
    required double width,
    required double height,
  }) {
    final overviewLabel = snap.peerPlatform == kPeerPlatformMacOS
        ? translate('Mission Control')
        : translate('Task View');

    Widget actionBtn({
      required IconData icon,
      required String tooltip,
      required String commandId,
      bool dismiss = false,
    }) {
      return Expanded(
        child: Tooltip(
          message: tooltip,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              highlightColor: palette.pressFill,
              splashColor: palette.hoverFill,
              onTap: () => _execCommand(commandId, dismiss: dismiss),
              child: Center(
                child: Icon(icon, size: 19, color: palette.fg),
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      width: width,
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      decoration: BoxDecoration(
        color: palette.hoverFill.withOpacity(0.55),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: palette.border),
      ),
      child: Row(
        children: [
          actionBtn(
            icon: Icons.chevron_left,
            tooltip: translate('Previous desktop'),
            commandId: kHudCommandDesktopPrev,
          ),
          actionBtn(
            icon: Icons.grid_view_rounded,
            tooltip: overviewLabel,
            commandId: kHudCommandDesktopOverview,
            dismiss: true,
          ),
          actionBtn(
            icon: Icons.chevron_right,
            tooltip: translate('Next desktop'),
            commandId: kHudCommandDesktopNext,
          ),
        ],
      ),
    );
  }

  Widget _buildWorkbenchButton({
    required HudSurfacePalette palette,
    required IconData icon,
    required String label,
    required String tooltip,
    required double width,
    required double height,
    required VoidCallback? onTap,
    bool active = false,
    (Color color, bool pulse)? indicator,
  }) {
    final bg = active ? palette.accentSoft : Colors.transparent;
    final fg = active
        ? palette.accent
        : (onTap == null ? palette.mutedFg.withOpacity(0.42) : palette.fg);
    final labelColor = active
        ? palette.accent
        : (onTap == null ? palette.mutedFg.withOpacity(0.42) : palette.mutedFg);

    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          highlightColor: palette.pressFill,
          splashColor: palette.hoverFill,
          onTap: onTap,
          child: AnimatedContainer(
            duration: HudTokens.fast,
            width: width,
            height: height,
            padding: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(15),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(icon, size: 19, color: fg),
                    const SizedBox(height: 2),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: labelColor,
                        fontSize: 10,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                        height: 1.1,
                      ),
                    ),
                  ],
                ),
                if (indicator != null)
                  Positioned(
                    top: 5,
                    right: math.max(6.0, width * 0.5 - 16.0),
                    child: Container(
                      padding: const EdgeInsets.all(1.5),
                      decoration: BoxDecoration(
                        color: palette.surface(HudSurfaceLevel.glassStrong),
                        shape: BoxShape.circle,
                      ),
                      child: indicator.$2
                          ? HudBreathingDot(color: indicator.$1, size: 7)
                          : Container(
                              width: 7,
                              height: 7,
                              decoration: BoxDecoration(
                                color: indicator.$1,
                                shape: BoxShape.circle,
                              ),
                            ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── 5. Isolated Far-Right Two-Step 3s Disconnect Button ───────────────────

  Widget _buildDisconnectButton({
    required HudSurfacePalette palette,
    required double height,
    required double unarmedWidth,
  }) {
    return Tooltip(
      message: translate(
        _disconnectArmed ? 'Tap again to disconnect' : 'Disconnect',
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(15),
          onTap: _onTapDisconnect,
          child: AnimatedSize(
            duration: HudTokens.med,
            curve: HudTokens.easeOut,
            child: _disconnectArmed
                ? Container(
                    height: height,
                    constraints: const BoxConstraints(
                      minWidth: 126,
                      maxWidth: 162,
                    ),
                    decoration: BoxDecoration(
                      color: palette.dangerFg,
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.power_settings_new,
                                size: 17,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 6),
                              Flexible(
                                child: Text(
                                  translate('Tap again to disconnect'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.15,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          left: 10,
                          right: 10,
                          bottom: 5,
                          height: 2.5,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(2),
                            child: ColoredBox(
                              color: Colors.black.withOpacity(0.20),
                              child: AnimatedBuilder(
                                animation: _disconnectController,
                                builder: (context, _) {
                                  final remaining =
                                      (1.0 - _disconnectController.value)
                                          .clamp(0.0, 1.0);
                                  return FractionallySizedBox(
                                    alignment: Alignment.centerLeft,
                                    widthFactor: remaining,
                                    child: ColoredBox(
                                      color: Colors.white.withOpacity(0.85),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : Container(
                    width: unarmedWidth,
                    height: height,
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    decoration: BoxDecoration(
                      color: palette.dangerBg.withOpacity(
                        palette.isDark ? 0.55 : 0.75,
                      ),
                      borderRadius: BorderRadius.circular(15),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.power_settings_new,
                          size: 19,
                          color: palette.dangerFg,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          translate('Disconnect'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: palette.dangerFg,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            height: 1.1,
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  // ── 6. Portrait Bottom Drawer (<=66%) & Landscape Right Drawer (420dp) ────

  Widget _buildDomainDrawer({
    required BuildContext context,
    required HudSurfacePalette palette,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required List<CommandDomain> moreDomains,
    required double viewportWidth,
    required double viewportHeight,
    required bool isLandscape,
  }) {
    final domain = _openDomain!;
    final isMore = domain == CommandDomain.hudChrome;
    final showBack = _openedViaOverflow && !isMore;
    final media = MediaQuery.of(context);

    final borderRadius = isLandscape
        ? BorderRadius.circular(HudTokens.radius2xl)
        : const BorderRadius.vertical(top: Radius.circular(24));

    final maxHeight = isLandscape
        ? math.max(220.0, viewportHeight - media.padding.vertical - 24.0)
        : math.max(240.0, viewportHeight * 0.66);

    final header = Stack(
      children: [
        HudDomainPopoverHeader(
          domain: domain,
          store: _store,
          titleKey: isMore ? 'More' : null,
          icon: isMore ? Icons.more_horiz : null,
          onClose: _dismissSurfaces,
          padding: EdgeInsets.fromLTRB(
            showBack ? 46 : 16,
            isLandscape ? 12 : 8,
            12,
            12,
          ),
        ),
        if (showBack)
          Positioned(
            left: 8,
            top: 0,
            bottom: 1,
            child: Center(
              child: IconButton(
                tooltip: translate('Back'),
                iconSize: 18,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                onPressed: () => _toggleDomain(CommandDomain.hudChrome),
                icon: Icon(Icons.arrow_back, color: palette.fg),
              ),
            ),
          ),
      ],
    );

    final bodyContent = isMore
        ? _buildMoreDrawerContent(
            palette: palette,
            snap: snap,
            badges: badges,
            moreDomains: moreDomains,
          )
        : HudDomainPopoverContent(
            domain: domain,
            id: widget.id,
            ffi: widget.ffi,
            store: _store,
            contextFactory: _buildCommandContext,
            overflowDomains: _lastOverflowDomains,
            onNavigateDomain: (d) => _toggleDomain(d, viaOverflow: true),
            onOpenCommandPalette: _openPalette,
            gestureHelpVisible: widget.gestureHelpVisible,
            onToggleGestureHelp: () {
              _dismissSurfaces();
              widget.onToggleGestureHelp();
            },
            onToggleMobileTouchMode: () {
              widget.onToggleTouchMode();
              _syncSnapshot();
            },
            onTwoFingerScrollChanged: (v) {
              widget.onTwoFingerScrollChanged(v);
              _syncSnapshot();
            },
          );

    final bottomInset = isLandscape ? 14.0 : (16.0 + media.padding.bottom);

    final sheet = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {},
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth:
              isLandscape ? math.min(420.0, viewportWidth - 24.0) : viewportWidth,
          maxHeight: maxHeight,
        ),
        child: SizedBox(
          width: isLandscape
              ? math.min(420.0, viewportWidth - 24.0)
              : double.infinity,
          child: HudGlassSurface(
            level: HudSurfaceLevel.glassStrong,
            borderRadius: borderRadius,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!isLandscape)
                    Center(
                      child: Container(
                        width: 38,
                        height: 5,
                        margin: const EdgeInsets.only(top: 8, bottom: 2),
                        decoration: BoxDecoration(
                          color: palette.track,
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                  header,
                  Flexible(
                    child: ClipRect(
                      child: SingleChildScrollView(
                        padding: EdgeInsets.fromLTRB(16, 12, 16, bottomInset),
                        child: bodyContent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final animatedSheet = TweenAnimationBuilder<double>(
      key: const ValueKey('mobile-hud-drawer'),
      tween: Tween(begin: 0.0, end: 1.0),
      duration: HudTokens.med,
      curve: HudTokens.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: t,
        child: Transform.translate(
          offset: isLandscape
              ? Offset((1.0 - t) * 18.0, 0)
              : Offset(0, (1.0 - t) * 24.0),
          child: child,
        ),
      ),
      child: sheet,
    );

    if (isLandscape) {
      return SafeArea(
        child: Align(
          alignment: Alignment.bottomRight,
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: animatedSheet,
          ),
        ),
      );
    }

    return Align(
      alignment: Alignment.bottomCenter,
      child: animatedSheet,
    );
  }

  // ── 7. Mobile "More" (`CommandDomain.hudChrome`) Drawer Body ──────────────

  Widget _buildMoreDrawerContent({
    required HudSurfacePalette palette,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required List<CommandDomain> moreDomains,
  }) {
    final waitForImage = widget.ffi.ffiModel.waitForFirstImage.isTrue;
    final liveSummary = snap.isRecording ||
        snap.voiceCallStatus == VoiceCallStatus.connected;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // 1. Top Command Palette search entry card
        InkWell(
          borderRadius: BorderRadius.circular(HudTokens.radiusMd + 2),
          onTap: _openPalette,
          child: Container(
            height: 46,
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: palette.hoverFill,
              borderRadius: BorderRadius.circular(HudTokens.radiusMd + 2),
              border: Border.all(color: palette.border),
            ),
            child: Row(
              children: [
                Icon(Icons.search, size: 18, color: palette.accent),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    translate('Search commands'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.mutedFg,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  translate('Command palette'),
                  style: TextStyle(
                    color: palette.faintFg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),

        // 2. Active modes quick-exit list (shown whenever badges.isNotEmpty)
        if (badges.isNotEmpty) ...[
          const SizedBox(height: 14),
          Row(
            children: [
              Text(
                translate('Active modes'),
                style: TextStyle(
                  color: palette.faintFg,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.3,
                ),
              ),
              const Spacer(),
              Text(
                '${badges.length}',
                style: TextStyle(
                  color: palette.mutedFg,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (var i = 0; i < badges.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildActiveModeQuickExitRow(palette, badges[i]),
          ],
        ],

        // 3. Overflow domain tiles with live domainSummary
        //    ("Security & power" distinguished by a restrained red border)
        const SizedBox(height: 14),
        LayoutBuilder(builder: (context, tileConstraints) {
          final maxW = tileConstraints.maxWidth;
          final twoCol = maxW >= 292;
          final tileW = twoCol ? (maxW - 8.0) / 2.0 : maxW;

          return Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (var i = 0; i < moreDomains.length; i++)
                SizedBox(
                  width: twoCol &&
                          i == moreDomains.length - 1 &&
                          moreDomains.length.isOdd
                      ? maxW
                      : tileW,
                  child: _buildOverflowDomainTile(
                    palette: palette,
                    domain: moreDomains[i],
                    snap: snap,
                    badges: badges,
                    liveSummary: liveSummary,
                  ),
                ),
            ],
          );
        }),

        // 4. Quick HUD utility actions (Rotate when overflowed + Collapse HUD)
        const SizedBox(height: 12),
        Row(
          children: [
            if (_rotateOverflowed && (isMobile || snap.isMobileClient)) ...[
              Expanded(
                child: _buildUtilityActionChip(
                  palette: palette,
                  icon: iconForMobileScreenOrientationMode(
                    widget.screenRotation.mode,
                  ),
                  label: translate('Rotate screen'),
                  onTap: _onTapRotate,
                ),
              ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: _buildUtilityActionChip(
                palette: palette,
                icon: Icons.expand_more,
                label: translate('Collapse toolbar'),
                onTap: waitForImage
                    ? null
                    : () {
                        _dismissSurfaces();
                        widget.onToggleExpanded();
                      },
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildActiveModeQuickExitRow(
    HudSurfacePalette palette,
    ActiveStatusBadgeDescriptor badge,
  ) {
    final (bg, fg, border) = palette.toneColors(badge.tone);
    final startedAt = badge.startedAt;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 10, 9),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(HudTokens.radiusLg),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              borderRadius: BorderRadius.circular(HudTokens.radiusSm),
              onTap: () => _toggleDomain(badge.ownerDomain, viaOverflow: true),
              child: Row(
                children: [
                  badge.pulse
                      ? HudBreathing(
                          child: Icon(badge.icon, size: 18, color: fg),
                        )
                      : Icon(badge.icon, size: 18, color: fg),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                translate(badge.labelKey),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: palette.fg,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            if (startedAt != null) ...[
                              const SizedBox(width: 6),
                              HudElapsedText(
                                startedAt: startedAt,
                                style: TextStyle(
                                  color: fg,
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ],
                        ),
                        const SizedBox(height: 1),
                        Text(
                          translate(
                            SessionCommandRegistry.domainTitleKey(
                              badge.ownerDomain,
                            ),
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.mutedFg,
                            fontSize: 11.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 8),
          InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            onTap: () => _execBadgeExit(badge),
            child: Container(
              height: 36,
              padding: const EdgeInsets.symmetric(horizontal: 12),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: palette.surface(HudSurfaceLevel.glassStrong),
                borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                border: Border.all(color: border),
              ),
              child: Text(
                translate(badge.exitLabelKey),
                maxLines: 1,
                style: TextStyle(
                  color: fg,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOverflowDomainTile({
    required HudSurfacePalette palette,
    required CommandDomain domain,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required bool liveSummary,
  }) {
    final isSecurity = domain == CommandDomain.security;
    final indicator = _domainIndicator(domain, snap, badges, palette);

    return InkWell(
      borderRadius: BorderRadius.circular(HudTokens.radiusLg),
      onTap: () => _toggleDomain(domain, viaOverflow: true),
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: isSecurity
              ? palette.dangerFg.withOpacity(0.04)
              : palette.subtleFill,
          borderRadius: BorderRadius.circular(HudTokens.radiusLg),
          border: Border.all(
            color: isSecurity
                ? palette.dangerFg.withOpacity(0.28)
                : palette.border,
            width: 1,
          ),
        ),
        child: Stack(
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Container(
                  width: 32,
                  height: 32,
                  decoration: BoxDecoration(
                    color: isSecurity
                        ? palette.dangerBg
                        : palette.hoverFill,
                    borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                  ),
                  child: Icon(
                    SessionCommandRegistry.domainIcon(domain),
                    size: 17,
                    color: isSecurity ? palette.dangerFg : palette.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        translate(
                          SessionCommandRegistry.domainTitleKey(domain),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.fg,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      HudLiveTicker(
                        active: liveSummary &&
                            (domain == CommandDomain.tools ||
                                domain == CommandDomain.collab),
                        builder: (context, now) => Text(
                          SessionCommandRegistry.domainSummary(
                            domain,
                            snap,
                            now: now,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.mutedFg,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: palette.faintFg,
                ),
              ],
            ),
            if (indicator != null)
              Positioned(
                top: 0,
                right: 16,
                child: indicator.$2
                    ? HudBreathingDot(color: indicator.$1, size: 7)
                    : Container(
                        width: 7,
                        height: 7,
                        decoration: BoxDecoration(
                          color: indicator.$1,
                          shape: BoxShape.circle,
                        ),
                      ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildUtilityActionChip({
    required HudSurfacePalette palette,
    required IconData icon,
    required String label,
    required VoidCallback? onTap,
  }) {
    final fg =
        onTap == null ? palette.mutedFg.withOpacity(0.42) : palette.mutedFg;
    return InkWell(
      borderRadius: BorderRadius.circular(HudTokens.radiusMd),
      onTap: onTap,
      child: Container(
        height: 40,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: palette.subtleFill,
          borderRadius: BorderRadius.circular(HudTokens.radiusMd),
          border: Border.all(color: palette.border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 16, color: fg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _WorkbenchPartition {
  final List<_MobileBarSlot> visibleSlots;
  final List<CommandDomain> overflowDomains;
  final bool rotateOverflowed;
  final bool sideBySideStatusFits;

  const _WorkbenchPartition({
    required this.visibleSlots,
    required this.overflowDomains,
    required this.rotateOverflowed,
    required this.sideBySideStatusFits,
  });
}
