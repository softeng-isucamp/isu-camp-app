import 'package:latlong2/latlong.dart';
import '../models/campus_models.dart';

class CampusSearchResult {
  final CampusBuilding building;
  final CampusRoom? room;
  final double? meters;
  final int score;
  const CampusSearchResult(this.building, this.room, this.meters, this.score);
  String get title => room?.title ?? building.name;
  bool get estimatedDistance => room != null && room!.coordinate == null;
}

const int _bBitParking = 1 << 0;
const int _bBitCollege = 1 << 1;
const int _bBitCampusServices = 1 << 2;
const int _bBitFood = 1 << 3;
const int _bBitFacility = 1 << 4;
const int _bBitRoom = 1 << 5;
const int _bBitOffice = 1 << 6;
const int _bBitLaboratory = 1 << 7;
const int _bBitRestroom = 1 << 8;
const int _bBitShaded = 1 << 9;

const int _rBitRoom = 1 << 0;
const int _rBitOffice = 1 << 1;
const int _rBitLaboratory = 1 << 2;
const int _rBitRestroom = 1 << 3;
const int _rBitParking = 1 << 4;
const int _rBitFood = 1 << 5;
const int _rBitFacility = 1 << 6;
const int _rBitCampusServices = 1 << 7;

int _buildingFilterBit(String filter) => switch (filter) {
      'Parking' || 'Parkings' => _bBitParking,
      'College' || 'Colleges' => _bBitCollege,
      'Campus services' => _bBitCampusServices,
      'Food' => _bBitFood,
      'Facility' => _bBitFacility,
      'Room' => _bBitRoom,
      'Office' => _bBitOffice,
      'Laboratory' => _bBitLaboratory,
      'Restroom' => _bBitRestroom,
      'Shaded' => _bBitShaded,
      _ => 0,
    };

int _roomFilterBit(String filter) => switch (filter) {
      'Room' => _rBitRoom,
      'Office' => _rBitOffice,
      'Laboratory' => _rBitLaboratory,
      'Restroom' => _rBitRestroom,
      'Parking' => _rBitParking,
      'Food' => _rBitFood,
      'Facility' => _rBitFacility,
      'Campus services' => _rBitCampusServices,
      _ => 0,
    };

class _RoomMeta {
  final String normalizedTitle;
  final int catMask;
  const _RoomMeta(this.normalizedTitle, this.catMask);
}

class _BuildingMeta {
  final List<CampusRoom> roomsRef;
  final int roomsLength;
  final bool isParkingLocation;
  final int maskNoContents;
  final int maskWithContents;
  const _BuildingMeta(
    this.roomsRef,
    this.roomsLength,
    this.isParkingLocation,
    this.maskNoContents,
    this.maskWithContents,
  );
}

class _AliasEntry {
  final String phrase;
  final List<String> tokens;
  final Set<String> buildingIds;
  final int firstOrder;
  const _AliasEntry(
      this.phrase, this.tokens, this.buildingIds, this.firstOrder);
}

class _IndexedEntry {
  final int order;
  final CampusBuilding building;
  final CampusRoom? room;
  final _BuildingMeta buildingMeta;
  final _RoomMeta? roomMeta;
  final String normalizedNameKeywords;
  final String title;
  final Set<String> titleTokens;
  final Set<String> tokenSet;
  final LatLng coordinate;
  final bool isFacultyRestroom;
  final bool suppressOnRoomToken;

  const _IndexedEntry({
    required this.order,
    required this.building,
    required this.room,
    required this.buildingMeta,
    required this.roomMeta,
    required this.normalizedNameKeywords,
    required this.title,
    required this.titleTokens,
    required this.tokenSet,
    required this.coordinate,
    required this.isFacultyRestroom,
    required this.suppressOnRoomToken,
  });
}

class _CampusSearchIndex {
  final List<CampusBuilding> buildingsSnapshot;
  final List<List<CampusRoom>> roomsRefSnapshot;
  final List<int> roomsLenSnapshot;
  final Map<String, List<_AliasEntry>> aliasesByFirstToken;
  final Map<String, List<_IndexedEntry>> tokenIndex;
  final Map<String, List<_IndexedEntry>> buildingEntriesById;
  final Map<String, List<_IndexedEntry>> allEntriesByBuildingId;

  const _CampusSearchIndex({
    required this.buildingsSnapshot,
    required this.roomsRefSnapshot,
    required this.roomsLenSnapshot,
    required this.aliasesByFirstToken,
    required this.tokenIndex,
    required this.buildingEntriesById,
    required this.allEntriesByBuildingId,
  });

  bool matches(List<CampusBuilding> buildings) {
    final len = buildings.length;
    if (len != buildingsSnapshot.length) return false;
    for (var i = 0; i < len; i++) {
      final b = buildings[i];
      if (!identical(b, buildingsSnapshot[i])) return false;
      final rooms = b.rooms;
      if (!identical(rooms, roomsRefSnapshot[i]) ||
          rooms.length != roomsLenSnapshot[i]) {
        return false;
      }
    }
    return true;
  }
}

/// Local, deterministic search. No trained model or ML endpoint is used.
class CampusSearch {
  static final _roomFoodRe = RegExp(r'food|canteen|cafeteria|dining');
  static final _roomServiceRe =
      RegExp(r'clinic|library|registrar|cashier|guidance');
  static final _schoolOrTuitionFeeRe = RegExp(r'school fee|tuition fee');
  static final _officeOfRe = RegExp(
      r'office of (?:the )?(vice dean|dean|vice president|president|registrar)');
  static final _constraintRe = RegExp(r'\b(?:in|inside|at|of)\s+\S+');
  static final _crWordRe = RegExp(r'\bcr\b');

  static const _collegeAcronyms = {
    'ccsict',
    'coe',
    'cbapa',
    'ca',
    'ced',
    'cas',
    'ccje',
    'cf',
    'con',
    'svm',
  };

  static const _roomOnlyTokens = {
    'office',
    'dean',
    'faculty',
    'room',
    'restroom',
    'lab',
    'cashier',
    'tuition',
    'pay',
    'registrar',
  };

  static const _aliases = <String, List<String>>{
    '1': ['ccsict', 'computing department'],
    '6': ['centrum', 'centrum lab building'],
    '2': ['admin', 'admin building'],
    '60': ['new admin', 'new administration building'],
    '25': ['college of medicine', 'med building', 'com', 'comahp'],
    '64': ['coe', 'engineering', 'college of engineering'],
    '65': ['coe', 'engineering', 'college of engineering'],
    '9': ['ca', 'agri', 'agriculture', 'college of agriculture'],
    '14': ['cas', 'college of arts and sciences'],
    '21': ['vetmed', 'svm', 'veterinary medicine'],
    '31': ['ced', 'education', 'college of education'],
    '47': ['ced', 'education', 'college of education'],
    '19': ['cbapa'],
    '68': ['cbapa'],
    '48': ['ccje'],
  };

  static final _roomMetaCache = Expando<_RoomMeta>('CampusRoomMeta');
  static final _buildingMetaCache =
      Expando<_BuildingMeta>('CampusBuildingMeta');
  static final _indexCache = Expando<_CampusSearchIndex>('CampusSearchIndex');

  static String? _lastBuildingFilter;
  static int _lastBuildingFilterBit = 0;
  static String? _lastRoomFilter;
  static int _lastRoomFilterBit = 0;

  static int _cachedBuildingFilterBit(String filter) {
    if (identical(filter, _lastBuildingFilter)) return _lastBuildingFilterBit;
    final bit = _buildingFilterBit(filter);
    _lastBuildingFilter = filter;
    _lastBuildingFilterBit = bit;
    return bit;
  }

  static int _cachedRoomFilterBit(String filter) {
    if (identical(filter, _lastRoomFilter)) return _lastRoomFilterBit;
    final bit = _roomFilterBit(filter);
    _lastRoomFilter = filter;
    _lastRoomFilterBit = bit;
    return bit;
  }

  static _RoomMeta _getRoomMeta(CampusRoom room) {
    final cached = _roomMetaCache[room];
    if (cached != null) return cached;
    final normTitle = normalize(room.title);
    final category = room.category;
    var catMask = 0;
    if (!normTitle.contains('restroom') &&
        (category == RoomCategory.room || category == RoomCategory.classroom)) {
      catMask |= _rBitRoom;
    }
    if (category == RoomCategory.office ||
        category == RoomCategory.administrative ||
        category == RoomCategory.faculty) {
      catMask |= _rBitOffice;
    }
    if (category == RoomCategory.laboratory || normTitle.contains('lab')) {
      catMask |= _rBitLaboratory;
    }
    if (category == RoomCategory.restroom ||
        normTitle.contains('restroom') ||
        normTitle.contains('toilet')) {
      catMask |= _rBitRestroom;
    }
    if (category == RoomCategory.parking || normTitle.contains('parking')) {
      catMask |= _rBitParking;
    }
    if (_roomFoodRe.hasMatch(normTitle)) {
      catMask |= _rBitFood;
    }
    if (category == RoomCategory.facility ||
        category == RoomCategory.studyArea) {
      catMask |= _rBitFacility;
    }
    if (category == RoomCategory.administrative ||
        category == RoomCategory.office ||
        _roomServiceRe.hasMatch(normTitle)) {
      catMask |= _rBitCampusServices;
    }
    final meta = _RoomMeta(normTitle, catMask);
    _roomMetaCache[room] = meta;
    return meta;
  }

  static _BuildingMeta _getBuildingMeta(CampusBuilding b) {
    final rooms = b.rooms;
    final cached = _buildingMetaCache[b];
    if (cached != null &&
        identical(cached.roomsRef, rooms) &&
        cached.roomsLength == rooms.length) {
      return cached;
    }

    final name = b.name.toLowerCase();
    final acronym = b.acronym.toLowerCase();
    final category = b.category.toLowerCase();

    final isParkingLocation = b.isParking ||
        category.contains('parking') ||
        name.contains('parking') ||
        acronym.contains('parking');

    if (isParkingLocation) {
      final meta = _BuildingMeta(
        rooms,
        rooms.length,
        true,
        _bBitParking,
        _bBitParking,
      );
      _buildingMetaCache[b] = meta;
      return meta;
    }

    final description = b.description.toLowerCase();
    final combined = '$category $name $acronym $description';

    var selfMask = 0;

    if (category.contains('college') ||
        category.contains('academic') ||
        name.contains('college') ||
        name.contains('school') ||
        name.contains('institute') ||
        _collegeAcronyms.contains(acronym)) {
      selfMask |= _bBitCollege;
    }

    if (category.contains('service') ||
        category.contains('admin') ||
        combined.contains('campus service') ||
        combined.contains('administration') ||
        combined.contains('osas') ||
        combined.contains('student affairs') ||
        combined.contains('student service') ||
        combined.contains('infirmary') ||
        combined.contains('clinic') ||
        combined.contains('health') ||
        combined.contains('library') ||
        combined.contains('security') ||
        combined.contains('guard') ||
        combined.contains('registrar') ||
        combined.contains('cashier') ||
        combined.contains('guidance')) {
      selfMask |= _bBitCampusServices;
    }

    if (category.contains('food') ||
        combined.contains('canteen') ||
        combined.contains('cafeteria') ||
        combined.contains('food') ||
        combined.contains('dining') ||
        combined.contains('eatery')) {
      selfMask |= _bBitFood;
    }

    if (category.contains('facility') ||
        category.contains('facilities') ||
        combined.contains('gym') ||
        combined.contains('grandstand') ||
        combined.contains('auditorium') ||
        combined.contains('oval') ||
        combined.contains('court') ||
        combined.contains('dorm') ||
        combined.contains('hostel') ||
        combined.contains('chapel') ||
        combined.contains('church') ||
        combined.contains('center') ||
        combined.contains('hall')) {
      selfMask |= _bBitFacility;
    }

    if (category == 'room') {
      selfMask |= _bBitRoom;
    }

    if (category.contains('office') ||
        category.contains('admin') ||
        name.contains('office') ||
        name.contains('administration')) {
      selfMask |= _bBitOffice;
    }

    if (category.contains('lab') || name.contains('lab')) {
      selfMask |= _bBitLaboratory;
    }

    if (category.contains('restroom') ||
        combined.contains('restroom') ||
        combined.contains('comfort room') ||
        combined.contains('toilet') ||
        combined.contains('washroom') ||
        _crWordRe.hasMatch(combined)) {
      selfMask |= _bBitRestroom;
    }

    if (b.hasShadedPath) {
      selfMask |= _bBitShaded;
    }

    var roomMask = 0;
    const allRoomBits = _bBitParking |
        _bBitCampusServices |
        _bBitFood |
        _bBitFacility |
        _bBitRoom |
        _bBitOffice |
        _bBitLaboratory |
        _bBitRestroom;

    for (var i = 0; i < rooms.length && roomMask != allRoomBits; i++) {
      final r = rooms[i];
      final rc = r.category;
      final rt = r.title.toLowerCase();

      if ((roomMask & _bBitParking) == 0 &&
          (rc == RoomCategory.parking || rt.contains('parking'))) {
        roomMask |= _bBitParking;
      }
      if ((roomMask & _bBitCampusServices) == 0 &&
          (rc == RoomCategory.administrative ||
              rt.contains('service') ||
              rt.contains('registrar') ||
              rt.contains('cashier') ||
              rt.contains('clinic') ||
              rt.contains('osas') ||
              rt.contains('guidance'))) {
        roomMask |= _bBitCampusServices;
      }
      if ((roomMask & _bBitFood) == 0 &&
          (rt.contains('canteen') ||
              rt.contains('cafeteria') ||
              rt.contains('food'))) {
        roomMask |= _bBitFood;
      }
      if ((roomMask & _bBitFacility) == 0 &&
          (rc == RoomCategory.facility ||
              rc == RoomCategory.studyArea ||
              rt.contains('facility'))) {
        roomMask |= _bBitFacility;
      }
      if ((roomMask & _bBitRoom) == 0 &&
          (rc == RoomCategory.room ||
              rc == RoomCategory.classroom ||
              rt.contains('room'))) {
        roomMask |= _bBitRoom;
      }
      if ((roomMask & _bBitOffice) == 0 &&
          (rc == RoomCategory.office ||
              rc == RoomCategory.administrative ||
              rc == RoomCategory.faculty ||
              rt.contains('office'))) {
        roomMask |= _bBitOffice;
      }
      if ((roomMask & _bBitLaboratory) == 0 &&
          (rc == RoomCategory.laboratory || rt.contains('lab'))) {
        roomMask |= _bBitLaboratory;
      }
      if ((roomMask & _bBitRestroom) == 0 &&
          (rc == RoomCategory.restroom ||
              rt.contains('restroom') ||
              rt.contains('comfort room') ||
              rt.contains('toilet') ||
              rt.contains('washroom') ||
              _crWordRe.hasMatch(rt) ||
              _crWordRe.hasMatch((r.description ?? '').toLowerCase()))) {
        roomMask |= _bBitRestroom;
      }
    }

    final meta = _BuildingMeta(
      rooms,
      rooms.length,
      false,
      selfMask,
      selfMask | roomMask,
    );
    _buildingMetaCache[b] = meta;
    return meta;
  }

  static bool _matchesBuildingMask(
    _BuildingMeta meta,
    int bBit,
    bool includeContents,
  ) {
    if (bBit == 0) return !meta.isParkingLocation;
    final mask = includeContents ? meta.maskWithContents : meta.maskNoContents;
    return (mask & bBit) != 0;
  }

  static bool matchesCategory(CampusBuilding b, String filter,
      {CampusRoom? room, bool includeContents = true}) {
    if (filter == 'All') return true;
    if (room != null) {
      final rBit = _cachedRoomFilterBit(filter);
      if (rBit != 0) {
        return (_getRoomMeta(room).catMask & rBit) != 0;
      }
      return _matchesBuildingMask(
        _getBuildingMeta(b),
        _cachedBuildingFilterBit(filter),
        true,
      );
    }
    return _matchesBuildingMask(
      _getBuildingMeta(b),
      _cachedBuildingFilterBit(filter),
      includeContents,
    );
  }

  static String _mapToken(String token) => switch (token) {
        'second' => '2nd',
        'third' => '3rd',
        'fourth' => '4th',
        'bathroom' ||
        'bathrooms' ||
        'toilet' ||
        'toilets' ||
        'washroom' ||
        'comfortroom' ||
        'pee' ||
        'cr' =>
          'restroom',
        'deans' => 'dean',
        'classroom' || 'classrooms' || 'rm' => 'room',
        'laboratories' || 'laboratory' || 'labs' => 'lab',
        'teachers' => 'faculty',
        'fees' => 'fee',
        'paying' || 'payment' || 'settle' => 'pay',
        'borrowing' => 'borrow',
        'books' => 'book',
        _ => token,
      };

  static String normalize(String text) {
    if (text.isEmpty) return '';
    return _normalizeCodeUnits(text, false);
  }

  static String _normalizeCodeUnits(String text, bool alreadyLowered) {
    final len = text.length;
    String? firstTok;
    StringBuffer? out;
    StringBuffer? tokBuf;
    var tokStart = -1;
    var tokClean = true;

    // Exact guards for the two cross-token phrase replacements.
    var prevEndsComfort = false;
    var prevEndsSchoolOrTuition = false;
    var needsComfortReplace = false;
    var needsTuitionReplace = false;

    void flush(int end) {
      if (tokStart < 0) return;
      final raw = tokClean ? text.substring(tokStart, end) : tokBuf!.toString();
      tokBuf?.clear();
      tokStart = -1;
      tokClean = true;
      if (raw.isEmpty) return;

      final mapped = _mapToken(raw);
      if (firstTok == null) {
        firstTok = mapped;
      } else {
        final buf = out ??= StringBuffer(firstTok!);
        if (prevEndsComfort && mapped.startsWith('room')) {
          needsComfortReplace = true;
        }
        if (prevEndsSchoolOrTuition && mapped.startsWith('fee')) {
          needsTuitionReplace = true;
        }
        buf
          ..write(' ')
          ..write(mapped);
      }
      prevEndsComfort = mapped.endsWith('comfort');
      prevEndsSchoolOrTuition =
          mapped.endsWith('school') || mapped.endsWith('tuition');
    }

    for (var i = 0; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if ((cu >= 97 && cu <= 122) || (cu >= 48 && cu <= 57)) {
        if (tokStart < 0) {
          tokStart = i;
          tokClean = true;
        } else if (!tokClean) {
          tokBuf!.writeCharCode(cu);
        }
      } else if (cu >= 65 && cu <= 90) {
        if (tokStart < 0) {
          tokStart = i;
          tokClean = false;
          (tokBuf ??= StringBuffer()).writeCharCode(cu + 32);
        } else {
          if (tokClean) {
            (tokBuf ??= StringBuffer()).write(text.substring(tokStart, i));
            tokClean = false;
          }
          tokBuf!.writeCharCode(cu + 32);
        }
      } else if (cu == 39 || cu == 0x2019) {
        if (tokStart >= 0 && tokClean) {
          (tokBuf ??= StringBuffer()).write(text.substring(tokStart, i));
          tokClean = false;
        }
      } else if (cu >= 128 && !alreadyLowered) {
        return _normalizeCodeUnits(text.toLowerCase(), true);
      } else {
        flush(i);
      }
    }
    flush(len);

    if (firstTok == null) return '';
    if (out == null) return firstTok!;
    var s = out!.toString();
    if (needsComfortReplace) {
      s = s.replaceAll('comfort room', 'restroom');
    }
    if (needsTuitionReplace) {
      s = s.replaceAll(_schoolOrTuitionFeeRe, 'tuition');
    }
    return s;
  }

  static bool _contains(String text, String phrase) =>
      phrase.isNotEmpty && ' $text '.contains(' $phrase ');

  static _CampusSearchIndex _getIndex(List<CampusBuilding> buildings) {
    final cached = _indexCache[buildings];
    if (cached != null && cached.matches(buildings)) return cached;
    final built = _buildIndex(buildings);
    _indexCache[buildings] = built;
    return built;
  }

  static _CampusSearchIndex _buildIndex(List<CampusBuilding> buildings) {
    final len = buildings.length;
    final buildingsSnapshot =
        List<CampusBuilding>.of(buildings, growable: false);
    final roomsRefSnapshot = List<List<CampusRoom>>.generate(
        len, (i) => buildings[i].rooms,
        growable: false);
    final roomsLenSnapshot = List<int>.generate(
        len, (i) => buildings[i].rooms.length,
        growable: false);

    final aliasMap = <String, _AliasEntry>{};
    var aliasOrder = 0;

    void registerAlias(String rawAlias, String buildingId) {
      final phrase = normalize(rawAlias);
      if (phrase.isEmpty) return;
      final existing = aliasMap[phrase];
      if (existing != null) {
        existing.buildingIds.add(buildingId);
      } else {
        aliasMap[phrase] = _AliasEntry(
          phrase,
          phrase.split(' '),
          {buildingId},
          aliasOrder++,
        );
      }
    }

    final tokenIndex = <String, List<_IndexedEntry>>{};
    final buildingEntriesById = <String, List<_IndexedEntry>>{};
    final allEntriesByBuildingId = <String, List<_IndexedEntry>>{};
    var entryOrder = 0;

    void indexEntry(_IndexedEntry entry) {
      for (final tok in entry.tokenSet) {
        (tokenIndex[tok] ??= []).add(entry);
      }
    }

    for (var i = 0; i < len; i++) {
      final b = buildings[i];
      registerAlias(b.name, b.id);
      registerAlias(b.acronym, b.id);
      final extra = _aliases[b.id];
      if (extra != null) {
        for (var j = 0; j < extra.length; j++) {
          registerAlias(extra[j], b.id);
        }
      }

      final bMeta = _getBuildingMeta(b);
      final bTitle = normalize(b.name);
      final bTitleTokens =
          bTitle.isEmpty ? const <String>{} : bTitle.split(' ').toSet();
      var bDoc = normalize('$bTitle ${b.keywords} ${b.acronym} ${b.category} ');
      if (bTitle.contains('cashier')) {
        bDoc = '$bDoc pay tuition school fee cashier';
      }
      if (bTitle.contains('registrar')) {
        bDoc = '$bDoc student grade enrollment record transcript certificate';
      }
      final bTokenSet =
          bDoc.isEmpty ? const <String>{} : bDoc.split(' ').toSet();
      final normNameKeywords = normalize('${b.name} ${b.keywords}');

      final rooms = b.rooms;
      final bEntry = _IndexedEntry(
        order: entryOrder++,
        building: b,
        room: null,
        buildingMeta: bMeta,
        roomMeta: null,
        normalizedNameKeywords: normNameKeywords,
        title: bTitle,
        titleTokens: bTitleTokens,
        tokenSet: bTokenSet,
        coordinate: b.coordinate,
        isFacultyRestroom:
            bTitle.contains('faculty') && bTitle.contains('restroom'),
        suppressOnRoomToken: rooms.isNotEmpty,
      );
      (buildingEntriesById[b.id] ??= []).add(bEntry);
      final bAll = (allEntriesByBuildingId[b.id] ??= [])..add(bEntry);
      indexEntry(bEntry);

      for (var r = 0; r < rooms.length; r++) {
        final room = rooms[r];
        final rMeta = _getRoomMeta(room);
        final rTitle = rMeta.normalizedTitle;
        final rTitleTokens =
            rTitle.isEmpty ? const <String>{} : rTitle.split(' ').toSet();
        var rDoc = normalize(
            '$rTitle ${room.keywords} ${room.code} ${room.floor} ${room.category.name}');
        if (rTitle.contains('cashier')) {
          rDoc = '$rDoc pay tuition school fee cashier';
        }
        if (rTitle.contains('registrar')) {
          rDoc = '$rDoc student grade enrollment record transcript certificate';
        }
        final rTokenSet =
            rDoc.isEmpty ? const <String>{} : rDoc.split(' ').toSet();

        final rEntry = _IndexedEntry(
          order: entryOrder++,
          building: b,
          room: room,
          buildingMeta: bMeta,
          roomMeta: rMeta,
          normalizedNameKeywords: normNameKeywords,
          title: rTitle,
          titleTokens: rTitleTokens,
          tokenSet: rTokenSet,
          coordinate: room.coordinate ?? b.coordinate,
          isFacultyRestroom:
              rTitle.contains('faculty') && rTitle.contains('restroom'),
          suppressOnRoomToken: false,
        );
        bAll.add(rEntry);
        indexEntry(rEntry);
      }
    }

    final aliasesByFirstToken = <String, List<_AliasEntry>>{};
    for (final entry in aliasMap.values) {
      (aliasesByFirstToken[entry.tokens[0]] ??= []).add(entry);
    }
    for (final list in aliasesByFirstToken.values) {
      list.sort((a, b) {
        final lenCmp = b.phrase.length.compareTo(a.phrase.length);
        if (lenCmp != 0) return lenCmp;
        return a.firstOrder.compareTo(b.firstOrder);
      });
    }

    return _CampusSearchIndex(
      buildingsSnapshot: buildingsSnapshot,
      roomsRefSnapshot: roomsRefSnapshot,
      roomsLenSnapshot: roomsLenSnapshot,
      aliasesByFirstToken: aliasesByFirstToken,
      tokenIndex: tokenIndex,
      buildingEntriesById: buildingEntriesById,
      allEntriesByBuildingId: allEntriesByBuildingId,
    );
  }

  static bool _matchesTokensAt(
      List<String> qTokens, int start, List<String> phraseTokens) {
    final pLen = phraseTokens.length;
    if (start + pLen > qTokens.length) return false;
    for (var j = 1; j < pLen; j++) {
      if (qTokens[start + j] != phraseTokens[j]) return false;
    }
    return true;
  }

  static bool _matchesScopeTokensAt(
      List<String> qTokens, int start, List<String> scopeTokens) {
    final pLen = scopeTokens.length;
    if (start + pLen > qTokens.length) return false;
    for (var j = 0; j < pLen; j++) {
      if (qTokens[start + j] != scopeTokens[j]) return false;
    }
    return true;
  }

  static const _stop = {
    'where',
    'is',
    'are',
    'the',
    'a',
    'an',
    'can',
    'could',
    'you',
    'i',
    'we',
    'me',
    'my',
    'our',
    'find',
    'locate',
    'show',
    'please',
    'help',
    'how',
    'do',
    'get',
    'to',
    'need',
    'want',
    'looking',
    'for',
    'nearest',
    'closest',
    'here',
    'this',
    'that',
    'which',
    'tell',
    'location',
    'directions',
    'of',
    'in',
    'inside',
    'at',
    'on',
    'number',
    'no',
    'go',
    'somewhere',
    'there',
    'from',
    'current',
    'position',
    'near',
    'within',
    'department',
    'building',
  };

  static List<CampusSearchResult> search(
      List<CampusBuilding> buildings, String query,
      {LatLng? origin, String category = 'All'}) {
    if (buildings.isEmpty) return [];
    final rawNormalized = normalize(query);
    if (rawNormalized.isEmpty) return [];

    final index = _getIndex(buildings);
    final qTokens = rawNormalized.split(' ');
    final qLen = qTokens.length;

    // Select the longest explicit building alias before removing scope words.
    _AliasEntry? matchedAlias;
    final aliasesByFirst = index.aliasesByFirstToken;
    var hasPrep = false;
    for (var i = 0; i < qLen; i++) {
      final tok = qTokens[i];
      if (!hasPrep &&
          (tok == 'in' || tok == 'inside' || tok == 'at' || tok == 'of')) {
        hasPrep = true;
      }
      final candidates = aliasesByFirst[tok];
      if (candidates == null) continue;
      for (var c = 0; c < candidates.length; c++) {
        final alias = candidates[c];
        if (matchedAlias != null) {
          final aliasLen = alias.phrase.length;
          final bestLen = matchedAlias.phrase.length;
          if (aliasLen < bestLen) break;
          if (aliasLen == bestLen &&
              alias.firstOrder >= matchedAlias.firstOrder) {
            continue;
          }
        }
        if (_matchesTokensAt(qTokens, i, alias.tokens)) {
          matchedAlias = alias;
          break;
        }
      }
    }

    Set<String> scope;
    var scopePhrase = '';
    List<String>? scopeTokens;
    if (matchedAlias != null) {
      scopePhrase = matchedAlias.phrase;
      scopeTokens = matchedAlias.tokens;
      scope = matchedAlias.buildingIds;
      if (scope.contains('1') && scopePhrase == 'ccsict') {
        scope = {...scope, '6'};
      }
    } else {
      scope = const <String>{};
      // Unresolved short constraints must not silently search the entire campus.
      if (hasPrep) {
        final constraintText = rawNormalized.replaceAll(_officeOfRe, 'office');
        if (_constraintRe.hasMatch(constraintText)) return [];
      }
    }

    var explicitNearest = false;
    final tokens = <String>{};
    for (var i = 0; i < qLen;) {
      if (scopeTokens != null &&
          _matchesScopeTokensAt(qTokens, i, scopeTokens)) {
        i += scopeTokens.length;
        continue;
      }
      final tok = qTokens[i];
      if (!explicitNearest && (tok == 'nearest' || tok == 'closest')) {
        explicitNearest = true;
      }
      if (!_stop.contains(tok)) {
        tokens.add(tok);
      }
      i++;
    }

    if (tokens.isEmpty && scope.isEmpty) return [];

    final checkCategory = category != 'All';
    final bBit = checkCategory ? _buildingFilterBit(category) : 0;
    final rBit = checkCategory ? _roomFilterBit(category) : 0;
    const distance = Distance();
    final results = <CampusSearchResult>[];

    if (tokens.isEmpty) {
      // Scope-only query: only building entries (room == null) match.
      if (scope.length == 1) {
        final list = index.buildingEntriesById[scope.first];
        if (list != null) {
          for (var i = 0; i < list.length; i++) {
            final entry = list[i];
            if (checkCategory &&
                !_matchesBuildingMask(entry.buildingMeta, bBit, false)) {
              continue;
            }
            if (entry.isFacultyRestroom) continue;
            results.add(CampusSearchResult(
              entry.building,
              null,
              origin == null ? null : distance(origin, entry.coordinate),
              20,
            ));
          }
        }
      } else {
        final entries = <_IndexedEntry>[];
        for (final id in scope) {
          final list = index.buildingEntriesById[id];
          if (list != null) entries.addAll(list);
        }
        entries.sort((a, b) => a.order.compareTo(b.order));
        for (var i = 0; i < entries.length; i++) {
          final entry = entries[i];
          if (checkCategory &&
              !_matchesBuildingMask(entry.buildingMeta, bBit, false)) {
            continue;
          }
          if (entry.isFacultyRestroom) continue;
          results.add(CampusSearchResult(
            entry.building,
            null,
            origin == null ? null : distance(origin, entry.coordinate),
            20,
          ));
        }
      }
    } else {
      // Find smallest posting list across query tokens.
      List<_IndexedEntry>? smallest;
      final tokenIndex = index.tokenIndex;
      for (final tok in tokens) {
        final posting = tokenIndex[tok];
        if (posting == null) return [];
        if (smallest == null || posting.length < smallest.length) {
          smallest = posting;
        }
      }
      final hasParking = tokens.contains('parking');
      final hasFaculty = tokens.contains('faculty');
      var hasRoomQueryToken = false;
      for (final tok in tokens) {
        if (_roomOnlyTokens.contains(tok)) {
          hasRoomQueryToken = true;
          break;
        }
      }
      final tokensJoined = tokens.length == 1 ? tokens.first : tokens.join(' ');
      final hasScope = scope.isNotEmpty;

      // For narrow scoped queries without parking, iterate scoped entries if smaller.
      List<_IndexedEntry> candidates = smallest!;
      if (hasScope && !hasParking && scope.length == 1) {
        final scoped = index.allEntriesByBuildingId[scope.first];
        if (scoped != null && scoped.length < candidates.length) {
          candidates = scoped;
        }
      }

      final tokenCount = tokens.length;
      for (var i = 0; i < candidates.length; i++) {
        final entry = candidates[i];
        if (entry.isFacultyRestroom && !hasFaculty) continue;
        if (entry.suppressOnRoomToken && hasRoomQueryToken) continue;

        if (hasScope && !scope.contains(entry.building.id)) {
          if (!hasParking ||
              !_contains(entry.normalizedNameKeywords, scopePhrase)) {
            continue;
          }
        }

        if (checkCategory) {
          final roomMeta = entry.roomMeta;
          if (roomMeta != null) {
            final matches = rBit != 0
                ? (roomMeta.catMask & rBit) != 0
                : _matchesBuildingMask(entry.buildingMeta, bBit, true);
            if (!matches) continue;
          } else {
            if (!_matchesBuildingMask(entry.buildingMeta, bBit, false)) {
              continue;
            }
          }
        }

        if (tokenCount == 1) {
          if (!entry.tokenSet.contains(tokens.first)) continue;
        } else {
          final entryTokens = entry.tokenSet;
          var allFound = true;
          for (final tok in tokens) {
            if (!entryTokens.contains(tok)) {
              allFound = false;
              break;
            }
          }
          if (!allFound) continue;
        }

        var titleHits = 0;
        final titleTokens = entry.titleTokens;
        for (final tok in tokens) {
          if (titleTokens.contains(tok)) titleHits++;
        }
        var score = titleHits * 10;
        if (entry.title == tokensJoined) score += 20;

        results.add(CampusSearchResult(
          entry.building,
          entry.room,
          origin == null ? null : distance(origin, entry.coordinate),
          score,
        ));
      }
    }

    final nearest = scope.isEmpty || explicitNearest;
    results.sort((a, b) {
      if (nearest && origin != null) {
        final d = a.meters!.compareTo(b.meters!);
        if (d != 0) return d;
      }
      return b.score.compareTo(a.score);
    });
    return nearest && origin != null ? results.take(5).toList() : results;
  }
}
