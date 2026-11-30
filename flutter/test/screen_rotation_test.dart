import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/mobile/screen_rotation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('toggle switches between portrait and last landscape mode', () async {
    final calls = <List<DeviceOrientation>>[];
    final controller = MobileScreenRotationController(
      setPreferredOrientations: (orientations) async => calls.add(orientations),
    );
    addTearDown(controller.dispose);

    expect(controller.mode, MobileScreenOrientationMode.auto);
    expect(controller.lastLandscapeMode,
        MobileScreenOrientationMode.landscapeLeft);

    await controller.toggle(Orientation.portrait);
    expect(controller.mode, MobileScreenOrientationMode.landscapeLeft);
    expect(calls.last, const [DeviceOrientation.landscapeLeft]);

    await controller.toggle(Orientation.landscape);
    expect(controller.mode, MobileScreenOrientationMode.portrait);
    expect(calls.last, const [DeviceOrientation.portraitUp]);

    await controller.setMode(MobileScreenOrientationMode.landscapeRight);
    expect(controller.mode, MobileScreenOrientationMode.landscapeRight);
    expect(controller.lastLandscapeMode,
        MobileScreenOrientationMode.landscapeRight);
    expect(calls.last, const [DeviceOrientation.landscapeRight]);

    await controller.toggle(Orientation.landscape);
    expect(controller.mode, MobileScreenOrientationMode.portrait);
    expect(calls.last, const [DeviceOrientation.portraitUp]);

    await controller.toggle(Orientation.portrait);
    expect(controller.mode, MobileScreenOrientationMode.landscapeRight);
    expect(calls.last, const [DeviceOrientation.landscapeRight]);
  });

  test('setMode applies preferred orientations for all four modes', () async {
    final calls = <List<DeviceOrientation>>[];
    final controller = MobileScreenRotationController(
      setPreferredOrientations: (orientations) async => calls.add(orientations),
    );
    addTearDown(controller.dispose);

    await controller.setMode(MobileScreenOrientationMode.portrait);
    await controller.setMode(MobileScreenOrientationMode.landscapeLeft);
    await controller.setMode(MobileScreenOrientationMode.landscapeRight);
    await controller.setMode(MobileScreenOrientationMode.auto);

    expect(controller.mode, MobileScreenOrientationMode.auto);
    expect(calls, const [
      [DeviceOrientation.portraitUp],
      [DeviceOrientation.landscapeLeft],
      [DeviceOrientation.landscapeRight],
      <DeviceOrientation>[],
    ]);
  });

  test('restore resets orientation only after an active override', () async {
    final calls = <List<DeviceOrientation>>[];
    final controller = MobileScreenRotationController(
      setPreferredOrientations: (orientations) async => calls.add(orientations),
    );
    addTearDown(controller.dispose);

    await controller.restore();
    expect(calls, isEmpty);

    await controller.setMode(MobileScreenOrientationMode.landscapeLeft);
    await controller.restore();
    expect(controller.mode, MobileScreenOrientationMode.auto);
    expect(calls, const [
      [DeviceOrientation.landscapeLeft],
      <DeviceOrientation>[],
    ]);

    await controller.restore();
    expect(calls, hasLength(2));

    await controller.setMode(MobileScreenOrientationMode.portrait);
    await controller.setMode(MobileScreenOrientationMode.auto);
    expect(calls, hasLength(4));
    await controller.restore();
    expect(calls, hasLength(4));
  });

  test('setMode after dispose is a no-op and platform errors are caught',
      () async {
    final calls = <List<DeviceOrientation>>[];
    final controller = MobileScreenRotationController(
      setPreferredOrientations: (orientations) async => calls.add(orientations),
    );
    await controller.setMode(MobileScreenOrientationMode.landscapeLeft);
    await controller.restore();
    controller.dispose();

    await controller.setMode(MobileScreenOrientationMode.landscapeRight);
    await controller.toggle(Orientation.portrait);
    expect(controller.mode, MobileScreenOrientationMode.auto);
    expect(calls, const [
      [DeviceOrientation.landscapeLeft],
      <DeviceOrientation>[],
    ]);

    var attempts = 0;
    final failing = MobileScreenRotationController(
      setPreferredOrientations: (_) async {
        attempts++;
        throw PlatformException(code: 'unavailable');
      },
    );
    addTearDown(failing.dispose);

    await failing.setMode(MobileScreenOrientationMode.landscapeLeft);
    await failing.restore();
    expect(attempts, 2);
    expect(failing.mode, MobileScreenOrientationMode.auto);
  });

  testWidgets(
      'BottomAppBar with rotate button fits 360px portrait, toggles on tap, and opens 4-mode sheet on long-press',
      (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final calls = <List<DeviceOrientation>>[];
    final controller = MobileScreenRotationController(
      setPreferredOrientations: (orientations) async => calls.add(orientations),
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: false),
        home: Scaffold(
          bottomNavigationBar: BottomAppBar(
            elevation: 10,
            color: Colors.blue,
            child: Row(
              mainAxisSize: MainAxisSize.max,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                Expanded(
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.clear),
                          onPressed: () {},
                        ),
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.tv),
                          onPressed: () {},
                        ),
                        MobileScreenRotationButton(controller: controller),
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.keyboard),
                          onPressed: () {},
                        ),
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.touch_app),
                          onPressed: () {},
                        ),
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.message),
                          onPressed: () {},
                        ),
                        IconButton(
                          color: Colors.white,
                          icon: const Icon(Icons.more_vert),
                          onPressed: () {},
                        ),
                      ],
                    ),
                  ),
                ),
                IconButton(
                  color: Colors.white,
                  icon: const Icon(Icons.expand_more),
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.screen_rotation), findsOneWidget);

    await tester.tap(find.byType(MobileScreenRotationButton));
    await tester.pump();
    expect(controller.mode, MobileScreenOrientationMode.landscapeLeft);
    expect(calls, const [
      [DeviceOrientation.landscapeLeft],
    ]);
    expect(find.byIcon(Icons.screen_lock_landscape), findsOneWidget);

    await tester.longPress(find.byType(MobileScreenRotationButton));
    await tester.pumpAndSettle();
    expect(calls, hasLength(1));
    expect(find.text('Rotate screen'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    expect(find.text('Portrait'), findsOneWidget);
    expect(find.text('Landscape (left)'), findsOneWidget);
    expect(find.text('Landscape (right)'), findsOneWidget);
    expect(find.byIcon(Icons.check), findsOneWidget);

    await tester.tap(find.text('Landscape (right)'));
    await tester.pumpAndSettle();
    expect(controller.mode, MobileScreenOrientationMode.landscapeRight);
    expect(calls.last, const [DeviceOrientation.landscapeRight]);

    await tester.longPress(find.byType(MobileScreenRotationButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Auto'));
    await tester.pumpAndSettle();
    expect(controller.mode, MobileScreenOrientationMode.auto);
    expect(calls.last, const <DeviceOrientation>[]);
    expect(find.byIcon(Icons.screen_rotation), findsOneWidget);
  });
}
