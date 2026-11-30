import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('two-finger pinch locks to zoom and never misfires scroll', () {
    final resolver = TwoFingerGestureIntentResolver();

    // Small initial movement stays undecided.
    expect(
      resolver.update(scale: 1.02, focalPointDelta: const Offset(0, 4)),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);

    // Crossing scale threshold locks to zoom even with vertical focal motion.
    expect(
      resolver.update(scale: 1.10, focalPointDelta: const Offset(0, 15)),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.zoom);

    // Further vertical displacement while locked to zoom must not scroll.
    for (var i = 0; i < 5; i++) {
      expect(
        resolver.update(scale: 1.15 + i * 0.05, focalPointDelta: const Offset(0, 20)),
        0,
      );
      expect(resolver.intent, TwoFingerGestureIntent.zoom);
    }

    // Reset restores undecided state for the next gesture.
    resolver.reset();
    expect(resolver.intent, TwoFingerGestureIntent.undecided);
  });

  test('two-finger vertical drag locks to scroll and never misfires zoom', () {
    final resolver = TwoFingerGestureIntentResolver();

    // Early vertical frames with minor finger-span wobble below zoom threshold.
    expect(
      resolver.update(scale: 1.02, focalPointDelta: const Offset(1, 6)),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);

    // Crossing vertical displacement threshold locks to scroll and emits wheel step.
    expect(
      resolver.update(scale: 1.04, focalPointDelta: const Offset(0, 6)),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);

    // Finger spacing drifting past zoom threshold mid-scroll must stay scroll.
    expect(
      resolver.update(scale: 1.25, focalPointDelta: const Offset(0, 8)),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);

    // Reversing direction emits negative wheel step.
    expect(
      resolver.update(scale: 1.25, focalPointDelta: const Offset(0, -8)),
      -1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);

    // After reset, a pinch gesture cleanly resolves to zoom.
    resolver.reset();
    expect(
      resolver.update(scale: 0.88, focalPointDelta: Offset.zero),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.zoom);
  });

  test('two-finger horizontal drag stays undecided', () {
    final resolver = TwoFingerGestureIntentResolver();

    expect(
      resolver.update(scale: 1.01, focalPointDelta: const Offset(20, 4)),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);
  });

  test('asymmetric pinch locks to zoom with smooth diffScale and zero scroll',
      () {
    final resolver = TwoFingerGestureIntentResolver();

    // Vertical asymmetric pinch: finger 0 anchored, finger 1 spreads downward.
    // First single-pointer update defers so a paired scroll pointer can arrive;
    // second move of finger 1 while finger 0 stays anchored locks to zoom.
    resolver.start(const Offset(100, 100), const Offset(100, 300));
    expect(
      resolver.update(
        scale: 1.06,
        focalPointDelta: const Offset(0, 6),
        pointer0: const Offset(100, 100),
        pointer1: const Offset(100, 312),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);

    expect(
      resolver.update(
        scale: 1.12,
        focalPointDelta: const Offset(0, 6),
        pointer0: const Offset(100, 100),
        pointer1: const Offset(100, 324),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.zoom);
    // Locking frame emits unit diffScale (no initial jump).
    expect(resolver.diffScale, 1.0);
    expect(resolver.zoomFocus, const Offset(100, 212));

    // Subsequent frame emits smooth incremental span ratio with midpoint focus.
    expect(
      resolver.update(
        scale: 1.22,
        focalPointDelta: const Offset(0, 10),
        pointer0: const Offset(100, 100),
        pointer1: const Offset(100, 344),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.zoom);
    expect(resolver.diffScale, closeTo(244 / 224, 1e-6));
    expect(resolver.zoomFocus, const Offset(100, 222));

    // Diagonal asymmetric pinch after reset: finger 0 slightly jitters (< 4px),
    // finger 1 spreads diagonally.
    resolver.reset();
    resolver.start(const Offset(100, 100), const Offset(200, 200));
    expect(
      resolver.update(
        scale: 1.10,
        focalPointDelta: const Offset(6, 6.5),
        pointer0: const Offset(100, 101),
        pointer1: const Offset(212, 212),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.zoom);
    expect(resolver.diffScale, 1.0);
    expect(
      resolver.update(
        scale: 1.20,
        focalPointDelta: const Offset(6, 6),
        pointer0: const Offset(100, 101),
        pointer1: const Offset(224, 224),
      ),
      0,
    );
    expect(resolver.diffScale, greaterThan(1.0));
  });

  test('single-pointer first move of offset-finger scroll does not hijack zoom',
      () {
    final resolver = TwoFingerGestureIntentResolver();

    // Naturally offset fingers ((100, 120) & (140, 170)): first pointer's
    // (0, 15) move shrinks span by > 10px before second pointer arrives.
    resolver.start(const Offset(100, 120), const Offset(140, 170));
    expect(
      resolver.update(
        scale: 53.15 / 64.03,
        focalPointDelta: const Offset(0, 7.5),
        pointer0: const Offset(100, 135),
        pointer1: const Offset(140, 170),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);

    // Paired pointer arrives from the same frame -> resolves cleanly to scroll.
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, 7.5),
        pointer0: const Offset(100, 135),
        pointer1: const Offset(140, 185),
      ),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);
    expect(resolver.diffScale, 1.0);
  });

  test('close-together two-finger vertical scroll resists spacing wobble', () {
    final resolver = TwoFingerGestureIntentResolver();

    // Close fingers (35px apart) wobble outward by 3px (8.6% scale ratio!)
    // while moving vertically — must NOT hijack as zoom.
    resolver.start(const Offset(100, 100), const Offset(135, 100));
    expect(
      resolver.update(
        scale: 38 / 35,
        focalPointDelta: const Offset(0, 5),
        pointer0: const Offset(98.5, 105),
        pointer1: const Offset(136.5, 105),
      ),
      0,
    );
    expect(resolver.intent, TwoFingerGestureIntent.undecided);

    // Passing 8dp vertical travel locks cleanly to scroll with zero zoom.
    expect(
      resolver.update(
        scale: 39 / 35,
        focalPointDelta: const Offset(0, 5),
        pointer0: const Offset(98, 110),
        pointer1: const Offset(137, 110),
      ),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);
    expect(resolver.diffScale, 1.0);
  });

  test('opposing-vector frame during active scroll is dropped without jumping',
      () {
    final resolver = TwoFingerGestureIntentResolver();
    resolver.start(const Offset(100, 100), const Offset(160, 100));

    // Lock into scroll.
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, 10),
        pointer0: const Offset(100, 110),
        pointer1: const Offset(160, 110),
      ),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);

    // Opposing vertical deltas dispatched one pointer at a time: dot < 0 -> dropped.
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, -5),
        pointer0: const Offset(100, 100),
        pointer1: const Offset(160, 110),
      ),
      0,
    );
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, 5),
        pointer0: const Offset(100, 100),
        pointer1: const Offset(160, 120),
      ),
      0,
    );

    // Next parallel downward frame resumes cleanly from advanced baselines.
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, 4),
        pointer0: const Offset(100, 108),
        pointer1: const Offset(160, 120),
      ),
      0,
    );
    expect(
      resolver.update(
        scale: 1.0,
        focalPointDelta: const Offset(0, 4),
        pointer0: const Offset(100, 108),
        pointer1: const Offset(160, 128),
      ),
      1,
    );
    expect(resolver.intent, TwoFingerGestureIntent.scroll);
  });

  testWidgets('swapped mode: two-finger scroll/pinch and three-finger pan',
      (tester) async {
    final resolver = TwoFingerGestureIntentResolver();
    final scrollEvents = <int>[];
    final scaleEvents = <double>[];
    final panEvents = <Offset>[];
    CustomTouchGestureRecognizer? activeRecognizer;

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) {
            activeRecognizer = recognizer;
            recognizer
              ..onTwoFingerScaleStart = (_) {
                resolver.reset();
                final initial = recognizer.initialTwoFingerPositions ??
                    recognizer.currentTwoFingerPositions;
                if (initial != null) {
                  resolver.start(initial.$1, initial.$2);
                }
              }
              ..onTwoFingerScaleUpdate = (d) {
                if (d.pointerCount != 2) {
                  resolver.reset();
                  return;
                }
                final pointers = activeRecognizer?.currentTwoFingerPositions;
                final step = resolver.update(
                  scale: d.scale,
                  focalPointDelta: d.focalPointDelta,
                  pointer0: pointers?.$1,
                  pointer1: pointers?.$2,
                );
                if (resolver.intent == TwoFingerGestureIntent.zoom) {
                  if (resolver.diffScale != 1.0) {
                    scaleEvents.add(resolver.diffScale);
                  }
                } else if (step != 0) {
                  scrollEvents.add(step);
                }
              }
              ..onTwoFingerScaleEnd = (_) {
                resolver.reset();
              }
              ..onThreeFingerVerticalDragUpdate = (d) {
                panEvents.add(d.delta);
              };
          },
        ),
      },
      child: const SizedBox.expand(),
    ));

    // 1. Two-finger vertical drag -> scroll only, no scale, no pan.
    final f1 = await tester.startGesture(const Offset(100, 100), pointer: 1);
    final f2 = await tester.startGesture(const Offset(200, 100), pointer: 2);
    for (var i = 0; i < 4; i++) {
      await f1.moveBy(const Offset(0, 10));
      await f2.moveBy(const Offset(0, 10));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await f2.up();
    await f1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scrollEvents, isNotEmpty);
    expect(scrollEvents.every((s) => s == 1), isTrue);
    expect(scaleEvents, isEmpty);
    expect(panEvents, isEmpty);

    // 2. Two-finger symmetric pinch -> scale only, no additional scroll.
    final scrollCountBeforePinch = scrollEvents.length;
    final p1 = await tester.startGesture(const Offset(150, 150), pointer: 3);
    final p2 = await tester.startGesture(const Offset(250, 150), pointer: 4);
    for (var i = 0; i < 3; i++) {
      await p1.moveBy(const Offset(-15, 0));
      await p2.moveBy(const Offset(15, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await p2.up();
    await p1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scaleEvents, isNotEmpty);
    expect(scaleEvents.every((s) => s > 1.0), isTrue);
    expect(scrollEvents.length, scrollCountBeforePinch);

    // 3. Asymmetric pinch (one finger anchored, one spreading vertically) ->
    //    scale only, no additional scroll.
    final scaleCountBeforeAsym = scaleEvents.length;
    final a1 = await tester.startGesture(const Offset(150, 100), pointer: 8);
    final a2 = await tester.startGesture(const Offset(150, 300), pointer: 9);
    for (var i = 0; i < 4; i++) {
      await a2.moveBy(const Offset(0, 12));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a2.up();
    await a1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scaleEvents.length, greaterThan(scaleCountBeforeAsym));
    expect(scrollEvents.length, scrollCountBeforePinch);

    // 4. Three-finger drag -> canvas pan (both dx and dy), no additional scroll.
    final t1 = await tester.startGesture(const Offset(100, 200), pointer: 5);
    final t2 = await tester.startGesture(const Offset(160, 200), pointer: 6);
    final t3 = await tester.startGesture(const Offset(220, 200), pointer: 7);
    for (var i = 0; i < 3; i++) {
      await t1.moveBy(const Offset(15, 25));
      await t2.moveBy(const Offset(15, 25));
      await t3.moveBy(const Offset(15, 25));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await t3.up();
    await t2.up();
    await t1.up();
    await tester.pump(const Duration(milliseconds: 250));

    final totalPan =
        panEvents.fold<Offset>(Offset.zero, (sum, delta) => sum + delta);
    expect(totalPan.dx, greaterThan(0));
    expect(totalPan.dy, greaterThan(0));
    expect(scrollEvents.length, scrollCountBeforePinch);
  });

  testWidgets('legacy mode: two-finger pans canvas and three-finger scrolls',
      (tester) async {
    var lastScale = 1.0;
    var scrollIntegral = 0.0;
    final scrollEvents = <int>[];
    final panEvents = <Offset>[];

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer
            ..onTwoFingerScaleUpdate = (d) {
              lastScale = d.scale;
              panEvents.add(d.focalPointDelta);
            }
            ..onTwoFingerScaleEnd = (_) {
              lastScale = 1.0;
            }
            ..onThreeFingerVerticalDragUpdate = (d) {
              scrollIntegral += d.delta.dy / 4;
              if (scrollIntegral > 1) {
                scrollEvents.add(1);
                scrollIntegral = 0;
              } else if (scrollIntegral < -1) {
                scrollEvents.add(-1);
                scrollIntegral = 0;
              }
            },
        ),
      },
      child: const SizedBox.expand(),
    ));

    // Two-finger move pans canvas and does not scroll.
    final f1 = await tester.startGesture(const Offset(100, 100), pointer: 1);
    final f2 = await tester.startGesture(const Offset(200, 100), pointer: 2);
    for (var i = 0; i < 3; i++) {
      await f1.moveBy(const Offset(12, 24));
      await f2.moveBy(const Offset(12, 24));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await f2.up();
    await f1.up();
    await tester.pump(const Duration(milliseconds: 250));

    final totalPan =
        panEvents.fold<Offset>(Offset.zero, (sum, delta) => sum + delta);
    expect(totalPan.dx, greaterThan(0));
    expect(totalPan.dy, greaterThan(0));
    expect(scrollEvents, isEmpty);
    expect(lastScale, 1.0);

    // Three-finger vertical move scrolls and does not pan canvas.
    final panCountBeforeScroll = panEvents.length;
    final t1 = await tester.startGesture(const Offset(100, 200), pointer: 3);
    final t2 = await tester.startGesture(const Offset(160, 200), pointer: 4);
    final t3 = await tester.startGesture(const Offset(220, 200), pointer: 5);
    for (var i = 0; i < 3; i++) {
      await t1.moveBy(const Offset(0, 20));
      await t2.moveBy(const Offset(0, 20));
      await t3.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await t3.up();
    await t2.up();
    await t1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scrollEvents, isNotEmpty);
    expect(panEvents.length, panCountBeforeScroll);
  });

  testWidgets(
      'staggered offset-finger scroll and brisk simultaneous scroll stay scroll',
      (tester) async {
    final resolver = TwoFingerGestureIntentResolver();
    final scrollEvents = <int>[];
    final scaleEvents = <double>[];
    CustomTouchGestureRecognizer? activeRecognizer;

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        TapGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
          TapGestureRecognizer.new,
          (recognizer) => recognizer..onTap = () {},
        ),
        DoubleFinerTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
            DoubleFinerTapGestureRecognizer>(
          DoubleFinerTapGestureRecognizer.new,
          (recognizer) => recognizer..onDoubleFinerTap = (_) {},
        ),
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) {
            activeRecognizer = recognizer;
            recognizer
              ..onOneFingerPanStart = (_) {}
              ..onOneFingerPanCancel = () {}
              ..onTwoFingerScaleStart = (_) {
                resolver.reset();
                final initial = recognizer.initialTwoFingerPositions ??
                    recognizer.currentTwoFingerPositions;
                if (initial != null) {
                  resolver.start(initial.$1, initial.$2);
                }
              }
              ..onTwoFingerScaleUpdate = (d) {
                if (d.pointerCount != 2) {
                  resolver.reset();
                  return;
                }
                final pointers = activeRecognizer?.currentTwoFingerPositions;
                final step = resolver.update(
                  scale: d.scale,
                  focalPointDelta: d.focalPointDelta,
                  pointer0: pointers?.$1,
                  pointer1: pointers?.$2,
                );
                if (resolver.intent == TwoFingerGestureIntent.zoom) {
                  scaleEvents.add(resolver.diffScale);
                } else if (step != 0) {
                  scrollEvents.add(step);
                }
              }
              ..onTwoFingerScaleEnd = (_) {
                resolver.reset();
              };
          },
        ),
      },
      child: const SizedBox.expand(),
    ));

    // 1. Staggered 1->2 scroll with naturally offset fingers: (100, 120) & (140, 170).
    final s1 = await tester.startGesture(const Offset(100, 80), pointer: 1);
    await s1.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    final s2 = await tester.startGesture(const Offset(140, 170), pointer: 2);
    for (var i = 0; i < 3; i++) {
      await s1.moveBy(const Offset(0, 15));
      await s2.moveBy(const Offset(0, 15));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await s2.up();
    await s1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scrollEvents, isNotEmpty);
    expect(scaleEvents, isEmpty);

    // 2. Brisk simultaneous scroll crossing kPanSlop on pointer 1's first move.
    final scrollCountAfterStaggered = scrollEvents.length;
    final b1 = await tester.startGesture(const Offset(100, 100), pointer: 3);
    final b2 = await tester.startGesture(const Offset(160, 100), pointer: 4);
    await b1.moveBy(const Offset(0, 74));
    await b2.moveBy(const Offset(0, 74));
    await tester.pump(const Duration(milliseconds: 16));
    await b2.up();
    await b1.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(scrollEvents.length, greaterThan(scrollCountAfterStaggered));
    expect(scaleEvents, isEmpty);
  });
}
