import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('lifting one finger of a pinch pans with the other once',
      (tester) async {
    var oneFingerStarts = 0;
    var twoFingerEnds = 0;
    var scaleUpdatesAfterEnd = 0;
    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer
            ..onOneFingerPanStart = (_) {
              oneFingerStarts++;
            }
            ..onTwoFingerScaleUpdate = (_) {
              if (twoFingerEnds > 0) {
                scaleUpdatesAfterEnd++;
              }
            }
            ..onTwoFingerScaleEnd = (_) {
              twoFingerEnds++;
            },
        ),
      },
      child: const SizedBox.expand(),
    ));

    final first = await tester.startGesture(const Offset(100, 100), pointer: 1);
    final second =
        await tester.startGesture(const Offset(200, 100), pointer: 2);
    await second.moveBy(const Offset(35, 0));
    await tester.pump();
    await second.up();
    for (var i = 0; i < 8; i++) {
      await first.moveBy(const Offset(10, 0));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await first.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(twoFingerEnds, 1);
    expect(scaleUpdatesAfterEnd, 0);
    expect(oneFingerStarts, 1);
  });

  testWidgets('lifting all fingers resets immediately for the next drag',
      (tester) async {
    var oneFingerStarts = 0;
    var oneFingerEnds = 0;
    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer
            ..onOneFingerPanStart = (_) {
              oneFingerStarts++;
            }
            ..onOneFingerPanEnd = (_) {
              oneFingerEnds++;
            },
        ),
      },
      child: const SizedBox.expand(),
    ));

    final first = await tester.startGesture(const Offset(100, 100), pointer: 1);
    await first.moveBy(const Offset(35, 0));
    await tester.pump();
    await first.up();
    await tester.pump(const Duration(milliseconds: 20));

    final second =
        await tester.startGesture(const Offset(120, 120), pointer: 2);
    await second.moveBy(const Offset(35, 0));
    await tester.pump(const Duration(milliseconds: 20));
    await second.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(oneFingerStarts, 2);
    expect(oneFingerEnds, 2);
  });

  testWidgets(
      'staggered two-finger touchdown cancels one-finger pan before two-finger starts',
      (tester) async {
    final events = <String>[];
    var leftButtonDown = false;
    var leftDownCount = 0;
    var leftUpCount = 0;
    var oneFingerEnds = 0;
    CustomTouchGestureRecognizer? activeRecognizer;
    (Offset, Offset)? capturedTwoFingerPositions;

    void releaseLeftIfDown() {
      if (leftButtonDown) {
        leftButtonDown = false;
        leftUpCount++;
      }
    }

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) {
            activeRecognizer = recognizer;
            recognizer
              ..onOneFingerPanStart = (_) {
                events.add('1-start');
                leftButtonDown = true;
                leftDownCount++;
              }
              ..onOneFingerPanCancel = () {
                events.add('1-cancel');
                releaseLeftIfDown();
              }
              ..onOneFingerPanEnd = (_) {
                oneFingerEnds++;
                events.add('1-end');
                releaseLeftIfDown();
              }
              ..onTwoFingerScaleStart = (_) {
                events.add('2-start');
                releaseLeftIfDown();
              }
              ..onTwoFingerScaleUpdate = (_) {
                capturedTwoFingerPositions =
                    activeRecognizer?.currentTwoFingerPositions;
              }
              ..onTwoFingerScaleEnd = (_) {
                events.add('2-end');
                releaseLeftIfDown();
              };
          },
        ),
      },
      child: const SizedBox.expand(),
    ));

    // Finger 1 starts a one-finger pan, then finger 2 lands shortly after.
    final first = await tester.startGesture(const Offset(100, 100), pointer: 1);
    await first.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));

    final second =
        await tester.startGesture(const Offset(180, 140), pointer: 2);
    await first.moveBy(const Offset(0, 15));
    await second.moveBy(const Offset(0, 15));
    await tester.pump(const Duration(milliseconds: 16));
    await first.moveBy(const Offset(0, 15));
    await second.moveBy(const Offset(0, 15));
    await tester.pump(const Duration(milliseconds: 16));

    await second.up();
    await first.up();
    await tester.pump(const Duration(milliseconds: 250));

    expect(events, ['1-start', '1-cancel', '2-start', '2-end']);
    expect(oneFingerEnds, 0);
    expect(leftButtonDown, isFalse);
    expect(leftDownCount, 1);
    expect(leftUpCount, 1);
    expect(capturedTwoFingerPositions, isNotNull);
  });

  testWidgets('DoubleFinerTapGestureRecognizer rejects movement over 8dp and resets cleanly',
      (tester) async {
    var tapCount = 0;
    var cancelCount = 0;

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
          (recognizer) => recognizer
            ..onDoubleFinerTap = (_) {
              tapCount++;
            }
            ..onDoubleFinerTapCancel = () {
              cancelCount++;
            },
        ),
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer..onTwoFingerScaleUpdate = (_) {},
        ),
      },
      child: const SizedBox.expand(),
    ));

    // Two-finger move > 8dp must be rejected immediately and never fire tap.
    final d1 = await tester.startGesture(const Offset(100, 100), pointer: 1);
    final d2 = await tester.startGesture(const Offset(160, 100), pointer: 2);
    await d1.moveBy(const Offset(0, 9));
    await d2.moveBy(const Offset(0, 9));
    await tester.pump(const Duration(milliseconds: 16));
    await d2.up();
    await d1.up();

    expect(cancelCount, greaterThanOrEqualTo(1));
    expect(tapCount, 0);

    // Immediately start a valid two-finger tap (within 8dp) before the old
    // 300ms timeout window would have elapsed; state must already be clean.
    await tester.pump(const Duration(milliseconds: 50));
    final t1 = await tester.startGesture(const Offset(100, 100), pointer: 3);
    final t2 = await tester.startGesture(const Offset(160, 100), pointer: 4);
    await t1.moveBy(const Offset(0, 4));
    await t2.moveBy(const Offset(0, 4));
    await t2.up();
    await t1.up();
    await tester.pump(const Duration(milliseconds: 350));

    expect(tapCount, 1);
  });

  testWidgets(
      'lifting all fingers cancels pending 3-to-2 debounce timer cleanly',
      (tester) async {
    var twoFingerStarts = 0;

    await tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: <Type, GestureRecognizerFactory>{
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
          CustomTouchGestureRecognizer.new,
          (recognizer) => recognizer
            ..onTwoFingerScaleStart = (_) {
              twoFingerStarts++;
            }
            ..onThreeFingerVerticalDragUpdate = (_) {},
        ),
      },
      child: const SizedBox.expand(),
    ));

    final p1 = await tester.startGesture(const Offset(100, 200), pointer: 1);
    final p2 = await tester.startGesture(const Offset(160, 200), pointer: 2);
    final p3 = await tester.startGesture(const Offset(220, 200), pointer: 3);
    await p1.moveBy(const Offset(0, 20));
    await p2.moveBy(const Offset(0, 20));
    await p3.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 16));

    // Drop from 3 fingers to 2 and move slightly to arm the 200ms debounce timer,
    // then lift all remaining fingers before the timer fires.
    await p3.up();
    await p1.moveBy(const Offset(0, 10));
    await p2.moveBy(const Offset(0, 10));
    await tester.pump(const Duration(milliseconds: 50));
    await p2.up();
    await p1.up();
    await tester.pump(const Duration(milliseconds: 300));

    expect(twoFingerStarts, 0);
  });
}
