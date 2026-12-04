import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_map/flutter_map.dart';

import 'offline_pack_service.dart';

/// Serves campus tiles from the downloaded pack first and the network second.
///
/// With a pack installed the map draws with no requests at all. Without one,
/// tiles come from flutter_map's network provider, which keeps a disk cache
/// on Android and iOS (so a relaunch draws the campus without downloading it
/// again) and drops requests for tiles that scrolled away before they arrived.
///
/// flutter_map gives up on a tile when the network fails, even if an expired
/// copy is on disk, and has nothing for a zoom level never viewed online. So
/// while the network is slow or unreachable, each tile shows the best cached
/// stand-in instead of a blank square: its own expired copy, or a zoomed-in
/// crop of the nearest cached parent tile. The real tile replaces it as soon
/// as it arrives.
class OfflineAwareTileProvider extends NetworkTileProvider {
  OfflineAwareTileProvider({
    OfflinePackService? pack,
    MapCachingProvider? cachingProvider,
    super.httpClient,
    super.headers,
  })  : _pack = pack ?? OfflinePackService.instance,
        _cache = cachingProvider ?? _liveTileCache,
        super(cachingProvider: cachingProvider ?? _liveTileCache);

  final OfflinePackService _pack;
  final MapCachingProvider _cache;

  /// The whole campus at zooms 15-19 is about 20 MB, so 100 MB holds it with
  /// room to spare. The default would let the cache grow to 1 GB.
  static final _liveTileCache = FreshForAtLeast(
    BuiltInMapCachingProvider.getOrCreateInstance(maxCacheSize: 100000000),
  );

  /// How far up the zoom pyramid to look for a stand-in. Six levels down, a
  /// 256px parent covers a tile with 4px, which is as blurry as is useful.
  static const int maxFallbackLevels = 6;

  @override
  ImageProvider getImageWithCancelLoadingSupport(
    TileCoordinates coordinates,
    TileLayer options,
    Future<void> cancelLoading,
  ) {
    final packed = _pack.tileImage(coordinates.z, coordinates.x, coordinates.y);
    if (packed != null) return packed;
    final network = super
        .getImageWithCancelLoadingSupport(coordinates, options, cancelLoading);
    // Without a disk cache (the web) there is nothing to stand in with.
    if (!_cache.isSupported) return network;
    return FallbackTileImage(
      network: network,
      cancelLoading: cancelLoading,
      findFallback: () => _findFallback(coordinates, options),
    );
  }

  /// The closest cached image that can stand in for [tile]: its own expired
  /// copy, or else the nearest cached ancestor from the cache or the pack.
  Future<TileFallback?> _findFallback(
      TileCoordinates tile, TileLayer options) async {
    for (var levels = 0;
        levels <= maxFallbackLevels && levels <= tile.z;
        levels++) {
      final parent =
          TileCoordinates(tile.x >> levels, tile.y >> levels, tile.z - levels);
      final bytes = await _cachedBytes(getTileUrl(parent, options)) ??
          (levels == 0
              ? null
              : await _pack.tileBytes(parent.z, parent.x, parent.y));
      if (bytes != null) {
        return TileFallback(
          levels: levels,
          column: tile.x - (parent.x << levels),
          row: tile.y - (parent.y << levels),
          bytes: bytes,
        );
      }
    }
    return null;
  }

  /// A cached tile regardless of whether it has expired.
  Future<Uint8List?> _cachedBytes(String url) async {
    try {
      return (await _cache.getTile(url))?.bytes;
    } catch (_) {
      // A corrupt entry is no worse than a missing one here.
      return null;
    }
  }
}

/// A cached image that can be cropped into a stand-in for a missing tile.
@immutable
class TileFallback {
  const TileFallback({
    required this.levels,
    required this.column,
    required this.row,
    required this.bytes,
  });

  /// Zoom levels between the cached image and the wanted tile; 0 is the tile
  /// itself.
  final int levels;

  /// Position of the wanted tile inside the cached image, in tile units.
  final int column;
  final int row;

  final Uint8List bytes;

  /// Decodes the cached image and crops out the wanted tile's area.
  Future<ui.Image> crop() async {
    final codec = await ui.instantiateImageCodec(bytes);
    final parent = (await codec.getNextFrame()).image;
    codec.dispose();
    if (levels == 0) return parent;
    final size = parent.width.toDouble();
    final part = size / (1 << levels);
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawImageRect(
      parent,
      Rect.fromLTWH(column * part, row * part, part, part),
      Rect.fromLTWH(0, 0, size, size),
      Paint()..filterQuality = FilterQuality.medium,
    );
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(parent.width, parent.width);
    } finally {
      picture.dispose();
      parent.dispose();
    }
  }
}

/// Loads [network] and, while it is slow or after it fails, shows the stand-in
/// from [findFallback].
@immutable
class FallbackTileImage extends ImageProvider<FallbackTileImage> {
  const FallbackTileImage({
    required this.network,
    required this.cancelLoading,
    required this.findFallback,
  });

  final ImageProvider network;
  final Future<void> cancelLoading;
  final Future<TileFallback?> Function() findFallback;

  /// A healthy network answers before this, so a normal load never pays for
  /// a stand-in.
  static const Duration fallbackDelay = Duration(milliseconds: 150);

  @override
  Future<FallbackTileImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
          FallbackTileImage key, ImageDecoderCallback decode) =>
      _FallbackTileCompleter(key, decode);

  @override
  bool operator ==(Object other) =>
      other is FallbackTileImage && other.network == network;

  @override
  int get hashCode => network.hashCode;
}

class _FallbackTileCompleter extends ImageStreamCompleter {
  _FallbackTileCompleter(this._key, ImageDecoderCallback decode) {
    // Loaded directly rather than resolved, so the image cache holds this tile
    // once (under this completer) instead of twice.
    // ignore: invalid_use_of_protected_member
    _network = _key.network.loadImage(_key.network, decode);
    _listener = ImageStreamListener(_onNetworkImage, onError: _onNetworkError);
    _network.addListener(_listener);
    _timer = Timer(FallbackTileImage.fallbackDelay, _startFallback);
    _key.cancelLoading.then((_) => _timer.cancel());
    addOnLastListenerRemovedCallback(() {
      _timer.cancel();
      _network.removeListener(_listener);
    });
  }

  final FallbackTileImage _key;
  late final ImageStreamCompleter _network;
  late final ImageStreamListener _listener;
  late final Timer _timer;
  bool _settled = false;
  bool _showedFallback = false;
  Future<void>? _fallback;

  void _onNetworkImage(ImageInfo image, bool synchronousCall) {
    _settled = true;
    _timer.cancel();
    setImage(image);
  }

  Future<void> _onNetworkError(Object error, StackTrace? stack) async {
    _timer.cancel();
    _startFallback();
    await _fallback;
    _settled = true;
    // Let a later view retry the network instead of reusing this result.
    PaintingBinding.instance.imageCache.evict(_key);
    if (!_showedFallback) {
      reportError(
        context: ErrorDescription('loading a map tile'),
        exception: error,
        stack: stack,
        silent: true,
      );
    }
  }

  void _startFallback() {
    if (_settled || _fallback != null) return;
    _fallback = () async {
      final fallback = await _key.findFallback();
      if (fallback == null || _settled) return;
      final image = await fallback.crop();
      if (_settled) {
        image.dispose();
        return;
      }
      _showedFallback = true;
      setImage(ImageInfo(image: image));
    }()
        .catchError((Object _) {});
  }
}

/// Keeps each cached tile fresh for at least [minimum].
///
/// flutter_map dates a tile's freshness as `max-age` minus the CDN's `Age`.
/// OpenStreetMap's CDN often serves tiles that are days old against a
/// `max-age` of a few hours, so they arrive already stale and every relaunch
/// asks the server for each tile again. OpenStreetMap's own headers allow a
/// stale tile for 7 days (`stale-while-revalidate=604800`); a day is well
/// inside that, and a campus map rarely changes faster.
class FreshForAtLeast implements MapCachingProvider {
  FreshForAtLeast(this._inner,
      {this.minimum = const Duration(days: 1), DateTime Function()? now})
      : _now = now ?? DateTime.timestamp;

  final MapCachingProvider _inner;
  final Duration minimum;
  final DateTime Function() _now;

  @override
  bool get isSupported => _inner.isSupported;

  @override
  Future<CachedMapTile?> getTile(String url) => _inner.getTile(url);

  @override
  Future<void> putTile({
    required String url,
    required CachedMapTileMetadata metadata,
    Uint8List? bytes,
  }) {
    final floor = _now().add(minimum);
    return _inner.putTile(
      url: url,
      bytes: bytes,
      metadata: metadata.staleAt.isAfter(floor)
          ? metadata
          : CachedMapTileMetadata(
              staleAt: floor,
              lastModified: metadata.lastModified,
              etag: metadata.etag,
            ),
    );
  }
}
