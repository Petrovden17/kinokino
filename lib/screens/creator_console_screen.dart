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
      final values = await Future.wait([_creator.announcements(), _creator.loadAccounts()]);
      final overview = await _creator.loadOverview();
      if (!mounted) return;
      setState(() {
        _announcements = values[0];
        _accounts = values[1];
        _overview = overview;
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

  String _dateTimeLabel(dynamic value, {String fallback = '—'}) {
    final raw = value?.toString() ?? '';
    if (raw.isEmpty) return fallback;
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) return fallback;
    final local = parsed.toLocal();
    return '${local.day.toString().padLeft(2, '0')}.${local.month.toString().padLeft(2, '0')}.${local.year} ${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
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

  Future<void> _openAccountDetails(Map<String, dynamic> account) async {
    final future = _creator.loadUserDetail(account['id'].toString());
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Подробности пользователя'),
        content: SizedBox(
          width: 560,
          child: FutureBuilder<Map<String, dynamic>>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const SizedBox(height: 120, child: Center(child: CircularProgressIndicator()));
              }
              if (snapshot.hasError) {
                return SelectableText('Не удалось загрузить данные: ${snapshot.error}');
              }
              final data = snapshot.data ?? {};
              final user = Map<String, dynamic>.from(data['user'] as Map? ?? {});
              final activity = data['activity'] is Map
                  ? Map<String, dynamic>.from(data['activity'] as Map)
                  : <String, dynamic>{};
              final history = data['watch_history'] as List? ?? const [];
              final favorites = data['favorites'] as List? ?? const [];
              final ratings = data['ratings'] as List? ?? const [];
              final place = [
                activity['city'], activity['region'], activity['country'] ?? activity['country_code'],
              ].where((v) => v != null && v.toString().trim().isNotEmpty).join(', ');
              Widget line(String label, dynamic value) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  SizedBox(width: 142, child: Text(label, style: const TextStyle(color: Colors.white60))),
                  Expanded(child: SelectableText(value == null || value.toString().isEmpty ? '—' : value.toString())),
                ]),
              );
              return SingleChildScrollView(child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  line('Имя', user['display_name']),
                  line('Email', user['email']),
                  line('Тип аккаунта', user['is_anonymous'] == true ? 'Гостевой' : 'Обычный'),
                  line('ID', user['id']),
                  line('Регистрация', _dateTimeLabel(user['created_at'])),
                  line('Последний вход', _dateTimeLabel(user['last_sign_in_at'])),
                  const Divider(height: 22),
                  const Text('Сеть и местоположение', style: TextStyle(fontWeight: FontWeight.bold)),
                  line('IP-адрес', activity['last_ip']),
                  line('Местоположение', place),
                  line('Часовой пояс', activity['timezone']),
                  line('Последняя активность', _dateTimeLabel(activity['last_seen_at'])),
                  line('Посещений', activity['visit_count']),
                  line('Платформа', activity['platform']),
                  line('Версия приложения', activity['app_version']),
                  line('User-Agent', activity['user_agent']),
                  if (activity.isEmpty)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('Сетевые данные ещё не получены. Пользователь должен разрешить сбор аналитики и открыть приложение.',
                        style: TextStyle(color: Colors.white60, fontSize: 12)),
                    ),
                  const Divider(height: 22),
                  const Text('Активность в каталоге', style: TextStyle(fontWeight: FontWeight.bold)),
                  line('История просмотров', '${history.length} последних записей'),
                  line('Избранное', '${favorites.length} последних записей'),
                  line('Оценки', '${ratings.length} последних записей'),
                ],
              ));
            },
          ),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Закрыть'))],
      ),
    );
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

  Widget _statCard(String label, dynamic value) => SizedBox(
    width: 155,
    child: Card(child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(value?.toString() ?? '—', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
        const SizedBox(height: 3),
        Text(label, style: const TextStyle(fontSize: 11, color: Colors.white60)),
      ]),
    )),
  );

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
          Wrap(spacing: 10, runSpacing: 10, children: [
            _statCard('Пользователи', _overview['total_users']),
            _statCard('Гости', _overview['guest_users']),
            _statCard('Активны за 7 дней', _overview['active_7_days']),
            _statCard('Активны за 30 дней', _overview['active_30_days']),
            _statCard('Просмотры', _overview['watch_events']),
            _statCard('С IP/геоданными', _overview['users_with_activity']),
          ]),
          const SizedBox(height: 14),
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
              onTap: () => _openAccountDetails(account),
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
