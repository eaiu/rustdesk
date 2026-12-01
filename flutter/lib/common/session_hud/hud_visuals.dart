import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'command_registry.dart';
import 'hud_tokens.dart';

/// Rebuilds [builder] once per second while [active].
class HudLiveTicker extends StatefulWidget {
  final Widget Function(BuildContext context, DateTime now) builder;
  final bool active;

  const HudLiveTicker({
    Key? key,
    required this.builder,
    this.active = true,
  }) : super(key: key);

  @override
  State<HudLiveTicker> createState() => _HudLiveTickerState();
}

class _HudLiveTickerState extends State<HudLiveTicker> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant HudLiveTicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active != widget.active) _sync();
  }

  void _sync() {
    if (widget.active) {
      _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _timer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, DateTime.now());
}

/// Live `mm:ss` / `h:mm:ss` counter since [startedAt], in tabular figures.
class HudElapsedText extends StatelessWidget {
  final DateTime startedAt;
  final TextStyle? style;

  const HudElapsedText({
    Key? key,
    required this.startedAt,
    this.style,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final base = style ?? const TextStyle();
    final features = <FontFeature>[
      ...?base.fontFeatures,
      const FontFeature.tabularFigures(),
    ];
    return HudLiveTicker(
      builder: (context, now) => Text(
        formatHudElapsed(now.difference(startedAt)),
        maxLines: 1,
        softWrap: false,
        style: base.copyWith(fontFeatures: features),
      ),
    );
  }
}

/// Opacity pulse (1.0 <-> 0.35) used for live-state indicators.
class HudBreathing extends StatefulWidget {
  final Widget child;
  final bool active;
  final Duration period;

  const HudBreathing({
    Key? key,
    required this.child,
    this.active = true,
    this.period = HudTokens.breathe,
  }) : super(key: key);

  @override
  State<HudBreathing> createState() => _HudBreathingState();
}

class _HudBreathingState extends State<HudBreathing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller =
      AnimationController(vsync: this, duration: widget.period);
  late final Animation<double> _opacity = _controller.drive(
    TweenSequence<double>([
      TweenSequenceItem(
        tween: Tween(begin: 1.0, end: 0.35)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 50,
      ),
      TweenSequenceItem(
        tween: Tween(begin: 0.35, end: 1.0)
            .chain(CurveTween(curve: Curves.easeInOut)),
        weight: 50,
      ),
    ]),
  );

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant HudBreathing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.period != widget.period) {
      _controller.duration = widget.period;
      if (_controller.isAnimating) _controller.repeat();
    }
    if (oldWidget.active != widget.active) _sync();
  }

  void _sync() {
    if (widget.active) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
      _controller.value = 0;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return widget.child;
    return FadeTransition(opacity: _opacity, child: widget.child);
  }
}

class HudBreathingDot extends StatelessWidget {
  final Color color;
  final double size;
  final bool active;

  const HudBreathingDot({
    Key? key,
    required this.color,
    this.size = 8,
    this.active = true,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return HudBreathing(
      active: active,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(color: color.withOpacity(0.45), blurRadius: size * 0.75),
          ],
        ),
      ),
    );
  }
}

/// Keyboard keycap with a heavier bottom edge.
class HudKeycap extends StatelessWidget {
  final String label;
  final bool dense;

  const HudKeycap(this.label, {Key? key, this.dense = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return CustomPaint(
      painter: _KeycapPainter(
        fill: palette.hoverFill,
        edge: palette.track,
        radius: dense ? 4 : 5,
      ),
      child: Container(
        constraints: BoxConstraints(minWidth: dense ? 18 : 20),
        height: dense ? 17 : 19,
        padding: EdgeInsets.fromLTRB(dense ? 4 : 5, 0, dense ? 4 : 5, 1),
        alignment: Alignment.center,
        child: Text(
          label,
          maxLines: 1,
          softWrap: false,
          style: TextStyle(
            fontFamily: HudTokens.monoFamily,
            fontSize: dense ? 9.5 : 10.5,
            fontWeight: FontWeight.w600,
            height: 1.0,
            color: palette.mutedFg,
          ),
        ),
      ),
    );
  }
}

class _KeycapPainter extends CustomPainter {
  final Color fill;
  final Color edge;
  final double radius;

  const _KeycapPainter({
    required this.fill,
    required this.edge,
    required this.radius,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final outer = RRect.fromRectAndRadius(
      Offset.zero & size,
      Radius.circular(radius),
    );
    final inner = RRect.fromLTRBR(
      1,
      1,
      size.width - 1,
      size.height - 2,
      Radius.circular(math.max(0, radius - 1)),
    );
    canvas.drawRRect(inner, Paint()..color = fill);
    canvas.drawDRRect(outer, inner, Paint()..color = edge);
  }

  @override
  bool shouldRepaint(covariant _KeycapPainter oldDelegate) =>
      oldDelegate.fill != fill ||
      oldDelegate.edge != edge ||
      oldDelegate.radius != radius;
}

class HudKeycapRow extends StatelessWidget {
  final List<String> keys;
  final bool dense;

  const HudKeycapRow(this.keys, {Key? key, this.dense = false})
      : super(key: key);

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    for (var i = 0; i < keys.length; i++) {
      if (i > 0) children.add(SizedBox(width: dense ? 2 : 3));
      children.add(HudKeycap(keys[i], dense: dense));
    }
    return Row(mainAxisSize: MainAxisSize.min, children: children);
  }
}

/// Fixed-size shimmering placeholder so real content swaps in without a
/// layout jump.
class HudSkeletonBlock extends StatefulWidget {
  final double width;
  final double height;
  final double radius;

  const HudSkeletonBlock({
    Key? key,
    this.width = double.infinity,
    this.height = 14,
    this.radius = 8,
  }) : super(key: key);

  @override
  State<HudSkeletonBlock> createState() => _HudSkeletonBlockState();
}

class _HudSkeletonBlockState extends State<HudSkeletonBlock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final borderRadius = BorderRadius.circular(widget.radius);
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final shift = _controller.value * 4 - 2;
          return DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: borderRadius,
              gradient: LinearGradient(
                begin: Alignment(-1 + shift, 0),
                end: Alignment(1 + shift, 0),
                colors: [palette.hoverFill, palette.pressFill, palette.hoverFill],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// One remote display in desktop coordinates.
class HudMonitorRect {
  final int index;
  final Rect rect;
  final String? caption;
  final bool primary;

  const HudMonitorRect({
    required this.index,
    required this.rect,
    this.caption,
    this.primary = false,
  });
}

Rect _hudMonitorBounds(List<HudMonitorRect> monitors) {
  var bounds = monitors.first.rect;
  for (final m in monitors.skip(1)) {
    bounds = bounds.expandToInclude(m.rect);
  }
  return bounds;
}

List<Rect> _hudLayoutMonitors(
  List<HudMonitorRect> monitors,
  Size area, {
  required double padding,
  required double gap,
  required Size minSize,
}) {
  if (monitors.isEmpty) return const [];
  final bounds = _hudMonitorBounds(monitors);
  final availW = math.max(1.0, area.width - padding * 2);
  final availH = math.max(1.0, area.height - padding * 2);
  final bw = math.max(1.0, bounds.width);
  final bh = math.max(1.0, bounds.height);
  final scale = math.min(availW / bw, availH / bh);
  final dx = (area.width - bw * scale) / 2;
  final dy = (area.height - bh * scale) / 2;
  return monitors.map((m) {
    final r = Rect.fromLTWH(
      dx + (m.rect.left - bounds.left) * scale,
      dy + (m.rect.top - bounds.top) * scale,
      m.rect.width * scale,
      m.rect.height * scale,
    ).deflate(gap / 2);
    final w = math.max(minSize.width, r.width);
    final h = math.max(minSize.height, r.height);
    return Rect.fromCenter(center: r.center, width: w, height: h);
  }).toList();
}

/// Spatial display selector: monitors drawn at their real relative positions.
///
/// Each tile shows `index + 1`, matching the 1-based display numbering users
/// see elsewhere; [onSelect] receives the raw [HudMonitorRect.index].
class HudMonitorTopology extends StatelessWidget {
  final List<HudMonitorRect> monitors;
  final Set<int> selected;
  final ValueChanged<int>? onSelect;
  final double height;
  final String? primaryLabel;

  const HudMonitorTopology({
    Key? key,
    required this.monitors,
    required this.selected,
    this.onSelect,
    this.height = 124,
    this.primaryLabel,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final radius = BorderRadius.circular(HudTokens.radiusLg - 2);
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: palette.hoverFill,
        borderRadius: radius,
        border: Border.all(color: palette.border),
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: CustomPaint(
          painter: _HudDotGridPainter(color: palette.track),
          child: LayoutBuilder(builder: (context, constraints) {
            final area = Size(
              constraints.maxWidth.isFinite ? constraints.maxWidth : 300,
              constraints.maxHeight.isFinite ? constraints.maxHeight : height,
            );
            final rects = _hudLayoutMonitors(
              monitors,
              area,
              padding: 14,
              gap: 2,
              minSize: const Size(28, 20),
            );
            return Stack(
              children: [
                for (var i = 0; i < monitors.length; i++)
                  Positioned.fromRect(
                    rect: rects[i],
                    child: _HudMonitorTile(
                      monitor: monitors[i],
                      selected: selected.contains(monitors[i].index),
                      primaryLabel: primaryLabel,
                      onTap: onSelect == null
                          ? null
                          : () => onSelect!(monitors[i].index),
                    ),
                  ),
              ],
            );
          }),
        ),
      ),
    );
  }
}

class _HudMonitorTile extends StatefulWidget {
  final HudMonitorRect monitor;
  final bool selected;
  final String? primaryLabel;
  final VoidCallback? onTap;

  const _HudMonitorTile({
    required this.monitor,
    required this.selected,
    required this.primaryLabel,
    required this.onTap,
  });

  @override
  State<_HudMonitorTile> createState() => _HudMonitorTileState();
}

class _HudMonitorTileState extends State<_HudMonitorTile> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final m = widget.monitor;
    final sel = widget.selected;
    final borderColor = sel
        ? palette.accent
        : (_hover ? palette.mutedFg : palette.faintFg);
    final fg = sel ? palette.accent : (_hover ? palette.fg : palette.mutedFg);
    final radius = BorderRadius.circular(HudTokens.radiusXs);
    final caption = m.caption;
    final primaryLabel = widget.primaryLabel;
    Widget tile = AnimatedContainer(
      duration: HudTokens.med,
      curve: HudTokens.easeOut,
      decoration: BoxDecoration(
        color: sel ? palette.accentSoft : palette.faintFg.withOpacity(0.10),
        borderRadius: radius,
        border: Border.all(color: borderColor, width: 1.5),
        boxShadow: sel
            ? [
                BoxShadow(
                  color: palette.accent.withOpacity(0.18),
                  spreadRadius: 3,
                ),
              ]
            : const [],
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: radius,
          onTap: widget.onTap,
          onHover: (v) => setState(() => _hover = v),
          child: Stack(
            children: [
              Positioned.fill(
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '${m.index + 1}',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            height: 1.1,
                            color: fg,
                          ),
                        ),
                        if (caption != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Text(
                              caption,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontFamily: HudTokens.monoFamily,
                                fontSize: 9.5,
                                height: 1.1,
                                color: fg.withOpacity(0.75),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              if (m.primary && primaryLabel != null)
                Positioned(
                  top: 3,
                  left: 4,
                  child: Opacity(
                    opacity: 0.8,
                    child: Text(
                      primaryLabel,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontSize: 8.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.3,
                        height: 1.0,
                        color: fg,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (caption != null) {
      tile = Tooltip(message: caption, child: tile);
    }
    return tile;
  }
}

class _HudDotGridPainter extends CustomPainter {
  final Color color;
  static const double _step = 14;

  const _HudDotGridPainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = color;
    for (var y = _step / 2; y < size.height; y += _step) {
      for (var x = _step / 2; x < size.width; x += _step) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _HudDotGridPainter oldDelegate) =>
      oldDelegate.color != color;
}

/// Compact toolbar version of [HudMonitorTopology].
class HudMiniMonitorTopology extends StatefulWidget {
  final List<HudMonitorRect> monitors;
  final Set<int> selected;
  final ValueChanged<int>? onSelect;
  final Size size;
  final String? tooltip;

  const HudMiniMonitorTopology({
    Key? key,
    required this.monitors,
    required this.selected,
    this.onSelect,
    this.size = const Size(48, 20),
    this.tooltip,
  }) : super(key: key);

  @override
  State<HudMiniMonitorTopology> createState() => _HudMiniMonitorTopologyState();
}

class _HudMiniMonitorTopologyState extends State<HudMiniMonitorTopology> {
  int? _hover;

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final rects = _hudLayoutMonitors(
      widget.monitors,
      widget.size,
      padding: 1,
      gap: 3,
      minSize: const Size(6, 4),
    );
    Widget body = SizedBox.fromSize(
      size: widget.size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < widget.monitors.length; i++)
            Positioned.fromRect(
              rect: rects[i],
              child: _miniTile(palette, widget.monitors[i].index),
            ),
        ],
      ),
    );
    final tooltip = widget.tooltip;
    if (tooltip != null) body = Tooltip(message: tooltip, child: body);
    return body;
  }

  Widget _miniTile(HudSurfacePalette palette, int index) {
    final sel = widget.selected.contains(index);
    final hover = _hover == index;
    final onSelect = widget.onSelect;
    return MouseRegion(
      cursor: onSelect != null ? SystemMouseCursors.click : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = index),
      onExit: (_) {
        if (_hover == index) setState(() => _hover = null);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onSelect == null ? null : () => onSelect(index),
        child: AnimatedContainer(
          duration: HudTokens.fast,
          decoration: BoxDecoration(
            color: sel
                ? palette.accentSoft
                : (hover ? palette.hoverFill : Colors.transparent),
            borderRadius: BorderRadius.circular(3),
            border: Border.all(
              width: 1.5,
              color: sel
                  ? palette.accent
                  : (hover ? palette.fg : palette.faintFg),
            ),
          ),
        ),
      ),
    );
  }
}

enum HudFlowDirection { remoteToLocal, localToRemote, both }

/// One data channel row of [HudChannelTunnel].
class HudChannelLane {
  final IconData icon;
  final String title;
  final String? meta;
  final HudFlowDirection direction;
  final bool active;
  final bool enabled;
  final VoidCallback? onTap;
  final Widget? trailing;
  final Widget? footer;

  const HudChannelLane({
    required this.icon,
    required this.title,
    this.meta,
    required this.direction,
    required this.active,
    this.enabled = true,
    this.onTap,
    this.trailing,
    this.footer,
  });
}

/// Local (left) <-> Remote (right) channel map with one animated flow line per
/// lane.
class HudChannelTunnel extends StatefulWidget {
  final String localTitle;
  final String? localSubtitle;
  final IconData localIcon;
  final String remoteTitle;
  final String? remoteSubtitle;
  final IconData remoteIcon;
  final List<HudChannelLane> lanes;

  const HudChannelTunnel({
    Key? key,
    required this.localTitle,
    this.localSubtitle,
    this.localIcon = Icons.laptop_outlined,
    required this.remoteTitle,
    this.remoteSubtitle,
    this.remoteIcon = Icons.desktop_windows_outlined,
    required this.lanes,
  }) : super(key: key);

  @override
  State<HudChannelTunnel> createState() => _HudChannelTunnelState();
}

class _HudChannelTunnelState extends State<HudChannelTunnel>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool get _anyActive => widget.lanes.any((l) => l.active && l.enabled);

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(covariant HudChannelTunnel oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  void _sync() {
    if (_anyActive) {
      if (!_controller.isAnimating) _controller.repeat();
    } else if (_controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
          child: Row(
            children: [
              Expanded(
                child: _end(
                  palette,
                  icon: widget.localIcon,
                  iconColor: palette.fg,
                  title: widget.localTitle,
                  subtitle: widget.localSubtitle,
                  alignEnd: false,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: _end(
                  palette,
                  icon: widget.remoteIcon,
                  iconColor: palette.remoteFg,
                  title: widget.remoteTitle,
                  subtitle: widget.remoteSubtitle,
                  alignEnd: true,
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < widget.lanes.length; i++) ...[
                if (i > 0) const SizedBox(height: 4),
                _lane(palette, widget.lanes[i]),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _end(
    HudSurfacePalette palette, {
    required IconData icon,
    required Color iconColor,
    required String title,
    required String? subtitle,
    required bool alignEnd,
  }) {
    final box = Container(
      width: 34,
      height: 34,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: palette.hoverFill,
        borderRadius: BorderRadius.circular(HudTokens.radiusMd),
      ),
      child: Icon(icon, size: 18, color: iconColor),
    );
    final text = Flexible(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment:
            alignEnd ? CrossAxisAlignment.end : CrossAxisAlignment.start,
        children: [
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: alignEnd ? TextAlign.right : TextAlign.left,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.25,
              color: palette.fg,
            ),
          ),
          if (subtitle != null)
            Text(
              subtitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: alignEnd ? TextAlign.right : TextAlign.left,
              style: TextStyle(
                fontFamily: HudTokens.monoFamily,
                fontSize: 10.5,
                height: 1.25,
                color: palette.faintFg,
              ),
            ),
        ],
      ),
    );
    return Row(
      mainAxisAlignment:
          alignEnd ? MainAxisAlignment.end : MainAxisAlignment.start,
      children: alignEnd
          ? [text, const SizedBox(width: 8), box]
          : [box, const SizedBox(width: 8), text],
    );
  }

  Widget _lane(HudSurfacePalette palette, HudChannelLane lane) {
    final on = lane.active;
    final meta = lane.meta;
    final trailing = lane.trailing;
    final footer = lane.footer;
    final line = SizedBox(
      height: 8,
      child: CustomPaint(
        painter: HudFlowLinePainter(
          direction: lane.direction,
          active: on,
          color: on ? palette.channelFg : palette.faintFg,
          progress: on && lane.enabled ? _controller : null,
        ),
      ),
    );
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? palette.channelFg.withOpacity(0.14) : palette.hoverFill,
            borderRadius: BorderRadius.circular(HudTokens.radiusSm),
          ),
          child: Icon(
            lane.icon,
            size: 15,
            color: on ? palette.channelFg : palette.faintFg,
          ),
        ),
        const SizedBox(width: 11),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      lane.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12.5, color: palette.fg),
                    ),
                  ),
                  if (meta != null) ...[
                    const SizedBox(width: 8),
                    Text(
                      meta,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(fontSize: 11, color: palette.faintFg),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),
              line,
            ],
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 11),
          trailing,
        ],
      ],
    );
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        IgnorePointer(
          ignoring: !lane.enabled,
          child: Opacity(opacity: lane.enabled ? 1 : 0.42, child: content),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.only(left: 39, top: 6),
            child: footer,
          ),
      ],
    );
    final radius = BorderRadius.circular(HudTokens.radiusMd);
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: radius,
        onTap: lane.enabled ? lane.onTap : null,
        hoverColor: palette.hoverFill,
        child: Padding(padding: const EdgeInsets.all(8), child: body),
      ),
    );
  }
}

/// Dashed flow line between the local (left) and remote (right) ends.
///
/// Active: dashes 6 on / 6 off moving toward the receiving end. Inactive:
/// static 3 on / 5 off dots at 60% opacity. Arrowheads mark receiving end(s).
class HudFlowLinePainter extends CustomPainter {
  final HudFlowDirection direction;
  final bool active;
  final Color color;
  final Animation<double>? progress;

  static const double _arrowLen = 6;
  static const double _arrowHalf = 4;
  static const double _inset = 6;
  static const double _travel = 24;

  HudFlowLinePainter({
    required this.direction,
    required this.active,
    required this.color,
    this.progress,
  }) : super(repaint: progress);

  @override
  void paint(Canvas canvas, Size size) {
    final left = _inset;
    final right = size.width - _inset;
    if (right <= left) return;
    final cy = size.height / 2;
    final phase = (progress?.value ?? 0) * _travel;

    if (active) {
      final paint = Paint()..color = color;
      if (direction == HudFlowDirection.both) {
        _dashes(canvas, paint, left, right, cy - 1.75, 1.5, 6, 6, phase);
        _dashes(canvas, paint, left, right, cy + 1.75, 1.5, 6, 6, -phase);
      } else {
        final sign = direction == HudFlowDirection.localToRemote ? 1.0 : -1.0;
        _dashes(canvas, paint, left, right, cy, 2, 6, 6, sign * phase);
      }
    } else {
      final paint = Paint()..color = color.withOpacity(0.6);
      _dashes(canvas, paint, left, right, cy, 2, 3, 5, 0);
    }

    final capPaint = Paint()
      ..color = active ? color : color.withOpacity(0.3);
    final toLocal = direction != HudFlowDirection.localToRemote;
    final toRemote = direction != HudFlowDirection.remoteToLocal;
    if (toLocal) {
      canvas.drawPath(
        Path()
          ..moveTo(0, cy)
          ..lineTo(_arrowLen, cy - _arrowHalf)
          ..lineTo(_arrowLen, cy + _arrowHalf)
          ..close(),
        capPaint,
      );
    }
    if (toRemote) {
      canvas.drawPath(
        Path()
          ..moveTo(size.width, cy)
          ..lineTo(size.width - _arrowLen, cy - _arrowHalf)
          ..lineTo(size.width - _arrowLen, cy + _arrowHalf)
          ..close(),
        capPaint,
      );
    }
  }

  void _dashes(
    Canvas canvas,
    Paint paint,
    double left,
    double right,
    double cy,
    double thickness,
    double on,
    double off,
    double shift,
  ) {
    final period = on + off;
    final offset = shift % period;
    final radius = Radius.circular(thickness / 2);
    for (var x = left + offset - period; x < right; x += period) {
      final a = math.max(left, x);
      final b = math.min(right, x + on);
      if (b <= a) continue;
      canvas.drawRRect(
        RRect.fromLTRBR(a, cy - thickness / 2, b, cy + thickness / 2, radius),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant HudFlowLinePainter oldDelegate) =>
      oldDelegate.direction != direction ||
      oldDelegate.active != active ||
      oldDelegate.color != color ||
      oldDelegate.progress != progress;
}
