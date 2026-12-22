import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../column_layout/column_layout_manager.dart';
import '../models/app_grid_style.dart';
import 'app_grid_empty_rows.dart';

/// Placeholder rows for `AppGridLoadingMode.skeleton`: the stripes and grid
/// lines of real rows, with a bar in every cell that pulses row after row.
///
/// All bars are painted by one [CustomPainter] on one ticker, so the cost does
/// not grow with a widget per cell. The bars hold still when the platform asks
/// for reduced motion.
class AppGridSkeletonRows extends StatefulWidget {
  final ComputedGridLayout layout;
  final AppGridStyle style;
  final double rowHeight;

  /// Horizontal scroll offset of the center (unpinned) pane.
  final double horizontalOffset;

  /// Bar color at full strength. Defaults to a tint of the surface's text color.
  final Color? barColor;

  const AppGridSkeletonRows({
    super.key,
    required this.layout,
    required this.style,
    required this.rowHeight,
    this.horizontalOffset = 0,
    this.barColor,
  });

  @override
  State<AppGridSkeletonRows> createState() => _AppGridSkeletonRowsState();
}

class _AppGridSkeletonRowsState extends State<AppGridSkeletonRows>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _pulse
        ..stop()
        ..value = 0;
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.maybeDisableAnimationsOf(context) ?? false;

    return Semantics(
      label: 'Loading',
      child: Stack(
        fit: StackFit.expand,
        children: [
          AppGridEmptyRows(
            layout: widget.layout,
            style: widget.style,
            rowHeight: widget.rowHeight,
            horizontalOffset: widget.horizontalOffset,
          ),
          RepaintBoundary(
            child: ClipRect(
              child: CustomPaint(
                key: const ValueKey('app_grid_skeleton_bars'),
                painter: _SkeletonBarsPainter(
                  pulse: _pulse,
                  still: still,
                  layout: widget.layout,
                  lineHeight: widget.style.rowHeight,
                  rowHeight: widget.rowHeight,
                  horizontalOffset: widget.horizontalOffset,
                  color: widget.barColor ??
                      Theme.of(context).colorScheme.onSurface.withAlpha(36),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SkeletonBarsPainter extends CustomPainter {
  /// How far each row runs behind the one above it, as a part of one pulse.
  static const double _rowDelay = 120 / 1400;
  static const double _minStrength = 0.4;
  static const double _cellPadding = 8;
  static const double _maxBarWidth = 120;

  final Animation<double> pulse;
  final bool still;
  final ComputedGridLayout layout;

  /// Height of one line of values; a compact row holds two.
  final double lineHeight;
  final double rowHeight;
  final double horizontalOffset;
  final Color color;

  _SkeletonBarsPainter({
    required this.pulse,
    required this.still,
    required this.layout,
    required this.lineHeight,
    required this.rowHeight,
    required this.horizontalOffset,
    required this.color,
  }) : super(repaint: pulse);

  @override
  void paint(Canvas canvas, Size size) {
    if (rowHeight <= 0 || lineHeight <= 0) return;

    final leftWidth = layout.leftPane.totalWidth;
    final rightStart = size.width - layout.rightPane.totalWidth;

    _paintPane(canvas, size, layout.leftPane, 0, 0);
    if (rightStart > leftWidth) {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(leftWidth, 0, rightStart, size.height));
      _paintPane(
        canvas,
        size,
        layout.centerPane,
        leftWidth - horizontalOffset,
        layout.leftPane.groups.length,
      );
      canvas.restore();
    }
    _paintPane(
      canvas,
      size,
      layout.rightPane,
      rightStart,
      layout.leftPane.groups.length + layout.centerPane.groups.length,
    );
  }

  void _paintPane(
    Canvas canvas,
    Size size,
    ComputedPaneLayout pane,
    double start,
    int firstColumn,
  ) {
    final rowCount = (size.height / rowHeight).ceil();
    final barHeight = (lineHeight * 0.36).clamp(4.0, 12.0);
    final paint = Paint();
    final faded = color.withAlpha(0);

    var x = start;
    for (final (i, group) in pane.groups.indexed) {
      final width = pane.widths[group.topColumn.id] ?? group.initialWidth;
      final left = x;
      x += width;
      if (x <= 0 || left >= size.width) continue;

      final available = width - _cellPadding * 2;
      if (available <= 0) continue;
      final alignX = group.topColumn.cellAlignment.x;

      for (var row = 0; row < rowCount; row++) {
        paint.color = Color.lerp(faded, color, _strength(row))!;
        final lines = (rowHeight / lineHeight).round();
        for (var line = 0; line < lines; line++) {
          final barWidth = math.min(
            _maxBarWidth,
            available * _widthFactor(row * lines + line, firstColumn + i, alignX),
          );
          final barLeft =
              left + _cellPadding + (available - barWidth) * (alignX + 1) / 2;
          final barTop = row * rowHeight +
              line * lineHeight +
              (lineHeight - barHeight) / 2;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(barLeft, barTop, barWidth, barHeight),
              Radius.circular(math.min(4, barHeight / 2)),
            ),
            paint,
          );
        }
      }
    }
  }

  double _strength(int row) {
    if (still) return 1;
    final phase = pulse.value - row * _rowDelay;
    final wave = (1 + math.cos(2 * math.pi * phase)) / 2;
    return _minStrength + (1 - _minStrength) * wave;
  }

  /// Uneven widths read as values. They depend on the position only, so a bar
  /// keeps its width between frames. Centered columns mostly hold short codes.
  double _widthFactor(int line, int column, double alignX) {
    if (alignX == 0) return 0.45;
    return 0.6 + ((line * 7 + column * 5) % 6) * 0.07;
  }

  @override
  bool shouldRepaint(_SkeletonBarsPainter old) =>
      old.pulse != pulse ||
      old.still != still ||
      old.layout != layout ||
      old.lineHeight != lineHeight ||
      old.rowHeight != rowHeight ||
      old.horizontalOffset != horizontalOffset ||
      old.color != color;
}
