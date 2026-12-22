/// How [AppGrid] shows that it is loading.
enum AppGridLoadingMode {
  /// Covers the body with [AppGrid.loadingWidget], by default a spinner on a
  /// translucent barrier.
  overlay,

  /// Replaces the rows with placeholder rows that have a pulsing bar in every
  /// cell. The header, column widths and grid lines stay as they are, and
  /// values from an earlier load are not shown. Footer cells are left blank.
  skeleton,
}
