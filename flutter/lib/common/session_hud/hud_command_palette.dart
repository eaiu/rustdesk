import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';

import '../../common.dart';
import '../widgets/keyboard_shortcuts/display.dart';
import 'capability_store.dart';
import 'command_registry.dart';
import 'hud_tokens.dart';

const double _kSearchRowHeight = 54;
const double _kFooterHeight = 38;
const double _kHeaderHeight = 28;
const double _kRowHeight = 44;
const double _kListPadding = 6;

/// One line of the palette list: either a section header or a command row.
class _PaletteEntry {
  final String? headerTitle;
  final IconData? headerIcon;
  final CommandSearchMatch? match;

  const _PaletteEntry.header(String title, IconData icon)
      : headerTitle = title,
        headerIcon = icon,
        match = null;

  const _PaletteEntry.row(CommandSearchMatch this.match)
      : headerTitle = null,
        headerIcon = null;

  bool get isHeader => match == null;
  double get height => isHeader ? _kHeaderHeight : _kRowHeight;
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
  final ScrollController _scrollController = ScrollController();
  int _selectedRow = 0;

  // Entries from the latest build, so key handlers act on what is on screen.
  List<_PaletteEntry> _entries = const [];
  List<CommandSearchMatch> _rows = const [];

  @override
  void dispose() {
    _queryController.dispose();
    _inputFocusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  String get _firstToken => _queryController.text.trim().split(' ').first;

  List<_PaletteEntry> _buildEntries(
    SessionCapabilitySnapshot snap,
    List<String> recentIds,
  ) {
    final query = _queryController.text.trim();
    if (query.isNotEmpty) {
      return [
        for (final m in SessionCommandRegistry.search(query, snap))
          _PaletteEntry.row(m),
      ];
    }

    CommandSearchMatch? visible(SessionCommandDescriptor d) {
      final availability = d.evaluate(snap);
      if (availability is CommandHidden) return null;
      return CommandSearchMatch(
        descriptor: d,
        availability: availability,
        valueSummary: d.valueSummary?.call(snap),
      );
    }

    final entries = <_PaletteEntry>[];
    final recent = <CommandSearchMatch>[];
    for (final id in recentIds) {
      final d = SessionCommandRegistry.byId(id);
      final m = d == null ? null : visible(d);
      if (m != null) recent.add(m);
    }
    if (recent.isNotEmpty) {
      entries.add(
        _PaletteEntry.header(translate('Recently used'), Icons.history),
      );
      entries.addAll(recent.map(_PaletteEntry.row));
    }

    final byDomain = <CommandDomain, List<CommandSearchMatch>>{};
    for (final d in SessionCommandRegistry.descriptors) {
      final m = visible(d);
      if (m != null) byDomain.putIfAbsent(d.domain, () => []).add(m);
    }
    byDomain.forEach((domain, matches) {
      entries.add(_PaletteEntry.header(
        translate(SessionCommandRegistry.domainTitleKey(domain)),
        SessionCommandRegistry.domainIcon(domain),
      ));
      entries.addAll(matches.map(_PaletteEntry.row));
    });
    return entries;
  }

  void _onQueryChanged(String _) {
    setState(() => _selectedRow = 0);
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
  }

  void _moveSelection(int delta) {
    if (_rows.isEmpty) return;
    setState(() {
      _selectedRow = (_selectedRow + delta + _rows.length) % _rows.length;
    });
    _ensureSelectedVisible();
  }

  void _ensureSelectedVisible() {
    if (!_scrollController.hasClients) return;
    var top = _kListPadding;
    var row = -1;
    for (final e in _entries) {
      if (!e.isHeader) {
        row++;
        if (row == _selectedRow) break;
      }
      top += e.height;
    }
    final position = _scrollController.position;
    final bottom = top + _kRowHeight;
    double? target;
    if (_selectedRow == 0) {
      target = 0;
    } else if (top < position.pixels) {
      target = top - _kListPadding;
    } else if (bottom > position.pixels + position.viewportDimension) {
      target = bottom + _kListPadding - position.viewportDimension;
    }
    if (target != null) {
      _scrollController.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  void _runSelected() {
    if (_rows.isEmpty) return;
    _run(_rows[math.min(_selectedRow, _rows.length - 1)]);
  }

  void _run(CommandSearchMatch match) {
    final availability = match.availability;
    final w = widget;
    if (availability is CommandAvailable) {
      w.onClose();
      unawaited(SessionCommandRegistry.execute(
        match.descriptor.id,
        w.contextFactory(dismissAfter: true),
      ));
    } else if (availability is CommandDisabled) {
      final fixId = availability.quickFixCommandId;
      if (fixId == null) return;
      unawaited(SessionCommandRegistry.execute(
        fixId,
        w.contextFactory(dismissAfter: false),
      ));
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape) {
      if (event is KeyDownEvent) widget.onClose();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _runSelected();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final palette = HudSurfacePalette.of(context);
    final media = MediaQuery.of(context);
    return Focus(
      onKeyEvent: _onKeyEvent,
      child: Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: ColoredBox(color: palette.scrim),
            ),
          ),
          Positioned.fill(
            child: LayoutBuilder(builder: (context, constraints) {
              final height = constraints.maxHeight;
              final top = height * 0.12;
              final usable = height - media.viewInsets.bottom - top - 12;
              final maxCardHeight = math.max(
                _kSearchRowHeight + _kFooterHeight + 2,
                math.min(height * 0.66, usable),
              );
              return Padding(
                padding: EdgeInsets.only(top: top, left: 12, right: 12),
                child: Align(
                  alignment: Alignment.topCenter,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: 620,
                      maxHeight: maxCardHeight,
                    ),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0, end: 1),
                      duration: HudTokens.med,
                      curve: HudTokens.easeOut,
                      builder: (context, t, child) => Opacity(
                        opacity: t,
                        child: Transform.translate(
                          offset: Offset(0, (1 - t) * -8),
                          child: child,
                        ),
                      ),
                      child: _buildCard(context, palette),
                    ),
                  ),
                ),
              );
            }),
          ),
        ],
      ),
    );
  }

  Widget _buildCard(BuildContext context, HudSurfacePalette palette) {
    return HudGlassSurface(
      level: HudSurfaceLevel.solid,
      borderRadius: const BorderRadius.all(Radius.circular(HudTokens.radiusXl)),
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildSearchRow(palette),
            Divider(height: 1, thickness: 1, color: palette.border),
            Flexible(child: Obx(() => _buildList(palette))),
            Divider(height: 1, thickness: 1, color: palette.border),
            _buildFooter(palette),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchRow(HudSurfacePalette palette) {
    return SizedBox(
      height: _kSearchRowHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(
          children: [
            Icon(Icons.search, size: 18, color: palette.faintFg),
            const SizedBox(width: 10),
            Expanded(
              child: TextField(
                controller: _queryController,
                focusNode: _inputFocusNode,
                autofocus: true,
                onChanged: _onQueryChanged,
                cursorColor: palette.accent,
                style: TextStyle(color: palette.fg, fontSize: 15),
                decoration: InputDecoration(
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  filled: false,
                  contentPadding: EdgeInsets.zero,
                  hintText: translate('Search commands'),
                  hintStyle: TextStyle(color: palette.faintFg, fontSize: 15),
                ),
              ),
            ),
            const SizedBox(width: 10),
            _Keycap(label: 'Esc', palette: palette),
          ],
        ),
      ),
    );
  }

  Widget _buildList(HudSurfacePalette palette) {
    final snap = widget.store.snapshot.value;
    final recentIds = widget.store.recentCommandIds.toList();
    final entries = _buildEntries(snap, recentIds);
    final rows = [
      for (final e in entries)
        if (e.match != null) e.match!,
    ];
    _entries = entries;
    _rows = rows;
    if (_selectedRow >= rows.length) {
      _selectedRow = rows.isEmpty ? 0 : rows.length - 1;
    }

    if (rows.isEmpty) return _buildEmpty(palette);

    final query = _queryController.text.trim().isNotEmpty;
    final token = _firstToken;
    final rowIndexOf = <int>[];
    var n = 0;
    for (final e in entries) {
      rowIndexOf.add(e.isHeader ? -1 : n++);
    }

    return ListView.builder(
      controller: _scrollController,
      shrinkWrap: true,
      padding: const EdgeInsets.all(_kListPadding),
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final e = entries[i];
        if (e.isHeader) return _buildHeader(e, palette);
        final rowIndex = rowIndexOf[i];
        return _PaletteRow(
          match: e.match!,
          selected: rowIndex == _selectedRow,
          highlight: token,
          showDomain: query,
          palette: palette,
          onHover: () {
            if (_selectedRow != rowIndex) {
              setState(() => _selectedRow = rowIndex);
            }
          },
          onTap: () {
            setState(() => _selectedRow = rowIndex);
            _run(e.match!);
          },
        );
      },
    );
  }

  Widget _buildHeader(_PaletteEntry e, HudSurfacePalette palette) {
    return SizedBox(
      height: _kHeaderHeight,
      child: Padding(
        padding: const EdgeInsets.only(left: 10, right: 10, top: 8),
        child: Row(
          children: [
            Icon(e.headerIcon, size: 12, color: palette.faintFg),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                e.headerTitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.faintFg,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildEmpty(HudSurfacePalette palette) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.search_off, size: 22, color: palette.faintFg),
          const SizedBox(height: 8),
          Text(
            translate('No matching commands'),
            textAlign: TextAlign.center,
            style: TextStyle(color: palette.faintFg, fontSize: 12.5),
          ),
        ],
      ),
    );
  }

  Widget _buildFooter(HudSurfacePalette palette) {
    final style = TextStyle(color: palette.faintFg, fontSize: 11.5);
    Widget hint(List<String> keys, String labelKey) => Padding(
          padding: const EdgeInsets.only(right: 14),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final k in keys) ...[
                _Keycap(label: k, palette: palette),
                const SizedBox(width: 3),
              ],
              const SizedBox(width: 2),
              Text(translate(labelKey), style: style),
            ],
          ),
        );
    return SizedBox(
      height: _kFooterHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Row(
          children: [
            hint(const ['\u2191', '\u2193'], 'Select'),
            hint(const ['\u21B5'], 'Run'),
            hint(const ['Esc'], 'Close'),
            Expanded(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  Icon(Icons.info_outline, size: 12, color: palette.faintFg),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      translate('No global hotkey bound'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _PaletteRow extends StatelessWidget {
  final CommandSearchMatch match;
  final bool selected;
  final String highlight;
  final bool showDomain;
  final HudSurfacePalette palette;
  final VoidCallback onHover;
  final VoidCallback onTap;

  const _PaletteRow({
    required this.match,
    required this.selected,
    required this.highlight,
    required this.showDomain,
    required this.palette,
    required this.onHover,
    required this.onTap,
  });

  List<TextSpan> _highlighted(String text, TextStyle base) {
    if (highlight.isEmpty) return [TextSpan(text: text)];
    final i = text.toLowerCase().indexOf(highlight.toLowerCase());
    if (i < 0) return [TextSpan(text: text)];
    final end = i + highlight.length;
    return [
      if (i > 0) TextSpan(text: text.substring(0, i)),
      TextSpan(
        text: text.substring(i, end),
        style: base.copyWith(
          color: palette.accent,
          fontWeight: FontWeight.w700,
        ),
      ),
      if (end < text.length) TextSpan(text: text.substring(end)),
    ];
  }

  Widget _chip(String text, Color fg, Color bg) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(HudTokens.radiusXs),
        ),
        child: Text(
          text,
          maxLines: 1,
          style: TextStyle(
            color: fg,
            fontSize: 11,
            fontWeight: FontWeight.w600,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final d = match.descriptor;
    final availability = match.availability;
    final disabled = availability is CommandDisabled;
    final danger = d.risk == CommandRisk.danger;
    final label = translate(d.labelKey);
    final showRawKey = label != d.labelKey;
    final actionId = d.shortcutActionId;
    final shortcut =
        actionId != null ? ShortcutDisplay.formatFor(actionId) : null;
    final value = match.valueSummary;

    final labelStyle = TextStyle(
      color: palette.fg,
      fontSize: 13,
      fontWeight: FontWeight.w500,
    );
    final rawStyle = TextStyle(color: palette.faintFg, fontSize: 11.5);

    String? reason;
    if (availability is CommandDisabled) {
      reason = translate(availability.reasonKey);
      if (availability.detailSuffix != null) {
        reason = '$reason (${availability.detailSuffix})';
      }
      final fixId = availability.quickFixCommandId;
      if (fixId != null) {
        reason =
            '$reason \u00B7 \u21B5 ${translate(SessionCommandRegistry.quickFixLabelKey(fixId))}';
      }
    }

    final iconFg = danger
        ? palette.dangerFg
        : selected
            ? palette.accent
            : palette.mutedFg;
    final iconBg = danger
        ? palette.dangerBg
        : selected
            ? palette.glassStrong
            : palette.hoverFill;

    Widget dim(Widget child) =>
        disabled ? Opacity(opacity: 0.45, child: child) : child;

    final trailing = <Widget>[
      HudBoundaryTag(boundary: d.boundary, dense: true),
      if (value != null)
        value == 'OFF'
            ? _chip(value, palette.faintFg, palette.hoverFill)
            : _chip(value, palette.accent, palette.accentSoft),
      if (danger)
        _chip(translate('Requires confirmation'), palette.dangerFg,
            palette.dangerBg),
      if (shortcut != null)
        Text(
          shortcut,
          maxLines: 1,
          style: TextStyle(
            color: palette.mutedFg,
            fontSize: 10.5,
            fontFamily: HudTokens.monoFamily,
          ),
        ),
      if (showDomain)
        Text(
          translate(SessionCommandRegistry.domainTitleKey(d.domain)),
          maxLines: 1,
          style: TextStyle(color: palette.faintFg, fontSize: 11),
        ),
    ];

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onHover: (_) => onHover(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: HudTokens.fast,
          height: _kRowHeight,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: selected ? palette.accentSoft : Colors.transparent,
            borderRadius: BorderRadius.circular(HudTokens.radiusMd),
          ),
          child: Row(
            children: [
              dim(Container(
                width: 28,
                height: 28,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(HudTokens.radiusSm),
                ),
                child: Icon(d.icon, size: 15, color: iconFg),
              )),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    dim(Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Flexible(
                          child: Text.rich(
                            TextSpan(
                              style: labelStyle,
                              children: _highlighted(label, labelStyle),
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (showRawKey) ...[
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text.rich(
                              TextSpan(
                                style: rawStyle,
                                children: _highlighted(d.labelKey, rawStyle),
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ],
                    )),
                    if (reason != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          reason,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.warningFg,
                            fontSize: 11,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              for (final w in trailing) ...[
                const SizedBox(width: 8),
                w,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _Keycap extends StatelessWidget {
  final String label;
  final HudSurfacePalette palette;

  const _Keycap({required this.label, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 20),
      height: 19,
      padding: const EdgeInsets.symmetric(horizontal: 5),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: palette.hoverFill,
        borderRadius: BorderRadius.circular(5),
        border: Border(
          top: BorderSide(color: palette.border),
          left: BorderSide(color: palette.border),
          right: BorderSide(color: palette.border),
          bottom: BorderSide(color: palette.border, width: 2),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: palette.mutedFg,
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          fontFamily: HudTokens.monoFamily,
          height: 1.1,
        ),
      ),
    );
  }
}
