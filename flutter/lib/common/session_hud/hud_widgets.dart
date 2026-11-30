import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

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

/// Visual styling tokens shared across Desktop & Mobile HUD Control Surfaces.
/// Strictly uses Material vector icons — no emoji glyphs anywhere.
class HudSurfacePalette {
  final Color barBg;
  final Color popoverBg;
  final Color border;
  final Color subtleFill;
  final Color fg;
  final Color mutedFg;
  final Color accent;
  final Color dangerBg;
  final Color dangerBorder;
  final Color dangerFg;
  final Color warningFg;
  final Color warningBg;
  final Color successFg;
  final Color successBg;
  final Color privacyFg;
  final Color privacyBg;

  const HudSurfacePalette({
    required this.barBg,
    required this.popoverBg,
    required this.border,
    required this.subtleFill,
    required this.fg,
    required this.mutedFg,
    required this.accent,
    required this.dangerBg,
    required this.dangerBorder,
    required this.dangerFg,
    required this.warningFg,
    required this.warningBg,
    required this.successFg,
    required this.successBg,
    required this.privacyFg,
    required this.privacyBg,
  });

  static HudSurfacePalette of(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final primary = theme.colorScheme.primary;
    if (dark) {
      return HudSurfacePalette(
        barBg: const Color(0xE8161B24),
        popoverBg: const Color(0xF51A202C),
        border: Colors.white.withOpacity(0.14),
        subtleFill: Colors.white.withOpacity(0.06),
        fg: const Color(0xFFF1F5F9),
        mutedFg: const Color(0xFF94A3B8),
        accent: primary,
        dangerBg: const Color(0x38EF4444),
        dangerBorder: const Color(0x70F87171),
        dangerFg: const Color(0xFFFCA5A5),
        warningFg: const Color(0xFFFCD34D),
        warningBg: const Color(0x33F59E0B),
        successFg: const Color(0xFF6EE7B7),
        successBg: const Color(0x3310B981),
        privacyFg: const Color(0xFFC4B5FD),
        privacyBg: const Color(0x3D8B5CF6),
      );
    }
    return HudSurfacePalette(
      barBg: const Color(0xF2FFFFFF),
      popoverBg: const Color(0xFCFFFFFF),
      border: Colors.black.withOpacity(0.12),
      subtleFill: Colors.black.withOpacity(0.045),
      fg: const Color(0xFF0F172A),
      mutedFg: const Color(0xFF475569),
      accent: primary,
      dangerBg: const Color(0x18DC2626),
      dangerBorder: const Color(0x55DC2626),
      dangerFg: const Color(0xFFB91C1C),
      warningFg: const Color(0xFFB45309),
      warningBg: const Color(0x22D97706),
      successFg: const Color(0xFF047857),
      successBg: const Color(0x22059669),
      privacyFg: const Color(0xFF6D28D9),
      privacyBg: const Color(0x227C3AED),
    );
  }

  (Color bg, Color fg, Color border) toneColors(ActiveBadgeTone tone) {
    switch (tone) {
      case ActiveBadgeTone.danger:
        return (dangerBg, dangerFg, dangerBorder);
      case ActiveBadgeTone.warning:
        return (warningBg, warningFg, warningFg.withOpacity(0.45));
      case ActiveBadgeTone.success:
        return (successBg, successFg, successFg.withOpacity(0.45));
      case ActiveBadgeTone.privacy:
        return (privacyBg, privacyFg, privacyFg.withOpacity(0.45));
      case ActiveBadgeTone.accent:
        return (
          accent.withOpacity(0.18),
          accent,
          accent.withOpacity(0.45),
        );
      case ActiveBadgeTone.neutral:
        return (subtleFill, fg, border);
    }
  }
}

/// Always-visible active mode status pills (Visibility of System Status).
///
/// Rendered identically in expanded bars and collapsed edge pills so mode
/// errors (View-Only, Mute, Privacy Black Screen, Block Input, Recording, etc.)
/// remain impossible even when the HUD is collapsed.
class HudActiveBadgesStrip extends StatelessWidget {
  final List<ActiveStatusBadgeDescriptor> badges;
  final ValueChanged<ActiveStatusBadgeDescriptor> onTapBadge;
  final VoidCallback? onTapOverflowCount;
  final bool compact;
  final bool vertical;
  final int maxVisible;

  const HudActiveBadgesStrip({
    Key? key,
    required this.badges,
    required this.onTapBadge,
    this.onTapOverflowCount,
    this.compact = false,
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
      for (final badge in shown) _buildPill(context, palette, badge),
      if (overflowCount > 0)
        Tooltip(
          message: badges
              .skip(maxVisible)
              .map((b) => translate(b.labelKey))
              .join(', '),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: onTapOverflowCount,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
              decoration: BoxDecoration(
                color: palette.warningBg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: palette.warningFg.withOpacity(0.45),
                  width: 1,
                ),
              ),
              child: Text(
                '+$overflowCount',
                style: TextStyle(
                  color: palette.warningFg,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
    ];

    if (vertical) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < children.length; i++) ...[
            if (i > 0) const SizedBox(height: 4),
            children[i],
          ],
        ],
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(width: 4),
          children[i],
        ],
      ],
    );
  }

  Widget _buildPill(
    BuildContext context,
    HudSurfacePalette palette,
    ActiveStatusBadgeDescriptor badge,
  ) {
    final (bg, fg, border) = palette.toneColors(badge.tone);
    final label = translate(badge.labelKey);

    final pill = Container(
      constraints: BoxConstraints(maxWidth: compact ? 36 : 132),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 8,
        vertical: 3,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: border, width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(badge.icon, size: 13, color: fg),
          if (!compact) ...[
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: fg,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  height: 1.15,
                ),
              ),
            ),
            if (!badge.clickThroughOnly) ...[
              const SizedBox(width: 3),
              Icon(Icons.close, size: 11, color: fg.withOpacity(0.8)),
            ],
          ],
        ],
      ),
    );

    if (badge.clickThroughOnly) {
      return Tooltip(message: label, child: pill);
    }

    return Tooltip(
      message: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: () => onTapBadge(badge),
        child: pill,
      ),
    );
  }
}

/// Non-interactive passive escape pill displayed during Relative Mouse capture
/// so the user always sees the active mode and exit hint without blocking the
/// captured pointer.
class HudRelativeMouseEscapePill extends StatelessWidget {
  final String? shortcutHint;
  final bool? isMacOSOverride;

  const HudRelativeMouseEscapePill({
    Key? key,
    this.shortcutHint,
    this.isMacOSOverride,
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

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final hint = formatExitHint(
      shortcutHint: shortcutHint,
      isMac: isMacOSOverride,
    );
    return IgnorePointer(
      child: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Material(
              color: Colors.transparent,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: palette.barBg,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: palette.accent.withOpacity(0.55),
                    width: 1,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.gamepad_outlined,
                        size: 14, color: palette.accent),
                    const SizedBox(width: 6),
                    Text(
                      '${translate('Relative mouse mode')} · $hint',
                      style: TextStyle(
                        color: palette.fg,
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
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
  bool _advancedDisplayOpen = false;
  bool _advancedControlOpen = false;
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

  Widget _sectionHeader(
    HudSurfacePalette palette,
    String title, {
    String? summary,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.mutedFg,
                fontSize: 11,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.3,
              ),
            ),
          ),
          if (summary != null && summary.isNotEmpty) ...[
            const SizedBox(width: 8),
            Text(
              summary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.accent,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sectionDivider(HudSurfacePalette palette) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Divider(height: 1, thickness: 1, color: palette.border),
    );
  }

  Widget _toggleRow(
    HudSurfacePalette palette, {
    required String commandId,
    required SessionCapabilitySnapshot snap,
    required bool value,
    String? labelOverride,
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

    return Padding(
      padding: EdgeInsets.only(left: indent, bottom: 2),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: disabled != null ? null : () => _exec(commandId),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                desc.icon,
                size: 16,
                color: disabled != null
                    ? palette.mutedFg.withOpacity(0.5)
                    : (value ? palette.accent : palette.mutedFg),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      labelOverride ?? translate(desc.labelKey),
                      maxLines: 2,
                      softWrap: true,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: disabled != null
                            ? palette.mutedFg.withOpacity(0.65)
                            : palette.fg,
                        fontSize: 12.5,
                        height: 1.25,
                      ),
                    ),
                    if (disabled != null) _disabledReasonRow(palette, disabled),
                    if (disabled == null && shortcut != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          shortcut,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.mutedFg,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Transform.scale(
                scale: 0.78,
                alignment: Alignment.centerRight,
                child: Switch(
                  value: value,
                  onChanged: disabled != null ? null : (_) => _exec(commandId),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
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

    final fg = danger ? palette.dangerFg : palette.fg;

    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Material(
        color: danger ? palette.dangerBg.withOpacity(0.55) : palette.subtleFill,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: disabled != null
              ? null
              : () => _exec(commandId, dismiss: dismiss),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: danger ? palette.dangerBorder : palette.border,
                width: 1,
              ),
            ),
            child: Row(
              children: [
                Icon(
                  desc.icon,
                  size: 16,
                  color: disabled != null
                      ? palette.mutedFg.withOpacity(0.5)
                      : (danger ? palette.dangerFg : palette.mutedFg),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        labelOverride ?? translate(desc.labelKey),
                        maxLines: 2,
                        softWrap: true,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: disabled != null
                              ? palette.mutedFg.withOpacity(0.65)
                              : fg,
                          fontSize: 12.5,
                          fontWeight:
                              danger ? FontWeight.w500 : FontWeight.normal,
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
                          : palette.mutedFg,
                      fontSize: 10.5,
                    ),
                  ),
                ],
                if (trailing != null) ...[
                  const SizedBox(width: 4),
                  trailing,
                ],
              ],
            ),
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
      padding: const EdgeInsets.only(top: 2),
      child: Wrap(
        spacing: 6,
        runSpacing: 2,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            reasonText,
            style: TextStyle(color: palette.warningFg, fontSize: 11),
          ),
          if (disabled.quickFixCommandId != null)
            InkWell(
              onTap: () => _exec(disabled.quickFixCommandId!),
              child: Text(
                translate('Exit View Mode'),
                style: TextStyle(
                  color: palette.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  decoration: TextDecoration.underline,
                ),
              ),
            ),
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
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? palette.accent.withOpacity(0.20) : palette.subtleFill,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? palette.accent : palette.border,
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
              const SizedBox(width: 4),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: onTap == null
                      ? palette.mutedFg.withOpacity(0.5)
                      : (selected ? palette.accent : palette.fg),
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _advancedExpander(
    HudSurfacePalette palette, {
    required String title,
    required bool expanded,
    required VoidCallback onToggle,
    required List<Widget> children,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: onToggle,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
            child: Row(
              children: [
                Icon(Icons.tune_outlined, size: 15, color: palette.mutedFg),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.fg,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Icon(
                  expanded
                      ? Icons.keyboard_arrow_up
                      : Icons.keyboard_arrow_right,
                  size: 18,
                  color: palette.mutedFg,
                ),
              ],
            ),
          ),
        ),
        if (expanded)
          Container(
            margin: const EdgeInsets.only(top: 6),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: palette.subtleFill,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: palette.border, width: 1),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
          ),
      ],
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
          translate('View Mode'),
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
            if (snap.isDesktopClient && !snap.isWebClient && snap.canAdjustWindow)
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
            (snap.isVirtualDisplayResolution || snap.resolutionsCount > 1) &&
            snap.currentDisplay != kAllDisplayValue) ...[
          _sectionDivider(palette),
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
          title: translate('Advanced'),
          expanded: _advancedDisplayOpen,
          onToggle: () =>
              setState(() => _advancedDisplayOpen = !_advancedDisplayOpen),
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

    Widget spatialCanvas;
    if (rect != null && rect.width > 0 && rect.height > 0) {
      const double boxWidth = 260;
      const double boxHeight = 76;
      final scale = math.min(
        (boxWidth - 16) / rect.width,
        (boxHeight - 16) / rect.height,
      );
      final totalW = rect.width * scale;
      final totalH = rect.height * scale;
      final offsetX = (boxWidth - totalW) / 2;
      final offsetY = (boxHeight - totalH) / 2;

      spatialCanvas = SizedBox(
        width: boxWidth,
        height: boxHeight,
        child: Stack(
          children: [
            for (var i = 0; i < displays.length; i++)
              Positioned(
                left: (displays[i].x - rect.left) * scale + offsetX,
                top: (displays[i].y - rect.top) * scale + offsetY,
                width: math.max(24, (displays[i].width / displays[i].scale) * scale),
                height: math.max(20, (displays[i].height / displays[i].scale) * scale),
                child: Padding(
                  padding: const EdgeInsets.all(1.5),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () => selectMonitor(i),
                    child: Container(
                      decoration: BoxDecoration(
                        color: snap.currentDisplay == i ||
                                snap.currentDisplay == kAllDisplayValue
                            ? palette.accent.withOpacity(0.28)
                            : palette.subtleFill,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: snap.currentDisplay == i ||
                                  snap.currentDisplay == kAllDisplayValue
                              ? palette.accent
                              : palette.border,
                          width: snap.currentDisplay == i ? 1.8 : 1.0,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          '${i + 1}',
                          style: TextStyle(
                            color: snap.currentDisplay == i
                                ? palette.accent
                                : palette.fg,
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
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
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: palette.subtleFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: palette.border, width: 1),
      ),
      child: Column(
        children: [
          Center(child: spatialCanvas),
          if (snap.isDesktopClient &&
              !snap.isWebClient &&
              snap.isSupportMultiDisplay &&
              displays.length > 1) ...[
            const SizedBox(height: 6),
            _segmentedChip(
              palette,
              icon: Icons.view_carousel_outlined,
              label: translate('All monitors'),
              selected: snap.currentDisplay == kAllDisplayValue,
              onTap: () => selectMonitor(kAllDisplayValue),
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
                Expanded(
                  child: Text(
                    translate('Resolution'),
                    style: TextStyle(
                      color: palette.mutedFg,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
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
        _sectionHeader(palette, translate('Input & control')),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleViewOnly,
          snap: snap,
          value: snap.viewOnly,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleShowMyCursor,
          snap: snap,
          value: snap.showMyCursor,
          indent: 14,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleBlockInput,
          snap: snap,
          value: snap.blockInput,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleRelativeMouseMode,
          snap: snap,
          value: snap.relativeMouseMode,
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
            title: translate('Advanced'),
            expanded: _advancedControlOpen,
            onToggle: () =>
                setState(() => _advancedControlOpen = !_advancedControlOpen),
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
      ],
    );
  }

  // ── 3. Shared Peripheral Channels Domain ───────────────────────────────────

  Widget _buildChannelsDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _sectionHeader(
          palette,
          translate('Audio'),
          summary: snap.muted ? translate('Mute') : null,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleMute,
          snap: snap,
          value: snap.muted,
        ),
        _sectionDivider(palette),
        _sectionHeader(
          palette,
          translate('Clipboard'),
          summary: (snap.viewOnly || snap.disableClipboard)
              ? translate('Disable clipboard')
              : null,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleDisableClipboard,
          snap: snap,
          value: snap.viewOnly || snap.disableClipboard,
        ),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleEnableFileCopyPaste,
          snap: snap,
          value: snap.enableFileCopyPaste,
        ),
        const SizedBox(height: 4),
        _actionRow(
          palette,
          commandId: kShortcutActionSendClipboardKeystrokes,
          snap: snap,
        ),
      ],
    );
  }

  // ── 4. Sub-session & Capture Tools Domain ──────────────────────────────────

  Widget _buildToolsDomain(
    BuildContext context,
    HudSurfacePalette palette,
    SessionCapabilitySnapshot snap,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (snap.isDefaultConn && snap.isDesktopClient) ...[
          _sectionHeader(palette, translate('Tools')),
          _actionRow(
            palette,
            commandId: kHudCommandOpenFileTransfer,
            snap: snap,
          ),
          _actionRow(
            palette,
            commandId: kHudCommandOpenTerminal,
            snap: snap,
            labelOverride: '${translate('Terminal')} (beta)',
          ),
          _actionRow(
            palette,
            commandId: kHudCommandOpenTcpTunneling,
            snap: snap,
          ),
          _actionRow(
            palette,
            commandId: kHudCommandOpenViewCamera,
            snap: snap,
          ),
          _sectionDivider(palette),
        ],
        _sectionHeader(palette, translate('Recording')),
        _toggleRow(
          palette,
          commandId: kShortcutActionToggleRecording,
          snap: snap,
          value: snap.isRecording,
          labelOverride: translate(snap.isRecording
              ? 'Stop session recording'
              : 'Start session recording'),
        ),
        _actionRow(
          palette,
          commandId: kShortcutActionScreenshot,
          snap: snap,
          labelOverride: snap.screenshotCooldownSeconds > 0
              ? '${translate('Taking screenshot')} (${snap.screenshotCooldownSeconds}s)'
              : translate('Take screenshot'),
        ),
      ],
    );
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
        _sectionHeader(palette, translate('Collaboration')),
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
                      child: Text(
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
        _sectionHeader(palette, translate('Security & power')),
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
            color: palette.dangerBg.withOpacity(0.42),
            borderRadius: BorderRadius.circular(10),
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
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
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

/// Tier 3 searchable Command Palette driven by [SessionCommandRegistry].
class HudCommandPaletteDialog extends StatefulWidget {
  final SessionCapabilityStore store;
  final SessionCommandContext Function({bool dismissAfter}) contextFactory;
  final VoidCallback onClose;

  const HudCommandPaletteDialog({
    Key? key,
    required this.store,
    required this.contextFactory,
    required this.onClose,
  }) : super(key: key);

  @override
  State<HudCommandPaletteDialog> createState() =>
      _HudCommandPaletteDialogState();
}

class _HudCommandPaletteDialogState extends State<HudCommandPaletteDialog> {
  final TextEditingController _queryController = TextEditingController();
  final FocusNode _inputFocusNode = FocusNode();
  int _selectedIndex = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _inputFocusNode.requestFocus();
    });
  }

  @override
  void dispose() {
    _queryController.dispose();
    _inputFocusNode.dispose();
    super.dispose();
  }

  Future<void> _runMatch(CommandSearchMatch match) async {
    if (match.availability is! CommandAvailable) return;
    widget.onClose();
    await SessionCommandRegistry.execute(
      match.descriptor.id,
      widget.contextFactory(dismissAfter: true),
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return Obx(() {
      final snap = widget.store.snapshot.value;
      final matches =
          SessionCommandRegistry.search(_queryController.text, snap);
      if (_selectedIndex >= matches.length) {
        _selectedIndex = matches.isEmpty ? 0 : matches.length - 1;
      }

      return Shortcuts(
        shortcuts: const <ShortcutActivator, Intent>{
          SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
        },
        child: Actions(
          actions: <Type, Action<Intent>>{
            DismissIntent: CallbackAction<DismissIntent>(
              onInvoke: (_) {
                widget.onClose();
                return null;
              },
            ),
          },
          child: Focus(
            onKeyEvent: (node, event) {
              if (event is! KeyDownEvent) return KeyEventResult.ignored;
              if (event.logicalKey == LogicalKeyboardKey.escape) {
                widget.onClose();
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowDown &&
                  matches.isNotEmpty) {
                setState(() {
                  _selectedIndex = (_selectedIndex + 1) % matches.length;
                });
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
                  matches.isNotEmpty) {
                setState(() {
                  _selectedIndex =
                      (_selectedIndex - 1 + matches.length) % matches.length;
                });
                return KeyEventResult.handled;
              }
              if (event.logicalKey == LogicalKeyboardKey.enter &&
                  matches.isNotEmpty) {
                unawaited(_runMatch(matches[_selectedIndex]));
                return KeyEventResult.handled;
              }
              return KeyEventResult.ignored;
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: widget.onClose,
                    child: Container(color: Colors.black.withOpacity(0.38)),
                  ),
                ),
                Align(
                  alignment: const Alignment(0, -0.55),
                  child: ConstrainedBox(
                    constraints:
                        const BoxConstraints(maxWidth: 520, maxHeight: 420),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Material(
                        color: palette.popoverBg,
                        elevation: 16,
                        borderRadius: BorderRadius.circular(14),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: palette.border, width: 1),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 12, vertical: 8),
                                child: Row(
                                  children: [
                                    Icon(Icons.search,
                                        size: 18, color: palette.mutedFg),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: TextField(
                                        controller: _queryController,
                                        focusNode: _inputFocusNode,
                                        onChanged: (_) =>
                                            setState(() => _selectedIndex = 0),
                                        style: TextStyle(
                                            color: palette.fg, fontSize: 13.5),
                                        decoration: InputDecoration(
                                          isDense: true,
                                          border: InputBorder.none,
                                          hintText:
                                              translate('Search commands'),
                                          hintStyle: TextStyle(
                                              color: palette.mutedFg,
                                              fontSize: 13),
                                        ),
                                      ),
                                    ),
                                    IconButton(
                                      iconSize: 16,
                                      padding: EdgeInsets.zero,
                                      constraints: const BoxConstraints(
                                          minWidth: 26, minHeight: 26),
                                      onPressed: widget.onClose,
                                      icon: Icon(Icons.close,
                                          color: palette.mutedFg),
                                    ),
                                  ],
                                ),
                              ),
                              Divider(
                                  height: 1,
                                  thickness: 1,
                                  color: palette.border),
                              Flexible(
                                child: matches.isEmpty
                                    ? Padding(
                                        padding: const EdgeInsets.all(24),
                                        child: Text(
                                          translate('No matching commands'),
                                          style: TextStyle(
                                              color: palette.mutedFg,
                                              fontSize: 12.5),
                                        ),
                                      )
                                    : ListView.builder(
                                        shrinkWrap: true,
                                        padding: const EdgeInsets.all(6),
                                        itemCount: matches.length,
                                        itemBuilder: (ctx, i) {
                                          final m = matches[i];
                                          final isSelected =
                                              i == _selectedIndex;
                                          final dis = m.availability
                                                  is CommandDisabled
                                              ? m.availability
                                                  as CommandDisabled
                                              : null;
                                          final isDanger =
                                              m.descriptor.risk ==
                                                  CommandRisk.danger;
                                          final shortcut = m.descriptor
                                                      .shortcutActionId !=
                                                  null
                                              ? ShortcutDisplay.formatFor(m
                                                  .descriptor.shortcutActionId!)
                                              : null;

                                          return InkWell(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            onTap: dis != null
                                                ? null
                                                : () => _runMatch(m),
                                            child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 10,
                                                      vertical: 8),
                                              decoration: BoxDecoration(
                                                color: isSelected
                                                    ? palette.accent
                                                        .withOpacity(0.18)
                                                    : Colors.transparent,
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              child: Row(
                                                children: [
                                                  Icon(
                                                    m.descriptor.icon,
                                                    size: 16,
                                                    color: dis != null
                                                        ? palette.mutedFg
                                                            .withOpacity(0.45)
                                                        : (isDanger
                                                            ? palette.dangerFg
                                                            : palette.mutedFg),
                                                  ),
                                                  const SizedBox(width: 8),
                                                  Expanded(
                                                    child: Column(
                                                      crossAxisAlignment:
                                                          CrossAxisAlignment
                                                              .start,
                                                      mainAxisSize:
                                                          MainAxisSize.min,
                                                      children: [
                                                        Row(
                                                          children: [
                                                            Container(
                                                              padding: const EdgeInsets
                                                                  .symmetric(
                                                                  horizontal: 5,
                                                                  vertical: 1),
                                                              decoration:
                                                                  BoxDecoration(
                                                                color: isDanger
                                                                    ? palette
                                                                        .dangerBg
                                                                    : palette
                                                                        .subtleFill,
                                                                borderRadius:
                                                                    BorderRadius
                                                                        .circular(
                                                                            4),
                                                              ),
                                                              child: Text(
                                                                translate(
                                                                    SessionCommandRegistry
                                                                        .domainTitleKey(m
                                                                            .descriptor
                                                                            .domain)),
                                                                style:
                                                                    TextStyle(
                                                                  color: isDanger
                                                                      ? palette
                                                                          .dangerFg
                                                                      : palette
                                                                          .mutedFg,
                                                                  fontSize: 10,
                                                                ),
                                                              ),
                                                            ),
                                                            const SizedBox(
                                                                width: 6),
                                                            Expanded(
                                                              child: Text(
                                                                translate(m
                                                                    .descriptor
                                                                    .labelKey),
                                                                maxLines: 1,
                                                                overflow:
                                                                    TextOverflow
                                                                        .ellipsis,
                                                                style:
                                                                    TextStyle(
                                                                  color: dis !=
                                                                          null
                                                                      ? palette
                                                                          .mutedFg
                                                                          .withOpacity(
                                                                              0.6)
                                                                      : (isDanger
                                                                          ? palette
                                                                              .dangerFg
                                                                          : palette
                                                                              .fg),
                                                                  fontSize:
                                                                      12.5,
                                                                ),
                                                              ),
                                                            ),
                                                          ],
                                                        ),
                                                        if (dis != null)
                                                          Padding(
                                                            padding:
                                                                const EdgeInsets
                                                                    .only(
                                                                    top: 2),
                                                            child: Text(
                                                              dis.detailSuffix !=
                                                                      null
                                                                  ? '${translate(dis.reasonKey)} (${dis.detailSuffix})'
                                                                  : translate(dis
                                                                      .reasonKey),
                                                              style: TextStyle(
                                                                color: palette
                                                                    .warningFg,
                                                                fontSize: 10.5,
                                                              ),
                                                            ),
                                                          ),
                                                      ],
                                                    ),
                                                  ),
                                                  if (m.valueSummary != null)
                                                    Container(
                                                      margin:
                                                          const EdgeInsets.only(
                                                              left: 6),
                                                      padding: const EdgeInsets
                                                          .symmetric(
                                                          horizontal: 6,
                                                          vertical: 2),
                                                      decoration: BoxDecoration(
                                                        color: palette.accent
                                                            .withOpacity(0.16),
                                                        borderRadius:
                                                            BorderRadius
                                                                .circular(4),
                                                      ),
                                                      child: Text(
                                                        m.valueSummary!,
                                                        style: TextStyle(
                                                          color: palette.accent,
                                                          fontSize: 10,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                        ),
                                                      ),
                                                    ),
                                                  if (shortcut != null)
                                                    Padding(
                                                      padding:
                                                          const EdgeInsets.only(
                                                              left: 8),
                                                      child: Text(
                                                        shortcut,
                                                        style: TextStyle(
                                                          color:
                                                              palette.mutedFg,
                                                          fontSize: 10.5,
                                                        ),
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}
