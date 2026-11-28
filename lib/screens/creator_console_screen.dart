import 'package:flutter/material.dart';
import '../services/creator_service.dart';
import '../services/tmdb_service.dart';

class CreatorConsoleScreen extends StatefulWidget {
  const CreatorConsoleScreen({super.key});
  @override
  State<CreatorConsoleScreen> createState() => _CreatorConsoleScreenState();
}

class _CreatorConsoleScreenState extends State<CreatorConsoleScreen> {
  final _creator = CreatorService();
  bool _loading = true;
  bool _checking = false;
  List<Map<String, dynamic>> _announcements = [];
  List<Map<String, dynamic>> _accounts = [];
  Map<String, dynamic> _overview = {};
  final _accountSearch = TextEditingController();
  int _accountPage = 1;
  bool _accountsHasMore = true;
  bool _accountsLoadingMore = false;
  String? _error;
  String? _diagnostics;
  bool _showExtraInfo = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    setState(() { _loading = true; _error = null; });
    try {
      if (!await _creator.isCreator()) {
        throw Exception('У этого аккаунта нет прав создателя.');
      }
      final values = await Future.wait([_creator.announcements(), _creator.loadAccounts(), _creator.loadOverview()]);
      if (!mounted) return;
      setState(() {
        _announcements = values[0];
        _accounts = values[1];
        _overview = values[2];
        _accountPage = 1;
        _accountsHasMore = _accounts.length == 100;
      });
    } catch (e) {
      if (mounted) setState(() => _error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  List<Map<String, dynamic>> get _visibleAccounts {
    final query = _accountSearch.text.trim().toLowerCase();
    if (query.isEmpty) return _accounts;
    return _accounts.where((account) =>
      (account['email']?.toString().toLowerCase().contains(query) ?? false) ||
      (account['display_name']?.toString().toLowerCase().contains(query) ?? false) ||
      account['id'].toString().toLowerCase().contains(query)).toList();
  }

  String _dateLabel(dynamic value, {String fallback = '—'}) {
    final raw = value?.toString() ?? '';
    if (raw.isEmpty) return fallback;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return fallback;
    final local = parsed.toLocal();
    return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year}';
  }

  bool _isBanned(Map<String, dynamic> account) {
    final raw = account['banned_until']?.toString();
    if (raw == null || raw.isEmpty) return false;
    final date = DateTime.tryParse(raw);
    return date != null && date.isAfter(DateTime.now().toUtc());
  }

  void _toggleExtraInfo() {
    setState(() => _showExtraInfo = !_showExtraInfo);
  }

  Future<void> _loadMoreAccounts() async {
    if (_accountsLoadingMore || !_accountsHasMore) return;
    setState(() => _accountsLoadingMore = true);
    try {
      final nextPage = _accountPage + 1;
      final rows = await _creator.loadAccounts(page: nextPage);
      if (!mounted) return;
      setState(() {
        _accounts.addAll(rows);
        _accountPage = nextPage;
        _accountsHasMore = rows.length == 100;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось загрузить следующие аккаунты: $e');
    } finally {
      if (mounted) setState(() => _accountsLoadingMore = false);
    }
  }


  String _metric(String key) => (_overview[key] ?? 0).toString();

  Widget _metricTile(String label, String value, IconData icon) => Card(
    child: Padding(
      padding: const EdgeInsets.all(14),
      child: Row(children: [
        Icon(icon, size: 25, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 12),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
        ])),
      ]),
    ),
  );

  String _mediaTitle(dynamic value) {
    if (value is Map) {
      for (final key in ['title', 'name', 'original_title', 'original_name']) {
        final title = value[key]?.toString().trim() ?? '';
        if (title.isNotEmpty) return title;
      }
    }
    return 'Без названия';
  }

  Future<void> _openAccountDetails(Map<String, dynamic> account) async {
    try {
      final detail = await _creator.loadUserDetail(account['id'].toString());
      if (!mounted) return;
      final user = Map<String, dynamic>.from(detail['user'] as Map? ?? {});
      final history = (detail['watch_history'] as List? ?? const []).whereType<Map>().toList();
      final favorites = (detail['favorites'] as List? ?? const []).whereType<Map>().toList();
      final ratings = (detail['ratings'] as List? ?? const []).whereType<Map>().toList();
      await showDialog<void>(context: context, builder: (ctx) => AlertDialog(
        title: Text((user['display_name']?.toString().isNotEmpty == true)
          ? user['display_name'].toString() : (user['email']?.toString() ?? 'Пользователь')),
        content: SizedBox(width: 520, child: SingleChildScrollView(child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            SelectableText('ID: ${user['id'] ?? ''}'),
            Text('Email: ${user['email'] ?? '—'}'),
            Text('Регистрация: ${_dateLabel(user['created_at'])}'),
            Text('Последний вход: ${_dateLabel(user['last_sign_in_at'], fallback: 'не входил')}'),
            Text('Email: ${user['email_confirmed_at'] == null ? 'не подтверждён' : 'подтверждён'}'),
            const Divider(height: 24),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Chip(label: Text('Просмотры: ${history.length}')),
              Chip(label: Text('Избранное: ${favorites.length}')),
              Chip(label: Text('Оценки: ${ratings.length}')),
            ]),
            const SizedBox(height: 12),
            const Text('Последние просмотры', style: TextStyle(fontWeight: FontWeight.bold)),
            if (history.isEmpty) const Text('Истории просмотров пока нет.'),
            for (final item in history.take(10))
              ListTile(dense: true, contentPadding: EdgeInsets.zero,
                title: Text(_mediaTitle(item['media'])),
                subtitle: Text('${item['media_type'] ?? ''} • ${_dateLabel(item['watched_at'])}')),
            const Divider(height: 24),
            const Text('Избранное', style: TextStyle(fontWeight: FontWeight.bold)),
            if (favorites.isEmpty) const Text('Пусто.'),
            for (final item in favorites.take(8))
              Text('• ${_mediaTitle(item['media'])}'),
            const Divider(height: 24),
            const Text('Оценки', style: TextStyle(fontWeight: FontWeight.bold)),
            if (ratings.isEmpty) const Text('Оценок пока нет.'),
            for (final item in ratings.take(8))
              Text('• ${item['rating'] ?? '—'}/10 — ${item['media_type'] ?? ''} #${item['media_id'] ?? ''}'),
          ],
        ))),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
      ));
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось открыть пользователя: $e');
    }
  }


  Future<void> _signOutAccount(Map<String, dynamic> account) async {
    final email = account['email']?.toString() ?? 'этого пользователя';
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Завершить все сеансы?'),
      content: Text('Пользователь $email будет выведен из KinoKino на всех устройствах.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Завершить сеансы')),
      ],
    ));
    if (yes != true) return;
    try {
      await _creator.signOutAccount(account['id'].toString());
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Все сеансы пользователя завершены.')));
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось завершить сеансы: $e');
    }
  }

  Future<void> _toggleAccountBan(Map<String, dynamic> account) async {
    final banned = _isBanned(account);
    final email = account['email']?.toString() ?? 'Без email';
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(banned ? 'Разблокировать аккаунт?' : 'Заблокировать аккаунт?'),
        content: Text(banned
          ? 'Пользователь $email снова сможет входить в KinoKino.'
          : 'Пользователь $email не сможет входить в KinoKino, пока блокировка не будет снята.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true),
            child: Text(banned ? 'Разблокировать' : 'Заблокировать')),
        ],
      ),
    );
    if (yes != true) return;
    try {
      await _creator.setAccountBanned(account['id'].toString(), banned: !banned);
      final updated = await _creator.loadAccounts(page: 1);
      if (!mounted) return;
      setState(() {
        _accounts = updated;
        _accountPage = 1;
        _accountsHasMore = updated.length == 100;
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(banned ? 'Аккаунт разблокирован.' : 'Аккаунт заблокирован.'),
      ));
    } catch (e) {
      if (mounted) setState(() => _error = 'Не удалось изменить аккаунт: $e');
    }
  }

  @override
  void dispose() {
    _accountSearch.dispose();
    super.dispose();
  }

  Future<void> _checkServices() async {
    setState(() { _checking = true; _diagnostics = 'Проверяем сервисы…'; });
    final lines = <String>[];
    try { await _creator.isCreator(); lines.add('Supabase: работает'); }
    catch (e) { lines.add('Supabase: ошибка — $e'); }
    try { await TmdbService().trending(); lines.add('TMDB: работает'); }
    catch (e) { lines.add('TMDB: ошибка — $e'); }
    if (mounted) setState(() { _diagnostics = lines.join('\n'); _checking = false; });
  }

  Future<void> _newAnnouncement() async {
    final title = TextEditingController();
    final body = TextEditingController();
    final formKey = GlobalKey<FormState>();
    bool published = false;
    final save = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setDialog) => AlertDialog(
        title: const Text('Новое объявление'),
        content: Form(key: formKey, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min, children: [
            TextFormField(controller: title, maxLength: 100,
              decoration: const InputDecoration(labelText: 'Заголовок'),
              validator: (v) => v == null || v.trim().length < 3 ? 'Минимум 3 символа' : null),
            TextFormField(controller: body, minLines: 3, maxLines: 6, maxLength: 2000,
              decoration: const InputDecoration(labelText: 'Текст'),
              validator: (v) => v == null || v.trim().length < 3 ? 'Минимум 3 символа' : null),
            SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Опубликовать сразу'),
              value: published, onChanged: (v) => setDialog(() => published = v)),
          ],
        ))),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
          FilledButton(onPressed: () {
            if (formKey.currentState!.validate()) Navigator.pop(ctx, true);
          }, child: const Text('Сохранить')),
        ],
      )),
    );
    if (save == true) {
      try {
        await _creator.createAnnouncement(title: title.text, body: body.text, published: published);
        await _refresh();
      } catch (e) {
        if (mounted) setState(() => _error = 'Не удалось сохранить: $e');
      }
    }
    title.dispose();
    body.dispose();
  }

  Future<void> _delete(String id) async {
    final yes = await showDialog<bool>(context: context, builder: (ctx) => AlertDialog(
      title: const Text('Удалить объявление?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Отмена')),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Удалить')),
      ],
    ));
    if (yes != true) return;
    try { await _creator.deleteAnnouncement(id); await _refresh(); }
    catch (e) { if (mounted) setState(() => _error = 'Не удалось удалить: $e'); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Панель создателя'),
      actions: [IconButton(onPressed: _loading ? null : _refresh, icon: const Icon(Icons.refresh))]),
    floatingActionButton: FloatingActionButton.extended(
      onPressed: _loading ? null : _newAnnouncement,
      icon: const Icon(Icons.add), label: const Text('Объявление')),
    body: _loading ? const Center(child: CircularProgressIndicator())
      : _error != null ? Center(child: Padding(padding: const EdgeInsets.all(24),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton(onPressed: _refresh, child: const Text('Повторить')),
          ])))
      : ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 96), children: [
          OutlinedButton.icon(
            onPressed: _toggleExtraInfo,
            icon: Icon(_showExtraInfo ? Icons.visibility_off_outlined : Icons.analytics_outlined),
            label: Text(_showExtraInfo ? 'Скрыть подробную информацию' : 'Дополнительная информация'),
          ),
          const SizedBox(height: 18),
          if (_showExtraInfo) ...[
          const Text('Управление аккаунтами', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _accountSearch,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Поиск по email, имени или ID',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          if (_showExtraInfo)
            Text('Загружено аккаунтов: ${_accounts.length}',
              style: const TextStyle(color: Colors.white60, fontSize: 12)),
          if (_visibleAccounts.isEmpty)
            const Padding(padding: EdgeInsets.all(16), child: Text('Аккаунты не найдены.')),
          for (final account in _visibleAccounts)
            Card(child: ListTile(
              leading: CircleAvatar(
                child: Icon(account['is_creator'] == true
                  ? Icons.shield_outlined
                  : _isBanned(account) ? Icons.block : Icons.person_outline),
              ),
              title: Text(
                (account['display_name']?.toString().trim().isNotEmpty == true)
                  ? account['display_name'].toString()
                  : (account['email']?.toString().isNotEmpty == true
                      ? account['email'].toString() : 'Аккаунт без имени'),
              ),
              subtitle: Text([
                account['is_creator'] == true ? 'Создатель — защищённый аккаунт'
                  : _isBanned(account) ? 'Заблокирован' : 'Активен',
                if (_showExtraInfo) account['email']?.toString() ?? '',
                if (_showExtraInfo) 'Регистрация: ${_dateLabel(account['created_at'])}',
                if (_showExtraInfo) 'Последний вход: ${_dateLabel(account['last_sign_in_at'], fallback: 'ещё не входил')}',
                if (_showExtraInfo) account['email_confirmed_at'] == null ? 'Email не подтверждён' : 'Email подтверждён',
              ].where((part) => part.isNotEmpty).join(' • ')),
              isThreeLine: _showExtraInfo,
              trailing: account['is_creator'] == true
                ? const Icon(Icons.verified_user_outlined, color: Colors.amber)
                : PopupMenuButton<String>(
                    onSelected: (value) {
                      if (value == 'toggle_ban') _toggleAccountBan(account);
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'toggle_ban',
                        child: Text(_isBanned(account) ? 'Разблокировать' : 'Заблокировать'),
                      ),
                    ],
                  ),
            )),
          if (_accountsHasMore && _accountSearch.text.trim().isEmpty)
            Center(child: OutlinedButton(
              onPressed: _accountsLoadingMore ? null : _loadMoreAccounts,
              child: _accountsLoadingMore
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Text('Загрузить ещё'),
            )),
          ],
          if (_showExtraInfo) ...[
          const SizedBox(height: 18),
          const Text('Диагностика сервисов', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          OutlinedButton.icon(onPressed: _checking ? null : _checkServices,
            icon: _checking ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.health_and_safety_outlined),
            label: const Text('Проверить Supabase и TMDB')),
          if (_diagnostics != null) Card(child: Padding(
            padding: const EdgeInsets.all(12), child: Text(_diagnostics!))),
          ],
          const SizedBox(height: 18),
          const Text('Объявления и обновления', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          if (_announcements.isEmpty) const Text('Объявлений пока нет.'),
          for (final item in _announcements) Card(child: ListTile(
            leading: Icon(item['is_published'] == true ? Icons.campaign : Icons.drafts_outlined),
            title: Text(item['title']?.toString() ?? ''),
            subtitle: Text(item['body']?.toString() ?? ''),
            trailing: PopupMenuButton<String>(
              onSelected: (value) async {
                if (value == 'toggle') {
                  await _creator.setAnnouncementPublished(item['id'].toString(), item['is_published'] != true);
                  await _refresh();
                } else if (value == 'delete') { await _delete(item['id'].toString()); }
              },
              itemBuilder: (_) => [
                PopupMenuItem(value: 'toggle', child: Text(item['is_published'] == true ? 'Снять с публикации' : 'Опубликовать')),
                const PopupMenuItem(value: 'delete', child: Text('Удалить')),
              ],
            ),
          )),
          const SizedBox(height: 12),
          const Text('Каталог KinoKino использует TMDB для метаданных. Панель проверяет его доступность, но не изменяет и не размещает видеопотоки TMDB.',
            style: TextStyle(color: Colors.white60, fontSize: 12)),
        ]),
  );
}
