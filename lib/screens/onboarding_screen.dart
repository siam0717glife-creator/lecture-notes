import 'package:flutter/material.dart';

import '../services/l10n.dart';

/// はじめてアプリを開いた人に、できることと使い方を3枚で見せる。
class OnboardingScreen extends StatefulWidget {
  /// 最後に「はじめる」を押したとき（または飛ばしたとき）に呼ぶ。
  final VoidCallback onDone;
  const OnboardingScreen({super.key, required this.onDone});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _Page {
  final IconData icon;
  final String title;
  final String body;
  const _Page(this.icon, this.title, this.body);
}

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _pages = [
    _Page(
      Icons.mic,
      tr('録音するだけで、議事録に', 'Just record, and get minutes'),
      tr(
        '「録音を始める」を押して会議をするだけ。話した内容がその場で文字になり、'
            '誰が話したかも分けて記録します。\n\n'
            '録音済みの音声や動画のファイルからも作れます。',
        'Press "Start recording" and hold your meeting. Speech turns into text as you talk, and who said what is recorded separately.\n\nYou can also create minutes from existing audio or video files.',
      ),
    ),
    _Page(
      Icons.auto_awesome,
      tr('AI が要約を書きます', 'AI writes the summary'),
      tr(
        '録音を終えると、AI が「決定事項」「やること」などに分けて要約します。\n\n'
            '会議・商談・講義・面談・現場の打ち合わせから種類を選べます。'
            '要約の ▶ の時刻を押すと、その場面の録音が流れます。',
        'When you finish recording, AI summarizes it into sections such as decisions and action items.\n\nChoose from meeting, sales, lecture, interview or site meeting types. Tap a ▶ time in the summary to play that part of the recording.',
      ),
    ),
    _Page(
      Icons.send,
      tr('そのまま共有', 'Share it right away'),
      tr(
        '要約は Word ファイルにしたり、LINE やメールで送ったりできます。\n\n'
            '人名や社名は「よく出る言葉」に登録しておくと、正しく書かれやすくなります。',
        'Summaries can be saved as Word files or sent by LINE or email.\n\nRegister names and company names in "Common words" so they are written correctly.',
      ),
    ),
  ];

  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final last = _index == _pages.length - 1;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: widget.onDone,
                child: Text(tr('とばす', 'Skip')),
              ),
            ),
            Expanded(
              child: PageView(
                controller: _controller,
                onPageChanged: (i) => setState(() => _index = i),
                children: [
                  for (final p in _pages)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 32),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CircleAvatar(
                            radius: 56,
                            backgroundColor: scheme.primaryContainer,
                            child: Icon(
                              p.icon,
                              size: 56,
                              color: scheme.onPrimaryContainer,
                            ),
                          ),
                          const SizedBox(height: 32),
                          Text(
                            p.title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            p.body,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              height: 1.6,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < _pages.length; i++)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 200),
                    margin: const EdgeInsets.all(4),
                    width: i == _index ? 24 : 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: i == _index
                          ? scheme.primary
                          : scheme.outlineVariant,
                      borderRadius: BorderRadius.circular(4),
                    ),
                  ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 24),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                ),
                onPressed: last
                    ? widget.onDone
                    : () => _controller.nextPage(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOut,
                      ),
                child: Text(
                  last ? tr('はじめる', 'Get started') : tr('次へ', 'Next'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
