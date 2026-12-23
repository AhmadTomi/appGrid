import 'package:app_grid/app_grid.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A grid (200px tall) at the top of a scrollable page.
class _Harness {
  _Harness(this.tester);

  final WidgetTester tester;
  final page = ScrollController();
  final vertical = ScrollController();
  final horizontal = ScrollController();
  late final AppGridController<int> grid;
  int refreshCount = 0;

  /// Vertical overscroll reported by the grid, negative past the top.
  double overscroll = 0;
  Duration _clock = Duration.zero;

  Finder get gridFinder => find.byType(AppGrid<int>);
  Offset get center => tester.getCenter(gridFinder);
  double get gridEnd => vertical.position.maxScrollExtent;

  Future<void> pump({
    int rows = 30,
    bool withParent = true,
    bool chainVerticalScroll = true,
    bool refreshable = false,
    double tailHeight = 2000,
    ScrollPhysics? physics,
    ScrollPhysics? pagePhysics,
    Widget? emptyWidget,
  }) async {
    tester.view.physicalSize = const Size(400, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    grid = AppGridController<int>(
      initialData: List.generate(rows, (i) => i),
      columns: const [
        GridColumn(id: 'a', label: 'A', initialWidth: 300),
        GridColumn(id: 'b', label: 'B', initialWidth: 300),
      ],
    );
    addTearDown(() {
      grid.dispose();
      page.dispose();
      vertical.dispose();
      horizontal.dispose();
    });

    final table = SizedBox(
      height: 200,
      child: NotificationListener<OverscrollNotification>(
        onNotification: (notification) {
          if (notification.metrics.axis == Axis.vertical) {
            overscroll += notification.overscroll;
          }
          return false;
        },
        child: AppGrid<int>(
          controller: grid,
          verticalScrollController: vertical,
          horizontalScrollController: horizontal,
          autoStretch: false,
          chainVerticalScroll: chainVerticalScroll,
          physics: physics,
          emptyWidget: emptyWidget,
        ),
      ),
    );

    Widget body = table;
    if (withParent) {
      body = SingleChildScrollView(
        controller: page,
        physics: pagePhysics,
        child: Column(children: [table, SizedBox(height: tailHeight)]),
      );
    }
    if (refreshable) {
      body = RefreshIndicator(
        onRefresh: () async => refreshCount++,
        child: body,
      );
    }
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: body)));
    await tester.pumpAndSettle();
  }

  Future<void> wheel(Offset delta) async {
    await tester.sendEventToBinding(
      PointerScrollEvent(position: center, scrollDelta: delta),
    );
    await tester.pump();
  }

  /// Starts a gesture and moves it past the touch slop in small steps.
  Future<TestGesture> dragFrom(
    Offset start,
    double dy, {
    PointerDeviceKind kind = PointerDeviceKind.touch,
    double step = 10,
  }) async {
    final gesture = await tester.startGesture(start, kind: kind);
    await move(gesture, dy, step: step);
    return gesture;
  }

  Future<void> move(TestGesture gesture, double dy, {double step = 10}) async {
    for (var moved = 0.0; moved < dy.abs(); moved += step) {
      _clock += const Duration(milliseconds: 16);
      await gesture.moveBy(Offset(0, step * dy.sign), timeStamp: _clock);
      await tester.pump(const Duration(milliseconds: 16));
    }
  }
}

void main() {
  group('wheel', () {
    testWidgets('scrolls only the grid while it can still move',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      await h.wheel(const Offset(0, 50));
      expect(h.vertical.offset, 50);
      expect(h.page.offset, 0);
    });

    testWidgets('scrolls the page once the grid is at its end', (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      await h.wheel(const Offset(0, 50));
      expect(h.page.offset, 50);
    });

    testWidgets('scrolls the page when the grid has nothing to scroll',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(rows: 2);
      await h.wheel(const Offset(0, 50));
      expect(h.page.offset, 50);
    });

    testWidgets('trackpad sideways jitter does not block the page',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      await h.wheel(const Offset(1, 50));
      expect(h.page.offset, 50);
      expect(h.horizontal.offset, 0);
    });
  });

  group('drag', () {
    testWidgets('continues into the page within the same touch gesture',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd - 30);
      final gesture = await h.dragFrom(h.center, -150);
      expect(h.vertical.offset, h.gridEnd);
      expect(h.page.offset, greaterThan(80));
      await gesture.up();
    });

    testWidgets('leaves the page alone while the grid can still move',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      final gesture = await h.dragFrom(h.center, -100);
      expect(h.vertical.offset, greaterThan(50));
      expect(h.page.offset, 0);
      await gesture.up();
    });

    testWidgets('reversing returns the page first, then moves the grid',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -120);
      final displaced = h.page.offset;
      expect(displaced, greaterThan(80));

      await h.move(gesture, 50);
      expect(h.page.offset, closeTo(displaced - 50, 0.01));
      expect(h.vertical.offset, h.gridEnd);

      await h.move(gesture, 100);
      expect(h.page.offset, closeTo(0, 0.01));
      expect(h.vertical.offset, lessThan(h.gridEnd - 30));
      await gesture.up();
    });

    testWidgets('reversing with the page already at its end moves the grid',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(
        tailHeight: 450,
        pagePhysics: const ClampingScrollPhysics(),
      );
      h.vertical.jumpTo(h.gridEnd);
      h.page.jumpTo(h.page.position.maxScrollExtent);
      await tester.pump();
      final gesture = await h.dragFrom(h.center, -80);
      await h.move(gesture, 50);
      expect(h.vertical.offset, closeTo(h.gridEnd - 50, 0.01));
      expect(h.page.offset, h.page.position.maxScrollExtent);
      await gesture.up();
    });

    testWidgets('a first move larger than the pan slop is chained too',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -150, step: 50);
      expect(h.vertical.offset, h.gridEnd);
      expect(h.page.offset, greaterThan(80));
      await gesture.up();
    });

    testWidgets('mouse drag is chained as well', (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(
        h.center,
        -100,
        kind: PointerDeviceKind.mouse,
      );
      expect(h.page.offset, greaterThan(80));
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('platform bouncing physics still chains', (tester) async {
      final h = _Harness(tester);
      await h.pump(physics: const BouncingScrollPhysics());
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -100);
      expect(h.vertical.offset, h.gridEnd);
      expect(h.page.offset, greaterThan(60));
      await gesture.up();
    });

    testWidgets('horizontal drag never moves the page', (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await tester.startGesture(h.center);
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-10, 0));
        await tester.pump();
      }
      expect(h.horizontal.offset, greaterThan(50));
      expect(h.page.offset, 0);
      await gesture.up();
    });

    testWidgets('without a scrollable parent the grid simply stops',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(withParent: false);
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -100);
      expect(h.vertical.offset, h.gridEnd);
      await gesture.up();
      expect(tester.takeException(), isNull);
    });

    testWidgets('a page that refuses user scrolling is not moved',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(pagePhysics: const NeverScrollableScrollPhysics());
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -100);
      expect(h.page.offset, 0);
      await gesture.up();
    });

    testWidgets('releases the page when the grid disappears mid-drag',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(emptyWidget: const Text('empty'));
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -60);
      expect(h.page.position.isScrollingNotifier.value, isTrue);
      h.grid.updateData(const []);
      await tester.pumpAndSettle();
      expect(find.text('empty'), findsOneWidget);
      expect(h.page.position.isScrollingNotifier.value, isFalse);
      await gesture.up();
      expect(tester.takeException(), isNull);
    });
  });

  group('fling', () {
    testWidgets('started at the grid edge carries on in the page',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(h.center, -100);
      final released = h.page.offset;
      await gesture.up(timeStamp: h._clock);
      await tester.pumpAndSettle();
      expect(h.page.offset, greaterThan(released + 20));
    });

    testWidgets('by mouse does not throw the page', (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd);
      final gesture = await h.dragFrom(
        h.center,
        -100,
        kind: PointerDeviceKind.mouse,
      );
      final released = h.page.offset;
      await gesture.up(timeStamp: h._clock);
      await tester.pumpAndSettle();
      expect(h.page.offset, released);
    });

    testWidgets('started inside the grid stops at the grid edge',
        (tester) async {
      final h = _Harness(tester);
      await h.pump();
      h.vertical.jumpTo(h.gridEnd - 150);
      await tester.fling(h.gridFinder, const Offset(0, -80), 3000);
      await tester.pumpAndSettle();
      expect(h.vertical.offset, closeTo(h.gridEnd, 0.5));
      expect(h.page.offset, 0);
    });
  });

  testWidgets('chainVerticalScroll: false keeps every input in the grid',
      (tester) async {
    final h = _Harness(tester);
    await h.pump(chainVerticalScroll: false);
    h.vertical.jumpTo(h.gridEnd);
    await h.wheel(const Offset(0, 50));
    expect(h.page.offset, 0);
    final gesture = await h.dragFrom(h.center, -100);
    expect(h.page.offset, 0);
    await gesture.up();
  });

  group('pull to refresh', () {
    testWidgets('can be triggered from the top of the grid', (tester) async {
      final h = _Harness(tester);
      await h.pump(refreshable: true);
      final gesture = await h.dragFrom(h.center, 300);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(h.refreshCount, 1);
    });

    testWidgets('is cancelled by dragging back up', (tester) async {
      final h = _Harness(tester);
      await h.pump(refreshable: true);
      final gesture = await h.dragFrom(h.center, 300);
      await h.move(gesture, -290);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(h.refreshCount, 0);
    });

    // Refresh wrappers without a scrollable page rely on this notification.
    for (final rows in [2, 30]) {
      testWidgets('reports overscroll when the page cannot move ($rows rows)',
          (tester) async {
        final h = _Harness(tester);
        await h.pump(
          rows: rows,
          tailHeight: 0,
          physics: const AlwaysScrollableScrollPhysics(),
        );
        final gesture = await h.dragFrom(h.center, 150);
        await gesture.up();
        await tester.pumpAndSettle();
        expect(h.overscroll, lessThan(-100));
        expect(h.vertical.offset, 0);
      });
    }

    testWidgets('reports overscroll after the rows start to need scrolling',
        (tester) async {
      final h = _Harness(tester);
      await h.pump(rows: 2, tailHeight: 0);
      h.grid.setData(List.generate(30, (i) => i));
      await tester.pumpAndSettle();
      final gesture = await h.dragFrom(h.center, 150);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(h.overscroll, lessThan(-100));
    });
  });
}
