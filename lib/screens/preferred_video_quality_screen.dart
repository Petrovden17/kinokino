import 'package:flutter/material.dart';
import '../services/settings_service.dart';

class PreferredVideoQualityScreen extends StatefulWidget {
  const PreferredVideoQualityScreen({super.key, required this.service});
  final SettingsService service;

  @override
  State<PreferredVideoQualityScreen> createState() => _PreferredVideoQualityScreenState();
}

class _PreferredVideoQualityScreenState extends State<PreferredVideoQualityScreen> {
  static const _qualities = <(String, String)>[
    ('2160', '4K 2160'),
    ('1440', '2K 1440'),
    ('1080', 'FullHD 1080'),
    ('720', 'HD 720'),
    ('480', 'SD 480'),
    ('360', 'SD 360'),
    ('240', 'SD 240'),
    ('144', 'SD 144'),
    ('sd', 'SD'),
  ];

  late String _selected;

  @override
  void initState() {
    super.initState();
    final saved = widget.service.settings.preferredVideoQuality;
    _selected = _qualities.any((quality) => quality.$1 == saved) ? saved : '1080';
    if (_selected != saved) {
      widget.service.update(widget.service.settings.copyWith(preferredVideoQuality: _selected));
    }
  }

  Future<void> _select(String value) async {
    if (_selected == value) return;
    setState(() => _selected = value);
    await widget.service.update(
      widget.service.settings.copyWith(preferredVideoQuality: value),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Предпочтительное качество')),
    body: ListView(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
      children: [
        const Padding(
          padding: EdgeInsets.only(bottom: 24),
          child: Text(
            'Выберите качество видео, которое будет включаться по умолчанию при просмотре. Если выбранное качество доступно для фильма или сериала, плеер запустит его автоматически. В любой момент качество можно изменить во время просмотра.',
            style: TextStyle(color: Colors.white70, fontSize: 16, height: 1.55),
          ),
        ),
        for (final quality in _qualities)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Material(
              color: _selected == quality.$1
                  ? const Color(0xFF3B4854)
                  : const Color(0xFF2B353E),
              borderRadius: BorderRadius.circular(12),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => _select(quality.$1),
                child: SizedBox(
                  height: 84,
                  child: Row(
                    children: [
                      const SizedBox(width: 24),
                      Radio<String>(
                        value: quality.$1,
                        groupValue: _selected,
                        onChanged: (value) {
                          if (value != null) _select(value);
                        },
                      ),
                      const SizedBox(width: 12),
                      Text(quality.$2, style: const TextStyle(fontSize: 16)),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    ),
  );
}
