import 'package:dio/dio.dart';
import '../models/media_item.dart';

class TmdbService {
  TmdbService() : _dio = Dio(BaseOptions(
    baseUrl: 'https://kinokino-tmdb.get46-get47.workers.dev',
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 20),
    queryParameters: const {'language': 'ru-RU'},
  ));

  final Dio _dio;
  bool get isConfigured => true;

  Future<List<MediaItem>> trending({int page = 1}) =>
      _list('/3/trending/all/week', extra: {'page': page});

  Future<List<MediaItem>> popular({String type = 'movie', int page = 1}) =>
      _list('/3/$type/popular', extra: {'page': page});

  Future<List<MediaItem>> search(String query, {int page = 1}) async {
    if (query.trim().isEmpty) return const [];
    return _list('/3/search/multi', extra: {
      'query': query.trim(),
      'include_adult': false,
      'page': page,
    });
  }

  Future<List<Map<String, dynamic>>> genres({String type = 'movie'}) async {
    final response = await _dio.get('/3/genre/$type/list');
    final list = (response.data['genres'] as List? ?? const []);
    return list.whereType<Map>()
        .map((e) => Map<String, dynamic>.from(e)).toList();
  }

  Future<List<MediaItem>> discover({
    String type = 'movie',
    int? genreId,
    String sortBy = 'popularity.desc',
    int? year,
    double? minRating,
    int page = 1,
    bool requireRussianTitle = false,
    bool requireConfirmedRelease = true,
  }) async {
    final params = <String, dynamic>{
      'sort_by': sortBy,
      'include_adult': false,
      'page': page,
    };
    if (genreId != null) params['with_genres'] = genreId;
    if (year != null) params['primary_release_year'] = year;
    if (minRating != null) params['vote_average.gte'] = minRating;
    return _list('/3/discover/$type', extra: params,
        requireRussianTitle: requireRussianTitle,
        requireConfirmedRelease: requireConfirmedRelease);
  }

  Future<Map<String, dynamic>> details(int id, {String type = 'movie'}) async {
    final response = await _dio.get('/3/$type/$id', queryParameters: {
      'append_to_response': 'credits,videos,similar,recommendations',
    });
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> externalIds(int id, {String type = 'movie'}) async {
    final response = await _dio.get('/3/$type/$id/external_ids');
    return Map<String, dynamic>.from(response.data);
  }

  Future<List<MediaItem>> recommendations(int id, {String type = 'movie'}) =>
      _relatedList('/3/$type/$id/recommendations', type: type, excludeId: id);

  Future<List<MediaItem>> similar(int id, {String type = 'movie'}) =>
      _relatedList('/3/$type/$id/similar', type: type, excludeId: id);

  Future<List<MediaItem>> _relatedList(
    String path, {required String type, required int excludeId}
  ) async {
    print('[KinoKino][TMDB] GET ${_dio.options.baseUrl}$path');
    late Response<dynamic> response;
    try {
      response = await _dio.get(path);
    } on DioException catch (error) {
      print('[KinoKino][TMDB] request failed: ${error.response?.statusCode ?? 'no status'}; '
          'url=${error.requestOptions.uri}; message=${error.message}; '
          'body=${error.response?.data}');
      rethrow;
    } catch (error) {
      print('[KinoKino][TMDB] unexpected request error for $path: $error');
      rethrow;
    }
    final payload = response.data;
    if (payload is! Map) {
      print('[KinoKino][TMDB] unexpected payload type for $path: ${payload.runtimeType}');
      return const [];
    }
    final rows = payload['results'];
    if (rows is! List) {
      print('[KinoKino][TMDB] response has no results array for $path; keys=${payload.keys}');
      return const [];
    }
    print('[KinoKino][TMDB] $path returned ${rows.length} raw rows');

    final unique = <int, MediaItem>{};
    for (final row in rows.whereType<Map>()) {
      final json = Map<String, dynamic>.from(row);
      json['media_type'] = type;
      if (_isFutureRelease(json)) continue;
      final item = MediaItem.fromJson(json);
      if (item.id <= 0 || item.id == excludeId) continue;
      if (item.mediaType != 'movie' && item.mediaType != 'tv') continue;
      unique[item.id] = item;
    }
    return unique.values.toList();
  }

  Future<List<MediaItem>> findByExternalId(
    String externalId, {required String mediaType}
  ) async {
    final id = externalId.trim();
    if (!RegExp(r'^tt[0-9]{5,12}$').hasMatch(id)) return const [];
    final response = await _dio.get('/3/find/$id', queryParameters: {
      'external_source': 'imdb_id',
    });
    final payload = response.data;
    if (payload is! Map) return const [];
    final key = mediaType == 'tv' ? 'tv_results' : 'movie_results';
    final rows = payload[key];
    if (rows is! List) return const [];
    return rows.whereType<Map>().map((row) {
      final json = Map<String, dynamic>.from(row);
      json['media_type'] = mediaType;
      return MediaItem.fromJson(json);
    }).where((item) => item.id > 0).toList();
  }

  Future<List<MediaItem>> searchRelated(
    String query, {required String mediaType, int? year}
  ) async {
    final value = query.trim();
    if (value.length < 2) return const [];
    final response = await _dio.get('/3/search/multi', queryParameters: {
      'query': value,
      'include_adult': false,
      'page': 1,
    });
    final payload = response.data;
    final rows = payload is Map ? payload['results'] : null;
    if (rows is! List) return const [];

    final results = <MediaItem>[];
    for (final row in rows.whereType<Map>()) {
      final json = Map<String, dynamic>.from(row);
      if ((json['media_type'] ?? '').toString() != mediaType) continue;
      if (_isFutureRelease(json)) continue;
      final item = MediaItem.fromJson(json);
      if (item.id > 0) results.add(item);
    }
    if (year != null) {
      results.sort((a, b) {
        final ay = a.releaseDate.length >= 4
            ? int.tryParse(a.releaseDate.substring(0, 4)) ?? 0 : 0;
        final by = b.releaseDate.length >= 4
            ? int.tryParse(b.releaseDate.substring(0, 4)) ?? 0 : 0;
        final aScore = ay == year ? 0 : (ay - year).abs() + 1;
        final bScore = by == year ? 0 : (by - year).abs() + 1;
        return aScore.compareTo(bScore);
      });
    }
    return results;
  }

  bool _isFutureRelease(Map<String, dynamic> json) {
    final raw = (json['release_date'] ?? json['first_air_date'] ?? '')
        .toString().trim();
    if (raw.length < 10) return false;
    final date = DateTime.tryParse(raw.substring(0, 10));
    if (date == null) return false;
    final now = DateTime.now();
    return DateTime(date.year, date.month, date.day)
        .isAfter(DateTime(now.year, now.month, now.day));
  }

  Future<Map<String, dynamic>> seasonDetails(int id, int seasonNumber) async {
    final response = await _dio.get('/3/tv/$id/season/$seasonNumber');
    return Map<String, dynamic>.from(response.data);
  }

  Future<Map<String, dynamic>> watchProviders(
    int id, {String type = 'movie', String region = 'NL'}
  ) async {
    final response = await _dio.get('/3/$type/$id/watch/providers');
    final results = response.data['results'] as Map? ?? const {};
    final country = results[region] as Map? ?? const {};
    return {
      'link': country['link']?.toString(),
      'flatrate': (country['flatrate'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)).toList(),
      'rent': (country['rent'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)).toList(),
      'buy': (country['buy'] as List? ?? const [])
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e)).toList(),
    };
  }

  Future<List<MediaItem>> _list(
    String path, {
    Map<String, dynamic> extra = const {},
    bool requireRussianTitle = true,
    bool requireConfirmedRelease = true,
  }) async {
    final response = await _dio.get(path, queryParameters: extra);
    final results = (response.data['results'] as List? ?? const []);
    return results.whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where((row) => !_isFutureRelease(row))
        .map(MediaItem.fromJson)
        .where((e) => e.id != 0 &&
            (!requireRussianTitle || e.hasRussianTitle) &&
            (!requireConfirmedRelease || e.hasConfirmedRelease) &&
            (e.mediaType == 'movie' || e.mediaType == 'tv'))
        .toList();
  }
}
