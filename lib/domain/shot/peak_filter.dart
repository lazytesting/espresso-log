import 'dart:math';

import 'package:espresso_log/domain/shot/shot_graph_point.dart';

/// Removes large temporary upward peaks (up and back down) from a series of
/// points,
/// e.g. the weight of a cup that is placed on the scale just before it is
/// tared. This does not happen during a real shot.
///
/// A point is part of a peak when it lies above the lowest value before it
/// and above the lowest value after it. The peak height is measured against
/// the higher of those two levels. A peak needs at least one point that is
/// [minHeight] high and lasts at least [minDuration]. Its flanks (points that
/// are still above that level, e.g. a slow rise or fall) are part of the
/// peak, so no shoulder is left behind. All points of a peak are replaced by a
/// straight line between the points just before and just after it.
///
/// A run that has not come back down yet (at the end of the data) is not a
/// peak, nor is a step that stays up. Shorter or lower fluctuations are left
/// to other filters, e.g. [MedianFilter].
class PeakFilter {
  PeakFilter({required this.minDuration, required this.minHeight});

  final Duration minDuration;
  final double minHeight;

  /// Height above the base level from which a point belongs to the flank of a
  /// peak.
  static const _flankHeight = 1.0;

  List<ShotGraphPoint> apply(List<ShotGraphPoint> points) {
    final n = points.length;
    final result = List.of(points);
    if (n < 3) return result;

    // Lowest value strictly before / after each point.
    final lowestBefore = List<double>.filled(n, double.infinity);
    final lowestAfter = List<double>.filled(n, double.infinity);
    for (var i = 1; i < n; i++) {
      lowestBefore[i] = min(lowestBefore[i - 1], points[i - 1].value);
    }
    for (var i = n - 2; i >= 0; i--) {
      lowestAfter[i] = min(lowestAfter[i + 1], points[i + 1].value);
    }

    double height(int i) {
      if (i == 0 || i == n - 1) return double.negativeInfinity;
      return points[i].value - max(lowestBefore[i], lowestAfter[i]);
    }

    final flankHeight = min(_flankHeight, minHeight);
    var start = 0;
    while (start < n) {
      if (height(start) < flankHeight) {
        start++;
        continue;
      }
      var end = start;
      var peakHeight = height(start);
      while (end + 1 < n && height(end + 1) >= flankHeight) {
        end++;
        peakHeight = max(peakHeight, height(end));
      }

      final before = points[start - 1];
      final after = points[end + 1];
      final span = after.millisecond - before.millisecond;
      if (peakHeight >= minHeight && span >= minDuration.inMilliseconds) {
        for (var i = start; i <= end; i++) {
          final fraction = span == 0
              ? 0
              : (points[i].millisecond - before.millisecond) / span;
          result[i] = ShotGraphPoint(
            points[i].millisecond,
            before.value + (after.value - before.value) * fraction,
          );
        }
      }
      start = end + 1;
    }

    return result;
  }
}
