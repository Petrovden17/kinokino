import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/media_item.dart';
import '../services/tmdb_service.dart';
import '../services/kinopoisk_service.dart';
import '../services/internet_archive_service.dart';
import '../services/local_database.dart';
import '../widgets/poster_card.dart';
import 'player_screen.dart';
import 'zagonka_screen.dart';
class MediaDetailsScreen extends StatefulWidget {
  const MediaDetailsScreen({super.key, required this.item, this.preferredAudioLanguage = 'auto', this.preferredVideoQuality = 'auto', this.tvMode = false});
  final MediaItem item;
  final bool tvMode;
  final String preferredAudioLanguage;
  final String preferredVideoQuality;
  @override State<MediaDetailsScreen> createState() => _MediaDetailsScreenState();
}
class _MediaDetailsScreenState extends State<MediaDetailsScreen> {
  final _tmdb = TmdbService();
  final _kinopoisk = KinopoiskService();
  Map<String, dynamic>? _kpFilm;
  int? _resolvedKinopoiskId;
  List<Map<String, dynamic>> _kpSeasons = [];
  List<Map<String, dynamic>> _kpVideos = [];

  Map<String, dynamic>? _details;
  List<MediaItem> _recommendations = [];
  List<MediaItem> _similar = [];
  bool _loading = true;
  String? _error;
  double _rating = 0;
  String get _type => ['tv', 'animated_tv'].contains(widget.item.mediaType.toLowerCase()) ? 'tv' : 'movie';
  String get _displayTitle {
    final d = _details ?? {};
    final localized = (d['title'] ?? d['name'] ?? '').toString().trim();
    return RegExp(r'[А-Яа-яЁё]').hasMatch(localized) ? localized : widget.item.title;
  }
  int get _releaseYear {
    final date = (_details?['release_date'] ?? _details?['first_air_date'] ?? widget.item.releaseDate).toString();
    final year = int.tryParse(date.length >= 4 ? date.substring(0, 4) : '') ?? 0;
    return year >= 1888 && year <= DateTime.now().year ? year : 0;
  }
  String get _preferredArchiveLanguage => widget.preferredAudioLanguage == 'original'
      ? (_details?['original_language']?.toString() ?? 'auto')
      : widget.preferredAudioLanguage;
  String get _playbackSearchTitle {
    final d = _details ?? {};
    return (d['original_title'] ?? d['original_name'] ?? d['title'] ?? d['name'] ?? widget.item.title).toString();
  }
  @override
  void initState() {
    super.initState();
    _load();
    LocalDatabase.getRating(widget.item.id, mediaType: _type).then((value) {
      if (mounted && value != null) setState(() => _rating = value);
    }).catchError((_) {});
    LocalDatabase.recordOpen(
      widget.item.id, widget.item.title, widget.item.posterPath,
      mediaType: _type, releaseDate: widget.item.releaseDate,
      voteAverage: widget.item.voteAverage, voteCount: widget.item.voteCount,
    ).catchError((_) {});
  }

  int _yearFromDetails(Map<String, dynamic>? details, String fallbackDate) {
    final raw = (details?['release_date'] ?? details?['first_air_date'] ?? fallbackDate).toString();
    return raw.length >= 4 ? int.tryParse(raw.substring(0, 4)) ?? 0 : 0;
  }

  Future<Map<String, dynamic>?> _findKinopoiskMatch(
    Map<String, dynamic>? details,
  ) async {
    // Use the verified TMDB → Kinopoisk mapping first. This avoids repeating
    // fragile title searches every time the user opens a film and makes the
    // already-imported catalogue actually participate in playback.
    try {
      final cached = await _kinopoisk.cachedMatch(
        widget.item.id,
        mediaType: _type,
        fallbackTitle: (details?['title'] ?? details?['name'] ?? widget.item.title).toString(),
      ).timeout(const Duration(seconds: 5));
      final cachedId = cached?['filmId'];
      final parsedCachedId = cachedId is num ? cachedId.toInt() : int.tryParse('$cachedId') ?? 0;
      if (parsedCachedId > 0) return cached;
    } catch (e) {
      debugPrint('[KinoKino] cached Kinopoisk mapping unavailable: $e');
    }

    final localizedTitle = (details?['title'] ?? details?['name'] ?? widget.item.title).toString().trim();
    final originalTitle = (details?['original_title'] ?? details?['original_name'] ?? '').toString().trim();
    final releaseYear = _yearFromDetails(details, widget.item.releaseDate);
    final queries = <String>{
      if (localizedTitle.length >= 2) localizedTitle,
      if (originalTitle.length >= 2) originalTitle,
      if (widget.item.title.trim().length >= 2) widget.item.title.trim(),
      if (releaseYear > 0 && localizedTitle.length >= 2) '$localizedTitle $releaseYear',
      if (releaseYear > 0 && originalTitle.length >= 2) '$originalTitle $releaseYear',
    };

    // Resolve title variants concurrently. The previous sequential lookups
    // could leave the play button stuck on "Получаем ID…" for minutes.
    final candidateBatches = await Future.wait(
      queries.map((query) async {
        try {
          return await _kinopoisk.search(query).timeout(const Duration(seconds: 14));
        } catch (e) {
          debugPrint('[KinoKino] Kinopoisk title lookup failed for "$query": $e');
          return <Map<String, dynamic>>[];
        }
      }),
    );
    final candidates = <Map<String, dynamic>>[
      for (final batch in candidateBatches) ...batch,
    ];

    // Prefer exact IMDb cross-reference over title-only matching.
    // A failure in one external-ID provider must not disable the other.
    Map<String, dynamic> external = {};
    try {
      external = await _tmdb.externalIds(widget.item.id, type: _type)
          .timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('[KinoKino] TMDB external IDs lookup failed: $e');
    }
    final imdbId = external['imdb_id']?.toString() ?? '';
    if (imdbId.isNotEmpty) {
      try {
        candidates.addAll(await _kinopoisk.byImdbId(imdbId)
            .timeout(const Duration(seconds: 8)));
      } catch (e) {
        debugPrint('[KinoKino] IMDb-to-Kinopoisk lookup failed: $e');
      }
    }
    final wikidataId = external['wikidata_id']?.toString() ?? '';
    if (wikidataId.isNotEmpty) {
      try {
        candidates.addAll(await _kinopoisk.byWikidataId(wikidataId)
            .timeout(const Duration(seconds: 8)));
      } catch (e) {
        debugPrint('[KinoKino] Wikidata ID lookup failed: $e');
      }
    }

    return _selectKinopoiskMatch(
      candidates,
      details: details,
      year: _yearFromDetails(details, widget.item.releaseDate),
      isSeries: _type == 'tv',
    );
  }

  Map<String, dynamic>? _selectKinopoiskMatch(
    List<Map<String, dynamic>> candidates, {
    required Map<String, dynamic>? details,
    required int year,
    required bool isSeries,
  }) {
    String norm(dynamic value) => (value ?? '').toString().toLowerCase()
        .replaceAll(RegExp(r'[^a-zа-яё0-9]+', unicode: true), ' ')
        .trim();
    final expectedTitles = <String>{
      norm(details?['title']), norm(details?['name']),
      norm(details?['original_title']), norm(details?['original_name']),
      norm(widget.item.title),
    }..remove('');
    final unique = <int, Map<String, dynamic>>{};
    for (final candidate in candidates) {
      final rawId = candidate['filmId'] ?? candidate['kinopoiskId'] ??
          candidate['kinopoisk_id'] ?? candidate['id'];
      final id = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
      if (id > 0) unique[id] = candidate;
    }
    final ranked = unique.values.map((candidate) {
      final candidateTitles = <String>{
        norm(candidate['nameRu']), norm(candidate['nameEn']),
        norm(candidate['nameOriginal']), norm(candidate['name']),
      }..remove('');
      var titleScore = 0.0;
      for (final expected in expectedTitles) {
        final expectedWords = expected.split(' ').where((word) => word.length > 1).toSet();
        for (final actual in candidateTitles) {
          if (actual == expected) {
            titleScore = 100;
          } else if (actual.contains(expected) || expected.contains(actual)) {
            titleScore = titleScore < 85 ? 85 : titleScore;
          } else {
            final actualWords = actual.split(' ').where((word) => word.length > 1).toSet();
            if (expectedWords.isNotEmpty && actualWords.isNotEmpty) {
              final overlap = expectedWords.intersection(actualWords).length /
                  expectedWords.union(actualWords).length;
              final score = overlap * 80;
              if (score > titleScore) titleScore = score;
            }
          }
        }
      }
      final candidateYear = int.tryParse((candidate['year'] ??
          candidate['startYear'] ?? '').toString()) ?? 0;
      final rawType = (candidate['type'] ?? '').toString().toUpperCase();
      final candidateIsSeries = rawType.contains('TV') ||
          rawType.contains('SERIES') || rawType.contains('MINI');
      final typeKnown = rawType.isNotEmpty;
      final yearScore = year == 0 || candidateYear == 0
          ? 0 : (candidateYear == year ? 20 : -35);
      final typeScore = !typeKnown ? 0 : (candidateIsSeries == isSeries ? 15 : -35);
      return (candidate: candidate, score: titleScore + yearScore + typeScore);
    }).where((entry) => entry.score >= 65).toList()
      ..sort((a, b) => b.score.compareTo(a.score));
    return ranked.isEmpty ? null : ranked.first.candidate;
  }

  Future<void> _load() async {
    Map<String, dynamic>? details;
    String? error;
    try {
      details = await _tmdb.details(widget.item.id, type: _type);
    } catch (e) {
      error = e.toString();
    }
    // Kinopoisk supplements catalogue metadata. Its private token remains server-side.
    Map<String, dynamic>? kpFilm;
    List<Map<String, dynamic>> kpSeasons = [];
    List<Map<String, dynamic>> kpVideos = [];
    try {
      final selected = await _findKinopoiskMatch(details);
      if (selected != null) {
        final rawId = selected['filmId'] ?? selected['kinopoiskId'] ??
            selected['kinopoisk_id'] ?? selected['id'];
        final id = rawId is num ? rawId.toInt() : int.tryParse('$rawId') ?? 0;
        if (id > 0) {
          _resolvedKinopoiskId = id;
          try { kpFilm = await _kinopoisk.film(id); } catch (_) {}
          if (_type == 'tv') {
            try { kpSeasons = await _kinopoisk.seasons(id); } catch (_) {}
          }
          try { kpVideos = await _kinopoisk.videos(id); } catch (_) {}
        }
      }
    } catch (_) {
      // Keep the TMDB catalogue usable if the optional metadata API is unavailable.
    }
    // Keep similar titles and recommendations separate so neither endpoint
    // can hide the other and each section can be loaded independently.
    List<MediaItem> recommendations = [];
    List<MediaItem> similar = [];
    try {
      recommendations = await _tmdb.recommendations(widget.item.id, type: _type);
    } catch (_) {}
    try {
      similar = await _tmdb.similar(widget.item.id, type: _type);
    } catch (_) {}
    if (details != null) {
      if (recommendations.isEmpty) {
        recommendations = _relatedFallback(details, const ['recommendations', 'similar']);
      }
      if (similar.isEmpty) {
        similar = _relatedFallback(details, const ['similar', 'recommendations']);
      }
    }
    final recommendationsById = <String, MediaItem>{
      for (final item in recommendations)
        if (item.id != widget.item.id) '${item.mediaType}:${item.id}': item,
    };
    final similarById = <String, MediaItem>{
      for (final item in similar)
        if (item.id != widget.item.id) '${item.mediaType}:${item.id}': item,
    };
    if (mounted) setState(() {
      _details = details;
      _kpFilm = kpFilm;
      _kpSeasons = kpSeasons;
      _kpVideos = kpVideos;
      _recommendations = recommendationsById.values.toList();
      _similar = similarById.values.toList();
      _error = error;
      _loading = false;
    });
  }

  List<MediaItem> _relatedFallback(Map<String, dynamic> details, List<String> keys) {
    final found = <String, MediaItem>{};
    for (final key in keys) {
      final section = details[key];
      final rows = (section is Map ? section['results'] : null) as List? ?? const [];
      for (final row in rows.whereType<Map>()) {
        final data = Map<String, dynamic>.from(row);
        data.putIfAbsent('media_type', () => _type);
        final item = MediaItem.fromJson(data);
        if (item.id != widget.item.id && item.hasConfirmedRelease &&
            (item.mediaType == 'movie' || item.mediaType == 'tv')) {
          found['${item.mediaType}:${item.id}'] = item;
        }
      }
    }
    return found.values.toList();
  }

  Widget _relatedSection(String title, List<MediaItem> items) {
    if (items.isEmpty) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
        child: Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      ),
      SizedBox(height: 250, child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 18),
        scrollDirection: Axis.horizontal,
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(width: 12),
        itemBuilder: (_, i) => PosterCard(
          item: items[i],
          onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) =>
            MediaDetailsScreen(
              item: items[i],
              preferredAudioLanguage: widget.preferredAudioLanguage,
              preferredVideoQuality: widget.preferredVideoQuality,
              tvMode: widget.tvMode,
            ))),
        ),
      )),
    ]);
  }

  Future<Map<String, dynamic>?> _chooseEpisode() async {
    final tmdbSeasons = (_details?['seasons'] as List? ?? const [])
        .whereType<Map>()
        .where((s) => (s['episode_count'] as num? ?? 0) > 0)
        .toList();
    final seasons = tmdbSeasons.isNotEmpty
        ? tmdbSeasons
        : _kpSeasons.where((s) => (s['episodes'] as List? ?? const []).isNotEmpty)
            .map((s) => <String, dynamic>{
              'season_number': s['number'],
              'episode_count': (s['episodes'] as List? ?? const []).length,
              'name': 'Сезон ${s['number']}',
              '_kinopoisk_season': s,
            }).toList();
    if (seasons.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('TMDB пока не содержит список сезонов этого сериала.')));
      return null;
    }
    final season = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Выбери сезон'),
        content: SizedBox(width: 420, child: ListView(
          shrinkWrap: true,
          children: seasons.map((s) => ListTile(
            title: Text((s['name'] ?? 'Сезон ${s['season_number']}').toString()),
            subtitle: Text('${s['episode_count']} эпизодов'),
            onTap: () => Navigator.pop(ctx, Map<String, dynamic>.from(s)),
          )).toList(),
        )),
      ),
    );
    if (season == null || !mounted) return null;
    final seasonNumber = (season['season_number'] as num?)?.toInt() ?? 1;
    final kpSeason = season['_kinopoisk_season'];
    List<Map<String, dynamic>> episodes;
    if (kpSeason is Map) {
      final today = DateTime.now();
      episodes = (kpSeason['episodes'] as List? ?? const [])
          .whereType<Map>()
          .map((episode) => <String, dynamic>{
            'episode_number': episode['episodeNumber'],
            'name': episode['nameRu'] ?? episode['nameEn'] ?? 'Эпизод',
            'air_date': episode['releaseDate'] ?? '',
            'season_number': episode['seasonNumber'] ?? seasonNumber,
            'runtime': 0,
            'overview': episode['synopsis'] ?? '',
          })
          .where((episode) {
            final raw = (episode['air_date'] ?? '').toString();
            if (raw.length < 10) return false;
            final date = DateTime.tryParse(raw.substring(0, 10));
            return date != null && !DateTime(date.year, date.month, date.day)
                .isAfter(DateTime(today.year, today.month, today.day));
          }).toList();
    } else {
      Map<String, dynamic> seasonData;
      try {
        seasonData = await _tmdb.seasonDetails(widget.item.id, seasonNumber);
      } catch (_) {
        if (mounted) ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Не удалось загрузить список эпизодов. Попробуй ещё раз.')));
        return null;
      }
      final today = DateTime.now();
      episodes = (seasonData['episodes'] as List? ?? const [])
          .whereType<Map>()
          .where((episode) {
            final raw = (episode['air_date'] ?? '').toString();
            if (raw.length < 10) return false;
            final date = DateTime.tryParse(raw.substring(0, 10));
            if (date == null) return false;
            return !DateTime(date.year, date.month, date.day)
                .isAfter(DateTime(today.year, today.month, today.day));
          }).map((e) => Map<String, dynamic>.from(e)).toList();
    }
    if (episodes.isEmpty || !mounted) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('В этом сезоне нет доступных данных об эпизодах.')));
      return null;
    }
    return showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text((season['name'] ?? 'Сезон $seasonNumber').toString()),
        content: SizedBox(width: 520, height: 420, child: ListView.builder(
          itemCount: episodes.length,
          itemBuilder: (_, i) {
            final ep = Map<String, dynamic>.from(episodes[i]);
            final number = (ep['episode_number'] as num?)?.toInt() ?? i + 1;
            final runtimeList = _details?['episode_run_time'] as List? ?? const [];
            final defaultRuntime = runtimeList.whereType<num>().isEmpty
                ? 0 : runtimeList.whereType<num>().first.toInt();
            final runtime = (ep['runtime'] as num?)?.toInt() ?? defaultRuntime;
            return ListTile(
              title: Text('$number. ${ep['name'] ?? 'Эпизод $number'}'),
              subtitle: Text(runtime > 0 ? '$runtime мин.' : 'Хронометраж не указан'),
              onTap: () => Navigator.pop(ctx, {
                ...ep,
                'season_number': seasonNumber,
                'runtime': runtime,
              }),
            );
          },
        )),
      ),
    );
  }
  Future<void> _saveRating(double value) async {
    try {
      await LocalDatabase.setRating(
        widget.item.id, _displayTitle, (_details?['poster_path'] ?? widget.item.posterPath)?.toString(),
        value, mediaType: _type,
        releaseDate: (_details?['release_date'] ?? _details?['first_air_date'] ?? widget.item.releaseDate).toString(),
        voteAverage: (_details?['vote_average'] as num?)?.toDouble() ?? widget.item.voteAverage,
        voteCount: (_details?['vote_count'] as num?)?.toInt() ?? widget.item.voteCount,
      );
      if (!mounted) return;
      setState(() => _rating = value);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Оценка сохранена')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Не удалось сохранить оценку: $e')),
      );
    }
  }
  Future<ArchiveVideo?> _resolveEpisodeSource(Map<String, dynamic> episode) async {
    final runtime = (episode['runtime'] as num?)?.toInt() ?? 0;
    final date = (episode['air_date'] ?? '').toString();
    final year = int.tryParse(date.length >= 4 ? date.substring(0, 4) : '') ?? _releaseYear;
    final episodeName = (episode['name'] ?? '').toString().trim();
    if (episodeName.isEmpty || year <= 0) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Для этой серии не хватает названия или года выпуска.')),
      );
      return null;
    }
    final season = (episode['season_number'] as num?)?.toInt() ?? 1;
    final number = (episode['episode_number'] as num?)?.toInt() ?? 1;
    final source = await InternetArchiveService().findLicensedVideo(
      episodeName,
      expectedRuntimeMinutes: runtime,
      expectedYear: year,
      displayTitle: '$_displayTitle · Сезон $season · Серия $number',
      preferredLanguage: _preferredArchiveLanguage,
      seriesTitle: _displayTitle,
      seasonNumber: season,
      episodeNumber: number,
    );
    if (!mounted || source == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Лицензированная запись этой серии не найдена.')),
      );
      return null;
    }
    final resolvedSource = source;
    final approved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Найден вариант серии'),
        content: Text(
          'Название в архиве: ${resolvedSource.archiveTitle}\n'
          'Год в метаданных: ${resolvedSource.releaseYear}\n'
          'Длительность: ${resolvedSource.durationSeconds > 0 ? '${(resolvedSource.durationSeconds / 60).round()} мин.' : 'не указана'}\n'
          'Лицензия: ${resolvedSource.license}',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Не та серия')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Это та серия')),
        ],
      ),
    );
    return approved == true ? resolvedSource : null;
  }

  bool _searchingPlayback = false;

  Future<Map<String, dynamic>?> _firstEpisode() async {
    final tmdbSeasons = (_details?['seasons'] as List? ?? const [])
        .whereType<Map>()
        .where((s) => (s['episode_count'] as num? ?? 0) > 0)
        .toList()
      ..sort((a, b) => ((a['season_number'] as num?)?.toInt() ?? 0)
          .compareTo((b['season_number'] as num?)?.toInt() ?? 0));
    if (tmdbSeasons.isEmpty) {
      final kpSeasons = [..._kpSeasons]
        ..sort((a, b) => ((a['number'] as num?)?.toInt() ?? 0)
            .compareTo((b['number'] as num?)?.toInt() ?? 0));
      final today = DateTime.now();
      for (final season in kpSeasons) {
        final episodes = (season['episodes'] as List? ?? const [])
            .whereType<Map>()
            .map((episode) => <String, dynamic>{
              'episode_number': episode['episodeNumber'],
              'name': episode['nameRu'] ?? episode['nameEn'] ?? 'Эпизод',
              'air_date': episode['releaseDate'] ?? '',
              'season_number': episode['seasonNumber'] ?? season['number'],
              'runtime': 0,
              'overview': episode['synopsis'] ?? '',
            }).where((episode) {
              final raw = (episode['air_date'] ?? '').toString();
              if (raw.length < 10) return false;
              final date = DateTime.tryParse(raw.substring(0, 10));
              return date != null && !DateTime(date.year, date.month, date.day)
                  .isAfter(DateTime(today.year, today.month, today.day));
            }).toList()
          ..sort((a, b) => ((a['episode_number'] as num?)?.toInt() ?? 0)
              .compareTo((b['episode_number'] as num?)?.toInt() ?? 0));
        if (episodes.isNotEmpty) return episodes.first;
      }
      return null;
    }
    final seasons = tmdbSeasons;
    final seasonNumber = (seasons.first['season_number'] as num?)?.toInt() ?? 1;
    try {
      final data = await _tmdb.seasonDetails(widget.item.id, seasonNumber);
      final today = DateTime.now();
      final episodes = (data['episodes'] as List? ?? const [])
          .whereType<Map>()
          .where((episode) {
            final raw = (episode['air_date'] ?? '').toString();
            if (raw.length < 10) return false;
            final date = DateTime.tryParse(raw.substring(0, 10));
            return date != null && !DateTime(date.year, date.month, date.day)
                .isAfter(DateTime(today.year, today.month, today.day));
          }).toList()
        ..sort((a, b) => ((a['episode_number'] as num?)?.toInt() ?? 0)
            .compareTo((b['episode_number'] as num?)?.toInt() ?? 0));
      if (episodes.isEmpty) return null;
      final ep = Map<String, dynamic>.from(episodes.first);
      final runtimeList = _details?['episode_run_time'] as List? ?? const [];
      final defaultRuntime = runtimeList.whereType<num>().isEmpty
          ? 0 : runtimeList.whereType<num>().first.toInt();
      return {
        ...ep,
        'season_number': seasonNumber,
        'runtime': (ep['runtime'] as num?)?.toInt() ?? defaultRuntime,
      };
    } catch (_) {
      return null;
    }
  }

  Future<ArchiveVideo?> _resolveInitialPlaybackSource({
    required String sourceTitle,
    required int expectedRuntime,
    required int expectedYear,
    Map<String, dynamic>? selectedEpisode,
  }) async {
    final archive = InternetArchiveService();
    final cancelToken = CancelToken();
    try {
      final source = await archive.findLicensedVideo(
        sourceTitle,
        expectedRuntimeMinutes: expectedRuntime,
        expectedYear: expectedYear,
        displayTitle: _displayTitle,
        preferredLanguage: _preferredArchiveLanguage,
        seriesTitle: _type == 'tv' ? _displayTitle : null,
        seasonNumber: selectedEpisode == null ? null : (selectedEpisode['season_number'] as num?)?.toInt(),
        episodeNumber: selectedEpisode == null ? null : (selectedEpisode['episode_number'] as num?)?.toInt(),
        cancelToken: cancelToken,
      ).timeout(const Duration(seconds: 35), onTimeout: () {
        cancelToken.cancel('Поиск источника превысил лимит времени');
        return null;
      });
      if (source != null) return source;
      if (!mounted) return null;
      final commonsToken = CancelToken();
      return await archive.findCommonsVideo(
        sourceTitle,
        expectedRuntimeMinutes: expectedRuntime,
        expectedYear: expectedYear,
        displayTitle: _displayTitle,
        cancelToken: commonsToken,
      ).timeout(const Duration(seconds: 15), onTimeout: () {
        commonsToken.cancel('Поиск Commons превысил лимит времени');
        return null;
      });
    } catch (e) {
      debugPrint('[KinoKino] initial playback source lookup failed: $e');
      return null;
    }
  }

  Future<void> _startPlayback() async {
    if (_searchingPlayback) return;
    String sourceTitle = _playbackSearchTitle;
    int expectedRuntime = (_details?['runtime'] as num?)?.toInt() ?? 0;
    int expectedYear = _releaseYear;
    Map<String, dynamic>? selectedEpisode;
    if (_type == 'tv') {
      selectedEpisode = await _firstEpisode();
      if (!mounted) return;
      selectedEpisode ??= await _chooseEpisode();
      if (!mounted) return;
      if (selectedEpisode == null) return;
      sourceTitle = (selectedEpisode['name'] ?? '').toString();
      expectedRuntime = (selectedEpisode['runtime'] as num?)?.toInt() ?? 0;
      final episodeDate = (selectedEpisode['air_date'] ?? '').toString();
      expectedYear = int.tryParse(episodeDate.length >= 4 ? episodeDate.substring(0, 4) : '') ?? _releaseYear;
    }
    final rawReleaseDate = (_details?['release_date'] ?? _details?['first_air_date'] ?? widget.item.releaseDate).toString();
    final parsedReleaseDate = rawReleaseDate.length >= 10
        ? DateTime.tryParse(rawReleaseDate.substring(0, 10))
        : null;
    final today = DateTime.now();
    final hasConfirmedRelease = parsedReleaseDate != null &&
        parsedReleaseDate.year >= 1888 &&
        !DateTime(parsedReleaseDate.year, parsedReleaseDate.month, parsedReleaseDate.day)
            .isAfter(DateTime(today.year, today.month, today.day));
    if (!hasConfirmedRelease) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Эта карточка не прошла проверку даты выхода и недоступна для просмотра.'),
      ));
      return;
    }

    final episodeForPlayer = selectedEpisode;
    final playerTitle = episodeForPlayer == null
        ? _displayTitle
        : '$_displayTitle · S${(episodeForPlayer['season_number'] as num?)?.toInt() ?? 1}E${(episodeForPlayer['episode_number'] as num?)?.toInt() ?? 1} — ${episodeForPlayer['name'] ?? ''}';
    setState(() => _searchingPlayback = true);
    try {
      // Try the previously integrated KinoKino.win embedded player first.
      // A null result means the user backed out; false means no player was
      // detected and the legal native providers should be tried next.
      final rawKinopoiskId = _kpFilm?['kinopoiskId'] ??
          _kpFilm?['filmId'] ?? _kpFilm?['kinopoisk_id'] ?? _kpFilm?['id'];
      final kinopoiskId = _resolvedKinopoiskId ?? (rawKinopoiskId is num
          ? rawKinopoiskId.toInt()
          : int.tryParse('$rawKinopoiskId'));
      if (kinopoiskId != null && kinopoiskId > 0) {
        final siteResult = await Navigator.push<Object?>(
          context,
          MaterialPageRoute<Object?>(builder: (_) => ZagonkaScreen(
            title: playerTitle,
            kinopoiskId: kinopoiskId,
            isSeries: _type == 'tv',
            tvMode: widget.tvMode,
          )),
        );
        if (!mounted) return;
        if (siteResult is String && siteResult.trim().isNotEmpty) {
          // A direct HTTPS media manifest/file was captured from the site and
          // is now played by the native KinoKino video_player surface.
          await Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(
            tvMode: widget.tvMode,
            streamUrl: siteResult,
            title: playerTitle,
            preferredVideoQuality: widget.preferredVideoQuality,
          )));
          return;
        }
        if (siteResult != false) return;
      }

      // Fallback: direct legal video files from Internet Archive, then
      // Wikimedia Commons, using the existing native KinoKino player.
      await Navigator.push(context, MaterialPageRoute(builder: (_) => PlayerScreen(
        tvMode: widget.tvMode,
        streamUrl: '',
        title: playerTitle,
        preferredVideoQuality: widget.preferredVideoQuality,
        onResolveInitialSource: () => _resolveInitialPlaybackSource(
          sourceTitle: sourceTitle,
          expectedRuntime: expectedRuntime,
          expectedYear: expectedYear,
          selectedEpisode: episodeForPlayer,
        ),
        onChooseEpisode: _type == 'tv' ? _chooseEpisode : null,
        onResolveEpisode: _type == 'tv' ? _resolveEpisodeSource : null,
        onResolveAudio: (language) async {
          final isEpisode = episodeForPlayer != null;
          final title = isEpisode ? (episodeForPlayer['name'] ?? '').toString() : _playbackSearchTitle;
          final runtime = isEpisode ? (episodeForPlayer['runtime'] as num?)?.toInt() ?? 0 : expectedRuntime;
          final date = isEpisode ? (episodeForPlayer['air_date'] ?? '').toString() : '';
          final year = isEpisode ? int.tryParse(date.length >= 4 ? date.substring(0, 4) : '') ?? _releaseYear : _releaseYear;
          final languageCode = language == 'original' ? (_details?['original_language']?.toString() ?? 'auto') : language;
          return InternetArchiveService().findLicensedVideo(
            title,
            expectedRuntimeMinutes: runtime,
            expectedYear: year,
            displayTitle: _displayTitle,
            preferredLanguage: languageCode,
            seriesTitle: isEpisode ? _displayTitle : null,
            seasonNumber: isEpisode ? (episodeForPlayer['season_number'] as num?)?.toInt() : null,
            episodeNumber: isEpisode ? (episodeForPlayer['episode_number'] as num?)?.toInt() : null,
          ).timeout(const Duration(seconds: 35), onTimeout: () => null);
        },
      )));
    } finally {
      if (mounted) setState(() => _searchingPlayback = false);
    }
  }


  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final d = _details ?? {};
    final genres = (d['genres'] as List? ?? const []).whereType<Map>().map((e) => e['name'].toString()).join(' · ');
    final cast = ((d['credits'] as Map?)?['cast'] as List? ?? const []).take(8).whereType<Map>().map((e) => e['name'].toString()).join(', ');
    final backdrop = d['backdrop_path'] ?? item.backdropPath;
    final poster = d['poster_path'] ?? item.posterPath;
    final catalogueRating = (d['vote_average'] as num?)?.toDouble() ?? item.voteAverage;
    return Scaffold(
      appBar: AppBar(title: Text(_displayTitle)),
      body: _loading ? const Center(child: CircularProgressIndicator()) : ListView(children: [
        SizedBox(
          height: 290,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Positioned.fill(
                child: backdrop != null
                  ? CachedNetworkImage(
                      imageUrl: 'https://image.tmdb.org/t/p/w780$backdrop',
                      fit: BoxFit.cover,
                      errorWidget: (_, __, ___) => const ColoredBox(color: Color(0xFF172235)),
                    )
                  : const ColoredBox(color: Color(0xFF172235)),
              ),
              Positioned.fill(
                child: ColoredBox(color: Colors.black.withOpacity(0.58)),
              ),
              if (poster != null)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: CachedNetworkImage(
                    imageUrl: 'https://image.tmdb.org/t/p/w500$poster',
                    fit: BoxFit.contain,
                    placeholder: (_, __) => const Center(child: CircularProgressIndicator()),
                    errorWidget: (_, __, ___) => const Icon(Icons.movie, size: 64),
                  ),
                )
              else
                const Icon(Icons.movie, size: 64),
            ],
          ),
        ),
        Padding(padding: const EdgeInsets.all(18), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_displayTitle, style: Theme.of(context).textTheme.headlineMedium),
          const SizedBox(height: 8),
          Wrap(spacing: 12, runSpacing: 4, children: [
            Chip(label: Text(item.mediaType == 'tv' ? 'Сериал' : 'Фильм')),
            if (item.releaseDate.isNotEmpty) Chip(label: Text(item.releaseDate.split('-').first)),
            if (catalogueRating > 0) Chip(
              avatar: const Icon(Icons.star_rounded, color: Colors.amber, size: 18),
              label: Text(catalogueRating.toStringAsFixed(1)),
            ),
            if (_type == 'movie' && (_details?['runtime'] as num? ?? 0) > 0) Chip(label: Text('${_details!['runtime']} мин.')),
          ]),
          if (genres.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(genres)),
          const SizedBox(height: 16),
          Text(((d['overview'] ?? item.overview).toString().isNotEmpty
              ? (d['overview'] ?? item.overview).toString()
              : (_kpFilm?['description'] ?? _kpFilm?['shortDescription'] ?? 'Описание отсутствует.').toString())),
          if (cast.isNotEmpty) ...[
            const SizedBox(height: 18), const Text('В ролях', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 6), Text(cast),
          ],
          const SizedBox(height: 12),
          const SizedBox(height: 20), const Text('Твоя оценка', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(spacing: 4, children: List.generate(10, (i) {
            final value = (i + 1).toDouble();
            return IconButton(tooltip: '$value из 10', onPressed: () => _saveRating(value),
              icon: Icon(value <= _rating ? Icons.star : Icons.star_border, color: Colors.amber));
          })),
          const SizedBox(height: 12),
          Wrap(spacing: 10, runSpacing: 8, children: [
            FilledButton.icon(
              onPressed: _searchingPlayback ? null : _startPlayback,
              icon: _searchingPlayback
                  ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.play_arrow),
              label: Text(_searchingPlayback ? 'Ищем бесплатный источник…' : 'Начать просмотр'),
            ),
            OutlinedButton.icon(onPressed: () async {
              await LocalDatabase.setFavorite(
                item.id, _displayTitle, (_details?['poster_path'] ?? item.posterPath)?.toString(), true,
                mediaType: _type,
                releaseDate: (_details?['release_date'] ?? _details?['first_air_date'] ?? item.releaseDate).toString(),
                voteAverage: (_details?['vote_average'] as num?)?.toDouble() ?? item.voteAverage,
                voteCount: (_details?['vote_count'] as num?)?.toInt() ?? item.voteCount,
              );
              if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Добавлено в избранное')));
            }, icon: const Icon(Icons.favorite), label: const Text('В избранное')),
          ]),
          if (_error != null) const Padding(
            padding: EdgeInsets.only(top: 12),
            child: Text('Некоторые сведения временно недоступны. Попробуйте обновить страницу позже.'),
          ),
        ])),
        if (_kpVideos.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
            child: ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: Text('Видео-материалы (${_kpVideos.length})'),
              subtitle: const Text('Трейлеры и дополнительные ролики из каталога'),
              children: _kpVideos.take(8).map((video) {
                final name = (video['name'] ?? video['site'] ?? 'Видео').toString();
                final site = (video['site'] ?? '').toString();
                return ListTile(
                  dense: true,
                  leading: const Icon(Icons.video_library_outlined),
                  title: Text(name),
                  subtitle: site.isEmpty ? null : Text(site),
                );
              }).toList(),
            ),
          ),
        _relatedSection('Рекомендации', _recommendations),
        _relatedSection('Похожие', _similar),
      ]),
    );
  }
}
