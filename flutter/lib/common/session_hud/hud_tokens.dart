import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../common.dart';
import 'command_registry.dart';

/// Elevation tiers of the HUD glass stack: canvas -> glass (bar / pill) ->
/// glassStrong (popovers, drawers) -> solid (command palette, danger confirm).
enum HudSurfaceLevel { glass, glassStrong, solid }

/// Design tokens shared by the Desktop and Mobile HUD Control Surfaces.
///
/// Semantic colors always come with a `*Bg` soft fill; color never carries
/// meaning alone (every badge also has an icon and a label or tooltip).
class HudSurfacePalette {
  final bool isDark;

  // Glass stack.
  final Color glass;
  final Color glassStrong;
  final Color solid;
  final Color glassHighlight;
  final Color scrim;
  final Color shadow;

  // Legacy surface aliases kept for existing call sites.
  final Color barBg;
  final Color popoverBg;

  // Lines and interaction fills.
  final Color border;
  final Color subtleFill;
  final Color hoverFill;
  final Color pressFill;
  final Color selectedFill;
  final Color track;

  // Text.
  final Color fg;
  final Color mutedFg;
  final Color faintFg;

  // Semantic tones.
  final Color accent;
  final Color accentSoft;
  final Color dangerBg;
  final Color dangerBorder;
  final Color dangerFg;
  final Color warningFg;
  final Color warningBg;
  final Color successFg;
  final Color successBg;
  final Color privacyFg;
  final Color privacyBg;
  final Color neutralFg;
  final Color neutralBg;

  // Host / guest boundary tags.
  final Color localFg;
  final Color remoteFg;
  final Color channelFg;

  const HudSurfacePalette({
    required this.isDark,
    required this.glass,
    required this.glassStrong,
    required this.solid,
    required this.glassHighlight,
    required this.scrim,
    required this.shadow,
    required this.barBg,
    required this.popoverBg,
    required this.border,
    required this.subtleFill,
    required this.hoverFill,
    required this.pressFill,
    required this.selectedFill,
    required this.track,
    required this.fg,
    required this.mutedFg,
    required this.faintFg,
    required this.accent,
    required this.accentSoft,
    required this.dangerBg,
    required this.dangerBorder,
    required this.dangerFg,
    required this.warningFg,
    required this.warningBg,
    required this.successFg,
    required this.successBg,
    required this.privacyFg,
    required this.privacyBg,
    required this.neutralFg,
    required this.neutralBg,
    required this.localFg,
    required this.remoteFg,
    required this.channelFg,
  });

  static const HudSurfacePalette dark = HudSurfacePalette(
    isDark: true,
    glass: Color(0x9E161920),
    glassStrong: Color(0xDB181B23),
    solid: Color(0xF71A1D25),
    glassHighlight: Color(0x12FFFFFF),
    scrim: Color(0x6B06080C),
    shadow: Color(0x99000000),
    barBg: Color(0xDB181B23),
    popoverBg: Color(0xF71A1D25),
    border: Color(0x17FFFFFF),
    subtleFill: Color(0x0FFFFFFF),
    hoverFill: Color(0x0FFFFFFF),
    pressFill: Color(0x1CFFFFFF),
    selectedFill: Color(0x1AFFFFFF),
    track: Color(0x24FFFFFF),
    fg: Color(0xFFECEEF3),
    mutedFg: Color(0xFFA6ACB8),
    faintFg: Color(0xFF6F7583),
    accent: Color(0xFF6B95FF),
    accentSoft: Color(0x2B6B95FF),
    dangerBg: Color(0x26FF6B70),
    dangerBorder: Color(0x59FF6B70),
    dangerFg: Color(0xFFFF6B70),
    warningFg: Color(0xFFF3B851),
    warningBg: Color(0x26F3B851),
    successFg: Color(0xFF45D691),
    successBg: Color(0x2645D691),
    privacyFg: Color(0xFFB39DFF),
    privacyBg: Color(0x2BB39DFF),
    neutralFg: Color(0xFFC6CBD6),
    neutralBg: Color(0x1FC6CBD6),
    localFg: Color(0xFF9AA3B2),
    remoteFg: Color(0xFF93A0FF),
    channelFg: Color(0xFF3CCBBB),
  );

  static const HudSurfacePalette light = HudSurfacePalette(
    isDark: false,
    glass: Color(0xA8FFFFFF),
    glassStrong: Color(0xE6FFFFFF),
    solid: Color(0xF7FFFFFF),
    glassHighlight: Color(0xD9FFFFFF),
    scrim: Color(0x4D06080C),
    shadow: Color(0x47141C2D),
    barBg: Color(0xE6FFFFFF),
    popoverBg: Color(0xF7FFFFFF),
    border: Color(0x14101622),
    subtleFill: Color(0x0D101622),
    hoverFill: Color(0x0D101622),
    pressFill: Color(0x17101622),
    selectedFill: Color(0x14101622),
    track: Color(0x24101622),
    fg: Color(0xFF12151B),
    mutedFg: Color(0xFF4F5766),
    faintFg: Color(0xFF8A909C),
    accent: Color(0xFF2E66F5),
    accentSoft: Color(0x1F2E66F5),
    dangerBg: Color(0x1ADC3E45),
    dangerBorder: Color(0x52DC3E45),
    dangerFg: Color(0xFFDC3E45),
    warningFg: Color(0xFFB87908),
    warningBg: Color(0x21D69214),
    successFg: Color(0xFF13985A),
    successBg: Color(0x1F13985A),
    privacyFg: Color(0xFF7656DB),
    privacyBg: Color(0x1F7656DB),
    neutralFg: Color(0xFF4A5261),
    neutralBg: Color(0x174A5261),
    localFg: Color(0xFF687083),
    remoteFg: Color(0xFF4C5BE0),
    channelFg: Color(0xFF0B9888),
  );

  static HudSurfacePalette of(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark ? dark : light;

  Color surface(HudSurfaceLevel level) {
    switch (level) {
      case HudSurfaceLevel.glass:
        return glass;
      case HudSurfaceLevel.glassStrong:
        return glassStrong;
      case HudSurfaceLevel.solid:
        return solid;
    }
  }

  Color boundaryColor(CommandBoundary boundary) {
    switch (boundary) {
      case CommandBoundary.client:
        return localFg;
      case CommandBoundary.host:
        return remoteFg;
      case CommandBoundary.channel:
        return channelFg;
    }
  }

  (Color bg, Color fg, Color border) toneColors(ActiveBadgeTone tone) {
    switch (tone) {
      case ActiveBadgeTone.danger:
        return (dangerBg, dangerFg, dangerBorder);
      case ActiveBadgeTone.warning:
        return (warningBg, warningFg, warningFg.withOpacity(0.35));
      case ActiveBadgeTone.success:
        return (successBg, successFg, successFg.withOpacity(0.35));
      case ActiveBadgeTone.privacy:
        return (privacyBg, privacyFg, privacyFg.withOpacity(0.35));
      case ActiveBadgeTone.accent:
        return (accentSoft, accent, accent.withOpacity(0.35));
      case ActiveBadgeTone.neutral:
        return (neutralBg, neutralFg, neutralFg.withOpacity(0.25));
    }
  }

  Color toneFg(ActiveBadgeTone tone) => toneColors(tone).$2;
}

/// Spacing, radius, blur and motion tokens (4px grid).
class HudTokens {
  const HudTokens._();

  static const double s1 = 4;
  static const double s2 = 8;
  static const double s3 = 12;
  static const double s4 = 16;
  static const double s5 = 20;
  static const double s6 = 24;

  static const double radiusXs = 6;
  static const double radiusSm = 8;
  static const double radiusMd = 10;
  static const double radiusLg = 14;
  static const double radiusXl = 18;
  static const double radius2xl = 22;

  static const double blurSigma = 22;

  static const double barHeight = 46;
  static const double barButton = 36;
  static const double mobileButtonMin = 50;

  static const Duration fast = Duration(milliseconds: 120);
  static const Duration med = Duration(milliseconds: 180);
  static const Duration slow = Duration(milliseconds: 260);
  static const Duration breathe = Duration(milliseconds: 1600);
  static const Duration undoWindow = Duration(seconds: 5);
  static const Duration escapeCompactDelay = Duration(milliseconds: 3500);

  static const Curve easeOut = Cubic(0.2, 0.8, 0.2, 1);
  static const Curve spring = Cubic(0.34, 1.45, 0.64, 1);

  static const String monoFamily = 'monospace';
}

/// Frosted-glass container with a 1px top inner highlight.
///
/// Uses `withOpacity` / const ARGB colors only so it builds on Flutter 3.24.
class HudGlassSurface extends StatelessWidget {
  final Widget child;
  final HudSurfaceLevel level;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final bool elevated;
  final bool blur;
  final Color? tint;
  final Color? borderColor;

  const HudGlassSurface({
    Key? key,
    required this.child,
    this.level = HudSurfaceLevel.glass,
    this.borderRadius = const BorderRadius.all(
      Radius.circular(HudTokens.radiusLg),
    ),
    this.padding,
    this.elevated = true,
    this.blur = true,
    this.tint,
    this.borderColor,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final fill = tint ?? palette.surface(level);
    final radius = borderRadius.topLeft.x;
    Widget body = DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: borderRadius,
        border: Border.all(color: borderColor ?? palette.border, width: 1),
      ),
      child: Stack(
        children: [
          Padding(
            padding: padding ?? EdgeInsets.zero,
            child: child,
          ),
          Positioned(
            top: 0,
            left: radius,
            right: radius,
            height: 1,
            child: IgnorePointer(
              child: ColoredBox(color: palette.glassHighlight),
            ),
          ),
        ],
      ),
    );
    if (blur) {
      body = BackdropFilter(
        filter: ui.ImageFilter.blur(
          sigmaX: HudTokens.blurSigma,
          sigmaY: HudTokens.blurSigma,
        ),
        child: body,
      );
    }
    body = ClipRRect(borderRadius: borderRadius, child: body);
    if (!elevated) return body;
    final pop = level != HudSurfaceLevel.glass;
    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: [
          BoxShadow(
            color: palette.shadow,
            blurRadius: pop ? 48 : 28,
            spreadRadius: pop ? -14 : -10,
            offset: Offset(0, pop ? 22 : 12),
          ),
          BoxShadow(
            color: palette.shadow.withOpacity(0.35),
            blurRadius: pop ? 14 : 6,
            offset: Offset(0, pop ? 4 : 2),
          ),
        ],
      ),
      child: body,
    );
  }
}

/// Small `Local / Remote / Channel` capsule showing which side a setting
/// affects (Host / Guest boundary).
class HudBoundaryTag extends StatelessWidget {
  final CommandBoundary boundary;
  final bool dense;

  const HudBoundaryTag({
    Key? key,
    required this.boundary,
    this.dense = false,
  }) : super(key: key);

  static String labelKey(CommandBoundary boundary) {
    switch (boundary) {
      case CommandBoundary.client:
        return 'Local';
      case CommandBoundary.host:
        return 'Remote';
      case CommandBoundary.channel:
        return 'Channel';
    }
  }

  static IconData icon(CommandBoundary boundary) {
    switch (boundary) {
      case CommandBoundary.client:
        return Icons.laptop_outlined;
      case CommandBoundary.host:
        return Icons.desktop_windows_outlined;
      case CommandBoundary.channel:
        return Icons.swap_horiz;
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final color = palette.boundaryColor(boundary);
    return Container(
      height: dense ? 16 : 18,
      padding: EdgeInsets.only(left: dense ? 3 : 4, right: dense ? 5 : 6),
      decoration: BoxDecoration(
        color: color.withOpacity(0.14),
        borderRadius: BorderRadius.circular(5),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon(boundary), size: dense ? 10 : 11, color: color),
          const SizedBox(width: 3),
          Text(
            translate(labelKey(boundary)),
            style: TextStyle(
              color: color,
              fontSize: dense ? 9.5 : 10,
              fontWeight: FontWeight.w600,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}
