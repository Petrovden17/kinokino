import 'package:flutter/material.dart';

class TvPlayerControls extends StatelessWidget {
  const TvPlayerControls({
    super.key,
    required this.onBack,
    required this.onPlayPause,
    required this.onSeekBack,
    required this.onSeekForward,
    required this.onSpeed,
    required this.onSubtitles,
    required this.speed,
    required this.playing,
    required this.subtitlesEnabled,
  });

  final VoidCallback onBack;
  final VoidCallback onPlayPause;
  final VoidCallback onSeekBack;
  final VoidCallback onSeekForward;
  final VoidCallback onSpeed;
  final VoidCallback onSubtitles;
  final double speed;
  final bool playing;
  final bool subtitlesEnabled;

  @override
  Widget build(BuildContext context) {
    final baseStyle = FilledButton.styleFrom(
      backgroundColor: const Color(0xE6202633),
      foregroundColor: Colors.white,
      minimumSize: const Size(150, 66),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ).copyWith(
      side: WidgetStateProperty.resolveWith((states) =>
        states.contains(WidgetState.focused)
          ? const BorderSide(color: Color(0xFFFFD21F), width: 3)
          : const BorderSide(color: Color(0x66FFFFFF), width: 1)),
      overlayColor: const WidgetStatePropertyAll(Color(0x33FFD21F)),
    );

    Widget control({
      required String label,
      required IconData icon,
      required VoidCallback action,
      bool primary = false,
      bool autofocus = false,
    }) => FilledButton.icon(
      autofocus: autofocus,
      onPressed: action,
      style: baseStyle.copyWith(
        backgroundColor: WidgetStatePropertyAll(
          primary ? const Color(0xFFFFD21F) : const Color(0xE6202633),
        ),
        foregroundColor: WidgetStatePropertyAll(
          primary ? Colors.black : Colors.white,
        ),
      ),
      icon: Icon(icon, size: 26),
      label: Text(label, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
    );

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(36, 0, 36, 28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.end,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [Color(0xF0000000), Color(0xBB000000), Colors.transparent],
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(22, 38, 22, 20),
                child: FocusTraversalGroup(
                  policy: ReadingOrderTraversalPolicy(),
                  child: Wrap(
                    alignment: WrapAlignment.spaceEvenly,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 14,
                    runSpacing: 14,
                    children: [
                      control(label: 'Назад', icon: Icons.arrow_back_rounded, action: onBack),
                      control(label: '−10 сек', icon: Icons.replay_10_rounded, action: onSeekBack),
                      control(
                        label: playing ? 'Пауза' : 'Играть',
                        icon: playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                        action: onPlayPause,
                        primary: true,
                        autofocus: true,
                      ),
                      control(label: '+10 сек', icon: Icons.forward_10_rounded, action: onSeekForward),
                      control(label: 'Скорость · ${speed.toStringAsFixed(2)}×', icon: Icons.speed_rounded, action: onSpeed),
                      control(
                        label: 'Субтитры · ${subtitlesEnabled ? 'Вкл.' : 'Выкл.'}',
                        icon: Icons.subtitles_rounded,
                        action: onSubtitles,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Пульт: стрелки — выбор · OK — действие · Назад — закрыть плеер',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white70, fontSize: 14, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}
