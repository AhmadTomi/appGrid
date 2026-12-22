import 'package:app_grid/app_grid.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Row = Map<String, dynamic>;

AppGridController<Row> _controller({int rows = 0, double width = 100}) =>
    AppGridController<Row>(
      initialData: [
        for (var i = 0; i < rows; i++) {'c0': 'value $i'},
      ],
      columns: [
        for (var c = 0; c < 6; c++)
          GridColumn(
            id: 'c$c',
            label: 'Col $c',
            initialWidth: width,
            minWidth: width,
            pin: c == 0 ? GridColumnPin.left : GridColumnPin.none,
            valueGetter: (r) => r['c$c'],
          ),
      ],
    );

Widget _app(
  AppGridController<Row> controller, {
  required bool isLoading,
  AppGridLoadingMode mode = AppGridLoadingMode.skeleton,
  ScrollController? horizontal,
  bool disableAnimations = false,
}) =>
    MaterialApp(
      home: MediaQuery(
        data: MediaQueryData(disableAnimations: disableAnimations),
        child: Scaffold(
          body: SizedBox(
            width: 400,
            height: 300,
            child: AppGrid<Row>(
              controller: controller,
              isLoading: isLoading,
              loadingMode: mode,
              horizontalScrollController: horizontal,
              emptyWidget: const Text('No records'),
            ),
          ),
        ),
      ),
    );

void main() {
  testWidgets('keeps the header and shows no spinner or empty widget',
      (tester) async {
    final controller = _controller();
    await tester.pumpWidget(_app(controller, isLoading: true));
    await tester.pump(const Duration(milliseconds: 300));

    expect(tester.takeException(), isNull);
    expect(find.byType(AppGridSkeletonRows), findsOneWidget);
    expect(find.text('Col 0'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.text('No records'), findsNothing);

    await tester.pumpWidget(_app(controller, isLoading: false));
    await tester.pumpAndSettle();
    expect(find.byType(AppGridSkeletonRows), findsNothing);
    expect(find.text('No records'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('hides old values and keeps the scroll position', (tester) async {
    final controller = _controller(rows: 3);
    final horizontal = ScrollController();
    await tester
        .pumpWidget(_app(controller, isLoading: false, horizontal: horizontal));
    await tester.pumpAndSettle();
    horizontal.jumpTo(80);
    await tester.pump();
    expect(find.text('value 0').hitTestable(), findsOneWidget);
    final header = tester.getTopLeft(find.text('Col 2'));

    await tester
        .pumpWidget(_app(controller, isLoading: true, horizontal: horizontal));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('value 0').hitTestable(), findsNothing);
    expect(
      tester
          .widget<AppGridSkeletonRows>(find.byType(AppGridSkeletonRows))
          .horizontalOffset,
      80,
    );
    expect(tester.getTopLeft(find.text('Col 2')), header);

    await tester
        .pumpWidget(_app(controller, isLoading: false, horizontal: horizontal));
    await tester.pumpAndSettle();
    expect(horizontal.offset, 80);
    expect(find.text('value 0').hitTestable(), findsOneWidget);
    controller.dispose();
    horizontal.dispose();
  });

  testWidgets('holds still when animations are disabled', (tester) async {
    final controller = _controller();
    await tester.pumpWidget(
        _app(controller, isLoading: true, disableAnimations: true));
    // Would time out if the pulse kept running.
    await tester.pumpAndSettle();
    expect(find.byType(AppGridSkeletonRows), findsOneWidget);
    controller.dispose();
  });

  testWidgets('works in compact mode', (tester) async {
    final controller = _controller()..setCompactMode(true);
    await tester.pumpWidget(_app(controller, isLoading: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.byType(AppGridSkeletonRows), findsOneWidget);
    controller.dispose();
  });

  testWidgets('overlay stays the default', (tester) async {
    final controller = _controller();
    await tester.pumpWidget(
        _app(controller, isLoading: true, mode: AppGridLoadingMode.overlay));
    await tester.pump();
    expect(find.byType(AppGridLoadingOverlay), findsOneWidget);
    expect(find.byType(AppGridSkeletonRows), findsNothing);
    controller.dispose();
  });

  testWidgets('toggles without errors while the scrollbars show',
      (tester) async {
    final controller = _controller(rows: 40);
    Widget app(bool isLoading) => MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 400,
              height: 300,
              child: AppGrid<Row>(
                controller: controller,
                isLoading: isLoading,
                loadingMode: AppGridLoadingMode.skeleton,
                style: const AppGridStyle(
                  scrollbarVisibility: AppGridScrollbarVisibility.always,
                  showHorizontalScrollbar: true,
                  showVerticalScrollbar: true,
                ),
              ),
            ),
          ),
        );

    for (final isLoading in [false, true, false, true]) {
      await tester.pumpWidget(app(isLoading));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    }

    // Rows cleared by the load, then filled by the reply.
    controller.updateData([]);
    await tester.pump(const Duration(milliseconds: 300));
    controller.updateData([
      for (var i = 0; i < 40; i++) {'c0': 'new $i'},
    ]);
    await tester.pumpWidget(app(false));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('new 0'), findsOneWidget);
    controller.dispose();
  });

  testWidgets('leaves the footer blank while the skeleton shows',
      (tester) async {
    final controller = AppGridController<Row>(
      initialData: [
        {'v': 1},
      ],
      columns: [
        GridColumn(
          id: 'v',
          label: 'V',
          initialWidth: 100,
          footerBuilder: (context, rows) => Text('Total ${rows.length}'),
        ),
      ],
    );

    await tester.pumpWidget(_app(controller, isLoading: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Total 1'), findsNothing);

    await tester.pumpWidget(
      _app(controller, isLoading: true, mode: AppGridLoadingMode.overlay),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Total 1'), findsOneWidget);

    await tester.pumpWidget(_app(controller, isLoading: false));
    await tester.pumpAndSettle();
    expect(find.text('Total 1'), findsOneWidget);
    controller.dispose();
  });
}
