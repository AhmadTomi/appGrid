import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import '../models/app_grid_style.dart';
import '../models/compact_column_group.dart';
import '../models/data_fetch_mode.dart';
import '../models/row_index_info.dart';
import '../controllers/app_grid_controller.dart';
import '../column_layout/column_layout_manager.dart';
import 'vertical_scroll_chain.dart';
import 'virtualized_grid_layout.dart';
import 'row_widget.dart';
import '../widgets/app_grid_empty_rows.dart';
import '../widgets/app_grid_scrollbar.dart';

/// Core 2D virtualized viewport implementing freeze panes, 2D cell recycling,
/// and synchronized scrolling.
class AppGridViewport<T> extends StatefulWidget {
  final AppGridController<T> controller;
  final ColumnLayoutManager layoutManager;
  final ScrollController verticalScrollController;
  final ScrollController horizontalScrollController;
  final ComputedGridLayout? computedLayout;
  final AppGridStyle style;
  final bool hasFooter;
  final double infiniteScrollThreshold;
  final bool enableMouseDragScroll;
  final AppGridScrollbarVisibility horizontalScrollbarVisibility;
  final AppGridScrollbarVisibility verticalScrollbarVisibility;
  final ValueListenable<bool>? isParentHovered;
  final ScrollPhysics? physics;
  final bool chainVerticalScroll;
  final bool readOnly;
  final ValueChanged<RowIndexInfo>? onRowTap;
  final ValueChanged<RowIndexInfo>? onRowDoubleTap;
  final void Function(int oldIndex, int newIndex)? onRowReorder;

  double get rowHeight =>
      controller.compactMode ? style.rowHeight * 2.0 : style.rowHeight;
  double get headerHeight =>
      controller.compactMode ? style.headerHeight * 2.0 : style.headerHeight;
  double? get footerHeight => style.footerHeight != null
      ? (controller.compactMode
          ? style.footerHeight! * 2.0
          : style.footerHeight!)
      : null;
  bool get showHorizontalScrollbar => style.showHorizontalScrollbar;
  bool get showVerticalScrollbar => style.showVerticalScrollbar;
  double get scrollbarThickness => style.scrollbarThickness;
  Color? get scrollbarThumbColor => style.scrollbarThumbColor;
  Color? get scrollbarTrackColor => style.scrollbarTrackColor;

  const AppGridViewport({
    super.key,
    required this.controller,
    required this.layoutManager,
    required this.verticalScrollController,
    required this.horizontalScrollController,
    this.computedLayout,
    this.style = const AppGridStyle(),
    this.hasFooter = false,
    this.infiniteScrollThreshold = 0.8,
    this.enableMouseDragScroll = true,
    this.horizontalScrollbarVisibility = AppGridScrollbarVisibility.onHover,
    this.verticalScrollbarVisibility = AppGridScrollbarVisibility.onHover,
    this.isParentHovered,
    this.physics,
    this.chainVerticalScroll = true,
    this.readOnly = false,
    this.onRowTap,
    this.onRowDoubleTap,
    this.onRowReorder,
  });

  @override
  State<AppGridViewport<T>> createState() => _AppGridViewportState<T>();
}

class _AppGridViewportState<T> extends State<AppGridViewport<T>>
    with TickerProviderStateMixin {
  // Kinetic Ballistic Fling Simulation
  Ticker? _flingTicker;
  ClampingScrollSimulation? _vFlingSimulation;
  ClampingScrollSimulation? _hFlingSimulation;

  // Track double click timestamp and index for zero-latency single/double tap dispatch
  int _lastRowTapIndex = -1;
  int _lastRowTapTime = 0;

  int? _lastSelectedDisplayIndex;

  // Directional axis lock state for drag scrolling (horizontal OR vertical, no diagonal)
  Axis? _activeDragAxis;
  Offset _dragAccumulatedDelta = Offset.zero;

  final VerticalScrollChain _scrollChain = VerticalScrollChain();

  /// Which axes had something to scroll in the last build (vertical, horizontal).
  (bool, bool)? _scrollableAxes;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateScrollChain();
  }

  void _updateScrollChain() {
    _scrollChain.ancestor = widget.chainVerticalScroll
        ? Scrollable.maybeOf(context, axis: Axis.vertical)
        : null;
  }

  @override
  void initState() {
    super.initState();
    widget.verticalScrollController.addListener(_onVerticalScroll);
    widget.controller.addListener(_onControllerChanged);
    _lastSelectedDisplayIndex = widget.controller.selectedDisplayIndex;
  }

  @override
  void didUpdateWidget(covariant AppGridViewport<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chainVerticalScroll != widget.chainVerticalScroll) {
      _updateScrollChain();
    }
    if (oldWidget.verticalScrollController != widget.verticalScrollController) {
      oldWidget.verticalScrollController.removeListener(_onVerticalScroll);
      widget.verticalScrollController.addListener(_onVerticalScroll);
    }
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _lastSelectedDisplayIndex = widget.controller.selectedDisplayIndex;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onControllerChanged);
    widget.verticalScrollController.removeListener(_onVerticalScroll);
    _cancelFling();
    _flingTicker?.dispose();
    _scrollChain.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (_lastSelectedDisplayIndex != widget.controller.selectedDisplayIndex) {
      _lastSelectedDisplayIndex = widget.controller.selectedDisplayIndex;
      if (mounted) setState(() {});
    }
  }

  void _cancelFling() {
    _flingTicker?.stop();
    _vFlingSimulation = null;
    _hFlingSimulation = null;
  }

  void _cancelAllScrollAnimations() {
    _cancelFling();
  }

  void _startFling({
    required double vVelocity,
    required double hVelocity,
    required double maxV,
    required double maxH,
  }) {
    _cancelAllScrollAnimations();

    if (vVelocity.abs() > 40.0 &&
        maxV > 0.0 &&
        widget.verticalScrollController.hasClients &&
        widget.verticalScrollController.positions.isNotEmpty) {
      _vFlingSimulation = ClampingScrollSimulation(
        position: widget.verticalScrollController.positions.first.pixels,
        velocity: vVelocity,
        friction: 0.015,
      );
    } else {
      _vFlingSimulation = null;
    }

    if (hVelocity.abs() > 40.0 &&
        maxH > 0.0 &&
        widget.horizontalScrollController.hasClients &&
        widget.horizontalScrollController.positions.isNotEmpty) {
      _hFlingSimulation = ClampingScrollSimulation(
        position: widget.horizontalScrollController.positions.first.pixels,
        velocity: hVelocity,
        friction: 0.015,
      );
    } else {
      _hFlingSimulation = null;
    }

    if (_vFlingSimulation == null && _hFlingSimulation == null) return;

    _flingTicker ??= createTicker(_onFlingTick);
    if (!_flingTicker!.isActive) {
      _flingTicker!.start();
    }
  }

  void _onFlingTick(Duration elapsed) {
    final double t = elapsed.inMicroseconds / 1000000.0;
    bool vDone = true;
    bool hDone = true;

    if (_vFlingSimulation != null &&
        widget.verticalScrollController.hasClients &&
        widget.verticalScrollController.positions.isNotEmpty) {
      final maxV =
          widget.verticalScrollController.positions.first.maxScrollExtent;
      if (!_vFlingSimulation!.isDone(t)) {
        final double newV =
            _vFlingSimulation!.x(t).clamp(0.0, math.max(0.0, maxV)).toDouble();
        widget.verticalScrollController.jumpTo(newV);
        if (newV > 0.0 && newV < maxV) {
          vDone = false;
        }
      }
    }

    if (_hFlingSimulation != null &&
        widget.horizontalScrollController.hasClients &&
        widget.horizontalScrollController.positions.isNotEmpty) {
      final maxH =
          widget.horizontalScrollController.positions.first.maxScrollExtent;
      if (!_hFlingSimulation!.isDone(t)) {
        final double newH =
            _hFlingSimulation!.x(t).clamp(0.0, math.max(0.0, maxH)).toDouble();
        widget.horizontalScrollController.jumpTo(newH);
        if (newH > 0.0 && newH < maxH) {
          hDone = false;
        }
      }
    }

    if (vDone && hDone) {
      _cancelFling();
    }
  }

  void _handlePointerSignal(
      PointerSignalEvent event, double maxV, double maxH) {
    if (event is! PointerScrollEvent) return;
    if (_shouldLeaveWheelToPage(event, maxV)) {
      // Left unclaimed the event reaches the page by itself, unless sideways
      // jitter lets the grid's own horizontal scrollable claim it first.
      if (event.scrollDelta.dx != 0.0) {
        GestureBinding.instance.pointerSignalResolver.register(
          event,
          (_) => _scrollChain.scrollPage(event.scrollDelta.dy),
        );
      }
      return;
    }

    GestureBinding.instance.pointerSignalResolver.register(event,
        (resolvedEvent) {
      if (resolvedEvent is! PointerScrollEvent) return;

      // Direct wheel interaction halts any active kinetic drag fling
      _cancelFling();

      final isShift = HardwareKeyboard.instance.isShiftPressed;
      double dx = resolvedEvent.scrollDelta.dx;
      double dy = resolvedEvent.scrollDelta.dy;

      // Shift + mouse wheel scrolls horizontally (desktop convention)
      if (isShift && dx == 0.0 && dy != 0.0) {
        dx = dy;
        dy = 0.0;
      }

      // Instant 1:1 tactile vertical response matching PlutoGrid & native desktop physics
      if (dy != 0.0 &&
          widget.verticalScrollController.hasClients &&
          widget.verticalScrollController.positions.isNotEmpty &&
          maxV > 0.0) {
        final currentV = widget.verticalScrollController.positions.first.pixels;
        final targetV = (currentV + dy).clamp(0.0, maxV);
        if (targetV != currentV) {
          widget.verticalScrollController.jumpTo(targetV);
        }
      }

      // Instant 1:1 tactile horizontal response matching PlutoGrid & native desktop physics
      if (dx != 0.0 &&
          widget.horizontalScrollController.hasClients &&
          widget.horizontalScrollController.positions.isNotEmpty &&
          maxH > 0.0) {
        final currentH =
            widget.horizontalScrollController.positions.first.pixels;
        final targetH = (currentH + dx).clamp(0.0, maxH);
        if (targetH != currentH) {
          widget.horizontalScrollController.jumpTo(targetH);
        }
      }
    });
  }

  /// Whether a vertical wheel [event] finds the grid already at its edge and
  /// should therefore be left unclaimed for the page around it.
  bool _shouldLeaveWheelToPage(PointerScrollEvent event, double maxV) {
    final dx = event.scrollDelta.dx;
    final dy = event.scrollDelta.dy;
    // The dominant axis decides, so trackpad jitter cannot block the page.
    if (dy.abs() <= dx.abs() ||
        HardwareKeyboard.instance.isShiftPressed ||
        !_scrollChain.canScroll) {
      return false;
    }
    if (!widget.verticalScrollController.hasClients) return true;
    final current = widget.verticalScrollController.positions.first.pixels;
    return (current + dy).clamp(0.0, maxV) == current;
  }

  // Runs after the gesture recognizers had their chance to end the page drag.
  void _handlePointerEnd(PointerEvent _) =>
      scheduleMicrotask(_scrollChain.cancel);

  void _onVerticalScroll() {
    if (!widget.verticalScrollController.hasClients ||
        widget.verticalScrollController.positions.isEmpty) {
      return;
    }
    final position = widget.verticalScrollController.positions.first;
    final maxScroll = position.maxScrollExtent;
    if (maxScroll <= 0) {
      return;
    }

    final ratio = position.pixels / maxScroll;
    if (ratio >= widget.infiniteScrollThreshold) {
      if (widget.controller.fetchMode == DataFetchMode.infiniteScroll &&
          !widget.controller.isLoadingMore &&
          widget.controller.onLoadMore != null) {
        widget.controller.setLoadMoreLoading(true);
        widget.controller.onLoadMore!();
      }
    }
  }

  /// Rebuilds once after the scrollable axes change.
  ///
  /// [Scrollable] reads its drag recognizers before calling `viewportBuilder`,
  /// and the content dimensions that enable them are applied in there. Without
  /// another build it keeps the outdated set and ignores native drags.
  void _refreshDragRecognizers({
    required bool canScrollVertically,
    required bool canScrollHorizontally,
  }) {
    final axes = (canScrollVertically, canScrollHorizontally);
    if (axes == _scrollableAxes) return;
    _scrollableAxes = axes;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final double viewportWidth = constraints.maxWidth;
        final double viewportHeight = constraints.maxHeight;

        final computedLayout = widget.computedLayout ??
            widget.layoutManager.computeLayout(
              visibleColumns: widget.controller.visibleColumns,
              availableViewportWidth: viewportWidth,
            );

        final totalRows = widget.controller.displayRowCount;
        final double totalContentHeight = totalRows * widget.rowHeight;
        final double maxVerticalScroll =
            math.max(0.0, totalContentHeight - viewportHeight);

        final double leftWidth = computedLayout.leftPane.totalWidth;
        final double rightWidth = computedLayout.rightPane.totalWidth;
        final double centerViewportWidth =
            math.max(0.0, viewportWidth - leftWidth - rightWidth);
        final double centerContentWidth = computedLayout.centerPane.totalWidth;
        final double maxHorizontalScroll =
            math.max(0.0, centerContentWidth - centerViewportWidth);
        _refreshDragRecognizers(
          canScrollVertically: maxVerticalScroll > 0,
          canScrollHorizontally: maxHorizontalScroll > 0,
        );

        return Scrollable(
          controller: widget.verticalScrollController,
          axisDirection: AxisDirection.down,
          physics: _scrollChain.hasAncestor
              ? ChainingScrollPhysics(
                  chain: _scrollChain,
                  parent: widget.physics,
                )
              : widget.physics ?? const ClampingScrollPhysics(),
          viewportBuilder: (context, verticalOffset) {
            verticalOffset.applyViewportDimension(viewportHeight);
            verticalOffset.applyContentDimensions(0.0, maxVerticalScroll);

            return Scrollable(
              controller: widget.horizontalScrollController,
              axisDirection: AxisDirection.right,
              physics: widget.physics ?? const ClampingScrollPhysics(),
              viewportBuilder: (context, horizontalOffset) {
                horizontalOffset.applyViewportDimension(centerViewportWidth);
                horizontalOffset.applyContentDimensions(
                    0.0, maxHorizontalScroll);

                Widget bodyContent = Viewport(
                  axisDirection: AxisDirection.down,
                  offset: verticalOffset,
                  // ignore: deprecated_member_use
                  cacheExtent: widget.rowHeight,
                  clipBehavior: Clip.hardEdge,
                  slivers: [
                    SliverFixedExtentList(
                      itemExtent: widget.rowHeight,
                      delegate: SliverChildBuilderDelegate(
                        (context, displayIndex) {
                          return _buildRow(
                            displayIndex: displayIndex,
                            computedLayout: computedLayout,
                            centerViewportWidth: centerViewportWidth,
                            centerContentWidth: centerContentWidth,
                            leftWidth: leftWidth,
                            rightWidth: rightWidth,
                          );
                        },
                        childCount: totalRows,
                        addRepaintBoundaries: false,
                        findChildIndexCallback: (Key key) {
                          if (key is ValueKey<String>) {
                            final keyVal = key.value;
                            if (keyVal.startsWith('grid_pos_row_')) {
                              final origIndex =
                                  int.tryParse(keyVal.substring(13));
                              if (origIndex != null) {
                                final displayIndex = widget.controller
                                    .getDisplayIndex(origIndex);
                                return displayIndex >= 0 ? displayIndex : null;
                              }
                            }
                          }
                          return null;
                        },
                      ),
                    ),
                  ],
                );

                if (widget.enableMouseDragScroll) {
                  bodyContent = GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onPanStart: (_) {
                      _cancelAllScrollAnimations();
                      _activeDragAxis = null;
                      _dragAccumulatedDelta = Offset.zero;
                    },
                    onPanUpdate: (details) {
                      Offset effectiveDelta = details.delta;

                      if (_activeDragAxis == null) {
                        final bool canDragVertically =
                            maxVerticalScroll > 0 || _scrollChain.canScroll;
                        if (maxHorizontalScroll > 0 && !canDragVertically) {
                          _activeDragAxis = Axis.horizontal;
                        } else if (canDragVertically &&
                            maxHorizontalScroll <= 0) {
                          _activeDragAxis = Axis.vertical;
                        } else if (maxHorizontalScroll > 0 &&
                            canDragVertically) {
                          _dragAccumulatedDelta += details.delta;
                          if (_dragAccumulatedDelta.distance < 4.0) {
                            return;
                          }
                          _activeDragAxis = _dragAccumulatedDelta.dx.abs() >=
                                  _dragAccumulatedDelta.dy.abs()
                              ? Axis.horizontal
                              : Axis.vertical;
                          effectiveDelta = _dragAccumulatedDelta;
                        } else {
                          return;
                        }
                      }

                      if (_activeDragAxis == Axis.horizontal &&
                          widget.horizontalScrollController.hasClients &&
                          widget.horizontalScrollController.positions
                              .isNotEmpty &&
                          maxHorizontalScroll > 0) {
                        final newH = (widget.horizontalScrollController
                                    .positions.first.pixels -
                                effectiveDelta.dx)
                            .clamp(0.0, maxHorizontalScroll);
                        widget.horizontalScrollController.jumpTo(newH);
                      } else if (_activeDragAxis == Axis.vertical &&
                          widget.verticalScrollController.hasClients &&
                          widget
                              .verticalScrollController.positions.isNotEmpty) {
                        final position =
                            widget.verticalScrollController.positions.first;
                        final gridDelta = _scrollChain.consume(
                          position,
                          effectiveDelta.dy,
                        );
                        if (gridDelta != 0.0) {
                          widget.verticalScrollController.jumpTo(
                            (position.pixels - gridDelta)
                                .clamp(0.0, maxVerticalScroll),
                          );
                        }
                      }
                    },
                    onPanEnd: (details) {
                      final Axis? lockedAxis = _activeDragAxis;
                      _activeDragAxis = null;
                      _dragAccumulatedDelta = Offset.zero;

                      final vVelocity = lockedAxis == Axis.vertical
                          ? -details.velocity.pixelsPerSecond.dy
                          : 0.0;
                      final hVelocity = lockedAxis == Axis.horizontal
                          ? -details.velocity.pixelsPerSecond.dx
                          : 0.0;

                      if (_scrollChain.end(vVelocity)) return;

                      _startFling(
                        vVelocity: vVelocity,
                        hVelocity: hVelocity,
                        maxV: maxVerticalScroll,
                        maxH: maxHorizontalScroll,
                      );
                    },
                    onPanCancel: () {
                      _activeDragAxis = null;
                      _dragAccumulatedDelta = Offset.zero;
                    },
                    child: bodyContent,
                  );
                }

                // Wrap with Listener to support smooth accumulating mouse wheel scrolling
                // and instant animation cancellation on pointer contact
                bodyContent = Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerDown: (event) {
                    _cancelAllScrollAnimations();
                    _scrollChain.trackPointer(event);
                  },
                  onPointerMove: _scrollChain.trackPointer,
                  onPointerUp: _handlePointerEnd,
                  onPointerCancel: _handlePointerEnd,
                  onPointerSignal: (event) => _handlePointerSignal(
                      event, maxVerticalScroll, maxHorizontalScroll),
                  child: bodyContent,
                );

                final bool hasHScrollbar = !widget.hasFooter &&
                    widget.horizontalScrollbarVisibility !=
                        AppGridScrollbarVisibility.hidden &&
                    widget.showHorizontalScrollbar &&
                    maxHorizontalScroll > 0;
                final bool hasVScrollbar = widget.verticalScrollbarVisibility !=
                        AppGridScrollbarVisibility.hidden &&
                    widget.showVerticalScrollbar &&
                    maxVerticalScroll > 0;

                return ClipRect(
                  child: Stack(
                    children: [
                      // Background canvas
                      Positioned.fill(
                        key: const ValueKey('grid_bg_canvas'),
                        child: Container(
                          color: Theme.of(context).cardColor,
                        ),
                      ),

                      // Blank rows behind the data rows: they only show in
                      // the space below the last row.
                      if (widget.style.fillEmptyRows)
                        Positioned.fill(
                          child: AnimatedBuilder(
                            animation: widget.horizontalScrollController,
                            builder: (context, _) {
                              final h = widget.horizontalScrollController;
                              final hScroll =
                                  h.hasClients && h.positions.isNotEmpty
                                      ? h.positions.first.pixels
                                      : 0.0;
                              return AppGridEmptyRows(
                                layout: computedLayout,
                                style: widget.style,
                                rowHeight: widget.controller.compactMode
                                    ? widget.style.rowHeight * 2.0
                                    : widget.style.rowHeight,
                                horizontalOffset: hScroll,
                              );
                            },
                          ),
                        ),

                      Positioned.fill(child: bodyContent),

                      // Horizontal Scrollbar (at the bottom of the center pane)
                      if (hasHScrollbar && centerViewportWidth > 0)
                        Positioned(
                          left: leftWidth,
                          width: centerViewportWidth,
                          bottom: 0,
                          height: widget.scrollbarThickness,
                          child: AppGridHorizontalScrollbar(
                            controller: widget.horizontalScrollController,
                            trackWidth: centerViewportWidth,
                            contentWidth: centerContentWidth,
                            thickness: widget.scrollbarThickness,
                            thumbColor: widget.scrollbarThumbColor,
                            trackColor: widget.scrollbarTrackColor,
                            visibility: widget.horizontalScrollbarVisibility,
                            isParentHovered: widget.isParentHovered,
                          ),
                        ),

                      // Vertical Scrollbar (along the right edge)
                      if (hasVScrollbar)
                        Positioned(
                          right: 0,
                          top: 0,
                          bottom: hasHScrollbar ? widget.scrollbarThickness : 0,
                          width: widget.scrollbarThickness,
                          child: AppGridVerticalScrollbar(
                            controller: widget.verticalScrollController,
                            trackHeight: viewportHeight -
                                (hasHScrollbar ? widget.scrollbarThickness : 0),
                            contentHeight: totalContentHeight,
                            thickness: widget.scrollbarThickness,
                            thumbColor: widget.scrollbarThumbColor,
                            trackColor: widget.scrollbarTrackColor,
                            visibility: widget.verticalScrollbarVisibility,
                            isParentHovered: widget.isParentHovered,
                          ),
                        ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildRow({
    required int displayIndex,
    required ComputedGridLayout computedLayout,
    required double centerViewportWidth,
    required double centerContentWidth,
    required double leftWidth,
    required double rightWidth,
  }) {
    final effectiveReadOnly = widget.readOnly || widget.controller.isReadOnly;
    final indexInfo = widget.controller.getRowIndexInfo(displayIndex);
    final isSelected = !effectiveReadOnly &&
        widget.controller.selectedDisplayIndex == displayIndex;

    final leftPane = computedLayout.leftPane;
    final centerPane = computedLayout.centerPane;
    final rightPane = computedLayout.rightPane;

    void handleRowInteraction({bool isPointerDown = false}) {
      if (effectiveReadOnly) return;

      // 1. Instant row selection with 0ms delay on mouse press down
      widget.controller.selectRow(indexInfo.displayIndex);

      // 2. Dispatch row callbacks with desktop-style double-click detection
      // (Single click responds instantly; double click triggers on 2nd tap within 300ms)
      if (isPointerDown) {
        final now = DateTime.now().millisecondsSinceEpoch;
        if (widget.onRowDoubleTap != null &&
            _lastRowTapIndex == displayIndex &&
            (now - _lastRowTapTime) <= 300) {
          _lastRowTapTime = 0;
          _lastRowTapIndex = -1;
          widget.onRowDoubleTap?.call(indexInfo);
        } else {
          _lastRowTapTime = now;
          _lastRowTapIndex = displayIndex;
          widget.onRowTap?.call(indexInfo);
        }
      }
    }

    Widget rowContent = Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (event) {
        if (!effectiveReadOnly &&
            (event.buttons == kPrimaryMouseButton || event.buttons == 0)) {
          handleRowInteraction(isPointerDown: true);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: effectiveReadOnly
            ? null
            : () => handleRowInteraction(isPointerDown: false),
        child: SizedBox(
          key: ValueKey('grid_pos_row_${indexInfo.originalIndex}'),
          height: widget.rowHeight,
          child: Row(
            children: [
              // 1. Left Pinned Columns (Freezing - stays static horizontally)
              if (leftWidth > 0 && leftPane.columns.isNotEmpty)
                SizedBox(
                  width: leftWidth,
                  height: widget.rowHeight,
                  child: RowWidget<T>(
                    key: ValueKey('row_left_${indexInfo.originalIndex}'),
                    controller: widget.controller,
                    indexInfo: indexInfo,
                    columns: leftPane.columns,
                    groups: leftPane.groups,
                    columnWidths: leftPane.widths,
                    columnOffsets: leftPane.offsets,
                    isSelected: isSelected,
                    readOnly: effectiveReadOnly,
                    style: widget.style,
                  ),
                ),

              // 2. Center Scrollable Columns (Horizontally virtualized)
              if (centerViewportWidth > 0 && centerPane.columns.isNotEmpty)
                Expanded(
                  child: ClipRect(
                    child: _CenterPaneRow<T>(
                      controller: widget.controller,
                      horizontalScrollController:
                          widget.horizontalScrollController,
                      centerPane: centerPane,
                      centerViewportWidth: centerViewportWidth,
                      centerContentWidth: centerContentWidth,
                      indexInfo: indexInfo,
                      isSelected: isSelected,
                      readOnly: effectiveReadOnly,
                      style: widget.style,
                    ),
                  ),
                ),

              // 3. Right Pinned Columns (Freezing - stays static horizontally)
              if (rightWidth > 0 && rightPane.columns.isNotEmpty)
                SizedBox(
                  width: rightWidth,
                  height: widget.rowHeight,
                  child: RowWidget<T>(
                    key: ValueKey('row_right_${indexInfo.originalIndex}'),
                    controller: widget.controller,
                    indexInfo: indexInfo,
                    columns: rightPane.columns,
                    groups: rightPane.groups,
                    columnWidths: rightPane.widths,
                    columnOffsets: rightPane.offsets,
                    isSelected: isSelected,
                    readOnly: effectiveReadOnly,
                    style: widget.style,
                  ),
                ),
            ],
          ),
        ),
      ),
    );

    final bool hasRowDrag =
        widget.controller.columns.any((c) => c.enableRowDrag);
    final bool canReorder = hasRowDrag && widget.controller.canReorderRows;
    if (!canReorder) {
      return rowContent;
    }

    return DragTarget<int>(
      onWillAcceptWithDetails: (details) => details.data != displayIndex,
      onAcceptWithDetails: (details) {
        final draggedIndex = details.data;
        widget.controller.reorderRow(draggedIndex, displayIndex);
        widget.onRowReorder?.call(draggedIndex, displayIndex);
      },
      builder: (context, candidateData, rejectedData) {
        if (candidateData.isEmpty || candidateData.first == null) {
          return rowContent;
        }

        final draggedFromIndex = candidateData.first!;
        final isAbove = draggedFromIndex > displayIndex;
        final theme = Theme.of(context);
        final indicatorColor = theme.colorScheme.primary;

        return Stack(
          clipBehavior: Clip.none,
          children: [
            rowContent,

            // 1. Semi-transparent highlight tint across the entire target row
            Positioned.fill(
              child: IgnorePointer(
                child: Container(
                  color: indicatorColor.withAlpha(20),
                ),
              ),
            ),

            // 2. Full-Row Drop Line Indicator (sharp 2.5px solid line spanning entire row)
            Positioned(
              left: 0,
              right: 0,
              top: isAbove ? 0 : null,
              bottom: !isAbove ? 0 : null,
              height: 2.5,
              child: IgnorePointer(
                child: Container(
                  color: indicatorColor,
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// A horizontally virtualized center row pane that only updates its horizontal
/// projection when [horizontalScrollController] changes, keeping vertical scrolling
/// 100% GPU compositor translated with zero widget rebuilds.
class _CenterPaneRow<T> extends StatelessWidget {
  final AppGridController<T> controller;
  final ScrollController horizontalScrollController;
  final ComputedPaneLayout centerPane;
  final double centerViewportWidth;
  final double centerContentWidth;
  final RowIndexInfo indexInfo;
  final bool isSelected;
  final bool readOnly;
  final AppGridStyle style;

  const _CenterPaneRow({
    super.key,
    required this.controller,
    required this.horizontalScrollController,
    required this.centerPane,
    required this.centerViewportWidth,
    required this.centerContentWidth,
    required this.indexInfo,
    required this.isSelected,
    this.readOnly = false,
    this.style = const AppGridStyle(),
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final effectiveReadOnly = readOnly || controller.isReadOnly;
    final showSelected = isSelected && !effectiveReadOnly;

    Color? backgroundColor;
    if (showSelected) {
      backgroundColor = style.selectedRowColor ??
          (isDark
              ? theme.colorScheme.primary.withAlpha(75)
              : theme.colorScheme.primary.withAlpha(45));
    } else {
      final isOdd = indexInfo.displayIndex % 2 == 1;
      backgroundColor = isOdd ? style.oddRowColor : style.evenRowColor;
    }

    final horizontalLineColor = style.gridLineColor ??
        (isDark ? const Color(0x1FFFFFFF) : const Color(0x1F000000));

    final double effectiveRowHeight =
        controller.compactMode ? style.rowHeight * 2.0 : style.rowHeight;

    return Container(
      width: centerViewportWidth,
      height: effectiveRowHeight,
      decoration: BoxDecoration(
        color: backgroundColor,
      ),
      child: AnimatedBuilder(
        animation: horizontalScrollController,
        builder: (context, _) {
          final double hScroll = horizontalScrollController.hasClients &&
                  horizontalScrollController.positions.isNotEmpty
              ? horizontalScrollController.positions.first.pixels
              : 0.0;

          final centerGroupRange = VirtualizedGridLayout.computeGroupRange(
            scrollOffset: hScroll,
            viewportWidth: centerViewportWidth,
            groups: centerPane.groups,
            widths: centerPane.widths,
            offsets: centerPane.offsets,
          );

          final visibleCenterGroups = centerGroupRange.count > 0
              ? centerPane.groups.sublist(
                  centerGroupRange.startIndex,
                  centerGroupRange.endIndex + 1,
                )
              : <CompactColumnGroup>[];

          if (visibleCenterGroups.isEmpty) {
            return style.showHorizontalGridLines
                ? Align(
                    alignment: Alignment.bottomCenter,
                    child: Container(height: 1.0, color: horizontalLineColor),
                  )
                : const SizedBox.shrink();
          }

          final firstOffset =
              centerPane.offsets[visibleCenterGroups.first.topColumn.id] ?? 0.0;

          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              if (style.showHorizontalGridLines)
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: 1.0,
                  child: Container(
                    color: horizontalLineColor,
                  ),
                ),
              Positioned(
                left: firstOffset - hScroll,
                top: 0,
                bottom: 0,
                width: visibleCenterGroups.fold<double>(
                  0.0,
                  (s, g) =>
                      s + (centerPane.widths[g.topColumn.id] ?? g.initialWidth),
                ),
                child: RowWidget<T>(
                  key: ValueKey('row_center_${indexInfo.originalIndex}'),
                  controller: controller,
                  indexInfo: indexInfo,
                  columns: centerPane.columns,
                  groups: visibleCenterGroups,
                  columnWidths: centerPane.widths,
                  columnOffsets: centerPane.offsets,
                  isSelected: showSelected,
                  readOnly: effectiveReadOnly,
                  style: style,
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
