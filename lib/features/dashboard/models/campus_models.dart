import 'package:flutter/material.dart';
import 'package:latlong2/latlong.dart';

enum RoomCategory {
  room,
  laboratory,
  office,
  restroom,
  administrative,
  faculty,
  classroom,
  studyArea,
  facility,
  parking,
}

enum RouteType {
  shortest,
  comfortableShaded,
}

List<LatLng> _parseLatLngList(List<dynamic>? raw) =>
    raw == null || raw.isEmpty
        ? const <LatLng>[]
        : List<LatLng>.generate(
            raw.length,
            (i) {
              final point = raw[i] as List;
              return LatLng(
                (point[0] as num).toDouble(),
                (point[1] as num).toDouble(),
              );
            },
            growable: false,
          );

class WalkingRouteStep {
  final String instruction;
  final double distanceMeters;
  final LatLng? coordinate;

  const WalkingRouteStep({
    required this.instruction,
    required this.distanceMeters,
    required this.coordinate,
  });

  factory WalkingRouteStep.fromJson(Map<String, dynamic> json) {
    final rawCoordinate = json['coordinate'];
    LatLng? coordinate;
    if (rawCoordinate is List && rawCoordinate.length >= 2) {
      coordinate = LatLng(
        (rawCoordinate[0] as num).toDouble(),
        (rawCoordinate[1] as num).toDouble(),
      );
    }

    return WalkingRouteStep(
      instruction: json['instruction'] as String? ?? 'Follow the route',
      distanceMeters: (json['distanceMeters'] as num?)?.toDouble() ?? 0,
      coordinate: coordinate,
    );
  }

  String get distance => '${distanceMeters.round()} m';
}

class WalkingRoute {
  final TransportMode mode;
  final RouteType type;
  final double distanceMeters;
  final double estimatedMinutes;
  final List<LatLng> points;
  final String startNodeName;
  final List<WalkingRouteStep> steps;

  static const Map<String, TransportMode> _transportModeByName = {
    'car': TransportMode.car,
    'motorcycle': TransportMode.motorcycle,
    'bicycle': TransportMode.bicycle,
    'walking': TransportMode.walking,
  };

  static const Map<String, RouteType> _routeTypeByName = {
    'shortest': RouteType.shortest,
    'comfortableShaded': RouteType.comfortableShaded,
  };

  static TransportMode _parseTransportMode(String name) =>
      _transportModeByName[name] ??
      (throw ArgumentError.value(name, 'name', 'No enum value with that name'));

  static RouteType _parseRouteType(String name) =>
      _routeTypeByName[name] ??
      (throw ArgumentError.value(name, 'name', 'No enum value with that name'));

  static List<WalkingRouteStep> _parseSteps(List<dynamic>? rawSteps) =>
      rawSteps == null || rawSteps.isEmpty
          ? const <WalkingRouteStep>[]
          : List<WalkingRouteStep>.generate(
              rawSteps.length,
              (i) {
                final step = rawSteps[i];
                return WalkingRouteStep.fromJson(
                  step is Map<String, dynamic>
                      ? step
                      : Map<String, dynamic>.from(step as Map),
                );
              },
              growable: false,
            );

  WalkingRoute.fromJson(Map<String, dynamic> json)
      : mode = _parseTransportMode(json['mode'] as String? ?? 'walking'),
        type = _parseRouteType(json['type'] as String),
        distanceMeters = (json['distanceMeters'] as num).toDouble(),
        estimatedMinutes = (json['estimatedMinutes'] as num).toDouble(),
        startNodeName = json['startNodeName'] as String,
        points = _parseLatLngList(json['pathPoints'] as List),
        steps = _parseSteps(json['steps'] as List?);

  List<String> get instructions =>
      steps.map((step) => step.instruction).toList(growable: false);

  String get distance => '${distanceMeters.round()} m';
  String get time => '${estimatedMinutes.ceil()} min';
  String get arrivalTime {
    final arrival =
        DateTime.now().add(Duration(seconds: (estimatedMinutes * 60).round()));
    return '${arrival.hour.toString().padLeft(2, '0')}:${arrival.minute.toString().padLeft(2, '0')}';
  }
}

enum TransportMode {
  car,
  motorcycle,
  bicycle,
  walking,
}

enum NavigationOriginType {
  currentLocation,
  campusCenter,
  mainGate,
  campusLocation,
}

class NavigationOrigin {
  final String id;
  final String label;
  final String? acronym;
  final LatLng coordinate;
  final NavigationOriginType type;

  const NavigationOrigin({
    required this.id,
    required this.label,
    this.acronym,
    required this.coordinate,
    required this.type,
  });
}

class CampusRoom {
  final String keywords;
  final String code;
  final LatLng? coordinate;
  final String id;
  final String title;
  final RoomCategory category;
  final String floor;
  final IconData icon;
  final String? imageUrl;
  final String? description;

  const CampusRoom({
    this.keywords = '',
    this.code = '',
    this.coordinate,
    required this.id,
    required this.title,
    required this.category,
    required this.floor,
    required this.icon,
    this.imageUrl,
    this.description = '',
  });

  Map<String, dynamic> toJson() => {
        'keywords': keywords,
        'code': code,
        'latitude': coordinate?.latitude,
        'longitude': coordinate?.longitude,
        'id': id,
        'title': title,
        'category': category.name,
        'floor': floor,
        'imageUrl': imageUrl,
        'description': description,
      };

  static const Map<String, RoomCategory> _categoryByName = {
    'room': RoomCategory.room,
    'laboratory': RoomCategory.laboratory,
    'office': RoomCategory.office,
    'restroom': RoomCategory.restroom,
    'administrative': RoomCategory.administrative,
    'faculty': RoomCategory.faculty,
    'classroom': RoomCategory.classroom,
    'studyArea': RoomCategory.studyArea,
    'facility': RoomCategory.facility,
    'parking': RoomCategory.parking,
  };

  factory CampusRoom.fromJson(Map<String, dynamic> json) {
    final rawLat = json['latitude'];
    final rawLng = json['longitude'];
    final rawKeywords = json['keywords'];
    final rawCode = json['code'];
    return CampusRoom(
      keywords: rawKeywords is String
          ? rawKeywords
          : (rawKeywords ?? '').toString(),
      code: rawCode is String ? rawCode : (rawCode ?? '').toString(),
      coordinate: rawLat is num && rawLng is num
          ? LatLng(rawLat.toDouble(), rawLng.toDouble())
          : null,
      id: json['id'] ?? '',
      title: json['title'] ?? '',
      category: _categoryByName[json['category']] ?? RoomCategory.classroom,
      floor: json['floor'] ?? '1st Floor',
      icon: Icons.meeting_room_outlined,
      imageUrl: json['imageUrl'],
      description: json['description'] ?? '',
    );
  }
}

class NavigationStep {
  final String instruction;
  final String distance;
  final IconData icon;
  final LatLng coordinate;

  const NavigationStep({
    required this.instruction,
    required this.distance,
    required this.icon,
    required this.coordinate,
  });
}

class CampusRoute {
  final RouteType type;
  final String title;
  final String subtitle;
  final String distance;
  final String estimatedTime;
  final String arrivalTime;
  final IconData icon;
  final List<LatLng> pathPoints;
  final List<NavigationStep> steps;

  const CampusRoute({
    required this.type,
    required this.title,
    required this.subtitle,
    required this.distance,
    required this.estimatedTime,
    this.arrivalTime = '9:46 am',
    required this.icon,
    required this.pathPoints,
    this.steps = const [],
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'title': title,
        'subtitle': subtitle,
        'distance': distance,
        'estimatedTime': estimatedTime,
        'arrivalTime': arrivalTime,
        'pathPoints': pathPoints
            .map((p) => {'lat': p.latitude, 'lng': p.longitude})
            .toList(),
      };
}

class CampusBuilding {
  final String keywords;
  final String id;
  final String name;
  final String acronym;
  final String category;
  final String description;
  final LatLng coordinate;
  final String? imageUrl;
  final bool isParking;
  final bool hasShadedPath;
  final List<CampusRoom> rooms;
  final List<CampusRoute> routes;
  final List<LatLng> polygonCoordinates;

  const CampusBuilding({
    this.keywords = '',
    required this.id,
    required this.name,
    required this.acronym,
    required this.category,
    required this.description,
    required this.coordinate,
    this.imageUrl,
    this.isParking = false,
    this.hasShadedPath = false,
    this.rooms = const [],
    this.routes = const [],
    this.polygonCoordinates = const [],
  });

  static final RegExp _importKeyPattern =
      RegExp(r'^(?:OSM[-_ ]|BLDG[-_ ]|BUILDING[-_ ])', caseSensitive: false);

  /// Curated abbreviations are useful; import keys are not destination names.
  String get displayAcronym {
    final value = acronym.trim();
    if (_importKeyPattern.hasMatch(value)) return '';
    return value;
  }

  String get shortLabel => displayAcronym.isEmpty ? name : displayAcronym;

  Map<String, dynamic> toJson() => {
        'keywords': keywords,
        'id': id,
        'name': name,
        'acronym': acronym,
        'category': category,
        'description': description,
        'latitude': coordinate.latitude,
        'longitude': coordinate.longitude,
        'imageUrl': imageUrl,
        'isParking': isParking,
        'hasShadedPath': hasShadedPath,
        'rooms': rooms.map((r) => r.toJson()).toList(),
        'routes': routes.map((r) => r.toJson()).toList(),
        'polygonCoordinates': polygonCoordinates
            .map((point) => [point.latitude, point.longitude])
            .toList(),
      };

  static List<CampusRoom> _parseRooms(List<dynamic>? raw) =>
      raw == null || raw.isEmpty
          ? const <CampusRoom>[]
          : List<CampusRoom>.generate(
              raw.length,
              (i) {
                final row = raw[i];
                return CampusRoom.fromJson(
                  row is Map<String, dynamic>
                      ? row
                      : Map<String, dynamic>.from(row as Map),
                );
              },
              growable: false,
            );

  factory CampusBuilding.fromJson(Map<String, dynamic> json) => CampusBuilding(
        keywords: (json['keywords'] ?? '').toString(),
        id: json['id'] ?? '',
        name: json['name'] ?? '',
        acronym: json['acronym'] ?? '',
        category: json['category'] ?? 'Academic Building',
        description: json['description'] ?? '',
        coordinate: LatLng(
          (json['latitude'] as num?)?.toDouble() ?? 16.7118,
          (json['longitude'] as num?)?.toDouble() ?? 121.6888,
        ),
        imageUrl: json['imageUrl'],
        isParking: json['isParking'] ?? false,
        hasShadedPath: json['hasShadedPath'] ?? false,
        polygonCoordinates:
            _parseLatLngList(json['polygonCoordinates'] as List<dynamic>?),
        rooms: _parseRooms(json['rooms'] as List<dynamic>?),
      );
}
