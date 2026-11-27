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

  testWidgets('swapped mode: two-finger scroll/pinch and three-finger pan',
      (tester) async {
    final resolver = TwoFingerGestureIntentResolver();
    var lastScale = 1.0;
    final scrollEvents = <int>[];
    final scaleEvents = <double>[];
    final panEvents = <Offset>[];

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer
            ..onTwoFingerScaleStart = (_) {
              lastScale = 1.0;
              resolver.reset();
            }
            ..onTwoFingerScaleUpdate = (d) {
              final step = resolver.update(
                scale: d.scale,
                focalPointDelta: d.focalPointDelta,
              );
              if (resolver.intent == TwoFingerGestureIntent.zoom) {
                if (lastScale != 0) {
                  scaleEvents.add(d.scale / lastScale);
                }
                if (d.scale > 0) {
                  lastScale = d.scale;
                }
              } else if (step != 0) {
                scrollEvents.add(step);
              }
            }
            ..onTwoFingerScaleEnd = (_) {
              resolver.reset();
              lastScale = 1.0;
            }
            ..onThreeFingerVerticalDragUpdate = (d) {
              panEvents.add(d.delta);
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

    // 2. Two-finger pinch -> scale only, no additional scroll.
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
    expect(scrollEvents.length, scrollCountBeforePinch);

    // 3. Three-finger drag -> canvas pan (both dx and dy), no additional scroll.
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
}
