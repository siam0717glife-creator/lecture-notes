import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:record/record.dart';

import '../services/background_recording.dart';
import 'background_help.dart';
import '../services/deepgram_transcriber.dart';
import '../services/lecture_store.dart';
import '../services/server_client.dart';
import '../services/settings.dart';
import '../services/transcript_buffer.dart';
import '../services/wav_writer.dart';
import '../services/l10n.dart';

/// 録音しながら、文字起こしをリアルタイムで表示する画面。
class RecordingScreen extends StatefulWidget {
  final LectureStore store;
  final AppSettings settings;
  final String title;
  final String language;

  const RecordingScreen({
    super.key,
    required this.store,
    required this.settings,
    required this.title,
    this.language = 'ja',
  });

  @override
  State<RecordingScreen> createState() => _RecordingScreenState();
}

class _RecordingScreenState extends State<RecordingScreen>
    with WidgetsBindingObserver {
  final _recorder = AudioRecorder();
  final _buffer = TranscriptBuffer();
  final _scroll = ScrollController();
  final _stopwatch = Stopwatch();

  DeepgramTranscriber? _transcriber;
  WavWriter? _wav;
  Lecture? _lecture;
  StreamSubscription<Uint8List>? _audioSub;
  StreamSubscription<TranscriptEvent>? _eventSub;
  StreamSubscription<bool>? _connectionSub;
  Timer? _ticker;
  Future<void> _writeChain = Future.value();

  /// 保存を1つずつ順に行う（同時に書くと、古い内容が後から上書きすることがある）。
  Future<void> _saveChain = Future.value();

  bool _starting = true;

  /// 一時停止中は、マイクの音を文字起こしにも録音ファイルにも入れない。
  bool _paused = false;
  Timer? _keepAlive;
  bool _stopping = false;
  bool _offline = false;
  String? _error;
  String? _backgroundWarning;

  /// 受け取った音声の合計（バイト）。経過時間と比べて、止まっていないか確かめる。
  int _audioBytes = 0;

  /// 録音が止まっていた合計の秒数（画面を消している間など）。
  int _lostSeconds = 0;
  double? _baseGap;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  Future<void> _start() async {
    try {
      if (!await _recorder.hasPermission()) {
        throw tr(
          'マイクの使用が許可されていません。スマホの設定でこのアプリのマイクを許可してください。',
          'Microphone access is not allowed. Allow the microphone for this app in your phone settings.',
        );
      }
      final lecture = await widget.store.create(
        title: widget.title,
        language: widget.language,
      );
      _lecture = lecture;

      final wav = WavWriter(
        lecture.audioFile,
        sampleRate: DeepgramTranscriber.sampleRate,
      );
      await wav.open();
      _wav = wav;

      final s = widget.settings;
      final transcriber = DeepgramTranscriber(
        apiKey: s.deepgramApiKey,
        fetchToken: s.useServer
            ? () => ServerClient(s.serverUrl, s.inviteCode).deepgramToken()
            : null,
        model: widget.settings.model,
        language: widget.language,
        keyterms: s.terms,
      );
      _eventSub = transcriber.events.listen(_onTranscript, onError: _onError);
      _connectionSub = transcriber.connection.listen(_onConnection);
      await transcriber.connect();
      _transcriber = transcriber;

      final audio = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: DeepgramTranscriber.sampleRate,
          numChannels: 1,
          noiseSuppress: true,
        ),
      );
      _audioSub = audio.listen((chunk) {
        if (_paused) return;
        _audioBytes += chunk.length;
        transcriber.sendAudio(chunk);
        _writeChain = _writeChain.then((_) => wav.add(chunk));
      });

      try {
        await BackgroundRecording.start(widget.title);
      } catch (_) {
        // 録音自体は続けられるので、注意だけ出す。
        _backgroundWarning = tr(
          '画面を消すと録音が止まることがあります。録音中は画面をつけたままにしてください。',
          'Recording may stop when the screen is off. Keep the screen on while recording.',
        );
      }
      _stopwatch.start();
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        // 画面がついている間に、録音開始時のわずかなずれを基準として覚える。
        _baseGap ??=
            _stopwatch.elapsedMilliseconds / 1000 -
            _audioBytes / (DeepgramTranscriber.sampleRate * 2);
        _checkAudioGap();
        setState(() {});
      });
      setState(() => _starting = false);
    } catch (e) {
      _onError(e);
    }
  }

  void _onTranscript(TranscriptEvent event) {
    setState(
      () => _buffer.add(
        event.text,
        isFinal: event.isFinal,
        speaker: event.speaker,
        start: event.start,
      ),
    );
    if (event.isFinal && _lecture != null) {
      // 途中で落ちても消えないよう、文が確定するたびに保存する。
      final lecture = _lecture!;
      final transcript = _buffer.finalText;
      final duration = _stopwatch.elapsed;
      final starts = List<double?>.of(_buffer.starts);
      _saveChain = _saveChain
          .then(
            (_) => widget.store.save(
              lecture,
              transcript: transcript,
              duration: duration,
              lineStarts: starts,
            ),
          )
          .catchError((_) => lecture);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(
          _scroll.position.maxScrollExtent,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _checkAudioGap();
  }

  /// 経過時間に対して音声が足りなければ、その間は録音が止まっていた。
  void _checkAudioGap() {
    if (!_stopwatch.isRunning || _stopping || _paused) return;
    final audioSeconds = _audioBytes / (DeepgramTranscriber.sampleRate * 2);
    final gap = _stopwatch.elapsedMilliseconds / 1000 - audioSeconds;
    _baseGap ??= gap;
    final lost = (gap - _baseGap!).round();
    if (lost >= 5 && lost > _lostSeconds && mounted) {
      setState(() => _lostSeconds = lost);
    }
  }

  /// 休憩などで録音を止める・続ける。止めている間の時間は録音の長さに入れない。
  void _togglePause() {
    final transcriber = _transcriber;
    if (transcriber == null || _stopping) return;
    setState(() {
      _paused = !_paused;
      if (_paused) {
        _stopwatch.stop();
        transcriber.finalize();
        _keepAlive = Timer.periodic(
          const Duration(seconds: 5),
          (_) => transcriber.keepAlive(),
        );
      } else {
        _keepAlive?.cancel();
        _keepAlive = null;
        _stopwatch.start();
      }
    });
  }

  void _onConnection(bool connected) {
    if (!mounted) return;
    setState(() {
      // 切れる直前の認識中の文は、もう確定しないので残しておく。
      if (!connected) _buffer.flushInterim();
      _offline = !connected;
    });
  }

  void _onError(Object e) {
    if (!mounted) return;
    setState(() {
      _starting = false;
      _error = friendlyError(e);
    });
  }

  /// 技術的なエラーの文を、利用者にわかる言葉に直す。
  static String friendlyError(Object e) {
    final text = e.toString();
    if (text.contains('401') || text.contains('403')) {
      return tr(
        '文字起こしの鍵（キー・招待コード）が正しくないようです。設定を確認してください。',
        'The transcription key or invite code seems to be wrong. Please check Settings.',
      );
    }
    if (text.contains('402')) {
      return tr(
        '文字起こしサービスの残高が足りないようです。',
        'The transcription service balance seems to be insufficient.',
      );
    }
    if (text.contains('WebSocket') ||
        text.contains('SocketException') ||
        text.contains('Connection')) {
      return tr(
        '文字起こしのサーバーにつながりませんでした。通信を確認して、もう一度お試しください。',
        'Could not connect to the transcription server. Check your connection and try again.',
      );
    }
    return text;
  }

  Future<void> _stop() async {
    if (_stopping) return;
    setState(() => _stopping = true);
    _stopwatch.stop();
    _ticker?.cancel();
    _keepAlive?.cancel();
    await _recorder.stop();
    await _audioSub?.cancel();
    await _transcriber?.finish();
    await _eventSub?.cancel();
    await _connectionSub?.cancel();
    _buffer.flushInterim();
    await _writeChain;
    await _wav?.close();
    await _saveChain;
    Lecture? saved;
    if (_lecture != null) {
      saved = await widget.store.save(
        _lecture!,
        transcript: _buffer.finalText,
        duration: _stopwatch.elapsed,
        lineStarts: _buffer.starts,
      );
    }
    await BackgroundRecording.stop();
    // 保存した会議を返し、そのまま要約画面に進めるようにする。
    if (mounted) Navigator.of(context).pop(saved);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker?.cancel();
    _keepAlive?.cancel();
    _audioSub?.cancel();
    _eventSub?.cancel();
    _connectionSub?.cancel();
    _transcriber?.dispose();
    _recorder.dispose();
    _scroll.dispose();
    // 録音を始められずに戻ったときは、空の会議を残さない。
    final lecture = _lecture;
    if (!_recordingStarted && lecture != null) {
      widget.store.delete(lecture).catchError((_) {});
    }
    BackgroundRecording.stop();
    super.dispose();
  }

  String _formatElapsed(Duration d) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(d.inHours)}:${two(d.inMinutes % 60)}:${two(d.inSeconds % 60)}';
  }

  /// 録音が始まっていれば、エラーが出ても「録音を終える」で保存できるようにする。
  bool get _recordingStarted => _transcriber != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PopScope(
      canPop: _error != null && !_recordingStarted,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.title),
          automaticallyImplyLeading: _error != null && !_recordingStarted,
        ),
        body: Column(
          children: [
            _StatusBar(
              recording: !_starting && !_stopping && _error == null,
              paused: _paused,
              elapsed: _formatElapsed(_stopwatch.elapsed),
            ),
            if (_offline && _error == null)
              MaterialBanner(
                content: Text(
                  tr(
                    '通信が切れました。つなぎ直しています…\n録音は続いていて、つながったら続きを文字にします。',
                    'Connection lost. Reconnecting…\nRecording continues and the rest will be transcribed once connected.',
                  ),
                ),
                leading: Icon(Icons.wifi_off),
                actions: [SizedBox.shrink()],
              ),
            if (_lostSeconds > 0)
              MaterialBanner(
                content: Text(
                  tr(
                    '画面を消している間、約$_lostSeconds秒録音が止まっていました。'
                        'スマホの設定で止まらないようにできます。',
                    'Recording stopped for about $_lostSeconds seconds while the screen was off. You can prevent this in your phone settings.',
                  ),
                ),
                leading: const Icon(Icons.warning_amber),
                actions: [
                  TextButton(
                    onPressed: () => showBackgroundHelp(context),
                    child: Text(tr('設定のしかた', 'How to set it up')),
                  ),
                ],
              ),
            if (_backgroundWarning != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                child: Text(
                  _backgroundWarning!,
                  style: TextStyle(color: theme.colorScheme.error),
                ),
              ),
            if (_error != null)
              MaterialBanner(
                content: Text(_error!),
                leading: const Icon(Icons.error_outline),
                actions: [
                  TextButton(
                    onPressed: _recordingStarted
                        ? _stop
                        : () async {
                            // 空の会議を消してから戻る（一覧に残さない）。
                            final lecture = _lecture;
                            _lecture = null;
                            if (lecture != null) {
                              await widget.store
                                  .delete(lecture)
                                  .catchError((_) {});
                            }
                            if (context.mounted) Navigator.of(context).pop();
                          },
                    child: Text(
                      _recordingStarted
                          ? tr('保存して終える', 'Save and finish')
                          : tr('戻る', 'Back'),
                    ),
                  ),
                ],
              ),
            Expanded(
              child: _starting
                  ? const Center(child: CircularProgressIndicator())
                  : ListView(
                      controller: _scroll,
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 96),
                      children: [
                        for (final line in _buffer.finals)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Text(line, style: theme.textTheme.bodyLarge),
                          ),
                        if (_buffer.interim.isNotEmpty)
                          Text(
                            _buffer.interim,
                            style: theme.textTheme.bodyLarge?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        if (_buffer.finals.isEmpty && _buffer.interim.isEmpty)
                          Text(
                            tr(
                              '話し始めると、ここに文字が出ます。',
                              'Start talking and text will appear here.',
                            ),
                            style: TextStyle(color: theme.colorScheme.outline),
                          ),
                      ],
                    ),
            ),
          ],
        ),
        floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
        floatingActionButton: !_recordingStarted
            ? null
            : Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  FloatingActionButton.extended(
                    heroTag: 'pause',
                    onPressed: _stopping ? null : _togglePause,
                    backgroundColor: _paused
                        ? theme.colorScheme.primary
                        : theme.colorScheme.secondaryContainer,
                    foregroundColor: _paused
                        ? theme.colorScheme.onPrimary
                        : theme.colorScheme.onSecondaryContainer,
                    icon: Icon(_paused ? Icons.mic : Icons.pause),
                    label: Text(
                      _paused ? tr('続きを録音', 'Resume') : tr('一時停止', 'Pause'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  FloatingActionButton.extended(
                    heroTag: 'stop',
                    onPressed: _stopping ? null : _stop,
                    icon: _stopping
                        ? const SizedBox.square(
                            dimension: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.stop),
                    label: Text(
                      _stopping
                          ? tr('保存中…', 'Saving…')
                          : tr('録音を終える', 'Stop recording'),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  final bool recording;
  final bool paused;
  final String elapsed;
  const _StatusBar({
    required this.recording,
    required this.elapsed,
    this.paused = false,
  });

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final active = recording && !paused;
    return Container(
      width: double.infinity,
      color: active ? scheme.errorContainer : scheme.surfaceContainerHighest,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Icon(
            active ? Icons.fiber_manual_record : Icons.pause,
            color: active ? scheme.error : scheme.outline,
            size: 18,
          ),
          const SizedBox(width: 8),
          Text(
            active
                ? tr('録音・文字起こし中', 'Recording and transcribing')
                : paused
                ? tr('一時停止中（録音していません）', 'Paused (not recording)')
                : tr('停止中', 'Stopped'),
          ),
          const Spacer(),
          Text(
            elapsed,
            style: const TextStyle(
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
