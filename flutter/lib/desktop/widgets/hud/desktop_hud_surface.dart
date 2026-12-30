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
import '../../../common/widgets/keyboard_shortcuts/display.dart';
import '../../../consts.dart';
import '../../../models/chat_model.dart';
import '../../../models/model.dart';
import '../../../models/platform_model.dart';
import '../../../models/state_model.dart';
import '../remote_toolbar.dart' show ScreenAdjustor, ToolbarState;

/// Canvas-First Desktop HUD Control Surface (Opus Redesign).
///
/// Key capabilities:
/// - Tier 1 frosted-glass toolbar (`HudGlassSurface(level: glass)`, radius 14,
///   height 46) with drag grip, session telemetry chip, dual-hit active status
///   badges, live mini monitor topology, 5 main domain buttons with semantic
///   status dots and menu-bar hover-switching, `More N` overflow trigger,
///   chrome control cluster, and spatially isolated Security + Disconnect.
/// - 4-stage progressive Priority+ dynamic overflow replacing horizontal
///   scrolling: (1) iconize domain labels -> (2) compact status badges ->
///   (3) avatar-only session chip -> (4) spill `Collab -> Tools -> Channels ->
///   Control -> Display` into `More N`. Active badges, Search, Security, and
///   Disconnect never overflow.
/// - Converged 4-state visibility machine: `Pinned`, `AutoHide` (rests as pill,
///   expands on 72px edge proximity or pill hover, collapses 650ms after leave
///   when idle), `CollapsedPill` (round `iconOnly` badges with timers), and
///   `Zen` (colored semantic edge beacon dots or restrained hairline, 10px edge
///   peek hot zone, and first-entry restore hint).
/// - 4-edge docking with middle-60% translucent snap drop zones (64px corner
///   exclusion, 50px hysteresis) and automatic vertical orientation on left/right.
/// - Tier 2 light-dismiss non-modal Popover (`HudSurfaceLevel.glassStrong`)
///   clamped 8px inside canvas bounds with preserved `ScrollController` offsets,
///   Windows focus-leak protection (`HitTestBehavior.opaque`), `lastMousePos`
///   tracking, and `Esc` dismissal.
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

enum _DesktopPopoverKind { domain, session, overflow }

class _DesktopPopoverTarget {
  final _DesktopPopoverKind kind;
  final CommandDomain? domain;
  final bool viaOverflow;
  final GlobalKey? customAnchorKey;

  const _DesktopPopoverTarget._({
    required this.kind,
    this.domain,
    this.viaOverflow = false,
    this.customAnchorKey,
  });

  const _DesktopPopoverTarget.domain(
    CommandDomain domain, {
    bool viaOverflow = false,
    GlobalKey? anchorKey,
  }) : this._(
          kind: _DesktopPopoverKind.domain,
          domain: domain,
          viaOverflow: viaOverflow,
          customAnchorKey: anchorKey,
        );

  const _DesktopPopoverTarget.session()
      : this._(kind: _DesktopPopoverKind.session);

  const _DesktopPopoverTarget.overflow()
      : this._(kind: _DesktopPopoverKind.overflow);

  String get scrollKey {
    switch (kind) {
      case _DesktopPopoverKind.domain:
        return 'domain:${domain!.name}';
      case _DesktopPopoverKind.session:
        return 'session';
      case _DesktopPopoverKind.overflow:
        return 'overflow';
    }
  }

  bool matchesDomain(CommandDomain d) =>
      kind == _DesktopPopoverKind.domain && domain == d;
}

class _DesktopBarFit {
  final int level;
  final List<CommandDomain> visibleDomains;
  final List<CommandDomain> overflowDomains;

  const _DesktopBarFit({
    required this.level,
    required this.visibleDomains,
    required this.overflowDomains,
  });
}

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
final _zenHintShownSessions = <String>{};

class _DesktopHudSurfaceState extends State<DesktopHudSurface> {
  static const double _switchHysteresisPx = 50.0;
  static const double _autoHidePeekZonePx = 72.0;
  static const double _zenPeekZonePx = 10.0;
  static const Duration _peekLeaveDelay = Duration(milliseconds: 650);
  static const Duration _zenHintDuration = Duration(milliseconds: 4500);

  late final SessionCapabilityStore _store;
  late final ScreenAdjustor _screenAdjustor;

  final Rx<HudDockEdge> _edge = HudDockEdge.top.obs;
  final RxDouble _fraction = 0.5.obs;
  final RxBool _dragging = false.obs;
  final Rxn<HudDockEdge> _previewEdge = Rxn<HudDockEdge>();
  final Rxn<double> _previewFraction = Rxn<double>();
  final Rxn<Offset> _dragCursorLocal = Rxn<Offset>();
  final Rxn<Size> _hudSize = Rxn<Size>();
  final RxBool _multiEdgeEnabled = true.obs;
  final RxBool _dockInitialized = false.obs;

  final GlobalKey _surfaceKey = GlobalKey(debugLabel: 'desktop_hud_surface');
  final GlobalKey _hudRootKey = GlobalKey(debugLabel: 'desktop_hud_root');
  final GlobalKey _sessionChipKey = GlobalKey(debugLabel: 'hud_session_chip');
  final GlobalKey _badgesStripKey = GlobalKey(debugLabel: 'hud_badges_strip');
  final GlobalKey _overflowBtnKey = GlobalKey(debugLabel: 'hud_overflow_btn');
  final Map<CommandDomain, GlobalKey> _domainKeys = {
    for (final d in CommandDomain.values)
      d: GlobalKey(debugLabel: 'hud_domain_${d.name}'),
  };

  final FocusNode _popoverEscapeFocus =
      FocusNode(debugLabel: 'hud_popover_escape');
  final Map<String, ScrollController> _scrollControllers = {};

  _DesktopPopoverTarget? _openTarget;
  List<CommandDomain> _lastOverflowDomains = const [];
  bool _paletteOpen = false;

  // AutoHide / Zen peek state.
  bool _autoHidePeeking = false;
  bool _zenPeeking = false;
  bool _pointerInHotZone = false;
  bool _pointerOverHud = false;
  bool _showZenHint = false;
  HudVisibilityState? _lastObservedVisibility;

  Timer? _peekLeaveTimer;
  Timer? _zenHintTimer;

  double _dragLeftBound = 0.0;
  double _dragRightBound = 1.0;
  double? _dragLongAxisGrabOffset;
  Size? _dragHudSize;
  int _syncSerial = 0;

  // Reactive capability & visibility listeners.
  Worker? _privacyWorker;
  Worker? _displayWorker;
  Worker? _blockInputWorker;
  Worker? _voiceWorker;
  Worker? _fullscreenWorker;
  Worker? _piSetWorker;
  Worker? _imageOverflowWorker;
  Worker? _visibilityWorker;

  PeerInfo get pi => widget.ffi.ffiModel.pi;
  int get windowId => stateGlobal.windowId;
  bool get _hasOpenSurface => _openTarget != null || _paletteOpen;

  bool _resolveMultiEdgeAllowed() {
    final raw = bind.mainGetLocalOption(key: kOptionAllowMultiEdgeToolbarDock);
    return raw != 'N';
  }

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
    final multiEdge = _resolveMultiEdgeAllowed();
    _multiEdgeEnabled.value = multiEdge;
    if (cached != null && !(cached.multiEdgeEnabled && !multiEdge)) {
      _edge.value = cached.edge;
      _fraction.value = cached.fraction;
      _dockInitialized.value = true;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _syncDockingOptions(force: cached == null);
      await widget.state.init(widget.ffi.sessionId);
      if (!mounted) return;
      _handleVisibilityTransition(widget.state.visibility.value, initial: true);
      unawaited(_refreshCapabilities());
    });

    widget.onEnterOrLeaveImageSetter(identityHashCode(this), (enter) {
      if (!enter && !_pointerOverHud && !_pointerInHotZone) {
        _schedulePeekCollapse();
      }
    });

    _visibilityWorker = ever<HudVisibilityState>(
      widget.state.visibility,
      (next) => _handleVisibilityTransition(next, initial: false),
    );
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
    _peekLeaveTimer?.cancel();
    _zenHintTimer?.cancel();
    widget.onEnterOrLeaveImageCleaner(identityHashCode(this));
    _visibilityWorker?.dispose();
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
    for (final ctrl in _scrollControllers.values) {
      ctrl.dispose();
    }
    _scrollControllers.clear();
    _popoverEscapeFocus.dispose();
    super.dispose();
  }

  ScrollController _scrollControllerFor(String key) {
    return _scrollControllers.putIfAbsent(key, () => ScrollController());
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

  // ── 4-State Visibility & Edge Peek Machine ─────────────────────────────────

  void _handleVisibilityTransition(
    HudVisibilityState next, {
    required bool initial,
  }) {
    if (!mounted) return;
    final prev = _lastObservedVisibility;
    _lastObservedVisibility = next;
    _peekLeaveTimer?.cancel();

    switch (next) {
      case HudVisibilityState.expandedPinned:
        if (_showZenHint || _zenPeeking || _autoHidePeeking) {
          setState(() {
            _showZenHint = false;
            _zenPeeking = false;
            _autoHidePeeking = false;
          });
        }
        break;
      case HudVisibilityState.expandedTransient:
        final shouldStartPeeking = !initial &&
            (prev == HudVisibilityState.expandedPinned ||
                prev == HudVisibilityState.collapsedPill ||
                prev == HudVisibilityState.zenHidden ||
                _pointerOverHud ||
                _pointerInHotZone);
        setState(() {
          _showZenHint = false;
          _zenPeeking = false;
          _autoHidePeeking = shouldStartPeeking;
        });
        if (shouldStartPeeking && !_pointerOverHud && !_pointerInHotZone) {
          _schedulePeekCollapse();
        }
        break;
      case HudVisibilityState.collapsedPill:
        setState(() {
          _openTarget = null;
          _paletteOpen = false;
          _showZenHint = false;
          _zenPeeking = false;
          _autoHidePeeking = false;
        });
        break;
      case HudVisibilityState.zenHidden:
        final sessionKey = widget.ffi.sessionId.toString();
        final firstTime = _zenHintShownSessions.add(sessionKey);
        setState(() {
          _openTarget = null;
          _paletteOpen = false;
          _zenPeeking = false;
          _autoHidePeeking = false;
          if (firstTime) _showZenHint = true;
        });
        if (firstTime) {
          _zenHintTimer?.cancel();
          _zenHintTimer = Timer(_zenHintDuration, () {
            if (mounted && _showZenHint) {
              setState(() => _showZenHint = false);
            }
          });
        }
        break;
    }
  }

  void _onHotZoneEnter() {
    _pointerInHotZone = true;
    _peekLeaveTimer?.cancel();
    final vis = widget.state.visibility.value;
    if (vis == HudVisibilityState.expandedTransient && !_autoHidePeeking) {
      setState(() => _autoHidePeeking = true);
    } else if (vis == HudVisibilityState.zenHidden && !_zenPeeking) {
      setState(() {
        _zenPeeking = true;
        _showZenHint = false;
      });
    }
  }

  void _onHotZoneExit() {
    _pointerInHotZone = false;
    _schedulePeekCollapse();
  }

  void _onHudPointerEnter({bool expandRestingAutoHide = false}) {
    _pointerOverHud = true;
    _peekLeaveTimer?.cancel();
    final vis = widget.state.visibility.value;
    if (expandRestingAutoHide &&
        vis == HudVisibilityState.expandedTransient &&
        !_autoHidePeeking) {
      setState(() => _autoHidePeeking = true);
    }
  }

  void _onHudPointerExit() {
    _pointerOverHud = false;
    _schedulePeekCollapse();
  }

  void _schedulePeekCollapse() {
    _peekLeaveTimer?.cancel();
    if (_pointerInHotZone ||
        _pointerOverHud ||
        _hasOpenSurface ||
        _dragging.isTrue) {
      return;
    }
    final vis = widget.state.visibility.value;
    if (vis != HudVisibilityState.expandedTransient &&
        vis != HudVisibilityState.zenHidden) {
      return;
    }
    if (vis == HudVisibilityState.expandedTransient && !_autoHidePeeking) {
      return;
    }
    if (vis == HudVisibilityState.zenHidden && !_zenPeeking) {
      return;
    }
    _peekLeaveTimer = Timer(_peekLeaveDelay, () {
      if (!mounted) return;
      if (_pointerInHotZone ||
          _pointerOverHud ||
          _hasOpenSurface ||
          _dragging.isTrue) {
        return;
      }
      setState(() {
        _autoHidePeeking = false;
        _zenPeeking = false;
      });
    });
  }

  void _expandFromPill() {
    final vis = widget.state.visibility.value;
    if (vis == HudVisibilityState.expandedTransient) {
      _peekLeaveTimer?.cancel();
      setState(() => _autoHidePeeking = true);
      if (!_pointerOverHud && !_pointerInHotZone) {
        _schedulePeekCollapse();
      }
      return;
    }
    widget.state.switchCollapse(widget.ffi.sessionId);
    _syncSnapshot();
  }

  void _restoreFromZen() {
    _zenHintTimer?.cancel();
    setState(() {
      _showZenHint = false;
      _zenPeeking = false;
    });
    if (widget.state.visibility.value == HudVisibilityState.zenHidden) {
      widget.state.switchHide(widget.ffi.sessionId);
      _syncSnapshot();
    }
  }

  // ── Docking Options & Persistence ──────────────────────────────────────────

  Future<void> _syncDockingOptions({required bool force}) async {
    final serial = ++_syncSerial;
    if (_dragging.isTrue) return;
    final multiEdge = _resolveMultiEdgeAllowed();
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

  // ── Surface & Command Controllers ──────────────────────────────────────────

  void _dismissSurfaces() {
    if (_openTarget == null && !_paletteOpen) return;
    setState(() {
      _openTarget = null;
      _paletteOpen = false;
    });
    widget.ffi.inputModel.refreshMousePos();
    _schedulePeekCollapse();
  }

  void _openPopoverTarget(_DesktopPopoverTarget target) {
    _store.syncNow(widget.ffi, isHudPinned: widget.state.pin);
    setState(() {
      _paletteOpen = false;
      _openTarget = target;
    });
    _peekLeaveTimer?.cancel();
    _popoverEscapeFocus.requestFocus();
    if (target.kind == _DesktopPopoverKind.domain &&
        target.domain == CommandDomain.display) {
      unawaited(_refreshCapabilities());
    }
  }

  void _toggleDomain(
    CommandDomain domain, {
    bool viaOverflow = false,
    GlobalKey? anchorKey,
  }) {
    final current = _openTarget;
    if (current != null &&
        current.matchesDomain(domain) &&
        current.customAnchorKey == anchorKey) {
      _dismissSurfaces();
      return;
    }
    _openPopoverTarget(_DesktopPopoverTarget.domain(
      domain,
      viaOverflow: viaOverflow,
      anchorKey: anchorKey,
    ));
  }

  void _onDomainHoverSwitch(CommandDomain domain) {
    final current = _openTarget;
    if (current == null || _paletteOpen) return;
    // Menu-bar hover-switching applies when a Tier 2 domain or session popover
    // is already open, switching smoothly to the hovered domain button.
    if (current.kind == _DesktopPopoverKind.overflow) return;
    if (current.matchesDomain(domain) && !current.viaOverflow) return;
    _openPopoverTarget(_DesktopPopoverTarget.domain(domain));
  }

  void _toggleSessionPopover() {
    if (_openTarget?.kind == _DesktopPopoverKind.session) {
      _dismissSurfaces();
      return;
    }
    _openPopoverTarget(const _DesktopPopoverTarget.session());
  }

  void _toggleOverflowPopover() {
    if (_openTarget?.kind == _DesktopPopoverKind.overflow) {
      _dismissSurfaces();
      return;
    }
    _openPopoverTarget(const _DesktopPopoverTarget.overflow());
  }

  void _openPalette() {
    _store.syncNow(widget.ffi, isHudPinned: widget.state.pin);
    unawaited(_refreshCapabilities());
    _peekLeaveTimer?.cancel();
    setState(() {
      _openTarget = null;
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

  Future<void> _execCommand(
    String commandId, {
    bool dismissAfter = false,
  }) async {
    await SessionCommandRegistry.execute(
      commandId,
      _buildCommandContext(dismissAfter: dismissAfter),
    );
    _syncSnapshot();
  }

  void _selectMonitor(int index) {
    final snap = _store.snapshot.value;
    if (!snap.supportsDisplaySwitchNow || snap.currentDisplay == index) return;
    if (snap.isDesktopClient &&
        snap.isSupportMultiDisplay &&
        snap.displaysAsIndividualWindows) {
      openMonitorInNewTabOrWindow(index, widget.id, pi);
    } else {
      openMonitorInTheSameTab(index, widget.ffi, pi, updateCursorPos: false);
      _store.applyOptimistic((s) => s.copyWith(currentDisplay: index));
    }
    _syncSnapshot();
  }

  Future<void> _minimizeWindow() async {
    await WindowController.fromWindowId(windowId).minimize();
  }

  // ── Drag & 4-Edge Docking with Fitts's Law Corner Exclusion ────────────────

  Size _sizeForEdge(HudDockEdge edge, Size? measured) {
    final horiz = isHorizontalHudEdge(edge);
    final base =
        measured ?? (horiz ? const Size(520, 46) : const Size(46, 380));
    final longSide = base.longestSide;
    final shortSide = base.shortestSide;
    return Size(horiz ? longSide : shortSide, horiz ? shortSide : longSide);
  }

  HudDockEdge _nearestEdge(Offset cursor, Size parentSize) {
    if (!_multiEdgeEnabled.value) return HudDockEdge.top;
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
      final score =
          e == currentPreview ? dist(e) - _switchHysteresisPx : dist(e);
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

  void _startDrag(Offset globalPos, Size parentSize, bool horiz) {
    _dismissSurfaces();
    _peekLeaveTimer?.cancel();
    final ro = _hudRootKey.currentContext?.findRenderObject();
    if (ro is RenderBox && ro.hasSize) {
      _dragHudSize = ro.size;
      final origin = ro.localToGlobal(Offset.zero);
      final delta = globalPos - origin;
      _dragLongAxisGrabOffset = horiz ? delta.dx : delta.dy;
    }
    _dragging.value = true;
    _previewEdge.value = _edge.value;
    _previewFraction.value = _fraction.value;
    _updateDragPreview(globalPos, parentSize);
  }

  void _updateDragPreview(Offset globalPos, Size parentSize) {
    final localPos = _toLocalSurfaceOffset(globalPos);
    _dragCursorLocal.value = localPos;
    final edge = _nearestEdge(localPos, parentSize);
    _previewEdge.value = edge;
    final hudSize = _sizeForEdge(edge, _dragHudSize ?? _hudSize.value);
    final horiz = isHorizontalHudEdge(edge);
    final parentExtent = horiz ? parentSize.width : parentSize.height;
    final hudExtent = horiz ? hudSize.width : hudSize.height;
    final cursorCoord = horiz ? localPos.dx : localPos.dy;
    final grab =
        (_dragLongAxisGrabOffset ?? (hudExtent / 2)).clamp(0.0, hudExtent);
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
    final oldEdge = _edge.value;
    final newEdge = _previewEdge.value;
    final newFrac = _previewFraction.value;
    _previewEdge.value = null;
    _previewFraction.value = null;
    _dragCursorLocal.value = null;
    _dragging.value = false;
    _dragLongAxisGrabOffset = null;
    _dragHudSize = null;
    if (newEdge == null || newFrac == null) {
      _schedulePeekCollapse();
      return;
    }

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
    if (newEdge == HudDockEdge.top || !_multiEdgeEnabled.value) {
      bind.sessionPeerOption(
        sessionId: widget.ffi.sessionId,
        name: _kLegacyRemoteMenubarDragX,
        value: newFrac.toString(),
      );
    }

    if (oldEdge != newEdge && mounted) {
      showHudUndoToast(
        context,
        message: translate(_dockCommittedLabelKey(newEdge)),
        icon: _dockEdgeIcon(newEdge),
        alignment: newEdge == HudDockEdge.bottom
            ? Alignment.topCenter
            : Alignment.bottomCenter,
        margin: newEdge == HudDockEdge.bottom
            ? const EdgeInsets.only(top: 24)
            : const EdgeInsets.only(bottom: 32),
      );
    }
    _schedulePeekCollapse();
  }

  String _dockReleaseLabelKey(HudDockEdge edge) {
    switch (edge) {
      case HudDockEdge.top:
        return 'Release to dock at top';
      case HudDockEdge.bottom:
        return 'Release to dock at bottom';
      case HudDockEdge.left:
        return 'Release to dock on left';
      case HudDockEdge.right:
        return 'Release to dock on right';
    }
  }

  String _dockCommittedLabelKey(HudDockEdge edge) {
    switch (edge) {
      case HudDockEdge.top:
        return 'Toolbar docked at top';
      case HudDockEdge.bottom:
        return 'Toolbar docked at bottom';
      case HudDockEdge.left:
        return 'Toolbar docked on left';
      case HudDockEdge.right:
        return 'Toolbar docked on right';
    }
  }

  IconData _dockEdgeIcon(HudDockEdge edge) {
    switch (edge) {
      case HudDockEdge.top:
        return Icons.vertical_align_top_rounded;
      case HudDockEdge.bottom:
        return Icons.vertical_align_bottom_rounded;
      case HudDockEdge.left:
        return Icons.align_horizontal_left_rounded;
      case HudDockEdge.right:
        return Icons.align_horizontal_right_rounded;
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
        return const EdgeInsets.only(top: 10);
      case HudDockEdge.bottom:
        return const EdgeInsets.only(bottom: 10);
      case HudDockEdge.left:
        return const EdgeInsets.only(left: 10);
      case HudDockEdge.right:
        return const EdgeInsets.only(right: 10);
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

  // ── Priority+ 4-Stage Dynamic Fit Calculation ──────────────────────────────

  double _measureText(
    String text,
    TextStyle style, {
    double maxWidth = 150,
    TextDirection textDirection = TextDirection.ltr,
  }) {
    if (text.isEmpty) return 0;
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      maxLines: 1,
      textDirection: textDirection,
    )..layout(maxWidth: maxWidth);
    return tp.width;
  }

  List<CommandDomain> _mainDomainsFor(SessionCapabilitySnapshot snap) {
    return <CommandDomain>[
      CommandDomain.display,
      if (snap.isDefaultConn) CommandDomain.control,
      if (snap.isDefaultConn) CommandDomain.channels,
      CommandDomain.tools,
      CommandDomain.collab,
    ];
  }

  /// Priority rank for Stage 4 overflow so low-frequency domains spill in the
  /// exact order: `Collab -> Tools -> Channels -> Control -> Display`.
  int _domainPriority(CommandDomain domain) {
    switch (domain) {
      case CommandDomain.display:
        return 1;
      case CommandDomain.control:
        return 2;
      case CommandDomain.channels:
        return 3;
      case CommandDomain.tools:
        return 4;
      case CommandDomain.collab:
        return 5;
      case CommandDomain.security:
      case CommandDomain.danger:
      case CommandDomain.hudChrome:
        return 0;
    }
  }

  _DesktopBarFit _computeBarFit({
    required BuildContext context,
    required HudDockEdge edge,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required Size parentSize,
  }) {
    final horiz = isHorizontalHudEdge(edge);
    final textDir = Directionality.of(context);
    final mainDomains = _mainDomainsFor(snap);
    final hasMiniTopology =
        snap.displaysCount > 1 && snap.supportsDisplaySwitchNow;
    final hasVirtualDesktop = snap.supportsVirtualDesktopSwitch;
    final showMinimize = !isMacOS && !isWebDesktop && snap.isFullscreen;
    final hasSecurity = snap.isDefaultConn;

    if (!horiz) {
      // Vertical dock: icon-only domains, vertical compact badges, avatar-only
      // session chip; spill main domains if height is tight.
      final maxAxis = math.max(160.0, parentSize.height - 24.0);
      final shownBadges = math.min(badges.length, 3);
      final hasMoreBadges = badges.length > shownBadges;
      final badgesH = badges.isEmpty
          ? 0.0
          : (11.0 +
              shownBadges * 48.0 +
              math.max(0, shownBadges - 1) * 4.0 +
              (hasMoreBadges ? 34.0 : 0.0));
      final miniTopoH = hasMiniTopology ? (11.0 + 42.0) : 0.0;
      final virtualDesktopH = hasVirtualDesktop ? (11.0 + 84.0) : 0.0;
      final chromeCount = 4 + (showMinimize ? 1 : 0);
      final endCount = (hasSecurity ? 1 : 0) + 1;
      final fixedH = 10.0 + // bar vertical padding + border
          18.0 + // grip
          2.0 +
          36.0 + // avatar-only session chip
          badgesH +
          miniTopoH +
          virtualDesktopH +
          11.0 + // sep before domains
          11.0 + // sep before chrome
          chromeCount * 36.0 +
          (chromeCount - 1) * 2.0 +
          11.0 + // sep before end isolation zone
          endCount * 36.0 +
          (endCount - 1) * 2.0;

      final budget = math.max(0.0, maxAxis - fixedH);
      final candidates = <PriorityHudItem<CommandDomain>>[
        for (var i = 0; i < mainDomains.length; i++)
          PriorityHudItem(
            item: mainDomains[i],
            priority: _domainPriority(mainDomains[i]),
            extent: 36.0,
            order: i,
          ),
      ];
      final part = computePriorityOverflow<CommandDomain>(
        items: candidates,
        availableExtent: budget,
        overflowTriggerExtent: 38.0,
        gap: 2.0,
      );
      return _DesktopBarFit(
        level: 3,
        visibleDomains: part.visible,
        overflowDomains: part.overflow,
      );
    }

    // Horizontal dock: 4-stage progressive degradation.
    final maxWidth = math.max(240.0, parentSize.width - 24.0);
    const labelStyle = TextStyle(fontSize: 13, fontWeight: FontWeight.w500);
    const peerNameStyle =
        TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600);
    const peerSubStyle = TextStyle(
      fontSize: 10.5,
      fontFamily: HudTokens.monoFamily,
    );
    const badgeTextStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.w600);

    final peerTitle = _peerDisplayName(snap);
    final peerSub = _peerSubtitle(snap);
    final sessionTextW = math.max(
      _measureText(peerTitle, peerNameStyle,
          maxWidth: 130, textDirection: textDir),
      _measureText(peerSub, peerSubStyle,
          maxWidth: 130, textDirection: textDir),
    );
    final sessionFullW = 5.0 + 26.0 + 8.0 + sessionTextW + 10.0;
    const sessionCompactW = 36.0;

    final shownBadges = badges.take(6).toList(growable: false);
    final hasBadgeOverflow = badges.length > shownBadges.length;
    double badgesWidth({required bool compact}) {
      if (shownBadges.isEmpty) return 0.0;
      var sum = 11.0; // leading separator
      for (var i = 0; i < shownBadges.length; i++) {
        if (i > 0) sum += 4.0;
        final b = shownBadges[i];
        var bw = 9.0 + 14.0 + (b.clickThroughOnly ? 9.0 : 27.0);
        if (!compact) {
          bw += 6.0 +
              _measureText(
                translate(b.labelKey),
                badgeTextStyle,
                maxWidth: 140,
                textDirection: textDir,
              );
        }
        if (b.hasTimer) {
          bw += 44.0;
        }
        sum += bw;
      }
      if (hasBadgeOverflow) sum += 4.0 + 34.0;
      return sum;
    }

    final badgesFullW = badgesWidth(compact: false);
    final badgesCompactW = badgesWidth(compact: true);
    final miniTopoW = hasMiniTopology ? (11.0 + 64.0) : 0.0;
    final virtualDesktopW = hasVirtualDesktop ? (11.0 + 84.0) : 0.0;

    double domainButtonW(CommandDomain d, {required bool showLabel}) {
      if (!showLabel) return 36.0;
      final title = translate(SessionCommandRegistry.domainShortLabelKey(d));
      final lw = _measureText(title, labelStyle,
          maxWidth: 150, textDirection: textDir);
      return math.max(36.0, 9.0 + 17.0 + 7.0 + lw + 9.0);
    }

    final chromeCount = 4 + (showMinimize ? 1 : 0);
    final chromeW = 11.0 + chromeCount * 36.0 + (chromeCount - 1) * 2.0;

    double totalForLevel(int level) {
      final showDomainLabels = level == 0;
      final compactBadges = level >= 2;
      final compactSession = level >= 3;

      var total = 10.0 + // bar horizontal padding + border
          18.0 + // grip
          2.0 +
          (compactSession ? sessionCompactW : sessionFullW) +
          (compactBadges ? badgesCompactW : badgesFullW) +
          miniTopoW +
          virtualDesktopW +
          11.0; // sep before main domains

      for (var i = 0; i < mainDomains.length; i++) {
        if (i > 0) total += 2.0;
        total += domainButtonW(mainDomains[i], showLabel: showDomainLabels);
      }

      total += chromeW + 11.0; // sep before end isolation zone
      if (hasSecurity) {
        total += domainButtonW(
              CommandDomain.security,
              showLabel: showDomainLabels,
            ) +
            2.0;
      }
      total += 36.0; // Disconnect button
      return total;
    }

    // Try Stages 0, 1, 2, 3 with 0 domain overflow first.
    for (var lvl = 0; lvl <= 3; lvl++) {
      if (totalForLevel(lvl) <= maxWidth) {
        return _DesktopBarFit(
          level: lvl,
          visibleDomains: mainDomains,
          overflowDomains: const [],
        );
      }
    }

    // Stage 4: Level 3 + spill low-frequency domains into `More N`.
    final fixedAtLevel3 = 10.0 +
        18.0 +
        2.0 +
        sessionCompactW +
        badgesCompactW +
        miniTopoW +
        virtualDesktopW +
        11.0 +
        chromeW +
        11.0 +
        (hasSecurity ? 38.0 : 0.0) +
        36.0;
    final domainBudget = math.max(0.0, maxWidth - fixedAtLevel3);
    final candidates = <PriorityHudItem<CommandDomain>>[
      for (var i = 0; i < mainDomains.length; i++)
        PriorityHudItem(
          item: mainDomains[i],
          priority: _domainPriority(mainDomains[i]),
          extent: 36.0,
          order: i,
        ),
    ];
    final part = computePriorityOverflow<CommandDomain>(
      items: candidates,
      availableExtent: domainBudget,
      overflowTriggerExtent: 44.0,
      gap: 2.0,
    );
    return _DesktopBarFit(
      level: 3,
      visibleDomains: part.visible,
      overflowDomains: part.overflow,
    );
  }

  String _peerDisplayName(SessionCapabilitySnapshot snap) {
    final host = pi.hostname.trim();
    if (host.isNotEmpty) return host;
    return widget.id;
  }

  String _peerSubtitle(SessionCapabilitySnapshot snap) {
    final host = pi.hostname.trim();
    if (host.isNotEmpty) return widget.id;
    final user = pi.username.trim();
    if (user.isNotEmpty) return user;
    return snap.peerPlatform;
  }

  ActiveBadgeTone? _domainDotTone(
    CommandDomain domain,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
  ) {
    for (final b in badges) {
      if (b.ownerDomain == domain) return b.tone;
    }
    if (domain == CommandDomain.collab && snap.unreadChatCount > 0) {
      return ActiveBadgeTone.accent;
    }
    if (domain == CommandDomain.security && snap.privacyModeActive.isNotEmpty) {
      return ActiveBadgeTone.privacy;
    }
    if (domain == CommandDomain.security && snap.lockAfterSessionEnd) {
      return ActiveBadgeTone.neutral;
    }
    return null;
  }

  // ── Main Build ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: ThemeData.dark(),
      child: Builder(builder: (context) {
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

        final showExpandedBar = vis == HudVisibilityState.expandedPinned ||
            (vis == HudVisibilityState.expandedTransient &&
                (_autoHidePeeking || _hasOpenSurface || _dragging.isTrue)) ||
            (vis == HudVisibilityState.zenHidden &&
                (_zenPeeking || _hasOpenSurface || _dragging.isTrue)) ||
            (vis == HudVisibilityState.collapsedPill && _hasOpenSurface);

        final showCollapsedPill = !showExpandedBar &&
            (vis == HudVisibilityState.expandedTransient ||
                vis == HudVisibilityState.collapsedPill);

        final showZenBeacon = !showExpandedBar &&
            !showCollapsedPill &&
            vis == HudVisibilityState.zenHidden;

        _DesktopBarFit? barFit;
        if (showExpandedBar) {
          barFit = _computeBarFit(
            context: context,
            edge: edge,
            snap: snap,
            badges: badges,
            parentSize: parentSize,
          );
          _lastOverflowDomains = barFit.overflowDomains;
          if (_openTarget?.kind == _DesktopPopoverKind.overflow &&
              barFit.overflowDomains.isEmpty) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  _openTarget?.kind == _DesktopPopoverKind.overflow &&
                  _lastOverflowDomains.isEmpty) {
                _dismissSurfaces();
              }
            });
          }
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _dragging.isTrue || showZenBeacon) return;
          final ro = _hudRootKey.currentContext?.findRenderObject();
          if (ro is RenderBox && ro.hasSize && _hudSize.value != ro.size) {
            _hudSize.value = ro.size;
          }
        });

        Widget? hudChrome;
        if (showExpandedBar && barFit != null) {
          hudChrome = Align(
            alignment: _alignmentFor(edge, _fraction.value, parentSize),
            child: Padding(
              padding: _edgeInset(edge),
              child: MouseRegion(
                onEnter: (_) => _onHudPointerEnter(),
                onExit: (_) => _onHudPointerExit(),
                child: Listener(
                  onPointerHover: (e) {
                    if (_openTarget != null) {
                      widget.ffi.inputModel.lastMousePos = e.position;
                    }
                  },
                  child: KeyedSubtree(
                    key: _hudRootKey,
                    child: AnimatedOpacity(
                      duration: HudTokens.fast,
                      opacity: _dragging.isTrue ? 0.0 : 1.0,
                      child: IgnorePointer(
                        ignoring: _dragging.isTrue,
                        child: _buildExpandedBar(
                          context: context,
                          palette: palette,
                          edge: edge,
                          snap: snap,
                          badges: badges,
                          fit: barFit,
                          parentSize: parentSize,
                          vis: vis,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        } else if (showCollapsedPill) {
          final isAutoHideResting =
              vis == HudVisibilityState.expandedTransient;
          hudChrome = Align(
            alignment: _alignmentFor(edge, _fraction.value, parentSize),
            child: Padding(
              padding: _edgeInset(edge),
              child: MouseRegion(
                onEnter: (_) => _onHudPointerEnter(
                  expandRestingAutoHide: isAutoHideResting,
                ),
                onExit: (_) => _onHudPointerExit(),
                child: KeyedSubtree(
                  key: _hudRootKey,
                  child: AnimatedOpacity(
                    duration: HudTokens.fast,
                    opacity: _dragging.isTrue ? 0.0 : 1.0,
                    child: IgnorePointer(
                      ignoring: _dragging.isTrue,
                      child: _buildCollapsedPill(
                        context: context,
                        palette: palette,
                        edge: edge,
                        snap: snap,
                        badges: badges,
                        parentSize: parentSize,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
        }

        final needsHotZone = (vis == HudVisibilityState.expandedTransient ||
                vis == HudVisibilityState.zenHidden) &&
            !_dragging.isTrue &&
            !_hasOpenSurface;

        final hotThickness = (vis == HudVisibilityState.zenHidden && !_zenPeeking)
            ? _zenPeekZonePx
            : _autoHidePeekZonePx;

        return Stack(
          key: _surfaceKey,
          fit: StackFit.expand,
          children: [
            // Edge proximity sensor for AutoHide (72px) and Zen (10px -> 72px).
            // Uses translucent MouseRegion + IgnorePointer so clicks and cursor
            // pass 100% untouched to the remote canvas below.
            if (needsHotZone)
              _buildEdgePeekHotZone(edge, hotThickness, parentSize),

            // Zen edge colored beacon when fully hidden.
            if (showZenBeacon) _buildZenBeacon(edge, badges, palette),

            // First-entry Zen restore hint banner.
            if (_showZenHint && showZenBeacon)
              _buildZenEscapeHint(palette, edge),

            // Light-dismiss backdrop when a Tier 2 Popover is open.
            // Kept opaque so hover/clicks do not leak to the remote canvas or
            // steal focus back to RawKeyFocusScope on Windows.
            if (_openTarget != null)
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

            // Tier 2 non-modal Popover surface (clamped 8px inside canvas).
            if (_openTarget != null)
              _buildTier2Popover(context, palette, edge, snap, badges, parentSize),

            // Tier 1 HUD Bar or Collapsed Pill (above backdrop so hover-switch
            // and direct toolbar actions work while a popover is open).
            if (hudChrome != null) hudChrome,

            // 4-edge snap zones + ghost + floating drop label while dragging.
            if (_dragging.isTrue) _buildDragSnapOverlay(palette, parentSize),

            // Tier 3 Searchable Command Palette Overlay.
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

  // ── Edge Peek Sensor, Zen Beacon & First-Entry Hint ────────────────────────

  Widget _buildEdgePeekHotZone(
    HudDockEdge edge,
    double thickness,
    Size parentSize,
  ) {
    final horizMargin = math.min(64.0, parentSize.width * 0.15);
    final vertMargin = math.min(64.0, parentSize.height * 0.15);

    double? left;
    double? right;
    double? top;
    double? bottom;
    double? width;
    double? height;

    switch (edge) {
      case HudDockEdge.top:
        top = 0;
        left = horizMargin;
        right = horizMargin;
        height = thickness;
        break;
      case HudDockEdge.bottom:
        bottom = 0;
        left = horizMargin;
        right = horizMargin;
        height = thickness;
        break;
      case HudDockEdge.left:
        left = 0;
        top = vertMargin;
        bottom = vertMargin;
        width = thickness;
        break;
      case HudDockEdge.right:
        right = 0;
        top = vertMargin;
        bottom = vertMargin;
        width = thickness;
        break;
    }

    return Positioned(
      left: left,
      right: right,
      top: top,
      bottom: bottom,
      width: width,
      height: height,
      child: MouseRegion(
        cursor: MouseCursor.defer,
        opaque: false,
        hitTestBehavior: HitTestBehavior.translucent,
        onEnter: (_) => _onHotZoneEnter(),
        onHover: (_) => _onHotZoneEnter(),
        onExit: (_) => _onHotZoneExit(),
        child: const IgnorePointer(child: SizedBox.expand()),
      ),
    );
  }

  Widget _buildZenBeacon(
    HudDockEdge edge,
    List<ActiveStatusBadgeDescriptor> badges,
    HudSurfacePalette palette,
  ) {
    final horiz = isHorizontalHudEdge(edge);
    final alignment = {
      HudDockEdge.top: Alignment.topCenter,
      HudDockEdge.bottom: Alignment.bottomCenter,
      HudDockEdge.left: Alignment.centerLeft,
      HudDockEdge.right: Alignment.centerRight,
    }[edge]!;

    final margin = {
      HudDockEdge.top: const EdgeInsets.only(top: 4),
      HudDockEdge.bottom: const EdgeInsets.only(bottom: 4),
      HudDockEdge.left: const EdgeInsets.only(left: 4),
      HudDockEdge.right: const EdgeInsets.only(right: 4),
    }[edge]!;

    Widget content;
    if (badges.isEmpty) {
      content = Container(
        width: horiz ? 36 : 4,
        height: horiz ? 4 : 36,
        decoration: BoxDecoration(
          color: palette.fg.withOpacity(0.42),
          borderRadius: BorderRadius.circular(2),
        ),
      );
    } else {
      final dots = <Widget>[];
      final shown = badges.take(6).toList(growable: false);
      for (var i = 0; i < shown.length; i++) {
        if (i > 0) {
          dots.add(SizedBox(width: horiz ? 4 : 0, height: horiz ? 0 : 4));
        }
        final b = shown[i];
        final color = palette.toneFg(b.tone);
        dots.add(
          b.pulse
              ? HudBreathingDot(color: color, size: 6)
              : Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                  ),
                ),
        );
      }
      content = Flex(
        direction: horiz ? Axis.horizontal : Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        children: dots,
      );
    }

    return Align(
      alignment: alignment,
      child: Padding(
        padding: margin,
        child: Tooltip(
          message: translate('Show Toolbar'),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => _onHotZoneEnter(),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _restoreFromZen,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: badges.isEmpty ? (horiz ? 4 : 2) : 6,
                  vertical: badges.isEmpty ? (horiz ? 2 : 4) : 4,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withOpacity(0.28),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: palette.border,
                    width: 0.75,
                  ),
                ),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildZenEscapeHint(HudSurfacePalette palette, HudDockEdge edge) {
    final atTop = edge == HudDockEdge.bottom;
    return Align(
      alignment: atTop ? Alignment.topCenter : Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.only(
          top: atTop ? 24 : 0,
          bottom: atTop ? 0 : 24,
          left: 16,
          right: 16,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: HudGlassSurface(
            level: HudSurfaceLevel.glassStrong,
            borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
            padding: const EdgeInsets.only(left: 12, right: 6, top: 5, bottom: 5),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.info_outline, size: 15, color: palette.accent),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    translate(
                      'Toolbar hidden. Move pointer to the docked edge to reveal',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: palette.fg, fontSize: 12.5),
                  ),
                ),
                const SizedBox(width: 8),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: palette.accent,
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: _restoreFromZen,
                  child: Text(
                    translate('Restore'),
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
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

  // ── 4-Edge Snap Drop Zones Overlay ─────────────────────────────────────────

  Widget _buildDragSnapOverlay(HudSurfacePalette palette, Size parentSize) {
    return IgnorePointer(
      child: Obx(() {
        final pe = _previewEdge.value ?? _edge.value;
        final pf = _previewFraction.value ?? _fraction.value;
        final cursor = _dragCursorLocal.value;
        final multi = _multiEdgeEnabled.value;

        // Middle 60% of each edge while guaranteeing >= 64px corner exclusion.
        final hMargin = math.max(64.0, parentSize.width * 0.20);
        final vMargin = math.max(64.0, parentSize.height * 0.20);
        final safeHMargin = math.min(hMargin, parentSize.width * 0.35);
        final safeVMargin = math.min(vMargin, parentSize.height * 0.35);

        Widget snapZone(HudDockEdge zoneEdge) {
          final active = pe == zoneEdge;
          double? left;
          double? right;
          double? top;
          double? bottom;
          double? width;
          double? height;

          switch (zoneEdge) {
            case HudDockEdge.top:
              top = 8;
              left = safeHMargin;
              right = safeHMargin;
              height = 50;
              break;
            case HudDockEdge.bottom:
              bottom = 8;
              left = safeHMargin;
              right = safeHMargin;
              height = 50;
              break;
            case HudDockEdge.left:
              left = 8;
              top = safeVMargin;
              bottom = safeVMargin;
              width = 50;
              break;
            case HudDockEdge.right:
              right = 8;
              top = safeVMargin;
              bottom = safeVMargin;
              width = 50;
              break;
          }

          return Positioned(
            left: left,
            right: right,
            top: top,
            bottom: bottom,
            width: width,
            height: height,
            child: CustomPaint(
              painter: _HudSnapZonePainter(
                color: palette.accent,
                highlighted: active,
                radius: HudTokens.radiusLg,
              ),
            ),
          );
        }

        final previewSize = _sizeForEdge(pe, _dragHudSize ?? _hudSize.value);
        final ghost = Align(
          alignment: _alignmentFor(pe, pf, parentSize),
          child: Padding(
            padding: _edgeInset(pe),
            child: Container(
              width: previewSize.width,
              height: previewSize.height,
              decoration: BoxDecoration(
                color: palette.accent.withOpacity(0.18),
                borderRadius: BorderRadius.circular(HudTokens.radiusLg),
                border: Border.all(
                  color: palette.accent,
                  width: 1.5,
                ),
              ),
            ),
          ),
        );

        Widget? cursorLabel;
        if (cursor != null) {
          final labelText = translate(_dockReleaseLabelKey(pe));
          final dx = (cursor.dx - 70.0)
              .clamp(12.0, math.max(12.0, parentSize.width - 180.0))
              .toDouble();
          final dy = (cursor.dy - 44.0)
              .clamp(12.0, math.max(12.0, parentSize.height - 44.0))
              .toDouble();
          cursorLabel = Positioned(
            left: dx,
            top: dy,
            child: Material(
              type: MaterialType.transparency,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: palette.accent,
                  borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                  boxShadow: [
                    BoxShadow(
                      color: palette.shadow.withOpacity(0.45),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(
                      Icons.drag_indicator,
                      size: 14,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      labelText,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            snapZone(HudDockEdge.top),
            if (multi) ...[
              snapZone(HudDockEdge.bottom),
              snapZone(HudDockEdge.left),
              snapZone(HudDockEdge.right),
            ],
            ghost,
            if (cursorLabel != null) cursorLabel,
          ],
        );
      }),
    );
  }

  // ── Drag Grip ──────────────────────────────────────────────────────────────

  Widget _buildDragHandle(
    HudSurfacePalette palette,
    HudDockEdge edge,
    Size parentSize, {
    bool compact = false,
  }) {
    final horiz = isHorizontalHudEdge(edge);
    final w = horiz ? (compact ? 14.0 : 18.0) : (compact ? 28.0 : 36.0);
    final h = horiz ? (compact ? 28.0 : 36.0) : (compact ? 14.0 : 18.0);

    return Tooltip(
      message: translate('Drag to dock on any edge'),
      child: MouseRegion(
        cursor: SystemMouseCursors.grab,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) => _startDrag(d.globalPosition, parentSize, horiz),
          onPanUpdate: (d) => _updateDragPreview(d.globalPosition, parentSize),
          onPanEnd: (_) => _commitDrag(),
          onPanCancel: _commitDrag,
          child: _HudHoverBox(
            width: w,
            height: h,
            borderRadius: BorderRadius.circular(HudTokens.radiusXs),
            hoverColor: palette.hoverFill,
            child: Center(
              child: Icon(
                horiz ? Icons.drag_indicator : Icons.drag_handle,
                size: compact ? 13 : 15,
                color: palette.faintFg,
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ── Collapsed Pill (`CollapsedPill` & Resting `AutoHide`) ──────────────────

  Widget _buildCollapsedPill({
    required BuildContext context,
    required HudSurfacePalette palette,
    required HudDockEdge edge,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required Size parentSize,
  }) {
    final horiz = isHorizontalHudEdge(edge);
    final peerName = _peerDisplayName(snap);

    final children = <Widget>[
      _buildDragHandle(palette, edge, parentSize, compact: true),
      SizedBox(width: horiz ? 3 : 0, height: horiz ? 0 : 3),
      // Compact session status pill button (tap to expand).
      Tooltip(
        message: '$peerName · ${translate('Expand toolbar')}',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: _expandFromPill,
            hoverColor: palette.hoverFill,
            child: Container(
              height: 28,
              width: horiz ? null : 28,
              padding: horiz
                  ? const EdgeInsets.only(left: 8, right: 10)
                  : EdgeInsets.zero,
              alignment: Alignment.center,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: palette.successFg,
                      shape: BoxShape.circle,
                    ),
                  ),
                  if (horiz && parentSize.width >= 520) ...[
                    const SizedBox(width: 7),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 112),
                      child: Text(
                        peerName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.fg,
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
      if (badges.isNotEmpty) ...[
        SizedBox(width: horiz ? 3 : 0, height: horiz ? 0 : 3),
        HudActiveBadgesStrip(
          badges: badges,
          iconOnly: true,
          vertical: !horiz,
          maxVisible: horiz ? 5 : 4,
          onExitBadge: (b) =>
              exitHudBadgeWithUndo(context, b, run: _execCommand),
          onTapOverflowCount: _expandFromPill,
        ),
      ],
      if (!isMacOS && !isWebDesktop && snap.isFullscreen) ...[
        SizedBox(width: horiz ? 3 : 0, height: horiz ? 0 : 3),
        _buildPillCircleButton(
          palette: palette,
          icon: Icons.remove,
          tooltip: translate('Minimize'),
          onTap: _minimizeWindow,
        ),
      ],
      SizedBox(width: horiz ? 3 : 0, height: horiz ? 0 : 3),
      _buildPillCircleButton(
        palette: palette,
        icon: _collapseIcon(edge, true),
        tooltip: translate('Expand toolbar'),
        onTap: _expandFromPill,
      ),
      if (isWebDesktop) ...[
        SizedBox(width: horiz ? 3 : 0, height: horiz ? 0 : 3),
        _buildPillCircleButton(
          palette: palette,
          icon: Icons.link_off_rounded,
          tooltip: translate('Disconnect'),
          danger: true,
          onTap: () => _execCommand(kHudCommandDisconnect),
        ),
      ],
    ];

    return Material(
      type: MaterialType.transparency,
      child: HudGlassSurface(
        level: HudSurfaceLevel.glass,
        borderRadius: BorderRadius.circular(999),
        padding: const EdgeInsets.all(3),
        borderColor: badges.isNotEmpty
            ? palette.toneFg(badges.first.tone).withOpacity(0.45)
            : palette.border,
        child: Flex(
          direction: horiz ? Axis.horizontal : Axis.vertical,
          mainAxisSize: MainAxisSize.min,
          children: children,
        ),
      ),
    );
  }

  Widget _buildPillCircleButton({
    required HudSurfacePalette palette,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool danger = false,
  }) {
    final fg = danger ? palette.dangerFg : palette.mutedFg;
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          hoverColor: danger ? palette.dangerBg : palette.hoverFill,
          onTap: onTap,
          child: SizedBox(
            width: 28,
            height: 28,
            child: Icon(icon, size: 15, color: fg),
          ),
        ),
      ),
    );
  }

  // ── Tier 1 Expanded Frosted-Glass Toolbar ──────────────────────────────────

  Widget _buildExpandedBar({
    required BuildContext context,
    required HudSurfacePalette palette,
    required HudDockEdge edge,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required _DesktopBarFit fit,
    required Size parentSize,
    required HudVisibilityState vis,
  }) {
    final horiz = isHorizontalHudEdge(edge);
    final showDomainLabels = horiz && fit.level == 0;
    final compactBadges = !horiz || fit.level >= 2;
    final showSessionText = horiz && fit.level < 3;
    final showMiniTopology =
        snap.displaysCount > 1 && snap.supportsDisplaySwitchNow;
    final showVirtualDesktop = snap.supportsVirtualDesktopSwitch;
    final showMinimize = !isMacOS && !isWebDesktop && snap.isFullscreen;
    final isPinned = vis == HudVisibilityState.expandedPinned;
    final isZenPeeking = vis == HudVisibilityState.zenHidden;

    Widget sep() => horiz
        ? Container(
            width: 1,
            height: 20,
            margin: const EdgeInsets.symmetric(horizontal: 5),
            color: palette.border,
          )
        : Container(
            width: 20,
            height: 1,
            margin: const EdgeInsets.symmetric(vertical: 5),
            color: palette.border,
          );

    Widget gap() => SizedBox(width: horiz ? 2 : 0, height: horiz ? 0 : 2);

    final items = <Widget>[
      // 1. Drag Grip
      _buildDragHandle(palette, edge, parentSize),
      gap(),

      // 2. Session Chip (Avatar + Peer Name/ID -> Telemetry Popover)
      _buildSessionChip(
        palette: palette,
        snap: snap,
        showText: showSessionText,
      ),

      // 3. Tier 1 Active Status Badges (Dual-hit: body -> owner domain, x -> exit + 5s Undo)
      if (badges.isNotEmpty) ...[
        sep(),
        KeyedSubtree(
          key: _badgesStripKey,
          child: HudActiveBadgesStrip(
            badges: badges,
            compact: compactBadges,
            vertical: !horiz,
            maxVisible: horiz ? 6 : 3,
            onTapBadgeBody: (b) => _toggleDomain(
              b.ownerDomain,
              anchorKey: _badgesStripKey,
            ),
            onExitBadge: (b) =>
                exitHudBadgeWithUndo(context, b, run: _execCommand),
            onTapOverflowCount: _openPalette,
          ),
        ),
      ],

      // 4. Mini Monitor Topology (always-on clickable when remote has >1 displays)
      if (showMiniTopology) ...[
        sep(),
        _buildMiniTopologySlot(palette, snap, horiz),
      ],

      // 4b. Virtual Desktop / Spaces Switcher (macOS / Windows host)
      if (showVirtualDesktop) ...[
        sep(),
        _buildVirtualDesktopSlot(palette, snap, horiz),
      ],

      // 5. Main Domain Triggers (Display / Input / Channels / Tools / Collab)
      if (fit.visibleDomains.isNotEmpty || fit.overflowDomains.isNotEmpty)
        sep(),
      for (var i = 0; i < fit.visibleDomains.length; i++) ...[
        if (i > 0) gap(),
        _buildDomainButton(
          palette: palette,
          domain: fit.visibleDomains[i],
          showLabel: showDomainLabels,
          snap: snap,
          badges: badges,
        ),
      ],

      // 6. Priority+ Overflow Trigger (`More N`)
      if (fit.overflowDomains.isNotEmpty) ...[
        if (fit.visibleDomains.isNotEmpty) gap(),
        _buildOverflowButton(
          palette: palette,
          overflowDomains: fit.overflowDomains,
          snap: snap,
          badges: badges,
        ),
      ],

      // 7. Chrome Control Cluster (Search · Fullscreen · [Minimize] · Pin/Restore · Collapse)
      sep(),
      _buildChromeIconButton(
        palette: palette,
        icon: Icons.search,
        tooltip: translate('Command palette'),
        active: _paletteOpen,
        onTap: _openPalette,
      ),
      gap(),
      _buildChromeIconButton(
        palette: palette,
        icon: snap.isFullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
        tooltip:
            translate(snap.isFullscreen ? 'Exit Fullscreen' : 'Fullscreen'),
        active: snap.isFullscreen,
        onTap: () => _execCommand(kShortcutActionToggleFullscreen),
      ),
      if (showMinimize) ...[
        gap(),
        _buildChromeIconButton(
          palette: palette,
          icon: Icons.remove,
          tooltip: translate('Minimize'),
          onTap: _minimizeWindow,
        ),
      ],
      gap(),
      if (isZenPeeking)
        _buildChromeIconButton(
          palette: palette,
          icon: Icons.visibility_outlined,
          tooltip: translate('Show Toolbar'),
          active: true,
          onTap: _restoreFromZen,
        )
      else
        _buildChromeIconButton(
          palette: palette,
          icon: isPinned ? Icons.push_pin : Icons.push_pin_outlined,
          tooltip: translate(isPinned ? 'Unpin Toolbar' : 'Pin Toolbar'),
          active: isPinned,
          onTap: () {
            widget.state.switchPin();
            _syncSnapshot();
          },
        ),
      gap(),
      _buildChromeIconButton(
        palette: palette,
        icon: _collapseIcon(edge, false),
        tooltip: translate('Collapse toolbar'),
        onTap: () {
          _dismissSurfaces();
          widget.state.switchCollapse(widget.ffi.sessionId);
          _syncSnapshot();
        },
      ),

      // 8. Spatially Isolated End Zone (Security · Disconnect)
      sep(),
      if (snap.isDefaultConn) ...[
        _buildDomainButton(
          palette: palette,
          domain: CommandDomain.security,
          showLabel: showDomainLabels,
          snap: snap,
          badges: badges,
        ),
        gap(),
      ],
      _buildDisconnectButton(palette),
    ];

    return Material(
      type: MaterialType.transparency,
      child: HudGlassSurface(
        level: HudSurfaceLevel.glass,
        borderRadius: BorderRadius.circular(HudTokens.radiusLg),
        padding: const EdgeInsets.all(4),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: horiz ? HudTokens.barButton : 0,
            minWidth: horiz ? 0 : HudTokens.barButton,
          ),
          child: Flex(
            direction: horiz ? Axis.horizontal : Axis.vertical,
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: items,
          ),
        ),
      ),
    );
  }

  Widget _buildSessionChip({
    required HudSurfacePalette palette,
    required SessionCapabilitySnapshot snap,
    required bool showText,
  }) {
    final isOpen = _openTarget?.kind == _DesktopPopoverKind.session;
    final peerIcon = snap.peerPlatform == kPeerPlatformMacOS
        ? Icons.laptop_mac_outlined
        : snap.isPeerAndroid
            ? Icons.smartphone_outlined
            : Icons.desktop_windows_outlined;
    final title = _peerDisplayName(snap);
    final sub = _peerSubtitle(snap);

    final avatar = SizedBox(
      width: 26,
      height: 26,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.accent, const Color(0xFF8A63FF)],
              ),
              borderRadius: BorderRadius.circular(HudTokens.radiusSm),
            ),
            child: Icon(peerIcon, size: 14, color: Colors.white),
          ),
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: palette.successFg,
                shape: BoxShape.circle,
                border: Border.all(color: palette.glassStrong, width: 1.75),
              ),
            ),
          ),
        ],
      ),
    );

    return KeyedSubtree(
      key: _sessionChipKey,
      child: Tooltip(
        message: translate('Connection info & telemetry'),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            hoverColor: palette.hoverFill,
            splashColor: palette.pressFill,
            onTap: _toggleSessionPopover,
            child: AnimatedContainer(
              duration: HudTokens.fast,
              height: HudTokens.barButton,
              padding: EdgeInsets.only(
                left: 5,
                right: showText ? 10 : 5,
              ),
              decoration: BoxDecoration(
                color: isOpen ? palette.hoverFill : Colors.transparent,
                borderRadius: BorderRadius.circular(HudTokens.radiusMd),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  avatar,
                  if (showText) ...[
                    const SizedBox(width: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 130),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.fg,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              height: 1.15,
                            ),
                          ),
                          Text(
                            sub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.faintFg,
                              fontSize: 10.5,
                              fontFamily: HudTokens.monoFamily,
                              height: 1.15,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMiniTopologySlot(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
    bool horiz,
  ) {
    final shortcut = ShortcutDisplay.formatFor(kShortcutActionSwitchDisplayNext);
    final tipBase = translate('Switch display');
    final tooltip = (shortcut != null && shortcut.isNotEmpty)
        ? '$tipBase · $shortcut'
        : tipBase;

    final monitors = hudMonitorRectsOf(pi);
    if (monitors.length <= 1) {
      // Fallback before PeerInfo display rectangles populate.
      return Tooltip(
        message: tooltip,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            hoverColor: palette.hoverFill,
            onTap: () => _execCommand(kShortcutActionSwitchDisplayNext),
            child: SizedBox(
              width: horiz ? 56 : 36,
              height: 36,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.monitor_outlined, size: 15, color: palette.accent),
                  if (horiz) ...[
                    const SizedBox(width: 4),
                    Text(
                      snap.currentDisplay == kAllDisplayValue
                          ? '*'
                          : '${snap.currentDisplay + 1}/${snap.displaysCount}',
                      style: TextStyle(
                        color: palette.fg,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        fontFamily: HudTokens.monoFamily,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    final selected = snap.currentDisplay == kAllDisplayValue
        ? {for (var i = 0; i < monitors.length; i++) i}
        : {snap.currentDisplay};

    return Container(
      height: horiz ? HudTokens.barButton : null,
      width: horiz ? null : HudTokens.barButton,
      padding: EdgeInsets.symmetric(
        horizontal: horiz ? 8 : 5,
        vertical: horiz ? 8 : 6,
      ),
      alignment: Alignment.center,
      child: HudMiniMonitorTopology(
        monitors: monitors,
        selected: selected,
        size: horiz ? const Size(48, 20) : const Size(26, 30),
        onSelect: _selectMonitor,
        tooltip: tooltip,
      ),
    );
  }

  Widget _buildVirtualDesktopSlot(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
    bool horiz,
  ) {
    final overviewLabel = snap.peerPlatform == kPeerPlatformMacOS
        ? translate('Mission Control')
        : translate('Task View');

    Widget btn({
      required IconData icon,
      required String tooltip,
      required String commandId,
    }) {
      return Tooltip(
        message: tooltip,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusSm),
            hoverColor: palette.hoverFill,
            onTap: () => _execCommand(commandId),
            child: SizedBox(
              width: horiz ? 26 : 30,
              height: horiz ? 30 : 26,
              child: Icon(icon, size: 16, color: palette.fg),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: palette.hoverFill.withOpacity(0.45),
        borderRadius: BorderRadius.circular(HudTokens.radiusMd),
        border: Border.all(color: palette.border),
      ),
      child: Flex(
        direction: horiz ? Axis.horizontal : Axis.vertical,
        mainAxisSize: MainAxisSize.min,
        children: [
          btn(
            icon: Icons.chevron_left,
            tooltip: translate('Previous desktop'),
            commandId: kHudCommandDesktopPrev,
          ),
          btn(
            icon: Icons.grid_view_rounded,
            tooltip: overviewLabel,
            commandId: kHudCommandDesktopOverview,
          ),
          btn(
            icon: Icons.chevron_right,
            tooltip: translate('Next desktop'),
            commandId: kHudCommandDesktopNext,
          ),
        ],
      ),
    );
  }

  Widget _buildDomainButton({
    required HudSurfacePalette palette,
    required CommandDomain domain,
    required bool showLabel,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
  }) {
    final isOpen = _openTarget != null &&
        _openTarget!.matchesDomain(domain) &&
        !_openTarget!.viaOverflow;
    final dotTone = _domainDotTone(domain, snap, badges);
    final shortLabel =
        translate(SessionCommandRegistry.domainShortLabelKey(domain));
    final fullTitle = translate(SessionCommandRegistry.domainTitleKey(domain));
    final summary = SessionCommandRegistry.domainSummary(domain, snap);
    final tooltip = showLabel && domain != CommandDomain.security
        ? summary
        : '$fullTitle · $summary';
    final fg = isOpen ? palette.accent : palette.mutedFg;

    return KeyedSubtree(
      key: _domainKeys[domain],
      child: MouseRegion(
        onEnter: (_) => _onDomainHoverSwitch(domain),
        child: Tooltip(
          message: tooltip,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(HudTokens.radiusMd),
              hoverColor: palette.hoverFill,
              splashColor: palette.pressFill,
              onTap: () => _toggleDomain(domain),
              child: AnimatedContainer(
                duration: HudTokens.fast,
                height: HudTokens.barButton,
                constraints:
                    const BoxConstraints(minWidth: HudTokens.barButton),
                padding: EdgeInsets.symmetric(horizontal: showLabel ? 9 : 0),
                decoration: BoxDecoration(
                  color: isOpen ? palette.accentSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                ),
                child: Stack(
                  clipBehavior: Clip.none,
                  alignment: Alignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          SessionCommandRegistry.domainIcon(domain),
                          size: 17,
                          color: isOpen ? palette.accent : palette.fg,
                        ),
                        if (showLabel) ...[
                          const SizedBox(width: 7),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 150),
                            child: Text(
                              shortLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: isOpen ? palette.accent : fg,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (dotTone != null)
                      Positioned(
                        top: 6,
                        right: showLabel ? -3 : 6,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(
                            color: palette.toneFg(dotTone),
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: palette.glassStrong,
                                spreadRadius: 2,
                              ),
                            ],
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

  Widget _buildOverflowButton({
    required HudSurfacePalette palette,
    required List<CommandDomain> overflowDomains,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
  }) {
    final isOpen = _openTarget?.kind == _DesktopPopoverKind.overflow ||
        (_openTarget?.viaOverflow ?? false);
    ActiveBadgeTone? activeSpilledTone;
    for (final d in overflowDomains) {
      final t = _domainDotTone(d, snap, badges);
      if (t != null) {
        activeSpilledTone = t;
        break;
      }
    }
    final countBg = activeSpilledTone != null
        ? palette.toneFg(activeSpilledTone)
        : palette.accent;

    return KeyedSubtree(
      key: _overflowBtnKey,
      child: Tooltip(
        message: '${translate('More')} (${overflowDomains.length})',
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            hoverColor: palette.hoverFill,
            splashColor: palette.pressFill,
            onTap: _toggleOverflowPopover,
            child: AnimatedContainer(
              duration: HudTokens.fast,
              width: 42,
              height: HudTokens.barButton,
              decoration: BoxDecoration(
                color: isOpen ? palette.accentSoft : Colors.transparent,
                borderRadius: BorderRadius.circular(HudTokens.radiusMd),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Icon(
                    Icons.more_horiz,
                    size: 18,
                    color: isOpen ? palette.accent : palette.fg,
                  ),
                  Positioned(
                    top: 4,
                    right: 3,
                    child: Container(
                      constraints:
                          const BoxConstraints(minWidth: 15, minHeight: 15),
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: countBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        '${overflowDomains.length}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          height: 1.0,
                        ),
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
  }

  Widget _buildChromeIconButton({
    required HudSurfacePalette palette,
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return Tooltip(
      message: tooltip,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(HudTokens.radiusMd),
          hoverColor: palette.hoverFill,
          splashColor: palette.pressFill,
          onTap: onTap,
          child: AnimatedContainer(
            duration: HudTokens.fast,
            width: HudTokens.barButton,
            height: HudTokens.barButton,
            decoration: BoxDecoration(
              color: active ? palette.selectedFill : Colors.transparent,
              borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            ),
            child: Icon(
              icon,
              size: 17,
              color: active ? palette.fg : palette.mutedFg,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDisconnectButton(HudSurfacePalette palette) {
    return Tooltip(
      message: translate('Disconnect'),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(HudTokens.radiusMd),
          hoverColor: palette.dangerBg,
          splashColor: palette.dangerBg,
          onTap: () => _execCommand(kHudCommandDisconnect, dismissAfter: true),
          child: SizedBox(
            width: HudTokens.barButton,
            height: HudTokens.barButton,
            child: Icon(
              Icons.link_off_rounded,
              size: 17,
              color: palette.dangerFg,
            ),
          ),
        ),
      ),
    );
  }

  // ── Tier 2 Light-Dismiss Non-Modal Popover ─────────────────────────────────

  Rect? _localRectOf(GlobalKey? key) {
    if (key == null) return null;
    final surfaceBox = _surfaceKey.currentContext?.findRenderObject();
    final targetBox = key.currentContext?.findRenderObject();
    if (surfaceBox is RenderBox &&
        surfaceBox.hasSize &&
        targetBox is RenderBox &&
        targetBox.hasSize) {
      final topLeft =
          surfaceBox.globalToLocal(targetBox.localToGlobal(Offset.zero));
      return topLeft & targetBox.size;
    }
    return null;
  }

  GlobalKey? _anchorKeyForTarget(_DesktopPopoverTarget target) {
    if (target.customAnchorKey != null) return target.customAnchorKey;
    switch (target.kind) {
      case _DesktopPopoverKind.session:
        return _sessionChipKey;
      case _DesktopPopoverKind.overflow:
        return _overflowBtnKey;
      case _DesktopPopoverKind.domain:
        if (target.viaOverflow) return _overflowBtnKey;
        return _domainKeys[target.domain];
    }
  }

  double _targetPopoverWidth(_DesktopPopoverTarget target) {
    switch (target.kind) {
      case _DesktopPopoverKind.session:
        return 340.0;
      case _DesktopPopoverKind.overflow:
        return 316.0;
      case _DesktopPopoverKind.domain:
        return target.domain == CommandDomain.tools ? 388.0 : 372.0;
    }
  }

  Widget _buildTier2Popover(
    BuildContext context,
    HudSurfacePalette palette,
    HudDockEdge edge,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
    Size parentSize,
  ) {
    final target = _openTarget!;
    final barRect = _localRectOf(_hudRootKey);
    final anchorRect = _localRectOf(_anchorKeyForTarget(target)) ?? barRect;
    final scrollCtrl = _scrollControllerFor(target.scrollKey);

    Widget header;
    Widget body;
    EdgeInsets bodyPadding;

    switch (target.kind) {
      case _DesktopPopoverKind.session:
        header = _buildSessionPopoverHeader(palette, snap);
        body = _buildSessionPopoverBody(palette, snap);
        bodyPadding = const EdgeInsets.fromLTRB(14, 12, 14, 12);
        break;
      case _DesktopPopoverKind.overflow:
        header = _buildOverflowPopoverHeader(palette);
        body = _buildOverflowPopoverBody(palette, snap, badges);
        bodyPadding = const EdgeInsets.fromLTRB(14, 10, 14, 12);
        break;
      case _DesktopPopoverKind.domain:
        final domain = target.domain!;
        if (target.viaOverflow) {
          header = Stack(
            children: [
              HudDomainPopoverHeader(
                domain: domain,
                store: _store,
                onClose: _dismissSurfaces,
                padding: const EdgeInsets.fromLTRB(44, 14, 12, 12),
              ),
              Positioned(
                left: 8,
                top: 0,
                bottom: 1,
                child: Center(
                  child: IconButton(
                    tooltip: translate('Back'),
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 28, minHeight: 28),
                    onPressed: _toggleOverflowPopover,
                    icon: Icon(Icons.arrow_back_rounded, color: palette.fg),
                  ),
                ),
              ),
            ],
          );
        } else {
          header = HudDomainPopoverHeader(
            domain: domain,
            store: _store,
            onClose: _dismissSurfaces,
          );
        }
        body = HudDomainPopoverContent(
          domain: domain,
          id: widget.id,
          ffi: widget.ffi,
          store: _store,
          contextFactory: _buildCommandContext,
          overflowDomains: _lastOverflowDomains,
          onNavigateDomain: (d) => _toggleDomain(d, viaOverflow: true),
          onOpenCommandPalette: _openPalette,
        );
        bodyPadding = const EdgeInsets.fromLTRB(14, 12, 14, 12);
        break;
    }

    final popoverCard = Listener(
      onPointerHover: (e) => widget.ffi.inputModel.lastMousePos = e.position,
      child: MouseRegion(
        onEnter: (_) => _onHudPointerEnter(),
        onExit: (_) => _onHudPointerExit(),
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
            type: MaterialType.transparency,
            child: HudGlassSurface(
              level: HudSurfaceLevel.glassStrong,
              borderRadius: BorderRadius.circular(HudTokens.radiusXl),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  Flexible(
                    child: Scrollbar(
                      controller: scrollCtrl,
                      thumbVisibility: false,
                      child: SingleChildScrollView(
                        key: PageStorageKey<String>(
                            'hud_pop_${target.scrollKey}'),
                        controller: scrollCtrl,
                        padding: bodyPadding,
                        child: body,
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

    return CustomSingleChildLayout(
      delegate: _HudPopoverPositionDelegate(
        edge: edge,
        fraction: _fraction.value,
        targetWidth: _targetPopoverWidth(target),
        anchorRect: anchorRect,
        barRect: barRect,
      ),
      child: popoverCard,
    );
  }

  // ── Session Telemetry Popover (`会话芯片轻量遥测摘要浮层`) ────────────────────

  Widget _buildSessionPopoverHeader(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final peerIcon = snap.peerPlatform == kPeerPlatformMacOS
        ? Icons.laptop_mac_outlined
        : snap.isPeerAndroid
            ? Icons.smartphone_outlined
            : Icons.desktop_windows_outlined;
    final title = _peerDisplayName(snap);
    final showIdBadge = pi.hostname.trim().isNotEmpty;
    final user = pi.username.trim();
    final subParts = <String>[
      snap.peerPlatform,
      if (user.isNotEmpty) user,
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [palette.accent, const Color(0xFF8A63FF)],
              ),
              borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            ),
            child: Icon(peerIcon, size: 16, color: Colors.white),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.fg,
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (showIdBadge) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          widget.id,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.faintFg,
                            fontSize: 11,
                            fontFamily: HudTokens.monoFamily,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subParts.join(' · '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.mutedFg, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: translate('Close'),
            iconSize: 15,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: _dismissSurfaces,
            icon: Icon(Icons.close, color: palette.faintFg),
          ),
        ],
      ),
    );
  }

  String _currentResolutionLabel(SessionCapabilitySnapshot snap) {
    final displays = pi.displays;
    if (snap.currentDisplay != kAllDisplayValue &&
        snap.currentDisplay >= 0 &&
        snap.currentDisplay < displays.length) {
      final d = displays[snap.currentDisplay];
      return '${d.width}\u00d7${d.height}';
    }
    final rect = widget.ffi.ffiModel.rect;
    if (rect != null && rect.width > 0 && rect.height > 0) {
      return '${rect.width.toInt()}\u00d7${rect.height.toInt()}';
    }
    return '—';
  }

  Widget _buildSessionPopoverBody(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    return AnimatedBuilder(
      animation: Listenable.merge([
        widget.ffi.qualityMonitorModel,
        widget.ffi.ffiModel,
      ]),
      builder: (context, _) {
        final qm = widget.ffi.qualityMonitorModel.data;
        final ffiModel = widget.ffi.ffiModel;
        final resolution = _currentResolutionLabel(snap);
        final fpsRaw = qm.fps?.trim();
        final fps = (fpsRaw != null && fpsRaw.isNotEmpty) ? fpsRaw : '—';

        final delayRaw = qm.delay?.trim();
        final fpsZero = fpsRaw != null &&
            fpsRaw.replaceAll(' ', '').replaceAll('0', '').isEmpty;
        final delayNum = delayRaw != null ? int.tryParse(delayRaw) : null;
        final delayVal = delayRaw == null || delayRaw.isEmpty
            ? '—'
            : (fpsZero ? '0' : delayRaw);
        final delayColor = delayVal == '—'
            ? palette.fg
            : (delayNum != null && delayNum > 120
                ? palette.dangerFg
                : (delayNum != null && delayNum > 55
                    ? palette.warningFg
                    : palette.successFg));

        final codecRaw = qm.codecFormat?.trim();
        final codec = (codecRaw != null && codecRaw.isNotEmpty)
            ? codecRaw
            : (snap.activeCodecFormat?.trim().isNotEmpty == true
                ? snap.activeCodecFormat!
                : snap.codecPreference.toUpperCase());
        final chromaRaw = qm.chroma?.trim();
        final chroma = (chromaRaw != null && chromaRaw.isNotEmpty)
            ? chromaRaw
            : (snap.trueColor ? '4:4:4' : '4:2:0');

        final speed = qm.speed?.trim();
        final bitrate = qm.targetBitrate?.trim();
        final hasBandwidthRow = (speed != null && speed.isNotEmpty) ||
            (bitrate != null && bitrate.isNotEmpty);

        final secure = ffiModel.secure;
        final direct = ffiModel.direct;
        final connTitle = (secure != null && direct != null)
            ? getConnectionText(
                secure,
                direct,
                ffiModel.cachedPeerData.streamType,
              )
            : translate('Connection');
        final connSub = <String>[
          snap.peerPlatform,
          if (snap.peerVersion.isNotEmpty) 'v${snap.peerVersion}',
        ].join(' · ');

        final fpDesc = SessionCommandRegistry.byId(kHudCommandCopyFingerprint);
        final showFp = fpDesc != null && fpDesc.evaluate(snap).isAvailable;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            // 2x2 Primary Telemetry Grid: Resolution / FPS / Latency / Codec
            Row(
              children: [
                Expanded(
                  child: _telemetryTile(
                    palette: palette,
                    label: translate('Resolution'),
                    value: resolution,
                    accentColor: palette.accent,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _telemetryTile(
                    palette: palette,
                    label: translate('FPS'),
                    value: fps,
                    unit: fps == '—' ? null : 'fps',
                    accentColor: palette.accent,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: _telemetryTile(
                    palette: palette,
                    label: translate('Latency'),
                    value: delayVal,
                    unit: delayVal == '—' ? null : 'ms',
                    valueColor: delayColor,
                    accentColor: delayColor,
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: _telemetryTile(
                    palette: palette,
                    label: translate('Codec'),
                    value: codec,
                    unit: chroma,
                    accentColor: palette.channelFg,
                  ),
                ),
              ],
            ),
            if (hasBandwidthRow) ...[
              const SizedBox(height: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                decoration: BoxDecoration(
                  color: palette.subtleFill,
                  borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                ),
                child: Row(
                  children: [
                    Icon(Icons.speed_outlined,
                        size: 14, color: palette.mutedFg),
                    const SizedBox(width: 6),
                    Text(
                      '${translate('Speed')}: ${speed?.isNotEmpty == true ? speed : '—'}',
                      style: TextStyle(
                        color: palette.mutedFg,
                        fontSize: 11.5,
                        fontFamily: HudTokens.monoFamily,
                      ),
                    ),
                    const Spacer(),
                    if (bitrate != null && bitrate.isNotEmpty)
                      Text(
                        '${translate('Target bitrate')}: ${bitrate}kb',
                        style: TextStyle(
                          color: palette.faintFg,
                          fontSize: 11,
                          fontFamily: HudTokens.monoFamily,
                        ),
                      ),
                  ],
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Divider(height: 1, thickness: 1, color: palette.border),
            ),

            // Connection security & transport summary
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                children: [
                  Container(
                    width: 28,
                    height: 28,
                    decoration: BoxDecoration(
                      color: (direct == true)
                          ? palette.successBg
                          : palette.subtleFill,
                      borderRadius: BorderRadius.circular(HudTokens.radiusSm),
                    ),
                    child: Icon(
                      secure == true
                          ? Icons.enhanced_encryption_outlined
                          : Icons.link_outlined,
                      size: 15,
                      color: (direct == true)
                          ? palette.successFg
                          : palette.mutedFg,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          connTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.fg,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        if (connSub.isNotEmpty)
                          Text(
                            connSub,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.faintFg,
                              fontSize: 11,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),

            // Quick toggle: Show quality monitor
            InkWell(
              borderRadius: BorderRadius.circular(HudTokens.radiusMd),
              onTap: () => _execCommand(kShortcutActionToggleQualityMonitor),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: palette.subtleFill,
                        borderRadius: BorderRadius.circular(HudTokens.radiusSm),
                      ),
                      child: Icon(
                        Icons.analytics_outlined,
                        size: 15,
                        color: snap.showQualityMonitor
                            ? palette.accent
                            : palette.mutedFg,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        translate('Show quality monitor'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.fg, fontSize: 13),
                      ),
                    ),
                    HudSwitch(
                      value: snap.showQualityMonitor,
                      onChanged: (_) =>
                          _execCommand(kShortcutActionToggleQualityMonitor),
                    ),
                  ],
                ),
              ),
            ),

            // Quick action: Copy Fingerprint
            if (showFp)
              InkWell(
                borderRadius: BorderRadius.circular(HudTokens.radiusMd),
                onTap: () =>
                    _execCommand(kHudCommandCopyFingerprint, dismissAfter: true),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                  child: Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: palette.subtleFill,
                          borderRadius:
                              BorderRadius.circular(HudTokens.radiusSm),
                        ),
                        child: Icon(
                          Icons.fingerprint,
                          size: 15,
                          color: palette.mutedFg,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          translate('Copy Fingerprint'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: palette.fg, fontSize: 13),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right,
                        size: 16,
                        color: palette.faintFg,
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _telemetryTile({
    required HudSurfacePalette palette,
    required String label,
    required String value,
    String? unit,
    Color? valueColor,
    required Color accentColor,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: palette.subtleFill,
        borderRadius: BorderRadius.circular(HudTokens.radiusMd),
        border: Border.all(color: palette.border.withOpacity(0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  color: accentColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.faintFg,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: valueColor ?? palette.fg,
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    fontFamily: HudTokens.monoFamily,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (unit != null && unit.isNotEmpty) ...[
                const SizedBox(width: 4),
                Text(
                  unit,
                  maxLines: 1,
                  style: TextStyle(
                    color: palette.faintFg,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w500,
                    fontFamily: HudTokens.monoFamily,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  // ── Overflow Popover (`更多 N` — Spilled Domains + Live Summaries) ──────────

  Widget _buildOverflowPopoverHeader(HudSurfacePalette palette) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: palette.border)),
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: palette.subtleFill,
              borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            ),
            child: Icon(Icons.more_horiz, size: 17, color: palette.fg),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  translate('More'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  translate('Overflow domains'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: palette.mutedFg, fontSize: 12),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: translate('Close'),
            iconSize: 15,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
            onPressed: _dismissSurfaces,
            icon: Icon(Icons.close, color: palette.faintFg),
          ),
        ],
      ),
    );
  }

  Widget _buildOverflowPopoverBody(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
    List<ActiveStatusBadgeDescriptor> badges,
  ) {
    final live = snap.isRecording ||
        snap.voiceCallStatus == VoiceCallStatus.connected;

    return HudLiveTicker(
      active: live,
      builder: (context, now) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final d in _lastOverflowDomains)
              _buildOverflowDomainRow(
                palette: palette,
                domain: d,
                snap: snap,
                badges: badges,
                now: now,
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Icon(Icons.info_outline, size: 12, color: palette.faintFg),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    translate(
                      'Returns to toolbar automatically when window widens',
                    ),
                    style: TextStyle(
                      color: palette.faintFg,
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _buildOverflowDomainRow({
    required HudSurfacePalette palette,
    required CommandDomain domain,
    required SessionCapabilitySnapshot snap,
    required List<ActiveStatusBadgeDescriptor> badges,
    required DateTime now,
  }) {
    final dotTone = _domainDotTone(domain, snap, badges);
    final summary = SessionCommandRegistry.domainSummary(domain, snap, now: now);

    Widget? activeChip;
    if (dotTone != null) {
      final (bg, fg, _) = palette.toneColors(dotTone);
      activeChip = Container(
        margin: const EdgeInsets.only(left: 6),
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(5),
        ),
        child: Text(
          translate('Active'),
          style: TextStyle(
            color: fg,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(HudTokens.radiusMd),
          hoverColor: palette.hoverFill,
          onTap: () => _toggleDomain(domain, viaOverflow: true),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: palette.subtleFill,
                    borderRadius: BorderRadius.circular(HudTokens.radiusSm),
                  ),
                  child: Icon(
                    SessionCommandRegistry.domainIcon(domain),
                    size: 16,
                    color: dotTone != null
                        ? palette.toneFg(dotTone)
                        : palette.accent,
                  ),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              translate(
                                SessionCommandRegistry.domainTitleKey(domain),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.fg,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                          if (activeChip != null) activeChip,
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        summary,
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
                Icon(Icons.chevron_right, size: 16, color: palette.faintFg),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Single-pass popover positioning delegate that anchors to the active toolbar
/// button while clamping >= 8px inside all four canvas edges.
class _HudPopoverPositionDelegate extends SingleChildLayoutDelegate {
  static const double _canvasMargin = 8.0;
  static const double _barGap = 8.0;

  final HudDockEdge edge;
  final double fraction;
  final double targetWidth;
  final Rect? anchorRect;
  final Rect? barRect;

  const _HudPopoverPositionDelegate({
    required this.edge,
    required this.fraction,
    required this.targetWidth,
    required this.anchorRect,
    required this.barRect,
  });

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final size = constraints.biggest;
    final availW = math.max(0.0, size.width - _canvasMargin * 2);
    final w = math.min(targetWidth, availW);

    double maxH;
    switch (edge) {
      case HudDockEdge.top:
        final topY = (barRect?.bottom ?? 56.0) + _barGap;
        maxH = math.max(120.0, size.height - topY - _canvasMargin);
        break;
      case HudDockEdge.bottom:
        final bottomLimit = (barRect?.top ?? (size.height - 56.0)) - _barGap;
        maxH = math.max(120.0, bottomLimit - _canvasMargin);
        break;
      case HudDockEdge.left:
      case HudDockEdge.right:
        maxH = math.max(120.0, size.height - _canvasMargin * 2);
        break;
    }
    maxH = math.min(580.0, math.min(maxH, math.max(0.0, size.height - 16.0)));

    return BoxConstraints(
      minWidth: math.min(260.0, w),
      maxWidth: w,
      maxHeight: maxH,
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final maxX = math.max(_canvasMargin, size.width - childSize.width - _canvasMargin);
    final maxY = math.max(_canvasMargin, size.height - childSize.height - _canvasMargin);

    switch (edge) {
      case HudDockEdge.top: {
        final cx = anchorRect?.center.dx ?? (size.width * fraction);
        final dx = (cx - childSize.width / 2).clamp(_canvasMargin, maxX);
        final dy = ((barRect?.bottom ?? 56.0) + _barGap)
            .clamp(_canvasMargin, maxY);
        return Offset(dx, dy);
      }
      case HudDockEdge.bottom: {
        final cx = anchorRect?.center.dx ?? (size.width * fraction);
        final dx = (cx - childSize.width / 2).clamp(_canvasMargin, maxX);
        final desiredY =
            (barRect?.top ?? (size.height - 56.0)) - _barGap - childSize.height;
        final dy = desiredY.clamp(_canvasMargin, maxY);
        return Offset(dx, dy);
      }
      case HudDockEdge.left: {
        final dx = ((barRect?.right ?? 56.0) + _barGap)
            .clamp(_canvasMargin, maxX);
        final desiredY =
            (anchorRect?.top ?? (size.height * fraction)) - 10.0;
        final dy = desiredY.clamp(_canvasMargin, maxY);
        return Offset(dx, dy);
      }
      case HudDockEdge.right: {
        final desiredX =
            (barRect?.left ?? (size.width - 56.0)) - _barGap - childSize.width;
        final dx = desiredX.clamp(_canvasMargin, maxX);
        final desiredY =
            (anchorRect?.top ?? (size.height * fraction)) - 10.0;
        final dy = desiredY.clamp(_canvasMargin, maxY);
        return Offset(dx, dy);
      }
    }
  }

  @override
  bool shouldRelayout(covariant _HudPopoverPositionDelegate oldDelegate) {
    return oldDelegate.edge != edge ||
        oldDelegate.fraction != fraction ||
        oldDelegate.targetWidth != targetWidth ||
        oldDelegate.anchorRect != anchorRect ||
        oldDelegate.barRect != barRect;
  }
}

/// Renders a translucent snap zone with a dashed outline (inactive) or solid
/// accent outline (nearest edge during drag).
class _HudSnapZonePainter extends CustomPainter {
  final Color color;
  final bool highlighted;
  final double radius;

  const _HudSnapZonePainter({
    required this.color,
    required this.highlighted,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = color.withOpacity(highlighted ? 0.20 : 0.06);
    canvas.drawRRect(rrect, fill);

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..color = highlighted ? color : color.withOpacity(0.48);

    if (highlighted) {
      canvas.drawRRect(rrect, stroke);
      return;
    }

    final path = Path()..addRRect(rrect);
    const dashLen = 6.0;
    const gapLen = 5.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = math.min(distance + dashLen, metric.length);
        canvas.drawPath(metric.extractPath(distance, end), stroke);
        distance += dashLen + gapLen;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HudSnapZonePainter oldDelegate) {
    return oldDelegate.color != color ||
        oldDelegate.highlighted != highlighted ||
        oldDelegate.radius != radius;
  }
}

class _HudHoverBox extends StatefulWidget {
  final double width;
  final double height;
  final BorderRadius borderRadius;
  final Color hoverColor;
  final Widget child;

  const _HudHoverBox({
    required this.width,
    required this.height,
    required this.borderRadius,
    required this.hoverColor,
    required this.child,
  });

  @override
  State<_HudHoverBox> createState() => _HudHoverBoxState();
}

class _HudHoverBoxState extends State<_HudHoverBox> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: HudTokens.fast,
        width: widget.width,
        height: widget.height,
        decoration: BoxDecoration(
          color: _hover ? widget.hoverColor : Colors.transparent,
          borderRadius: widget.borderRadius,
        ),
        child: widget.child,
      ),
    );
  }
}
