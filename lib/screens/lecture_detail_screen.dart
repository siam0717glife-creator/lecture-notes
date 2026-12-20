import 'dart:io';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_edge_ai/flutter_edge_ai.dart' show CancelToken;
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../services/docx_export.dart';
import '../services/free_summarizer.dart';
import '../services/languages.dart';
import '../services/lecture_note_prompt.dart';
import '../services/lecture_store.dart';
import '../services/local_summarizer.dart';
import '../services/on_device_ai.dart';
import '../services/speaker_names.dart';
import '../services/summary_styles.dart';
import '../services/summary_times.dart';
import '../services/settings.dart';
import '../services/transcript_edit.dart';
import '../services/transcript_translator.dart';
import 'settings_screen.dart';
import '../services/l10n.dart';

/// 保存した会議の要約と文字起こし全文を表示する画面。
///
/// 要約は、OpenRouter の無料 AI でアプリの中で自動で作る。
/// 予備として、Claude アプリに渡して貼り付ける方法も残す。
class LectureDetailScreen extends StatefulWidget {
  final LectureStore store;
  final AppSettings settings;
  final Lecture lecture;
  const LectureDetailScreen({
    super.key,
    required this.store,
    required this.settings,
    required this.lecture,
  });

  @override
  State<LectureDetailScreen> createState() => _LectureDetailScreenState();
}

class _LectureDetailScreenState extends State<LectureDetailScreen> {
  String? _transcript;
  String? _summary;
  Map<String, String> _names = {};
  List<double?>? _lineStarts;
  final _player = AudioPlayer();
  bool _hasAudio = false;
  bool _summarizing = false;
  String? _progress;
  String? _usedModel;
  String? _summaryError;
  StreamSubscription<SummaryEvent>? _summarySub;

  /// スマホの中の AI。入っているか（調べ中は null）と、ダウンロードの様子。
  bool? _localReady;
  int? _downloadPercent;
  String? _downloadError;
  CancelToken? _downloadCancel;
  OnDeviceAi? _localAi;

  /// 要約の方法（auto / app / local、未選択は null）と、③で使う AI。
  /// 表示中の会議（名前を変えると入れ替わる）。
  late Lecture _lec = widget.lecture;

  late String? _method =
      widget.settings.summaryMethod == 'local' && !OnDeviceAi.supported
      ? null
      : widget.settings.summaryMethod;
  late LocalModel _localModel = LocalModel.byId(widget.settings.localModel);

  /// 要約の種類（会議・商談など）。
  late SummaryStyle _style = SummaryStyle.byId(widget.settings.summaryStyle);

  /// 種類と登録した言葉を反映した、要約の指示。
  String get _system =>
      LectureNotePrompt.instructionsFor(_style, terms: widget.settings.terms);

  Future<void> _chooseStyle(SummaryStyle style) async {
    await widget.settings.setSummaryStyle(style.id);
    setState(() => _style = style);
  }

  /// 選んだ AI がダウンロード済みか調べる。
  Future<bool> _checkLocal() async {
    final kind = _localModel;
    if (mounted) setState(() => _localReady = null);
    bool ready;
    try {
      ready = await OnDeviceAi.isInstalled(kind);
    } catch (_) {
      ready = false;
    }
    if (mounted && kind == _localModel) setState(() => _localReady = ready);
    return ready;
  }

  Future<void> _chooseMethod(String method) async {
    await widget.settings.setSummaryMethod(method);
    setState(() => _method = method);
  }

  Future<void> _chooseLocalModel(LocalModel kind) async {
    await widget.settings.setLocalModel(kind.id);
    setState(() => _localModel = kind);
    await _checkLocal();
  }

  /// 文字起こしの日本語訳（無ければ null）と、どちらを表示するか。
  String? _translation;
  bool _showTranslation = true;
  bool _translating = false;
  String? _translateProgress;
  String? _translateError;

  bool get _isForeign => MeetingLanguage.isForeign(_lec.language);

  /// 訳が今の文字起こしと行の並びが合っているときだけ使う。
  String? get _validTranslation {
    final t = _translation;
    final raw = _transcript ?? '';
    if (t == null || raw.isEmpty) return null;
    return t.split('\n').length == raw.split('\n').length ? t : null;
  }

  /// 話者の名前を置き換えた文字起こし。
  String get _namedTranscript => SpeakerNames.apply(_transcript ?? '', _names);

  /// 要約に渡す文字起こし。録音があれば行の頭に時刻を付け、要約から再生できるようにする。
  String get _summaryInput => _hasAudio
      ? SummaryTimes.addTimes(_namedTranscript, _lineStarts)
      : _namedTranscript;

  @override
  void initState() {
    super.initState();
    _load();
    _checkLocal();
  }

  @override
  void dispose() {
    _summarySub?.cancel();
    _downloadCancel?.cancel();
    _localAi?.close();
    _player.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final transcript = await widget.store.readTranscript(_lec);
    final summary = await widget.store.readSummary(_lec);
    final names = await widget.store.readSpeakerNames(_lec);
    final starts = await widget.store.readLineStarts(_lec);
    final translation = await widget.store.readTranslation(_lec);
    var hasAudio = false;
    final audio = _lec.audioFile;
    if (await audio.exists() && await audio.length() > 44) {
      try {
        await _player.setFilePath(audio.path);
        hasAudio = true;
      } catch (_) {
        // 再生できない録音なら、再生ボタンを出さない。
      }
    }
    if (!mounted) return;
    setState(() {
      _transcript = transcript;
      _summary = summary;
      _names = names;
      _lineStarts = starts;
      _hasAudio = hasAudio;
      _translation = translation;
    });
    // 要約がまだ無ければ、選んである方法で、開いたときに自動で作り始める。
    if (summary == null && transcript.trim().isNotEmpty) {
      if (_method == 'auto' && widget.settings.canSummarize) {
        _summarize();
      } else if (_method == 'local' && await _checkLocal() && mounted) {
        _summarizeLocal();
      }
    }
    // 日本語以外の会議は、訳もまだ無ければ自動で日本語に訳す（日本語表示のときだけ）。
    if (L10n.isJa &&
        _isForeign &&
        translation == null &&
        transcript.trim().isNotEmpty &&
        widget.settings.canSummarize) {
      _translate();
    }
  }

  /// 文字起こしを無料の AI で日本語に訳して保存する。
  Future<void> _translate() async {
    if (_translating || (_transcript ?? '').trim().isEmpty) return;
    if (!widget.settings.canSummarize) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SettingsScreen(settings: widget.settings),
        ),
      );
      if (!mounted || !widget.settings.canSummarize) return;
    }
    setState(() {
      _translating = true;
      _translateError = null;
      _translateProgress = tr('日本語に訳しています…', 'Translating into Japanese…');
    });
    try {
      final raw = _transcript ?? '';
      final ja =
          await TranscriptTranslator(
            FreeSummarizer.fromSettings(widget.settings),
          ).translate(
            raw,
            speakerLabels: SpeakerNames.find(raw).toSet(),
            onProgress: (done, total) {
              if (mounted && total > 1) {
                setState(
                  () => _translateProgress = tr(
                    '日本語に訳しています…（$done / $total）',
                    'Translating into Japanese… ($done / $total)',
                  ),
                );
              }
            },
          );
      await widget.store.saveTranslation(_lec, ja);
      if (mounted) {
        setState(() {
          _translation = ja;
          _showTranslation = true;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _translateError = e.toString());
    } finally {
      if (mounted) setState(() => _translating = false);
    }
  }

  /// 無料の AI で要約を作り、届いた分から画面に出す。終わったら保存する。
  Future<void> _summarize() async {
    if ((_transcript ?? '').trim().isEmpty || _summarizing) return;
    if (!widget.settings.canSummarize) {
      await Navigator.of(context).push(
        MaterialPageRoute(
          builder: (_) => SettingsScreen(settings: widget.settings),
        ),
      );
      if (!mounted || !widget.settings.canSummarize) return;
    }
    _runSummary(
      FreeSummarizer.fromSettings(widget.settings).summarize(
        title: _lec.title,
        transcript: _summaryInput,
        system: _system,
        extraRules: LectureNotePrompt.termsRule(widget.settings.terms),
        date: _lec.createdAt,
        duration: _lec.duration,
      ),
    );
  }

  /// スマホの中の AI で要約する。
  void _summarizeLocal() {
    if ((_transcript ?? '').trim().isEmpty || _summarizing) return;
    if (_localAi?.kind != _localModel) {
      _localAi?.close();
      _localAi = null;
    }
    final ai = _localAi ??= OnDeviceAi(_localModel);
    _runSummary(
      LocalSummarizer(ai.generate, modelName: ai.name).summarize(
        title: _lec.title,
        transcript: _summaryInput,
        system: _system,
        date: _lec.createdAt,
        duration: _lec.duration,
      ),
      onFinished: () async {
        // メモリを多く使うので、終わったら閉じる。
        await ai.close();
        if (identical(_localAi, ai)) _localAi = null;
      },
    );
  }

  Future<void> _downloadLocalAi() async {
    final cancel = CancelToken();
    setState(() {
      _downloadCancel = cancel;
      _downloadPercent = 0;
      _downloadError = null;
    });
    try {
      await OnDeviceAi.download(
        _localModel,
        (p) => mounted ? setState(() => _downloadPercent = p) : null,
        cancel: cancel,
      );
      if (mounted) setState(() => _localReady = true);
    } catch (e) {
      if (mounted && !cancel.isCancelled) {
        setState(
          () => _downloadError = tr(
            'ダウンロードできませんでした: $e',
            'Could not download: $e',
          ),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _downloadPercent = null;
          _downloadCancel = null;
        });
      }
    }
  }

  Future<void> _removeLocalAi() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        content: Text(
          tr(
            'スマホの中の AI を消して、容量を空けますか？\n使うときはもう一度ダウンロードが必要です。',
            'Delete the on-device AI to free up space?\nYou will need to download it again to use it.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('やめる', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr('消す', 'Delete')),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _localAi?.close();
    _localAi = null;
    await OnDeviceAi.remove(_localModel);
    if (mounted) setState(() => _localReady = false);
  }

  /// 要約の流れを受け取り、画面に出して、終わったら保存する。
  void _runSummary(
    Stream<SummaryEvent> events, {
    Future<void> Function()? onFinished,
  }) {
    final previous = _summary;
    final buffer = StringBuffer();
    setState(() {
      _summarizing = true;
      _summaryError = null;
      _progress = null;
      _usedModel = null;
      _summary = '';
    });
    _summarySub = events.listen(
      (e) {
        if (!mounted) return;
        setState(() {
          switch (e) {
            case SummaryProgress(:final message):
              _progress = message;
            case SummaryModel(:final model):
              _usedModel = model;
            case SummaryText(:final text):
              buffer.write(text);
              _summary = buffer.toString();
          }
        });
      },
      onError: (Object e) {
        // 途中までの要約は不完全なので保存せず、前の要約に戻す。
        onFinished?.call();
        if (!mounted) return;
        setState(() {
          _summarizing = false;
          _summaryError = e.toString();
          _summary = previous;
        });
      },
      onDone: () async {
        await onFinished?.call();
        final text = buffer.toString().trim();
        if (text.isNotEmpty) {
          await widget.store.saveSummary(_lec, text);
        }
        if (mounted) {
          setState(() {
            _summarizing = false;
            _summary = text.isEmpty ? previous : text;
            if (text.isEmpty) {
              _summaryError = tr(
                '要約が空でした。もう一度試してください。',
                'The summary was empty. Please try again.',
              );
            }
          });
        }
      },
      cancelOnError: true,
    );
  }

  String get _promptText => LectureNotePrompt.build(
    title: _lec.title,
    transcript: _summaryInput,
    system: _system,
    date: _lec.createdAt,
    duration: _lec.duration,
  );

  /// 共有先に無い AI でも使えるよう、指示と文字起こしをまとめてコピーする。
  void _copyPrompt() {
    Clipboard.setData(ClipboardData(text: _promptText));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          tr(
            'コピーしました。AI の入力欄に貼り付けて送信してください',
            'Copied. Paste it into the AI app and send.',
          ),
        ),
      ),
    );
  }

  /// 要約の指示と文字起こしを、共有メニューから AI アプリに渡す。
  Future<void> _shareToClaudeApp() async {
    final text = _promptText;
    await SharePlus.instance.share(
      ShareParams(
        text: text,
        subject: tr('${_lec.title} の議事録', 'Minutes: ${_lec.title}'),
      ),
    );
  }

  /// Claude アプリでコピーした要約を、この会議の要約として保存する。
  Future<void> _pasteSummary() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            tr(
              'コピーされた文章がありません。AI アプリで要約をコピーしてください。',
              'Nothing has been copied. Copy the summary in the AI app first.',
            ),
          ),
        ),
      );
      return;
    }
    await widget.store.saveSummary(_lec, text);
    if (!mounted) return;
    setState(() => _summary = text);
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(tr('要約を保存しました', 'Summary saved'))));
  }

  /// 文字起こしの1行を直す。空にして保存するとその行を消す。
  Future<void> _editLine(int index) async {
    final raw = _transcript ?? '';
    final lines = raw.split('\n');
    if (index >= lines.length) return;
    final controller = TextEditingController(
      text: TranscriptEdit.body(lines[index]),
    );
    final result = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('文を直す', 'Edit sentence')),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: null,
          decoration: InputDecoration(
            helperText: tr(
              '空にして保存すると、この文を消します',
              'Save it empty to delete this sentence',
            ),
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('やめる', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text),
            child: Text(tr('保存', 'Save')),
          ),
        ],
      ),
    );
    // 閉じる動きが終わるまで入力欄が使うので、少し待ってから片付ける。
    Future.delayed(const Duration(seconds: 1), controller.dispose);
    if (result == null) return;
    final edited = TranscriptEdit.editLine(raw, _lineStarts, index, result);
    await widget.store.save(
      _lec,
      transcript: edited.transcript,
      lineStarts: edited.starts,
    );
    // 原文を直したので、古い訳は消す（もう一度訳せる）。
    await widget.store.saveTranslation(_lec, null);
    if (mounted) {
      setState(() {
        _transcript = edited.transcript;
        _lineStarts = edited.starts;
        _translation = null;
      });
    }
  }

  /// 「話者1」などに、参加者の名前を付ける。
  Future<void> _renameSpeakers() async {
    final speakers = SpeakerNames.find(_transcript ?? '');
    final controllers = {
      for (final s in speakers) s: TextEditingController(text: _names[s] ?? ''),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('話者の名前', 'Speaker names')),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final s in speakers)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: TextField(
                    controller: controllers[s],
                    decoration: InputDecoration(
                      labelText: s,
                      hintText: tr('例：田中', 'e.g. Tanaka'),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
            ],
          ),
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
    final names = {
      for (final e in controllers.entries)
        if (e.value.text.trim().isNotEmpty) e.key: e.value.text.trim(),
    };
    for (final c in controllers.values) {
      Future.delayed(const Duration(seconds: 1), c.dispose);
    }
    if (ok != true) return;
    await widget.store.saveSpeakerNames(_lec, names);
    if (mounted) setState(() => _names = names);
  }

  /// 文字起こしの行をタップしたとき、その発言の少し前から再生する。
  Future<void> _playFrom(double seconds) async {
    final ms = ((seconds - 1) * 1000).clamp(0, double.infinity).toInt();
    await _player.seek(Duration(milliseconds: ms));
    _player.play();
  }

  Future<void> _shareAudio() async {
    await SharePlus.instance.share(
      ShareParams(
        files: [XFile(_lec.audioFile.path, mimeType: 'audio/wav')],
        subject: tr('${_lec.title} の録音', 'Recording: ${_lec.title}'),
      ),
    );
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('この会議を削除しますか？', 'Delete this meeting?')),
        content: Text(
          tr(
            '文字起こし・要約・録音が消えます。元に戻せません。',
            'The transcript, summary and recording will be deleted. This cannot be undone.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(tr('やめる', 'Cancel')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(tr('削除', 'Delete')),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _player.stop();
      await _summarySub?.cancel();
      await widget.store.delete(_lec);
      if (mounted) Navigator.of(context).pop(true);
    }
  }

  /// 会議名を変える。
  Future<void> _rename() async {
    final controller = TextEditingController(text: _lec.title);
    final title = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(tr('会議名を変える', 'Rename meeting')),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(tr('やめる', 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text.trim()),
            child: Text(tr('保存', 'Save')),
          ),
        ],
      ),
    );
    // 閉じる動きが終わるまで入力欄が使うので、少し待ってから片付ける。
    Future.delayed(const Duration(seconds: 1), controller.dispose);
    if (title == null || title.isEmpty || title == _lec.title) return;
    final updated = await widget.store.rename(_lec, title);
    if (mounted) setState(() => _lec = updated);
  }

  /// 要約の文章を直接直す。
  Future<void> _editSummary() async {
    final controller = TextEditingController(text: _summary ?? '');
    final text = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (c) => Scaffold(
          appBar: AppBar(
            title: Text(tr('要約を直す', 'Edit summary')),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, controller.text.trim()),
                child: Text(tr('保存', 'Save')),
              ),
            ],
          ),
          body: Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: controller,
              autofocus: true,
              maxLines: null,
              expands: true,
              textAlignVertical: TextAlignVertical.top,
              decoration: InputDecoration(
                border: OutlineInputBorder(),
                helperText: tr(
                  '[12:34] のような時刻は、残すと再生ボタンになります',
                  'Times like [12:34] become play buttons if you keep them',
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // 閉じる動きが終わるまで入力欄が使うので、少し待ってから片付ける。
    Future.delayed(const Duration(seconds: 1), controller.dispose);
    if (text == null || text.isEmpty || text == _summary) return;
    await widget.store.saveSummary(_lec, text);
    if (mounted) setState(() => _summary = text);
  }

  /// 要約を、共有メニューから LINE やメールなどに送る。
  Future<void> _shareSummary(String summary) async {
    final l = _lec;
    final date = '${l.createdAt.year}/${l.createdAt.month}/${l.createdAt.day}';
    await SharePlus.instance.share(
      ShareParams(
        text: '${l.title}（$date）\n\n$summary',
        subject: tr('${l.title} の議事録', 'Minutes: ${l.title}'),
      ),
    );
  }

  /// 要約を議事録の形の Word ファイルにして、保存先や送り先を選ぶ。
  Future<void> _shareWord(String summary) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final l = _lec;
      final speakers = SpeakerNames.find(_transcript ?? '');
      final attendees = [for (final s in speakers) _names[s] ?? s];
      final bytes = DocxExport.build(
        title: l.title,
        date: l.createdAt,
        duration: l.duration,
        attendees: attendees,
        summary: summary,
      );
      final safe = l.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/$safe 議事録.docx');
      await file.writeAsBytes(bytes);
      await SharePlus.instance.share(
        ShareParams(
          files: [
            XFile(
              file.path,
              mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            ),
          ],
          subject: tr('${l.title} の議事録', 'Minutes: ${l.title}'),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            tr('Word ファイルを作れませんでした: $e', 'Could not create the Word file: $e'),
          ),
        ),
      );
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(tr('コピーしました', 'Copied'))));
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: GestureDetector(onTap: _rename, child: Text(_lec.title)),
          actions: [
            IconButton(
              tooltip: tr('会議名を変える', 'Rename meeting'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: _rename,
            ),
            if (_hasAudio)
              IconButton(
                tooltip: tr('録音を共有', 'Share recording'),
                icon: const Icon(Icons.ios_share),
                onPressed: _shareAudio,
              ),
            IconButton(
              tooltip: tr('削除', 'Delete'),
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            ),
          ],
          bottom: TabBar(
            tabs: [
              Tab(text: tr('要約', 'Summary')),
              Tab(text: tr('文字起こし', 'Transcript')),
            ],
          ),
        ),
        body: _transcript == null
            ? const Center(child: CircularProgressIndicator())
            : TabBarView(children: [_buildSummary(), _buildTranscript()]),
        bottomNavigationBar: _hasAudio ? _PlayerBar(player: _player) : null,
      ),
    );
  }

  Widget _buildSummary() {
    final theme = Theme.of(context);
    final summary = _summary ?? '';
    if ((_transcript ?? '').trim().isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          tr(
            '文字起こしが無いので、要約できません。',
            'There is no transcript, so it cannot be summarized.',
          ),
          style: TextStyle(color: theme.colorScheme.outline),
        ),
      );
    }
    final hasKey = widget.settings.canSummarize;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
      children: [
        if (_summarizing)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            color: theme.colorScheme.secondaryContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      _progress ?? tr('要約を書いています…', 'Writing the summary…'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (_summaryError != null)
          Card(
            margin: const EdgeInsets.only(bottom: 12),
            color: theme.colorScheme.errorContainer,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                _summaryError!,
                style: TextStyle(color: theme.colorScheme.onErrorContainer),
              ),
            ),
          ),
        if (summary.isNotEmpty) ...[
          Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: _SummaryText(
                summary: summary,
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
                onPlay: _hasAudio && !_summarizing ? _playFrom : null,
              ),
            ),
          ),
          if (!_summarizing) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                for (final (icon, label, action) in [
                  (
                    Icons.description_outlined,
                    'Word',
                    () => _shareWord(summary),
                  ),
                  (
                    Icons.send_outlined,
                    tr('送る', 'Send'),
                    () => _shareSummary(summary),
                  ),
                  (Icons.copy, tr('コピー', 'Copy'), () => _copy(summary)),
                  (Icons.edit_outlined, tr('直す', 'Edit'), _editSummary),
                ]) ...[
                  Expanded(
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: action,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(icon, size: 20),
                          const SizedBox(height: 2),
                          Text(label, overflow: TextOverflow.ellipsis),
                        ],
                      ),
                    ),
                  ),
                  if (label != tr('直す', 'Edit')) const SizedBox(width: 8),
                ],
              ],
            ),
            if ((_hasAudio && SummaryTimes.hasTimes(summary)) ||
                _usedModel != null) ...[
              const SizedBox(height: 8),
              Text(
                [
                  if (_hasAudio && SummaryTimes.hasTimes(summary))
                    tr(
                      '▶ の時刻を押すと、その場面の録音が流れます。',
                      'Tap a ▶ time to play that part of the recording.',
                    ),
                  if (_usedModel != null)
                    tr('使った AI: $_usedModel', 'AI used: $_usedModel'),
                ].join('\n'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
            const SizedBox(height: 8),
            Theme(
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                tilePadding: EdgeInsets.zero,
                leading: const Icon(Icons.refresh),
                title: Text(tr('要約を作り直す', 'Redo the summary')),
                subtitle: Text(
                  tr(
                    '種類: ${_style.label}・方法: ${_methodLabel(_method)}',
                    'Type: ${_style.label} · Method: ${_methodLabel(_method)}',
                  ),
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 8),
                  _buildMaker(theme, hasKey, redo: true),
                ],
              ),
            ),
          ],
        ] else if (!_summarizing) ...[
          Text(
            tr('要約を作る', 'Create a summary'),
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 4),
          Text(
            tr(
              '種類と方法を選んで、ボタンを押してください。',
              'Choose a type and method, then press the button.',
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          _buildMaker(theme, hasKey, redo: false),
        ],
      ],
    );
  }

  static String _methodLabel(String? method) => switch (method) {
    'app' => tr('AI アプリ', 'AI app'),
    'local' => tr('スマホの中', 'On device'),
    _ => tr('自動', 'Automatic'),
  };

  /// 要約の種類・方法を選び、要約を始める部分。
  Widget _buildMaker(ThemeData theme, bool hasKey, {required bool redo}) {
    final method = _method;
    final gap = const SizedBox(height: 12);
    final styleField = DropdownButtonFormField<String>(
      initialValue: _style.id,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: tr('要約の種類', 'Summary type'),
        border: OutlineInputBorder(),
      ),
      items: [
        for (final st in SummaryStyle.all)
          DropdownMenuItem(value: st.id, child: Text(st.label)),
      ],
      onChanged: (id) {
        if (id != null) _chooseStyle(SummaryStyle.byId(id));
      },
    );
    if (method == null) {
      // はじめての人には、3つの方法の違いを見せて選んでもらう。
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          styleField,
          gap,
          Text(
            tr('要約の方法', 'Summary method'),
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 8),
          for (final (id, icon, title, sub) in [
            (
              'auto',
              Icons.auto_awesome,
              tr('自動で要約（おすすめ）', 'Automatic summary (recommended)'),
              tr('ボタン1つ。質が高い', 'One tap. High quality'),
            ),
            (
              'app',
              Icons.share,
              tr('AI アプリで要約', 'Summarize in an AI app'),
              tr('Claude・ChatGPT などに渡す', 'Hand off to Claude, ChatGPT, etc.'),
            ),
            (
              'local',
              Icons.phone_android,
              tr('スマホの中の AI で要約', 'Summarize with on-device AI'),
              tr(
                'ネット不要。内容が外に出ない',
                'No internet needed. Content stays on the phone',
              ),
            ),
          ])
            if (id != 'local' || OnDeviceAi.supported)
              Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  leading: Icon(icon, color: theme.colorScheme.primary),
                  title: Text(title),
                  subtitle: Text(sub),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _chooseMethod(id),
                ),
              ),
          Text(
            tr(
              '選んだ方法は次の会議でも使います。あとから切り替えられます。',
              'The chosen method is used for future meetings too. You can change it later.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ],
      );
    }
    final big = FilledButton.styleFrom(minimumSize: const Size.fromHeight(52));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        styleField,
        gap,
        DropdownButtonFormField<String>(
          initialValue: method,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: tr('要約の方法', 'Summary method'),
            border: OutlineInputBorder(),
          ),
          items: [
            DropdownMenuItem(
              value: 'auto',
              child: Text(tr('自動で要約（おすすめ）', 'Automatic summary (recommended)')),
            ),
            DropdownMenuItem(
              value: 'app',
              child: Text(tr('AI アプリで要約', 'Summarize in an AI app')),
            ),
            if (OnDeviceAi.supported)
              DropdownMenuItem(
                value: 'local',
                child: Text(tr('スマホの中の AI で要約', 'Summarize with on-device AI')),
              ),
          ],
          onChanged: (v) {
            if (v != null) _chooseMethod(v);
          },
        ),
        gap,
        if (method == 'auto') ...[
          FilledButton.icon(
            style: big,
            onPressed: _summarize,
            icon: const Icon(Icons.auto_awesome),
            label: Text(
              redo ? tr('要約し直す', 'Summarize again') : tr('要約する', 'Summarize'),
            ),
          ),
          if (!hasKey)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                tr(
                  '先に設定（最初の画面の右上の歯車）で、サーバーかキーを入れてください。',
                  'First enter a server or keys in Settings (gear icon at the top right of the first screen).',
                ),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
        ],
        if (method == 'app') ...[
          FilledButton.icon(
            style: big,
            onPressed: _shareToClaudeApp,
            icon: const Icon(Icons.share),
            label: Text(tr('AI アプリに送る', 'Send to an AI app')),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _pasteSummary,
            icon: const Icon(Icons.content_paste),
            label: Text(
              tr('コピーした要約を貼り付けて保存', 'Paste the copied summary and save'),
            ),
          ),
          TextButton.icon(
            onPressed: _copyPrompt,
            icon: const Icon(Icons.copy_all),
            label: Text(
              tr(
                '送り先に無いときは：指示と文字起こしをコピー',
                'If the app is not listed: copy the instructions and transcript',
              ),
            ),
          ),
        ],
        if (method == 'local') ...[
          SegmentedButton<LocalModel>(
            showSelectedIcon: false,
            segments: [
              for (final m in LocalModel.values)
                ButtonSegment(value: m, label: Text(m.label)),
            ],
            selected: {_localModel},
            onSelectionChanged: _downloadPercent != null
                ? null
                : (v) => _chooseLocalModel(v.first),
          ),
          const SizedBox(height: 4),
          Text(
            _localModel == LocalModel.precise
                ? tr(
                    '高精度：漢字がより正確。時間は標準の約2倍。',
                    'High accuracy: more accurate kanji. Takes about twice as long as Standard.',
                  )
                : tr(
                    '標準：速くて軽い。漢字の間違いが気になるときは高精度に。',
                    'Standard: fast and light. Switch to High accuracy if kanji mistakes bother you.',
                  ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
          gap,
          if (_downloadPercent != null) ...[
            LinearProgressIndicator(value: _downloadPercent! / 100),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr(
                      'ダウンロード中… $_downloadPercent%',
                      'Downloading… $_downloadPercent%',
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => _downloadCancel?.cancel(),
                  child: Text(tr('やめる', 'Cancel')),
                ),
              ],
            ),
          ] else if (_localReady == true) ...[
            FilledButton.icon(
              style: big,
              onPressed: _summarizeLocal,
              icon: const Icon(Icons.phone_android),
              label: Text(
                redo
                    ? tr('スマホの中で要約し直す', 'Summarize again on device')
                    : tr('スマホの中で要約する', 'Summarize on device'),
              ),
            ),
            TextButton(
              onPressed: _removeLocalAi,
              child: Text(tr('AI を消して容量を空ける', 'Delete the AI to free space')),
            ),
          ] else if (_localReady == false)
            FilledButton.tonalIcon(
              style: big,
              onPressed: _downloadLocalAi,
              icon: const Icon(Icons.download),
              label: Text(
                tr(
                  'AI をダウンロード（約${_localModel.sizeGb.toStringAsFixed(1)}GB・Wi-Fi で）',
                  'Download the AI (about ${_localModel.sizeGb.toStringAsFixed(1)} GB, use Wi-Fi)',
                ),
              ),
            ),
          if (_downloadError != null)
            Text(
              _downloadError!,
              style: TextStyle(color: theme.colorScheme.error),
            ),
        ],
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => _showMethodHelp(method),
            icon: const Icon(Icons.help_outline),
            label: Text(
              tr('この方法の説明と使い方', 'About this method and how to use it'),
            ),
          ),
        ),
      ],
    );
  }

  /// 方法ごとの詳しい説明と使い方を、下から出す画面で見せる。
  void _showMethodHelp(String method) {
    final card = switch (method) {
      'app' => _appHelp,
      'local' => _localHelp,
      _ => _autoHelp,
    };
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.75,
        maxChildSize: 0.95,
        builder: (c, controller) => ListView(
          controller: controller,
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 32),
          children: [card],
        ),
      ),
    );
  }

  Widget get _autoHelp => _SummaryMethodCard(
    icon: Icons.auto_awesome,
    title: tr('自動で要約（おすすめ）', 'Automatic summary (recommended)'),
    description: tr(
      'このアプリの中で、ネットの無料 AI が議事録を書きます。'
          'ボタン1つで終わり、録音後に会議を開くと自動で始まります。'
          '日本語が得意な AI を自動で選び、長い会議は分けて読むので内容が抜けにくくなっています。\n'
          '向いている場面：ふだんの会議。\n'
          '注意：混んでいると失敗することがあります。'
          '送った内容がサービス改善に使われることがあるので、社外秘の会議には「スマホの中の AI」がおすすめです。',
      'A free online AI writes the minutes inside this app. It takes one tap and starts automatically when you open a meeting after recording. It picks an AI that is good at Japanese and reads long meetings in parts so nothing is missed.\nBest for: everyday meetings.\nNote: it may fail when the service is busy. What you send may be used to improve the service, so for confidential meetings the on-device AI is recommended.',
    ),
    howTo: [
      Text(
        tr(
          '1. 設定で招待コード（または自分のキー）を入れておく\n'
              '2. 録音を終えると会議の画面が開き、自動で要約が始まります\n'
              '3. 作り直したいときは「要約を作り直す」から押します\n'
              '4. 失敗したときは、少し待ってからもう一度押すか、ほかの方法を使います',
          '1. Enter an invite code (or your own keys) in Settings\n2. When you finish recording, the meeting opens and the summary starts automatically\n3. To redo it, use "Redo the summary"\n4. If it fails, wait a little and try again, or use another method',
        ),
      ),
      SizedBox(height: 12),
      Text(tr('【自分のキーを使う人：キーの作り方】', '[Using your own key: how to create one]')),
      Text(
        tr(
          '1. openrouter.ai を開き、右上の「Sign up」から Google アカウントで無料登録する\n'
              '2.「Create API key」を押す',
          '1. Open openrouter.ai and sign up for free with a Google account via "Sign up" at the top right\n2. Press "Create API key"',
        ),
      ),
      _HelpImage('assets/help/openrouter_1.png'),
      Text(
        tr(
          '3. Name は好きな名前、Expiration は「No expiration」、Credit limit は「No limit」にして「Create」',
          '3. Enter any Name, set Expiration to "No expiration" and Credit limit to "No limit", then press "Create"',
        ),
      ),
      _HelpImage('assets/help/openrouter_2.png'),
      Text(
        tr(
          '4.「sk-or-v1-」で始まるキーをコピーし、設定の「詳しい設定」→「OpenRouter API キー」に貼り付けて保存\n'
              '　※閉じると二度と見られないので先にコピー。忘れたら「Keys」から作り直せます',
          '4. Copy the key starting with "sk-or-v1-" and paste it into Settings > Advanced settings > OpenRouter API key, then save\n   * You cannot see it again after closing, so copy it first. If you lose it, create a new one under "Keys"',
        ),
      ),
    ],
    actions: [],
  );

  Widget get _appHelp => _SummaryMethodCard(
    icon: Icons.share,
    title: tr('AI アプリで要約', 'Summarize in an AI app'),
    description: tr(
      'スマホに入っている AI アプリ（Claude・ChatGPT・Copilot など、無料プランで大丈夫）に文字起こしを渡して、議事録を書いてもらいます。'
          'できあがった要約をコピーして、このアプリに貼り付けて保存します。\n'
          '向いている場面：自動が混んでいて失敗するとき、使い慣れた AI で書きたいとき。\n'
          '注意：アプリを行き来する手間があります。',
      'Hand the transcript to an AI app on your phone (Claude, ChatGPT, Copilot, etc.; free plans are fine) and have it write the minutes. Copy the finished summary and paste it into this app to save it.\nBest for: when automatic summaries fail because the service is busy, or when you prefer an AI you already use.\nNote: you need to switch between apps.',
    ),
    howTo: [
      Text(
        tr(
          '1.「AI アプリに送る」を押す\n'
              '2. 共有先の一覧から AI アプリを選び、送信する\n'
              '　※一覧に無いときは「指示と文字起こしをコピー」を押し、AI の入力欄に貼り付けて送信\n'
              '3. AI が書き終えたら、その文章を長押しして「コピー」\n'
              '4. このアプリに戻り、「コピーした要約を貼り付けて保存」を押す',
          '1. Press "Send to an AI app"\n2. Choose an AI app from the share list and send\n   * If it is not listed, press "copy the instructions and transcript" and paste into the AI app\n3. When the AI is done, long-press its text and choose Copy\n4. Come back to this app and press "Paste the copied summary and save"',
        ),
      ),
    ],
    actions: [],
  );

  Widget get _localHelp => _SummaryMethodCard(
    icon: Icons.phone_android,
    title: tr('スマホの中の AI で要約', 'Summarize with on-device AI'),
    description: tr(
      'インターネットを使わず、スマホの中で AI（Google が無料で公開している小型の AI「Gemma 4」）が議事録を書きます。'
          'キーも回数の制限もなく、会議の内容がスマホの外に出ません。\n'
          '向いている場面：社外秘の会議、電波が無い場所。\n'
          '注意：はじめに1回だけ AI のダウンロードが必要です（Wi-Fi で。標準は約${LocalModel.standard.sizeGb.toStringAsFixed(1)}GB、高精度は約${LocalModel.precise.sizeGb.toStringAsFixed(1)}GB）。'
          '自動より質は落ち、時間もかかります（1時間の会議で10〜20分ほど）。要約中はこの画面を開いたままにしてください。',
      'An AI runs on your phone without the internet (Gemma 4, a small AI published for free by Google) and writes the minutes. No keys or usage limits, and the meeting content never leaves your phone.\nBest for: confidential meetings, places with no signal.\nNote: the AI must be downloaded once first (on Wi-Fi; Standard is about ${LocalModel.standard.sizeGb.toStringAsFixed(1)} GB, High accuracy about ${LocalModel.precise.sizeGb.toStringAsFixed(1)} GB). Quality is lower than Automatic and it takes longer (10 to 20 minutes for a one-hour meeting). Keep this screen open while it summarizes.',
    ),
    howTo: [
      Text(
        tr(
          '1.「AI をダウンロード」を押す（Wi-Fi で。数分〜数十分）\n'
              '2. 終わったら「スマホの中で要約する」を押す\n'
              '3. 書き終わるまで、この画面を開いたままにする',
          '1. Press "Download the AI" (on Wi-Fi; a few minutes to tens of minutes)\n2. When it finishes, press "Summarize on device"\n3. Keep this screen open until it is done',
        ),
      ),
    ],
    actions: const [],
  );

  Widget _buildTranscript() {
    final theme = Theme.of(context);
    final translation = _validTranslation;
    final showJa = translation != null && _showTranslation;
    final text = showJa
        ? SpeakerNames.apply(translation, _names)
        : _namedTranscript;
    final hasSpeakers = SpeakerNames.find(_transcript ?? '').isNotEmpty;
    final lines = text.isEmpty ? <String>[] : text.split('\n');
    // 時刻の記録が行と合っていれば、行をタップして再生できる。
    final starts = _lineStarts?.length == lines.length ? _lineStarts : null;
    final canJump = _hasAudio && starts != null;
    return StreamBuilder<Duration>(
      stream: _player.positionStream,
      builder: (context, snap) {
        final position = (snap.data ?? Duration.zero).inMilliseconds / 1000;
        var current = -1;
        if (canJump && _player.playing) {
          for (var i = 0; i < lines.length; i++) {
            final s = starts[i];
            if (s != null && s <= position + 0.5) current = i;
          }
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    text.isEmpty
                        ? tr('文字起こしはありません。', 'No transcript.')
                        : tr('${text.length}文字', '${text.length} characters'),
                    style: TextStyle(color: theme.colorScheme.outline),
                  ),
                ),
                if (text.isNotEmpty)
                  TextButton.icon(
                    icon: const Icon(Icons.copy),
                    label: Text(tr('全文コピー', 'Copy all')),
                    onPressed: () => _copy(text),
                  ),
              ],
            ),
            if (_isForeign || translation != null) ...[
              Text(
                tr(
                  '話した言語：${MeetingLanguage.labelOf(_lec.language)}',
                  'Spoken language: ${MeetingLanguage.labelOf(_lec.language)}',
                ),
                style: TextStyle(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 8),
              if (translation != null)
                SegmentedButton<bool>(
                  segments: [
                    ButtonSegment(
                      value: true,
                      label: Text(tr('日本語訳', 'Japanese')),
                    ),
                    ButtonSegment(
                      value: false,
                      label: Text(tr('原文', 'Original')),
                    ),
                  ],
                  selected: {_showTranslation},
                  onSelectionChanged: (v) =>
                      setState(() => _showTranslation = v.first),
                ),
              if (_translating)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Expanded(child: Text(_translateProgress ?? '')),
                    ],
                  ),
                )
              else if (text.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    icon: const Icon(Icons.translate),
                    label: Text(
                      translation == null
                          ? tr(
                              '日本語に訳す（無料の AI）',
                              'Translate into Japanese (free AI)',
                            )
                          : tr('訳し直す', 'Translate again'),
                    ),
                    onPressed: _translate,
                  ),
                ),
              if (_translateError != null)
                Text(
                  _translateError!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
            ],
            if (hasSpeakers)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  icon: const Icon(Icons.badge_outlined),
                  label: Text(tr('話者の名前を変える', 'Rename speakers')),
                  onPressed: _renameSpeakers,
                ),
              ),
            if (lines.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  showJa
                      ? (canJump
                            ? tr(
                                '文をタップすると、その発言から再生します。文を直すときは「原文」に切り替えてください。',
                                'Tap a sentence to play from there. To edit sentences, switch to "Original".',
                              )
                            : tr(
                                '文を直すときは「原文」に切り替えてください。',
                                'To edit sentences, switch to "Original".',
                              ))
                      : canJump
                      ? tr(
                          '文をタップするとその発言から再生、長押しすると文を直せます。',
                          'Tap a sentence to play from there; long-press to edit it.',
                        )
                      : tr(
                          '文をタップすると、聞き間違いを直せます。',
                          'Tap a sentence to fix recognition mistakes.',
                        ),
                  style: TextStyle(color: theme.colorScheme.outline),
                ),
              ),
            const SizedBox(height: 8),
            for (var i = 0; i < lines.length; i++)
              _TranscriptLine(
                text: lines[i],
                start: starts?[i],
                playing: i == current,
                onTap: canJump && starts[i] != null
                    ? () => _playFrom(starts[i]!)
                    : showJa
                    ? null
                    : () => _editLine(i),
                onLongPress: showJa ? null : () => _editLine(i),
              ),
          ],
        );
      },
    );
  }
}

/// 文字起こしの1行。左に話し始めた時刻を出し、タップでそこから再生する。
class _TranscriptLine extends StatelessWidget {
  final String text;
  final double? start;
  final bool playing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  const _TranscriptLine({
    required this.text,
    required this.start,
    required this.playing,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: playing ? theme.colorScheme.primaryContainer : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        onLongPress: onLongPress,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (start != null)
                SizedBox(
                  width: 56,
                  child: Text(
                    start == null
                        ? ''
                        : formatTime(
                            Duration(milliseconds: (start! * 1000).round()),
                          ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              Expanded(child: Text(text, style: theme.textTheme.bodyLarge)),
            ],
          ),
        ),
      ),
    );
  }
}

/// 録音の再生・一時停止と、再生位置のつまみ。
class _PlayerBar extends StatelessWidget {
  final AudioPlayer player;
  const _PlayerBar({required this.player});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      child: SafeArea(
        top: false,
        // 高さを決めないと、つまみ（Slider）が画面いっぱいに広がってしまう。
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: StreamBuilder<Duration>(
            stream: player.positionStream,
            builder: (context, snap) {
              final total = player.duration ?? Duration.zero;
              var pos = snap.data ?? Duration.zero;
              if (pos > total) pos = total;
              return Row(
                children: [
                  StreamBuilder<PlayerState>(
                    stream: player.playerStateStream,
                    builder: (context, s) {
                      final playing = s.data?.playing ?? false;
                      final done =
                          s.data?.processingState == ProcessingState.completed;
                      return IconButton(
                        tooltip: playing && !done
                            ? tr('一時停止', 'Pause')
                            : tr('再生', 'Play'),
                        icon: Icon(
                          playing && !done ? Icons.pause : Icons.play_arrow,
                        ),
                        onPressed: () async {
                          if (playing && !done) {
                            await player.pause();
                          } else {
                            if (done) await player.seek(Duration.zero);
                            player.play();
                          }
                        },
                      );
                    },
                  ),
                  Text(
                    formatTime(pos),
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      value: pos.inMilliseconds.toDouble(),
                      max: total.inMilliseconds.toDouble().clamp(
                        1,
                        double.infinity,
                      ),
                      onChanged: (v) =>
                          player.seek(Duration(milliseconds: v.round())),
                    ),
                  ),
                  Text(
                    formatTime(total),
                    style: const TextStyle(
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 時間を「12:34」や「1:02:03」の形にする。
String formatTime(Duration d) {
  String two(int n) => n.toString().padLeft(2, '0');
  final m = d.inMinutes % 60;
  final sec = two(d.inSeconds % 60);
  return d.inHours > 0 ? '${d.inHours}:${two(m)}:$sec' : '$m:$sec';
}

/// 要約の作り方1つ分の説明カード。説明・使い方（開閉できる）・ボタンを並べる。
/// 要約を表示する。[12:34] の時刻は、押すとその場面から再生するボタンにする。
class _SummaryText extends StatelessWidget {
  final String summary;
  final TextStyle? style;
  final void Function(double seconds)? onPlay;
  const _SummaryText({required this.summary, this.style, this.onPlay});

  @override
  Widget build(BuildContext context) {
    final parts = SummaryTimes.split(summary);
    final scheme = Theme.of(context).colorScheme;
    if (onPlay == null || parts.every((p) => p.seconds == null)) {
      return SelectableText(summary, style: style);
    }
    return Text.rich(
      TextSpan(
        style: style,
        children: [
          for (final p in parts)
            if (p.seconds == null)
              TextSpan(text: p.text)
            else
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Material(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => onPlay!(p.seconds!),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.play_arrow,
                              size: 16,
                              color: scheme.onPrimaryContainer,
                            ),
                            Text(
                              p.text,
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onPrimaryContainer,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
        ],
      ),
    );
  }
}

class _SummaryMethodCard extends StatelessWidget {
  final IconData icon;
  final String title;
  final String description;
  final List<Widget> howTo;
  final List<Widget> actions;
  const _SummaryMethodCard({
    required this.icon,
    required this.title,
    required this.description,
    required this.howTo,
    required this.actions,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, color: theme.colorScheme.primary),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: theme.textTheme.titleSmall)),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              description,
              style: theme.textTheme.bodyMedium?.copyWith(height: 1.5),
            ),
            Theme(
              // 開閉部分の上下の線を消して、カードになじませる。
              data: theme.copyWith(dividerColor: Colors.transparent),
              child: ExpansionTile(
                initiallyExpanded: actions.isEmpty,
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                leading: const Icon(Icons.help_outline),
                title: Text(tr('使い方', 'How to use')),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  DefaultTextStyle.merge(
                    style: const TextStyle(height: 1.6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: howTo,
                    ),
                  ),
                ],
              ),
            ),
            for (final a in actions) ...[
              Align(alignment: Alignment.centerLeft, child: a),
              const SizedBox(height: 8),
            ],
          ],
        ),
      ),
    );
  }
}

/// 使い方の説明用の画像。タップすると大きく表示し、指で拡大できる。
class _HelpImage extends StatelessWidget {
  final String asset;
  const _HelpImage(this.asset);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: GestureDetector(
        onTap: () => showDialog<void>(
          context: context,
          builder: (c) => Dialog(
            insetPadding: const EdgeInsets.all(8),
            child: Stack(
              children: [
                InteractiveViewer(maxScale: 5, child: Image.asset(asset)),
                Positioned(
                  right: 0,
                  top: 0,
                  child: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.pop(c),
                  ),
                ),
              ],
            ),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border.all(color: Theme.of(context).dividerColor),
              ),
              child: Image.asset(asset),
            ),
            Text(
              tr('タップすると大きく表示します', 'Tap to enlarge'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
