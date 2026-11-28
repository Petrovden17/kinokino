import 'package:dio/dio.dart';
import '../models/media_item.dart';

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

  Future<({List<MediaItem> recommendations, List<MediaItem> similar})> loadRelated({
    required int tmdbId, required String mediaType,
  }) async {
    if (tmdbId <= 0 || (mediaType != 'movie' && mediaType != 'tv')) {
      return (recommendations: const <MediaItem>[], similar: const <MediaItem>[]);
    }
    final type = mediaType == 'tv' ? 'show' : 'movie';
    final lookup = await _dio.get('/search/tmdb/$tmdbId', queryParameters: {
      'type': type, 'extended': 'full',
    });
    final lookupRows = lookup.data is List ? lookup.data as List : const [];
    Map<String, dynamic>? current;
    for (final row in lookupRows.whereType<Map>()) {
      final value = row[type];
      if (value is Map) { current = Map<String, dynamic>.from(value); break; }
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
    final similar = _toMediaItems(relatedRows, type, tmdbId);
    final currentGenres = (current?['genres'] as List? ?? const []).map((v) => v.toString()).toSet();
    final recommendations = _toMediaItems(popularRows, type, tmdbId).where((item) {
      if (currentGenres.isEmpty) return true;
      final data = _rawByTmdbId(popularRows, item.id);
      final genres = (data?['genres'] as List? ?? const []).map((v) => v.toString()).toSet();
      return genres.intersection(currentGenres).isNotEmpty;
    }).take(30).toList();
    return (recommendations: recommendations, similar: similar);
  }

  List<MediaItem> _toMediaItems(List rows, String type, int excludeId) {
    final unique = <int, MediaItem>{};
    for (final row in rows.whereType<Map>()) {
      final data = Map<String, dynamic>.from(row);
      final ids = data['ids'];
      if (ids is! Map) continue;
      final rawId = ids['tmdb'];
      final id = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
      final title = (data['title'] ?? '').toString().trim();
      if (id <= 0 || id == excludeId || title.isEmpty) continue;
      final rating = data['rating'], votes = data['votes'];
      unique[id] = MediaItem(
        id: id, title: title, overview: (data['overview'] ?? '').toString(),
        // The related endpoint has a year, not a complete release date.
        releaseDate: '', voteAverage: rating is num ? rating.toDouble() : 0,
        voteCount: votes is num ? votes.toInt() : 0, mediaType: type == 'show' ? 'tv' : 'movie',
      );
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