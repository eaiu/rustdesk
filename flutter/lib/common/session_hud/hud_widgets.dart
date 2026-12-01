import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../../consts.dart';
import '../../desktop/widgets/kb_layout_type_chooser.dart';
import '../../desktop/widgets/remote_toolbar.dart' show EdgeThicknessControl;
import '../../models/chat_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../models/state_model.dart';
import '../widgets/audio_input.dart';
import '../widgets/custom_scale_base.dart';
import '../widgets/keyboard_shortcuts/display.dart';
import 'capability_store.dart';
import 'command_registry.dart';
import 'hud_feedback.dart';
import 'hud_tokens.dart';
import 'hud_visuals.dart';

export 'hud_feedback.dart';
export 'hud_command_palette.dart';
export 'hud_tokens.dart';
export 'hud_visuals.dart';

/// Exits [badge] through [run] and, when the mode is reversible, offers a
/// 5-second Undo toast that re-runs the same toggle command.
Future<void> exitHudBadgeWithUndo(
  BuildContext context,
  ActiveStatusBadgeDescriptor badge, {
  required Future<void> Function(String commandId) run,
}) async {
  await run(badge.exitCommandId);
  if (!context.mounted) return;
  showHudUndoToast(
    context,
    message: translate(badge.exitLabelKey),
    icon: badge.icon,
    onUndo: badge.reversible ? () => run(badge.exitCommandId) : null,
  );
}

/// Compact animated on/off switch drawn with HUD tokens, identical across
/// Flutter versions (no Material Switch theming differences).
class HudSwitch extends StatelessWidget {
  final bool value;
  final ValueChanged<bool>? onChanged;

  const HudSwitch({Key? key, required this.value, this.onChanged})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final enabled = onChanged != null;
    final track = AnimatedContainer(
      duration: HudTokens.med,
      curve: HudTokens.easeOut,
      width: 34,
      height: 20,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: value ? palette.accent : palette.track,
        borderRadius: BorderRadius.circular(999),
      ),
      child: AnimatedAlign(
        duration: HudTokens.slow,
        curve: HudTokens.spring,
        alignment: value ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          width: 16,
          height: 16,
          decoration: const BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            boxShadow: [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 3,
                offset: Offset(0, 1),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      toggled: value,
      enabled: enabled,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? () => onChanged!(!value) : null,
        child: Opacity(opacity: enabled ? 1 : 0.42, child: track),
      ),
    );
  }
}

/// Tier 1 always-visible active mode badges (Visibility of System Status).
///
/// Each badge has two hit areas: the body opens the owning domain popover
/// ([onTapBadgeBody]) and the trailing close area exits the mode
/// ([onExitBadge]). Legacy callers that only pass [onTapBadge] keep the old
/// one-click exit on both areas. Recording / call badges show a live `mm:ss`.
class HudActiveBadgesStrip extends StatelessWidget {
  final List<ActiveStatusBadgeDescriptor> badges;
  final ValueChanged<ActiveStatusBadgeDescriptor>? onTapBadge;
  final ValueChanged<ActiveStatusBadgeDescriptor>? onTapBadgeBody;
  final ValueChanged<ActiveStatusBadgeDescriptor>? onExitBadge;
  final VoidCallback? onTapOverflowCount;

  /// Hides labels (icon + timer + close remain).
  final bool compact;

  /// Round icon-only dots for the collapsed pill; hovering reveals the close
  /// glyph and a tap exits the mode.
  final bool iconOnly;
  final bool vertical;
  final int maxVisible;

  const HudActiveBadgesStrip({
    Key? key,
    required this.badges,
    this.onTapBadge,
    this.onTapBadgeBody,
    this.onExitBadge,
    this.onTapOverflowCount,
    this.compact = false,
    this.iconOnly = false,
    this.vertical = false,
    this.maxVisible = 3,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (badges.isEmpty) return const SizedBox.shrink();
    final palette = HudSurfacePalette.of(context);
    final shown = badges.take(maxVisible).toList(growable: false);
    final overflowCount = badges.length - shown.length;

    final children = <Widget>[
      for (final badge in shown)
        _HudBadgeChip(
          badge: badge,
          compact: compact,
          iconOnly: iconOnly,
          vertical: vertical,
          onBody: onTapBadgeBody ?? onTapBadge,
          onExit: badge.clickThroughOnly
              ? onExitBadge
              : (onExitBadge ?? onTapBadge),
        ),
      if (overflowCount > 0)
        Tooltip(
          message: badges
              .skip(maxVisible)
              .map((b) => translate(b.labelKey))
              .join(', '),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(999),
              onTap: onTapOverflowCount,
              child: Container(
                constraints: BoxConstraints(
                  minWidth: iconOnly ? 28 : 30,
                  minHeight: iconOnly ? 28 : 30,
                ),
                alignment: Alignment.center,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: palette.subtleFill,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: palette.border),
                ),
                child: Text(
                  '+$overflowCount',
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ),
        ),
    ];

    return Flex(
      direction: vertical ? Axis.vertical : Axis.horizontal,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) SizedBox(width: vertical ? 0 : 4, height: vertical ? 4 : 0),
          children[i],
        ],
      ],
    );
  }
}

class _HudBadgeChip extends StatefulWidget {
  final ActiveStatusBadgeDescriptor badge;
  final bool compact;
  final bool iconOnly;
  final bool vertical;
  final ValueChanged<ActiveStatusBadgeDescriptor>? onBody;
  final ValueChanged<ActiveStatusBadgeDescriptor>? onExit;

  const _HudBadgeChip({
    required this.badge,
    required this.compact,
    required this.iconOnly,
    required this.vertical,
    required this.onBody,
    required this.onExit,
  });

  @override
  State<_HudBadgeChip> createState() => _HudBadgeChipState();
}

class _HudBadgeChipState extends State<_HudBadgeChip> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final badge = widget.badge;
    final (bg, fg, _) = palette.toneColors(badge.tone);
    final label = translate(badge.labelKey);
    final startedAt = badge.startedAt;
    final timerStyle = TextStyle(
      color: fg,
      fontSize: 11.5,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    Widget icon = Icon(badge.icon, size: 14, color: fg);
    if (badge.pulse) icon = HudBreathing(child: icon);
    final timer = startedAt != null
        ? HudElapsedText(startedAt: startedAt, style: timerStyle)
        : null;
    final exitTip = translate(badge.exitLabelKey);

    if (widget.iconOnly) {
      final showClose = _hover && widget.onExit != null;
      final wide = timer != null && !widget.vertical;
      return Tooltip(
        message: widget.onExit != null ? '$label · $exitTip' : label,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hover = true),
          onExit: (_) => setState(() => _hover = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onExit == null ? null : () => widget.onExit!(badge),
            child: AnimatedContainer(
              duration: HudTokens.fast,
              height: 28,
              constraints: const BoxConstraints(minWidth: 28),
              padding: EdgeInsets.symmetric(horizontal: wide ? 8 : 0),
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  showClose ? Icon(Icons.close, size: 13, color: fg) : icon,
                  if (wide) ...[const SizedBox(width: 5), timer],
                ],
              ),
            ),
          ),
        ),
      );
    }

    final showLabel = !widget.compact && !widget.vertical;
    final body = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: widget.onBody == null ? null : () => widget.onBody!(badge),
        child: Padding(
          padding: widget.vertical
              ? const EdgeInsets.fromLTRB(0, 7, 0, 3)
              : EdgeInsets.only(left: 9, right: widget.onExit != null ? 3 : 9),
          child: Flex(
            direction: widget.vertical ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              if (showLabel) ...[
                const SizedBox(width: 6),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 140),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      height: 1.15,
                    ),
                  ),
                ),
              ],
              if (timer != null && !widget.vertical) ...[
                const SizedBox(width: 6),
                timer,
              ],
            ],
          ),
        ),
      ),
    );

    final close = widget.onExit == null
        ? null
        : Tooltip(
            message: exitTip,
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: () => widget.onExit!(badge),
                hoverColor: fg.withOpacity(0.22),
                child: SizedBox(
                  width: widget.vertical ? 34 : 24,
                  height: widget.vertical ? 20 : 28,
                  child: Icon(Icons.close, size: 12, color: fg.withOpacity(0.8)),
                ),
              ),
            ),
          );

    return Tooltip(
      message: label,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(9),
        child: Container(
          width: widget.vertical ? 34 : null,
          height: widget.vertical ? null : (widget.compact ? 28 : 30),
          color: bg,
          child: Flex(
            direction: widget.vertical ? Axis.vertical : Axis.horizontal,
            mainAxisSize: MainAxisSize.min,
            children: [body, if (close != null) close],
          ),
        ),
      ),
    );
  }
}

/// Click-through escape hint shown while Relative Mouse capture is active.
///
/// Starts with the full hint (mode name plus OS-specific release and app
/// switch keys), collapses to icon plus keycaps after 3.5 seconds, and
/// expands again on hover without ever intercepting pointer clicks.
class HudRelativeMouseEscapePill extends StatefulWidget {
  final String? shortcutHint;
  final bool? isMacOSOverride;
  final bool autoCompact;
  final Alignment alignment;
  final EdgeInsets margin;

  const HudRelativeMouseEscapePill({
    Key? key,
    this.shortcutHint,
    this.isMacOSOverride,
    this.autoCompact = true,
    this.alignment = Alignment.topCenter,
    this.margin = const EdgeInsets.only(top: 10),
  }) : super(key: key);

  static String formatExitHint({
    String? shortcutHint,
    bool? isMac,
  }) {
    final mac = isMac ?? isMacOS;
    final builtInExit = mac ? 'Cmd+G' : 'Ctrl+Alt';
    final osSwitch = mac ? 'Cmd+Tab' : 'Alt+Tab';
    final parts = <String>[];
    final custom = shortcutHint?.trim();
    if (custom != null && custom.isNotEmpty) {
      parts.add(custom);
    }
    if (!parts.contains(builtInExit)) {
      parts.add(builtInExit);
    }
    if (!parts.contains(osSwitch)) {
      parts.add(osSwitch);
    }
    return parts.join(' / ');
  }

  static List<String> releaseKeys(bool mac) =>
      mac ? const ['\u2318', 'G'] : const ['Ctrl', 'Alt'];

  static List<String> switchAppKeys(bool mac) =>
      mac ? const ['\u2318', 'Tab'] : const ['Alt', 'Tab'];

  @override
  State<HudRelativeMouseEscapePill> createState() =>
      _HudRelativeMouseEscapePillState();
}

class _HudRelativeMouseEscapePillState
    extends State<HudRelativeMouseEscapePill> {
  Timer? _compactTimer;
  bool _compact = false;
  bool _hover = false;

  @override
  void initState() {
    super.initState();
    if (widget.autoCompact) {
      _compactTimer = Timer(HudTokens.escapeCompactDelay, () {
        if (mounted) setState(() => _compact = true);
      });
    }
  }

  @override
  void dispose() {
    _compactTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final mac = widget.isMacOSOverride ?? isMacOS;
    final hint = HudRelativeMouseEscapePill.formatExitHint(
      shortcutHint: widget.shortcutHint,
      isMac: mac,
    );
    final compact = _compact && !_hover;
    final keys = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        HudKeycapRow(HudRelativeMouseEscapePill.releaseKeys(mac), dense: true),
        Container(
          width: 1,
          height: 14,
          margin: const EdgeInsets.symmetric(horizontal: 8),
          color: palette.border,
        ),
        HudKeycapRow(HudRelativeMouseEscapePill.switchAppKeys(mac), dense: true),
      ],
    );
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.gamepad_outlined, size: 15, color: palette.accent),
        const SizedBox(width: 8),
        if (compact)
          keys
        else
          Flexible(
            child: Text(
              '${translate('Relative mouse mode')} · $hint',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.fg,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
      ],
    );
    return SafeArea(
      child: Align(
        alignment: widget.alignment,
        child: Padding(
          padding: widget.margin,
          child: MouseRegion(
            opaque: false,
            hitTestBehavior: HitTestBehavior.translucent,
            onEnter: (_) => setState(() => _hover = true),
            onExit: (_) => setState(() => _hover = false),
            child: IgnorePointer(
              child: Material(
                type: MaterialType.transparency,
                child: AnimatedOpacity(
                  duration: HudTokens.slow,
                  opacity: compact ? 0.82 : 1,
                  child: HudGlassSurface(
                    level: HudSurfaceLevel.glassStrong,
                    borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 9,
                    ),
                    child: AnimatedSize(
                      duration: HudTokens.slow,
                      curve: HudTokens.easeOut,
                      child: content,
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

/// Shared inline custom scale slider for non-modal Tier 2 Display Popover.
class HudCustomScaleSlider extends StatefulWidget {
  final FFI ffi;
  final ValueChanged<int>? onChanged;

  const HudCustomScaleSlider({
    Key? key,
    required this.ffi,
    this.onChanged,
  }) : super(key: key);

  @override
  State<HudCustomScaleSlider> createState() => _HudCustomScaleSliderState();
}

class _HudCustomScaleSliderState
    extends CustomScaleControls<HudCustomScaleSlider> {
  @override
  FFI get ffi => widget.ffi;

  @override
  ValueChanged<int>? get onScaleChanged => widget.onChanged;

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return Row(
      children: [
        IconButton(
          iconSize: 16,
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          tooltip: translate('Decrease'),
          onPressed: () => nudgeScale(-5),
          icon: Icon(Icons.remove, color: palette.fg),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: palette.accent,
              thumbColor: palette.accent,
              overlayColor: palette.accent.withOpacity(0.14),
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
            ),
            child: Slider(
              value: scalePos,
              min: 0.0,
              max: 1.0,
              divisions: (CustomScaleControls.maxPercent -
                      CustomScaleControls.minPercent)
                  .round(),
              onChanged: onSliderChanged,
            ),
          ),
        ),
        IconButton(
          iconSize: 16,
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          tooltip: translate('Increase'),
          onPressed: () => nudgeScale(5),
          icon: Icon(Icons.add, color: palette.fg),
        ),
        SizedBox(
          width: 44,
          child: Text(
            '$scaleValue%',
            textAlign: TextAlign.right,
            style: TextStyle(
              color: palette.accent,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

/// Shared Tier 2 non-modal Popover body for every Mental-Model domain.
///
/// Consumes [SessionCapabilityStore.snapshot] synchronously (zero
/// [FutureBuilder]s on open) and keeps itself open for continuous controls.
class HudDomainPopoverContent extends StatefulWidget {
  final CommandDomain domain;
  final String id;
  final FFI ffi;
  final SessionCapabilityStore store;
  final SessionCommandContext Function({bool dismissAfter}) contextFactory;
  final List<CommandDomain> overflowDomains;
  final ValueChanged<CommandDomain>? onNavigateDomain;
  final VoidCallback? onOpenCommandPalette;
  final VoidCallback? onToggleGestureHelp;
  final bool? gestureHelpVisible;
  final VoidCallback? onToggleMobileTouchMode;
  final ValueChanged<bool>? onTwoFingerScrollChanged;

  const HudDomainPopoverContent({
    Key? key,
    required this.domain,
    required this.id,
    required this.ffi,
    required this.store,
    required this.contextFactory,
    this.overflowDomains = const [],
    this.onNavigateDomain,
    this.onOpenCommandPalette,
    this.onToggleGestureHelp,
    this.gestureHelpVisible,
    this.onToggleMobileTouchMode,
    this.onTwoFingerScrollChanged,
  }) : super(key: key);

  @override
  State<HudDomainPopoverContent> createState() =>
      _HudDomainPopoverContentState();
}

class _HudDomainPopoverContentState extends State<HudDomainPopoverContent> {
  bool _resolutionsExpanded = false;
  bool _virtualDisplayExpanded = false;
  Resolution? _localResolution;
  late final TextEditingController _customWidthCtrl;
  late final TextEditingController _customHeightCtrl;

  FFI get ffi => widget.ffi;
  PeerInfo get pi => ffi.ffiModel.pi;

  @override
  void initState() {
    super.initState();
    _localResolution = _loadLocalResolution();
    final rect = _scaledDisplayRect();
    _customWidthCtrl =
        TextEditingController(text: rect?.width.toInt().toString() ?? '');
    _customHeightCtrl =
        TextEditingController(text: rect?.height.toInt().toString() ?? '');
  }

  Resolution? _loadLocalResolution() {
    if (isMobile) return null;
    try {
      final mainDisplay = bind.mainGetMainDisplay();
      if (mainDisplay.isEmpty) return null;
      final decoded = jsonDecode(mainDisplay);
      if (decoded is Map && decoded['w'] != null && decoded['h'] != null) {
        var w = (decoded['w'] as num).toInt();
        var h = (decoded['h'] as num).toInt();
        if (isWeb && decoded['scaleFactor'] != null) {
          final sf = (decoded['scaleFactor'] as num).toDouble();
          if (sf > 0) {
            w = (w / sf).toInt();
            h = (h / sf).toInt();
          }
        }
        if (w > 0 && h > 0) {
          return Resolution(w, h);
        }
      }
    } catch (e) {
      debugPrint('Failed to decode main display resolution: $e');
    }
    return null;
  }

  Resolution? _bestFitLocalResolution(SessionCapabilitySnapshot snap) {
    final local = _localResolution;
    if (local == null) return null;
    if (snap.isVirtualDisplayResolution) return local;
    for (final r in pi.resolutions) {
      if (r.width == local.width && r.height == local.height) {
        return r;
      }
    }
    return null;
  }

  @override
  void dispose() {
    _customWidthCtrl.dispose();
    _customHeightCtrl.dispose();
    super.dispose();
  }

  Rect? _scaledDisplayRect() {
    final scale = pi.scaleOfDisplay(pi.currentDisplay);
    final rect = ffi.ffiModel.rect;
    if (rect == null) return null;
    return Rect.fromLTWH(
      rect.left,
      rect.top,
      rect.width / scale,
      rect.height / scale,
    );
  }

  Future<void> _exec(String commandId,
      {bool dismiss = false, Object? arg}) async {
    await SessionCommandRegistry.execute(
      commandId,
      widget.contextFactory(dismissAfter: dismiss),
      arg: arg,
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final snap = widget.store.snapshot.value;
      final palette = HudSurfacePalette.of(context);
      switch (widget.domain) {
        case CommandDomain.display:
          return _buildDisplayDomain(context, palette, snap);
        case CommandDomain.control:
          return _buildControlDomain(context, palette, snap);
        case CommandDomain.channels:
          return _buildChannelsDomain(context, palette, snap);
        case CommandDomain.tools:
          return _buildToolsDomain(context, palette, snap);
        case CommandDomain.collab:
          return _buildCollabDomain(context, palette, snap);
        case CommandDomain.security:
        case CommandDomain.danger:
          return _buildSecurityDomain(context, palette, snap);
        case CommandDomain.hudChrome:
          return _buildOverflowDomain(context, palette, snap);
      }
    });
  }

  // ── Shared Layout Primitives ───────────────────────────────────────────────

  static final Map<String, bool> _advancedMemory = {};

  Widget _sectionHeader(
    HudSurfacePalette palette,
    String title, {
    String? summary,
    CommandBoundary? boundary,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.faintFg,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
              ),
            ),
          ),
          if (boundary != null) ...[
            const SizedBox(width: 6),
            HudBoundaryTag(boundary: boundary, dense: true),
          ],
          const Spacer(),
          if (summary != null && summary.isNotEmpty) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                summary,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: TextStyle(
                  color: palette.mutedFg,
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionDivider(HudSurfacePalette palette) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Divider(height: 1, thickness: 1, color: palette.border),
    );
  }

  Widget _iconBox(
    HudSurfacePalette palette,
    IconData icon, {
    Color? color,
    Color? fill,
  }) {
    return Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: fill ?? palette.subtleFill,
        borderRadius: BorderRadius.circular(HudTokens.radiusSm),
      ),
      child: Icon(icon, size: 15, color: color ?? palette.mutedFg),
    );
  }

  Widget _toggleRow(
    HudSurfacePalette palette, {
    required String commandId,
    required SessionCapabilitySnapshot snap,
    required bool value,
    String? labelOverride,
    String? description,
    double indent = 0,
  }) {
    final desc = SessionCommandRegistry.byId(commandId);
    if (desc == null) return const SizedBox.shrink();
    final availability = desc.evaluate(snap);
    if (availability is CommandHidden) return const SizedBox.shrink();
    final disabled = availability is CommandDisabled ? availability : null;
    final shortcut = desc.shortcutActionId != null
        ? ShortcutDisplay.formatFor(desc.shortcutActionId!)
        : null;
    final dim = disabled != null ? 0.42 : 1.0;

    return Padding(
      padding: EdgeInsets.only(left: indent, bottom: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusMd),
        onTap: disabled != null ? null : () => _exec(commandId),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Opacity(
                opacity: dim,
                child: _iconBox(
                  palette,
                  desc.icon,
                  color: value ? palette.accent : palette.mutedFg,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Opacity(
                      opacity: dim,
                      child: Text(
                        labelOverride ?? translate(desc.labelKey),
                        maxLines: 2,
                        softWrap: true,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.fg,
                          fontSize: 13,
                          height: 1.25,
                        ),
                      ),
                    ),
                    if (description != null && disabled == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.faintFg,
                            fontSize: 11.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                    if (disabled != null) _disabledReasonRow(palette, disabled),
                    if (disabled == null && description == null && shortcut != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          shortcut,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.faintFg,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              HudSwitch(
                value: value,
                onChanged: disabled != null ? null : (_) => _exec(commandId),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _actionRow(
    HudSurfacePalette palette, {
    required String commandId,
    required SessionCapabilitySnapshot snap,
    String? labelOverride,
    String? description,
    bool dismiss = true,
    bool danger = false,
    Widget? trailing,
  }) {
    final desc = SessionCommandRegistry.byId(commandId);
    if (desc == null) return const SizedBox.shrink();
    final availability = desc.evaluate(snap);
    if (availability is CommandHidden) return const SizedBox.shrink();
    final disabled = availability is CommandDisabled ? availability : null;
    final shortcut = desc.shortcutActionId != null
        ? ShortcutDisplay.formatFor(desc.shortcutActionId!)
        : null;
    final dim = disabled != null ? 0.42 : 1.0;

    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusMd),
        hoverColor: danger ? palette.dangerBg : null,
        onTap: disabled != null
            ? null
            : () => _exec(commandId, dismiss: dismiss),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            children: [
              Opacity(
                opacity: dim,
                child: _iconBox(
                  palette,
                  desc.icon,
                  color: danger ? palette.dangerFg : palette.mutedFg,
                  fill: danger ? palette.dangerBg : null,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Opacity(
                      opacity: dim,
                      child: Text(
                        labelOverride ?? translate(desc.labelKey),
                        maxLines: 2,
                        softWrap: true,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: palette.fg,
                          fontSize: 13,
                          fontWeight:
                              danger ? FontWeight.w500 : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (description != null && disabled == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          description,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.faintFg,
                            fontSize: 11.5,
                          ),
                        ),
                      ),
                    if (disabled != null)
                      _disabledReasonRow(palette, disabled),
                  ],
                ),
              ),
              if (shortcut != null && disabled == null) ...[
                const SizedBox(width: 8),
                Text(
                  shortcut,
                  style: TextStyle(
                    color: danger
                        ? palette.dangerFg.withOpacity(0.8)
                        : palette.faintFg,
                    fontSize: 10.5,
                  ),
                ),
              ],
              if (trailing != null) ...[
                const SizedBox(width: 4),
                trailing,
              ] else if (disabled == null) ...[
                const SizedBox(width: 4),
                Icon(Icons.chevron_right, size: 16, color: palette.faintFg),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _quickFixButton(HudSurfacePalette palette, String fixCommandId) {
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusXs),
        onTap: () => _exec(fixCommandId),
        child: Container(
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          decoration: BoxDecoration(
            color: palette.accentSoft,
            borderRadius: BorderRadius.circular(HudTokens.radiusXs),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.auto_fix_high_outlined, size: 12, color: palette.accent),
              const SizedBox(width: 4),
              Text(
                translate(SessionCommandRegistry.quickFixLabelKey(fixCommandId)),
                style: TextStyle(
                  color: palette.accent,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _disabledReasonRow(
      HudSurfacePalette palette, CommandDisabled disabled) {
    final reasonText = disabled.detailSuffix != null
        ? '${translate(disabled.reasonKey)} (${disabled.detailSuffix})'
        : translate(disabled.reasonKey);
    return Padding(
      padding: const EdgeInsets.only(top: 3),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.info_outline, size: 12, color: palette.warningFg),
          Text(
            reasonText,
            style: TextStyle(color: palette.warningFg, fontSize: 11.5),
          ),
          if (disabled.quickFixCommandId != null)
            _quickFixButton(palette, disabled.quickFixCommandId!),
        ],
      ),
    );
  }

  Widget _segmentedChip(
    HudSurfacePalette palette, {
    required String label,
    required bool selected,
    required VoidCallback? onTap,
    IconData? icon,
  }) {
    final enabled = onTap != null;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusSm),
        onTap: onTap,
        child: AnimatedContainer(
          duration: HudTokens.fast,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            color: selected ? palette.accentSoft : palette.subtleFill,
            borderRadius: BorderRadius.circular(HudTokens.radiusSm),
            border: Border.all(
              color: selected ? Colors.transparent : palette.border,
              width: 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 14,
                  color: selected ? palette.accent : palette.mutedFg,
                ),
                const SizedBox(width: 5),
              ],
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: !enabled
                        ? palette.faintFg
                        : (selected ? palette.accent : palette.fg),
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _advancedExpander(
    HudSurfacePalette palette, {
    required String memoryKey,
    String? summary,
    required List<Widget> children,
  }) {
    final expanded = _advancedMemory[memoryKey] ?? false;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(HudTokens.radiusSm),
          onTap: () => setState(() => _advancedMemory[memoryKey] = !expanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
            child: Row(
              children: [
                Icon(Icons.tune_outlined, size: 15, color: palette.mutedFg),
                const SizedBox(width: 8),
                Text(
                  translate('Advanced'),
                  style: TextStyle(
                    color: palette.mutedFg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  decoration: BoxDecoration(
                    color: palette.subtleFill,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(color: palette.border),
                  ),
                  child: Text(
                    'TIER 3',
                    style: TextStyle(
                      color: palette.faintFg,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    summary ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(color: palette.faintFg, fontSize: 11.5),
                  ),
                ),
                const SizedBox(width: 4),
                AnimatedRotation(
                  turns: expanded ? 0.5 : 0,
                  duration: HudTokens.med,
                  curve: HudTokens.easeOut,
                  child: Icon(
                    Icons.keyboard_arrow_down,
                    size: 18,
                    color: palette.faintFg,
                  ),
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
          ),
      ],
    );
  }

  Widget _unsupportedFooter(
    HudSurfacePalette palette,
    CommandDomain domain,
    SessionCapabilitySnapshot snap,
  ) {
    final hidden = SessionCommandRegistry.unsupportedInDomain(domain, snap);
    if (hidden.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Tooltip(
        message: hidden.map((d) => translate(d.labelKey)).join(', '),
        child: Row(
          children: [
            Icon(Icons.info_outline, size: 12, color: palette.faintFg),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                '${translate('Hidden because this remote does not support them')}: ${hidden.length}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: palette.faintFg, fontSize: 11.5),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── 1. Display & Viewport Domain ───────────────────────────────────────────

  Widget _buildDisplayDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final scaleSummary = snap.viewStyle == kRemoteViewStyleCustom
        ? '${snap.customScalePercent}%'
        : (snap.viewStyle == kRemoteViewStyleOriginal
            ? translate('Scale original')
            : translate('Scale adaptive'));

    final qualitySummary = snap.imageQuality == kRemoteImageQualityBest
        ? translate('Good image quality')
        : (snap.imageQuality == kRemoteImageQualityLow
            ? translate('Optimize reaction time')
            : (snap.imageQuality == kRemoteImageQualityCustom
                ? translate('Custom')
                : translate('Balanced')));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Spatial multi-monitor topology selector
        if (snap.displaysCount > 1 && snap.supportsDisplaySwitchNow) ...[
          _sectionHeader(
            palette,
            translate('Monitor'),
            boundary: CommandBoundary.host,
            summary: snap.currentDisplay == kAllDisplayValue
                ? translate('All monitors')
                : '#${snap.currentDisplay + 1} / ${snap.displaysCount}',
          ),
          _buildSpatialMonitorMap(palette, snap),
          if (snap.isDesktopClient && !snap.isWebClient) ...[
            const SizedBox(height: 4),
            _toggleRow(
              palette,
              commandId: kHudCommandToggleDisplaysIndividualWindows,
              snap: snap,
              value: snap.displaysAsIndividualWindows,
            ),
            _toggleRow(
              palette,
              commandId: kHudCommandToggleUseAllMyDisplays,
              snap: snap,
              value: snap.useAllMyDisplays,
            ),
          ],
          _sectionDivider(palette),
        ],

        // Viewport scaling + continuous slider
        _sectionHeader(
          palette,
          translate('Scale'),
          boundary: CommandBoundary.client,
          summary: scaleSummary,
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _segmentedChip(
              palette,
              label: translate('Scale original'),
              selected: snap.viewStyle == kRemoteViewStyleOriginal,
              onTap: () => _exec(kShortcutActionViewModeOriginal),
            ),
            _segmentedChip(
              palette,
              label: translate('Scale adaptive'),
              selected: snap.viewStyle == kRemoteViewStyleAdaptive,
              onTap: () => _exec(kShortcutActionViewModeAdaptive),
            ),
            _segmentedChip(
              palette,
              label: translate('Scale custom'),
              selected: snap.viewStyle == kRemoteViewStyleCustom,
              onTap: () => _exec(kShortcutActionViewModeCustom),
            ),
          ],
        ),
        if (snap.viewStyle == kRemoteViewStyleCustom) ...[
          const SizedBox(height: 6),
          HudCustomScaleSlider(
            ffi: ffi,
            onChanged: (percent) {
              widget.store.applyOptimistic(
                (s) => s.copyWith(customScalePercent: percent),
              );
            },
          ),
        ],
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            if (snap.isDesktopClient &&
                !snap.isWebClient &&
                snap.canAdjustWindow &&
                !snap.isFullscreen)
              _segmentedChip(
                palette,
                icon: Icons.aspect_ratio_outlined,
                label: translate('Adjust Window'),
                selected: false,
                onTap: () => _exec(kHudCommandAdjustWindow, dismiss: true),
              ),
            if (snap.isMobileClient) ...[
              _segmentedChip(
                palette,
                icon: Icons.screen_rotation_outlined,
                label: translate('Rotate screen'),
                selected: false,
                onTap: () => _exec(kHudCommandRotateScreen, dismiss: true),
              ),
              _segmentedChip(
                palette,
                icon: snap.canvasLocked ? Icons.lock : Icons.lock_open_outlined,
                label: translate('Lock canvas'),
                selected: snap.canvasLocked,
                onTap: () => _exec(kHudCommandLockCanvas),
              ),
              _segmentedChip(
                palette,
                icon: Icons.center_focus_strong_outlined,
                label: translate('Reset canvas'),
                selected: false,
                onTap: () => _exec(kShortcutActionResetCanvas),
              ),
            ],
            if (snap.peerVersion.isNotEmpty)
              _segmentedChip(
                palette,
                icon: Icons.refresh_outlined,
                label: translate('Refresh'),
                selected: false,
                onTap: () => _exec(kShortcutActionRefresh),
              ),
          ],
        ),
        _sectionDivider(palette),

        // Image Quality
        _sectionHeader(
          palette,
          translate('Image Quality'),
          boundary: CommandBoundary.host,
          summary: qualitySummary,
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _segmentedChip(
              palette,
              label: translate('Good image quality'),
              selected: snap.imageQuality == kRemoteImageQualityBest,
              onTap: () => _exec(kShortcutActionImageQualityBest),
            ),
            _segmentedChip(
              palette,
              label: translate('Balanced'),
              selected: snap.imageQuality == kRemoteImageQualityBalanced,
              onTap: () => _exec(kShortcutActionImageQualityBalanced),
            ),
            _segmentedChip(
              palette,
              label: translate('Optimize reaction time'),
              selected: snap.imageQuality == kRemoteImageQualityLow,
              onTap: () => _exec(kShortcutActionImageQualityLow),
            ),
            _segmentedChip(
              palette,
              label: translate('Custom'),
              selected: snap.imageQuality == kRemoteImageQualityCustom,
              onTap: () => _exec(kHudCommandImageQualityCustom, dismiss: true),
            ),
          ],
        ),

        // Inline Resolution section (replaces hover submenu)
        if (snap.isDefaultConn &&
            snap.keyboardEnabled &&
            (snap.isVirtualDisplayResolution || snap.resolutionsCount > 1)) ...[
          _sectionDivider(palette),
          if (snap.currentDisplay == kAllDisplayValue) ...[
            _sectionHeader(
              palette,
              translate('Resolution'),
              boundary: CommandBoundary.host,
            ),
            _disabledReasonRow(
              palette,
              const CommandDisabled(
                'Unavailable while showing all monitors',
                quickFixCommandId: kHudCommandSwitchToFirstDisplay,
              ),
            ),
          ] else
            _buildResolutionInlineSection(palette, snap),
        ],

        // Inline Virtual Display section
        if (snap.isDefaultConn && snap.supportsVirtualDisplay) ...[
          _sectionDivider(palette),
          _buildVirtualDisplayInlineSection(palette, snap),
        ],

        // Tier 3 Advanced Video, Cursor & Scroll
        _sectionDivider(palette),
        _advancedExpander(
          palette,
          memoryKey: 'display',
          summary: [
            if (snap.hasAlternativeCodecs) translate('Codec'),
            translate('True color (4:4:4)'),
            translate('Show quality monitor'),
          ].join(' · '),
          children: [
            if (snap.hasAlternativeCodecs) ...[
              _sectionHeader(
                palette,
                translate('Codec'),
                summary: snap.codecPreference == 'auto' &&
                        snap.activeCodecFormat != null
                    ? '${translate('Auto')} (${snap.activeCodecFormat})'
                    : snap.codecPreference.toUpperCase(),
              ),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _segmentedChip(
                    palette,
                    label: translate('Auto'),
                    selected: snap.codecPreference == 'auto',
                    onTap: () => _exec(kShortcutActionCodecAuto),
                  ),
                  if (snap.codecVp8Supported)
                    _segmentedChip(
                      palette,
                      label: 'VP8',
                      selected: snap.codecPreference == 'vp8',
                      onTap: () => _exec(kShortcutActionCodecVp8),
                    ),
                  _segmentedChip(
                    palette,
                    label: 'VP9',
                    selected: snap.codecPreference == 'vp9',
                    onTap: () => _exec(kShortcutActionCodecVp9),
                  ),
                  if (snap.codecAv1Supported)
                    _segmentedChip(
                      palette,
                      label: 'AV1',
                      selected: snap.codecPreference == 'av1',
                      onTap: () => _exec(kShortcutActionCodecAv1),
                    ),
                  if (snap.codecH264Supported)
                    _segmentedChip(
                      palette,
                      label: 'H264',
                      selected: snap.codecPreference == 'h264',
                      onTap: () => _exec(kShortcutActionCodecH264),
                    ),
                  if (snap.codecH265Supported)
                    _segmentedChip(
                      palette,
                      label: 'H265',
                      selected: snap.codecPreference == 'h265',
                      onTap: () => _exec(kShortcutActionCodecH265),
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleTrueColor,
              snap: snap,
              value: snap.trueColor,
            ),
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleQualityMonitor,
              snap: snap,
              value: snap.showQualityMonitor,
            ),
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleShowRemoteCursor,
              snap: snap,
              value: snap.showRemoteCursor,
            ),
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleFollowRemoteCursor,
              snap: snap,
              value: snap.followRemoteCursor,
            ),
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleFollowRemoteWindow,
              snap: snap,
              value: snap.followRemoteWindow,
            ),
            _toggleRow(
              palette,
              commandId: kShortcutActionToggleZoomCursor,
              snap: snap,
              value: snap.zoomCursor,
            ),
            if (snap.isDesktopClient &&
                (snap.viewStyle == kRemoteViewStyleOriginal ||
                    snap.viewStyle == kRemoteViewStyleCustom)) ...[
              const SizedBox(height: 6),
              _buildScrollStyleSection(palette, snap),
            ],
          ],
        ),
        _unsupportedFooter(palette, CommandDomain.display, snap),
      ],
    );
  }

  Widget _buildSpatialMonitorMap(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final rect = ffi.ffiModel.globalDisplaysRect();
    final displays = pi.displays;

    void selectMonitor(int index) {
      if (snap.currentDisplay == index) return;
      if (snap.isDesktopClient &&
          snap.isSupportMultiDisplay &&
          snap.displaysAsIndividualWindows) {
        openMonitorInNewTabOrWindow(index, widget.id, pi);
      } else {
        openMonitorInTheSameTab(index, ffi, pi, updateCursorPos: isMobile);
        widget.store.applyOptimistic((s) => s.copyWith(currentDisplay: index));
      }
    }

    final selected = snap.currentDisplay == kAllDisplayValue
        ? {for (var i = 0; i < displays.length; i++) i}
        : {snap.currentDisplay};
    final Widget spatialCanvas;
    if (rect != null && rect.width > 0 && rect.height > 0) {
      spatialCanvas = HudMonitorTopology(
        monitors: hudMonitorRectsOf(pi),
        selected: selected,
        onSelect: selectMonitor,
        height: 112,
        primaryLabel: translate('Primary'),
      );
    } else {
      spatialCanvas = Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (var i = 0; i < displays.length; i++)
            _segmentedChip(
              palette,
              label: '${i + 1}',
              selected: snap.currentDisplay == i,
              onTap: () => selectMonitor(i),
            ),
        ],
      );
    }

    return Container(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          spatialCanvas,
          if (snap.isDesktopClient &&
              !snap.isWebClient &&
              snap.isSupportMultiDisplay &&
              displays.length > 1) ...[
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: _segmentedChip(
                palette,
                icon: Icons.view_carousel_outlined,
                label: translate('All monitors'),
                selected: snap.currentDisplay == kAllDisplayValue,
                onTap: () => selectMonitor(kAllDisplayValue),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildResolutionInlineSection(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final rect = _scaledDisplayRect();
    final curLabel = rect != null
        ? '${rect.width.toInt()}x${rect.height.toInt()}'
        : '';
    final display = pi.tryGetDisplayIfNotAllDisplay();
    final resolutions = pi.resolutions;
    final showOriginalBtn = display != null &&
        snap.isOriginalResolutionSet &&
        !snap.isOriginalResolution &&
        (snap.isVirtualDisplayResolution ||
            resolutions.any((e) =>
                e.width == display.originalWidth &&
                e.height == display.originalHeight));
    final bestFitLocal = _bestFitLocalResolution(snap);
    final showFitLocalBtn = bestFitLocal != null &&
        (bestFitLocal.width != rect?.width.toInt() ||
            bestFitLocal.height != rect?.height.toInt());

    Future<void> changeRes(int w, int h) async {
      if (pi.currentDisplay == kAllDisplayValue) return;
      await bind.sessionChangeResolution(
        sessionId: ffi.sessionId,
        display: pi.currentDisplay,
        width: w,
        height: h,
      );
      widget.store.syncNow(ffi);
      final adjustor = widget.contextFactory(dismissAfter: false).screenAdjustor;
      if (adjustor != null && !isWeb) {
        Future.delayed(const Duration(seconds: 3), () async {
          if (ffi.closed) return;
          final curRect = ffi.ffiModel.rect;
          if (curRect == null) return;
          if (w == curRect.width.toInt() && h == curRect.height.toInt()) {
            if (!await adjustor.isWindowCanBeAdjusted()) return;
            if (adjustor.isFullscreen) return;
            if ((await adjustor.isWindowMaximized()) == false) {
              adjustor.doAdjustWindow();
            }
          }
        });
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () =>
              setState(() => _resolutionsExpanded = !_resolutionsExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Text(
                  translate('Resolution'),
                  style: TextStyle(
                    color: palette.faintFg,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(width: 6),
                const HudBoundaryTag(boundary: CommandBoundary.host, dense: true),
                const Spacer(),
                Text(
                  curLabel,
                  style: TextStyle(
                    color: palette.accent,
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(
                  _resolutionsExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 16,
                  color: palette.mutedFg,
                ),
              ],
            ),
          ),
        ),
        if (_resolutionsExpanded) ...[
          const SizedBox(height: 6),
          if (showOriginalBtn || showFitLocalBtn)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  if (showOriginalBtn)
                    _segmentedChip(
                      palette,
                      label:
                          '${translate('resolution_original_tip')} ${display.originalWidth}x${display.originalHeight}',
                      selected: false,
                      onTap: snap.viewOnly
                          ? null
                          : () => changeRes(
                              display.originalWidth, display.originalHeight),
                    ),
                  if (showFitLocalBtn)
                    _segmentedChip(
                      palette,
                      label:
                          '${translate('resolution_fit_local_tip')} ${bestFitLocal.width}x${bestFitLocal.height}',
                      selected: false,
                      onTap: snap.viewOnly
                          ? null
                          : () => changeRes(
                              bestFitLocal.width, bestFitLocal.height),
                    ),
                ],
              ),
            ),
          if (snap.isVirtualDisplayResolution)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Text(
                        translate('resolution_custom_tip'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: palette.mutedFg, fontSize: 11),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 62,
                    child: TextField(
                      controller: _customWidthCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      style: TextStyle(color: palette.fg, fontSize: 12),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 6),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(6)),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text('x', style: TextStyle(color: palette.mutedFg)),
                  ),
                  SizedBox(
                    width: 62,
                    child: TextField(
                      controller: _customHeightCtrl,
                      keyboardType: TextInputType.number,
                      inputFormatters: [
                        FilteringTextInputFormatter.digitsOnly,
                        LengthLimitingTextInputFormatter(4),
                      ],
                      style: TextStyle(color: palette.fg, fontSize: 12),
                      decoration: InputDecoration(
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 6),
                        border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(6)),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  _segmentedChip(
                    palette,
                    label: translate('OK'),
                    selected: false,
                    onTap: snap.viewOnly
                        ? null
                        : () {
                            final w = int.tryParse(_customWidthCtrl.text);
                            final h = int.tryParse(_customHeightCtrl.text);
                            if (w != null && h != null && w > 0 && h > 0) {
                              changeRes(w, h);
                            }
                          },
                  ),
                ],
              ),
            ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              if (rect == null && resolutions.isEmpty)
                for (var i = 0; i < 4; i++)
                  const HudSkeletonBlock(width: 94, height: 30),
              for (final r in resolutions)
                _segmentedChip(
                  palette,
                  label: '${r.width}x${r.height}',
                  selected: curLabel == '${r.width}x${r.height}',
                  onTap: snap.viewOnly ? null : () => changeRes(r.width, r.height),
                ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _buildVirtualDisplayInlineSection(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final blockedByPrivacy = snap.privacyModeActive.isNotEmpty;
    final activeCount = snap.supportsAmyuniIdd
        ? snap.amyuniVirtualDisplayCount
        : snap.rustDeskVirtualDisplays.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(
              () => _virtualDisplayExpanded = !_virtualDisplayExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    translate('Virtual display'),
                    style: TextStyle(
                      color: palette.mutedFg,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (activeCount > 0) ...[
                  Text(
                    '$activeCount',
                    style: TextStyle(
                      color: palette.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 4),
                ],
                Icon(
                  _virtualDisplayExpanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_down,
                  size: 16,
                  color: palette.mutedFg,
                ),
              ],
            ),
          ),
        ),
        if (_virtualDisplayExpanded) ...[
          const SizedBox(height: 6),
          if (snap.supportsRustDeskIdd)
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (var i = 0; i < kMaxVirtualDisplayCount; i++)
                  _segmentedChip(
                    palette,
                    label: '${translate('Virtual display')} ${i + 1}',
                    selected: snap.rustDeskVirtualDisplays.contains(i + 1),
                    onTap: blockedByPrivacy
                        ? null
                        : () {
                            final on =
                                !snap.rustDeskVirtualDisplays.contains(i + 1);
                            bind.sessionToggleVirtualDisplay(
                              sessionId: ffi.sessionId,
                              index: i + 1,
                              on: on,
                            );
                          },
                  ),
              ],
            ),
          if (snap.supportsAmyuniIdd)
            Row(
              children: [
                IconButton(
                  iconSize: 18,
                  onPressed: blockedByPrivacy ||
                          snap.amyuniVirtualDisplayCount == 0
                      ? null
                      : () => bind.sessionToggleVirtualDisplay(
                            sessionId: ffi.sessionId,
                            index: 0,
                            on: false,
                          ),
                  icon: const Icon(Icons.remove),
                ),
                Text(
                  '${snap.amyuniVirtualDisplayCount}',
                  style: TextStyle(
                    color: palette.fg,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                IconButton(
                  iconSize: 18,
                  onPressed: blockedByPrivacy ||
                          snap.amyuniVirtualDisplayCount >= 4
                      ? null
                      : () => bind.sessionToggleVirtualDisplay(
                            sessionId: ffi.sessionId,
                            index: 0,
                            on: true,
                          ),
                  icon: const Icon(Icons.add),
                ),
              ],
            ),
          const SizedBox(height: 6),
          _actionRow(
            palette,
            commandId: kShortcutActionPlugOutAllVirtualDisplays,
            snap: snap,
            dismiss: false,
          ),
        ],
      ],
    );
  }

  Widget _buildScrollStyleSection(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    Future<void> setScroll(String value) async {
      widget.store.applyOptimistic((s) => s.copyWith(scrollStyle: value));
      await bind.sessionSetScrollStyle(sessionId: ffi.sessionId, value: value);
      ffi.canvasModel.updateScrollStyle();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(palette, translate('Scroll')),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            _segmentedChip(
              palette,
              label: translate('ScrollAuto'),
              selected: snap.scrollStyle == kRemoteScrollStyleAuto,
              onTap: snap.imageOverflow
                  ? () => setScroll(kRemoteScrollStyleAuto)
                  : null,
            ),
            _segmentedChip(
              palette,
              label: translate('Scrollbar'),
              selected: snap.scrollStyle == kRemoteScrollStyleBar,
              onTap: snap.imageOverflow
                  ? () => setScroll(kRemoteScrollStyleBar)
                  : null,
            ),
            if (!snap.isWebClient)
              _segmentedChip(
                palette,
                label: translate('ScrollEdge'),
                selected: snap.scrollStyle == kRemoteScrollStyleEdge,
                onTap: snap.imageOverflow
                    ? () => setScroll(kRemoteScrollStyleEdge)
                    : null,
              ),
          ],
        ),
        if (!snap.isWebClient && snap.scrollStyle == kRemoteScrollStyleEdge)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: EdgeThicknessControl(
              value: snap.edgeScrollThickness
                  .toDouble()
                  .clamp(EdgeThicknessControl.kMin, EdgeThicknessControl.kMax),
              onChanged: (v) async {
                final next = v.round();
                widget.store.applyOptimistic(
                    (s) => s.copyWith(edgeScrollThickness: next));
                await bind.sessionSetEdgeScrollEdgeThickness(
                    sessionId: ffi.sessionId, value: next);
                ffi.canvasModel.updateEdgeScrollEdgeThickness(next);
              },
            ),
          ),
      ],
    );
  }

  // ── 2. Input & Control Domain ──────────────────────────────────────────────

  Widget _buildControlDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (snap.viewOnly)
          _banner(
            palette,
            tone: ActiveBadgeTone.warning,
            icon: Icons.visibility_outlined,
            title: translate('View Mode'),
            body: translate(
                'Your keyboard, mouse and clipboard are not sent to the remote.'),
            fixCommandId: kShortcutActionToggleViewOnly,
          ),
        _buildControlModeSwitch(palette, snap),
        _sectionHeader(
          palette,
          translate('Remote input'),
          boundary: CommandBoundary.host,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleBlockInput,
          snap: snap,
          value: snap.blockInput,
          description: translate('Lock the physical keyboard and mouse of the remote user'),
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleRelativeMouseMode,
          snap: snap,
          value: snap.relativeMouseMode,
          description:
              '${translate('For games and 3D apps')} · ${HudRelativeMouseEscapePill.formatExitHint(isMac: snap.isMacOSClient)}',
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleShowMyCursor,
          snap: snap,
          value: snap.showMyCursor,
        ),

        // Mobile touch / mouse mode & gestures
        if (snap.isMobileClient && !snap.isPeerAndroid) ...[
          _sectionDivider(palette),
          _sectionHeader(
            palette,
            translate(snap.touchMode ? 'Touch mode' : 'Mouse mode'),
          ),
          Row(
            children: [
              Expanded(
                child: _segmentedChip(
                  palette,
                  icon: Icons.mouse_outlined,
                  label: translate('Mouse mode'),
                  selected: !snap.touchMode,
                  onTap: () {
                    if (snap.touchMode) {
                      widget.onToggleMobileTouchMode?.call();
                    }
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _segmentedChip(
                  palette,
                  icon: Icons.touch_app_outlined,
                  label: translate('Touch mode'),
                  selected: snap.touchMode,
                  onTap: () {
                    if (!snap.touchMode) {
                      widget.onToggleMobileTouchMode?.call();
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () =>
                widget.onTwoFingerScrollChanged?.call(!snap.twoFingerScroll),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              child: Row(
                children: [
                  Icon(Icons.swipe_vertical_outlined,
                      size: 16, color: palette.mutedFg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      translate('Two-finger scroll'),
                      style: TextStyle(color: palette.fg, fontSize: 12.5),
                    ),
                  ),
                  Transform.scale(
                    scale: 0.78,
                    child: Switch(
                      value: snap.twoFingerScroll,
                      onChanged: widget.onTwoFingerScrollChanged,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (widget.onToggleGestureHelp != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: _segmentedChip(
                palette,
                icon: Icons.help_outline,
                label: translate(
                    widget.gestureHelpVisible == true ? 'Close' : 'Touch mode'),
                selected: widget.gestureHelpVisible == true,
                onTap: widget.onToggleGestureHelp,
              ),
            ),
        ],

        // Android Peer navigation controls
        if (snap.isPeerAndroid &&
            snap.keyboardEnabled &&
            versionCmp(snap.peerVersion, '1.2.7') >= 0) ...[
          _sectionDivider(palette),
          _sectionHeader(palette, translate('Mobile Actions')),
          _toggleRow(
            palette,
            commandId: kHudCommandToggleMobileActionsOverlay,
            snap: snap,
            value: snap.mobileActionsOverlayVisible,
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _segmentedChip(
                palette,
                icon: Icons.arrow_back,
                label: translate('Back'),
                selected: false,
                onTap: () => _exec(kHudCommandMobileBack),
              ),
              _segmentedChip(
                palette,
                icon: Icons.home_outlined,
                label: translate('Home'),
                selected: false,
                onTap: () => _exec(kHudCommandMobileHome),
              ),
              _segmentedChip(
                palette,
                icon: Icons.apps,
                label: translate('Apps'),
                selected: false,
                onTap: () => _exec(kHudCommandMobileApps),
              ),
              _segmentedChip(
                palette,
                icon: Icons.volume_up_outlined,
                label: translate('Volume up'),
                selected: false,
                onTap: () => _exec(kHudCommandMobileVolUp),
              ),
              _segmentedChip(
                palette,
                icon: Icons.volume_down_outlined,
                label: translate('Volume down'),
                selected: false,
                onTap: () => _exec(kHudCommandMobileVolDown),
              ),
              _segmentedChip(
                palette,
                icon: Icons.power_settings_new,
                label: translate('Power'),
                selected: false,
                onTap: () => _exec(kHudCommandMobilePower),
              ),
            ],
          ),
        ],

        _sectionDivider(palette),
        _sectionHeader(
          palette,
          translate('Local mapping'),
          boundary: CommandBoundary.client,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleSwapCtrlCmd,
          snap: snap,
          value: snap.swapCtrlCmd,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleReverseMouseWheel,
          snap: snap,
          value: snap.reverseMouseWheel,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleSwapLeftRightMouse,
          snap: snap,
          value: snap.swapLeftRightMouse,
        ),
        _actionRow(
          palette,
          commandId: kHudCommandTrackpadSpeed,
          snap: snap,
        ),

        // Tier 3 Advanced Input Protocol
        if (snap.isDesktopClient || snap.waylandKeyboardResetVisible) ...[
          _sectionDivider(palette),
          _advancedExpander(
            palette,
            memoryKey: 'control',
            summary: [
              if (snap.supportedKeyboardModes.isNotEmpty)
                translate('Keyboard mode'),
              translate('Local keyboard type'),
            ].join(' · '),
            children: [
              if (snap.supportedKeyboardModes.isNotEmpty) ...[
                _sectionHeader(
                  palette,
                  translate('Keyboard mode'),
                  summary: snap.keyboardMode,
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    if (snap.supportedKeyboardModes.contains(kKeyLegacyMode))
                      _segmentedChip(
                        palette,
                        label: translate('Legacy mode'),
                        selected: snap.keyboardMode == kKeyLegacyMode,
                        onTap: snap.viewOnly
                            ? null
                            : () => _exec(kShortcutActionKeyboardModeLegacy),
                      ),
                    if (snap.supportedKeyboardModes.contains(kKeyMapMode))
                      _segmentedChip(
                        palette,
                        label: translate('Map mode'),
                        selected: snap.keyboardMode == kKeyMapMode,
                        onTap: snap.viewOnly
                            ? null
                            : () => _exec(kShortcutActionKeyboardModeMap),
                      ),
                    if (snap.supportedKeyboardModes.contains(kKeyTranslateMode))
                      _segmentedChip(
                        palette,
                        label: '${translate('Translate mode')} beta',
                        selected: snap.keyboardMode == kKeyTranslateMode,
                        onTap: snap.viewOnly
                            ? null
                            : () => _exec(kShortcutActionKeyboardModeTranslate),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              _actionRow(
                palette,
                commandId: kHudCommandLocalKeyboardType,
                snap: snap,
                labelOverride:
                    '${translate('Local keyboard type')}: ${KBLayoutType.value}',
              ),
              if (snap.supportedInputSources.length >= 2) ...[
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final src in snap.supportedInputSources)
                      _segmentedChip(
                        palette,
                        label: translate(src[1]),
                        selected: snap.currentInputSource == src[0],
                        onTap: snap.viewOnly
                            ? null
                            : () async {
                                await stateGlobal.setInputSource(
                                    ffi.sessionId, src[0]);
                                if (isMacOS) ffi.inputModel.enterOrLeave(false);
                                await ffi.ffiModel.checkDesktopKeyboardMode();
                                await ffi.inputModel.updateKeyboardMode();
                                unawaited(widget.store.refreshAsync(ffi));
                              },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              _toggleRow(
                palette,
                commandId: kHudCommandTogglePassThrough,
                snap: snap,
                value: snap.shortcutsPassThrough,
              ),
              _actionRow(
                palette,
                commandId: kHudCommandResetWaylandKeyboard,
                snap: snap,
                dismiss: false,
              ),
            ],
          ),
        ],
        _unsupportedFooter(palette, CommandDomain.control, snap),
      ],
    );
  }

  Widget _banner(
    HudSurfacePalette palette, {
    required ActiveBadgeTone tone,
    required IconData icon,
    required String title,
    required String body,
    String? fixCommandId,
  }) {
    final (bg, fg, _) = palette.toneColors(tone);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 11),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(HudTokens.radiusMd + 2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 16, color: fg),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  body,
                  style: TextStyle(
                    color: palette.mutedFg,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
                if (fixCommandId != null) ...[
                  const SizedBox(height: 7),
                  _quickFixButton(palette, fixCommandId),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildControlModeSwitch(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final desc = SessionCommandRegistry.byId(kShortcutActionToggleViewOnly);
    if (desc == null) return const SizedBox.shrink();
    final availability = desc.evaluate(snap);
    if (availability is CommandHidden) return const SizedBox.shrink();
    final enabled = availability is CommandAvailable;
    Widget option(bool viewOnly, IconData icon, String label) {
      final selected = snap.viewOnly == viewOnly;
      return Expanded(
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            borderRadius: BorderRadius.circular(HudTokens.radiusSm),
            onTap: !enabled || selected
                ? null
                : () => _exec(kShortcutActionToggleViewOnly),
            child: AnimatedContainer(
              duration: HudTokens.fast,
              height: 34,
              decoration: BoxDecoration(
                color: selected ? palette.surface(HudSurfaceLevel.solid) : null,
                borderRadius: BorderRadius.circular(HudTokens.radiusSm),
                border: selected ? Border.all(color: palette.border) : null,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon,
                      size: 14,
                      color: selected ? palette.fg : palette.mutedFg),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected ? palette.fg : palette.mutedFg,
                        fontSize: 12.5,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.normal,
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

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          palette,
          translate('Control mode'),
          boundary: CommandBoundary.host,
        ),
        Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            color: palette.subtleFill,
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
            border: Border.all(color: palette.border),
          ),
          child: Row(
            children: [
              option(false, Icons.mouse_outlined, translate('Full control')),
              option(true, Icons.visibility_outlined, translate('View Mode')),
            ],
          ),
        ),
        _sectionDivider(palette),
      ],
    );
  }

  // ── 3. Shared Peripheral Channels Domain ───────────────────────────────────

  Widget _buildChannelsDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    HudChannelLane? lane(
      String commandId, {
      required IconData icon,
      required String title,
      required String meta,
      required HudFlowDirection direction,
      required bool flowing,
    }) {
      final desc = SessionCommandRegistry.byId(commandId);
      if (desc == null) return null;
      final availability = desc.evaluate(snap);
      if (availability is CommandHidden) return null;
      final disabled = availability is CommandDisabled ? availability : null;
      return HudChannelLane(
        icon: icon,
        title: title,
        meta: meta,
        direction: direction,
        active: flowing && disabled == null,
        enabled: disabled == null,
        onTap: disabled == null ? () => _exec(commandId) : null,
        trailing: HudSwitch(
          value: flowing && disabled == null,
          onChanged: disabled == null ? (_) => _exec(commandId) : null,
        ),
        footer: disabled != null ? _disabledReasonRow(palette, disabled) : null,
      );
    }

    final clipboardFlowing = !(snap.viewOnly || snap.disableClipboard);
    final lanes = <HudChannelLane>[
      if (lane(
        kShortcutActionToggleMute,
        icon: Icons.volume_up_outlined,
        title: translate('Audio'),
        meta: translate('Remote to local'),
        direction: HudFlowDirection.remoteToLocal,
        flowing: !snap.muted,
      )
          case final l?)
        l,
      if (lane(
        kShortcutActionToggleDisableClipboard,
        icon: Icons.content_paste_outlined,
        title: translate('Clipboard'),
        meta: translate('Two-way sync'),
        direction: HudFlowDirection.both,
        flowing: clipboardFlowing,
      )
          case final l?)
        l,
      if (lane(
        kShortcutActionToggleEnableFileCopyPaste,
        icon: Icons.file_copy_outlined,
        title: translate('Enable file copy and paste'),
        meta: translate('Two-way, through the clipboard'),
        direction: HudFlowDirection.both,
        flowing: snap.enableFileCopyPaste && clipboardFlowing,
      )
          case final l?)
        l,
    ];

    final localPlatform = snap.isMacOSClient
        ? 'macOS'
        : snap.isWindowsClient
            ? 'Windows'
            : snap.isLinuxClient
                ? 'Linux'
                : snap.isAndroidClient
                    ? 'Android'
                    : snap.isIOSClient
                        ? 'iOS'
                        : null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (lanes.isNotEmpty)
          HudChannelTunnel(
            localTitle: translate('Local'),
            localSubtitle: localPlatform,
            localIcon: snap.isMobileClient
                ? Icons.smartphone_outlined
                : Icons.laptop_outlined,
            remoteTitle: translate('Remote'),
            remoteSubtitle: pi.hostname.isNotEmpty ? pi.hostname : widget.id,
            lanes: lanes,
          ),
        const SizedBox(height: 8),
        _actionRow(
          palette,
          commandId: kShortcutActionSendClipboardKeystrokes,
          snap: snap,
          description: translate(
              'For login screens, BIOS and VMs that do not support paste'),
        ),
        _unsupportedFooter(palette, CommandDomain.channels, snap),
      ],
    );
  }

  // ── 4. Sub-session & Capture Tools Domain ──────────────────────────────────

  Widget _toolTile(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap, {
    required String commandId,
    String? label,
    String? meta,
    bool external = false,
    bool active = false,
    DateTime? startedAt,
    double width = 110,
  }) {
    final desc = SessionCommandRegistry.byId(commandId);
    if (desc == null) return const SizedBox.shrink();
    final availability = desc.evaluate(snap);
    if (availability is CommandHidden) return const SizedBox.shrink();
    final disabled = availability is CommandDisabled ? availability : null;
    final metaStyle = TextStyle(
      color: active ? palette.dangerFg : palette.faintFg,
      fontSize: 10.5,
      fontFeatures: active ? const [FontFeature.tabularFigures()] : null,
    );
    final tile = Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
        onTap: disabled != null ? null : () => _exec(commandId),
        child: Container(
          width: width,
          constraints: const BoxConstraints(minHeight: 92),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: active ? palette.dangerBg : palette.subtleFill,
            borderRadius: BorderRadius.circular(HudTokens.radiusLg - 2),
            border: Border.all(
              color: active ? palette.dangerBorder : Colors.transparent,
            ),
          ),
          child: Opacity(
            opacity: disabled != null ? 0.45 : 1,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: palette.surface(HudSurfaceLevel.solid),
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: palette.border),
                      ),
                      child: Icon(
                        desc.icon,
                        size: 16,
                        color: active ? palette.dangerFg : palette.fg,
                      ),
                    ),
                    const Spacer(),
                    if (external)
                      Icon(Icons.open_in_new, size: 12, color: palette.faintFg),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  label ?? translate(desc.labelKey),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                if (active && startedAt != null)
                  HudElapsedText(startedAt: startedAt, style: metaStyle)
                else if (disabled != null)
                  Text(
                    translate(disabled.reasonKey),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: metaStyle,
                  )
                else if (meta != null)
                  Text(
                    meta,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: metaStyle,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return disabled != null
        ? Tooltip(message: translate(disabled.reasonKey), child: tile)
        : tile;
  }

  Widget _buildToolsDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final showSubSessions = snap.isDefaultConn && snap.isDesktopClient;
    return LayoutBuilder(builder: (context, constraints) {
      final maxW = constraints.maxWidth.isFinite ? constraints.maxWidth : 360;
      final w = ((maxW - 16) / 3).floorToDouble();
      final tiles = <Widget>[
        if (showSubSessions) ...[
          _toolTile(palette, snap,
              commandId: kHudCommandOpenFileTransfer, external: true, width: w),
          _toolTile(palette, snap,
              commandId: kHudCommandOpenTerminal,
              label: '${translate('Terminal')} (beta)',
              external: true,
              width: w),
          _toolTile(palette, snap,
              commandId: kHudCommandOpenTcpTunneling, external: true, width: w),
          _toolTile(palette, snap,
              commandId: kHudCommandOpenViewCamera, external: true, width: w),
        ],
        _toolTile(
          palette,
          snap,
          commandId: kShortcutActionToggleRecording,
          label: translate(snap.isRecording
              ? 'Stop session recording'
              : 'Start session recording'),
          active: snap.isRecording,
          startedAt: snap.recordingStartedAt,
          width: w,
        ),
        _toolTile(
          palette,
          snap,
          commandId: kShortcutActionScreenshot,
          label: snap.screenshotCooldownSeconds > 0
              ? '${translate('Taking screenshot')} (${snap.screenshotCooldownSeconds}s)'
              : translate('Take screenshot'),
          width: w,
        ),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(spacing: 8, runSpacing: 8, children: tiles),
          if (showSubSessions)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(
                children: [
                  Icon(Icons.open_in_new, size: 12, color: palette.faintFg),
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      translate('Tools with an arrow open in a new window'),
                      style: TextStyle(color: palette.faintFg, fontSize: 11.5),
                    ),
                  ),
                ],
              ),
            ),
          _unsupportedFooter(palette, CommandDomain.tools, snap),
        ],
      );
    });
  }

  // ── 5. Collaboration & Comms Domain ────────────────────────────────────────

  Widget _buildCollabDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final inCall = snap.voiceCallStatus == VoiceCallStatus.connected ||
        snap.voiceCallStatus == VoiceCallStatus.waitingForResponse;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          palette,
          translate('Collaboration'),
          boundary: CommandBoundary.channel,
        ),
        _actionRow(
          palette,
          commandId: kShortcutActionToggleChat,
          snap: snap,
          trailing: snap.unreadChatCount > 0
              ? Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: palette.dangerFg,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    '${snap.unreadChatCount}',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                )
              : null,
        ),
        if (!snap.isWebClient &&
            !snap.isIOSClient &&
            snap.isVoiceCallSupported) ...[
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: inCall ? palette.successBg : palette.subtleFill,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: inCall
                    ? palette.successFg.withOpacity(0.45)
                    : palette.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(
                      inCall ? Icons.call : Icons.call_outlined,
                      size: 16,
                      color: inCall ? palette.successFg : palette.mutedFg,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            translate(inCall
                                ? (snap.voiceCallStatus ==
                                        VoiceCallStatus.waitingForResponse
                                    ? 'Waiting'
                                    : 'Voice call')
                                : 'Voice call'),
                            style: TextStyle(
                              color: palette.fg,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (snap.voiceCallStatus ==
                                  VoiceCallStatus.connected &&
                              snap.voiceCallStartedAt != null)
                            HudElapsedText(
                              startedAt: snap.voiceCallStartedAt!,
                              style: TextStyle(
                                color: palette.successFg,
                                fontSize: 11,
                                fontFeatures: const [
                                  FontFeature.tabularFigures()
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 4),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        backgroundColor:
                            inCall ? palette.dangerBg : palette.accent,
                        foregroundColor:
                            inCall ? palette.dangerFg : Colors.white,
                      ),
                      onPressed: () => _exec(kShortcutActionToggleVoiceCall),
                      child: Text(
                        translate(inCall ? 'Stop voice call' : 'Voice call'),
                        style: const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ],
                ),
                if (snap.voiceCallStatus == VoiceCallStatus.connected &&
                    snap.isDesktopClient)
                  ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 36),
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: AudioInput(
                        isCm: false,
                        isVoiceCall: true,
                        builder: (devices, currentDevice, setDevice) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final d in devices)
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () {
                                    setDevice(d);
                                    setState(() {});
                                  },
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 5),
                                    child: Row(
                                      children: [
                                        Icon(
                                          d == currentDevice
                                              ? Icons.radio_button_checked
                                              : Icons.radio_button_unchecked,
                                          size: 14,
                                          color: d == currentDevice
                                              ? palette.accent
                                              : palette.mutedFg,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            d,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              color: palette.fg,
                                              fontSize: 11.5,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 8),
        _actionRow(palette, commandId: kHudCommandOpenNote, snap: snap),
        _actionRow(palette, commandId: kHudCommandCopyFingerprint, snap: snap),
        _unsupportedFooter(palette, CommandDomain.collab, snap),
      ],
    );
  }

  // ── 6. Security, Privacy & Isolated Danger Zone ────────────────────────────

  Widget _buildSecurityDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final showPrivacySection = snap.isDefaultConn &&
        (!snap.isPrivacyModeExplicitlyEmpty ||
            snap.privacyModeActive.isNotEmpty) &&
        (snap.supportsPrivacyModeFeature || snap.privacyModeActive.isNotEmpty) &&
        (snap.keyboardEnabled || snap.privacyModeActive.isNotEmpty);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (snap.privacyModeActive.isNotEmpty)
          _banner(
            palette,
            tone: ActiveBadgeTone.privacy,
            icon: Icons.visibility_off_outlined,
            title: translate('Privacy mode'),
            body: translate(
                'The remote physical screen is blacked out. Your view is not affected.'),
          ),
        _sectionHeader(
          palette,
          translate('Privacy'),
          boundary: CommandBoundary.host,
        ),
        if (showPrivacySection) _buildPrivacyCard(palette, snap),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleLockAfterSessionEnd,
          snap: snap,
          value: snap.lockAfterSessionEnd,
        ),
        _actionRow(
          palette,
          commandId: kHudCommandRequestElevation,
          snap: snap,
        ),
        _actionRow(
          palette,
          commandId: kHudCommandOsPassword,
          snap: snap,
          trailing: IconButton(
            iconSize: 16,
            padding: const EdgeInsets.all(2),
            constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
            onPressed: () =>
                _exec(kHudCommandEditOsPassword, dismiss: true),
            icon: Icon(Icons.edit_outlined, color: palette.accent),
          ),
        ),

        // Spatially and visually isolated Danger Zone (Slip Prevention)
        _sectionDivider(palette),
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: palette.dangerFg.withOpacity(0.05),
            borderRadius: BorderRadius.circular(HudTokens.radiusLg),
            border: Border.all(color: palette.dangerBorder, width: 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(Icons.warning_amber_rounded,
                      size: 14, color: palette.dangerFg),
                  const SizedBox(width: 6),
                  Text(
                    translate('Danger zone'),
                    style: TextStyle(
                      color: palette.dangerFg,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    translate('Requires confirmation'),
                    style: TextStyle(color: palette.faintFg, fontSize: 10.5),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              _actionRow(
                palette,
                commandId: kShortcutActionInsertLock,
                snap: snap,
                danger: true,
              ),
              _actionRow(
                palette,
                commandId: kShortcutActionSendCtrlAltDel,
                snap: snap,
                danger: true,
              ),
              _actionRow(
                palette,
                commandId: kShortcutActionSwitchSides,
                snap: snap,
                danger: true,
              ),
              _actionRow(
                palette,
                commandId: kShortcutActionRestartRemote,
                snap: snap,
                danger: true,
              ),
            ],
          ),
        ),
        _unsupportedFooter(palette, CommandDomain.security, snap),
      ],
    );
  }

  Widget _buildPrivacyCard(
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    final active = snap.privacyModeActive;
    final hasPerm = snap.permPrivacyMode;
    final blockedByViewOnly = snap.viewOnly;
    final impls = snap.privacyModeImpls;

    if (impls.length <= 1) {
      final disabled = blockedByViewOnly || (!hasPerm && active.isEmpty);
      final singleImplArg = impls.length == 1 ? impls[0][0] : null;
      return Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: disabled
              ? null
              : () => _exec(
                    active.isNotEmpty
                        ? kHudCommandExitPrivacyMode
                        : kShortcutActionPrivacyMode1,
                    arg: singleImplArg,
                  ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              color: active.isNotEmpty ? palette.privacyBg : palette.subtleFill,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: active.isNotEmpty
                    ? palette.privacyFg.withOpacity(0.55)
                    : palette.border,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  Icons.visibility_off_outlined,
                  size: 16,
                  color: active.isNotEmpty ? palette.privacyFg : palette.mutedFg,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        translate('Privacy mode'),
                        style: TextStyle(color: palette.fg, fontSize: 12.5),
                      ),
                      if (disabled)
                        _disabledReasonRow(
                          palette,
                          blockedByViewOnly
                              ? const CommandDisabled(
                                  'Unavailable in View Mode',
                                  quickFixCommandId:
                                      kShortcutActionToggleViewOnly,
                                )
                              : const CommandDisabled(
                                  'Disabled by remote permissions'),
                        ),
                    ],
                  ),
                ),
                Transform.scale(
                  scale: 0.78,
                  child: Switch(
                    value: active.isNotEmpty,
                    onChanged: disabled
                        ? null
                        : (_) => _exec(
                              active.isNotEmpty
                                  ? kHudCommandExitPrivacyMode
                                  : kShortcutActionPrivacyMode1,
                              arg: singleImplArg,
                            ),
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: active.isNotEmpty ? palette.privacyBg : palette.subtleFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: active.isNotEmpty
              ? palette.privacyFg.withOpacity(0.55)
              : palette.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _sectionHeader(
            palette,
            translate('Privacy mode'),
            summary: active.isNotEmpty ? 'ON' : 'OFF',
          ),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final impl in impls)
                _segmentedChip(
                  palette,
                  icon: active == impl[0] ? Icons.check : null,
                  label: translate(impl[1]),
                  selected: active == impl[0],
                  onTap: blockedByViewOnly || (!hasPerm && active != impl[0])
                      ? null
                      : () => _exec(
                            kShortcutActionPrivacyMode1,
                            arg: impl[0],
                          ),
                ),
            ],
          ),
          if (blockedByViewOnly)
            _disabledReasonRow(
              palette,
              const CommandDisabled(
                'Unavailable in View Mode',
                quickFixCommandId: kShortcutActionToggleViewOnly,
              ),
            )
          else if (!hasPerm && active.isEmpty)
            _disabledReasonRow(
              palette,
              const CommandDisabled('Disabled by remote permissions'),
            ),
        ],
      ),
    );
  }

  // ── 7. Priority+ Overflow Domain Picker ────────────────────────────────────

  Widget _buildOverflowDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(palette, translate('More')),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final d in widget.overflowDomains)
              SizedBox(
                width: 146,
                child: InkWell(
                  borderRadius: BorderRadius.circular(10),
                  onTap: () => widget.onNavigateDomain?.call(d),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 10),
                    decoration: BoxDecoration(
                      color: palette.subtleFill,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: palette.border),
                    ),
                    child: Row(
                      children: [
                        Icon(SessionCommandRegistry.domainIcon(d),
                            size: 17, color: palette.accent),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            translate(SessionCommandRegistry.domainTitleKey(d)),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.fg,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        Icon(Icons.chevron_right,
                            size: 16, color: palette.mutedFg),
                      ],
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (widget.onOpenCommandPalette != null) ...[
          _sectionDivider(palette),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: widget.onOpenCommandPalette,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              decoration: BoxDecoration(
                color: palette.accent.withOpacity(0.14),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: palette.accent.withOpacity(0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.search, size: 16, color: palette.accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      translate('Command palette'),
                      style: TextStyle(
                        color: palette.accent,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Converts the peer's displays into [HudMonitorRect]s (logical size, real
/// virtual-desktop position) for [HudMonitorTopology] and
/// [HudMiniMonitorTopology].
List<HudMonitorRect> hudMonitorRectsOf(PeerInfo pi) {
  return [
    for (var i = 0; i < pi.displays.length; i++)
      HudMonitorRect(
        index: i,
        rect: Rect.fromLTWH(
          pi.displays[i].x.toDouble(),
          pi.displays[i].y.toDouble(),
          pi.displays[i].width /
              (pi.displays[i].scale > 0 ? pi.displays[i].scale : 1),
          pi.displays[i].height /
              (pi.displays[i].scale > 0 ? pi.displays[i].scale : 1),
        ),
        caption: '${pi.displays[i].width}\u00d7${pi.displays[i].height}',
        primary: pi.displays[i].x == 0 && pi.displays[i].y == 0,
      ),
  ];
}

/// Tier 2 popover / drawer header: domain icon, title, live current-value
/// summary (ticks every second while recording or in a call) and close.
class HudDomainPopoverHeader extends StatelessWidget {
  final CommandDomain domain;
  final SessionCapabilityStore store;
  final VoidCallback? onClose;
  final String? titleKey;
  final IconData? icon;
  final EdgeInsetsGeometry padding;

  const HudDomainPopoverHeader({
    Key? key,
    required this.domain,
    required this.store,
    this.onClose,
    this.titleKey,
    this.icon,
    this.padding = const EdgeInsets.fromLTRB(16, 14, 12, 12),
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return Container(
      padding: padding,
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
            child: Icon(
              icon ?? SessionCommandRegistry.domainIcon(domain),
              size: 16,
              color: palette.fg,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  translate(
                      titleKey ?? SessionCommandRegistry.domainTitleKey(domain)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: palette.fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Obx(() {
                  final snap = store.snapshot.value;
                  final live = snap.isRecording ||
                      snap.voiceCallStatus == VoiceCallStatus.connected;
                  return HudLiveTicker(
                    active: live,
                    builder: (context, now) => Text(
                      SessionCommandRegistry.domainSummary(domain, snap,
                          now: now),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: palette.mutedFg, fontSize: 12),
                    ),
                  );
                }),
              ],
            ),
          ),
          if (onClose != null)
            IconButton(
              tooltip: translate('Close'),
              iconSize: 15,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
              onPressed: onClose,
              icon: Icon(Icons.close, color: palette.faintFg),
            ),
        ],
      ),
    );
  }
}
