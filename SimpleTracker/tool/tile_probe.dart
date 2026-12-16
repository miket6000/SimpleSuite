import 'dart:io';
import 'package:dio/dio.dart';
import 'package:dio_cache_interceptor/dio_cache_interceptor.dart';
import 'package:http_cache_file_store/http_cache_file_store.dart';

/// Headless probe of the exact HTTP stack SimpleTracker's map uses for tile
/// downloads: Dio + DioCacheInterceptor + FileCacheStore + forceCache, the
/// same defaults CachedTileProvider builds. Run from SimpleTracker/:
///   dart run tool/tile_probe.dart [arCGIS|osm]
Future<void> main(List<String> args) async {
  final useArcgis = args.isNotEmpty && args.first == 'arcgis';
  final url = useArcgis
      ? 'https://server.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer/tile/10/163/403'
      : 'https://tile.openstreetmap.org/10/163/403.png';

  final store = FileCacheStore('/tmp/opencode/tileprobe');
  final dio = Dio();
  dio.interceptors.add(DioCacheInterceptor(
    options: CacheOptions(
      store: store,
      policy: CachePolicy.forceCache,
      maxStale: const Duration(days: 30),
      hitCacheOnNetworkFailure: true,
    ),
  ));

  final ua = 'com.example.gps_tracker flutter_map';
  Future<void> fetch(String label) async {
    final sw = Stopwatch()..start();
    try {
      final r = await dio.get<List<int>>(url,
          options: Options(
            responseType: ResponseType.bytes,
            headers: {'User-Agent': ua},
          ));
      stdout.writeln(
          '$label: OK ${r.statusCode} ${r.data!.length}B in ${sw.elapsed}');
    } catch (e) {
      stdout.writeln('$label: FAIL ${e.runtimeType} in ${sw.elapsed}\n    $e');
    }
  }

  await fetch('cold (network)   ');
  await store.clean();
  await fetch('warm (cache hit) ');

  // A tile that is definitely NOT in the probe cache: new-area download.
  const fresh =
      'https://tile.openstreetmap.org/12/2047/1362.png';
  final sw2 = Stopwatch()..start();
  try {
    final r = await dio.get<List<int>>(fresh,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {'User-Agent': ua},
        ));
    stdout.writeln(
        'uncached-new     : OK ${r.statusCode} ${r.data!.length}B in ${sw2.elapsed}');
  } catch (e) {
    stdout.writeln(
        'uncached-new     : FAIL ${e.runtimeType} in ${sw2.elapsed}\n    $e');
  }
  exit(0);
}
