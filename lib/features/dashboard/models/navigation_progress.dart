import 'dart:math' as math;
import 'dart:typed_data';
import 'package:latlong2/latlong.dart';
import 'campus_models.dart';
import 'navigation_heading.dart';

const double _degToRad = math.pi / 180.0;

/// Precomputed local-tangent WGS84 polyline geometry and cumulative lengths.
///
/// Cached per [List<LatLng>] instance via [Expando] (keyed by identity with a
/// length check) so repeated live-navigation ticks avoid Vincenty math and
/// per-segment allocations.
class RoutePolylineMetrics {
  static final Expando<RoutePolylineMetrics> _cache =
      Expando<RoutePolylineMetrics>('RoutePolylineMetrics');

  final int pointCount;
  final double refLat;
  final double refLon;
  final double latScale;
  final double lonScale;
  final Float64List lat;
  final Float64List lon;
  final Float64List dx;
  final Float64List dy;
  final Float64List square;
  final Float64List cumulative;

  static const Distance _geodesicDistance = Distance();

  const RoutePolylineMetrics._({
    required this.pointCount,
    required this.refLat,
    required this.refLon,
    required this.latScale,
    required this.lonScale,
    required this.lat,
    required this.lon,
    required this.dx,
    required this.dy,
    required this.square,
    required this.cumulative,
  });

  double get totalMeters => cumulative[pointCount - 1];

  static RoutePolylineMetrics? of(List<LatLng> points) {
    final n = points.length;
    if (n == 0) return null;
    final cached = _cache[points];
    if (cached != null && cached.pointCount == n) return cached;
    final built = _build(points);
    _cache[points] = built;
    return built;
  }

  static RoutePolylineMetrics _build(List<LatLng> points) {
    final n = points.length;
    final refPoint = points[n >> 1];
    final refLat = refPoint.latitude;
    final refLon = refPoint.longitude;
    final refLatRad = refLat * _degToRad;
    final latScale = 111132.92 -
        559.82 * math.cos(2 * refLatRad) +
        1.175 * math.cos(4 * refLatRad) -
        0.0023 * math.cos(6 * refLatRad);
    final lonScale = 111412.84 * math.cos(refLatRad) -
        93.5 * math.cos(3 * refLatRad) +
        0.118 * math.cos(5 * refLatRad);

    final lat = Float64List(n);
    final lon = Float64List(n);
    final cumulative = Float64List(n);
    final segCount = n - 1;
    final dx = Float64List(segCount);
    final dy = Float64List(segCount);
    final square = Float64List(segCount);

    final first = points[0];
    lat[0] = first.latitude;
    lon[0] = first.longitude;
    cumulative[0] = 0.0;

    var total = 0.0;
    for (var i = 1; i < n; i++) {
      final p = points[i];
      final pLat = p.latitude;
      final pLon = p.longitude;
      lat[i] = pLat;
      lon[i] = pLon;
      final sdx = (pLon - lon[i - 1]) * lonScale;
      final sdy = (pLat - lat[i - 1]) * latScale;
      final sq = sdx * sdx + sdy * sdy;
      dx[i - 1] = sdx;
      dy[i - 1] = sdy;
      square[i - 1] = sq;
      total += math.sqrt(sq).roundToDouble();
      cumulative[i] = total;
    }

    return RoutePolylineMetrics._(
      pointCount: n,
      refLat: refLat,
      refLon: refLon,
      latScale: latScale,
      lonScale: lonScale,
      lat: lat,
      lon: lon,
      dx: dx,
      dy: dy,
      square: square,
      cumulative: cumulative,
    );
  }

  bool _isLocal(double latitude, double longitude) =>
      (latitude - refLat).abs() <= 1.0 && (longitude - refLon).abs() <= 1.0;

  /// Fast local-tangent WGS84 distance in meters matching `latlong2`'s
  /// `Distance()` integer-meter rounding across campus distances, with exact
  /// geodesic fallback for distant coordinates.
  double distanceBetween(LatLng a, LatLng b) {
    if (!_isLocal(a.latitude, a.longitude) ||
        !_isLocal(b.latitude, b.longitude)) {
      return _geodesicDistance(a, b);
    }
    final dLat = (b.latitude - a.latitude) * latScale;
    final dLon = (b.longitude - a.longitude) * lonScale;
    return math.sqrt(dLat * dLat + dLon * dLon).roundToDouble();
  }

  RouteProjection locate(LatLng position,
      {double fromMeters = 0, double toMeters = double.infinity}) {
    final n = pointCount;
    final total = cumulative[n - 1];
    if (fromMeters > toMeters) {
      return RouteProjection(0, double.infinity, total);
    }
    final posLat = position.latitude;
    final posLon = position.longitude;
    if (!_isLocal(posLat, posLon)) {
      return _locateGeodesic(position, fromMeters: fromMeters, toMeters: toMeters);
    }
    final latS = latScale;
    final lonS = lonScale;

    var along = 0.0;
    var awaySq = double.infinity;
    if (fromMeters <= 0) {
      final fx = (posLon - lon[0]) * lonS;
      final fy = (posLat - lat[0]) * latS;
      awaySq = fx * fx + fy * fy;
    }

    if (n > 1) {
      var i = 1;
      if (fromMeters > 0) {
        var lo = 1;
        var hi = n - 1;
        while (lo < hi) {
          final mid = (lo + hi) >> 1;
          if (cumulative[mid] < fromMeters) {
            lo = mid + 1;
          } else {
            hi = mid;
          }
        }
        i = lo;
      }

      for (; i < n; i++) {
        final start = cumulative[i - 1];
        if (start > toMeters) break;
        final end = cumulative[i];
        if (end < fromMeters) continue;

        final seg = i - 1;
        final length = end - start;
        final sq = square[seg];
        final sdx = dx[seg];
        final sdy = dy[seg];
        final px = (posLon - lon[seg]) * lonS;
        final py = (posLat - lat[seg]) * latS;
        final t = sq == 0
            ? 0.0
            : ((px * sdx + py * sdy) / sq).clamp(
                length == 0
                    ? 0.0
                    : ((fromMeters - start) / length).clamp(0.0, 1.0),
                length == 0
                    ? 1.0
                    : ((toMeters - start) / length).clamp(0.0, 1.0));
        final rx = px - sdx * t;
        final ry = py - sdy * t;
        final sepSq = rx * rx + ry * ry;
        if (sepSq < awaySq) {
          awaySq = sepSq;
          along = start + length * t;
        }
      }
    }

    final away =
        awaySq.isFinite ? math.sqrt(awaySq).roundToDouble() : double.infinity;
    return RouteProjection(along, away, total);
  }

  RouteProjection _locateGeodesic(LatLng position,
      {double fromMeters = 0, double toMeters = double.infinity}) {
    final n = pointCount;
    final total = cumulative[n - 1];
    var along = 0.0;
    var away = fromMeters <= 0
        ? _geodesicDistance(position, LatLng(lat[0], lon[0]))
        : double.infinity;
    final scale = math.cos(position.latitude * _degToRad);
    for (var i = 1; i < n; i++) {
      final start = cumulative[i - 1];
      if (start > toMeters) break;
      final end = cumulative[i];
      if (end < fromMeters) continue;
      final aLat = lat[i - 1];
      final aLon = lon[i - 1];
      final bLat = lat[i];
      final bLon = lon[i];
      final sdx = (bLon - aLon) * scale;
      final sdy = bLat - aLat;
      final px = (position.longitude - aLon) * scale;
      final py = position.latitude - aLat;
      final sq = sdx * sdx + sdy * sdy;
      final length = end - start;
      final t = sq == 0
          ? 0.0
          : ((px * sdx + py * sdy) / sq).clamp(
              length == 0
                  ? 0.0
                  : ((fromMeters - start) / length).clamp(0.0, 1.0),
              length == 0
                  ? 1.0
                  : ((toMeters - start) / length).clamp(0.0, 1.0));
      final projected = LatLng(aLat + sdy * t, aLon + (bLon - aLon) * t);
      final separation = _geodesicDistance(position, projected);
      if (separation < away) {
        away = separation;
        along = start + length * t;
      }
    }
    return RouteProjection(along, away, total);
  }

  /// Returns [points] trimmed from [walkedMeters] forward using binary search.
  List<LatLng> ahead(List<LatLng> points, double walkedMeters) {
    final n = pointCount;
    if (n == 0) return const [];
    if (walkedMeters.isNaN || walkedMeters <= 0) return points;
    if (n == 1 || walkedMeters >= cumulative[n - 1]) {
      return [points.last];
    }

    var lo = 1;
    var hi = n - 1;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (cumulative[mid] <= walkedMeters) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }

    final i = lo;
    final covered = cumulative[i - 1];
    final length = cumulative[i] - covered;
    final t = length == 0 ? 0.0 : (walkedMeters - covered) / length;
    final a = points[i - 1];
    final b = points[i];
    final remaining = n - i;
    final result = List<LatLng>.filled(remaining + 1, b, growable: true);
    result[0] = LatLng(
      a.latitude + (b.latitude - a.latitude) * t,
      a.longitude + (b.longitude - a.longitude) * t,
    );
    for (var j = 1; j < remaining; j++) {
      result[j + 1] = points[i + j];
    }
    return result;
  }
}

class _CachedRouteData {
  final int pointCount;
  final int stepCount;
  final RoutePolylineMetrics? metrics;
  final Float64List stepEnds;

  const _CachedRouteData(
    this.pointCount,
    this.stepCount,
    this.metrics,
    this.stepEnds,
  );
}

final Expando<_CachedRouteData> _routeCache =
    Expando<_CachedRouteData>('NavigationProgressRouteCache');

_CachedRouteData _cachedRouteFor(WalkingRoute route) {
  final points = route.points;
  final steps = route.steps;
  final existing = _routeCache[route];
  if (existing != null &&
      existing.pointCount == points.length &&
      existing.stepCount == steps.length) {
    return existing;
  }

  final metrics = RoutePolylineMetrics.of(points);
  final total = metrics?.totalMeters ?? 0.0;
  final stepEnds = Float64List(steps.length);
  for (var i = 0; i < steps.length; i++) {
    final nextCoord = i + 1 < steps.length ? steps[i + 1].coordinate : null;
    stepEnds[i] = nextCoord == null || metrics == null
        ? total
        : metrics.locate(nextCoord).alongMeters;
  }

  final built = _CachedRouteData(points.length, steps.length, metrics, stepEnds);
  _routeCache[route] = built;
  return built;
}

/// Projects GPS onto route segments, rather than jumping between map vertices.
class RouteProjection {
  final double alongMeters;
  final double awayMeters;
  final double totalMeters;
  const RouteProjection(this.alongMeters, this.awayMeters, this.totalMeters);

  /// Only route between [fromMeters] and [toMeters] along it is searched, so
  /// a nearby later leg can't be mistaken for the one the user is on.
  static RouteProjection locate(List<LatLng> points, LatLng position,
      {double fromMeters = 0, double toMeters = double.infinity}) {
    final metrics = RoutePolylineMetrics.of(points);
    if (metrics == null) return const RouteProjection(0, double.infinity, 0);
    return metrics.locate(position,
        fromMeters: fromMeters, toMeters: toMeters);
  }
}

class NavigationProgress {
  final double remainingMeters;
  final double remainingMinutes;
  final double fraction;
  final double offRouteMeters;
  final String instruction;
  final double instructionMeters;
  final bool arrived;

  const NavigationProgress(
      {required this.remainingMeters,
      required this.remainingMinutes,
      required this.fraction,
      required this.offRouteMeters,
      required this.instruction,
      required this.instructionMeters,
      required this.arrived});

  factory NavigationProgress.calculate(WalkingRoute route, LatLng position,
      {double accuracy = 10}) {
    final cached = _cachedRouteFor(route);
    final metrics = cached.metrics;
    final projection = metrics == null
        ? const RouteProjection(0, double.infinity, 0)
        : metrics.locate(position);
    final remaining =
        math.max(0.0, projection.totalMeters - projection.alongMeters);
    final accurate = accuracy.isFinite && accuracy >= 0 && accuracy <= 25;
    final arrived = accurate &&
        metrics != null &&
        metrics.distanceBetween(position, route.points.last) <= 15 &&
        remaining <= 20;
    final offRoute = projection.awayMeters > 30;
    var instruction = 'Continue to the building entrance';
    var instructionDistance = remaining;
    if (metrics != null &&
        projection.awayMeters > 15 &&
        projection.alongMeters < 5) {
      instruction = 'Join the highlighted path at ${route.startNodeName}';
      instructionDistance =
          metrics.distanceBetween(position, route.points.first);
    } else {
      final stepEnds = cached.stepEnds;
      for (var i = 0; i < route.steps.length; i++) {
        final step = route.steps[i];
        final next = i + 1 < route.steps.length ? route.steps[i + 1] : null;
        final end = stepEnds[i];
        if (projection.alongMeters < end - 3 || i == route.steps.length - 1) {
          instruction = step.instruction;
          instructionDistance = math.max(0.0, end - projection.alongMeters);
          if (next != null &&
              instructionDistance <= 25 &&
              next.coordinate != null &&
              step.coordinate != null) {
            final following = i + 2 < route.steps.length
                ? route.steps[i + 2].coordinate
                : route.points.last;
            final incoming =
                navigationBearing(step.coordinate!, next.coordinate!);
            final outgoing = following == null
                ? null
                : navigationBearing(next.coordinate!, following);
            if (incoming != null && outgoing != null) {
              final turn = (outgoing - incoming + 540) % 360 - 180;
              instruction =
                  '${turn.abs() < 30 ? 'Continue straight' : turn.abs() > 150 ? 'Turn around' : turn > 0 ? 'Turn right' : 'Turn left'}. ${next.instruction}';
            }
          }
          break;
        }
      }
    }
    final minutesPerMeter =
        projection.totalMeters > 0 && route.estimatedMinutes > 0
            ? route.estimatedMinutes / projection.totalMeters
            : 1 /
                (route.mode == TransportMode.car
                    ? 350
                    : route.mode == TransportMode.motorcycle
                        ? 450
                        : route.mode == TransportMode.bicycle
                            ? 220
                            : 80);
    return NavigationProgress(
      remainingMeters: arrived ? 0 : remaining + projection.awayMeters,
      remainingMinutes:
          arrived ? 0 : (remaining + projection.awayMeters) * minutesPerMeter,
      fraction: arrived
          ? 1
          : projection.totalMeters == 0
              ? 0
              : (projection.alongMeters / projection.totalMeters)
                  .clamp(0.0, 1.0),
      offRouteMeters: projection.awayMeters,
      instruction: offRoute ? 'You are away from the mapped path' : instruction,
      instructionMeters: instructionDistance,
      arrived: arrived,
    );
  }
}
