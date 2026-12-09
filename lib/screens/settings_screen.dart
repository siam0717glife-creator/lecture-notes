import 'package:flutter/material.dart';

import '../services/server_client.dart';
import '../services/settings.dart';
import 'background_help.dart';

/// 音声認識のAPIキーを入力する画面。
class SettingsScreen extends StatefulWidget {
  final AppSettings settings;
  const SettingsScreen({super.key, required this.settings});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late final _key = TextEditingController(text: widget.settings.deepgramApiKey);
  late final _model = TextEditingController(text: widget.settings.model);
  late final _orKey = TextEditingController(
    text: widget.settings.openRouterKey,
  );
  late final _server = TextEditingController(text: widget.settings.serverUrl);
  late final _invite = TextEditingController(text: widget.settings.inviteCode);
  late final _terms = TextEditingController(text: widget.settings.termsText);
  String? _checkResult;
  bool _checking = false;
  bool _hidden = true;
  bool _orHidden = true;

  @override
  void dispose() {
    _key.dispose();
    _model.dispose();
    _orKey.dispose();
    _server.dispose();
    _invite.dispose();
    _terms.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.settings.setDeepgramApiKey(_key.text);
    await widget.settings.setModel(_model.text);
    await widget.settings.setOpenRouterKey(_orKey.text);
    await widget.settings.setServerUrl(_server.text);
    await widget.settings.setInviteCode(_invite.text);
    await widget.settings.setTermsText(_terms.text);
    if (mounted) Navigator.of(context).pop();
  }

  /// サーバーにつながるか、招待コードが正しいかを確かめる。
  Future<void> _check() async {
    await widget.settings.setServerUrl(_server.text);
    await widget.settings.setInviteCode(_invite.text);
    setState(() {
      _checking = true;
      _checkResult = null;
    });
    String result;
    try {
      await ServerClient(
        widget.settings.serverUrl,
        widget.settings.inviteCode,
      ).check();
      result = 'つながりました。キーなしで文字起こしと要約が使えます。';
    } catch (e) {
      result = '$e';
    }
    if (mounted) {
      setState(() {
        _checking = false;
        _checkResult = result;
        _server.text = widget.settings.serverUrl;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('設定')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'サーバーにつなぐ（キー不要）',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            'サーバーのアドレスと招待コードを入れると、下のキーを入れなくても文字起こしと要約（①）が使えます。'
            '両方入っているときは、サーバーを使います。',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _server,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'サーバーのアドレス',
              hintText: 'https://gijiroku-server.○○.workers.dev',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _invite,
            decoration: const InputDecoration(
              labelText: '招待コード',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _checking ? null : _check,
              child: Text(_checking ? '確かめています…' : 'つながるか確かめる'),
            ),
          ),
          if (_checkResult != null) Text(_checkResult!),
          const Divider(height: 48),
          Text(
            'よく出る言葉（人名・社名・専門用語）',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          const Text(
            '1行に1つずつ書いてください。文字起こしで聞き取りやすくなり、'
            '要約では似た音の言葉をこの書き方に直します。',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _terms,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: '例:\n山田太郎\n株式会社サンプル\n見積書',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: FilledButton(onPressed: _save, child: const Text('保存')),
          ),
          const Divider(height: 48),
          Text('自分のキーを使う', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text(
            '文字起こしには Deepgram の音声認識を使います。'
            'deepgram.com で無料登録し、作成した API キーを貼り付けてください。',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _key,
            obscureText: _hidden,
            decoration: InputDecoration(
              labelText: 'Deepgram API キー',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_hidden ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _hidden = !_hidden),
              ),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _model,
            decoration: const InputDecoration(
              labelText: '認識モデル（通常は変更不要）',
              helperText: '日本語がうまく認識されないときは nova-2 を試してください',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 32),
          const Text(
            '要約には OpenRouter の無料の AI を使います（お金はかかりません）。'
            'openrouter.ai で無料登録し、「Keys」で作ったキーを貼り付けてください。'
            '無料の AI は、送った内容がサービス改善に使われることがあります。',
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _orKey,
            obscureText: _orHidden,
            decoration: InputDecoration(
              labelText: 'OpenRouter API キー（要約用）',
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                icon: Icon(_orHidden ? Icons.visibility : Icons.visibility_off),
                onPressed: () => setState(() => _orHidden = !_orHidden),
              ),
            ),
          ),
          const SizedBox(height: 24),
          FilledButton(onPressed: _save, child: const Text('保存')),
          const SizedBox(height: 24),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.screen_lock_portrait_outlined),
            title: const Text('画面を消すと録音が止まるとき'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showBackgroundHelp(context),
          ),
        ],
      ),
    );
  }
}
