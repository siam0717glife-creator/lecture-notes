import 'dart:io';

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
    final theme = Theme.of(context);
    Widget section(IconData icon, String title, String note) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, color: theme.colorScheme.primary),
              const SizedBox(width: 8),
              Text(title, style: theme.textTheme.titleMedium),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            note,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
    // 自分のキーを入れている人には、最初から開いておく。
    final usesOwnKeys =
        widget.settings.deepgramApiKey.isNotEmpty ||
        widget.settings.openRouterKey.isNotEmpty;
    return Scaffold(
      appBar: AppBar(title: const Text('設定')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          section(
            Icons.cloud_outlined,
            'サーバーにつなぐ',
            '招待コードを入れると、文字起こしと要約が使えます。アドレスは最初から入っているので、そのままで大丈夫です。',
          ),
          TextField(
            controller: _server,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'サーバーのアドレス',
              hintText: 'https://gijiroku-server.○○.workers.dev',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _invite,
            decoration: const InputDecoration(
              labelText: '招待コード',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton(
                onPressed: _checking ? null : _check,
                child: Text(_checking ? '確かめています…' : 'つながるか確かめる'),
              ),
              const SizedBox(width: 12),
              if (_checkResult != null) Expanded(child: Text(_checkResult!)),
            ],
          ),
          const Divider(height: 40),
          section(
            Icons.menu_book_outlined,
            'よく出る言葉',
            '人名・社名・専門用語を1行に1つ。聞き取りやすくなり、要約でも正しい書き方に直します。',
          ),
          TextField(
            controller: _terms,
            minLines: 3,
            maxLines: 8,
            decoration: const InputDecoration(
              hintText: '例:\n山田太郎\n株式会社サンプル\n見積書',
              border: OutlineInputBorder(),
            ),
          ),
          const Divider(height: 40),
          if (Platform.isAndroid)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                Icons.screen_lock_portrait_outlined,
                color: theme.colorScheme.primary,
              ),
              title: const Text('画面を消すと録音が止まるとき'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showBackgroundHelp(context),
            ),
          Theme(
            data: theme.copyWith(dividerColor: Colors.transparent),
            child: ExpansionTile(
              initiallyExpanded: usesOwnKeys,
              tilePadding: EdgeInsets.zero,
              leading: Icon(
                Icons.key_outlined,
                color: theme.colorScheme.primary,
              ),
              title: const Text('詳しい設定'),
              subtitle: const Text('サーバーを使わず、自分のキーで使う人向け'),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '文字起こしは Deepgram（deepgram.com）、要約は OpenRouter（openrouter.ai）の無料の AI を使います。'
                  'それぞれ無料登録して作ったキーを貼り付けてください。'
                  '無料の AI は、送った内容がサービス改善に使われることがあります。',
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _key,
                  obscureText: _hidden,
                  decoration: InputDecoration(
                    labelText: 'Deepgram API キー（文字起こし用）',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _hidden ? Icons.visibility : Icons.visibility_off,
                      ),
                      onPressed: () => setState(() => _hidden = !_hidden),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _orKey,
                  obscureText: _orHidden,
                  decoration: InputDecoration(
                    labelText: 'OpenRouter API キー（要約用）',
                    border: const OutlineInputBorder(),
                    suffixIcon: IconButton(
                      icon: Icon(
                        _orHidden ? Icons.visibility : Icons.visibility_off,
                      ),
                      onPressed: () => setState(() => _orHidden = !_orHidden),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _model,
                  decoration: const InputDecoration(
                    labelText: '認識モデル（通常は変更不要）',
                    helperText: '日本語がうまく認識されないときは nova-2 を試してください',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton(
            style: FilledButton.styleFrom(
              minimumSize: const Size.fromHeight(48),
            ),
            onPressed: _save,
            child: const Text('保存'),
          ),
        ),
      ),
    );
  }
}
