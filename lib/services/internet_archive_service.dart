import 'package:dio/dio.dart';

class ArchiveVideoVariant {
  const ArchiveVideoVariant({required this.label, required this.url, required this.height, required this.durationSeconds});
  final String label;
  final Uri url;
  final int height;
  final double durationSeconds;
}

class ArchiveVideo {
  const ArchiveVideo({
    required this.identifier,
    required this.title,
    required this.archiveTitle,
    required this.releaseYear,
    required this.creator,
    required this.license,
    required this.fileName,
    required this.url,
    this.variants = const [],
    this.durationSeconds = 0,
  });
  final String identifier;
  final String title;
  final String archiveTitle;
  final int releaseYear;
  final String creator;
  final String license;
  final String fileName;
  final Uri url;
  final List<ArchiveVideoVariant> variants;
  final double durationSeconds;
}

class InternetArchiveService {
  InternetArchiveService() : _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 15),
    receiveTimeout: const Duration(seconds: 35),
    headers: const {'User-Agent': 'KinoKino/1.0 (licensed public-domain media)'},
  ));

  final Dio _dio;

  bool _isAllowedLicense(String value) {
    final license = value.toLowerCase().trim();
    if (license.isEmpty) return false;
    // Accept only explicit public-domain or well-known Creative Commons grants.
    // Unknown/copyrighted/ambiguous rights remain excluded.
    return license.contains('creativecommons.org/publicdomain/zero/') ||
        license.contains('creativecommons.org/publicdomain/mark/') ||
        license.contains('creativecommons.org/licenses/by/') ||
        license.contains('creativecommons.org/licenses/by-sa/') ||
        license.contains('creativecommons.org/licenses/cc0/') ||
        license == 'public domain' ||
        license.contains('public domain dedication') ||
        license.contains('no known copyright restrictions') ||
        license.contains('no known copyright');
  }

  String _normalize(String value, int expectedYear) => value.toLowerCase()
      .replaceAll(expectedYear.toString(), ' ')
      .replaceAll(RegExp(r'[^a-z0-9а-яё]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  double? _seconds(dynamic value) {
    if (value == null) return null;
    final raw = value.toString().trim();
    final numeric = double.tryParse(raw);
    if (numeric != null) return numeric;
    final parts = raw.split(':');
    if (parts.length < 2 || parts.length > 3) return null;
    try {
      final nums = parts.map((p) => double.parse(p)).toList();
      if (nums.length == 2) return nums[0] * 60 + nums[1];
      return nums[0] * 3600 + nums[1] * 60 + nums[2];
    } catch (_) {
      return null;
    }
  }

  bool _durationMatches(double? actualSeconds, int expectedMinutes) {
    // Missing runtime metadata must not block playback; compare only when both values exist.
    if (actualSeconds == null || actualSeconds <= 0 || expectedMinutes <= 0) return true;
    final expected = expectedMinutes * 60.0;
    // Tight duration matching prevents short clips and unrelated edits from passing.
    final tolerance = (expected * .06).clamp(90.0, 240.0);
    return (actualSeconds - expected).abs() <= tolerance;
  }

  int? _yearFrom(dynamic value) {
    if (value == null) return null;
    final match = RegExp(r'(?<!\d)(19\d{2}|20\d{2})(?!\d)').firstMatch(value.toString());
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  int _qualityRank(Map file) {
    final h = int.tryParse(file['height']?.toString() ?? '') ?? 0;
    final name = (file['name'] ?? '').toString().toLowerCase();
    if (h >= 2160 || name.contains('2160')) return 2160;
    if (h >= 1440 || name.contains('1440')) return 1440;
    if (h >= 1080 || name.contains('1080')) return 1080;
    if (h >= 720 || name.contains('720')) return 720;
    if (h >= 480 || name.contains('480')) return 480;
    return h;
  }

  Future<ArchiveVideo?> findLicensedVideo(String title, {
    required int expectedRuntimeMinutes,
    required int expectedYear,
    String? displayTitle,
    String preferredLanguage = 'auto',
    String? seriesTitle,
    int? seasonNumber,
    int? episodeNumber,
    CancelToken? cancelToken,
  }) async {
    if (expectedYear <= 0) return null;
    final wanted = _normalize(title, expectedYear);
    if (wanted.isEmpty) return null;
    final cleanTitle = title.replaceAll('"', '').trim();
    final cleanSeriesTitle = (seriesTitle ?? '').replaceAll('"', '').trim();
    final words = cleanTitle.split(RegExp(r'\s+')).where((word) => word.length > 1).toList();
    final tokenQuery = words.isEmpty ? cleanTitle : words.map((word) => 'title:"$word"').join(' AND ');
    final episodeCode = seasonNumber != null && episodeNumber != null
        ? 'S${seasonNumber.toString().padLeft(2, '0')}E${episodeNumber.toString().padLeft(2, '0')}'
        : '';
    const languageMap = {
      'ru': 'rus', 'en': 'eng', 'ja': 'jpn', 'fr': 'fre',
      'de': 'ger', 'es': 'spa', 'ko': 'kor', 'zh': 'chi',
      'it': 'ita', 'pt': 'por', 'ar': 'ara', 'hi': 'hin',
    };
    final languageCode = languageMap[preferredLanguage] ??
        (preferredLanguage.length == 3 ? preferredLanguage : null);
    final queries = <String>[
      if (languageCode != null)
        'title:"$cleanTitle" AND year:$expectedYear AND language:$languageCode AND mediatype:movies',
      'title:"$cleanTitle" AND year:$expectedYear AND mediatype:movies',
      '($tokenQuery) AND year:$expectedYear AND mediatype:movies',
      // Some openly licensed archive records omit the year field or use a
      // different release date. Search title-only as a fallback, then verify
      // title, rights and (when available) runtime against the TMDB record.
      'title:"$cleanTitle" AND mediatype:movies',
      if (cleanSeriesTitle.isNotEmpty)
        'title:"$cleanSeriesTitle" AND title:"$cleanTitle" AND year:$expectedYear AND mediatype:movies',
      if (cleanSeriesTitle.isNotEmpty && episodeCode.isNotEmpty)
        'title:"$cleanSeriesTitle" AND title:"$episodeCode" AND mediatype:movies',
    ];
    final seen = <String>{};
    final docs = <Map>[];
    for (final query in queries) {
      try {
        if (cancelToken?.isCancelled == true) return null;
        final response = await _dio.get<dynamic>(
          'https://archive.org/advancedsearch.php',
          queryParameters: {
            'q': query,
            'fl[]': ['identifier', 'title'],
            'rows': 60,
            'page': 1,
            'output': 'json',
            'sort[]': ['downloads desc'],
          },
          options: Options(responseType: ResponseType.json),
          cancelToken: cancelToken,
        );
        final results = (response.data['response']?['docs'] as List? ?? const []);
        for (final row in results.whereType<Map>()) {
          final id = row['identifier']?.toString() ?? '';
          if (id.isNotEmpty && seen.add(id)) docs.add(row);
        }
      } catch (_) { if (cancelToken?.isCancelled == true) rethrow; }
    }

    for (final doc in docs) {
      if (cancelToken?.isCancelled == true) return null;
      final id = doc['identifier']?.toString();
      if (id == null || id.isEmpty) continue;
      try {
        final response = await _dio.get<dynamic>('https://archive.org/metadata/$id',
          options: Options(responseType: ResponseType.json), cancelToken: cancelToken);
        final data = response.data as Map<String, dynamic>;
        final metadata = data['metadata'] as Map<String, dynamic>? ?? {};
        final archiveTitle = (metadata['title'] ?? doc['title'] ?? '').toString();
        // Movie matches remain exact. TV episodes may be catalogued as
        // "Series — S01E01 — Episode", so accept a title containing the
        // episode name or the series name plus its episode code.
        final normalizedArchiveTitle = _normalize(archiveTitle, expectedYear);
        final normalizedSeriesTitle = cleanSeriesTitle.isEmpty
            ? ''
            : _normalize(cleanSeriesTitle, expectedYear);
        final episodeTitleMatches = normalizedArchiveTitle == wanted ||
            (seriesTitle != null && normalizedArchiveTitle.contains(wanted));
        final seriesEpisodeMatches = normalizedSeriesTitle.isNotEmpty &&
            normalizedArchiveTitle.contains(normalizedSeriesTitle) &&
            episodeCode.isNotEmpty &&
            normalizedArchiveTitle.contains(episodeCode.toLowerCase());
        if (seriesTitle == null
            ? !episodeTitleMatches || normalizedArchiveTitle != wanted
            : !episodeTitleMatches && !seriesEpisodeMatches) continue;
        // Never infer a release year from an archive identifier: IDs often contain
        // upload dates or unrelated event years. Prefer explicit metadata, then title.
        final titleYear = _yearFrom(archiveTitle);
        final metadataYear = _yearFrom(metadata['year']);
        final dateYear = _yearFrom(metadata['date']);
        if (titleYear != null && titleYear != expectedYear) continue;
        if (metadataYear != null && dateYear != null && metadataYear != dateYear) continue;
        if (metadataYear != null && titleYear != null && metadataYear != titleYear) continue;
        final archiveYear = metadataYear ?? dateYear ?? titleYear;
        if (archiveYear != null && archiveYear != expectedYear) continue;
        final license = (metadata['licenseurl']?.toString().trim().isNotEmpty == true
            ? metadata['licenseurl'] : metadata['rights'] ?? '').toString();
        if (!_isAllowedLicense(license)) continue;
        // If the archive omitted its year, require a measurable runtime match
        // rather than trusting a title-only hit.
        if (archiveYear == null && expectedRuntimeMinutes > 0) {
          final hasMatchingRuntime = (data['files'] as List? ?? const [])
              .whereType<Map>()
              .where((file) {
                final name = file['name']?.toString().toLowerCase() ?? '';
                if (!name.endsWith('.mp4') && !name.endsWith('.mov')) return false;
                return _durationMatches(_seconds(file['length']), expectedRuntimeMinutes) &&
                    (_seconds(file['length']) ?? 0) > 0;
              }).isNotEmpty;
          if (!hasMatchingRuntime) continue;
        }

        final files = (data['files'] as List? ?? const []).whereType<Map>().toList();
        final variants = <ArchiveVideoVariant>[];
        for (final file in files) {
          final name = file['name']?.toString() ?? '';
          final lower = name.toLowerCase();
          if (!(lower.endsWith('.mp4') || lower.endsWith('.mov'))) continue;
          final format = (file['format'] ?? '').toString().toLowerCase();
          if (format.contains('mpeg4') == false && format.contains('h.264') == false &&
              !lower.endsWith('.mp4')) continue;
          final duration = _seconds(file['length']);
          if (!_durationMatches(duration, expectedRuntimeMinutes)) continue;
          final height = int.tryParse(file['height']?.toString() ?? '') ?? _qualityRank(file);
          final encodedName = Uri.encodeComponent(name);
          variants.add(ArchiveVideoVariant(
            label: height >= 2160 ? '4K' : height >= 1440 ? '1440p' : height >= 1080 ? '1080p' :
                height >= 720 ? '720p' : height >= 480 ? '480p' : 'Исходное качество',
            height: height,
            durationSeconds: duration ?? 0,
            url: Uri.parse('https://archive.org/download/$id/$encodedName'),
          ));
        }
        if (variants.isEmpty) continue;
        variants.sort((a, b) => b.height.compareTo(a.height));
        final chosen = variants.first;
        return ArchiveVideo(
          identifier: id,
          title: displayTitle?.trim().isNotEmpty == true ? displayTitle!.trim() : archiveTitle,
          archiveTitle: archiveTitle,
          releaseYear: archiveYear ?? expectedYear,
          creator: (metadata['creator'] ?? 'Не указан').toString(),
          license: license,
          fileName: Uri.decodeComponent(chosen.url.pathSegments.last),
          url: chosen.url,
          variants: variants,
          durationSeconds: chosen.durationSeconds,
        );
      } catch (_) {
        if (cancelToken?.isCancelled == true) rethrow;
        // Skip malformed, unlicensed, mismatched or unavailable items.
      }
    }
    return null;
  }

  /// Searches Wikimedia Commons for a directly playable, openly licensed MP4.
  /// Commons is a public MediaWiki API and does not require an API key.
  Future<ArchiveVideo?> findCommonsVideo(String title, {
    required int expectedRuntimeMinutes,
    required int expectedYear,
    String? displayTitle,
    CancelToken? cancelToken,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty || expectedRuntimeMinutes <= 0) return null;
    try {
      final response = await _dio.get<dynamic>(
        'https://commons.wikimedia.org/w/api.php',
        queryParameters: {
          'action': 'query',
          'format': 'json',
          'generator': 'search',
          'gsrsearch': 'intitle:"$cleanTitle" filemime:video/mp4',
          'gsrnamespace': 6,
          'gsrlimit': 20,
          'prop': 'imageinfo',
          'iiprop': 'url|mime|size|extmetadata',
        },
        options: Options(responseType: ResponseType.json,
          headers: const {'User-Agent': 'KinoKino/1.0 (open media discovery)'}),
        cancelToken: cancelToken,
      );
      final pages = (response.data['query']?['pages'] as Map? ?? const {}).values;
      for (final page in pages.whereType<Map>()) {
        if (cancelToken?.isCancelled == true) return null;
        final pageTitle = (page['title'] ?? '').toString();
        final infos = (page['imageinfo'] as List? ?? const []).whereType<Map>();
        if (infos.isEmpty) continue;
        final info = infos.first;
        final mime = (info['mime'] ?? '').toString().toLowerCase();
        if (mime != 'video/mp4') continue;
        final metadata = info['extmetadata'] as Map? ?? const {};
        String meta(String key) => (metadata[key] is Map ? metadata[key]['value'] : '').toString()
            .replaceAll(RegExp(r'<[^>]*>'), ' ').trim();
        final licenseName = meta('LicenseShortName');
        final licenseUrl = meta('LicenseUrl');
        final licenseText = '$licenseName $licenseUrl'.toLowerCase();
        final allowed = licenseText.contains('public domain') ||
            licenseText.contains('cc0') ||
            licenseText.contains('creativecommons.org/licenses/by/') ||
            licenseText.contains('creativecommons.org/licenses/by-sa/');
        if (!allowed) continue;
        final duration = _seconds(meta('Duration'));
        if (duration == null || !_durationMatches(duration, expectedRuntimeMinutes)) continue;
        final normalizedTitle = _normalize(pageTitle, expectedYear);
        final normalizedWanted = _normalize(cleanTitle, expectedYear);
        if (normalizedWanted.isEmpty || !normalizedTitle.contains(normalizedWanted)) continue;
        final rawUrl = (info['url'] ?? '').toString();
        final uri = Uri.tryParse(rawUrl);
        if (uri == null || uri.scheme != 'https' || uri.host != 'upload.wikimedia.org') continue;
        final height = (info['height'] as num?)?.toInt() ?? 0;
        final variant = ArchiveVideoVariant(
          label: height >= 1080 ? '1080p' : height >= 720 ? '720p' : 'Исходное качество',
          url: uri,
          height: height,
          durationSeconds: duration,
        );
        return ArchiveVideo(
          identifier: pageTitle,
          title: displayTitle?.trim().isNotEmpty == true ? displayTitle!.trim() : pageTitle,
          archiveTitle: pageTitle,
          releaseYear: expectedYear,
          creator: meta('Artist').isEmpty ? 'Wikimedia Commons' : meta('Artist'),
          license: licenseName.isEmpty ? licenseUrl : licenseName,
          fileName: uri.pathSegments.isEmpty ? pageTitle : uri.pathSegments.last,
          url: uri,
          variants: [variant],
          durationSeconds: duration,
        );
      }
    } catch (_) {
      if (cancelToken?.isCancelled == true) rethrow;
    }
    return null;
  }

}
