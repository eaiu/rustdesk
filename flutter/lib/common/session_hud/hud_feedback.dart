import 'dart:async';

import 'package:flutter/material.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../models/chat_model.dart';
import 'capability_store.dart';
import 'command_registry.dart';
import 'hud_tokens.dart';

/// One dynamic consequence line in a danger confirmation.
class HudDangerConsequence {
  final IconData icon;
  final String textKey;
  final String? rawText;
  final bool warn;

  const HudDangerConsequence({
    required this.icon,
    required this.textKey,
    this.rawText,
    this.warn = false,
  });

  String get text => rawText ?? translate(textKey);
}

/// Unified specification for every high-impact session command
/// (lock, Ctrl+Alt+Del, switch sides, restart, disconnect).
///
/// Anatomy: red icon block, question title, one-line impact description,
/// consequences derived from the live [SessionCapabilitySnapshot], a default
/// focused Cancel button and a verb confirm button.
class HudDangerConfirmSpec {
  final String commandId;
  final IconData icon;
  final String titleKey;
  final String descriptionKey;
  final String confirmKey;
  final List<HudDangerConsequence> consequences;

  const HudDangerConfirmSpec({
    required this.commandId,
    required this.icon,
    required this.titleKey,
    required this.descriptionKey,
    required this.confirmKey,
    this.consequences = const [],
  });

  /// Builds the spec for [commandId], or null when the command is not a
  /// danger command. [peerLabel] (e.g. `user@host (id)`) is shown verbatim.
  static HudDangerConfirmSpec? forCommand(
    String commandId,
    SessionCapabilitySnapshot snap, {
    String? peerLabel,
  }) {
    final target = (peerLabel != null && peerLabel.isNotEmpty)
        ? HudDangerConsequence(
            icon: Icons.desktop_windows_outlined,
            textKey: '',
            rawText: peerLabel,
          )
        : null;
    final sessionEnd = <HudDangerConsequence>[
      if (snap.isRecording)
        const HudDangerConsequence(
          icon: Icons.fiber_manual_record,
          textKey: 'Recording will stop and be saved locally',
          warn: true,
        ),
      if (snap.voiceCallStatus == VoiceCallStatus.connected ||
          snap.voiceCallStatus == VoiceCallStatus.waitingForResponse)
        const HudDangerConsequence(
          icon: Icons.call_end_outlined,
          textKey: 'The voice call will be hung up',
          warn: true,
        ),
    ];
    switch (commandId) {
      case kShortcutActionInsertLock:
        return HudDangerConfirmSpec(
          commandId: commandId,
          icon: Icons.lock_outline,
          titleKey: 'Lock the remote screen?',
          descriptionKey:
              'The remote device returns to its lock screen. The session stays connected.',
          confirmKey: 'Insert Lock',
          consequences: [
            if (target != null) target,
            const HudDangerConsequence(
              icon: Icons.password_outlined,
              textKey: 'The system password is required to continue',
            ),
          ],
        );
      case kShortcutActionSendCtrlAltDel:
        return HudDangerConfirmSpec(
          commandId: commandId,
          icon: Icons.keyboard_outlined,
          titleKey: 'Send Ctrl + Alt + Del?',
          descriptionKey:
              'The remote device opens its security options screen.',
          confirmKey: 'Send',
          consequences: [
            if (target != null) target,
            const HudDangerConsequence(
              icon: Icons.info_outline,
              textKey:
                  'Same as pressing the key combination on the remote keyboard',
            ),
          ],
        );
      case kShortcutActionSwitchSides:
        return HudDangerConfirmSpec(
          commandId: commandId,
          icon: Icons.swap_horiz,
          titleKey: 'Switch sides?',
          descriptionKey:
              'The peer will control your device and you become the controlled side. Continue only if you trust the peer.',
          confirmKey: 'Switch Sides',
          consequences: [
            const HudDangerConsequence(
              icon: Icons.laptop_outlined,
              textKey: 'Your device will be controlled by the peer',
              warn: true,
            ),
            ...sessionEnd,
          ],
        );
      case kShortcutActionRestartRemote:
        return HudDangerConfirmSpec(
          commandId: commandId,
          icon: Icons.restart_alt_outlined,
          titleKey: 'Restart remote device?',
          descriptionKey:
              'The remote device restarts immediately. Unsaved work on it may be lost.',
          confirmKey: 'Restart',
          consequences: [
            if (target != null) target,
            const HudDangerConsequence(
              icon: Icons.link_off_outlined,
              textKey: 'The session disconnects while the device restarts',
              warn: true,
            ),
            ...sessionEnd,
          ],
        );
      case kHudCommandDisconnect:
        return HudDangerConfirmSpec(
          commandId: commandId,
          icon: Icons.power_settings_new_outlined,
          titleKey: 'End this session?',
          descriptionKey:
              'The session ends now. Open sub-session windows such as file transfer and terminal also close.',
          confirmKey: 'Disconnect',
          consequences: [
            if (target != null) target,
            ...sessionEnd,
            snap.lockAfterSessionEnd
                ? const HudDangerConsequence(
                    icon: Icons.lock_outline,
                    textKey: 'The remote device will lock after disconnecting',
                  )
                : const HudDangerConsequence(
                    icon: Icons.lock_open_outlined,
                    textKey: 'The remote device stays signed in',
                  ),
          ],
        );
    }
    return null;
  }
}

/// Shows the unified danger confirmation through [dialogManager].
///
/// Cancel holds the default focus: Enter and Esc both cancel, so only an
/// explicit click on the verb button confirms. Resolves to true on confirm.
Future<bool> showHudDangerConfirmDialog(
  OverlayDialogManager dialogManager,
  HudDangerConfirmSpec spec,
) async {
  final res = await dialogManager.show<bool>(
    (setState, close, context) {
      final palette = HudSurfacePalette.of(context);
      return CustomAlertDialog(
        title: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 42,
              height: 42,
              decoration: BoxDecoration(
                color: palette.dangerBg,
                borderRadius: BorderRadius.circular(13),
              ),
              child: Icon(spec.icon, color: palette.dangerFg, size: 22),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  translate(spec.titleKey),
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
              ),
            ),
          ],
        ),
        content: _HudDangerConfirmBody(spec: spec),
        actions: [
          OutlinedButton(
            autofocus: true,
            onPressed: () => close(false),
            child: Text(translate('Cancel')),
          ),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              elevation: 0,
              backgroundColor: palette.dangerFg,
              foregroundColor: Colors.white,
            ),
            icon: Icon(spec.icon, size: 16),
            label: Text(translate(spec.confirmKey)),
            onPressed: () => close(true),
          ),
        ],
        onSubmit: () => close(false),
        onCancel: () => close(false),
      );
    },
  );
  return res == true;
}

class _HudDangerConfirmBody extends StatelessWidget {
  final HudDangerConfirmSpec spec;

  const _HudDangerConfirmBody({required this.spec});

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 380),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            translate(spec.descriptionKey),
            style: TextStyle(color: palette.mutedFg, fontSize: 12.5, height: 1.6),
          ),
          if (spec.consequences.isNotEmpty) ...[
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: palette.subtleFill,
                borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < spec.consequences.length; i++) ...[
                    if (i > 0) const SizedBox(height: 7),
                    Row(
                      children: [
                        Icon(
                          spec.consequences[i].icon,
                          size: 14,
                          color: spec.consequences[i].warn
                              ? palette.dangerFg
                              : palette.faintFg,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            spec.consequences[i].text,
                            style: TextStyle(
                              color: palette.mutedFg,
                              fontSize: 12,
                              height: 1.4,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Shows a 5-second toast with an optional Undo action above the canvas.
///
/// Only one HUD toast is visible at a time; a new one replaces the previous.
void showHudUndoToast(
  BuildContext context, {
  required String message,
  VoidCallback? onUndo,
  IconData icon = Icons.check_circle_outline,
  Duration? duration,
  Alignment alignment = Alignment.bottomCenter,
  EdgeInsets margin = const EdgeInsets.only(bottom: 76),
}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;
  _HudToastHost.dismissCurrent();
  late final OverlayEntry entry;
  entry = OverlayEntry(
    builder: (_) => _HudToast(
      message: message,
      icon: icon,
      onUndo: onUndo,
      duration: duration ?? (onUndo != null ? HudTokens.undoWindow : const Duration(milliseconds: 3400)),
      alignment: alignment,
      margin: margin,
      onDone: () => _HudToastHost.remove(entry),
    ),
  );
  _HudToastHost.current = entry;
  overlay.insert(entry);
}

class _HudToastHost {
  static OverlayEntry? current;

  static void remove(OverlayEntry entry) {
    if (current == entry) current = null;
    if (entry.mounted) entry.remove();
  }

  static void dismissCurrent() {
    final e = current;
    current = null;
    if (e != null && e.mounted) e.remove();
  }
}

class _HudToast extends StatefulWidget {
  final String message;
  final IconData icon;
  final VoidCallback? onUndo;
  final Duration duration;
  final Alignment alignment;
  final EdgeInsets margin;
  final VoidCallback onDone;

  const _HudToast({
    required this.message,
    required this.icon,
    required this.onUndo,
    required this.duration,
    required this.alignment,
    required this.margin,
    required this.onDone,
  });

  @override
  State<_HudToast> createState() => _HudToastState();
}

class _HudToastState extends State<_HudToast>
    with SingleTickerProviderStateMixin {
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: HudTokens.slow,
  )..forward();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(widget.duration, _close);
  }

  Future<void> _close() async {
    _timer?.cancel();
    if (!mounted) return;
    await _anim.reverse();
    widget.onDone();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final curved = CurvedAnimation(parent: _anim, curve: HudTokens.spring);
    return SafeArea(
      child: Align(
        alignment: widget.alignment,
        child: Padding(
          padding: widget.margin,
          child: FadeTransition(
            opacity: _anim,
            child: ScaleTransition(
              scale: Tween<double>(begin: 0.96, end: 1).animate(curved),
              child: Material(
                type: MaterialType.transparency,
                child: HudGlassSurface(
                  level: HudSurfaceLevel.glassStrong,
                  borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
                  padding: EdgeInsets.only(
                    left: 12,
                    right: widget.onUndo != null ? 6 : 14,
                  ),
                  child: SizedBox(
                    height: 38,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(widget.icon, size: 15, color: palette.accent),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            widget.message,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: palette.fg, fontSize: 12.5),
                          ),
                        ),
                        if (widget.onUndo != null) ...[
                          const SizedBox(width: 8),
                          TextButton(
                            style: TextButton.styleFrom(
                              foregroundColor: palette.accent,
                              minimumSize: const Size(0, 28),
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: () {
                              widget.onUndo?.call();
                              _close();
                            },
                            child: Text(
                              translate('Undo'),
                              style: const TextStyle(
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
          ),
        ),
      ),
    );
  }
}
