import 'dart:io';

import 'package:flutter/material.dart';

import '../services/server_client.dart';
import '../services/settings.dart';
import 'background_help.dart';
import '../services/l10n.dart';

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
      result = tr(
        'つながりました。キーなしで文字起こしと要約が使えます。',
        'Connected. You can use transcription and summaries without keys.',
      );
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
      appBar: AppBar(title: Text(tr('設定', 'Settings'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          section(
            Icons.cloud_outlined,
            tr('サーバーにつなぐ', 'Connect to the server'),
            tr(
              '招待コードを入れると、文字起こしと要約が使えます。アドレスは最初から入っているので、そのままで大丈夫です。',
              'Enter an invite code to use transcription and summaries. The address is already filled in, so you can leave it as is.',
            ),
          ),
          TextField(
            controller: _server,
            keyboardType: TextInputType.url,
            decoration: InputDecoration(
              labelText: tr('サーバーのアドレス', 'Server address'),
              hintText: 'https://gijiroku-server.○○.workers.dev',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _invite,
            decoration: InputDecoration(
              labelText: tr('招待コード', 'Invite code'),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              OutlinedButton(
                onPressed: _checking ? null : _check,
                child: Text(
                  _checking
                      ? tr('確かめています…', 'Checking…')
                      : tr('つながるか確かめる', 'Test the connection'),
                ),
              ),
              const SizedBox(width: 12),
              if (_checkResult != null) Expanded(child: Text(_checkResult!)),
            ],
          ),
          const Divider(height: 40),
          section(
            Icons.menu_book_outlined,
            tr('よく出る言葉', 'Common words'),
            tr(
              '人名・社名・専門用語を1行に1つ。聞き取りやすくなり、要約でも正しい書き方に直します。',
              'One name, company or technical term per line. They are recognized better and spelled correctly in summaries.',
            ),
          ),
          TextField(
            controller: _terms,
            minLines: 3,
            maxLines: 8,
            decoration: InputDecoration(
              hintText: tr(
                '例:\n山田太郎\n株式会社サンプル\n見積書',
                'Example:\nJohn Smith\nSample Inc.\nQuotation',
              ),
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
              title: Text(
                tr(
                  '画面を消すと録音が止まるとき',
                  'If recording stops when the screen is off',
                ),
              ),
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
              title: Text(tr('詳しい設定', 'Advanced settings')),
              subtitle: Text(
                tr(
                  'サーバーを使わず、自分のキーで使う人向け',
                  'For using your own keys instead of the server',
                ),
              ),
              expandedCrossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(
                    '文字起こしは Deepgram（deepgram.com）、要約は OpenRouter（openrouter.ai）の無料の AI を使います。'
                        'それぞれ無料登録して作ったキーを貼り付けてください。'
                        '無料の AI は、送った内容がサービス改善に使われることがあります。',
                    'Transcription uses Deepgram (deepgram.com) and summaries use free AI on OpenRouter (openrouter.ai). Sign up for free on each and paste the keys you create. Free AI may use what you send to improve its service.',
                  ),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _key,
                  obscureText: _hidden,
                  decoration: InputDecoration(
                    labelText: tr(
                      'Deepgram API キー（文字起こし用）',
                      'Deepgram API key (transcription)',
                    ),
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
                    labelText: tr(
                      'OpenRouter API キー（要約用）',
                      'OpenRouter API key (summaries)',
                    ),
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
                  decoration: InputDecoration(
                    labelText: tr(
                      '認識モデル（通常は変更不要）',
                      'Recognition model (usually no need to change)',
                    ),
                    helperText: tr(
                      '日本語がうまく認識されないときは nova-2 を試してください',
                      'If Japanese is not recognized well, try nova-2',
                    ),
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
            child: Text(tr('保存', 'Save')),
          ),
        ),
      ),
    );
  }
}
