import 'package:flutter/material.dart';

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
  bool _hidden = true;
  bool _orHidden = true;

  @override
  void dispose() {
    _key.dispose();
    _model.dispose();
    _orKey.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await widget.settings.setDeepgramApiKey(_key.text);
    await widget.settings.setModel(_model.text);
    await widget.settings.setOpenRouterKey(_orKey.text);
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('設定')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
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
