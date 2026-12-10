import 'package:supabase_flutter/supabase_flutter.dart';

/// Облачная библиотека пользователя. Доступ ограничен RLS-политиками Supabase.
class LocalDatabase {
  static SupabaseClient get _client => Supabase.instance.client;
  static String get _userId {
    final id = _client.auth.currentUser?.id;
    if (id == null) throw StateError('Войди в аккаунт, чтобы открыть библиотеку.');
    return id;
  }

  static Map<String, dynamic> _mediaJson(
    int id, String title, String? poster, String mediaType, {String releaseDate = '', double voteAverage = 0, int voteCount = 0}
  ) => {
    'id': id,
    'title': title,
    'posterPath': poster,
    'mediaType': mediaType,
    'releaseDate': releaseDate,
    'voteAverage': voteAverage,
    'voteCount': voteCount,
  };

  static Map<String, Object?> _libraryRow(Map<String, dynamic> row, {String? ratingField, String? dateField}) {
    final media = Map<String, dynamic>.from(row['media'] as Map? ?? const {});
    return {
      'id': row['media_id'],
      'title': media['title'] ?? 'Без названия',
      'poster_path': media['posterPath'],
      'media_type': row['media_type'] ?? media['mediaType'] ?? 'movie',
      'release_date': media['releaseDate'] ?? '',
      'is_favorite': ratingField == null ? 1 : 0,
      'user_rating': ratingField == null ? null : row[ratingField],
      'vote_average': media['voteAverage'] ?? 0,
      'vote_count': media['voteCount'] ?? 0,
      'last_opened': dateField == null ? null : row[dateField],
    };
  }

  static Future<void> setFavorite(
    int id, String title, String? poster, bool value, {String mediaType = 'movie', String releaseDate = '', double voteAverage = 0, int voteCount = 0}
  ) async {
    final userId = _userId;
    final query = _client.from('favorites');
    if (value) {
      await query.upsert({
        'user_id': userId,
        'media_id': id,
        'media_type': mediaType,
        'media': _mediaJson(id, title, poster, mediaType, releaseDate: releaseDate, voteAverage: voteAverage, voteCount: voteCount),
      }, onConflict: 'user_id,media_id,media_type');
    } else {
      await query.delete()
        .eq('user_id', userId).eq('media_id', id).eq('media_type', mediaType);
    }
  }

  static Future<void> recordOpen(
    int id, String title, String? poster, {String mediaType = 'movie', String releaseDate = '', double voteAverage = 0, int voteCount = 0}
  ) async {
    await _client.from('watch_history').insert({
      'user_id': _userId,
      'media_id': id,
      'media_type': mediaType,
      'media': _mediaJson(id, title, poster, mediaType, releaseDate: releaseDate, voteAverage: voteAverage, voteCount: voteCount),
      'watched_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  static Future<void> setRating(
    int id, String title, String? poster, double rating, {String mediaType = 'movie', String releaseDate = '', double voteAverage = 0, int voteCount = 0}
  ) async {
    await _client.from('ratings').upsert({
      'user_id': _userId,
      'media_id': id,
      'media_type': mediaType,
      'rating': rating,
      'media': _mediaJson(id, title, poster, mediaType, releaseDate: releaseDate, voteAverage: voteAverage, voteCount: voteCount),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'user_id,media_id,media_type');
  }

  static Future<List<Map<String, Object?>>> favorites() async {
    final rows = await _client.from('favorites').select()
      .eq('user_id', _userId).order('created_at', ascending: false);
    return (rows as List).map((e) => _libraryRow(Map<String, dynamic>.from(e as Map))).toList();
  }

  static Future<List<Map<String, Object?>>> history() async {
    final rows = await _client.from('watch_history').select()
      .eq('user_id', _userId).order('watched_at', ascending: false).limit(100);
    return (rows as List).map((e) => _libraryRow(
      Map<String, dynamic>.from(e as Map), dateField: 'watched_at',
    )).toList();
  }

  static Future<List<Map<String, Object?>>> ratings() async {
    final rows = await _client.from('ratings').select()
      .eq('user_id', _userId).order('rating', ascending: false);
    return (rows as List).map((e) => _libraryRow(
      Map<String, dynamic>.from(e as Map), ratingField: 'rating',
    )).toList();
  }
  static Future<double?> getRating(int id, {String mediaType = 'movie'}) async {
    final row = await _client.from('ratings').select('rating')
      .eq('user_id', _userId).eq('media_id', id).eq('media_type', mediaType)
      .maybeSingle();
    final value = row?['rating'];
    return value is num ? value.toDouble() : double.tryParse('$value');
  }
}
