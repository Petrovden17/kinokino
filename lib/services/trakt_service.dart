import 'package:dio/dio.dart';
import '../models/media_item.dart';
import 'tmdb_service.dart';

class TraktService {
  TraktService() : _dio = Dio(BaseOptions(
    baseUrl: 'https://api.trakt.tv',
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(seconds: 18),
    headers: const {
      'trakt-api-key': _clientId,
      'trakt-api-version': '2',
      'Content-Type': 'application/json',
    },
  ));

  // Public application Client ID; no Client Secret or user OAuth is needed.
  static const String _clientId = 'gGRbLxz1lUf95vKattwpWJ7PVFRKIypz7eRTMcE_HZY';
  final Dio _dio;
  final TmdbService _tmdb = TmdbService();

  Future<({List<MediaItem> recommendations, List<MediaItem> similar})> loadRelated({
    required int tmdbId, required String mediaType,
  }) async {
    if (tmdbId <= 0 || (mediaType != 'movie' && mediaType != 'tv')) {
      return (recommendations: const <MediaItem>[], similar: const <MediaItem>[]);
    }
    final type = mediaType == 'tv' ? 'show' : 'movie';
    Map<String, dynamic>? current;
    try {
      final lookup = await _dio.get('/search/tmdb/$tmdbId', queryParameters: {
        'type': type, 'extended': 'full',
      });
      final lookupRows = lookup.data is List ? lookup.data as List : const [];
      for (final row in lookupRows.whereType<Map>()) {
        final value = row[type];
        if (value is Map) { current = Map<String, dynamic>.from(value); break; }
      }
    } on DioException catch (error) {
      print('[KinoKino][Trakt] TMDB ID lookup failed: ${error.response?.statusCode ?? error.message}');
    }
    if (current == null) {
      try {
        final title = await _tmdb.details(tmdbId, type: mediaType);
        final queryTitle = (title['original_title'] ?? title['original_name'] ??
            title['title'] ?? title['name'] ?? '').toString().trim();
        if (queryTitle.isNotEmpty) {
          final search = await _dio.get('/search/$type', queryParameters: {
            'query': queryTitle, 'extended': 'full', 'limit': 10,
          });
          final candidates = search.data is List ? search.data as List : const [];
          final date = (title['release_date'] ?? title['first_air_date'] ?? '').toString();
          final year = date.length >= 4 ? date.substring(0, 4) : '';
          for (final row in candidates.whereType<Map>()) {
            final value = row[type];
            if (value is! Map) continue;
            final candidate = Map<String, dynamic>.from(value);
            final candidateTitle = (candidate['title'] ?? '').toString().toLowerCase();
            final candidateYear = candidate['year']?.toString() ?? '';
            if (candidateTitle == queryTitle.toLowerCase() &&
                (year.isEmpty || candidateYear.isEmpty || candidateYear == year)) {
              current = candidate;
              break;
            }
          }
        }
      } catch (error) {
        print('[KinoKino][Trakt] title lookup fallback failed: $error');
      }
    }
    final ids = current?['ids'];
    final rawTraktId = ids is Map ? ids['trakt'] : null;
    final traktId = rawTraktId is num ? rawTraktId.toInt() : int.tryParse('$rawTraktId') ?? 0;
    if (traktId <= 0) {
      return (recommendations: const <MediaItem>[], similar: const <MediaItem>[]);
    }
    final popularPath = type == 'show' ? '/shows/popular' : '/movies/popular';
    final relatedPath = type == 'show' ? '/shows/$traktId/related' : '/movies/$traktId/related';
    final responses = await Future.wait([
      _dio.get(relatedPath, queryParameters: {'extended': 'full', 'limit': 30}),
      _dio.get(popularPath, queryParameters: {'extended': 'full', 'limit': 100}),
    ]);
    final relatedRows = responses[0].data is List ? responses[0].data as List : const [];
    final popularRows = responses[1].data is List ? responses[1].data as List : const [];
    final similar = await _toMediaItems(relatedRows, type, tmdbId);
    final currentGenres = (current?['genres'] as List? ?? const []).map((v) => v.toString()).toSet();
    final recommendations = (await _toMediaItems(popularRows, type, tmdbId)).where((item) {
      if (currentGenres.isEmpty) return true;
      final data = _rawByTmdbId(popularRows, item.id);
      final genres = (data?['genres'] as List? ?? const []).map((v) => v.toString()).toSet();
      return genres.intersection(currentGenres).isNotEmpty;
    }).take(30).toList();
    return (recommendations: recommendations, similar: similar);
  }

  Future<List<MediaItem>> _toMediaItems(List rows, String type, int excludeId) async {
    final unique = <int, MediaItem>{};
    final candidates = rows.whereType<Map>().take(40).toList();
    final mapped = await Future.wait(candidates.map((row) async {
      final data = Map<String, dynamic>.from(row);
      final ids = data['ids'] is Map ? data['ids'] as Map : const {};
      final rawId = ids['tmdb'];
      var id = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
      final title = (data['title'] ?? '').toString().trim();
      if (title.isEmpty) return null;
      final mediaType = type == 'show' ? 'tv' : 'movie';
      if (id > 0) {
        try {
          final details = await _tmdb.details(id, type: mediaType)
              .timeout(const Duration(seconds: 8));
          details['media_type'] = mediaType;
          final item = MediaItem.fromJson(details);
          if (item.id > 0 && item.id != excludeId) return item;
        } catch (error) {
          print('[KinoKino][Trakt] TMDB hydration failed for $id: $error');
        }
      } else {
        final imdb = (ids['imdb'] ?? '').toString();
        if (imdb.startsWith('tt')) {
          try {
            final matches = await _tmdb.findByExternalId(
              imdb, mediaType: mediaType,
            ).timeout(const Duration(seconds: 8));
            if (matches.isNotEmpty && matches.first.id != excludeId) {
              return matches.first;
            }
          } catch (error) {
            print('[KinoKino][Trakt] IMDb-to-TMDB lookup failed for $imdb: $error');
          }
        }
        try {
          final rawYear = data['year'];
          final year = rawYear is num ? rawYear.toInt() : int.tryParse('$rawYear');
          final matches = await _tmdb.searchRelated(
            title, mediaType: mediaType, year: year,
          ).timeout(const Duration(seconds: 8));
          if (matches.isNotEmpty && matches.first.id != excludeId) {
            return matches.first;
          }
        } catch (error) {
          print('[KinoKino][Trakt] title-to-TMDB lookup failed for $title: $error');
        }
      }
      id = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
      if (id <= 0 || id == excludeId) return null;
      final rating = data['rating'], votes = data['votes'];
      return MediaItem(
        id: id, title: title, overview: (data['overview'] ?? '').toString(),
        releaseDate: '', voteAverage: rating is num ? rating.toDouble() : 0,
        voteCount: votes is num ? votes.toInt() : 0, mediaType: mediaType,
      );
    }));
    for (final item in mapped.whereType<MediaItem>()) {
      unique.putIfAbsent(item.id, () => item);
    }
    return unique.values.toList();
  }

  Map<String, dynamic>? _rawByTmdbId(List rows, int tmdbId) {
    for (final row in rows.whereType<Map>()) {
      final ids = row['ids'];
      if (ids is! Map) continue;
      final raw = ids['tmdb'];
      final id = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
      if (id == tmdbId) return Map<String, dynamic>.from(row);
    }
    return null;
  }
}