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
import '../../../models/model.dart';
import '../../screen_rotation.dart';

enum _MobileBarSlotKind {
  keyboard,
  rotate,
  domain,
}

class _MobileBarSlot {
  final _MobileBarSlotKind kind;
  final CommandDomain? domain;
  const _MobileBarSlot.keyboard()
      : kind = _MobileBarSlotKind.keyboard,
        domain = null;
  const _MobileBarSlot.rotate()
      : kind = _MobileBarSlotKind.rotate,
        domain = null;
  const _MobileBarSlot.domain(CommandDomain this.domain)
      : kind = _MobileBarSlotKind.domain;
}

/// Canvas-First Mobile HUD Control Surface.
///
/// Renders:
/// - Bottom-anchored active status badges co-located with the HUD (in both
///   expanded & collapsed states, clear of top QualityMonitor / KeyHelpTools)
/// - Bottom floating Priority+ capsule (zero horizontal scrolling, >=44dp targets,
///   isolated far-right Disconnect button with lightweight confirmation)
/// - Half-height light-dismiss non-modal drawer leaving the upper remote canvas visible
/// - Searchable Tier 3 Command Palette reachable from Overflow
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

class _MobileHudOverlayState extends State<MobileHudOverlay> {
  late final SessionCapabilityStore _store;
  CommandDomain? _openDomain;
  bool _openedViaOverflow = false;
  List<CommandDomain> _lastOverflowDomains = const [];
  bool _paletteOpen = false;

  Worker? _privacyWorker;
  Worker? _displayWorker;
  Worker? _blockInputWorker;
  Worker? _voiceWorker;
  Worker? _piSetWorker;

  @override
  void initState() {
    super.initState();
    _store = SessionCapabilityStore.obtain(widget.id);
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
    if (!widget.expanded && (_openDomain != null || _paletteOpen)) {
      final wasPaletteOpen = _paletteOpen;
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
      if (wasPaletteOpen) {
        widget.onOverlayInteractionClosed?.call();
      }
    }
    if (widget.keyboardVisible && _openDomain != null) {
      _openDomain = null;
      _openedViaOverflow = false;
    }
  }

  @override
  void dispose() {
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

  void _dismissSurfaces() {
    if (_openDomain == null && !_paletteOpen) return;
    final wasPaletteOpen = _paletteOpen;
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
    });
    if (wasPaletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
  }

  void _toggleDomain(CommandDomain domain, {bool viaOverflow = false}) {
    _store.syncNow(widget.ffi);
    final closing = _openDomain == domain;
    if (!closing) {
      widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    } else if (_paletteOpen) {
      widget.onOverlayInteractionClosed?.call();
    }
    setState(() {
      _paletteOpen = false;
      if (closing) {
        _openDomain = null;
        _openedViaOverflow = false;
      } else {
        _openDomain = domain;
        _openedViaOverflow = viaOverflow;
      }
    });
  }

  void _openPalette() {
    _store.syncNow(widget.ffi);
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: true);
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = true;
    });
  }

  SessionCommandContext _buildCommandContext({bool dismissAfter = false}) {
    return SessionCommandContext(
      context: mounted ? context : null,
      id: widget.id,
      ffi: widget.ffi,
      store: _store,
      onMobileTextChat: widget.onOpenTextChat,
      onRotateScreen: widget.onRequestRotateSheet,
      onDismissSurface: dismissAfter ? _dismissSurfaces : null,
    );
  }

  Future<void> _execBadgeExit(ActiveStatusBadgeDescriptor badge) async {
    widget.onPrepareOverlayInteraction?.call(allowSoftKeyboard: false);
    await SessionCommandRegistry.execute(
      badge.exitCommandId,
      _buildCommandContext(),
    );
    _syncSnapshot();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final width = constraints.maxWidth.isFinite
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width;
      final height = constraints.maxHeight.isFinite
          ? constraints.maxHeight
          : MediaQuery.sizeOf(context).height;
      final isLandscape = width > height;

      return Obx(() {
        final ready = widget.ffi.ffiModel.pi.displays.isNotEmpty;
        if (!ready) return const SizedBox.shrink();

        final snap = _store.snapshot.value;
        final badges = computeActiveStatusBadges(snap);
        final palette = HudSurfacePalette.of(context);

        return Stack(
          fit: StackFit.expand,
          children: [
            // Light-dismiss backdrop when a half-height drawer is open
            if (_openDomain != null)
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _dismissSurfaces,
                  child: const SizedBox.expand(),
                ),
              ),

            // Active Status Badges anchored right above the bottom HUD capsule
            // when expanded (never colliding with top QualityMonitor / KeyHelpTools).
            if (badges.isNotEmpty &&
                widget.expanded &&
                !widget.keyboardVisible &&
                !widget.gestureHelpVisible &&
                _openDomain == null)
              SafeArea(
                top: false,
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 70),
                    child: _buildBadgePillSurface(
                      palette: palette,
                      badges: badges,
                      maxVisible: isLandscape ? 4 : 2,
                    ),
                  ),
                ),
              ),

            // Half-height Non-Modal Drawer (leaves upper canvas live-visible)
            if (_openDomain != null && widget.expanded)
              _buildHalfHeightDrawer(context, palette, height),

            // Bottom Floating Capsule OR Collapsed Floating Pill
            if (widget.keyboardVisible || widget.gestureHelpVisible)
              _buildDismissInputFab(palette)
            else if (!widget.expanded)
              _buildCollapsedFloatingPill(palette, badges, isLandscape)
            else
              _buildBottomFloatingCapsule(
                  context, palette, snap, width, isLandscape),

            // Tier 3 Command Palette Overlay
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
  }

  Widget _buildDismissInputFab(HudSurfacePalette palette) {
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: EdgeInsets.only(
            right: 16,
            bottom: widget.keyboardVisible ? 44 : 16,
          ),
          child: FloatingActionButton(
            mini: !widget.keyboardVisible,
            backgroundColor: palette.accent,
            onPressed: widget.onCloseKeyboardOrGestureHelp,
            child: const Icon(Icons.expand_more, color: Colors.white),
          ),
        ),
      ),
    );
  }

  Widget _buildBadgePillSurface({
    required HudSurfacePalette palette,
    required List<ActiveStatusBadgeDescriptor> badges,
    required int maxVisible,
  }) {
    return Material(
      color: Colors.transparent,
      elevation: 4,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: palette.barBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: palette.warningFg.withOpacity(0.5),
            width: 1,
          ),
        ),
        child: HudActiveBadgesStrip(
          badges: badges,
          compact: false,
          maxVisible: maxVisible,
          onTapBadge: _execBadgeExit,
          onTapOverflowCount: _openPalette,
        ),
      ),
    );
  }

  Widget _buildCollapsedFloatingPill(
    HudSurfacePalette palette,
    List<ActiveStatusBadgeDescriptor> badges,
    bool isLandscape,
  ) {
    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              if (badges.isNotEmpty) ...[
                Flexible(
                  child: _buildBadgePillSurface(
                    palette: palette,
                    badges: badges,
                    maxVisible: isLandscape ? 2 : 1,
                  ),
                ),
                const SizedBox(width: 8),
              ],
              Material(
                color: Colors.transparent,
                elevation: 8,
                borderRadius: BorderRadius.circular(999),
                child: InkWell(
                  borderRadius: BorderRadius.circular(999),
                  onTap: widget.onToggleExpanded,
                  child: Container(
                    height: 44,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    decoration: BoxDecoration(
                      color: palette.barBg,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: badges.isNotEmpty
                            ? palette.warningFg.withOpacity(0.6)
                            : palette.border,
                        width: 1,
                      ),
                    ),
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildBottomFloatingCapsule(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
    double viewportWidth,
    bool isLandscape,
  ) {
    final canInput = !snap.isWebDesktopClient &&
        !snap.viewOnly &&
        snap.keyboardEnabled;

    // Build Priority+ slots (all >= 44dp wide touch targets, zero horizontal scroll)
    const double slotWidth = 46.0;
    final candidates = <PriorityHudItem<_MobileBarSlot>>[];
    var order = 0;

    if (canInput) {
      candidates.add(PriorityHudItem(
        item: const _MobileBarSlot.keyboard(),
        priority: 1,
        extent: slotWidth,
        order: order++,
      ));
    }
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.display),
      priority: 1,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.control),
      priority: 1,
      extent: slotWidth,
      order: order++,
    ));
    if (isMobile) {
      candidates.add(PriorityHudItem(
        item: const _MobileBarSlot.rotate(),
        priority: 2,
        extent: slotWidth,
        order: order++,
      ));
    }
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.channels),
      priority: 2,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.collab),
      priority: 3,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.security),
      priority: 3,
      extent: slotWidth,
      order: order++,
    ));
    candidates.add(PriorityHudItem(
      item: const _MobileBarSlot.domain(CommandDomain.tools),
      priority: 4,
      extent: slotWidth,
      order: order++,
    ));

    // Fixed right-end chrome: collapse (44) + isolated divider gap (18) + disconnect (44) + outer padding (24)
    final capsuleBudget = math.max(140.0, viewportWidth - 24.0 - 130.0);
    final partition = computePriorityOverflow<_MobileBarSlot>(
      items: candidates,
      availableExtent: capsuleBudget,
      overflowTriggerExtent: slotWidth,
      gap: 2.0,
    );

    final overflowDomains = <CommandDomain>[];
    for (final s in partition.overflow) {
      if (s.kind == _MobileBarSlotKind.domain && s.domain != null) {
        overflowDomains.add(s.domain!);
      }
    }
    _lastOverflowDomains = overflowDomains;

    final waitForImage = widget.ffi.ffiModel.waitForFirstImage.isTrue;

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          child: Material(
            color: Colors.transparent,
            elevation: 10,
            borderRadius: BorderRadius.circular(18),
            child: Container(
              height: 54,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: palette.barBg,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: palette.border, width: 1),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final slot in partition.visible)
                    _buildSlotButton(palette, slot, snap),
                  if (partition.overflow.isNotEmpty)
                    _buildBarIconButton(
                      palette,
                      icon: Icons.more_horiz,
                      tooltip: translate('More'),
                      active: _openDomain == CommandDomain.hudChrome,
                      badgeText: '${partition.overflow.length}',
                      onTap: () => _toggleDomain(CommandDomain.hudChrome),
                    ),
                  Container(
                    width: 1,
                    height: 22,
                    margin: const EdgeInsets.symmetric(horizontal: 4),
                    color: palette.border,
                  ),
                  _buildBarIconButton(
                    palette,
                    icon: Icons.expand_more,
                    tooltip: translate('Collapse toolbar'),
                    onTap: waitForImage
                        ? null
                        : () {
                            _dismissSurfaces();
                            widget.onToggleExpanded();
                          },
                  ),
                  // Isolated far-right Disconnect button with visual separator
                  const SizedBox(width: 4),
                  Container(
                    width: 1,
                    height: 22,
                    color: palette.dangerBorder,
                  ),
                  const SizedBox(width: 4),
                  _buildBarIconButton(
                    palette,
                    icon: Icons.power_settings_new,
                    tooltip: translate('Disconnect'),
                    danger: true,
                    onTap: () {
                      _dismissSurfaces();
                      widget.onPrepareOverlayInteraction
                          ?.call(allowSoftKeyboard: false);
                      widget.onRequestDisconnect();
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSlotButton(
    HudSurfacePalette palette,
    _MobileBarSlot slot,
    SessionCapabilitySnapshot snap,
  ) {
    switch (slot.kind) {
      case _MobileBarSlotKind.keyboard:
        return _buildBarIconButton(
          palette,
          icon: Icons.keyboard_alt_outlined,
          tooltip: translate('Keyboard'),
          onTap: () {
            _dismissSurfaces();
            widget.onOpenKeyboard();
          },
        );
      case _MobileBarSlotKind.rotate:
        return AnimatedBuilder(
          animation: widget.screenRotation,
          builder: (_, __) => _buildBarIconButton(
            palette,
            icon: iconForMobileScreenOrientationMode(
                widget.screenRotation.mode),
            tooltip: translate('Rotate screen'),
            onTap: () {
              _dismissSurfaces();
              widget.onPrepareOverlayInteraction
                  ?.call(allowSoftKeyboard: false);
              widget.onRequestRotateSheet();
            },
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
        final hasDot =
            (d == CommandDomain.collab && snap.unreadChatCount > 0) ||
                (d == CommandDomain.security &&
                    snap.privacyModeActive.isNotEmpty) ||
                (d == CommandDomain.tools && snap.isRecording);
        return _buildBarIconButton(
          palette,
          icon: icon,
          tooltip: translate(SessionCommandRegistry.domainTitleKey(d)),
          active: _openDomain == d,
          alertDot: hasDot,
          onTap: () => _toggleDomain(d),
        );
    }
  }

  Widget _buildBarIconButton(
    HudSurfacePalette palette, {
    required IconData icon,
    required String tooltip,
    required VoidCallback? onTap,
    bool active = false,
    bool danger = false,
    bool alertDot = false,
    String? badgeText,
  }) {
    final bg = danger
        ? palette.dangerBg
        : (active ? palette.accent : Colors.transparent);
    final fg = danger
        ? palette.dangerFg
        : (active
            ? Colors.white
            : (onTap == null ? palette.mutedFg.withOpacity(0.4) : palette.fg));

    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          width: 44,
          height: 44,
          margin: const EdgeInsets.symmetric(horizontal: 1),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: 21, color: fg),
              if (alertDot && !active)
                Positioned(
                  top: 8,
                  right: 8,
                  child: Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: palette.dangerFg,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              if (badgeText != null && !active)
                Positioned(
                  top: 5,
                  right: 5,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                    decoration: BoxDecoration(
                      color: palette.accent,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      badgeText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHalfHeightDrawer(
    BuildContext context,
    HudSurfacePalette palette,
    double viewportHeight,
  ) {
    final domain = _openDomain!;
    final title = domain == CommandDomain.hudChrome
        ? translate('More')
        : translate(SessionCommandRegistry.domainTitleKey(domain));
    final maxH = math.max(220.0, viewportHeight * 0.54);

    return SafeArea(
      top: false,
      child: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 72),
          child: Material(
            color: palette.popoverBg,
            elevation: 14,
            borderRadius: BorderRadius.circular(16),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: 460,
                maxHeight: maxH,
              ),
              child: Container(
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: palette.border, width: 1),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Drag visual affordance & header
                    Center(
                      child: Container(
                        width: 34,
                        height: 4,
                        margin: const EdgeInsets.only(top: 8, bottom: 2),
                        decoration: BoxDecoration(
                          color: palette.mutedFg.withOpacity(0.35),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 8, 6),
                      child: Row(
                        children: [
                          if (_openedViaOverflow &&
                              domain != CommandDomain.hudChrome)
                            IconButton(
                              iconSize: 18,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 32, minHeight: 32),
                              onPressed: () =>
                                  _toggleDomain(CommandDomain.hudChrome),
                              icon: Icon(Icons.arrow_back, color: palette.fg),
                            ),
                          Icon(
                            SessionCommandRegistry.domainIcon(domain),
                            size: 17,
                            color: palette.accent,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.fg,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            iconSize: 18,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                                minWidth: 32, minHeight: 32),
                            onPressed: _dismissSurfaces,
                            icon: Icon(Icons.close, color: palette.mutedFg),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, thickness: 1, color: palette.border),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(12),
                        child: HudDomainPopoverContent(
                          domain: domain,
                          id: widget.id,
                          ffi: widget.ffi,
                          store: _store,
                          contextFactory: _buildCommandContext,
                          overflowDomains: _lastOverflowDomains,
                          onNavigateDomain: (d) =>
                              _toggleDomain(d, viaOverflow: true),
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
                        ),
                      ),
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
}
