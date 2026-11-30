import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

enum MobileScreenOrientationMode {
  auto,
  portrait,
  landscapeLeft,
  landscapeRight,
}

typedef SetPreferredOrientationsCallback = Future<void> Function(
  List<DeviceOrientation> orientations,
);

List<DeviceOrientation> preferredOrientationsForMode(
  MobileScreenOrientationMode mode,
) {
  switch (mode) {
    case MobileScreenOrientationMode.auto:
      return const [];
    case MobileScreenOrientationMode.portrait:
      return const [DeviceOrientation.portraitUp];
    case MobileScreenOrientationMode.landscapeLeft:
      return const [DeviceOrientation.landscapeLeft];
    case MobileScreenOrientationMode.landscapeRight:
      return const [DeviceOrientation.landscapeRight];
  }
}

IconData iconForMobileScreenOrientationMode(MobileScreenOrientationMode mode) {
  switch (mode) {
    case MobileScreenOrientationMode.auto:
      return Icons.screen_rotation;
    case MobileScreenOrientationMode.portrait:
      return Icons.screen_lock_portrait;
    case MobileScreenOrientationMode.landscapeLeft:
    case MobileScreenOrientationMode.landscapeRight:
      return Icons.screen_lock_landscape;
  }
}

String labelKeyForMobileScreenOrientationMode(
  MobileScreenOrientationMode mode,
) {
  switch (mode) {
    case MobileScreenOrientationMode.auto:
      return 'Auto';
    case MobileScreenOrientationMode.portrait:
      return 'Portrait';
    case MobileScreenOrientationMode.landscapeLeft:
      return 'Landscape (left)';
    case MobileScreenOrientationMode.landscapeRight:
      return 'Landscape (right)';
  }
}

IconData _sheetIconForMode(MobileScreenOrientationMode mode) {
  switch (mode) {
    case MobileScreenOrientationMode.auto:
      return Icons.screen_rotation;
    case MobileScreenOrientationMode.portrait:
      return Icons.screen_lock_portrait;
    case MobileScreenOrientationMode.landscapeLeft:
      return Icons.rotate_left;
    case MobileScreenOrientationMode.landscapeRight:
      return Icons.rotate_right;
  }
}

class MobileScreenRotationController extends ChangeNotifier {
  MobileScreenRotationController({
    SetPreferredOrientationsCallback? setPreferredOrientations,
  }) : _setPreferredOrientations =
            setPreferredOrientations ?? SystemChrome.setPreferredOrientations;

  final SetPreferredOrientationsCallback _setPreferredOrientations;

  MobileScreenOrientationMode _mode = MobileScreenOrientationMode.auto;
  MobileScreenOrientationMode _lastLandscapeMode =
      MobileScreenOrientationMode.landscapeLeft;
  bool _hasAppliedOverride = false;
  bool _disposed = false;

  MobileScreenOrientationMode get mode => _mode;

  MobileScreenOrientationMode get lastLandscapeMode => _lastLandscapeMode;

  Future<void> _applyOrientations(
    List<DeviceOrientation> orientations,
  ) async {
    try {
      await _setPreferredOrientations(orientations);
    } catch (e) {
      debugPrint('Failed to set preferred orientations: $e');
    }
  }

  Future<void> toggle(Orientation currentOrientation) {
    final nextMode = currentOrientation == Orientation.portrait
        ? _lastLandscapeMode
        : MobileScreenOrientationMode.portrait;
    return setMode(nextMode);
  }

  Future<void> setMode(MobileScreenOrientationMode mode) {
    if (_disposed) {
      return Future<void>.value();
    }
    _mode = mode;
    if (mode == MobileScreenOrientationMode.landscapeLeft ||
        mode == MobileScreenOrientationMode.landscapeRight) {
      _lastLandscapeMode = mode;
    }
    _hasAppliedOverride = mode != MobileScreenOrientationMode.auto;
    notifyListeners();
    return _applyOrientations(preferredOrientationsForMode(mode));
  }

  Future<void> restore() {
    if (!_hasAppliedOverride) {
      return Future<void>.value();
    }
    _hasAppliedOverride = false;
    _mode = MobileScreenOrientationMode.auto;
    return _applyOrientations(
      preferredOrientationsForMode(MobileScreenOrientationMode.auto),
    );
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

String _identityTranslate(String key) => key;

Future<void> showMobileScreenOrientationSheet(
  BuildContext context, {
  required MobileScreenRotationController controller,
  String Function(String) translate = _identityTranslate,
}) async {
  final selected = await showModalBottomSheet<MobileScreenOrientationMode>(
    context: context,
    builder: (sheetContext) {
      final activeMode = controller.mode;
      return SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(
                  translate('Rotate screen'),
                  style: Theme.of(sheetContext).textTheme.titleMedium,
                ),
              ),
              for (final mode in MobileScreenOrientationMode.values)
                ListTile(
                  dense: true,
                  selected: mode == activeMode,
                  leading: Icon(_sheetIconForMode(mode)),
                  title: Text(
                    translate(labelKeyForMobileScreenOrientationMode(mode)),
                  ),
                  trailing:
                      mode == activeMode ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.of(sheetContext).pop(mode),
                ),
            ],
          ),
        ),
      );
    },
  );
  if (selected != null && context.mounted) {
    await controller.setMode(selected);
  }
}

class MobileScreenRotationButton extends StatelessWidget {
  const MobileScreenRotationButton({
    super.key,
    required this.controller,
    this.translate = _identityTranslate,
    this.color = Colors.white,
  });

  final MobileScreenRotationController controller;
  final String Function(String) translate;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        return Semantics(
          button: true,
          label: translate('Rotate screen'),
          child: GestureDetector(
            onLongPress: () {
              unawaited(
                showMobileScreenOrientationSheet(
                  context,
                  controller: controller,
                  translate: translate,
                ),
              );
            },
            child: IconButton(
              color: color,
              icon: Icon(iconForMobileScreenOrientationMode(controller.mode)),
              onPressed: () {
                unawaited(
                  controller.toggle(MediaQuery.of(context).orientation),
                );
              },
            ),
          ),
        );
      },
    );
  }
}
