import 'dart:async';
import 'dart:math' as math;

import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../../common.dart';
import '../../../common/session_hud/capability_store.dart';
import '../../../common/session_hud/command_registry.dart';
import '../../../common/session_hud/hud_visibility.dart';
import '../../../common/session_hud/hud_widgets.dart';
import '../../../common/shared_state.dart';
import '../../../consts.dart';
import '../../../models/model.dart';
import '../../../models/platform_model.dart';
import '../../../models/state_model.dart';
import '../remote_toolbar.dart' show ScreenAdjustor, ToolbarState;

/// Canvas-First Desktop HUD Control Surface.
///
/// Features:
/// - Converged 4-state visibility machine (Pinned / Auto-Collapse / Collapsed Pill / Zen Escape Strip)
/// - 4-edge docking with 64px Fitts's Law corner exclusion & 50px snap hysteresis
/// - Priority+ dynamic overflow replacing horizontal scrolling
/// - Always-visible active status badges in both expanded & collapsed states
/// - Tier 2 light-dismiss non-modal popovers (max depth 1, zero FutureBuilders)
/// - Tier 3 inline advanced expanders & searchable Command Palette
/// - Spatially isolated Disconnect & Danger Zone slip prevention
class DesktopHudSurface extends StatefulWidget {
  final String id;
  final FFI ffi;
  final ToolbarState state;
  final Function(int, Function(bool)) onEnterOrLeaveImageSetter;
  final Function(int) onEnterOrLeaveImageCleaner;
  final Function(VoidCallback) setRemoteState;

  const DesktopHudSurface({
    Key? key,
    required this.id,
    required this.ffi,
    required this.state,
    required this.onEnterOrLeaveImageSetter,
    required this.onEnterOrLeaveImageCleaner,
    required this.setRemoteState,
  }) : super(key: key);

  @override
  State<DesktopHudSurface> createState() => _DesktopHudSurfaceState();
}

const _kLegacyRemoteMenubarDragX = 'remote-menubar-drag-x';

class _DesktopDockCache {
  HudDockEdge edge;
  double fraction;
  bool multiEdgeEnabled;
  _DesktopDockCache({
    required this.edge,
    required this.fraction,
    required this.multiEdgeEnabled,
  });
}

final _desktopDockCacheBySession = <String, _DesktopDockCache>{};

class _DesktopHudSurfaceState extends State<DesktopHudSurface> {
  static const double _switchHysteresisPx = 50.0;
  static const Duration _autoCollapseDelay = Duration(milliseconds: 4000);

  late final SessionCapabilityStore _store;
  late final ScreenAdjustor _screenAdjustor;

  final Rx<HudDockEdge> _edge = HudDockEdge.top.obs;
  final RxDouble _fraction = 0.5.obs;
  final RxBool _dragging = false.obs;
  final Rxn<HudDockEdge> _previewEdge = Rxn<HudDockEdge>();
  final Rxn<double> _previewFraction = Rxn<double>();
  final Rxn<Size> _hudSize = Rxn<Size>();
  final RxBool _multiEdgeEnabled = false.obs;
  final RxBool _dockInitialized = false.obs;

  final GlobalKey _surfaceKey = GlobalKey(debugLabel: 'desktop_hud_surface');
  final GlobalKey _hudRootKey = GlobalKey(debugLabel: 'desktop_hud_root');
  final FocusNode _popoverEscapeFocus =
      FocusNode(debugLabel: 'hud_popover_escape');

  CommandDomain? _openDomain;
  bool _openedViaOverflow = false;
  List<CommandDomain> _lastOverflowDomains = const [];
  bool _paletteOpen = false;

  Timer? _autoCollapseTimer;
  bool _cursorOverCanvas = false;
  double _dragLeftBound = 0.0;
  double _dragRightBound = 1.0;
  Offset? _lastPointerDown;
  double? _dragLongAxisGrabOffset;
  Size? _dragHudSize;
  int _syncSerial = 0;

  // Listeners for reactive capability refreshes.
  Worker? _privacyWorker;
  Worker? _displayWorker;
  Worker? _blockInputWorker;
  Worker? _voiceWorker;
  Worker? _fullscreenWorker;
  Worker? _piSetWorker;
  Worker? _imageOverflowWorker;

  PeerInfo get pi => widget.ffi.ffiModel.pi;
  int get windowId => stateGlobal.windowId;

  @override
  void initState() {
    super.initState();
    _store = SessionCapabilityStore.obtain(widget.id);
    _screenAdjustor = ScreenAdjustor(
      id: widget.id,
      ffi: widget.ffi,
      cbExitFullscreen: () => stateGlobal.setFullscreen(false),
    );

    _dragLeftBound = double.tryParse(
            bind.mainGetLocalOption(key: kOptionRemoteMenubarDragLeft)) ??
        0.0;
    _dragRightBound = double.tryParse(
            bind.mainGetLocalOption(key: kOptionRemoteMenubarDragRight)) ??
        1.0;

    final cacheKey = widget.ffi.sessionId.toString();
    final cached = _desktopDockCacheBySession[cacheKey];
    final multiEdge =
        mainGetLocalBoolOptionSync(kOptionAllowMultiEdgeToolbarDock);
    if (cached != null && !(cached.multiEdgeEnabled && !multiEdge)) {
      _edge.value = cached.edge;
      _fraction.value = cached.fraction;
      _multiEdgeEnabled.value = multiEdge;
      _dockInitialized.value = true;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncDockingOptions(force: cached == null);
      await widget.state.init(widget.ffi.sessionId);
      if (mounted) {
        unawaited(_refreshCapabilities());
      }
    });

    widget.onEnterOrLeaveImageSetter(identityHashCode(this), (enter) {
      _cursorOverCanvas = enter;
      if (enter) {
        _scheduleAutoCollapse();
      } else {
        _autoCollapseTimer?.cancel();
      }
    });

    _privacyWorker =
        ever(PrivacyModeState.find(widget.id), (_) => _syncSnapshot());
    _displayWorker = ever(CurrentDisplayState.find(widget.id), (_) {
      _syncSnapshot();
      unawaited(_refreshCapabilities());
    });
    _blockInputWorker =
        ever(BlockInputState.find(widget.id), (_) => _syncSnapshot());
    _voiceWorker =
        ever(widget.ffi.chatModel.voiceCallStatus, (_) => _syncSnapshot());
    _fullscreenWorker = ever(stateGlobal.fullscreen, (_) {
      _syncSnapshot();
      unawaited(_refreshCapabilities());
    });
    _piSetWorker = ever(pi.isSet, (ready) {
      if (ready) unawaited(_refreshCapabilities());
    });
    _imageOverflowWorker =
        ever(widget.ffi.canvasModel.imageOverflow, (_) => _syncSnapshot());
    widget.ffi.ffiModel.addListener(_syncSnapshot);
    widget.ffi.recordingModel.addListener(_syncSnapshot);
    widget.ffi.canvasModel.addListener(_syncSnapshot);
  }

  @override
  void didUpdateWidget(covariant DesktopHudSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncDockingOptions(force: false));
    });
  }

  @override
  void dispose() {
    ++_syncSerial;
    _autoCollapseTimer?.cancel();
    widget.onEnterOrLeaveImageCleaner(identityHashCode(this));
    _privacyWorker?.dispose();
    _displayWorker?.dispose();
    _blockInputWorker?.dispose();
    _voiceWorker?.dispose();
    _fullscreenWorker?.dispose();
    _piSetWorker?.dispose();
    _imageOverflowWorker?.dispose();
    widget.ffi.ffiModel.removeListener(_syncSnapshot);
    widget.ffi.recordingModel.removeListener(_syncSnapshot);
    widget.ffi.canvasModel.removeListener(_syncSnapshot);
    _popoverEscapeFocus.dispose();
    super.dispose();
  }

  void _syncSnapshot() {
    if (!mounted || widget.ffi.closed) return;
    _store.syncNow(widget.ffi, isHudPinned: widget.state.pin);
  }

  Future<void> _refreshCapabilities() async {
    if (!mounted || widget.ffi.closed) return;
    await _store.refreshAsync(
      widget.ffi,
      isHudPinned: widget.state.pin,
      checkCanAdjustWindow: () => _screenAdjustor.isWindowCanBeAdjusted(
        mounted ? context : null,
      ),
    );
  }

  void _scheduleAutoCollapse() {
    _autoCollapseTimer?.cancel();
    if (widget.state.visibility.value != HudVisibilityState.expandedTransient) {
      return;
    }
    if (_openDomain != null || _paletteOpen || _dragging.isTrue) return;
    _autoCollapseTimer = Timer(_autoCollapseDelay, () {
      if (!mounted) return;
      final next = HudVisibilityMachine.onAutoCollapseTimeout(
        widget.state.visibility.value,
        hasOpenSurface: _openDomain != null || _paletteOpen,
        isDragging: _dragging.isTrue,
        cursorOverCanvas: _cursorOverCanvas,
      );
      if (next != widget.state.visibility.value) {
        widget.state.applyTransientVisibility(next);
      }
    });
  }

  Future<void> _syncDockingOptions({required bool force}) async {
    final serial = ++_syncSerial;
    if (_dragging.isTrue) return;
    final multiEdge =
        mainGetLocalBoolOptionSync(kOptionAllowMultiEdgeToolbarDock);
    final cacheKey = widget.ffi.sessionId.toString();
    final cached = _desktopDockCacheBySession[cacheKey];
    if (cached == null && pi.isSet.isFalse) return;
    if (!force && cached != null && cached.multiEdgeEnabled == multiEdge) {
      return;
    }

    final savedFraction = await bind.sessionGetOption(
        sessionId: widget.ffi.sessionId, arg: kOptionRemoteMenubarFraction);
    final legacyFraction = await bind.sessionGetOption(
        sessionId: widget.ffi.sessionId, arg: _kLegacyRemoteMenubarDragX);
    if (!mounted || serial != _syncSerial) return;

    var nextEdge = HudDockEdge.top;
    if (multiEdge) {
      final edgeStr = await bind.sessionGetOption(
          sessionId: widget.ffi.sessionId, arg: kOptionRemoteMenubarEdge);
      if (!mounted || serial != _syncSerial) return;
      nextEdge = parseHudDockEdge(edgeStr);
    }

    final rawFrac = (savedFraction != null && savedFraction.isNotEmpty)
        ? savedFraction
        : ((nextEdge == HudDockEdge.top &&
                legacyFraction != null &&
                legacyFraction.isNotEmpty)
            ? legacyFraction
            : '0.5');
    final parsed = double.tryParse(rawFrac) ?? 0.5;
    final minB = isHorizontalHudEdge(nextEdge) ? _dragLeftBound : 0.0;
    final maxB = isHorizontalHudEdge(nextEdge) ? _dragRightBound : 1.0;

    _edge.value = nextEdge;
    _fraction.value = parsed.clamp(minB, maxB);
    _multiEdgeEnabled.value = multiEdge;
    _dockInitialized.value = true;
    _desktopDockCacheBySession[cacheKey] = _DesktopDockCache(
      edge: nextEdge,
      fraction: _fraction.value,
      multiEdgeEnabled: multiEdge,
    );
  }

  void _dismissSurfaces() {
    if (_openDomain == null && !_paletteOpen) return;
    setState(() {
      _openDomain = null;
      _openedViaOverflow = false;
      _paletteOpen = false;
    });
    widget.ffi.inputModel.refreshMousePos();
    _scheduleAutoCollapse();
  }

  void _toggleDomain(CommandDomain domain, {bool viaOverflow = false}) {
    _store.syncNow(widget.ffi, isHudPinned: widget.state.pin);
    setState(() {
      _paletteOpen = false;
      if (_openDomain == domain) {
        _openDomain = null;
        _openedViaOverflow = false;
      } else {
        _openDomain = domain;
        _openedViaOverflow = viaOverflow;
      }
    });
    if (_openDomain != null) {
      _autoCollapseTimer?.cancel();
      _popoverEscapeFocus.requestFocus();
      if (_openDomain == CommandDomain.display) {
        unawaited(_refreshCapabilities());
      }
    } else {
      widget.ffi.inputModel.refreshMousePos();
      _scheduleAutoCollapse();
    }
  }

  void _openPalette() {
    _store.syncNow(widget.ffi, isHudPinned: widget.state.pin);
    unawaited(_refreshCapabilities());
    _autoCollapseTimer?.cancel();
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
      toolbarState: widget.state,
      screenAdjustor: _screenAdjustor,
      onDismissSurface: dismissAfter ? _dismissSurfaces : null,
    );
  }

  Future<void> _execCommand(String commandId,
      {bool dismissAfter = false}) async {
    await SessionCommandRegistry.execute(
      commandId,
      _buildCommandContext(dismissAfter: dismissAfter),
    );
    _syncSnapshot();
  }

  Future<void> _minimizeWindow() async {
    await WindowController.fromWindowId(windowId).minimize();
  }

  // ── Drag & 4-Edge Docking with Fitts's Law Corner Exclusion ────────────────

  Size _sizeForEdge(HudDockEdge edge, Size? measured) {
    final horiz = isHorizontalHudEdge(edge);
    final base = measured ?? (horiz ? const Size(420, 42) : const Size(44, 340));
    final longSide = base.longestSide;
    final shortSide = base.shortestSide;
    return Size(horiz ? longSide : shortSide, horiz ? shortSide : longSide);
  }

  HudDockEdge _nearestEdge(Offset cursor, Size parentSize) {
    if (!_multiEdgeEnabled.value) return _edge.value;
    double dist(HudDockEdge e) {
      switch (e) {
        case HudDockEdge.top:
          return cursor.dy;
        case HudDockEdge.bottom:
          return parentSize.height - cursor.dy;
        case HudDockEdge.left:
          return cursor.dx;
        case HudDockEdge.right:
          return parentSize.width - cursor.dx;
      }
    }

    final currentPreview = _previewEdge.value;
    var bestEdge = _edge.value;
    var bestScore = double.infinity;
    for (final e in HudDockEdge.values) {
      final score = e == currentPreview ? dist(e) - _switchHysteresisPx : dist(e);
      if (score < bestScore) {
        bestScore = score;
        bestEdge = e;
      }
    }
    return bestEdge;
  }

  Offset _toLocalSurfaceOffset(Offset globalPos) {
    final ro = _surfaceKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      return ro.globalToLocal(globalPos);
    }
    return globalPos;
  }

  void _updateDragPreview(Offset globalPos, Size parentSize) {
    final localPos = _toLocalSurfaceOffset(globalPos);
    final edge = _nearestEdge(localPos, parentSize);
    _previewEdge.value = edge;
    final hudSize = _sizeForEdge(edge, _dragHudSize ?? _hudSize.value);
    final horiz = isHorizontalHudEdge(edge);
    final parentExtent = horiz ? parentSize.width : parentSize.height;
    final hudExtent = horiz ? hudSize.width : hudSize.height;
    final cursorCoord = horiz ? localPos.dx : localPos.dy;
    final grab = (_dragLongAxisGrabOffset ?? (hudExtent / 2))
        .clamp(0.0, hudExtent);
    final travel = parentExtent - hudExtent;
    final rawFrac = travel <= 0 ? 0.5 : (cursorCoord - grab) / travel;
    final clamped = clampHudFractionWithCornerExclusion(
      fraction: rawFrac,
      parentExtent: parentExtent,
      hudExtent: hudExtent,
      minBound: horiz ? _dragLeftBound : 0.0,
      maxBound: horiz ? _dragRightBound : 1.0,
    );
    _previewFraction.value = clamped;
  }

  void _commitDrag() {
    final newEdge = _previewEdge.value;
    final newFrac = _previewFraction.value;
    _previewEdge.value = null;
    _previewFraction.value = null;
    _dragging.value = false;
    _lastPointerDown = null;
    _dragLongAxisGrabOffset = null;
    _dragHudSize = null;
    if (newEdge == null || newFrac == null) return;

    _edge.value = newEdge;
    _fraction.value = newFrac;
    _desktopDockCacheBySession[widget.ffi.sessionId.toString()] =
        _DesktopDockCache(
      edge: newEdge,
      fraction: newFrac,
      multiEdgeEnabled: _multiEdgeEnabled.value,
    );
    bind.sessionPeerOption(
      sessionId: widget.ffi.sessionId,
      name: kOptionRemoteMenubarEdge,
      value: hudDockEdgeToString(newEdge),
    );
    bind.sessionPeerOption(
      sessionId: widget.ffi.sessionId,
      name: kOptionRemoteMenubarFraction,
      value: newFrac.toString(),
    );
    if (!_multiEdgeEnabled.value) {
      bind.sessionPeerOption(
        sessionId: widget.ffi.sessionId,
        name: _kLegacyRemoteMenubarDragX,
        value: newFrac.toString(),
      );
    }
  }

  Alignment _alignmentFor(HudDockEdge edge, double frac, Size parentSize) {
    final horiz = isHorizontalHudEdge(edge);
    final hudSize = _sizeForEdge(edge, _hudSize.value);
    final safeFrac = clampHudFractionWithCornerExclusion(
      fraction: frac,
      parentExtent: horiz ? parentSize.width : parentSize.height,
      hudExtent: horiz ? hudSize.width : hudSize.height,
      minBound: horiz ? _dragLeftBound : 0.0,
      maxBound: horiz ? _dragRightBound : 1.0,
    );
    final aligned = safeFrac * 2 - 1;
    switch (edge) {
      case HudDockEdge.top:
        return Alignment(aligned, -1);
      case HudDockEdge.bottom:
        return Alignment(aligned, 1);
      case HudDockEdge.left:
        return Alignment(-1, aligned);
      case HudDockEdge.right:
        return Alignment(1, aligned);
    }
  }

  EdgeInsets _edgeInset(HudDockEdge edge) {
    switch (edge) {
      case HudDockEdge.top:
        return const EdgeInsets.only(top: 6);
      case HudDockEdge.bottom:
        return const EdgeInsets.only(bottom: 6);
      case HudDockEdge.left:
        return const EdgeInsets.only(left: 6);
      case HudDockEdge.right:
        return const EdgeInsets.only(right: 6);
    }
  }

  IconData _collapseIcon(HudDockEdge edge, bool collapsed) {
    switch (edge) {
      case HudDockEdge.top:
        return collapsed ? Icons.expand_more : Icons.expand_less;
      case HudDockEdge.bottom:
        return collapsed ? Icons.expand_less : Icons.expand_more;
      case HudDockEdge.left:
        return collapsed ? Icons.chevron_right : Icons.chevron_left;
      case HudDockEdge.right:
        return collapsed ? Icons.chevron_left : Icons.chevron_right;
    }
  }

  // ── Main Build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final parentSize = Size(
        constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : MediaQuery.sizeOf(context).width,
        constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : MediaQuery.sizeOf(context).height,
      );

      return Obx(() {
        if (!widget.state.initialized.value || !_dockInitialized.value) {
          return const SizedBox.shrink();
        }

        final vis = widget.state.visibility.value;
        final edge = _edge.value;
        final snap = _store.snapshot.value;
        final badges = computeActiveStatusBadges(snap);
        final palette = HudSurfacePalette.of(context);

        if (vis == HudVisibilityState.zenHidden) {
          return _buildZenEscapeStrip(edge, badges, palette);
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _dragging.isTrue) return;
          final ro = _hudRootKey.currentContext?.findRenderObject();
          if (ro is RenderBox && ro.hasSize && _hudSize.value != ro.size) {
            _hudSize.value = ro.size;
          }
        });

        final hudChrome = Align(
          alignment: _alignmentFor(edge, _fraction.value, parentSize),
          child: Padding(
            padding: _edgeInset(edge),
            child: KeyedSubtree(
              key: _hudRootKey,
              child: Offstage(
                offstage: _dragging.isTrue,
                child: vis == HudVisibilityState.collapsedPill
                    ? _buildCollapsedPill(
                        context, palette, edge, snap, badges, parentSize)
                    : _buildExpandedBar(
                        context, palette, edge, snap, badges, parentSize),
              ),
            ),
          ),
        );

        return Stack(
          key: _surfaceKey,
          fit: StackFit.expand,
          children: [
            // Drag ghost preview
            IgnorePointer(
              child: Obx(() {
                final pe = _previewEdge.value;
                final pf = _previewFraction.value;
                if (!_dragging.isTrue || pe == null || pf == null) {
                  return const SizedBox.shrink();
                }
                final previewSize = _sizeForEdge(pe, _hudSize.value);
                return Align(
                  alignment: _alignmentFor(pe, pf, parentSize),
                  child: Padding(
                    padding: _edgeInset(pe),
                    child: Container(
                      width: previewSize.width,
                      height: previewSize.height,
                      decoration: BoxDecoration(
                        color: palette.accent.withOpacity(0.14),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: palette.accent.withOpacity(0.6),
                          width: 1.5,
                        ),
                      ),
                    ),
                  ),
                );
              }),
            ),

            // Light-dismiss backdrop when a Tier 2 Popover is open.
            // Must stay opaque so hover/clicks do not leak to the remote canvas
            // or steal focus back to RawKeyFocusScope on Windows.
            if (_openDomain != null)
              Positioned.fill(
                child: Listener(
                  onPointerHover: (e) =>
                      widget.ffi.inputModel.lastMousePos = e.position,
                  child: Focus(
                    focusNode: _popoverEscapeFocus,
                    onKeyEvent: (_, event) {
                      if (event is KeyDownEvent &&
                          event.logicalKey == LogicalKeyboardKey.escape) {
                        _dismissSurfaces();
                        return KeyEventResult.handled;
                      }
                      return KeyEventResult.ignored;
                    },
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _dismissSurfaces,
                      child: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),

            // Tier 2 Popover surface
            if (_openDomain != null)
              _buildTier2Popover(context, palette, edge, parentSize),

            // Tier 1 HUD Bar or Collapsed Pill
            hudChrome,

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

  Widget _buildZenEscapeStrip(
    HudDockEdge edge,
    List<ActiveStatusBadgeDescriptor> badges,
    HudSurfacePalette palette,
  ) {
    final horiz = isHorizontalHudEdge(edge);
    final hasAlert = badges.isNotEmpty;
    final alignment = {
      HudDockEdge.top: Alignment.topCenter,
      HudDockEdge.bottom: Alignment.bottomCenter,
      HudDockEdge.left: Alignment.centerLeft,
      HudDockEdge.right: Alignment.centerRight,
    }[edge]!;

    final radius = {
      HudDockEdge.top: const BorderRadius.vertical(bottom: Radius.circular(6)),
      HudDockEdge.bottom: const BorderRadius.vertical(top: Radius.circular(6)),
      HudDockEdge.left: const BorderRadius.horizontal(right: Radius.circular(6)),
      HudDockEdge.right: const BorderRadius.horizontal(left: Radius.circular(6)),
    }[edge]!;

    return Align(
      alignment: alignment,
      child: Tooltip(
        message: translate('Show Toolbar'),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            onTap: () => widget.state.switchHide(widget.ffi.sessionId),
            child: Container(
              width: horiz ? 88 : 6,
              height: horiz ? 6 : 88,
              decoration: BoxDecoration(
                color: hasAlert
                    ? palette.warningFg.withOpacity(0.9)
                    : palette.accent.withOpacity(0.55),
                borderRadius: radius,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDragHandle(
    HudSurfacePalette palette,
    HudDockEdge edge,
    Size parentSize,
  ) {
    final horiz = isHorizontalHudEdge(edge);
    return Listener(
      onPointerDown: (e) {
        _lastPointerDown = e.position;
        final ro = _hudRootKey.currentContext?.findRenderObject();
        if (ro is RenderBox && ro.hasSize) {
          _dragHudSize = ro.size;
          final origin = ro.localToGlobal(Offset.zero);
          final delta = e.position - origin;
          _dragLongAxisGrabOffset = horiz ? delta.dx : delta.dy;
        }
      },
      child: Draggable<int>(
        data: 1,
        axis: _multiEdgeEnabled.value ? null : Axis.horizontal,
        feedback: Material(
          color: Colors.transparent,
          child: Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: palette.barBg,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.accent),
            ),
            child: Icon(
              horiz ? Icons.drag_indicator : Icons.drag_handle,
              size: 16,
              color: palette.accent,
            ),
          ),
        ),
        onDragStarted: () {
          _dismissSurfaces();
          _dragging.value = true;
          _previewEdge.value = _edge.value;
          _previewFraction.value = _fraction.value;
          if (_lastPointerDown != null) {
            _updateDragPreview(_lastPointerDown!, parentSize);
          }
        },
        onDragUpdate: (d) => _updateDragPreview(d.globalPosition, parentSize),
        onDragEnd: (_) => _commitDrag(),
        child: MouseRegion(
          cursor: SystemMouseCursors.grab,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
            child: Icon(
              horiz ? Icons.drag_indicator : Icons.drag_handle,
              size: 16,
              color: palette.mutedFg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCollapsedPill(
    BuildContext context,
    HudSurfacePalette palette,
    HudDockEdge edge,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
    Size parentSize,
  ) {
    final horiz = isHorizontalHudEdge(edge);
    final compactBadges = !horiz || parentSize.width < 640;

    final children = <Widget>[
      _buildDragHandle(palette, edge, parentSize),
      if (badges.isNotEmpty) ...[
        SizedBox(width: horiz ? 4 : 0, height: horiz ? 0 : 4),
        HudActiveBadgesStrip(
          badges: badges,
          compact: compactBadges,
          vertical: !horiz,
          maxVisible: horiz ? 4 : 3,
          onTapBadge: (b) => _execCommand(b.exitCommandId),
          onTapOverflowCount: () {
            widget.state.switchCollapse(widget.ffi.sessionId);
          },
        ),
      ],
      if (snap.displaysCount > 1 &&
          snap.supportsDisplaySwitchNow &&
          mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMainToolbar) &&
          mainGetLocalBoolOptionSync(kOptionAllowMonitorSwitchMinToolbar))
        _miniIconButton(
          palette,
          icon: Icons.monitor_outlined,
          tooltip: translate('Switch display'),
          label: snap.currentDisplay == kAllDisplayValue
              ? '*'
              : '${snap.currentDisplay + 1}',
          onPressed: () => _execCommand(kShortcutActionSwitchDisplayNext),
        ),
      _miniIconButton(
        palette,
        icon: snap.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        tooltip: translate(snap.isFullscreen ? 'Exit Fullscreen' : 'Fullscreen'),
        onPressed: () => _execCommand(kShortcutActionToggleFullscreen),
      ),
      if (!isMacOS && !isWebDesktop && snap.isFullscreen)
        _miniIconButton(
          palette,
          icon: Icons.remove,
          tooltip: translate('Minimize'),
          onPressed: _minimizeWindow,
        ),
      _miniIconButton(
        palette,
        icon: _collapseIcon(edge, true),
        tooltip: translate('Expand toolbar'),
        accentTint: true,
        onPressed: () => widget.state.switchCollapse(widget.ffi.sessionId),
      ),
      if (isWebDesktop)
        _miniIconButton(
          palette,
          icon: Icons.close,
          tooltip: translate('Close'),
          dangerTint: true,
          onPressed: () => _execCommand(kHudCommandDisconnect),
        ),
    ];

    return Material(
      color: Colors.transparent,
      elevation: 6,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: horiz ? 8 : 5,
          vertical: horiz ? 4 : 8,
        ),
        decoration: BoxDecoration(
          color: palette.barBg,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: badges.isNotEmpty
                ? palette.warningFg.withOpacity(0.55)
                : palette.border,
            width: 1,
          ),
        ),
        child: Flex(
          direction: horiz ? Axis.horizontal : Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }

  Widget _buildExpandedBar(
    BuildContext context,
    HudSurfacePalette palette,
    HudDockEdge edge,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
    Size parentSize,
  ) {
    final horiz = isHorizontalHudEdge(edge);
    final isWide = horiz && parentSize.width >= 1040;
    final availableAxis =
        (horiz ? parentSize.width : parentSize.height) - 32;

    // Build available domain items with explicit Priority+ ranks.
    final candidates = <PriorityHudItem<CommandDomain>>[];
    final domainItemExtent = isWide ? 104.0 : 36.0;
    var order = 0;

    void addDomain(CommandDomain d, int priority) {
      candidates.add(PriorityHudItem(
        item: d,
        priority: priority,
        extent: domainItemExtent,
        order: order++,
      ));
    }

    addDomain(CommandDomain.display, 1);
    if (snap.isDefaultConn) {
      addDomain(CommandDomain.control, 1);
      addDomain(CommandDomain.channels, 2);
    }
    addDomain(CommandDomain.tools, 3);
    addDomain(CommandDomain.collab, 3);
    if (snap.isDefaultConn) {
      addDomain(CommandDomain.security, 3);
    }

    // Reserve fixed space for P0 chrome (handle, pin, badges, collapse, isolated close).
    final badgesExtent = badges.isEmpty
        ? 0.0
        : (horiz
            ? math.min(badges.length, isWide ? 3 : 2) *
                    (isWide ? 128.0 : 40.0) +
                18.0
            : math.min(badges.length, 2) * 32.0 + 14.0);
    final showQuickMonitor = horiz &&
        snap.displaysCount > 1 &&
        snap.supportsDisplaySwitchNow &&
        parentSize.width >= 680;
    final showMinimize = !isMacOS && !isWebDesktop && snap.isFullscreen;
    final fixedChromeExtent = (horiz ? 230.0 : 186.0) +
        (showMinimize ? 32.0 : 0.0) +
        (showQuickMonitor ? 64.0 : 0.0) +
        badgesExtent;
    final domainBudget = math.max(44.0, availableAxis - fixedChromeExtent);

    final partition = computePriorityOverflow<CommandDomain>(
      items: candidates,
      availableExtent: domainBudget,
      overflowTriggerExtent: 38.0,
      gap: 4.0,
    );
    _lastOverflowDomains = partition.overflow;

    final showPaletteInline =
        partition.overflow.isEmpty && (horiz ? parentSize.width >= 640 : true);

    Widget dividerWidget() => horiz
        ? Container(
            width: 1,
            height: 18,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: palette.border,
          )
        : Container(
            width: 18,
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: 4),
            color: palette.border,
          );

    // >= 12px spatial isolation gap before Disconnect (Slip Prevention)
    Widget dangerGap() => horiz
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(width: 8),
              Container(
                width: 1,
                height: 18,
                color: palette.dangerBorder,
              ),
              const SizedBox(width: 6),
            ],
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 8),
              Container(
                width: 18,
                height: 1,
                color: palette.dangerBorder,
              ),
              const SizedBox(height: 6),
            ],
          );

    final items = <Widget>[
      _buildDragHandle(palette, edge, parentSize),
      _miniIconButton(
        palette,
        icon: widget.state.pin ? Icons.push_pin : Icons.push_pin_outlined,
        tooltip: translate(widget.state.pin ? 'Unpin Toolbar' : 'Pin Toolbar'),
        accentTint: widget.state.pin,
        onPressed: () {
          widget.state.switchPin();
          _syncSnapshot();
          _scheduleAutoCollapse();
        },
      ),
      if (showQuickMonitor) ...[
        const SizedBox(width: 2),
        Tooltip(
          message: translate('Switch to next display'),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => _execCommand(kShortcutActionSwitchDisplayNext),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 5),
              decoration: BoxDecoration(
                color: palette.subtleFill,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: palette.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.monitor_outlined, size: 14, color: palette.accent),
                  const SizedBox(width: 4),
                  Text(
                    snap.currentDisplay == kAllDisplayValue
                        ? '*'
                        : '${snap.currentDisplay + 1}/${snap.displaysCount}',
                    style: TextStyle(
                      color: palette.fg,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
      dividerWidget(),

      // Priority+ Domain triggers
      for (final d in partition.visible)
        _buildDomainTrigger(palette, d, showLabel: isWide, snap: snap),
      if (partition.overflow.isNotEmpty)
        _buildOverflowTrigger(palette, partition.overflow.length),
      if (showPaletteInline)
        _miniIconButton(
          palette,
          icon: Icons.search,
          tooltip: translate('Command palette'),
          onPressed: _openPalette,
        ),

      // Always-visible Active Status Badges
      if (badges.isNotEmpty) ...[
        dividerWidget(),
        HudActiveBadgesStrip(
          badges: badges,
          compact: !isWide,
          vertical: !horiz,
          maxVisible: horiz ? (isWide ? 3 : 2) : 2,
          onTapBadge: (b) => _execCommand(b.exitCommandId),
          onTapOverflowCount: _openPalette,
        ),
      ],

      dividerWidget(),
      _miniIconButton(
        palette,
        icon: snap.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        tooltip: translate(snap.isFullscreen ? 'Exit Fullscreen' : 'Fullscreen'),
        onPressed: () => _execCommand(kShortcutActionToggleFullscreen),
      ),
      if (!isMacOS && !isWebDesktop && snap.isFullscreen)
        _miniIconButton(
          palette,
          icon: Icons.remove,
          tooltip: translate('Minimize'),
          onPressed: _minimizeWindow,
        ),
      _miniIconButton(
        palette,
        icon: _collapseIcon(edge, false),
        tooltip: translate('Collapse toolbar'),
        onPressed: () {
          _dismissSurfaces();
          widget.state.switchCollapse(widget.ffi.sessionId);
        },
      ),

      // Spatially isolated Disconnect button
      dangerGap(),
      _miniIconButton(
        palette,
        icon: Icons.close,
        tooltip: translate('Disconnect'),
        dangerTint: true,
        onPressed: () => _execCommand(kHudCommandDisconnect, dismissAfter: true),
      ),
    ];

    return Material(
      color: Colors.transparent,
      elevation: 8,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: horiz ? 8 : 5,
          vertical: horiz ? 5 : 8,
        ),
        decoration: BoxDecoration(
          color: palette.barBg,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: palette.border, width: 1),
        ),
        child: Flex(
          direction: horiz ? Axis.horizontal : Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          children: items,
        ),
      ),
    );
  }

  Widget _buildDomainTrigger(
    HudSurfacePalette palette,
    CommandDomain domain, {
    required bool showLabel,
    required SessionCapabilitySnapshot snap,
  }) {
    final active = _openDomain == domain;
    final hasDot =
        (domain == CommandDomain.collab && snap.unreadChatCount > 0) ||
            (domain == CommandDomain.security &&
                snap.privacyModeActive.isNotEmpty) ||
            (domain == CommandDomain.tools && snap.isRecording);
    final title = translate(SessionCommandRegistry.domainTitleKey(domain));

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 1),
      child: Tooltip(
        message: title,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _toggleDomain(domain),
          child: Container(
            height: 30,
            padding: EdgeInsets.symmetric(horizontal: showLabel ? 8 : 6),
            decoration: BoxDecoration(
              color: active ? palette.accent : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Stack(
              clipBehavior: Clip.none,
              alignment: Alignment.center,
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      SessionCommandRegistry.domainIcon(domain),
                      size: 16,
                      color: active ? Colors.white : palette.fg,
                    ),
                    if (showLabel) ...[
                      const SizedBox(width: 5),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 68),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: active ? Colors.white : palette.fg,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                if (hasDot && !active)
                  Positioned(
                    top: 3,
                    right: -2,
                    child: Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color: palette.dangerFg,
                        shape: BoxShape.circle,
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

  Widget _buildOverflowTrigger(HudSurfacePalette palette, int count) {
    final active = _openDomain == CommandDomain.hudChrome;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 1.5, vertical: 1),
      child: Tooltip(
        message: translate('More'),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => _toggleDomain(CommandDomain.hudChrome),
          child: Container(
            height: 30,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: active ? palette.accent : palette.subtleFill,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.more_horiz,
                  size: 16,
                  color: active ? Colors.white : palette.fg,
                ),
                const SizedBox(width: 2),
                Text(
                  '$count',
                  style: TextStyle(
                    color: active ? Colors.white : palette.mutedFg,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _miniIconButton(
    HudSurfacePalette palette, {
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    String? label,
    bool accentTint = false,
    bool dangerTint = false,
  }) {
    final bg = dangerTint
        ? palette.dangerBg
        : (accentTint ? palette.accent.withOpacity(0.22) : Colors.transparent);
    final fg = dangerTint
        ? palette.dangerFg
        : (accentTint ? palette.accent : palette.fg);

    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onPressed,
        child: Container(
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: fg),
              if (label != null) ...[
                const SizedBox(width: 2),
                Text(
                  label,
                  style: TextStyle(
                    color: fg,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildTier2Popover(
    BuildContext context,
    HudSurfacePalette palette,
    HudDockEdge edge,
    Size parentSize,
  ) {
    final domain = _openDomain!;
    final title = domain == CommandDomain.hudChrome
        ? translate('More')
        : translate(SessionCommandRegistry.domainTitleKey(domain));

    final Alignment anchorAlign;
    final EdgeInsets anchorPad;
    switch (edge) {
      case HudDockEdge.top:
        anchorAlign = Alignment(_fraction.value * 2 - 1, -1);
        anchorPad = const EdgeInsets.fromLTRB(12, 54, 12, 12);
        break;
      case HudDockEdge.bottom:
        anchorAlign = Alignment(_fraction.value * 2 - 1, 1);
        anchorPad = const EdgeInsets.fromLTRB(12, 12, 12, 54);
        break;
      case HudDockEdge.left:
        anchorAlign = Alignment(-1, _fraction.value * 2 - 1);
        anchorPad = const EdgeInsets.fromLTRB(56, 12, 12, 12);
        break;
      case HudDockEdge.right:
        anchorAlign = Alignment(1, _fraction.value * 2 - 1);
        anchorPad = const EdgeInsets.fromLTRB(12, 12, 56, 12);
        break;
    }

    final availW = math.max(0.0, parentSize.width - anchorPad.horizontal);
    final availH = math.max(0.0, parentSize.height - anchorPad.vertical);
    final maxW = math.min(360.0, availW);
    final minW = math.min(288.0, maxW);
    final maxH = math.min(500.0, availH);

    return Align(
      alignment: anchorAlign,
      child: Padding(
        padding: anchorPad,
        child: Listener(
          onPointerHover: (e) =>
              widget.ffi.inputModel.lastMousePos = e.position,
          child: Focus(
            onKeyEvent: (_, event) {
              if (event is KeyDownEvent &&
                  event.logicalKey == LogicalKeyboardKey.escape) {
                _dismissSurfaces();
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Material(
              color: palette.popoverBg,
              elevation: 14,
              borderRadius: BorderRadius.circular(14),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minW,
                  maxWidth: maxW,
                  maxHeight: maxH,
                ),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: palette.border, width: 1),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Popover Header
                      Padding(
                        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
                        child: Row(
                          children: [
                            if (_openedViaOverflow &&
                                domain != CommandDomain.hudChrome)
                              IconButton(
                                iconSize: 16,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                    minWidth: 26, minHeight: 26),
                                onPressed: () =>
                                    _toggleDomain(CommandDomain.hudChrome),
                                icon: Icon(Icons.arrow_back, color: palette.fg),
                              ),
                            Icon(
                              SessionCommandRegistry.domainIcon(domain),
                              size: 16,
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
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            IconButton(
                              iconSize: 16,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                  minWidth: 26, minHeight: 26),
                              tooltip: translate('Close'),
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
      ),
    );
  }
}
