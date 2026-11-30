import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/remote_input.dart';

enum GestureState {
  none,
  oneFingerPan,
  twoFingerScale,
  threeFingerVerticalDrag
}

enum TwoFingerGestureIntent {
  undecided,
  zoom,
  scroll,
}

class TwoFingerGestureIntentResolver {
  static const double kZoomScaleThreshold = 0.08;
  static const double kZoomSpanThreshold = 10.0;
  static const double kScrollTouchSlop = 8.0;
  static const double kScrollDistanceThreshold = 12.0;
  static const double kAnchoredFingerThreshold = 4.0;
  static const double kScrollSpanRatioLimit = 0.75;

  TwoFingerGestureIntent _intent = TwoFingerGestureIntent.undecided;
  Offset _accumulatedDelta = Offset.zero;
  double _scrollIntegral = 0;

  bool _hasPointers = false;
  Offset _start0 = Offset.zero;
  Offset _start1 = Offset.zero;
  Offset _prev0 = Offset.zero;
  Offset _prev1 = Offset.zero;
  double _startSpan = 0;
  double _lastSpan = 0;
  double _lastFallbackScale = 1.0;
  double _diffScale = 1.0;
  Offset? _zoomFocus;

  TwoFingerGestureIntent get intent => _intent;
  double get diffScale => _diffScale;
  Offset? get zoomFocus => _zoomFocus;

  void reset() {
    _intent = TwoFingerGestureIntent.undecided;
    _accumulatedDelta = Offset.zero;
    _scrollIntegral = 0;
    _hasPointers = false;
    _start0 = Offset.zero;
    _start1 = Offset.zero;
    _prev0 = Offset.zero;
    _prev1 = Offset.zero;
    _startSpan = 0;
    _lastSpan = 0;
    _lastFallbackScale = 1.0;
    _diffScale = 1.0;
    _zoomFocus = null;
  }

  void start(Offset pointer0, Offset pointer1) {
    _hasPointers = true;
    _start0 = pointer0;
    _start1 = pointer1;
    _prev0 = pointer0;
    _prev1 = pointer1;
    _startSpan = (pointer1 - pointer0).distance;
    _lastSpan = _startSpan;
    _diffScale = 1.0;
    _zoomFocus = null;
  }

  int update({
    required double scale,
    required Offset focalPointDelta,
    Offset? pointer0,
    Offset? pointer1,
  }) {
    _diffScale = 1.0;
    if (pointer0 != null && pointer1 != null) {
      return _updateWithPointers(pointer0, pointer1);
    }
    return _updateFallback(scale, focalPointDelta);
  }

  int _updateWithPointers(Offset cur0, Offset cur1) {
    if (!_hasPointers) {
      start(cur0, cur1);
      return 0;
    }

    final double curSpan = (cur1 - cur0).distance;
    if (_intent == TwoFingerGestureIntent.undecided) {
      final Offset v0 = cur0 - _start0;
      final Offset v1 = cur1 - _start1;
      if (v0 == Offset.zero || v1 == Offset.zero) {
        if (cur0 == _prev0 && cur1 == _prev1) {
          return 0;
        }
        final bool firstSinglePointerUpdate =
            _prev0 == _start0 && _prev1 == _start1;
        _prev0 = cur0;
        _prev1 = cur1;
        if (firstSinglePointerUpdate) {
          return 0;
        }
      }
      final double dot = v0.dx * v1.dx + v0.dy * v1.dy;
      final double deltaSpan = (curSpan - _startSpan).abs();
      final double minDist =
          v0.distance < v1.distance ? v0.distance : v1.distance;
      final double parallelTravel = ((v0 + v1) / 2).distance;

      final bool spanChanged = deltaSpan >= kZoomSpanThreshold ||
          (deltaSpan >= kScrollTouchSlop &&
              _startSpan > 0 &&
              (curSpan / _startSpan - 1.0).abs() >= kZoomScaleThreshold);
      final bool asymmetricPinch = minDist < kAnchoredFingerThreshold &&
          deltaSpan >= kZoomSpanThreshold;
      if (spanChanged &&
          (dot <= 0 || deltaSpan >= parallelTravel || asymmetricPinch)) {
        _intent = TwoFingerGestureIntent.zoom;
        _lastSpan = curSpan;
        _diffScale = 1.0;
        _zoomFocus = (cur0 + cur1) / 2;
        _prev0 = cur0;
        _prev1 = cur1;
        return 0;
      }

      final double absDy0 = v0.dy.abs();
      final double absDy1 = v1.dy.abs();
      final double minAbsDy = absDy0 < absDy1 ? absDy0 : absDy1;
      final double avgParallelTravel = (absDy0 + absDy1) / 2;
      if (v0.dy * v1.dy > 0 &&
          dot > 0 &&
          (v0.dy + v1.dy).abs() >= (v0.dx + v1.dx).abs() &&
          minAbsDy >= kScrollTouchSlop &&
          deltaSpan < kScrollSpanRatioLimit * avgParallelTravel) {
        _intent = TwoFingerGestureIntent.scroll;
        _prev0 = cur0;
        _prev1 = cur1;
        return _consumeScroll((v0.dy + v1.dy) / 2);
      }
      return 0;
    }

    if (_intent == TwoFingerGestureIntent.scroll) {
      final Offset d0 = cur0 - _prev0;
      final Offset d1 = cur1 - _prev1;
      if (d0 == Offset.zero || d1 == Offset.zero) {
        return 0;
      }
      final double dot = d0.dx * d1.dx + d0.dy * d1.dy;
      _prev0 = cur0;
      _prev1 = cur1;
      if (d0.dy * d1.dy < 0 || dot <= 0) {
        return 0;
      }
      return _consumeScroll((d0.dy + d1.dy) / 2);
    }

    if (_intent == TwoFingerGestureIntent.zoom) {
      if (_lastSpan > 0 && curSpan > 0) {
        _diffScale = curSpan / _lastSpan;
        _lastSpan = curSpan;
      } else if (curSpan > 0) {
        _lastSpan = curSpan;
      }
      _zoomFocus = (cur0 + cur1) / 2;
      _prev0 = cur0;
      _prev1 = cur1;
      return 0;
    }

    return 0;
  }

  int _updateFallback(double scale, Offset focalPointDelta) {
    if (_intent == TwoFingerGestureIntent.undecided) {
      _accumulatedDelta += focalPointDelta;
      if ((scale - 1.0).abs() >= kZoomScaleThreshold) {
        _intent = TwoFingerGestureIntent.zoom;
        _lastFallbackScale = scale > 0 ? scale : 1.0;
        return 0;
      }
      if (_accumulatedDelta.dy.abs() >= kScrollDistanceThreshold &&
          _accumulatedDelta.dy.abs() >= _accumulatedDelta.dx.abs()) {
        _intent = TwoFingerGestureIntent.scroll;
        return _consumeScroll(_accumulatedDelta.dy);
      }
      return 0;
    }
    if (_intent == TwoFingerGestureIntent.scroll) {
      return _consumeScroll(focalPointDelta.dy);
    }
    if (_intent == TwoFingerGestureIntent.zoom) {
      if (_lastFallbackScale > 0 && scale > 0) {
        _diffScale = scale / _lastFallbackScale;
        _lastFallbackScale = scale;
      }
    }
    return 0;
  }

  int _consumeScroll(double dy) {
    _scrollIntegral += dy / 4;
    if (_scrollIntegral > 1) {
      _scrollIntegral = 0;
      return 1;
    } else if (_scrollIntegral < -1) {
      _scrollIntegral = 0;
      return -1;
    }
    return 0;
  }
}

class CustomTouchGestureRecognizer extends ScaleGestureRecognizer {
  CustomTouchGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        ) {
    _init();
  }

  // oneFingerPan
  GestureDragStartCallback? onOneFingerPanStart;
  GestureDragUpdateCallback? onOneFingerPanUpdate;
  GestureDragEndCallback? onOneFingerPanEnd;
  GestureDragCancelCallback? onOneFingerPanCancel;

  // twoFingerScale : scale + pan event
  GestureScaleStartCallback? onTwoFingerScaleStart;
  GestureScaleUpdateCallback? onTwoFingerScaleUpdate;
  GestureScaleEndCallback? onTwoFingerScaleEnd;
  VoidCallback? onTwoFingerScaleCancel;

  // threeFingerVerticalDrag
  GestureDragStartCallback? onThreeFingerVerticalDragStart;
  GestureDragUpdateCallback? onThreeFingerVerticalDragUpdate;
  GestureDragEndCallback? onThreeFingerVerticalDragEnd;

  var _currentState = GestureState.none;
  bool _ended = false;
  Timer? _debounceTimer;
  Timer? _resetTimer;
  final Map<int, Offset> _activePointers = <int, Offset>{};
  (int, int)? _trackedTwoFingerIds;
  (Offset, Offset)? _initialTwoFingerPositions;

  (Offset, Offset)? get currentTwoFingerPositions {
    if (_activePointers.length != 2) {
      return null;
    }
    final ids = _activePointers.keys.toList()..sort();
    return (_activePointers[ids[0]]!, _activePointers[ids[1]]!);
  }

  (Offset, Offset)? get initialTwoFingerPositions => _initialTwoFingerPositions;

  void _syncTwoFingerTracking() {
    if (_activePointers.length == 2) {
      final ids = _activePointers.keys.toList()..sort();
      final pair = (ids[0], ids[1]);
      if (_trackedTwoFingerIds != pair) {
        _trackedTwoFingerIds = pair;
        _initialTwoFingerPositions = (
          _activePointers[pair.$1]!,
          _activePointers[pair.$2]!,
        );
      }
    } else {
      _trackedTwoFingerIds = null;
      _initialTwoFingerPositions = null;
    }
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _activePointers[event.pointer] = event.localPosition;
    _syncTwoFingerTracking();
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerDownEvent || event is PointerMoveEvent) {
      _activePointers[event.pointer] = event.localPosition;
      _syncTwoFingerTracking();
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _activePointers.remove(event.pointer);
      _syncTwoFingerTracking();
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _debounceTimer?.cancel();
    _activePointers.clear();
    _trackedTwoFingerIds = null;
    _initialTwoFingerPositions = null;
    super.didStopTrackingLastPointer(pointer);
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _resetTimer?.cancel();
    _activePointers.clear();
    _trackedTwoFingerIds = null;
    _initialTwoFingerPositions = null;
    super.dispose();
  }

  void _init() {
    debugPrint("CustomTouchGestureRecognizer init");
    // onStart = (d) {};
    onUpdate = (d) {
      _debounceTimer?.cancel();
      if (d.pointerCount == 1 &&
          (_currentState != GestureState.oneFingerPan || _ended)) {
        onOneFingerStartDebounce(d);
      } else if (d.pointerCount == 2 &&
          (_currentState != GestureState.twoFingerScale || _ended)) {
        onTwoFingerStartDebounce(d);
      } else if (d.pointerCount == 3 &&
          (_currentState != GestureState.threeFingerVerticalDrag || _ended)) {
        _resetTimer?.cancel();
        if (_currentState == GestureState.oneFingerPan && !_ended) {
          onOneFingerPanCancel?.call();
        }
        _currentState = GestureState.threeFingerVerticalDrag;
        _ended = false;
        if (onThreeFingerVerticalDragStart != null) {
          onThreeFingerVerticalDragStart!(
              DragStartDetails(globalPosition: d.localFocalPoint));
        }
        debugPrint("start threeFingerScale");
      }
      if (_currentState != GestureState.none && !_ended) {
        switch (_currentState) {
          case GestureState.oneFingerPan:
            if (onOneFingerPanUpdate != null) {
              onOneFingerPanUpdate!(_getDragUpdateDetails(d));
            }
            break;
          case GestureState.twoFingerScale:
            if (onTwoFingerScaleUpdate != null) {
              onTwoFingerScaleUpdate!(d);
            }
            break;
          case GestureState.threeFingerVerticalDrag:
            if (onThreeFingerVerticalDragUpdate != null) {
              onThreeFingerVerticalDragUpdate!(_getDragUpdateDetails(d));
            }
            break;
          default:
            break;
        }
        return;
      }
    };
    onEnd = (d) {
      debugPrint("ScaleGestureRecognizer onEnd");
      _debounceTimer?.cancel();
      if (_ended) {
        return;
      }
      // end
      switch (_currentState) {
        case GestureState.oneFingerPan:
          if (d.pointerCount >= 2) {
            debugPrint("OneFingerState.pan onCancel");
            if (onOneFingerPanCancel != null) {
              onOneFingerPanCancel!();
            }
          } else {
            debugPrint("OneFingerState.pan onEnd");
            if (onOneFingerPanEnd != null) {
              onOneFingerPanEnd!(_getDragEndDetails(d));
            }
          }
          break;
        case GestureState.twoFingerScale:
          debugPrint("TwoFingerState.scale onEnd");
          if (onTwoFingerScaleEnd != null) {
            onTwoFingerScaleEnd!(d);
          }
          if (isSpecialHoldDragActive) {
            // If we are in special drag mode, we need to reset the state.
            // Otherwise, the next `onTwoFingerScaleUpdate()` will handle a wrong `focalPoint`.
            _currentState = GestureState.none;
            return;
          }
          break;
        case GestureState.threeFingerVerticalDrag:
          debugPrint("ThreeFingerState.vertical onEnd");
          if (onThreeFingerVerticalDragEnd != null) {
            onThreeFingerVerticalDragEnd!(_getDragEndDetails(d));
          }
          break;
        default:
          break;
      }
      _ended = true;
      if (d.pointerCount == 0) {
        _currentState = GestureState.none;
        return;
      }
      _resetTimer = Timer(Duration(milliseconds: 200), () {
        _currentState = GestureState.none;
      });
    };
  }

  // FIXME: This debounce logic is not working properly.
  // If we move our finger very fast, we won't be able to detect the "oneFingerPan" event sometimes.
  void onOneFingerStartDebounce(ScaleUpdateDetails d) {
    start(ScaleUpdateDetails d) {
      _resetTimer?.cancel();
      _currentState = GestureState.oneFingerPan;
      _ended = false;
      if (onOneFingerPanStart != null) {
        onOneFingerPanStart!(DragStartDetails(
            localPosition: d.localFocalPoint, globalPosition: d.focalPoint));
      }
    }

    if (_currentState != GestureState.none) {
      _debounceTimer = Timer(Duration(milliseconds: 200), () {
        start(d);
        debugPrint("debounce start oneFingerPan");
      });
    } else {
      start(d);
      debugPrint("start oneFingerPan");
    }
  }

  void onTwoFingerStartDebounce(ScaleUpdateDetails d) {
    start(ScaleUpdateDetails d, {bool resetInitialPointers = false}) {
      _resetTimer?.cancel();
      if (_currentState == GestureState.oneFingerPan && !_ended) {
        onOneFingerPanCancel?.call();
      }
      if (resetInitialPointers && _activePointers.length == 2) {
        _initialTwoFingerPositions = currentTwoFingerPositions;
      }
      _currentState = GestureState.twoFingerScale;
      _ended = false;
      if (onTwoFingerScaleStart != null) {
        onTwoFingerScaleStart!(ScaleStartDetails(
            localFocalPoint: d.localFocalPoint, focalPoint: d.focalPoint));
      }
    }

    if (_currentState == GestureState.threeFingerVerticalDrag) {
      _debounceTimer = Timer(Duration(milliseconds: 200), () {
        start(d, resetInitialPointers: true);
        debugPrint("debounce start twoFingerScale");
      });
    } else {
      start(d);
      debugPrint("start twoFingerScale");
    }
  }

  DragUpdateDetails _getDragUpdateDetails(ScaleUpdateDetails d) =>
      DragUpdateDetails(
          globalPosition: d.focalPoint,
          localPosition: d.localFocalPoint,
          delta: d.focalPointDelta);

  DragEndDetails _getDragEndDetails(ScaleEndDetails d) =>
      DragEndDetails(velocity: d.velocity);

  @override
  void rejectGesture(int pointer) {
    _debounceTimer?.cancel();
    _resetTimer?.cancel();
    _activePointers.remove(pointer);
    _syncTwoFingerTracking();
    super.rejectGesture(pointer);
    if (_currentState != GestureState.none && !_ended) {
      switch (_currentState) {
        case GestureState.oneFingerPan:
          if (onOneFingerPanCancel != null) {
            onOneFingerPanCancel!();
          }
          break;
        case GestureState.twoFingerScale:
          if (onTwoFingerScaleCancel != null) {
            onTwoFingerScaleCancel!();
          }
          break;
        case GestureState.threeFingerVerticalDrag:
          // Reset drag state if needed, currently self-contained
          break;
        default:
          break;
      }
      _ended = true;
    }
    _currentState = GestureState.none;
  }
}

class HoldTapMoveGestureRecognizer extends GestureRecognizer {
  HoldTapMoveGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        );

  GestureDragStartCallback? onHoldDragStart;
  GestureDragUpdateCallback? onHoldDragUpdate;
  GestureDragDownCallback? onHoldDragDown;
  GestureDragCancelCallback? onHoldDragCancel;
  GestureDragEndCallback? onHoldDragEnd;

  bool _isStart = false;

  Timer? _firstTapUpTimer;
  Timer? _secondTapDownTimer;
  _TapTracker? _firstTap;
  _TapTracker? _secondTap;

  PointerDownEvent? _lastPointerDownEvent;

  final Map<int, _TapTracker> _trackers = <int, _TapTracker>{};

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_firstTap == null) {
      switch (event.buttons) {
        case kPrimaryButton:
          if (onHoldDragStart == null &&
              onHoldDragUpdate == null &&
              onHoldDragCancel == null &&
              onHoldDragEnd == null) {
            return false;
          }
          break;
        default:
          return false;
      }
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_firstTap != null) {
      if (!_firstTap!.isWithinGlobalTolerance(event, kDoubleTapSlop)) {
        // Ignore out-of-bounds second taps.
        return;
      } else if (!_firstTap!.hasElapsedMinTime() ||
          !_firstTap!.hasSameButton(event)) {
        // Restart when the second tap is too close to the first (touch screens
        // often detect touches intermittently), or when buttons mismatch.
        _reset();
        return _trackTap(event);
      } else if (onHoldDragDown != null) {
        invokeCallback<void>(
            'onHoldDragDown',
            () => onHoldDragDown!(DragDownDetails(
                globalPosition: event.position,
                localPosition: event.localPosition)));
      }
    }
    _trackTap(event);
  }

  void _trackTap(PointerDownEvent event) {
    _stopFirstTapUpTimer();
    _stopSecondTapDownTimer();
    final _TapTracker tracker = _TapTracker(
      event: event,
      entry: GestureBinding.instance.gestureArena.add(event.pointer, this),
      doubleTapMinTime: kDoubleTapMinTime,
      gestureSettings: gestureSettings,
    );
    _trackers[event.pointer] = tracker;
    _lastPointerDownEvent = event;
    tracker.startTrackingPointer(_handleEvent, event.transform);
  }

  void _handleEvent(PointerEvent event) {
    final _TapTracker tracker = _trackers[event.pointer]!;
    if (event is PointerUpEvent) {
      if (_firstTap == null && _secondTap == null) {
        _registerFirstTap(tracker);
      } else if (_secondTap != null) {
        if (event.pointer == _secondTap!.pointer) {
          if (onHoldDragEnd != null) {
            onHoldDragEnd!(DragEndDetails());
            _secondTap = null;
            _isStart = false;
          }
        }
      } else {
        _reject(tracker);
      }
    } else if (event is PointerDownEvent) {
      if (_firstTap != null && _secondTap == null) {
        _registerSecondTap(tracker);
      }
    } else if (event is PointerMoveEvent) {
      if (!tracker.isWithinGlobalTolerance(event, kDoubleTapTouchSlop)) {
        if (_firstTap != null && _firstTap!.pointer == event.pointer) {
          // first tap move
          _reject(tracker);
        } else if (_secondTap != null && _secondTap!.pointer == event.pointer) {
          // debugPrint("_secondTap move");
          // second tap move
          if (!_isStart) {
            _resolve();
          }
          if (onHoldDragUpdate != null) {
            onHoldDragUpdate!(DragUpdateDetails(
                globalPosition: event.position,
                localPosition: event.localPosition,
                delta: event.delta));
          }
        }
      }
    } else if (event is PointerCancelEvent) {
      _reject(tracker);
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    _TapTracker? tracker = _trackers[pointer];
    // If tracker isn't in the list, check if this is the first tap tracker
    if (tracker == null && _firstTap != null && _firstTap!.pointer == pointer) {
      tracker = _firstTap;
    }
    // If tracker is still null, we rejected ourselves already
    if (tracker != null) {
      _reject(tracker);
    }
  }

  void _resolve() {
    _stopSecondTapDownTimer();
    _firstTap?.entry.resolve(GestureDisposition.accepted);
    _secondTap?.entry.resolve(GestureDisposition.accepted);
    _isStart = true;
    // TODO start details
    if (onHoldDragStart != null) {
      onHoldDragStart!(DragStartDetails(
        kind: _lastPointerDownEvent?.kind,
      ));
    }
  }

  void _reject(_TapTracker tracker) {
    try {
      _checkCancel();
      _isStart = false;
      _trackers.remove(tracker.pointer);
      tracker.entry.resolve(GestureDisposition.rejected);
      _freezeTracker(tracker);
      _reset();
    } catch (e) {
      debugPrint("Failed to _reject:$e");
    }
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  void _reset() {
    _isStart = false;
    // debugPrint("reset");
    _stopFirstTapUpTimer();
    _stopSecondTapDownTimer();
    if (_firstTap != null) {
      if (_trackers.isNotEmpty) {
        _checkCancel();
      }
      // Note, order is important below in order for the resolve -> reject logic
      // to work properly.
      final _TapTracker tracker = _firstTap!;
      _firstTap = null;
      _reject(tracker);
      GestureBinding.instance.gestureArena.release(tracker.pointer);

      if (_secondTap != null) {
        final _TapTracker tracker = _secondTap!;
        _secondTap = null;
        _reject(tracker);
        GestureBinding.instance.gestureArena.release(tracker.pointer);
      }
    }
    _firstTap = null;
    _secondTap = null;
    _clearTrackers();
  }

  void _registerFirstTap(_TapTracker tracker) {
    _startFirstTapUpTimer();
    GestureBinding.instance.gestureArena.hold(tracker.pointer);
    // Note, order is important below in order for the clear -> reject logic to
    // work properly.
    _freezeTracker(tracker);
    _trackers.remove(tracker.pointer);
    _firstTap = tracker;
  }

  void _registerSecondTap(_TapTracker tracker) {
    if (_firstTap != null) {
      _stopFirstTapUpTimer();
      _freezeTracker(_firstTap!);
      _firstTap = null;
    }

    _startSecondTapDownTimer();
    GestureBinding.instance.gestureArena.hold(tracker.pointer);

    _secondTap = tracker;

    // TODO
  }

  void _clearTrackers() {
    _trackers.values.toList().forEach(_reject);
    assert(_trackers.isEmpty);
  }

  void _freezeTracker(_TapTracker tracker) {
    tracker.stopTrackingPointer(_handleEvent);
  }

  void _startFirstTapUpTimer() {
    _firstTapUpTimer ??= Timer(kDoubleTapTimeout, _reset);
  }

  void _startSecondTapDownTimer() {
    _secondTapDownTimer ??= Timer(kDoubleTapTimeout, _resolve);
  }

  void _stopFirstTapUpTimer() {
    if (_firstTapUpTimer != null) {
      _firstTapUpTimer!.cancel();
      _firstTapUpTimer = null;
    }
  }

  void _stopSecondTapDownTimer() {
    if (_secondTapDownTimer != null) {
      _secondTapDownTimer!.cancel();
      _secondTapDownTimer = null;
    }
  }

  void _checkCancel() {
    if (onHoldDragCancel != null) {
      invokeCallback<void>('onHoldDragCancel', onHoldDragCancel!);
    }
  }

  @override
  String get debugDescription => 'double tap';
}

class DoubleFinerTapGestureRecognizer extends GestureRecognizer {
  static const double kTwoFingerTapTouchSlop = 8.0;

  DoubleFinerTapGestureRecognizer({
    Object? debugOwner,
    Set<PointerDeviceKind>? supportedDevices,
  }) : super(
          debugOwner: debugOwner,
          supportedDevices: supportedDevices,
        );

  GestureTapDownCallback? onDoubleFinerTapDown;
  GestureTapDownCallback? onDoubleFinerTap;
  GestureTapCancelCallback? onDoubleFinerTapCancel;

  Timer? _firstTapTimer;
  _TapTracker? _firstTap;

  PointerDownEvent? _lastPointerDownEvent;

  var _isStart = false;

  final Set<int> _upTap = {};

  final Map<int, _TapTracker> _trackers = <int, _TapTracker>{};

  @override
  bool isPointerAllowed(PointerDownEvent event) {
    if (_firstTap == null) {
      switch (event.buttons) {
        case kPrimaryButton:
          if (onDoubleFinerTapDown == null &&
              onDoubleFinerTap == null &&
              onDoubleFinerTapCancel == null) {
            return false;
          }
          break;
        default:
          return false;
      }
    }
    return super.isPointerAllowed(event);
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    debugPrint("addAllowedPointer");
    if (_isStart) {
      // second
      if (onDoubleFinerTapDown != null) {
        final TapDownDetails details = TapDownDetails(
          globalPosition: event.position,
          localPosition: event.localPosition,
          kind: getKindForPointer(event.pointer),
        );
        invokeCallback<void>(
            'onDoubleFinerTapDown', () => onDoubleFinerTapDown!(details));
      }
    } else {
      // first tap
      _isStart = true;
      _lastPointerDownEvent = event;
      _startFirstTapDownTimer();
    }
    _trackTap(event);
  }

  void _trackTap(PointerDownEvent event) {
    final _TapTracker tracker = _TapTracker(
      event: event,
      entry: GestureBinding.instance.gestureArena.add(event.pointer, this),
      doubleTapMinTime: kDoubleTapMinTime,
      gestureSettings: gestureSettings,
    );
    _trackers[event.pointer] = tracker;
    // debugPrint("_trackers:$_trackers");
    tracker.startTrackingPointer(_handleEvent, event.transform);

    _registerTap(tracker);
  }

  void _handleEvent(PointerEvent event) {
    final _TapTracker? tracker = _trackers[event.pointer];
    if (tracker == null) {
      return;
    }
    if (event is PointerUpEvent) {
      debugPrint("PointerUpEvent");
      _upTap.add(tracker.pointer);
    } else if (event is PointerMoveEvent) {
      if (!tracker.isWithinGlobalTolerance(event, kTwoFingerTapTouchSlop)) {
        _checkCancel();
        _reset();
      }
    } else if (event is PointerCancelEvent) {
      _checkCancel();
      _reset();
    }
  }

  @override
  void acceptGesture(int pointer) {}

  @override
  void rejectGesture(int pointer) {
    _TapTracker? tracker = _trackers[pointer];
    // If tracker isn't in the list, check if this is the first tap tracker
    if (tracker == null && _firstTap != null && _firstTap!.pointer == pointer) {
      tracker = _firstTap;
    }
    // If tracker is still null, we rejected ourselves already
    if (tracker != null) {
      _reject(tracker);
      if (_isStart) {
        _reset();
      }
    }
  }

  void _reject(_TapTracker tracker) {
    _trackers.remove(tracker.pointer);
    tracker.entry.resolve(GestureDisposition.rejected);
    _freezeTracker(tracker);
    if (_firstTap != null) {
      if (tracker == _firstTap) {
        _reset();
      } else {
        _checkCancel();
        if (_trackers.isEmpty) {
          _reset();
        }
      }
    }
  }

  @override
  void dispose() {
    _reset();
    super.dispose();
  }

  void _reset() {
    _isStart = false;
    _upTap.clear();
    _stopFirstTapUpTimer();
    _firstTap = null;
    _clearTrackers();
  }

  void _registerTap(_TapTracker tracker) {
    GestureBinding.instance.gestureArena.hold(tracker.pointer);
    // Note, order is important below in order for the clear -> reject logic to
    // work properly.
  }

  void _clearTrackers() {
    _trackers.values.toList().forEach(_reject);
    assert(_trackers.isEmpty);
  }

  void _freezeTracker(_TapTracker tracker) {
    tracker.stopTrackingPointer(_handleEvent);
  }

  void _startFirstTapDownTimer() {
    _firstTapTimer ??= Timer(kDoubleTapTimeout, _timeoutCheck);
  }

  void _stopFirstTapUpTimer() {
    if (_firstTapTimer != null) {
      _firstTapTimer!.cancel();
      _firstTapTimer = null;
    }
  }

  void _timeoutCheck() {
    _isStart = false;
    if (_upTap.length == 2) {
      _resolve();
    } else {
      _reset();
    }
    _upTap.clear();
  }

  void _resolve() {
    // TODO tap down details
    if (onDoubleFinerTap != null) {
      onDoubleFinerTap!(TapDownDetails(
        kind: _lastPointerDownEvent?.kind,
      ));
    }
    _trackers.forEach((key, value) {
      value.entry.resolve(GestureDisposition.accepted);
    });
    _reset();
  }

  void _checkCancel() {
    if (onDoubleFinerTapCancel != null) {
      invokeCallback<void>('onHoldDragCancel', onDoubleFinerTapCancel!);
    }
  }

  @override
  String get debugDescription => 'double tap';
}

/// TapTracker helps track individual tap sequences as part of a
/// larger gesture.
class _TapTracker {
  _TapTracker({
    required PointerDownEvent event,
    required this.entry,
    required Duration doubleTapMinTime,
    required this.gestureSettings,
  })  : pointer = event.pointer,
        _initialGlobalPosition = event.position,
        initialButtons = event.buttons,
        _doubleTapMinTimeCountdown =
            _CountdownZoned(duration: doubleTapMinTime);

  final DeviceGestureSettings? gestureSettings;
  final int pointer;
  final GestureArenaEntry entry;
  final Offset _initialGlobalPosition;
  final int initialButtons;
  final _CountdownZoned _doubleTapMinTimeCountdown;

  bool _isTrackingPointer = false;

  void startTrackingPointer(PointerRoute route, Matrix4? transform) {
    if (!_isTrackingPointer) {
      _isTrackingPointer = true;
      GestureBinding.instance.pointerRouter.addRoute(pointer, route, transform);
    }
  }

  void stopTrackingPointer(PointerRoute route) {
    if (_isTrackingPointer) {
      _isTrackingPointer = false;
      GestureBinding.instance.pointerRouter.removeRoute(pointer, route);
    }
  }

  bool isWithinGlobalTolerance(PointerEvent event, double tolerance) {
    final Offset offset = event.position - _initialGlobalPosition;
    return offset.distance <= tolerance;
  }

  bool hasElapsedMinTime() {
    return _doubleTapMinTimeCountdown.timeout;
  }

  bool hasSameButton(PointerDownEvent event) {
    return event.buttons == initialButtons;
  }
}

/// CountdownZoned tracks whether the specified duration has elapsed since
/// creation, honoring [Zone].
class _CountdownZoned {
  _CountdownZoned({required Duration duration}) {
    Timer(duration, _onTimeout);
  }

  bool _timeout = false;

  bool get timeout => _timeout;

  void _onTimeout() {
    _timeout = true;
  }
}

RawGestureDetector getMixinGestureDetector({
  Widget? child,
  GestureTapUpCallback? onTapUp,
  GestureTapDownCallback? onDoubleTapDown,
  GestureDoubleTapCallback? onDoubleTap,
  GestureLongPressDownCallback? onLongPressDown,
  GestureLongPressCallback? onLongPress,
  GestureDragStartCallback? onHoldDragStart,
  GestureDragUpdateCallback? onHoldDragUpdate,
  GestureDragCancelCallback? onHoldDragCancel,
  GestureDragEndCallback? onHoldDragEnd,
  GestureTapDownCallback? onDoubleFinerTap,
  GestureDragStartCallback? onOneFingerPanStart,
  GestureDragUpdateCallback? onOneFingerPanUpdate,
  GestureDragEndCallback? onOneFingerPanEnd,
  GestureDragCancelCallback? onOneFingerPanCancel,
  GestureScaleUpdateCallback? onTwoFingerScaleUpdate,
  GestureScaleEndCallback? onTwoFingerScaleEnd,
  GestureDragUpdateCallback? onThreeFingerVerticalDragUpdate,
}) {
  return RawGestureDetector(
      child: child,
      gestures: <Type, GestureRecognizerFactory>{
        // Official
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                () => TapGestureRecognizer(), (instance) {
          instance.onTapUp = onTapUp;
        }),
        DoubleTapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
                () => DoubleTapGestureRecognizer(), (instance) {
          instance
            ..onDoubleTapDown = onDoubleTapDown
            ..onDoubleTap = onDoubleTap;
        }),
        LongPressGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                () => LongPressGestureRecognizer(), (instance) {
          instance
            ..onLongPressDown = onLongPressDown
            ..onLongPress = onLongPress;
        }),
        // Customized
        HoldTapMoveGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
                () => HoldTapMoveGestureRecognizer(),
                (instance) => instance
                  ..onHoldDragStart = onHoldDragStart
                  ..onHoldDragUpdate = onHoldDragUpdate
                  ..onHoldDragCancel = onHoldDragCancel
                  ..onHoldDragEnd = onHoldDragEnd),
        DoubleFinerTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                DoubleFinerTapGestureRecognizer>(
            () => DoubleFinerTapGestureRecognizer(), (instance) {
          instance.onDoubleFinerTap = onDoubleFinerTap;
        }),
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
                () => CustomTouchGestureRecognizer(), (instance) {
          instance
            ..onOneFingerPanStart = onOneFingerPanStart
            ..onOneFingerPanUpdate = onOneFingerPanUpdate
            ..onOneFingerPanEnd = onOneFingerPanEnd
            ..onOneFingerPanCancel = onOneFingerPanCancel
            ..onTwoFingerScaleUpdate = onTwoFingerScaleUpdate
            ..onTwoFingerScaleEnd = onTwoFingerScaleEnd
            ..onThreeFingerVerticalDragUpdate = onThreeFingerVerticalDragUpdate;
        }),
      });
}
