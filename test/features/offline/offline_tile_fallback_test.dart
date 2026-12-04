import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:isu_camp_app/features/offline/services/offline_file_store.dart';
import 'package:isu_camp_app/features/offline/services/offline_pack_service.dart';
import 'package:isu_camp_app/features/offline/services/offline_tile_provider.dart';

const _red = Color(0xFFFF0000);
const _green = Color(0xFF00FF00);
const _blue = Color(0xFF0000FF);
const _yellow = Color(0xFFFFFF00);

/// A 256px tile split into four coloured quadrants, so a crop can be checked
/// by the colour it ends up with.
Future<Uint8List> _quadrantTile() async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  void fill(double left, double top, Color color) => canvas.drawRect(
      Rect.fromLTWH(left, top, 128, 128), Paint()..color = color);
  fill(0, 0, _red);
  fill(128, 0, _green);
  fill(0, 128, _blue);
  fill(128, 128, _yellow);
  final image = await recorder.endRecording().toImage(256, 256);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

Future<Color> _pixel(ui.Image image, int x, int y) async {
  final data = (await image.toByteData())!;
  final offset = (y * image.width + x) * 4;
  return Color.fromARGB(data.getUint8(offset + 3), data.getUint8(offset),
      data.getUint8(offset + 1), data.getUint8(offset + 2));
}

/// In-memory stand-in for flutter_map's disk cache. Every tile is expired,
/// so flutter_map itself always goes to the network for it.
class _ExpiredCache implements MapCachingProvider {
  final tiles = <String, Uint8List>{};

  @override
  bool get isSupported => true;

  @override
  Future<CachedMapTile?> getTile(String url) async {
    final bytes = tiles[url];
    if (bytes == null) return null;
    return (
      bytes: bytes,
      metadata: CachedMapTileMetadata(
          staleAt: DateTime.utc(2020), lastModified: null, etag: null),
    );
  }

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) async {
    if (bytes != null) tiles[url] = bytes;
  }
}

/// Resolves [provider] and collects every image it emits until it settles.
Future<({List<ui.Image> images, Object? error})> _resolve(
    ImageProvider provider) async {
  final images = <ui.Image>[];
  Object? error;
  final done = Completer<void>();
  final stream = provider.resolve(ImageConfiguration.empty);
  final listener = ImageStreamListener((info, _) => images.add(info.image),
      onError: (exception, _) {
    error = exception;
    if (!done.isCompleted) done.complete();
  });
  stream.addListener(listener);
  // Long enough for the fallback delay and the network answer.
  await Future.any([done.future, Future.delayed(const Duration(seconds: 1))]);
  stream.removeListener(listener);
  return (images: images, error: error);
}

String _url(int z, int x, int y) => 'https://tiles.test/$z/$x/$y.png';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _ExpiredCache cache;
  late OfflineFileStore packStore;
  final offline =
      MockClient((_) async => throw const SocketException('offline'));
  final never = Completer<void>().future;

  setUp(() async {
    root = Directory.systemTemp.createTempSync('tile_fallback');
    cache = _ExpiredCache();
    packStore = OfflineFileStore(rootPath: root.path);
    PaintingBinding.instance.imageCache.clear();
  });
  tearDown(() => root.delete(recursive: true));

  Future<({List<ui.Image> images, Object? error})> load(
      http.Client client, int z, int x, int y) {
    final provider = OfflineAwareTileProvider(
      pack: OfflinePackService(store: packStore),
      cachingProvider: cache,
      httpClient: client,
    );
    final layer = TileLayer(
        urlTemplate: 'https://tiles.test/{z}/{x}/{y}.png',
        tileProvider: provider);
    return _resolve(provider.getImageWithCancelLoadingSupport(
        TileCoordinates(x, y, z), layer, never));
  }

  testWidgets('offline, an expired cached tile is shown instead of nothing',
      (tester) async {
    await tester.runAsync(() async {
      cache.tiles[_url(18, 400, 200)] = await _quadrantTile();

      final result = await load(offline, 18, 400, 200);

      expect(result.error, isNull);
      expect(result.images, hasLength(1));
      expect(await _pixel(result.images.single, 64, 64), _red);
    });
  });

  testWidgets('offline, a never-viewed tile shows its cached parent cropped',
      (tester) async {
    await tester.runAsync(() async {
      cache.tiles[_url(17, 100, 200)] = await _quadrantTile();

      // The right-hand, top child of tile 17/100/200.
      final result = await load(offline, 18, 201, 400);

      expect(result.error, isNull);
      expect(result.images, hasLength(1));
      expect(await _pixel(result.images.single, 128, 128), _green);
    });
  });

  testWidgets('the downloaded pack stands in when the cache has nothing',
      (tester) async {
    await tester.runAsync(() async {
      await packStore.open();
      await packStore.write('tiles/16/50/100.png', await _quadrantTile());

      // Two levels down, in the bottom-left quarter of the pack tile.
      final result = await load(offline, 18, 200, 403);

      expect(result.images, hasLength(1));
      expect(await _pixel(result.images.single, 128, 128), _blue);
    });
  });

  testWidgets('online, the network tile is shown with no stand-in',
      (tester) async {
    await tester.runAsync(() async {
      final tile = await _quadrantTile();
      cache.tiles[_url(17, 100, 200)] = tile;
      final online = MockClient((_) async => http.Response.bytes(tile, 200,
          headers: {'cache-control': 'max-age=3600'}));

      final result = await load(online, 18, 201, 400);

      expect(result.images, hasLength(1));
      expect(await _pixel(result.images.single, 192, 192), _yellow,
          reason: 'the full tile, not a crop of its parent');
    });
  });

  testWidgets('with nothing cached and no network the tile reports an error',
      (tester) async {
    await tester.runAsync(() async {
      final result = await load(offline, 18, 1, 2);

      expect(result.images, isEmpty);
      expect(result.error, isNotNull);
    });
  });
}
