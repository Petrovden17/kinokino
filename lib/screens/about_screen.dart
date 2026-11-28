import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  static const _services = <_ServiceInfo>[
    _ServiceInfo('Flutter', 'Фреймворк интерфейса приложения', 'https://flutter.dev/'),
    _ServiceInfo('Dart', 'Язык программирования', 'https://dart.dev/'),
    _ServiceInfo('The Movie Database (TMDB)', 'Каталог фильмов и сериалов, описания, постеры, жанры и рекомендации', 'https://www.themoviedb.org/'),
    _ServiceInfo('Trakt', 'Дополнительные данные, похожие фильмы и сериалы', 'https://trakt.tv/'),
    _ServiceInfo('Watchmode', 'Информация о доступности контента и видеосервисах', 'https://watchmode.com/'),
    _ServiceInfo('Кинопоиск', 'Связанные данные каталога через подключённый серверный прокси', 'https://www.kinopoisk.ru/'),
    _ServiceInfo('Wikidata', 'Открытые справочные данные для сопоставления идентификаторов', 'https://www.wikidata.org/'),
    _ServiceInfo('Internet Archive', 'Поиск отдельных архивных видео с открытыми лицензиями', 'https://archive.org/'),
    _ServiceInfo('Cloudflare Workers', 'Промежуточный API для запросов к внешним каталогам', 'https://workers.cloudflare.com/'),
    _ServiceInfo('Supabase', 'Аккаунты, авторизация, облачная база данных и серверные функции', 'https://supabase.com/'),
    _ServiceInfo('GitHub', 'Репозиторий исходного кода KinoKino', 'https://github.com/Petrovden17/kinokino'),
    _ServiceInfo('GitHub Actions', 'Автоматические проверки и сборки приложения', 'https://github.com/Petrovden17/kinokino/actions'),
    _ServiceInfo('GitHub Releases', 'Публикация версий приложения', 'https://github.com/Petrovden17/kinokino/releases'),
    _ServiceInfo('OpenAI / ChatGPT', 'Инструмент помощи при разработке', 'https://openai.com/'),
  ];

  static const _packages = <_ServiceInfo>[
    _ServiceInfo('video_player', 'Воспроизведение видео', 'https://pub.dev/packages/video_player'),
    _ServiceInfo('video_player_win', 'Поддержка видеоплеера на Windows', 'https://pub.dev/packages/video_player_win'),
    _ServiceInfo('Dio', 'HTTP-запросы к сервисам', 'https://pub.dev/packages/dio'),
    _ServiceInfo('cached_network_image', 'Загрузка и кэширование изображений', 'https://pub.dev/packages/cached_network_image'),
    _ServiceInfo('SharedPreferences', 'Локальное хранение настроек', 'https://pub.dev/packages/shared_preferences'),
    _ServiceInfo('sqflite', 'Локальная база данных SQLite', 'https://pub.dev/packages/sqflite'),
    _ServiceInfo('flutter_secure_storage', 'Безопасное локальное хранение', 'https://pub.dev/packages/flutter_secure_storage'),
    _ServiceInfo('url_launcher', 'Открытие внешних ссылок', 'https://pub.dev/packages/url_launcher'),
    _ServiceInfo('path_provider', 'Доступ к каталогам файлов приложения', 'https://pub.dev/packages/path_provider'),
    _ServiceInfo('archive', 'Работа с архивами', 'https://pub.dev/packages/archive'),
    _ServiceInfo('crypto', 'Криптографические хеш-функции', 'https://pub.dev/packages/crypto'),
    _ServiceInfo('uuid', 'Создание уникальных идентификаторов', 'https://pub.dev/packages/uuid'),
    _ServiceInfo('webview_flutter', 'Отображение веб-страниц внутри приложения', 'https://pub.dev/packages/webview_flutter'),
    _ServiceInfo('flutter_inappwebview', 'Встроенный веб-просмотр', 'https://pub.dev/packages/flutter_inappwebview'),
  ];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('О KinoKino')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 28),
      children: [
        const Text('KinoKino', style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text(
          'Создано by Osirisvectory при помощи ChatGPT.',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 24),
        const Text('Сервисы и источники данных',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        for (final service in _services) _ServiceLine(service: service),
        const SizedBox(height: 16),
        const Text('Библиотеки и технологии',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        for (final service in _packages) _ServiceLine(service: service),
        const SizedBox(height: 16),
        const Text(
          'Нажмите на название, чтобы открыть официальный сайт или страницу проекта. '
          'Сторонние сервисы и библиотеки принадлежат их правообладателям. '
          'Указание сервиса не означает его одобрение или принадлежность KinoKino.',
          style: TextStyle(color: Colors.white60, fontSize: 12),
        ),
      ],
    ),
  );
}

class _ServiceInfo {
  const _ServiceInfo(this.name, this.detail, this.url);
  final String name;
  final String detail;
  final String url;
}

class _ServiceLine extends StatelessWidget {
  const _ServiceLine({required this.service});
  final _ServiceInfo service;

  Future<void> _open() async {
    final uri = Uri.parse(service.url);
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(service.name, style: const TextStyle(fontWeight: FontWeight.w600)),
    subtitle: Text(service.detail, style: const TextStyle(color: Colors.white70)),
    trailing: const Icon(Icons.open_in_new, size: 18),
    onTap: _open,
  );
}
