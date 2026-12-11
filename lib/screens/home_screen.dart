import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:dpad/dpad.dart';
import '../services/local_database.dart';
import '../services/auth_service.dart';
import '../services/creator_service.dart';
import '../models/media_item.dart';
import '../services/tmdb_service.dart';
import '../services/profile_service.dart';
import '../services/settings_service.dart';
import '../widgets/poster_card.dart';
import '../core/theme/app_theme.dart';
import 'auth_screen.dart';
import 'settings_screen.dart';
import 'preferred_video_quality_screen.dart';
import 'about_screen.dart';
import 'media_details_screen.dart';
import 'creator_console_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key, required this.profileService, required this.settingsService, this.tvMode = false});
  final ProfileService profileService;
  final SettingsService settingsService;
  final bool tvMode;
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _tmdb = TmdbService();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  Timer? _searchDebounce;
  List<MediaItem> _recentlyOpened = [];
  final _scroll = ScrollController();
  int _page = 1;
  bool _hasMore = true;
  bool _loadingMore = false;
  bool _showTopSearch = false;
  List<MediaItem> _items = [];
  List<Map<String, dynamic>> _genres = [];
  bool _loading = false;
  bool _isCreator = false;
  String? _error;
  String _type = 'all';
  String _sort = 'popularity.desc';
  int? _genreId;
  double _minRating = 0;
  int _selectedTab = 0;
  String _mySection = 'favorites';
  String _catalogSection = 'Фильмы';
  List<MediaItem> _foreignMovies = [];
  List<MediaItem> _russianMovies = [];
  List<MediaItem> _foreignSeries = [];
  List<MediaItem> _russianSeries = [];
  bool _homeSectionsLoading = false;

  String get _apiType => _type == 'tv' || _type == 'animated_tv' ? 'tv' : 'movie';
  int? get _effectiveGenre => _type == 'animation' || _type == 'animated_tv' ? 16 : _genreId;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    _loadGenres();
    _loadTrending();
    _loadHomeSections();
    _loadCreatorAccess();
    _loadRecentlyOpened();
    _syncSignedInProfile();
  }

  Future<void> _syncSignedInProfile() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    final displayName = user.userMetadata?['display_name']?.toString();
    try {
      await AuthService().ensureProfile(user.id, displayName);
    } catch (e) {
      debugPrint('[KinoKino] profile auto-create failed: $e');
    }
  }

  Future<void> _loadHomeSections() async {
    if (mounted) setState(() => _homeSectionsLoading = true);
    try {
      final results = await Future.wait([
        _tmdb.popular(type: 'movie', page: 1),
        _tmdb.discover(type: 'movie', originalLanguage: 'ru', sortBy: 'popularity.desc', page: 1),
        _tmdb.popular(type: 'tv', page: 1),
        _tmdb.discover(type: 'tv', originalLanguage: 'ru', sortBy: 'popularity.desc', page: 1),
      ]);
      if (!mounted) return;
      setState(() {
        _foreignMovies = results[0].where((e) => e.originalLanguage != 'ru').take(14).toList();
        _russianMovies = results[1].take(14).toList();
        _foreignSeries = results[2].where((e) => e.originalLanguage != 'ru').take(14).toList();
        _russianSeries = results[3].take(14).toList();
      });
    } catch (_) {
      // Keep the main feed usable with the general trending list as a fallback.
    } finally {
      if (mounted) setState(() => _homeSectionsLoading = false);
    }
  }

  Future<void> _loadCreatorAccess() async {
    try {
      final allowed = await CreatorService().isCreator();
      if (mounted) setState(() => _isCreator = allowed);
    } catch (_) {}
  }

  Future<void> _resetFilters() async {
    _search.clear();
    setState(() {
      _type = 'all';
      _sort = 'popularity.desc';
      _genreId = null;
      _minRating = 0;
    });
    await _loadGenres();
    await _loadTrending();
  }

  void _onScroll() {
    if (_scroll.hasClients) {
      final compact = _scroll.offset > 150;
      if (compact != _showTopSearch && mounted) setState(() => _showTopSearch = compact);
      if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 700) _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_loading || _loadingMore || !_hasMore) return;
    _loadingMore = true;
    final next = _page + 1;
    try {
      final results = _search.text.trim().isNotEmpty
          ? await _tmdb.search(_search.text, page: next)
          : _type == 'all' && _genreId == null && _minRating == 0 && _sort == 'popularity.desc'
              ? await _tmdb.trending(page: next)
              : _type == 'all' ? await _loadAllTypesPage(next)
          : await _tmdb.discover(type: _apiType, genreId: _effectiveGenre,
              sortBy: _sort == 'primary_release_date.desc' && _apiType == 'tv' ? 'first_air_date.desc' : _sort,
              minRating: _minRating == 0 ? null : _minRating, page: next);
      if (!mounted) return;
      setState(() {
        final seen = _items.map((e) => '${e.mediaType}:${e.id}').toSet();
        _items.addAll(results.where((e) => !seen.contains('${e.mediaType}:${e.id}')));
        if (_type == 'all' && _sort != 'popularity.desc') _sortMediaItems(_items);
        _page = next;
        _hasMore = results.isNotEmpty;
      });
    } catch (_) {
    } finally {
      _loadingMore = false;
    }
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    _searchDebounce?.cancel();
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _loadGenres() async {
    try {
      final lists = _type == 'all'
          ? await Future.wait([_tmdb.genres(type: 'movie'), _tmdb.genres(type: 'tv')])
          : [await _tmdb.genres(type: _apiType)];
      final unique = <int, Map<String, dynamic>>{};
      for (final list in lists) {
        for (final genre in list) {
          unique[genre['id'] as int] = genre;
        }
      }
      if (mounted) setState(() => _genres = unique.values.toList()
        ..sort((a, b) => a['name'].toString().compareTo(b['name'].toString())));
    } catch (_) {}
  }

  Future<List<MediaItem>> _loadAllTypesPage(int page) async {
    final results = await Future.wait([
      _tmdb.discover(type: 'movie', genreId: _genreId, sortBy: _sort,
        minRating: _minRating == 0 ? null : _minRating, page: page),
      _tmdb.discover(type: 'tv', genreId: _genreId,
        sortBy: _sort == 'primary_release_date.desc' ? 'first_air_date.desc' : _sort,
        minRating: _minRating == 0 ? null : _minRating, page: page),
    ]);
    final unique = <String, MediaItem>{};
    for (final group in results) {
      for (final item in group) {
        unique['${item.mediaType}:${item.id}'] = item;
      }
    }
    final merged = unique.values.toList();
    _sortMediaItems(merged);
    return merged;
  }

  int _releaseYear(MediaItem item) {
    final date = item.releaseDate;
    if (date.length < 4) return 0;
    final year = int.tryParse(date.substring(0, 4)) ?? 0;
    return year <= DateTime.now().year ? year : 0;
  }

  void _sortMediaItems(List<MediaItem> items) {
    if (_sort == 'primary_release_date.desc') {
      items.sort((a, b) => _releaseYear(b).compareTo(_releaseYear(a)));
    } else if (_sort == 'vote_average.desc') {
      items.sort((a, b) => b.voteAverage.compareTo(a.voteAverage));
    } else {
      items.sort((a, b) => b.popularity.compareTo(a.popularity));
    }
  }

  Future<void> _loadTrending() async {
    setState(() => _loading = true);
    _error = null;
    _page = 1;
    _hasMore = true;
    try {
      List<MediaItem> results;
      try {
        results = await _tmdb.trending(page: 1);
      } catch (_) {
        // Some proxy deployments do not expose the trending endpoint.
        // Popular movie and TV lists are a safe first-page fallback.
        final popular = await Future.wait([
          _tmdb.popular(type: 'movie', page: 1),
          _tmdb.popular(type: 'tv', page: 1),
        ]);
        final unique = <String, MediaItem>{};
        for (final item in [...popular[0], ...popular[1]]) {
          unique['${item.mediaType}:${item.id}'] = item;
        }
        results = unique.values.toList()..sort((a, b) => b.popularity.compareTo(a.popularity));
      }
      if (mounted) setState(() {
        _items = results;
        _page = 1;
        _hasMore = results.isNotEmpty;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Каталог сейчас недоступен. Проверьте интернет на телевизоре и нажмите «Повторить».');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _applyFilters() async {
    setState(() => _loading = true);
    _error = null;
    try {
      var r = _type == 'all' && _genreId == null && _minRating == 0 && _sort == 'popularity.desc'
          ? await _tmdb.trending(page: 1)
          : _type == 'all' ? await _loadAllTypesPage(1)
          : await _tmdb.discover(type: _apiType, genreId: _effectiveGenre,
              sortBy: _sort == 'primary_release_date.desc' && _apiType == 'tv' ? 'first_air_date.desc' : _sort,
              minRating: _minRating == 0 ? null : _minRating);
      // If the date-sorted discover query is empty, retry the released catalogue
      // and sort its returned dates locally instead of showing an empty screen.
      if (r.isEmpty && _sort == 'primary_release_date.desc') {
        if (_type == 'all') {
          final pages = await Future.wait([
            _tmdb.popular(type: 'movie', page: 1),
            _tmdb.popular(type: 'tv', page: 1),
          ]);
          r = [...pages[0], ...pages[1]];
        } else {
          r = await _tmdb.popular(type: _apiType, page: 1);
        }
      }
      if (_sort == 'primary_release_date.desc') _sortMediaItems(r);
      if (mounted) setState(() { _items = r; _page = 1; _hasMore = r.isNotEmpty; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Не удалось применить фильтры.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadRecentlyOpened() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('recently_opened_media') ?? '[]';
      final decoded = jsonDecode(raw) as List<dynamic>;
      final items = decoded
          .whereType<Map>()
          .map((row) => MediaItem.fromJson(Map<String, dynamic>.from(row)))
          .where((item) => item.id > 0)
          .toList();
      if (mounted) setState(() => _recentlyOpened = items.take(12).toList());
    } catch (_) {}
  }

  Future<void> _saveRecentlyOpened(MediaItem item) async {
    final key = '${item.mediaType}:${item.id}';
    final next = [item, ..._recentlyOpened.where((e) => '${e.mediaType}:${e.id}' != key)].take(12).toList();
    if (mounted) setState(() => _recentlyOpened = next);
    try {
      final prefs = await SharedPreferences.getInstance();
      final data = next.map((e) => {
        'id': e.id, 'title': e.title, 'poster_path': e.posterPath,
        'backdrop_path': e.backdropPath, 'release_date': e.releaseDate,
        'vote_average': e.voteAverage, 'vote_count': e.voteCount,
        'popularity': e.popularity, 'genre_ids': e.genreIds, 'media_type': e.mediaType,
        'original_language': e.originalLanguage,
      }).toList();
      await prefs.setString('recently_opened_media', jsonEncode(data));
    } catch (_) {}
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      setState(() { _items = []; _error = null; _loading = false; });
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 450), () => _searchMedia(value));
  }

  void _selectTab(int index) {
    setState(() => _selectedTab = index);
    if (index == 3 && !widget.tvMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _selectedTab == 3) {
          _searchFocus.requestFocus();
        }
      });
    }
  }

  Future<void> _searchMedia(String value) async {
    if (value.trim().isEmpty) { _loadTrending(); return; }
    setState(() => _loading = true);
    _error = null;
    try {
      final r = await _tmdb.search(value);
      if (mounted) setState(() { _items = r; _page = 1; _hasMore = r.isNotEmpty; });
    } catch (_) {
      if (mounted) setState(() => _error = 'Ошибка поиска. Проверьте подключение к интернету.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _surpriseMe() async {
    if (_items.isEmpty) {
      await _loadTrending();
    }
    if (!mounted || _items.isEmpty) return;
    final candidates = _items;
    final item = candidates[math.Random().nextInt(candidates.length)];
    await _open(item);
  }

  Future<void> _open(MediaItem item) async {
    await _saveRecentlyOpened(item);
    await Navigator.push(context, MaterialPageRoute(builder: (_) => MediaDetailsScreen(
      item: item,
      tvMode: widget.tvMode,
      preferredVideoQuality: widget.settingsService.settings.preferredVideoQuality,
    )));
    if (mounted) setState(() {});
  }

  Future<void> _openPage(Widget page) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => page));
    if (mounted) setState(() {});
  }

  Widget _filters() => Container(
    margin: const EdgeInsets.fromLTRB(16, 8, 16, 10),
    padding: const EdgeInsets.fromLTRB(13, 13, 13, 14),
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        colors: [Color(0xE51A2C49), Color(0xE5121D31), Color(0xE52D2541)],
        begin: Alignment.topLeft, end: Alignment.bottomRight,
      ),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: Colors.white.withValues(alpha: .09)),
      boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: .2), blurRadius: 18, offset: const Offset(0, 7))],
    ),
    child: Column(children: [
      Row(children: [
        const Expanded(child: Text('КАТАЛОГ', style: TextStyle(fontSize: 11, letterSpacing: 1.6,
            color: AppTheme.aqua, fontWeight: FontWeight.w900))),
        Text('Подбери по настроению', style: TextStyle(fontSize: 10, color: Colors.white.withValues(alpha: .62))),
      ]),
      const SizedBox(height: 12),
      TextField(
        controller: _search,
        onSubmitted: _searchMedia,
        decoration: InputDecoration(
          hintText: 'Поиск по каталогу',
          prefixIcon: const Icon(Icons.search),
          suffixIcon: IconButton(
            tooltip: 'Очистить поиск',
            icon: const Icon(Icons.close),
            onPressed: () { _search.clear(); _loadTrending(); },
          ),
        ),
      ),
      const SizedBox(height: 12),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: SegmentedButton<String>(
          showSelectedIcon: false,
          segments: const [
            ButtonSegment(value: 'all', label: Text('Популярное')),
            ButtonSegment(value: 'movie', label: Text('Фильмы')),
            ButtonSegment(value: 'tv', label: Text('Сериалы')),
            ButtonSegment(value: 'animation', label: Text('Мультфильмы')),
            ButtonSegment(value: 'animated_tv', label: Text('Мультсериалы')),
          ],
          selected: {_type},
          onSelectionChanged: (v) {
            setState(() { _type = v.first; _genreId = (v.first == 'animation' || v.first == 'animated_tv') ? 16 : null; });
            _loadGenres();
            _applyFilters();
          },
        ),
      ),
      const SizedBox(height: 10),
      Row(children: [
        Expanded(child: DropdownButtonFormField<int?>(
          value: _genreId,
          decoration: const InputDecoration(labelText: 'Жанр', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
          items: [
            const DropdownMenuItem<int?>(value: null, child: Text('Все жанры')),
            ..._genres.map((g) => DropdownMenuItem<int?>(value: g['id'] as int, child: Text(g['name'].toString()))),
          ],
          onChanged: (v) { setState(() => _genreId = v); _applyFilters(); },
        )),
        const SizedBox(width: 10),
        Expanded(child: DropdownButtonFormField<double>(
          value: _minRating,
          decoration: const InputDecoration(labelText: 'Рейтинг от', contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
          items: [0.0, 5.0, 6.0, 7.0, 8.0, 9.0].map((v) =>
              DropdownMenuItem(value: v, child: Text(v == 0 ? 'Любой' : '$v+'))).toList(),
          onChanged: (v) { setState(() => _minRating = v ?? 0); _applyFilters(); },
        )),
        const SizedBox(width: 6),
        PopupMenuButton<String>(
          tooltip: 'Сортировка',
          icon: const Icon(Icons.sort_rounded),
          onSelected: (v) { setState(() => _sort = v); _applyFilters(); },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'popularity.desc', child: Text('Популярные')),
            PopupMenuItem(value: 'vote_average.desc', child: Text('По рейтингу')),
            PopupMenuItem(value: 'primary_release_date.desc', child: Text('По году выпуска · новые сначала')),
            PopupMenuItem(value: 'revenue.desc', child: Text('По сборам')),
          ],
        ),
      ]),
      const SizedBox(height: 10),
      Align(
        alignment: Alignment.centerRight,
        child: TextButton.icon(
          onPressed: _loading ? null : _resetFilters,
          icon: const Icon(Icons.filter_alt_off_rounded, size: 18),
          label: const Text('Сбросить фильтры'),
        ),
      ),
    ]),
  );


  Widget _strip(List<MediaItem> list) {
    final tvLayout = widget.tvMode || MediaQuery.sizeOf(context).width >= 900;
    return DpadRegion(
      child: SizedBox(
    height: tvLayout ? 292 : 236,
    child: ListView.separated(
      primary: false,
      physics: const ClampingScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      scrollDirection: Axis.horizontal,
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(width: 11),
      itemBuilder: (_, i) => SizedBox(width: tvLayout ? 174 : 136, child: PosterCard(item: list[i], onTap: () => _open(list[i]))),
    ),
  ));
  }

  Widget _grid() {
    if (_loading) return const SliverFillRemaining(hasScrollBody: false, child: Center(child: CircularProgressIndicator()));
    if (_error != null) return SliverFillRemaining(hasScrollBody: false, child: Center(child: Text(_error!)));
    if (_items.isEmpty) return const SliverFillRemaining(hasScrollBody: false, child: Center(child: Text('Ничего не найдено.')));
    final width = MediaQuery.sizeOf(context).width;
    final tvLayout = width >= 900;
    final cols = width >= 1600 ? 8 : width >= 1100 ? 7 : tvLayout ? 5 : width > 700 ? 4 : 3;
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(14, 4, 14, 22),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: cols, childAspectRatio: tvLayout ? .62 : .57,
          crossAxisSpacing: tvLayout ? 18 : 12, mainAxisSpacing: tvLayout ? 20 : 16),
        delegate: SliverChildBuilderDelegate(
          (_, i) => i >= _items.length ? const Center(child: CircularProgressIndicator())
            : PosterCard(item: _items[i], onTap: () => _open(_items[i])),
          childCount: _items.length + (_hasMore ? 1 : 0)),
      ),
    );
  }

  void _openHomeSection(List<MediaItem> items, String type) {
    setState(() {
      _type = type;
      _catalogSection = type == 'tv' ? 'Сериалы' : 'Фильмы';
      _genreId = null;
      _sort = 'popularity.desc';
      _search.clear();
      _items = List<MediaItem>.from(items);
      _page = 1;
      _hasMore = false;
      _loading = false;
      _error = null;
      _selectedTab = 1;
    });
  }

  Widget _homePage() {
    Widget section(String title, List<MediaItem> items, {VoidCallback? onSeeAll}) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 22, 18, 12),
          child: Row(children: [
            Expanded(child: Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
            if (onSeeAll != null)
              IconButton(
                tooltip: 'Открыть: $title',
                visualDensity: VisualDensity.compact,
                onPressed: onSeeAll,
                icon: const Icon(Icons.arrow_forward_rounded, color: Colors.white70, size: 22),
              ),
          ]),
        ),
        if (items.isNotEmpty) _strip(items),
      ],
    );
    return RefreshIndicator(
      onRefresh: () async {
        await Future.wait([_loadTrending(), _loadHomeSections()]);
      },
      child: ListView(
        primary: false,
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: const EdgeInsets.only(bottom: 20),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 14, 14, 2),
            child: Row(children: [
              const Expanded(child: Text('KinoKino', style: TextStyle(fontSize: 25, fontWeight: FontWeight.w900))),
              IconButton(tooltip: 'Поиск', onPressed: () => _selectTab(3),
                icon: const Icon(Icons.search_rounded)),
            ]),
          ),
          if (_homeSectionsLoading && _foreignMovies.isEmpty && _russianMovies.isEmpty)
            const SizedBox(height: 180, child: Center(child: CircularProgressIndicator())),
          if (_error != null && _foreignMovies.isEmpty && _russianMovies.isEmpty)
            Padding(padding: const EdgeInsets.all(24), child: Text(_error!)),
          section('Популярные зарубежные фильмы', _foreignMovies, onSeeAll: () => _openHomeSection(_foreignMovies, 'movie')),
          section('Популярные российские фильмы', _russianMovies, onSeeAll: () => _openHomeSection(_russianMovies, 'movie')),
          section('Популярные зарубежные сериалы', _foreignSeries, onSeeAll: () => _openHomeSection(_foreignSeries, 'tv')),
          section('Популярные российские сериалы', _russianSeries, onSeeAll: () => _openHomeSection(_russianSeries, 'tv')),
          FutureBuilder<List<Map<String, Object?>>>(
            future: LocalDatabase.favorites(),
            builder: (context, snapshot) {
              final rows = snapshot.data ?? const <Map<String, Object?>>[];
              final items = rows.take(14).map((row) => MediaItem(
                id: (row['id'] as num?)?.toInt() ?? 0,
                title: row['title'] as String? ?? 'Без названия',
                posterPath: row['poster_path'] as String?,
                mediaType: row['media_type'] as String? ?? 'movie',
                releaseDate: row['release_date'] as String? ?? '',
                voteAverage: (row['vote_average'] as num?)?.toDouble() ?? 0,
                voteCount: (row['vote_count'] as num?)?.toInt() ?? 0,
              )).where((e) => e.id > 0).toList();
              if (items.isEmpty) return const SizedBox.shrink();
              return section('Избранное', items);
            },
          ),
        ],
      ),
    );
  }

  Widget _catalogPage() {
    const sections = ['Фильмы', 'Сериалы', 'Спорт', 'ТВ-каналы'];
    final channels = _catalogSection == 'ТВ-каналы';
    final sport = _catalogSection == 'Спорт';
    return Column(children: [
      SizedBox(height: 58, child: Row(children: [
        for (final name in sections)
          Expanded(child: InkWell(
            onTap: () {
              setState(() {
                _catalogSection = name;
                if (name == 'Фильмы') { _type = 'movie'; _genreId = null; }
                if (name == 'Сериалы') { _type = 'tv'; _genreId = null; }
                if (name == 'Спорт') { _type = 'movie'; _genreId = 99; }
                if (name == 'ТВ-каналы') _genreId = null;
              });
              if (name == 'Фильмы' || name == 'Сериалы') _applyFilters();
            },
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(border: Border(bottom: BorderSide(
                color: _catalogSection == name ? const Color(0xFF079BE8) : Colors.transparent,
                width: 3,
              ))),
              child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13,
                  fontWeight: _catalogSection == name ? FontWeight.w700 : FontWeight.w400,
                  color: _catalogSection == name ? Colors.white : Colors.white70)),
            ),
          )),
      ])),
      if (!channels && !sport)
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
          child: Row(children: [
            Expanded(child: OutlinedButton.icon(
              onPressed: () => showModalBottomSheet<void>(
                context: context, isScrollControlled: true, backgroundColor: const Color(0xFF303A43),
                builder: (ctx) => SafeArea(child: Padding(
                  padding: EdgeInsets.fromLTRB(16, 18, 16, MediaQuery.viewInsetsOf(ctx).bottom + 20),
                  child: SingleChildScrollView(child: _filters()),
                )),
              ),
              icon: const Icon(Icons.tune_rounded, size: 18),
              label: const Text('Фильтры'),
              style: OutlinedButton.styleFrom(backgroundColor: const Color(0xFF303A43),
                foregroundColor: Colors.white, side: BorderSide.none, shape: const StadiumBorder()),
            )),
            const SizedBox(width: 7),
            Expanded(child: PopupMenuButton<String>(
              onSelected: (v) { setState(() => _sort = v); _applyFilters(); },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'popularity.desc', child: Text('По популярности')),
                PopupMenuItem(value: 'vote_average.desc', child: Text('По рейтингу')),
                PopupMenuItem(value: 'primary_release_date.desc', child: Text('По новизне')),
              ],
              child: Container(height: 42, padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: const BoxDecoration(color: Color(0xFF303A43),
                  borderRadius: BorderRadius.all(Radius.circular(24))),
                child: const Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                  Icon(Icons.sort_rounded, size: 17), SizedBox(width: 5),
                  Flexible(child: Text('Популярные', overflow: TextOverflow.ellipsis)),
                  Icon(Icons.keyboard_arrow_down),
                ]),
              ),
            )),
            const SizedBox(width: 7),
            Expanded(child: OutlinedButton.icon(
              onPressed: _loading ? null : _surpriseMe,
              icon: const Icon(Icons.shuffle_rounded, size: 17),
              label: const Text('Удиви меня', maxLines: 1, overflow: TextOverflow.ellipsis),
              style: OutlinedButton.styleFrom(backgroundColor: const Color(0xFF303A43),
                foregroundColor: const Color(0xFF079BE8), side: BorderSide.none, shape: const StadiumBorder()),
            )),
          ]),
        ),
      Expanded(child: channels
        ? const Center(child: Padding(padding: EdgeInsets.all(28), child: Text(
            'Раздел ТВ-каналов оформлен. Для воспроизведения каналов потребуется подключить источник телепрограммы.',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, height: 1.5))))
        : sport
          ? const Center(child: Padding(padding: EdgeInsets.all(28), child: Text(
              'Спортивный раздел. Источник спортивных трансляций пока не подключён.',
              textAlign: TextAlign.center, style: TextStyle(color: Colors.white70, height: 1.5))))
          : CustomScrollView(slivers: [SliverPadding(
              padding: const EdgeInsets.only(top: 4), sliver: _grid())])),
    ]);
  }

  Widget _searchPage() => Column(children:[
    Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 12),
      child: Row(children:[
        Expanded(child: TextField(
          controller: _search,
          focusNode: _searchFocus,
          autofocus: false,
          textInputAction: TextInputAction.search,
          onChanged: _onSearchChanged,
          onSubmitted: (value) {
            _searchDebounce?.cancel();
            _searchMedia(value);
          },
          decoration: InputDecoration(
            hintText: 'Поиск',
            prefixIcon: const Icon(Icons.search_rounded),
            suffixIcon: _search.text.isEmpty ? null : IconButton(
              tooltip: 'Очистить',
              onPressed: () {
                _search.clear();
                _onSearchChanged('');
                _searchFocus.requestFocus();
              },
              icon: const Icon(Icons.close_rounded),
            ),
          ),
        )),
        const SizedBox(width: 8),
        IconButton(
          tooltip: 'Найти',
          onPressed: () {
            _searchDebounce?.cancel();
            _searchMedia(_search.text);
          },
          icon: const Icon(Icons.search_rounded, color: Color(0xFF079BE8)),
        ),
      ]),
    ),
    Expanded(child: _search.text.trim().isEmpty
      ? _recentlyOpened.isEmpty
        ? const Center(child: Text('Начни вводить название фильма или сериала',
            textAlign: TextAlign.center, style: TextStyle(color: Colors.white60)))
        : ListView(
            padding: const EdgeInsets.only(bottom: 20),
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 12),
                child: Row(children: [
                  const Expanded(child: Text('Недавно открывали',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                  TextButton(
                    onPressed: () async {
                      setState(() => _recentlyOpened = []);
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.remove('recently_opened_media');
                    },
                    child: const Text('Очистить'),
                  ),
                ]),
              ),
              _strip(_recentlyOpened),
            ],
          )
      : CustomScrollView(slivers: [_grid()])),
  ]);

  Future<List<Map<String,Object?>>> _loadMyRows() async {
    final rows = switch (_mySection) {
      'history' => await LocalDatabase.history(),
      'ratings' => await LocalDatabase.ratings(),
      _ => await LocalDatabase.favorites(),
    };
    // Older saved entries may not have TMDB metadata. Restore it on demand so
    // scores and posters remain visible without a separate "My Library" page.
    await Future.wait(rows.map((row) async {
      final id = (row['id'] as num?)?.toInt() ?? 0;
      final score = (row['vote_average'] as num?)?.toDouble() ?? 0;
      final title = (row['title'] ?? '').toString().trim();
      final poster = (row['poster_path'] ?? '').toString();
      if (id <= 0 || (score > 0 && title.isNotEmpty && title != 'Без названия' && poster.isNotEmpty)) return;
      try {
        final type = row['media_type'] == 'tv' ? 'tv' : 'movie';
        final details = await _tmdb.details(id, type: type);
        final resolvedTitle = (details['title'] ?? details['name'] ?? '').toString().trim();
        if (resolvedTitle.isNotEmpty) row['title'] = resolvedTitle;
        final resolvedPoster = details['poster_path']?.toString();
        if (resolvedPoster != null && resolvedPoster.isNotEmpty) row['poster_path'] = resolvedPoster;
        final date = (details['release_date'] ?? details['first_air_date'] ?? '').toString();
        if (date.isNotEmpty) row['release_date'] = date;
        final rating = (details['vote_average'] as num?)?.toDouble() ?? 0;
        if (rating > 0) {
          row['vote_average'] = rating;
          row['vote_count'] = (details['vote_count'] as num?)?.toInt() ?? 0;
        }
      } catch (_) {
        // Keep the user's saved item visible if metadata lookup is unavailable.
      }
    }));
    return rows;
  }

  Widget _favoritesPage() => Column(children:[
    Padding(padding:const EdgeInsets.fromLTRB(18,18,18,10),child:Row(children:[
      const Expanded(child:Text('Моё',style:TextStyle(fontSize:25,fontWeight:FontWeight.w900)))])),
    Padding(padding:const EdgeInsets.symmetric(horizontal:12),child:Row(children:[
      for(final e in const [('favorites','Избранное'),('history','Просмотрено'),('ratings','Оценки')])
        Expanded(child:Padding(padding:const EdgeInsets.symmetric(horizontal:3),child:ChoiceChip(
          label:Center(child:Text(e.$2,maxLines:1,overflow:TextOverflow.ellipsis)),selected:_mySection==e.$1,
          onSelected:(_)=>setState(()=>_mySection=e.$1),showCheckmark:false,
          selectedColor:const Color(0xFF079BE8).withValues(alpha:.22),
          backgroundColor:const Color(0xFF303A43),side:BorderSide.none)))])),
    Expanded(child:FutureBuilder<List<Map<String,Object?>>>(
      key:ValueKey(_mySection),future:_loadMyRows(),
      builder:(context,snap){
        if(snap.connectionState==ConnectionState.waiting && !snap.hasData)return const Center(child:CircularProgressIndicator());
        if(snap.hasError)return Center(child:Text('Не удалось загрузить список: ${snap.error}'));
        final rows=snap.data ?? const <Map<String,Object?>>[];
        if(rows.isEmpty)return Center(child:Text(_mySection=='history'
          ?'Здесь появятся просмотренные фильмы и сериалы.'
          :_mySection=='ratings'?'Здесь появятся фильмы и сериалы, которым ты поставил оценку.':'Добавляй фильмы и сериалы в избранное.'));
        return GridView.builder(padding:const EdgeInsets.fromLTRB(14,16,14,24),
          gridDelegate:const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount:3,childAspectRatio:.52,crossAxisSpacing:12,mainAxisSpacing:14),
          itemCount:rows.length,itemBuilder:(context,index){
            final row=rows[index];
            final item=MediaItem(id:(row['id'] as num?)?.toInt()??0,
              title:row['title'] as String? ?? 'Без названия',posterPath:row['poster_path'] as String?,
              releaseDate:row['release_date'] as String? ?? '',
              voteAverage:(row['vote_average'] as num?)?.toDouble() ?? 0,
              voteCount:(row['vote_count'] as num?)?.toInt() ?? 0,
              mediaType:row['media_type'] as String? ?? 'movie');
            final personalRating=(row['user_rating'] as num?)?.toDouble();
            return Column(crossAxisAlignment:CrossAxisAlignment.stretch,children:[
              Expanded(child:PosterCard(item:item,onTap:()=>_open(item))),
              if(_mySection=='ratings' && personalRating!=null)
                Padding(padding:const EdgeInsets.only(top:3),child:Text(
                  'Твоя оценка: ${personalRating.toStringAsFixed(0)}/10',
                  maxLines:1,overflow:TextOverflow.ellipsis,
                  style:const TextStyle(color:Colors.amber,fontSize:11,fontWeight:FontWeight.w600))),
            ]);
          });
      })),
  ]);

  Widget _profilePage() {
    final user = Supabase.instance.client.auth.currentUser;
    final profileName = user?.userMetadata?['display_name']?.toString().trim();
    final accountName = (profileName != null && profileName.isNotEmpty)
        ? profileName
        : (user?.email?.split('@').first ?? 'Пользователь');
    Widget action(IconData icon,String title,VoidCallback callback)=>Container(
      margin:const EdgeInsets.only(bottom:8),
      decoration:BoxDecoration(color:const Color(0xFF303A43),borderRadius:BorderRadius.circular(12)),
      child:ListTile(leading:Icon(icon,color:Colors.white70),title:Text(title,style:const TextStyle(fontSize:15)),
        trailing:const Icon(Icons.chevron_right_rounded,color:Colors.white70),onTap:callback));
    return ListView(padding:const EdgeInsets.fromLTRB(16,18,16,24),children:[
      const Center(child:Text('Профиль KinoKino',style:TextStyle(fontSize:23,fontWeight:FontWeight.w900))),
      const SizedBox(height:14),
      Text(user==null
        ?'Войдите в аккаунт, чтобы синхронизировать избранное, историю просмотров и настройки между устройствами.'
        :'Вы вошли как $accountName. Ваш аккаунт и данные доступны в приложении.',
        style:const TextStyle(color:Colors.white70,fontSize:15,height:1.5)),
      const SizedBox(height:16),
      Container(padding:const EdgeInsets.all(18),decoration:BoxDecoration(borderRadius:BorderRadius.circular(14),
        gradient:const LinearGradient(colors:[Color(0xFF078E9C),Color(0xFF78B99C),Color(0xFFE7C76A)])),
        child:const Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Text('KinoKino',style:TextStyle(color:Colors.white,fontSize:21,fontWeight:FontWeight.w900)),
          SizedBox(height:6),Text('Твоя коллекция фильмов и сериалов — в одном месте.',
            style:TextStyle(color:Colors.white,fontSize:14,height:1.4))])),
      const SizedBox(height:20),
      if(user==null) FilledButton(
        style:FilledButton.styleFrom(backgroundColor:const Color(0xFF303A43),foregroundColor:Colors.white,
          minimumSize:const Size.fromHeight(54),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(12))),
        onPressed:()=>_openPage(AuthScreen(tvMode:widget.tvMode)),
        child:const Text('Вход и регистрация',style:TextStyle(fontWeight:FontWeight.w700,fontSize:16)))
      else Container(padding:const EdgeInsets.all(16),decoration:BoxDecoration(
        color:const Color(0xFF303A43),borderRadius:BorderRadius.circular(12)),
        child:Row(children:[const CircleAvatar(radius:26,child:Icon(Icons.person,size:30)),const SizedBox(width:14),
          Expanded(child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
            Text(accountName,style:const TextStyle(fontWeight:FontWeight.w800,fontSize:17)),
            if(user.email!=null) Text(user.email!,style:const TextStyle(color:Colors.white60,fontSize:12)),
          ]))])),
      const SizedBox(height:20),
      action(Icons.palette_outlined,'Вид приложения',()=>_openPage(SettingsScreen(service:widget.settingsService))),
      action(Icons.high_quality_outlined,'Предпочтительное качество',()=>_openPage(PreferredVideoQualityScreen(service:widget.settingsService))),
      action(Icons.share_outlined,'Рекомендовать KinoKino',(){
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('Спасибо, что делишься KinoKino!')));}),
      action(Icons.info_outline,'О приложении',()=>_openPage(const AboutScreen())),
      if(_isCreator)action(Icons.admin_panel_settings_outlined,'Панель создателя',()=>_openPage(const CreatorConsoleScreen())),
      if(user!=null)action(Icons.logout_rounded,'Выйти',()async{await AuthService().signOut();if(mounted)setState((){});}),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final pages = [_homePage(), _catalogPage(), _favoritesPage(), _searchPage(), _profilePage()];
    const names = ['Главная', 'Каталог', 'Моё', 'Поиск', 'Профиль'];
    const icons = [Icons.home_rounded, Icons.grid_view_rounded, Icons.bookmark_border_rounded, Icons.search_rounded, Icons.person_outline_rounded];
    final tvLayout = MediaQuery.sizeOf(context).width >= 900;
    final content = NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_selectedTab == 1 || _selectedTab == 2) {
          if (notification.metrics.pixels > 150 && !_showTopSearch) {
            setState(() => _showTopSearch = true);
          } else if (notification.metrics.pixels <= 150 && _showTopSearch) {
            setState(() => _showTopSearch = false);
          }
          if (notification.metrics.extentAfter < 700) _loadMore();
        }
        return false;
      },
      child: FocusTraversalGroup(
        child: SafeArea(child: IndexedStack(index: _selectedTab, children: pages)),
      ),
    );
    return Scaffold(
      backgroundColor: const Color(0xFF20272D),
      body: tvLayout
          ? Row(children: [
              NavigationRail(
                selectedIndex: _selectedTab,
                onDestinationSelected: _selectTab,
                labelType: NavigationRailLabelType.all,
                backgroundColor: const Color(0xFF394852),
                indicatorColor: const Color(0x33079BE8),
                minWidth: 92,
                destinations: [for (var i = 0; i < names.length; i++) NavigationRailDestination(
                  icon: Icon(icons[i], size: 25),
                  selectedIcon: Icon(icons[i], color: const Color(0xFF079BE8), size: 26),
                  label: Text(names[i]),
                )],
              ),
              Expanded(child: content),
            ])
          : content,
      bottomNavigationBar: tvLayout ? null : NavigationBar(
        selectedIndex: _selectedTab, onDestinationSelected: _selectTab,
        backgroundColor: const Color(0xFF303A42), indicatorColor: const Color(0x3320B8C8), height: 68,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: [for (var i = 0; i < names.length; i++) NavigationDestination(
          icon: Icon(icons[i], size: 22), selectedIcon: Icon(icons[i], color: const Color(0xFF20B8C8), size: 23), label: names[i])],
      ),
    );
  }
}
