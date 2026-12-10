import 'package:flutter/material.dart';
import 'package:cached_network_image/cached_network_image.dart';
import '../models/media_item.dart';
import '../services/local_database.dart';
import '../services/tmdb_service.dart';
import 'media_details_screen.dart';
class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});
  @override State<LibraryScreen> createState() => _LibraryScreenState();
}
class _LibraryScreenState extends State<LibraryScreen> {
  String _tab = 'favorites';
  Future<List<Map<String, Object?>>> _load() async {
    final rows = _tab == 'history'
        ? await LocalDatabase.history()
        : _tab == 'ratings'
            ? await LocalDatabase.ratings()
            : await LocalDatabase.favorites();
    // Older rows (especially ratings created before the media JSON column existed)
    // may contain only an ID and a personal score. Restore all display metadata.
    await Future.wait(rows.map((row) async {
      final current = (row['vote_average'] as num?)?.toDouble() ?? 0;
      final id = (row['id'] as num?)?.toInt() ?? 0;
      final title = (row['title'] ?? '').toString().trim();
      final hasTitle = title.isNotEmpty && title != 'Без названия';
      if (id <= 0 || (current > 0 && hasTitle)) return;
      try {
        final type = row['media_type'] == 'tv' ? 'tv' : 'movie';
        final details = await TmdbService().details(id, type: type);
        final resolvedTitle = (details['title'] ?? details['name'] ?? '').toString().trim();
        if (resolvedTitle.isNotEmpty) row['title'] = resolvedTitle;
        final poster = details['poster_path']?.toString();
        if (poster != null && poster.isNotEmpty) row['poster_path'] = poster;
        final releaseDate = (details['release_date'] ?? details['first_air_date'] ?? '').toString();
        if (releaseDate.isNotEmpty) row['release_date'] = releaseDate;
        final score = (details['vote_average'] as num?)?.toDouble() ?? 0;
        if (score > 0) {
          row['vote_average'] = score;
          row['vote_count'] = (details['vote_count'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {
        // Keep the saved title visible even if metadata is temporarily unavailable.
      }
    }));
    return rows;
  }
  String _formatDate(Object? value) {
    if (value == null) return 'Дата не указана';
    final date = DateTime.tryParse(value.toString());
    if (date == null) return value.toString();
    final day = date.day.toString().padLeft(2, '0');
    final month = date.month.toString().padLeft(2, '0');
    final hour = date.hour.toString().padLeft(2, '0');
    final minute = date.minute.toString().padLeft(2, '0');
    return '$day.$month.${date.year} $hour:$minute';
  }
  Future<void> _openRow(Map<String, Object?> row) async {
    final id = (row['id'] as num?)?.toInt() ?? 0;
    if (id == 0) return;
    if (_tab == 'history') {
      final openCard = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(row['title'] as String? ?? 'Без названия'),
          content: Text('Тип: ${row['media_type'] == 'tv' ? 'Сериал' : 'Фильм'}\\nДата просмотра: ${_formatDate(row['last_opened'])}'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Закрыть')),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.info_outline),
              label: const Text('Открыть карточку'),
            ),
          ],
        ),
      );
      if (openCard != true || !mounted) return;
    }
    final item = MediaItem(
      id: id,
      title: row['title'] as String? ?? 'Без названия',
      posterPath: row['poster_path'] as String?,
      releaseDate: row['release_date'] as String? ?? '',
      mediaType: row['media_type'] as String? ?? 'movie',
      voteAverage: (row['vote_average'] as num?)?.toDouble() ?? 0,
      voteCount: (row['vote_count'] as num?)?.toInt() ?? 0,
    );
    await Navigator.push(context, MaterialPageRoute(builder: (_) => MediaDetailsScreen(item: item)));
    if (mounted) setState(() {});
  }
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Моя библиотека')),
    body: Column(children: [
      SingleChildScrollView(scrollDirection: Axis.horizontal, padding: const EdgeInsets.all(12),
        child: SegmentedButton<String>(
          segments: const [
            ButtonSegment(value: 'favorites', label: Text('Избранное'), icon: Icon(Icons.favorite)),
            ButtonSegment(value: 'history', label: Text('История'), icon: Icon(Icons.history)),
            ButtonSegment(value: 'ratings', label: Text('Оценки'), icon: Icon(Icons.star)),
          ],
          selected: {_tab}, onSelectionChanged: (v) => setState(() => _tab = v.first),
        )),
      Expanded(child: FutureBuilder(future: _load(), builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting && !snapshot.hasData) return const Center(child: CircularProgressIndicator());
        if (snapshot.hasError) return Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [const Icon(Icons.cloud_off, size: 42), const SizedBox(height: 12), const Text('Не удалось загрузить библиотеку. Проверь подключение и повтори попытку.', textAlign: TextAlign.center), const SizedBox(height: 12), FilledButton.icon(onPressed: () => setState(() {}), icon: const Icon(Icons.refresh), label: const Text('Повторить'))])));
        final rows = snapshot.data!;
        if (rows.isEmpty) return const Center(child: Text('Здесь пока пусто.'));
        return ListView.separated(itemCount: rows.length, separatorBuilder: (_, __) => const Divider(height: 1),
          itemBuilder: (context, i) {
            final row = rows[i];
            final tmdbRating = (row['vote_average'] as num?)?.toDouble() ?? 0;
            final score = tmdbRating > 0 ? ' ★ ${tmdbRating.toStringAsFixed(1)}' : '';
            final subtitle = _tab == 'favorites' ? 'В избранном$score'
              : _tab == 'ratings' ? 'Твоя оценка: ${row['user_rating']}/10$score'
              : 'Просмотрено: ${_formatDate(row['last_opened'])}$score';
            final poster = row['poster_path'] as String?;
            return ListTile(onTap: () => _openRow(row),
              leading: SizedBox(width: 48, height: 68, child: poster == null
                ? const ColoredBox(color: Color(0xFF202B3D), child: Icon(Icons.movie))
                : CachedNetworkImage(imageUrl: 'https://image.tmdb.org/t/p/w185$poster', fit: BoxFit.cover,
                    errorWidget: (_, __, ___) => const Icon(Icons.movie))),
              title: Text(row['title'] as String? ?? 'Без названия'),
              subtitle: Text(subtitle), trailing: const Icon(Icons.chevron_right));
          },
        );
      })),
    ]),
  );
}
