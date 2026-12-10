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
    // 日本語以外の会議は、訳もまだ無ければ自動で日本語に訳す。
    if (_isForeign &&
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
      _translateProgress = '日本語に訳しています…';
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
                  () => _translateProgress = '日本語に訳しています…（$done / $total）',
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
        setState(() => _downloadError = 'ダウンロードできませんでした: $e');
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
        content: const Text('スマホの中の AI を消して、容量を空けますか？\n使うときはもう一度ダウンロードが必要です。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('やめる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('消す'),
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
            if (text.isEmpty) _summaryError = '要約が空でした。もう一度試してください。';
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
      const SnackBar(content: Text('コピーしました。AI の入力欄に貼り付けて送信してください')),
    );
  }

  /// 要約の指示と文字起こしを、共有メニューから AI アプリに渡す。
  Future<void> _shareToClaudeApp() async {
    final text = _promptText;
    await SharePlus.instance.share(
      ShareParams(text: text, subject: '${_lec.title} の議事録'),
    );
  }

  /// Claude アプリでコピーした要約を、この会議の要約として保存する。
  Future<void> _pasteSummary() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim() ?? '';
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('コピーされた文章がありません。AI アプリで要約をコピーしてください。')),
      );
      return;
    }
    await widget.store.saveSummary(_lec, text);
    if (!mounted) return;
    setState(() => _summary = text);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('要約を保存しました')));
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
        title: const Text('文を直す'),
        content: TextField(
          controller: controller,
          autofocus: true,
          maxLines: null,
          decoration: const InputDecoration(
            helperText: '空にして保存すると、この文を消します',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('やめる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text),
            child: const Text('保存'),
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
        title: const Text('話者の名前'),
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
                      hintText: '例：田中',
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
            child: const Text('やめる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('保存'),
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
        subject: '${_lec.title} の録音',
      ),
    );
  }

  Future<void> _delete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('この会議を削除しますか？'),
        content: const Text('文字起こし・要約・録音が消えます。元に戻せません。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('やめる'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('削除'),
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
        title: const Text('会議名を変える'),
        content: TextField(controller: controller, autofocus: true),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('やめる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, controller.text.trim()),
            child: const Text('保存'),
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
            title: const Text('要約を直す'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, controller.text.trim()),
                child: const Text('保存'),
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
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                helperText: '[12:34] のような時刻は、残すと再生ボタンになります',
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
        subject: '${l.title} の議事録',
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
          subject: '${l.title} の議事録',
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Word ファイルを作れませんでした: $e')));
    }
  }

  void _copy(String text) {
    Clipboard.setData(ClipboardData(text: text));
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('コピーしました')));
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
              tooltip: '会議名を変える',
              icon: const Icon(Icons.edit_outlined),
              onPressed: _rename,
            ),
            if (_hasAudio)
              IconButton(
                tooltip: '録音を共有',
                icon: const Icon(Icons.ios_share),
                onPressed: _shareAudio,
              ),
            IconButton(
              tooltip: '削除',
              icon: const Icon(Icons.delete_outline),
              onPressed: _delete,
            ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: '要約'),
              Tab(text: '文字起こし'),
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
          '文字起こしが無いので、要約できません。',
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
                  Expanded(child: Text(_progress ?? '要約を書いています…')),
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
                  (Icons.send_outlined, '送る', () => _shareSummary(summary)),
                  (Icons.copy, 'コピー', () => _copy(summary)),
                  (Icons.edit_outlined, '直す', _editSummary),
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
                  if (label != '直す') const SizedBox(width: 8),
                ],
              ],
            ),
            if ((_hasAudio && SummaryTimes.hasTimes(summary)) ||
                _usedModel != null) ...[
              const SizedBox(height: 8),
              Text(
                [
                  if (_hasAudio && SummaryTimes.hasTimes(summary))
                    '▶ の時刻を押すと、その場面の録音が流れます。',
                  if (_usedModel != null) '使った AI: $_usedModel',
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
                title: const Text('要約を作り直す'),
                subtitle: Text(
                  '種類: ${_style.label}・方法: ${_methodLabel(_method)}',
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
          Text('要約を作る', style: theme.textTheme.titleLarge),
          const SizedBox(height: 4),
          Text(
            '種類と方法を選んで、ボタンを押してください。',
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
    'app' => 'AI アプリ',
    'local' => 'スマホの中',
    _ => '自動',
  };

  /// 要約の種類・方法を選び、要約を始める部分。
  Widget _buildMaker(ThemeData theme, bool hasKey, {required bool redo}) {
    final method = _method;
    final gap = const SizedBox(height: 12);
    final styleField = DropdownButtonFormField<String>(
      initialValue: _style.id,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: '要約の種類',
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
          Text('要約の方法', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          for (final (id, icon, title, sub) in const [
            ('auto', Icons.auto_awesome, '自動で要約（おすすめ）', 'ボタン1つ。質が高い'),
            ('app', Icons.share, 'AI アプリで要約', 'Claude・ChatGPT などに渡す'),
            ('local', Icons.phone_android, 'スマホの中の AI で要約', 'ネット不要。内容が外に出ない'),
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
            '選んだ方法は次の会議でも使います。あとから切り替えられます。',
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
          decoration: const InputDecoration(
            labelText: '要約の方法',
            border: OutlineInputBorder(),
          ),
          items: [
            const DropdownMenuItem(value: 'auto', child: Text('自動で要約（おすすめ）')),
            const DropdownMenuItem(value: 'app', child: Text('AI アプリで要約')),
            if (OnDeviceAi.supported)
              const DropdownMenuItem(
                value: 'local',
                child: Text('スマホの中の AI で要約'),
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
            label: Text(redo ? '要約し直す' : '要約する'),
          ),
          if (!hasKey)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '先に設定（最初の画面の右上の歯車）で、サーバーかキーを入れてください。',
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
        ],
        if (method == 'app') ...[
          FilledButton.icon(
            style: big,
            onPressed: _shareToClaudeApp,
            icon: const Icon(Icons.share),
            label: const Text('AI アプリに送る'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _pasteSummary,
            icon: const Icon(Icons.content_paste),
            label: const Text('コピーした要約を貼り付けて保存'),
          ),
          TextButton.icon(
            onPressed: _copyPrompt,
            icon: const Icon(Icons.copy_all),
            label: const Text('送り先に無いときは：指示と文字起こしをコピー'),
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
                ? '高精度：漢字がより正確。時間は標準の約2倍。'
                : '標準：速くて軽い。漢字の間違いが気になるときは高精度に。',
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
                Expanded(child: Text('ダウンロード中… $_downloadPercent%')),
                TextButton(
                  onPressed: () => _downloadCancel?.cancel(),
                  child: const Text('やめる'),
                ),
              ],
            ),
          ] else if (_localReady == true) ...[
            FilledButton.icon(
              style: big,
              onPressed: _summarizeLocal,
              icon: const Icon(Icons.phone_android),
              label: Text(redo ? 'スマホの中で要約し直す' : 'スマホの中で要約する'),
            ),
            TextButton(
              onPressed: _removeLocalAi,
              child: const Text('AI を消して容量を空ける'),
            ),
          ] else if (_localReady == false)
            FilledButton.tonalIcon(
              style: big,
              onPressed: _downloadLocalAi,
              icon: const Icon(Icons.download),
              label: Text(
                'AI をダウンロード（約${_localModel.sizeGb.toStringAsFixed(1)}GB・Wi-Fi で）',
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
            label: const Text('この方法の説明と使い方'),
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

  Widget get _autoHelp => const _SummaryMethodCard(
    icon: Icons.auto_awesome,
    title: '自動で要約（おすすめ）',
    description:
        'このアプリの中で、ネットの無料 AI が議事録を書きます。'
        'ボタン1つで終わり、録音後に会議を開くと自動で始まります。'
        '日本語が得意な AI を自動で選び、長い会議は分けて読むので内容が抜けにくくなっています。\n'
        '向いている場面：ふだんの会議。\n'
        '注意：混んでいると失敗することがあります。'
        '送った内容がサービス改善に使われることがあるので、社外秘の会議には「スマホの中の AI」がおすすめです。',
    howTo: [
      Text(
        '1. 設定でサーバーのアドレスと招待コード（または自分のキー）を入れておく\n'
        '2. 録音を終えると会議の画面が開き、自動で要約が始まります\n'
        '3. 作り直したいときは「要約を作り直す」から押します\n'
        '4. 失敗したときは、少し待ってからもう一度押すか、ほかの方法を使います',
      ),
      SizedBox(height: 12),
      Text('【自分のキーを使う人：キーの作り方】'),
      Text(
        '1. openrouter.ai を開き、右上の「Sign up」から Google アカウントで無料登録する\n'
        '2.「Create API key」を押す',
      ),
      _HelpImage('assets/help/openrouter_1.png'),
      Text(
        '3. Name は好きな名前、Expiration は「No expiration」、Credit limit は「No limit」にして「Create」',
      ),
      _HelpImage('assets/help/openrouter_2.png'),
      Text(
        '4.「sk-or-v1-」で始まるキーをコピーし、設定の「詳しい設定」→「OpenRouter API キー」に貼り付けて保存\n'
        '　※閉じると二度と見られないので先にコピー。忘れたら「Keys」から作り直せます',
      ),
    ],
    actions: [],
  );

  Widget get _appHelp => const _SummaryMethodCard(
    icon: Icons.share,
    title: 'AI アプリで要約',
    description:
        'スマホに入っている AI アプリ（Claude・ChatGPT・Copilot など、無料プランで大丈夫）に文字起こしを渡して、議事録を書いてもらいます。'
        'できあがった要約をコピーして、このアプリに貼り付けて保存します。\n'
        '向いている場面：自動が混んでいて失敗するとき、使い慣れた AI で書きたいとき。\n'
        '注意：アプリを行き来する手間があります。',
    howTo: [
      Text(
        '1.「AI アプリに送る」を押す\n'
        '2. 共有先の一覧から AI アプリを選び、送信する\n'
        '　※一覧に無いときは「指示と文字起こしをコピー」を押し、AI の入力欄に貼り付けて送信\n'
        '3. AI が書き終えたら、その文章を長押しして「コピー」\n'
        '4. このアプリに戻り、「コピーした要約を貼り付けて保存」を押す',
      ),
    ],
    actions: [],
  );

  Widget get _localHelp => _SummaryMethodCard(
    icon: Icons.phone_android,
    title: 'スマホの中の AI で要約',
    description:
        'インターネットを使わず、スマホの中で AI（Google が無料で公開している小型の AI「Gemma 4」）が議事録を書きます。'
        'キーも回数の制限もなく、会議の内容がスマホの外に出ません。\n'
        '向いている場面：社外秘の会議、電波が無い場所。\n'
        '注意：はじめに1回だけ AI のダウンロードが必要です（Wi-Fi で。標準は約${LocalModel.standard.sizeGb.toStringAsFixed(1)}GB、高精度は約${LocalModel.precise.sizeGb.toStringAsFixed(1)}GB）。'
        '自動より質は落ち、時間もかかります（1時間の会議で10〜20分ほど）。要約中はこの画面を開いたままにしてください。',
    howTo: const [
      Text(
        '1.「AI をダウンロード」を押す（Wi-Fi で。数分〜数十分）\n'
        '2. 終わったら「スマホの中で要約する」を押す\n'
        '3. 書き終わるまで、この画面を開いたままにする',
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
                    text.isEmpty ? '文字起こしはありません。' : '${text.length}文字',
                    style: TextStyle(color: theme.colorScheme.outline),
                  ),
                ),
                if (text.isNotEmpty)
                  TextButton.icon(
                    icon: const Icon(Icons.copy),
                    label: const Text('全文コピー'),
                    onPressed: () => _copy(text),
                  ),
              ],
            ),
            if (_isForeign || translation != null) ...[
              Text(
                '話した言語：${MeetingLanguage.labelOf(_lec.language)}',
                style: TextStyle(color: theme.colorScheme.outline),
              ),
              const SizedBox(height: 8),
              if (translation != null)
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: true, label: Text('日本語訳')),
                    ButtonSegment(value: false, label: Text('原文')),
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
                      translation == null ? '日本語に訳す（無料の AI）' : '訳し直す',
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
                  label: const Text('話者の名前を変える'),
                  onPressed: _renameSpeakers,
                ),
              ),
            if (lines.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  showJa
                      ? (canJump
                            ? '文をタップすると、その発言から再生します。文を直すときは「原文」に切り替えてください。'
                            : '文を直すときは「原文」に切り替えてください。')
                      : canJump
                      ? '文をタップするとその発言から再生、長押しすると文を直せます。'
                      : '文をタップすると、聞き間違いを直せます。',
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
                        tooltip: playing && !done ? '一時停止' : '再生',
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
                title: const Text('使い方'),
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
              'タップすると大きく表示します',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
