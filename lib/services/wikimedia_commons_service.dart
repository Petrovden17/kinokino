import 'package:dio/dio.dart';

import 'internet_archive_service.dart';

/// Supplemental resolver for openly licensed feature videos on Wikimedia Commons.
class WikimediaCommonsService {
  WikimediaCommonsService()
      : _dio = Dio(BaseOptions(
          baseUrl: 'https://commons.wikimedia.org/w/api.php',
          connectTimeout: const Duration(seconds: 12),
          receiveTimeout: const Duration(seconds: 18),
          headers: const {'User-Agent': 'KinoKino/1.0 (open-license video lookup)'},
        ));

  final Dio _dio;

  String _normalize(String value, int year) => value
      .toLowerCase()
      .replaceAll(year.toString(), ' ')
      .replaceAll(RegExp(r'\\.(mp4|webm)$', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'[^a-z0-9а-яё]+', unicode: true), ' ')
      .replaceAll(RegExp(r'\\s+'), ' ')
      .trim();

  bool _allowedLicense(String license) {
    final value = license.toLowerCase().trim();
    return value.contains('public domain') || value == 'pd' ||
        value.contains('cc0') || value.contains('cc by') ||
        value.contains('cc-by') || value.contains('creative commons attribution') ||
        value.contains('creative commons sharealike') || value.contains('cc by-sa');
  }

  double? _duration(Map info) {
    final metadata = info['metadata'];
    if (metadata is! List) return null;
    for (final item in metadata.whereType<Map>()) {
      if (!(item['name'] ?? '').toString().toLowerCase().contains('duration')) continue;
      final raw = (item['value'] ?? '').toString();
      final numeric = double.tryParse(raw);
      if (numeric != null) return numeric;
      final parts = raw.split(':');
      if (parts.length == 2 || parts.length == 3) {
        final nums = parts.map((p) => double.tryParse(p) ?? 0).toList();
        return parts.length == 2 ? nums[0] * 60 + nums[1]
            : nums[0] * 3600 + nums[1] * 60 + nums[2];
      }
    }
    return null;
  }

  bool _yearMatches(String text, int year) =>
      RegExp('(?<!\\\\d)$year(?!\\\\d)').hasMatch(text);

  Future<ArchiveVideo?> findLicensedVideo(
    String title, {
    required int expectedYear,
    required int expectedRuntimeMinutes,
    String? displayTitle,
  }) async {
    final cleanTitle = title.trim();
    if (cleanTitle.isEmpty || expectedYear <= 0) return null;
    final expected = _normalize(cleanTitle, expectedYear);
    if (expected.isEmpty) return null;
    try {
      final response = await _dio.get('', queryParameters: {
        'action': 'query',
        'generator': 'search',
        'gsrsearch': 'filetype:video "$cleanTitle" $expectedYear',
        'gsrnamespace': 6,
        'gsrlimit': 25,
        'prop': 'imageinfo',
        'iiprop': 'url|size|mime|extmetadata|metadata',
        'format': 'json',
        'formatversion': 2,
      });
      final pages = response.data is Map ? response.data['query']?['pages'] : null;
      if (pages is! List) return null;
      final candidates = <Map>[];
      for (final page in pages.whereType<Map>()) {
        final rows = page['imageinfo'];
        if (rows is! List || rows.isEmpty || rows.first is! Map) continue;
        final info = Map<String, dynamic>.from(rows.first as Map);
        final fileName = (page['title'] ?? '').toString();
        final lower = fileName.toLowerCase();
        if (!lower.endsWith('.mp4') && !lower.endsWith('.webm')) continue;
        final ext = info['extmetadata'] is Map
            ? Map<String, dynamic>.from(info['extmetadata'] as Map) : <String, dynamic>{};
        final license = (ext['LicenseShortName'] is Map
            ? ext['LicenseShortName']['value'] : null)?.toString() ?? '';
        if (!_allowedLicense(license)) continue;
        final normalized = _normalize(fileName, expectedYear);
        final exact = normalized == expected || normalized.contains(expected) || expected.contains(normalized);
        final a = expected.split(' ').where((w) => w.length > 1).toSet();
        final b = normalized.split(' ').where((w) => w.length > 1).toSet();
        final overlap = a.isEmpty || b.isEmpty ? 0.0 : a.intersection(b).length / a.union(b).length;
        if (!exact && overlap < .78) continue;
        final dateText = [
          (ext['DateTimeOriginal'] is Map ? ext['DateTimeOriginal']['value'] : ''),
          (ext['Date'] is Map ? ext['Date']['value'] : ''),
          (ext['Description'] is Map ? ext['Description']['value'] : ''),
        ].join(' ');
        final filenameYear = _yearMatches(fileName, expectedYear);
        if (!filenameYear && !_yearMatches(dateText, expectedYear)) continue;
        final duration = _duration(info);
        if (expectedRuntimeMinutes > 0 && duration != null) {
          final expectedSeconds = expectedRuntimeMinutes * 60.0;
          final tolerance = (expectedSeconds * .12).clamp(120.0, 360.0);
          if ((duration - expectedSeconds).abs() > tolerance) continue;
        } else if (expectedRuntimeMinutes >= 45 &&
            (int.tryParse(info['size']?.toString() ?? '') ?? 0) < 20000000) {
          continue; // Likely a clip/trailer when duration metadata is absent.
        }
        final url = (info['url'] ?? '').toString();
        if (!url.startsWith('https://')) continue;
        candidates.add({
          'title': fileName, 'url': url, 'license': license,
          'licenseUrl': (ext['LicenseUrl'] is Map ? ext['LicenseUrl']['value'] : '').toString(),
          'duration': duration ?? 0.0,
          'size': int.tryParse(info['size']?.toString() ?? '') ?? 0,
        });
      }
      if (candidates.isEmpty) return null;
      candidates.sort((a, b) => (b['size'] as int).compareTo(a['size'] as int));
      final chosen = candidates.first;
      final uri = Uri.parse(chosen['url'] as String);
      return ArchiveVideo(
        identifier: 'commons:\u0024{uri.pathSegments.last}',
        title: displayTitle?.trim().isNotEmpty == true ? displayTitle!.trim() : cleanTitle,
        archiveTitle: chosen['title'] as String,
        releaseYear: expectedYear,
        creator: 'Wikimedia Commons',
        license: '\u0024{chosen['license']} · \u0024{chosen['licenseUrl']}',
        fileName: uri.pathSegments.last,
        url: uri,
        variants: [ArchiveVideoVariant(
          label: 'Wikimedia Commons', height: 0,
          durationSeconds: chosen['duration'] as double, url: uri,
        )],
        durationSeconds: chosen['duration'] as double,
      );
    } catch (_) {
      return null;
    }
  }
}
