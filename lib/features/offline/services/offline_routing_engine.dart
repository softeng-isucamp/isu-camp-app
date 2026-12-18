library;

import 'dart:math' as math;
import 'dart:typed_data';

/// Offline port of the backend campus router (`server/app/utils/routing.py`).
///
/// It consumes the same `route_node` / `pathway` / `pathway_allowed_mode` /
/// `path_point` rows the backend reads and returns the same JSON shape, so
/// `WalkingRoute.fromJson` parses an offline route exactly like a live one.
/// Keep both implementations in step: a change to one needs the other.

const double _degToRad = math.pi / 180.0;
const double _halfDegToRad = math.pi / 360.0;
const double _earthDiameter = 6371000.0 * 2.0;
const double _metersPerDegLat = 6371000.0 * math.pi / 180.0;
const double _snapLimitMeters = 200.0;
const double _snapPruneEpsilon = 1e-6;

const Map<String, double> _shadePenalties = {
  'fully shaded': 0,
  'mostly shaded': .25,
  'partial shade': .5,
  'unshaded': 1,
  'unknown': 1,
};

/// Nominal campus travel estimates in meters/minute, not live traffic speeds.
const Map<String, double> _modeSpeeds = {
  'walking': 80,
  'car': 350,
  'motorcycle': 450,
  'bicycle': 220,
};

const Map<String, String> _modeLabels = {
  'walking': 'Walking',
  'car': 'Car',
  'motorcycle': 'Motorcycle',
  'bicycle': 'Bicycle',
};

const Map<String, String> _modeAliases = {
  'walking': 'walking',
  'walk': 'walking',
  'pedestrian': 'walking',
  'car': 'car',
  'motorcycle': 'motorcycle',
  'motorbike': 'motorcycle',
  'motor': 'motorcycle',
  'bicycle': 'bicycle',
  'bike': 'bicycle',
  'cycling': 'bicycle',
  'vehicle': 'vehicle',
};

const int _modeBitWalking = 1 << 0;
const int _modeBitCar = 1 << 1;
const int _modeBitMotorcycle = 1 << 2;
const int _modeBitBicycle = 1 << 3;
const int _modeBitVehicle = _modeBitCar | _modeBitMotorcycle | _modeBitBicycle;

const Map<String, int> _modeBits = {
  'walking': _modeBitWalking,
  'car': _modeBitCar,
  'motorcycle': _modeBitMotorcycle,
  'bicycle': _modeBitBicycle,
};

const Map<String, int> _aliasModeBits = {
  'walking': _modeBitWalking,
  'walk': _modeBitWalking,
  'pedestrian': _modeBitWalking,
  'car': _modeBitCar,
  'motorcycle': _modeBitMotorcycle,
  'motorbike': _modeBitMotorcycle,
  'motor': _modeBitMotorcycle,
  'bicycle': _modeBitBicycle,
  'bike': _modeBitBicycle,
  'cycling': _modeBitBicycle,
  'vehicle': _modeBitVehicle,
};

const Set<String> _mainGateNames = {
  'gate',
  'main gate',
  'isu main gate',
};

final RegExp _directionSep = RegExp(r'[\s_-]+');

class OfflineRoutingException implements Exception {
  final String message;
  const OfflineRoutingException(this.message);

  @override
  String toString() => message;
}

/// The current admin dataset uses Vehicle as an umbrella for wheeled modes.
/// Specific car/motorcycle/bicycle labels remain specific when provided.
bool pathwayAllowsMode(Object? value, String mode) {
  final label = _modeAliases[(value?.toString() ?? '').trim().toLowerCase()];
  return label == mode ||
      (label == 'vehicle' &&
          (mode == 'car' || mode == 'motorcycle' || mode == 'bicycle'));
}

double _meters(double lat1Deg, double lng1Deg, double lat2Deg, double lng2Deg) {
  final lat1 = lat1Deg * _degToRad;
  final lat2 = lat2Deg * _degToRad;
  final sLat = math.sin((lat2 - lat1) * 0.5);
  final sLng = math.sin((lng2Deg - lng1Deg) * _halfDegToRad);
  final h = sLat * sLat + math.cos(lat1) * math.cos(lat2) * sLng * sLng;
  return _earthDiameter * math.asin(math.min(1.0, math.sqrt(h)));
}

double metersBetween(List<double> a, List<double> b) =>
    _meters(a[0], a[1], b[0], b[1]);

List<double>? parseCoordinate(Object? latitude, Object? longitude) {
  final lat = latitude is num
      ? latitude.toDouble()
      : double.tryParse(latitude?.toString() ?? '');
  final lng = longitude is num
      ? longitude.toDouble()
      : double.tryParse(longitude?.toString() ?? '');
  if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) return null;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  return [lat, lng];
}

class _Projection {
  final double distance;
  final List<double> point;
  final List<List<double>> remaining;
  const _Projection(this.distance, this.point, this.remaining);
}

/// Closest point on [geometry] to [position], plus the path still ahead of it.
_Projection? projectOnPath(List<double> position, List<List<double>> geometry) {
  final posLat = position[0];
  final posLng = position[1];
  final scale = math.cos(posLat * _degToRad);
  final cosPosLat = scale < 0.0 ? 0.0 : scale;
  var bestH = double.infinity;
  var bestIndex = -1;
  var bestLat = 0.0;
  var bestLng = 0.0;

  for (var index = 0; index < geometry.length - 1; index++) {
    final a = geometry[index];
    final b = geometry[index + 1];
    final aLat = a[0];
    final aLng = a[1];
    final dLng = b[1] - aLng;
    final dx = dLng * scale;
    final dy = b[0] - aLat;
    final px = (posLng - aLng) * scale;
    final py = posLat - aLat;
    final square = dx * dx + dy * dy;
    double fraction;
    if (square == 0.0) {
      fraction = 0.0;
    } else {
      final raw = (px * dx + py * dy) / square;
      fraction = raw < 0.0 ? 0.0 : (raw > 1.0 ? 1.0 : raw);
    }
    final ptLat = aLat + dy * fraction;
    final ptLng = aLng + dLng * fraction;
    final sLat = math.sin((ptLat - posLat) * _halfDegToRad);
    final sLng = math.sin((ptLng - posLng) * _halfDegToRad);
    final h =
        sLat * sLat + cosPosLat * math.cos(ptLat * _degToRad) * sLng * sLng;
    if (h < bestH) {
      bestH = h;
      bestIndex = index;
      bestLat = ptLat;
      bestLng = ptLng;
    }
  }
  if (bestIndex == -1) return null;
  final distance = _earthDiameter * math.asin(math.min(1.0, math.sqrt(bestH)));
  final point = [bestLat, bestLng];
  final remaining = <List<double>>[
    point,
    for (var i = bestIndex + 1; i < geometry.length; i++)
      List<double>.of(geometry[i]),
  ];
  return _Projection(distance, point, remaining);
}

String _text(Object? value) => (value?.toString() ?? '').trim().toLowerCase();

double _pathLengthFlat(Float64List pts) {
  var total = 0.0;
  for (var i = 0; i < pts.length - 2; i += 2) {
    total += _meters(pts[i], pts[i + 1], pts[i + 2], pts[i + 3]);
  }
  return total;
}

class _RawNode {
  final double lat;
  final double lng;
  final String? buildingId;
  final bool isEntrance;
  final bool isMainGate;
  final Object? startNodeName;

  const _RawNode({
    required this.lat,
    required this.lng,
    required this.buildingId,
    required this.isEntrance,
    required this.isMainGate,
    required this.startNodeName,
  });
}

class _SeqPoint {
  final int seqNo;
  final double lat;
  final double lng;
  const _SeqPoint(this.seqNo, this.lat, this.lng);
}

class _PendingPathway {
  final String pathwayId;
  final int sourceIdx;
  final int targetIdx;
  final int modeMask;
  final bool twoWay;
  final double penalty;
  final String name;

  const _PendingPathway({
    required this.pathwayId,
    required this.sourceIdx,
    required this.targetIdx,
    required this.modeMask,
    required this.twoWay,
    required this.penalty,
    required this.name,
  });
}

class _BasePathway {
  final String pathwayId;
  final int sourceIdx;
  final int targetIdx;
  final int modeMask;
  final bool twoWay;
  final String name;
  final double distanceMeters;
  final double penalty;
  final double shadedWeight;
  final Float64List forwardPoints;
  final Float64List? reversePoints;
  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;
  final double minCosLat;

  const _BasePathway({
    required this.pathwayId,
    required this.sourceIdx,
    required this.targetIdx,
    required this.modeMask,
    required this.twoWay,
    required this.name,
    required this.distanceMeters,
    required this.penalty,
    required this.shadedWeight,
    required this.forwardPoints,
    required this.reversePoints,
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
    required this.minCosLat,
  });
}

class _CompiledEdge {
  final int targetIdx;
  final String pathwayId;
  final String name;
  final double distanceMeters;
  final double estimatedMinutes;
  final double penalty;
  final double shadedWeight;
  final Float64List points;
  final double minLat;
  final double maxLat;
  final double minLng;
  final double maxLng;
  final double minCosLat;

  const _CompiledEdge({
    required this.targetIdx,
    required this.pathwayId,
    required this.name,
    required this.distanceMeters,
    required this.estimatedMinutes,
    required this.penalty,
    required this.shadedWeight,
    required this.points,
    required this.minLat,
    required this.maxLat,
    required this.minLng,
    required this.maxLng,
    required this.minCosLat,
  });
}

class _CompiledModeGraph {
  final List<List<_CompiledEdge>> adjacency;
  final List<_CompiledEdge> allEdges;
  final Map<String, List<_CompiledEdge>> edgesByPathwayId;

  const _CompiledModeGraph({
    required this.adjacency,
    required this.allEdges,
    required this.edgesByPathwayId,
  });
}

class _BaseGraph {
  final int nodeCount;
  final List<String> nodeIds;
  final Int32List nodeInsertionOrder;
  final Float64List nodeLat;
  final Float64List nodeLng;
  final List<Object?> startNodeNames;
  final Map<String, List<int>> buildingEntrances;
  final List<int> mainGateIndices;
  final List<_BasePathway> pathways;

  const _BaseGraph({
    required this.nodeCount,
    required this.nodeIds,
    required this.nodeInsertionOrder,
    required this.nodeLat,
    required this.nodeLng,
    required this.startNodeNames,
    required this.buildingEntrances,
    required this.mainGateIndices,
    required this.pathways,
  });

  factory _BaseGraph.fromJson(Map<String, dynamic> graph) {
    final rawNodes = graph['nodes'] as List<dynamic>? ?? const [];
    final rawPathways = graph['pathways'] as List<dynamic>? ?? const [];
    final rawModes = graph['modes'] as List<dynamic>? ?? const [];
    final rawPoints = graph['points'] as List<dynamic>? ?? const [];

    // Keep the last active valid-coordinate row per node_id, matching the
    // original map overwrite semantics without copying entire row maps.
    final nodeMap = <String, _RawNode>{};
    for (var i = 0; i < rawNodes.length; i++) {
      final row = rawNodes[i] as Map;
      if (_text(row['status']) != 'active') continue;
      final latRaw = row['latitude'];
      final lngRaw = row['longitude'];
      final lat = latRaw is num
          ? latRaw.toDouble()
          : double.tryParse(latRaw?.toString() ?? '');
      final lng = lngRaw is num
          ? lngRaw.toDouble()
          : double.tryParse(lngRaw?.toString() ?? '');
      if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) {
        continue;
      }
      if (lat < -90 || lat > 90 || lng < -180 || lng > 180) continue;
      final buildingRaw = row['building_id'];
      nodeMap[row['node_id'].toString()] = _RawNode(
        lat: lat,
        lng: lng,
        buildingId: buildingRaw?.toString(),
        isEntrance: _text(row['node_type']) == 'entrance',
        isMainGate: _mainGateNames.contains(_text(row['name'])),
        startNodeName:
            row['name'] ?? row['node_name'] ?? 'Route starting point',
      );
    }

    // Sorting nodeIds lexicographically ensures dense indices 0..N-1 preserve
    // exact String.compareTo tie-breaking order in Dijkstra.
    final nodeIds = nodeMap.keys.toList()..sort();
    final nodeCount = nodeIds.length;
    final nodeIndex = <String, int>{};
    final nodeLat = Float64List(nodeCount);
    final nodeLng = Float64List(nodeCount);
    final startNodeNames = List<Object?>.filled(nodeCount, null);
    final buildingEntrances = <String, List<int>>{};
    final mainGateIndices = <int>[];

    for (var idx = 0; idx < nodeCount; idx++) {
      final id = nodeIds[idx];
      final node = nodeMap[id]!;
      nodeIndex[id] = idx;
      nodeLat[idx] = node.lat;
      nodeLng[idx] = node.lng;
      startNodeNames[idx] = node.startNodeName;
      if (node.isEntrance && node.buildingId != null) {
        buildingEntrances.putIfAbsent(node.buildingId!, () => []).add(idx);
      }
      if (node.isMainGate) {
        mainGateIndices.add(idx);
      }
    }

    // Preserve rawNodes insertion order for currentLocation tie-breaking parity
    // with Python's dict iteration order.
    final nodeInsertionOrder = Int32List(nodeCount);
    var insertPos = 0;
    for (final id in nodeMap.keys) {
      nodeInsertionOrder[insertPos++] = nodeIndex[id]!;
    }

    // Aggregate allowed transport mode bitmasks per pathway_id.
    final pathwayModeMask = <String, int>{};
    for (var i = 0; i < rawModes.length; i++) {
      final row = rawModes[i] as Map;
      final bit = _aliasModeBits[_text(row['mode'])];
      if (bit == null) continue;
      final pid = row['pathway_id'].toString();
      pathwayModeMask[pid] = (pathwayModeMask[pid] ?? 0) | bit;
    }

    // First pass over pathways so we only parse/sort points for valid pathways.
    final pending = <_PendingPathway>[];
    final validPathwayIds = <String>{};
    for (var i = 0; i < rawPathways.length; i++) {
      final row = rawPathways[i] as Map;
      if (_text(row['status']) != 'active') continue;
      final pid = row['pathway_id'].toString();
      final mask = pathwayModeMask[pid] ?? 0;
      if (mask == 0) continue;
      final sourceIdx = nodeIndex[row['source_node_id'].toString()];
      final targetIdx = nodeIndex[row['destination_node_id'].toString()];
      if (sourceIdx == null || targetIdx == null) continue;
      // Direction labels may use spaces, underscores, or hyphens in the table.
      final direction = _text(row['direction']).replaceAll(_directionSep, '');
      if (direction != 'oneway' && direction != 'twoway') continue;
      validPathwayIds.add(pid);
      pending.add(_PendingPathway(
        pathwayId: pid,
        sourceIdx: sourceIdx,
        targetIdx: targetIdx,
        modeMask: mask,
        twoWay: direction == 'twoway',
        penalty: _shadePenalties[_text(row['shade'])] ?? 1,
        name: (row['name'] as String?) ?? 'Campus pathway',
      ));
    }

    final shapes = <String, List<_SeqPoint>>{};
    for (var i = 0; i < rawPoints.length; i++) {
      final row = rawPoints[i] as Map;
      if (_text(row['status']) != 'active') continue;
      final pid = row['pathway_id'].toString();
      if (!validPathwayIds.contains(pid)) continue;
      final latRaw = row['latitude'];
      final lngRaw = row['longitude'];
      final lat = latRaw is num
          ? latRaw.toDouble()
          : double.tryParse(latRaw?.toString() ?? '');
      final lng = lngRaw is num
          ? lngRaw.toDouble()
          : double.tryParse(lngRaw?.toString() ?? '');
      if (lat == null || lng == null || !lat.isFinite || !lng.isFinite) {
        continue;
      }
      if (lat < -90 || lat > 90 || lng < -180 || lng > 180) continue;
      shapes
          .putIfAbsent(pid, () => [])
          .add(_SeqPoint((row['sequence_no'] as num).toInt(), lat, lng));
    }

    final pathways = <_BasePathway>[];
    final scratchCoords = <double>[];
    for (var i = 0; i < pending.length; i++) {
      final p = pending[i];
      final startLat = nodeLat[p.sourceIdx];
      final startLng = nodeLng[p.sourceIdx];
      final endLat = nodeLat[p.targetIdx];
      final endLng = nodeLng[p.targetIdx];
      final shape = shapes[p.pathwayId];

      Float64List forwardPoints;
      double length;
      double minLat;
      double maxLat;
      double minLng;
      double maxLng;

      if (shape == null || shape.isEmpty) {
        if (startLat == endLat && startLng == endLng) continue;
        length = _meters(startLat, startLng, endLat, endLng);
        if (length <= 0) continue;
        forwardPoints = Float64List(4)
          ..[0] = startLat
          ..[1] = startLng
          ..[2] = endLat
          ..[3] = endLng;
        minLat = startLat < endLat ? startLat : endLat;
        maxLat = startLat > endLat ? startLat : endLat;
        minLng = startLng < endLng ? startLng : endLng;
        maxLng = startLng > endLng ? startLng : endLng;
      } else {
        if (shape.length > 1) {
          shape.sort((a, b) => a.seqNo.compareTo(b.seqNo));
        }
        final first = shape.first;
        final last = shape.last;
        final reverseShape = _meters(startLat, startLng, last.lat, last.lng) +
                _meters(endLat, endLng, first.lat, first.lng) <
            _meters(startLat, startLng, first.lat, first.lng) +
                _meters(endLat, endLng, last.lat, last.lng);

        scratchCoords.clear();
        scratchCoords
          ..add(startLat)
          ..add(startLng);
        var prevLat = startLat;
        var prevLng = startLng;
        if (reverseShape) {
          for (var j = shape.length - 1; j >= 0; j--) {
            final pt = shape[j];
            if (pt.lat != prevLat || pt.lng != prevLng) {
              scratchCoords
                ..add(pt.lat)
                ..add(pt.lng);
              prevLat = pt.lat;
              prevLng = pt.lng;
            }
          }
        } else {
          for (var j = 0; j < shape.length; j++) {
            final pt = shape[j];
            if (pt.lat != prevLat || pt.lng != prevLng) {
              scratchCoords
                ..add(pt.lat)
                ..add(pt.lng);
              prevLat = pt.lat;
              prevLng = pt.lng;
            }
          }
        }
        if (endLat != prevLat || endLng != prevLng) {
          scratchCoords
            ..add(endLat)
            ..add(endLng);
        }

        final coordLen = scratchCoords.length;
        if (coordLen < 4) continue;
        forwardPoints = Float64List(coordLen);
        minLat = scratchCoords[0];
        maxLat = minLat;
        minLng = scratchCoords[1];
        maxLng = minLng;
        for (var j = 0; j < coordLen; j += 2) {
          final lat = scratchCoords[j];
          final lng = scratchCoords[j + 1];
          forwardPoints[j] = lat;
          forwardPoints[j + 1] = lng;
          if (lat < minLat) minLat = lat;
          if (lat > maxLat) maxLat = lat;
          if (lng < minLng) minLng = lng;
          if (lng > maxLng) maxLng = lng;
        }
        length = _pathLengthFlat(forwardPoints);
        if (length <= 0) continue;
      }

      Float64List? reversePoints;
      if (p.twoWay) {
        final len = forwardPoints.length;
        reversePoints = Float64List(len);
        for (var j = 0; j < len; j += 2) {
          final rev = len - 2 - j;
          reversePoints[j] = forwardPoints[rev];
          reversePoints[j + 1] = forwardPoints[rev + 1];
        }
      }

      // Cosine is concave on [-90, 90] deg, so its minimum over [minLat, maxLat]
      // is always attained at one of the endpoints.
      final c1 = math.cos(minLat * _degToRad);
      final c2 = math.cos(maxLat * _degToRad);
      final rawMinCos = c1 < c2 ? c1 : c2;

      pathways.add(_BasePathway(
        pathwayId: p.pathwayId,
        sourceIdx: p.sourceIdx,
        targetIdx: p.targetIdx,
        modeMask: p.modeMask,
        twoWay: p.twoWay,
        name: p.name,
        distanceMeters: length,
        penalty: p.penalty,
        shadedWeight: length * (1.0 + p.penalty),
        forwardPoints: forwardPoints,
        reversePoints: reversePoints,
        minLat: minLat,
        maxLat: maxLat,
        minLng: minLng,
        maxLng: maxLng,
        minCosLat: rawMinCos < 0.0 ? 0.0 : rawMinCos,
      ));
    }

    return _BaseGraph(
      nodeCount: nodeCount,
      nodeIds: nodeIds,
      nodeInsertionOrder: nodeInsertionOrder,
      nodeLat: nodeLat,
      nodeLng: nodeLng,
      startNodeNames: startNodeNames,
      buildingEntrances: buildingEntrances,
      mainGateIndices: mainGateIndices,
      pathways: pathways,
    );
  }

  _CompiledModeGraph compileMode(String mode, double speed) {
    final modeBit = _modeBits[mode]!;
    final adjacency = List<List<_CompiledEdge>>.generate(
      nodeCount,
      (_) => <_CompiledEdge>[],
      growable: false,
    );
    final edgesByPathwayId = <String, List<_CompiledEdge>>{};

    for (var i = 0; i < pathways.length; i++) {
      final p = pathways[i];
      if ((p.modeMask & modeBit) == 0) continue;
      final minutes = p.distanceMeters / speed;
      final fwd = _CompiledEdge(
        targetIdx: p.targetIdx,
        pathwayId: p.pathwayId,
        name: p.name,
        distanceMeters: p.distanceMeters,
        estimatedMinutes: minutes,
        penalty: p.penalty,
        shadedWeight: p.shadedWeight,
        points: p.forwardPoints,
        minLat: p.minLat,
        maxLat: p.maxLat,
        minLng: p.minLng,
        maxLng: p.maxLng,
        minCosLat: p.minCosLat,
      );
      adjacency[p.sourceIdx].add(fwd);
      if (p.twoWay) {
        final rev = _CompiledEdge(
          targetIdx: p.sourceIdx,
          pathwayId: p.pathwayId,
          name: p.name,
          distanceMeters: p.distanceMeters,
          estimatedMinutes: minutes,
          penalty: p.penalty,
          shadedWeight: p.shadedWeight,
          points: p.reversePoints!,
          minLat: p.minLat,
          maxLat: p.maxLat,
          minLng: p.minLng,
          maxLng: p.maxLng,
          minCosLat: p.minCosLat,
        );
        adjacency[p.targetIdx].add(rev);
      }
    }

    // Populate flat edge list in rawNodes insertion order to match Python's
    // dict iteration order for currentLocation tie-breaking.
    final allEdges = <_CompiledEdge>[];
    for (var k = 0; k < nodeCount; k++) {
      final src = nodeInsertionOrder[k];
      final outgoing = adjacency[src];
      for (var j = 0; j < outgoing.length; j++) {
        final edge = outgoing[j];
        allEdges.add(edge);
        edgesByPathwayId.putIfAbsent(edge.pathwayId, () => []).add(edge);
      }
    }

    return _CompiledModeGraph(
      adjacency: adjacency,
      allEdges: allEdges,
      edgesByPathwayId: edgesByPathwayId,
    );
  }
}

/// Flat typed-data binary min-heap with zero allocations per push/pop.
class _MinHeap {
  _MinHeap(int initialCapacity)
      : _costs = Float64List(initialCapacity),
        _nodes = Int32List(initialCapacity);

  Float64List _costs;
  Int32List _nodes;
  int _size = 0;
  double poppedCost = 0.0;
  int poppedNode = 0;

  bool get isEmpty => _size == 0;

  void clear() {
    _size = 0;
  }

  void add(double cost, int node) {
    var idx = _size;
    if (idx == _costs.length) {
      final nextCap = idx * 2;
      final nextCosts = Float64List(nextCap)..setRange(0, idx, _costs);
      final nextNodes = Int32List(nextCap)..setRange(0, idx, _nodes);
      _costs = nextCosts;
      _nodes = nextNodes;
    }
    _size = idx + 1;
    while (idx > 0) {
      final parent = (idx - 1) >> 1;
      final pCost = _costs[parent];
      final pNode = _nodes[parent];
      if (cost > pCost || (cost == pCost && node >= pNode)) break;
      _costs[idx] = pCost;
      _nodes[idx] = pNode;
      idx = parent;
    }
    _costs[idx] = cost;
    _nodes[idx] = node;
  }

  void pop() {
    poppedCost = _costs[0];
    poppedNode = _nodes[0];
    final size = --_size;
    if (size == 0) return;
    final lastCost = _costs[size];
    final lastNode = _nodes[size];
    var parent = 0;
    final half = size >> 1;
    while (parent < half) {
      var child = (parent << 1) + 1;
      var cCost = _costs[child];
      var cNode = _nodes[child];
      final right = child + 1;
      if (right < size) {
        final rCost = _costs[right];
        final rNode = _nodes[right];
        if (rCost < cCost || (rCost == cCost && rNode < cNode)) {
          child = right;
          cCost = rCost;
          cNode = rNode;
        }
      }
      if (lastCost < cCost || (lastCost == cCost && lastNode <= cNode)) break;
      _costs[parent] = cCost;
      _nodes[parent] = cNode;
      parent = child;
    }
    _costs[parent] = lastCost;
    _nodes[parent] = lastNode;
  }
}

class OfflineRoutingEngine {
  /// [graph] is the `graph` object of a downloaded offline bundle.
  OfflineRoutingEngine(Map<String, dynamic> graph)
      : _base = _BaseGraph.fromJson(graph) {
    final capacity = _base.nodeCount + 1; // +1 reserved for __current_location__
    _dist = Float64List(capacity);
    _seen = Int32List(capacity);
    _prevNode = Int32List(capacity);
    _prevEdge = List<_CompiledEdge?>.filled(capacity, null);
    _targetStamp = Int32List(capacity);
    _heap = _MinHeap(capacity < 32 ? 32 : capacity);
  }

  final _BaseGraph _base;
  final Map<String, _CompiledModeGraph> _modeCache = {};

  late final Float64List _dist;
  late final Int32List _seen;
  late final Int32List _prevNode;
  late final List<_CompiledEdge?> _prevEdge;
  late final Int32List _targetStamp;
  late final _MinHeap _heap;
  final List<_CompiledEdge> _scratchEdges = [];
  int _stamp = 0;
  int _targetGen = 0;

  // Scratch output fields for _projectEdgeClosest (avoids per-edge allocation).
  double _projBestH = double.infinity;
  int _projBestSeg = -1;
  double _projBestLat = 0.0;
  double _projBestLng = 0.0;

  int _nextStamp() {
    if (_stamp >= 0x7FFFFFF0) {
      _seen.fillRange(0, _seen.length, 0);
      _stamp = 0;
    }
    return ++_stamp;
  }

  int _nextTargetGen() {
    if (_targetGen >= 0x7FFFFFF0) {
      _targetStamp.fillRange(0, _targetStamp.length, 0);
      _targetGen = 0;
    }
    return ++_targetGen;
  }

  void _projectEdgeClosest(
    double posLat,
    double posLng,
    double scale,
    double cosPosLat,
    Float64List pts,
  ) {
    var bestH = double.infinity;
    var bestSeg = -1;
    var bestLat = 0.0;
    var bestLng = 0.0;
    for (var i = 0; i < pts.length - 2; i += 2) {
      final aLat = pts[i];
      final aLng = pts[i + 1];
      final dLng = pts[i + 3] - aLng;
      final dx = dLng * scale;
      final dy = pts[i + 2] - aLat;
      final px = (posLng - aLng) * scale;
      final py = posLat - aLat;
      final square = dx * dx + dy * dy;
      double fraction;
      if (square == 0.0) {
        fraction = 0.0;
      } else {
        final raw = (px * dx + py * dy) / square;
        fraction = raw < 0.0 ? 0.0 : (raw > 1.0 ? 1.0 : raw);
      }
      final ptLat = aLat + dy * fraction;
      final ptLng = aLng + dLng * fraction;
      final sLat = math.sin((ptLat - posLat) * _halfDegToRad);
      final sLng = math.sin((ptLng - posLng) * _halfDegToRad);
      final h =
          sLat * sLat + cosPosLat * math.cos(ptLat * _degToRad) * sLng * sLng;
      if (h < bestH) {
        bestH = h;
        bestSeg = i;
        bestLat = ptLat;
        bestLng = ptLng;
      }
    }
    _projBestH = bestH;
    _projBestSeg = bestSeg;
    _projBestLat = bestLat;
    _projBestLng = bestLng;
  }

  /// Returns `{'routes': [shortest, comfortableShaded]}` in the backend's shape.
  Map<String, dynamic> routes(Map<String, dynamic> request) {
    final mode = (request['mode'] as String?) ?? 'walking';
    final speed = _modeSpeeds[mode];
    if (speed == null) {
      throw const OfflineRoutingException('Unsupported transport mode.');
    }
    final label = _modeLabels[mode]!;
    final compiled =
        _modeCache[mode] ??= _base.compileMode(mode, speed);

    final destinationId = request['destinationBuildingId'].toString();
    final targets = _base.buildingEntrances[destinationId];
    if (targets == null || targets.isEmpty) {
      throw const OfflineRoutingException(
          'This building has no active entrance linked to the routing network.');
    }

    final origin = request['origin'] as Map;
    final kind = origin['type'] as String?;

    List<int> starts;
    List<_CompiledEdge>? virtualStartEdges;
    var virtualStartLat = 0.0;
    var virtualStartLng = 0.0;
    String? virtualStartName;

    if (kind == 'campusLocation') {
      final originBuilding = origin['buildingId'].toString();
      final buildingStarts = _base.buildingEntrances[originBuilding];
      if (buildingStarts == null || buildingStarts.isEmpty) {
        throw const OfflineRoutingException(
            'The starting building has no active entrance linked to the routing network.');
      }
      starts = buildingStarts;
    } else if (kind == 'mainGate') {
      if (_base.mainGateIndices.length != 1) {
        throw const OfflineRoutingException(
            'A route from the main gate is unavailable.');
      }
      starts = _base.mainGateIndices;
    } else {
      final latRaw = origin['latitude'];
      final lngRaw = origin['longitude'];
      final posLat = latRaw is num
          ? latRaw.toDouble()
          : double.tryParse(latRaw?.toString() ?? '');
      final posLng = lngRaw is num
          ? lngRaw.toDouble()
          : double.tryParse(lngRaw?.toString() ?? '');
      final allEdges = compiled.allEdges;
      if (posLat == null ||
          posLng == null ||
          !posLat.isFinite ||
          !posLng.isFinite ||
          posLat < -90 ||
          posLat > 90 ||
          posLng < -180 ||
          posLng > 180 ||
          allEdges.isEmpty) {
        throw OfflineRoutingException(
            'No starting point is available for this ${label.toLowerCase()} route.');
      }

      final scale = math.cos(posLat * _degToRad);
      final cosPosLat = scale < 0.0 ? 0.0 : scale;
      var bestDist = double.infinity;
      _CompiledEdge? bestEdge;
      var bestSeg = -1;
      var bestLat = 0.0;
      var bestLng = 0.0;

      // Bounding-box pruning starts at 200 m (+ epsilon) and tightens as
      // closer pathways are found.
      var limitMeters = _snapLimitMeters + _snapPruneEpsilon;
      var maxDLat = limitMeters / _metersPerDegLat;
      var sLimit = math.sin(limitMeters / _earthDiameter);
      var maxH = sLimit * sLimit;

      for (var i = 0; i < allEdges.length; i++) {
        final edge = allEdges[i];
        final dLat = posLat < edge.minLat
            ? edge.minLat - posLat
            : (posLat > edge.maxLat ? posLat - edge.maxLat : 0.0);
        if (dLat > maxDLat) continue;
        double dLng;
        if (posLng < edge.minLng) {
          final direct = edge.minLng - posLng;
          final wrap = (posLng + 360.0) - edge.maxLng;
          dLng = direct < wrap ? direct : wrap;
        } else if (posLng > edge.maxLng) {
          final direct = posLng - edge.maxLng;
          final wrap = (edge.minLng + 360.0) - posLng;
          dLng = direct < wrap ? direct : wrap;
        } else {
          dLng = 0.0;
        }
        if (dLat > 0.0 || dLng > 0.0) {
          final sLat = math.sin(dLat * _halfDegToRad);
          final sLng = math.sin(dLng * _halfDegToRad);
          if (sLat * sLat + cosPosLat * edge.minCosLat * sLng * sLng > maxH) {
            continue;
          }
        }

        _projectEdgeClosest(posLat, posLng, scale, cosPosLat, edge.points);
        if (_projBestH > maxH) continue;
        final dist =
            _earthDiameter * math.asin(math.min(1.0, math.sqrt(_projBestH)));
        if (dist < bestDist) {
          bestDist = dist;
          bestEdge = edge;
          bestSeg = _projBestSeg;
          bestLat = _projBestLat;
          bestLng = _projBestLng;
          if (dist == 0.0) break;
          if (dist < _snapLimitMeters) {
            limitMeters = dist + _snapPruneEpsilon;
            maxDLat = limitMeters / _metersPerDegLat;
            sLimit = math.sin(limitMeters / _earthDiameter);
            maxH = sLimit * sLimit;
          }
        }
      }

      if (bestEdge == null || bestDist > _snapLimitMeters) {
        throw OfflineRoutingException(
            'No permitted ${label.toLowerCase()} pathway within 200 m. Choose a campus building or the main gate.');
      }

      // Snap to a pathway interior without routing back to a distant node.
      // Only the directions already allowed by the dataset are connected.
      final samePathway = compiled.edgesByPathwayId[bestEdge.pathwayId]!;
      virtualStartEdges = <_CompiledEdge>[];
      for (var i = 0; i < samePathway.length; i++) {
        final edge = samePathway[i];
        int seg;
        double pLat;
        double pLng;
        if (identical(edge, bestEdge)) {
          seg = bestSeg;
          pLat = bestLat;
          pLng = bestLng;
        } else {
          _projectEdgeClosest(posLat, posLng, scale, cosPosLat, edge.points);
          seg = _projBestSeg;
          pLat = _projBestLat;
          pLng = _projBestLng;
        }
        final pts = edge.points;
        final tailStart = seg + 2;
        final remLen = 2 + (pts.length - tailStart);
        final remaining = Float64List(remLen);
        remaining[0] = pLat;
        remaining[1] = pLng;
        if (tailStart < pts.length) {
          remaining.setRange(2, remLen, pts, tailStart);
        }
        final length = _pathLengthFlat(remaining);
        virtualStartEdges.add(_CompiledEdge(
          targetIdx: edge.targetIdx,
          pathwayId: edge.pathwayId,
          name: edge.name,
          distanceMeters: length,
          estimatedMinutes: length / speed,
          penalty: edge.penalty,
          shadedWeight: length * (1.0 + edge.penalty),
          points: remaining,
          minLat: edge.minLat,
          maxLat: edge.maxLat,
          minLng: edge.minLng,
          maxLng: edge.maxLng,
          minCosLat: edge.minCosLat,
        ));
      }
      virtualStartLat = bestLat;
      virtualStartLng = bestLng;
      virtualStartName = bestEdge.name;
      starts = [_base.nodeCount];
    }

    final targetGen = _nextTargetGen();
    for (var i = 0; i < targets.length; i++) {
      _targetStamp[targets[i]] = targetGen;
    }

    return {
      'routes': [
        _solve(
          compiled.adjacency,
          starts,
          targetGen,
          mode,
          label,
          shaded: false,
          virtualStartEdges: virtualStartEdges,
          virtualStartLat: virtualStartLat,
          virtualStartLng: virtualStartLng,
          virtualStartName: virtualStartName,
        ),
        _solve(
          compiled.adjacency,
          starts,
          targetGen,
          mode,
          label,
          shaded: true,
          virtualStartEdges: virtualStartEdges,
          virtualStartLat: virtualStartLat,
          virtualStartLng: virtualStartLng,
          virtualStartName: virtualStartName,
        ),
      ]
    };
  }

  Map<String, dynamic> _solve(
    List<List<_CompiledEdge>> adjacency,
    List<int> starts,
    int targetGen,
    String mode,
    String label, {
    required bool shaded,
    List<_CompiledEdge>? virtualStartEdges,
    double virtualStartLat = 0.0,
    double virtualStartLng = 0.0,
    String? virtualStartName,
  }) {
    final stamp = _nextStamp();
    final seen = _seen;
    final dist = _dist;
    final prevNode = _prevNode;
    final prevEdge = _prevEdge;
    final targetStamp = _targetStamp;
    final heap = _heap..clear();
    final virtualStartIdx = _base.nodeCount;

    for (var i = 0; i < starts.length; i++) {
      final start = starts[i];
      seen[start] = stamp;
      dist[start] = 0.0;
      prevNode[start] = -1;
      heap.add(0.0, start);
    }

    var found = -1;
    while (!heap.isEmpty) {
      heap.pop();
      final cost = heap.poppedCost;
      final node = heap.poppedNode;
      if (cost != dist[node]) continue;
      if (targetStamp[node] == targetGen) {
        found = node;
        break;
      }
      final outgoing =
          node == virtualStartIdx ? virtualStartEdges! : adjacency[node];
      if (shaded) {
        for (var i = 0; i < outgoing.length; i++) {
          final edge = outgoing[i];
          final dest = edge.targetIdx;
          final updated = cost + edge.shadedWeight;
          if (seen[dest] != stamp || updated < dist[dest]) {
            seen[dest] = stamp;
            dist[dest] = updated;
            prevNode[dest] = node;
            prevEdge[dest] = edge;
            heap.add(updated, dest);
          }
        }
      } else {
        for (var i = 0; i < outgoing.length; i++) {
          final edge = outgoing[i];
          final dest = edge.targetIdx;
          final updated = cost + edge.distanceMeters;
          if (seen[dest] != stamp || updated < dist[dest]) {
            seen[dest] = stamp;
            dist[dest] = updated;
            prevNode[dest] = node;
            prevEdge[dest] = edge;
            heap.add(updated, dest);
          }
        }
      }
    }

    if (found == -1) {
      throw OfflineRoutingException(
          'No ${label.toLowerCase()} route to this building is available.');
    }

    final edgeList = _scratchEdges..clear();
    var cursor = found;
    while (prevNode[cursor] != -1) {
      edgeList.add(prevEdge[cursor]!);
      cursor = prevNode[cursor];
    }

    final isVirtualStart = cursor == virtualStartIdx;
    var lastLat = isVirtualStart ? virtualStartLat : _base.nodeLat[cursor];
    var lastLng = isVirtualStart ? virtualStartLng : _base.nodeLng[cursor];
    final routePoints = <List<double>>[
      [lastLat, lastLng]
    ];
    final pathwayIds = <String>[];
    final steps = <Map<String, dynamic>>[];
    var totalDistance = 0.0;
    var totalMinutes = 0.0;

    for (var i = edgeList.length - 1; i >= 0; i--) {
      final edge = edgeList[i];
      totalDistance += edge.distanceMeters;
      totalMinutes += edge.estimatedMinutes;
      pathwayIds.add(edge.pathwayId);
      final pts = edge.points;
      steps.add({
        'instruction': 'Follow ${edge.name}',
        'distanceMeters': edge.distanceMeters,
        'coordinate': [pts[0], pts[1]],
      });
      for (var j = 0; j < pts.length; j += 2) {
        final pLat = pts[j];
        final pLng = pts[j + 1];
        if (pLat != lastLat || pLng != lastLng) {
          routePoints.add([pLat, pLng]);
          lastLat = pLat;
          lastLng = pLng;
        }
      }
    }
    edgeList.clear();

    return {
      'type': shaded ? 'comfortableShaded' : 'shortest',
      'mode': mode,
      'distanceMeters': totalDistance,
      'estimatedMinutes': totalMinutes,
      'weightedCost': dist[found],
      'pathwayIds': pathwayIds,
      'pathPoints': routePoints,
      'startNodeId':
          isVirtualStart ? '__current_location__' : _base.nodeIds[cursor],
      'endNodeId': _base.nodeIds[found],
      'startNodeName': isVirtualStart
          ? (virtualStartName ?? 'Route starting point')
          : _base.startNodeNames[cursor],
      'steps': steps,
    };
  }
}
