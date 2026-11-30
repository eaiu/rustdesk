import 'dart:math' as math;

/// Converged, mutually exclusive visibility states for the session HUD surface.
///
/// Replaces the legacy combination of 3 independent booleans (`pin`, `collapse`,
/// `hide`) which allowed contradictory states such as `pin && collapse` or
/// `pin && hide`.
enum HudVisibilityState {
  /// Expanded and pinned; auto-collapse timer is suspended.
  expandedPinned,

  /// Expanded temporarily; collapses to [collapsedPill] after cursor inactivity
  /// over the remote canvas when no Tier 2 popover or palette is open.
  expandedTransient,

  /// Minimal edge-docked pill showing drag/expand controls and always-visible
  /// active status badges.
  collapsedPill,

  /// Minimal hidden state (compatible with `kOptionHideToolbar`), leaving only
  /// a thin edge escape strip so the user can never be stranded.
  zenHidden,
}

/// Dock edge for desktop HUD positioning.
enum HudDockEdge { top, right, bottom, left }

HudDockEdge parseHudDockEdge(String? raw) {
  switch (raw) {
    case 'right':
      return HudDockEdge.right;
    case 'bottom':
      return HudDockEdge.bottom;
    case 'left':
      return HudDockEdge.left;
    default:
      return HudDockEdge.top;
  }
}

String hudDockEdgeToString(HudDockEdge edge) {
  switch (edge) {
    case HudDockEdge.top:
      return 'top';
    case HudDockEdge.right:
      return 'right';
    case HudDockEdge.bottom:
      return 'bottom';
    case HudDockEdge.left:
      return 'left';
  }
}

bool isHorizontalHudEdge(HudDockEdge edge) =>
    edge == HudDockEdge.top || edge == HudDockEdge.bottom;

/// Pure state transitions for [HudVisibilityState].
class HudVisibilityMachine {
  const HudVisibilityMachine._();

  static HudVisibilityState fromLegacyFlags({
    required bool pin,
    required bool collapse,
    required bool hide,
  }) {
    if (hide) return HudVisibilityState.zenHidden;
    if (collapse) return HudVisibilityState.collapsedPill;
    return pin
        ? HudVisibilityState.expandedPinned
        : HudVisibilityState.expandedTransient;
  }

  static HudVisibilityState togglePin(HudVisibilityState current) {
    switch (current) {
      case HudVisibilityState.expandedPinned:
        return HudVisibilityState.expandedTransient;
      case HudVisibilityState.expandedTransient:
      case HudVisibilityState.collapsedPill:
      case HudVisibilityState.zenHidden:
        return HudVisibilityState.expandedPinned;
    }
  }

  static HudVisibilityState setPin(HudVisibilityState current, bool pin) {
    if (pin) return HudVisibilityState.expandedPinned;
    if (current == HudVisibilityState.expandedPinned) {
      return HudVisibilityState.expandedTransient;
    }
    return current;
  }

  static HudVisibilityState toggleCollapse(
    HudVisibilityState current, {
    required bool preferPinnedOnExpand,
  }) {
    if (current == HudVisibilityState.collapsedPill ||
        current == HudVisibilityState.zenHidden) {
      return preferPinnedOnExpand
          ? HudVisibilityState.expandedPinned
          : HudVisibilityState.expandedTransient;
    }
    return HudVisibilityState.collapsedPill;
  }

  static HudVisibilityState toggleHide(
    HudVisibilityState current, {
    required bool preferCollapsedOnReveal,
    required bool preferPinnedOnExpand,
  }) {
    if (current == HudVisibilityState.zenHidden) {
      if (preferCollapsedOnReveal) return HudVisibilityState.collapsedPill;
      return preferPinnedOnExpand
          ? HudVisibilityState.expandedPinned
          : HudVisibilityState.expandedTransient;
    }
    return HudVisibilityState.zenHidden;
  }

  static HudVisibilityState onAutoCollapseTimeout(
    HudVisibilityState current, {
    required bool hasOpenSurface,
    required bool isDragging,
    required bool cursorOverCanvas,
  }) {
    if (current != HudVisibilityState.expandedTransient) return current;
    if (hasOpenSurface || isDragging || !cursorOverCanvas) return current;
    return HudVisibilityState.collapsedPill;
  }
}

/// Fitts's Law corner-exclusion clamping along a docked edge.
///
/// Keeps the HUD away from window traffic lights, close buttons, scrollbars,
/// and OS hot corners by reserving [cornerMarginPx] (capped at 10% of the
/// parent axis for narrow windows) at both ends of the docked edge.
double clampHudFractionWithCornerExclusion({
  required double fraction,
  required double parentExtent,
  required double hudExtent,
  double minBound = 0.0,
  double maxBound = 1.0,
  double cornerMarginPx = 64.0,
}) {
  final clampedBoundsMin = minBound.clamp(0.0, 1.0);
  final clampedBoundsMax = maxBound.clamp(clampedBoundsMin, 1.0);
  final travel = parentExtent - hudExtent;
  if (travel <= 0 || !parentExtent.isFinite || !hudExtent.isFinite) {
    return 0.5.clamp(clampedBoundsMin, clampedBoundsMax);
  }
  final effectiveMargin = math.min(cornerMarginPx, parentExtent * 0.10);
  final marginFrac = (effectiveMargin / travel).clamp(0.0, 0.45);
  final safeMin = math.max(clampedBoundsMin, marginFrac);
  final safeMax = math.min(clampedBoundsMax, 1.0 - marginFrac);
  if (safeMin >= safeMax) {
    return 0.5.clamp(clampedBoundsMin, clampedBoundsMax);
  }
  return fraction.clamp(safeMin, safeMax);
}

/// Item descriptor for Priority+ dynamic overflow partitioning.
class PriorityHudItem<T> {
  final T item;

  /// Lower numeric value means higher priority (P0 = 0, P1 = 1, ...).
  final int priority;

  /// Extent (width for horizontal bars, height for vertical bars) in logical px.
  final double extent;

  /// Original visual ordering index so surviving items keep stable spatial positions.
  final int order;

  const PriorityHudItem({
    required this.item,
    required this.priority,
    required this.extent,
    required this.order,
  });
}

class PriorityOverflowResult<T> {
  final List<T> visible;
  final List<T> overflow;

  const PriorityOverflowResult({
    required this.visible,
    required this.overflow,
  });
}

/// Partitions [items] into [visible] and [overflow] using Priority+ semantics
/// (replacing silent horizontal scrolling).
///
/// Items are admitted by ascending [PriorityHudItem.priority], then restored to
/// their original [PriorityHudItem.order] so spatial memory is preserved as the
/// viewport resizes. When at least one item overflows, [overflowTriggerExtent]
/// is reserved for the overflow button itself.
PriorityOverflowResult<T> computePriorityOverflow<T>({
  required List<PriorityHudItem<T>> items,
  required double availableExtent,
  required double overflowTriggerExtent,
  double gap = 4.0,
}) {
  if (items.isEmpty) {
    return const PriorityOverflowResult(visible: [], overflow: []);
  }

  double totalExtent(List<PriorityHudItem<T>> list) {
    if (list.isEmpty) return 0;
    double sum = 0;
    for (final entry in list) {
      sum += entry.extent;
    }
    return sum + gap * (list.length - 1);
  }

  // Fast path: everything fits without an overflow button.
  if (totalExtent(items) <= availableExtent) {
    final ordered = [...items]..sort((a, b) => a.order.compareTo(b.order));
    return PriorityOverflowResult(
      visible: ordered.map((e) => e.item).toList(growable: false),
      overflow: const [],
    );
  }

  // Reserve room for the overflow button + one gap if any visible items fit.
  final ranked = [...items]..sort((a, b) {
      final p = a.priority.compareTo(b.priority);
      return p != 0 ? p : a.order.compareTo(b.order);
    });

  final admitted = <PriorityHudItem<T>>[];
  final spilled = <PriorityHudItem<T>>[];
  double used = 0;

  for (final candidate in ranked) {
    final nextUsed =
        used + (admitted.isEmpty ? 0 : gap) + candidate.extent;
    final neededWithOverflow = nextUsed + gap + overflowTriggerExtent;
    if (neededWithOverflow <= availableExtent) {
      admitted.add(candidate);
      used = nextUsed;
    } else {
      spilled.add(candidate);
    }
  }

  admitted.sort((a, b) => a.order.compareTo(b.order));
  spilled.sort((a, b) => a.order.compareTo(b.order));

  return PriorityOverflowResult(
    visible: admitted.map((e) => e.item).toList(growable: false),
    overflow: spilled.map((e) => e.item).toList(growable: false),
  );
}
