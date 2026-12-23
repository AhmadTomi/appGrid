import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Hands the part of a vertical drag that the grid cannot use to the nearest
/// vertical [Scrollable] around it.
///
/// All deltas are finger deltas: positive moves the content down.
class VerticalScrollChain {
  ScrollableState? _ancestor;
  ScrollPosition? _target;
  Drag? _drag;

  /// How far the page was dragged by this gesture and still has to be returned
  /// before the grid moves the other way.
  double _displacement = 0.0;
  bool _pageMovedLast = false;

  Offset _pointerPosition = Offset.zero;
  PointerDeviceKind? _pointerKind;

  /// Nearest vertical scrollable around the grid, or null to disable chaining.
  set ancestor(ScrollableState? value) {
    if (identical(_ancestor, value)) return;
    _ancestor = value;
    _releaseAfterFrame();
  }

  bool get hasAncestor => _ancestor != null;

  /// Whether some ancestor currently accepts user scrolling.
  bool get canScroll => _findTarget() != null;

  void trackPointer(PointerEvent event) {
    _pointerPosition = event.position;
    _pointerKind = event.kind;
  }

  /// Splits [delta] between the page and the grid described by [metrics],
  /// moves the page, and returns the part the grid has to apply itself.
  ///
  /// When no page can take the overflow it stays in the returned part, so the
  /// grid reports it as overscroll and refresh wrappers can react to it.
  double consume(ScrollMetrics metrics, double delta) {
    final remaining = delta - _returnPage(delta);
    if (remaining == 0.0) return 0.0;

    final wanted = metrics.pixels - remaining;
    final reachable =
        wanted.clamp(metrics.minScrollExtent, metrics.maxScrollExtent);
    final overflow = reachable - wanted;
    // A rounding residue must not count as dragging the page, or it would
    // steal the fling from the grid.
    if (overflow.abs() < precisionErrorTolerance) {
      _pageMovedLast = false;
      return remaining;
    }
    if (!_dragPage(overflow)) {
      _pageMovedLast = false;
      return remaining;
    }
    return metrics.pixels - reachable;
  }

  /// Applies a wheel [delta] (in scroll offset direction) to the page.
  void scrollPage(double delta) {
    final target = _findTarget();
    if (target == null) return;
    target.pointerScroll(
      axisDirectionIsReversed(target.axisDirection) ? -delta : delta,
    );
  }

  /// Ends the page drag. Returns whether the page was the one being moved, in
  /// which case it also receives [velocity] (in scroll offset direction).
  bool end(double velocity) {
    final drag = _drag;
    if (drag == null) return false;
    final pageOwnsFling = _pageMovedLast;
    // Only touch flings carry over: a mouse drag should never throw the page.
    final carried = pageOwnsFling && _pointerKind != PointerDeviceKind.mouse
        ? -velocity
        : 0.0;
    drag.end(DragEndDetails(
      primaryVelocity: carried,
      velocity: Velocity(pixelsPerSecond: Offset(0.0, carried)),
    ));
    return pageOwnsFling;
  }

  /// Releases a page drag whose gesture ended without reaching [end].
  void cancel() => _drag?.cancel();

  void dispose() {
    _ancestor = null;
    _releaseAfterFrame();
  }

  // The page must not start scroll activities while the tree is being built or
  // torn down, yet leaving it in a drag would keep ignoring all its pointers.
  void _releaseAfterFrame() {
    final drag = _drag;
    if (drag == null) return;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (identical(_drag, drag)) drag.cancel();
    });
  }

  /// Undoes the page's displacement when [delta] points back towards the grid.
  double _returnPage(double delta) {
    final target = _target;
    if (_drag == null || target == null || delta == 0.0) return 0.0;

    final reversing = _displacement != 0.0 && delta.sign == -_displacement.sign;
    if (!reversing) return 0.0;

    // Overscroll resists the finger, so distances do not add up there.
    final returned = target.outOfRange || delta.abs() < _displacement.abs()
        ? delta
        : -_displacement;
    final left = _displacement + returned;
    _update(returned);
    _displacement = left.sign == _displacement.sign ? left : 0.0;
    _pageMovedLast = true;
    return returned;
  }

  /// Moves the page by [delta]. Returns false when there is no page to move.
  bool _dragPage(double delta) {
    if (_drag == null) {
      final target = _findTarget();
      if (target == null) return false;
      _target = target;
      _displacement = 0.0;
      _drag = target.drag(
        DragStartDetails(
          globalPosition: _pointerPosition,
          kind: _pointerKind,
        ),
        _onDragDisposed,
      );
    }
    final target = _target!;
    final before = target.pixels;
    _update(delta);
    // Pulling down at the top counts in full even when the page is clamped, so
    // that a pull-to-refresh can be taken back. Elsewhere a page that did not
    // move has nothing to return.
    _displacement += delta > 0.0 ? delta : -(target.pixels - before).abs();
    _pageMovedLast = true;
    return true;
  }

  void _update(double delta) {
    _drag?.update(DragUpdateDetails(
      globalPosition: _pointerPosition,
      delta: Offset(0.0, delta),
      primaryDelta: delta,
    ));
  }

  void _onDragDisposed() {
    _drag = null;
    _target = null;
    _displacement = 0.0;
    _pageMovedLast = false;
  }

  ScrollPosition? _findTarget() {
    var candidate = _ancestor;
    while (candidate != null && candidate.mounted) {
      final position = candidate.position;
      if (position.physics.shouldAcceptUserOffset(position)) return position;
      candidate = Scrollable.maybeOf(candidate.context, axis: Axis.vertical);
    }
    return null;
  }
}

/// Vertical grid physics that routes unused drag distance and edge flings into
/// a [VerticalScrollChain].
///
/// Clamps at the edges regardless of [parent], since a grid that bounces would
/// absorb the distance meant for the page.
class ChainingScrollPhysics extends ClampingScrollPhysics {
  const ChainingScrollPhysics({required this.chain, super.parent});

  final VerticalScrollChain chain;

  @override
  ChainingScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      ChainingScrollPhysics(chain: chain, parent: buildParent(ancestor));

  @override
  double applyPhysicsToUserOffset(ScrollMetrics position, double offset) =>
      chain.consume(position, offset);

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (chain.end(velocity)) return null;
    return super.createBallisticSimulation(position, velocity);
  }
}
