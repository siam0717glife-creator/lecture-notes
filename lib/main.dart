import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'screens/lecture_detail_screen.dart';
import 'screens/onboarding_screen.dart';
import 'screens/recording_screen.dart';
import 'screens/settings_screen.dart';
import 'services/audio_import.dart';
import 'services/background_recording.dart';
import 'services/backup.dart';
import 'services/languages.dart';
import 'services/lecture_store.dart';
import 'services/server_client.dart';
import 'services/settings.dart';
import 'services/l10n.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // 本番版では画面の部品でエラーが起きると灰色の箱になるだけなので、内容を表示する。
  ErrorWidget.builder = (details) => _ErrorView(details.exceptionAsString());
  BackgroundRecording.init();
  runApp(const LectureNotesApp());
}

/// 起動時に読み込むもの（設定と保存先）。
class _AppData {
  final AppSettings settings;
  final LectureStore store;
  _AppData(this.settings, this.store);

  static Future<_AppData> load() async {
    const limit = Duration(seconds: 10);
    final settings = await AppSettings.load().timeout(
      limit,
      onTimeout: () =>
          throw tr('設定の読み込みが終わりません', 'Settings did not finish loading'),
    );
    final store = await LectureStore.open().timeout(
      limit,
      onTimeout: () => throw tr(
        '保存フォルダの準備が終わりません',
        'The storage folder did not finish preparing',
      ),
    );
    return _AppData(settings, store);
  }
}

class LectureNotesApp extends StatefulWidget {
  const LectureNotesApp({super.key});

  @override
  State<LectureNotesApp> createState() => _LectureNotesAppState();
}

class _LectureNotesAppState extends State<LectureNotesApp> {
  // 先に画面を出してから読み込み、失敗したら理由を表示する。
  late final Future<_AppData> _data = _AppData.load();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: tr('議事録', 'Minutes'),
      theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: FutureBuilder<_AppData>(
        future: _data,
        builder: (context, snap) {
          if (snap.hasError) {
            return Scaffold(
              body: _ErrorView(
                tr(
                  '起動できませんでした: ${snap.error}',
                  'Could not start: ${snap.error}',
                ),
              ),
            );
          }
          if (!snap.hasData) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          return HomeScreen(
            settings: snap.data!.settings,
            store: snap.data!.store,
          );
        },
      ),
    );
  }
}

/// エラーの内容を、スクリーンショットで送れるように表示する。
class _ErrorView extends StatelessWidget {
  final String message;
  const _ErrorView(this.message);

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: SingleChildScrollView(
            child: Text(
              tr(
                'エラーが起きました。この画面のスクリーンショットを送ってください。\n\n$message',
                'An error occurred. Please send a screenshot of this screen.\n\n$message',
              ),
              style: const TextStyle(color: Colors.black, fontSize: 14),
              textDirection: TextDirection.ltr,
            ),
          ),
        ),
      ),
    );
  }
}

/// 保存した会議の一覧と、録音開始ボタンがある最初の画面。
class HomeScreen extends StatefulWidget {
  final AppSettings settings;
  final LectureStore store;
  const HomeScreen({super.key, required this.settings, required this.store});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late Future<List<Lecture>> _lectures = widget.store.list();

  void _reload() => setState(() {
    _lectures = widget.store.list();
  });

  @override
  void initState() {
    super.initState();
    // はじめて開いたときは、使い方の案内を見せる。
    if (!widget.settings.onboarded) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _showGuide());
    }
  }

  /// 使い方の案内を見せる。初回は、終わったら設定に進めるようにする。
  Future<void> _showGuide() async {
    final first = !widget.settings.onboarded;
    await Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (c) => OnboardingScreen(onDone: () => Navigator.pop(c)),
      ),
    );
    await widget.settings.setOnboarded();
    if (!mounted || !first) return;
    if (!widget.settings.canTranscribe) {
      final go = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(tr('はじめに設定をしましょう', 'Let us set things up first')),
          content: Text(
            tr(
              '文字起こしと要約を使うには、設定で招待コード（または自分のキー）を入れてください。',
              'To use transcription and summaries, enter an invite code (or your own keys) in Settings.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: Text(tr('あとで', 'Later')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(tr('設定する', 'Open Settings')),
            ),
          ],
        ),
      );
      if (go == true) await _openSettings();
    }
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(settings: widget.settings),
      ),
    );
    setState(() {});
  }

  Future<void> _startRecording() async {
    if (!widget.settings.canTranscribe) {
      await _openSettings();
      if (!widget.settings.canTranscribe) return;
    }
    if (!mounted) return;
    final answer = await _askTitle();
    if (answer == null || !mounted) return;
    final (title, language) = answer;
    await widget.settings.setLanguage(language);
    if (!mounted) return;
    final saved = await Navigator.of(context).push<Lecture>(
      MaterialPageRoute(
        builder: (_) => RecordingScreen(
          store: widget.store,
          settings: widget.settings,
          title: title,
          language: language,
        ),
      ),
    );
    _reload();
    // 録音が終わったら、そのまま会議の画面を開く。
    if (saved != null && mounted) await _openLecture(saved);
  }

  /// 録音・動画ファイルを選んで文字起こしし、新しい会議として保存する。
  Future<void> _importFile() async {
    final s = widget.settings;
    if (!s.canTranscribe) {
      await _openSettings();
      if (!s.canTranscribe || !mounted) return;
    }
    final messenger = ScaffoldMessenger.of(context);
    final PlatformFile? picked;
    try {
      picked = await FilePicker.pickFile(
        dialogTitle: tr('録音・動画のファイルを選ぶ', 'Choose an audio or video file'),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(tr('ファイルを開けませんでした: $e', 'Could not open the file: $e')),
        ),
      );
      return;
    }
    final path = picked?.path;
    if (path == null || !mounted) return;
    final name = picked!.name;
    final dot = name.lastIndexOf('.');
    final answer = await _askTitle(
      title: dot > 0 ? name.substring(0, dot) : name,
      actionLabel: tr('文字起こしする', 'Transcribe'),
    );
    if (answer == null || !mounted) return;
    final (title, language) = answer;
    await s.setLanguage(language);
    if (!mounted) return;
    Lecture? lecture;
    try {
      final saved = await _withProgress(
        tr(
          '文字起こししています…\n長いファイルは数分かかります。画面を閉じずにお待ちください。',
          'Transcribing…\nLong files take a few minutes. Please keep this screen open.',
        ),
        () async {
          final file = File(path);
          final auth = s.useServer
              ? 'Bearer ${await ServerClient(s.serverUrl, s.inviteCode).deepgramToken()}'
              : 'Token ${s.deepgramApiKey}';
          final result = await AudioImport.transcribe(
            file,
            auth: auth,
            model: s.model,
            language: language,
            keyterms: s.terms,
          );
          if (result.lines.isEmpty) {
            throw AudioImportException(
              tr('話し声が見つかりませんでした。', 'No speech was found.'),
            );
          }
          lecture = await widget.store.create(title: title, language: language);
          await file.copy(lecture!.audioFile.path);
          return widget.store.save(
            lecture!,
            transcript: result.text,
            duration: result.duration,
            lineStarts: result.starts,
          );
        },
      );
      _reload();
      if (mounted) await _openLecture(saved);
    } catch (e) {
      // 途中まで作った会議は消しておく。
      final half = lecture;
      if (half != null) {
        try {
          await widget.store.delete(half);
        } catch (_) {}
      }
      messenger.showSnackBar(
        SnackBar(
          content: Text(tr('文字起こしできませんでした: $e', 'Could not transcribe: $e')),
        ),
      );
    }
  }

  Future<void> _openLecture(Lecture lecture) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => LectureDetailScreen(
          store: widget.store,
          settings: widget.settings,
          lecture: lecture,
        ),
      ),
    );
    _reload();
  }

  /// すべての会議を zip にまとめ、共有メニューから Google ドライブなどに保存する。
  Future<void> _exportBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final zip = await _withProgress(
        tr('バックアップを作っています…', 'Creating a backup…'),
        () async => Backup.export(widget.store, await getTemporaryDirectory()),
      );
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(zip.path, mimeType: 'application/zip')],
          subject: tr('議事録のバックアップ', 'Minutes backup'),
          text: tr(
            '議事録のバックアップです。Google ドライブなどに保存してください。',
            'This is a backup of your minutes. Save it to Google Drive or similar.',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr('バックアップできませんでした: $e', 'Could not create a backup: $e'),
          ),
        ),
      );
    }
  }

  /// 保存しておいた zip を選び、会議を戻す。
  Future<void> _restoreBackup() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: tr('バックアップのファイルを選ぶ', 'Choose a backup file'),
      );
      final path = picked?.path;
      if (path == null) return;
      final count = await _withProgress(
        tr('バックアップから戻しています…', 'Restoring from backup…'),
        () async => Backup.restore(
          widget.store,
          File(path),
          await getTemporaryDirectory(),
        ),
      );
      _reload();
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            count == 0
                ? tr(
                    '新しく戻す会議はありませんでした（すでに全部あります）',
                    'No new meetings to restore (you already have them all)',
                  )
                : tr('$count件の会議を戻しました', 'Restored $count meetings'),
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text(tr('戻せませんでした: $e', 'Could not restore: $e'))),
      );
    }
  }

  /// 時間がかかる作業の間、くるくるを出しておく。
  Future<T> _withProgress<T>(String message, Future<T> Function() task) async {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(
            children: [
              const CircularProgressIndicator(),
              const SizedBox(width: 16),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      ),
    );
    try {
      return await task();
    } finally {
      if (mounted) Navigator.of(context, rootNavigator: true).pop();
    }
  }

  /// 会議名と話す言語を聞く。
  Future<(String, String)?> _askTitle({String? title, String? actionLabel}) {
    final action = actionLabel ?? tr('録音を始める', 'Start recording');
    final now = DateTime.now();
    final controller = TextEditingController(
      text:
          title ??
          tr(
            '${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')} の会議',
            'Meeting ${now.month}/${now.day} ${now.hour}:${now.minute.toString().padLeft(2, '0')}',
          ),
    );
    var language = widget.settings.language;
    return showDialog<(String, String)>(
      context: context,
      builder: (c) => StatefulBuilder(
        builder: (c, setDialog) => AlertDialog(
          title: Text(tr('会議名', 'Meeting name')),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: controller, autofocus: true),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: language,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: tr('話す言語', 'Spoken language'),
                  helperText: tr(
                    '日本語以外でも、要約と翻訳は日本語で作れます',
                    'Summaries are written in English, whatever language is spoken',
                  ),
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final l in MeetingLanguage.all)
                    DropdownMenuItem(value: l.code, child: Text(l.label)),
                ],
                onChanged: (v) => setDialog(() => language = v ?? 'ja'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(tr('やめる', 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, (
                controller.text.trim().isEmpty
                    ? tr('無題の会議', 'Untitled meeting')
                    : controller.text.trim(),
                language,
              )),
              child: Text(action),
            ),
          ],
        ),
      ),
    );
  }

  String _formatDuration(Duration d) => d.inHours > 0
      ? tr(
          '${d.inHours}時間${d.inMinutes % 60}分',
          '${d.inHours} h ${d.inMinutes % 60} min',
        )
      : tr(
          '${d.inMinutes}分${d.inSeconds % 60}秒',
          '${d.inMinutes} min ${d.inSeconds % 60} s',
        );

  /// よく出る言葉（人名・社名・専門用語）を、その場で登録する。
  Future<void> _editTerms() async {
    final controller = TextEditingController(text: widget.settings.termsText);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('よく出る言葉', 'Common words')),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              tr(
                '人名・社名・専門用語を1行に1つ。聞き取りやすくなり、要約でも正しい書き方に直します。',
                'One name, company or technical term per line. They are recognized better and spelled correctly in summaries.',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              minLines: 4,
              maxLines: 8,
              decoration: InputDecoration(
                hintText: tr(
                  '例:\n山田太郎\n株式会社サンプル\n見積書',
                  'Example:\nJohn Smith\nSample Inc.\nQuotation',
                ),
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('やめる', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr('保存', 'Save')),
          ),
        ],
      ),
    );
    if (ok == true) await widget.settings.setTermsText(controller.text);
    // 閉じる動きが終わるまで入力欄が使うので、少し待ってから片付ける。
    Future.delayed(const Duration(seconds: 1), controller.dispose);
    if (ok == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr(
              '${widget.settings.terms.length}個の言葉を登録しました',
              'Saved ${widget.settings.terms.length} words',
            ),
          ),
        ),
      );
    }
  }

  /// バックアップを作るか戻すかを選ぶ。
  void _openBackup() {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.cloud_upload_outlined),
              title: Text(tr('バックアップを作る', 'Create a backup')),
              subtitle: Text(
                tr(
                  '全部の会議をまとめて、Google ドライブなどに保存',
                  'Bundle all meetings and save to Google Drive or similar',
                ),
              ),
              onTap: () {
                Navigator.pop(c);
                _exportBackup();
              },
            ),
            ListTile(
              leading: const Icon(Icons.cloud_download_outlined),
              title: Text(tr('バックアップから戻す', 'Restore from backup')),
              subtitle: Text(
                tr(
                  '保存しておいたファイルから会議を戻す',
                  'Bring meetings back from a saved file',
                ),
              ),
              onTap: () {
                Navigator.pop(c);
                _restoreBackup();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    Widget tile(IconData icon, String title, String note, VoidCallback onTap) =>
        Expanded(
          child: Card(
            margin: EdgeInsets.zero,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(icon, color: scheme.primary, size: 28),
                    const SizedBox(height: 10),
                    Text(title, style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(
                      note,
                      maxLines: 2,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
    const gap = SizedBox(width: 12, height: 12);
    return Scaffold(
      appBar: AppBar(
        title: Text(tr('議事録', 'Minutes')),
        actions: [
          IconButton(
            tooltip: tr('使い方', 'How to use'),
            icon: const Icon(Icons.help_outline),
            onPressed: _showGuide,
          ),
        ],
      ),
      body: FutureBuilder<List<Lecture>>(
        future: _lectures,
        builder: (context, snap) {
          final lectures = snap.data;
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              // いちばん使う録音は、大きく目立たせる。
              Material(
                color: scheme.primary,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: _startRecording,
                  child: Padding(
                    padding: const EdgeInsets.all(20),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 28,
                          backgroundColor: scheme.onPrimary,
                          child: Icon(
                            Icons.mic,
                            size: 32,
                            color: scheme.primary,
                          ),
                        ),
                        const SizedBox(width: 16),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                tr('録音を始める', 'Start recording'),
                                style: theme.textTheme.titleLarge?.copyWith(
                                  color: scheme.onPrimary,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                tr(
                                  '話した内容がその場で文字になり、終わると要約します',
                                  'Speech turns into text as you talk, then gets summarized',
                                ),
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: scheme.onPrimary,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              gap,
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tile(
                      Icons.upload_file,
                      tr('ファイルから作る', 'From a file'),
                      tr('録音や動画から文字起こし', 'Transcribe a recording or video'),
                      _importFile,
                    ),
                    gap,
                    tile(
                      Icons.menu_book_outlined,
                      tr('よく出る言葉', 'Common words'),
                      tr('人名・社名・専門用語を登録', 'Register names and terms'),
                      _editTerms,
                    ),
                  ],
                ),
              ),
              gap,
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    tile(
                      Icons.cloud_outlined,
                      tr('バックアップ', 'Backup'),
                      tr('会議をまとめて保存・戻す', 'Save or restore all meetings'),
                      _openBackup,
                    ),
                    gap,
                    tile(
                      Icons.settings_outlined,
                      tr('設定', 'Settings'),
                      tr('サーバー・キー・録音のこつ', 'Server, keys, recording tips'),
                      _openSettings,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              Text(
                lectures == null || lectures.isEmpty
                    ? tr('会議の一覧', 'Meetings')
                    : tr(
                        '会議の一覧（${lectures.length}件）',
                        'Meetings (${lectures.length})',
                      ),
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: 4),
              if (lectures == null)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (lectures.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    tr(
                      'まだ会議がありません。上の「録音を始める」か「ファイルから作る」で作れます。',
                      'No meetings yet. Use "Start recording" or "From a file" above.',
                    ),
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                )
              else
                for (final (i, l) in lectures.indexed) ...[
                  if (i > 0) const Divider(height: 1, indent: 56),
                  _lectureTile(l, scheme),
                ],
            ],
          );
        },
      ),
    );
  }

  Widget _lectureTile(Lecture l, ColorScheme scheme) {
    final summarized = l.summaryFile.existsSync();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(
        backgroundColor: summarized
            ? scheme.primaryContainer
            : scheme.surfaceContainerHighest,
        child: Icon(
          summarized ? Icons.description_outlined : Icons.mic_none,
          color: summarized
              ? scheme.onPrimaryContainer
              : scheme.onSurfaceVariant,
        ),
      ),
      title: Text(l.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        '${l.createdAt.year}/${l.createdAt.month}/${l.createdAt.day}・${_formatDuration(l.duration)}・${summarized ? tr('要約あり', 'Summarized') : tr('要約まだ', 'Not summarized')}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => _openLecture(l),
    );
  }
}
