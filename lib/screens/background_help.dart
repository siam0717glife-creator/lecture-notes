import 'package:flutter/material.dart';

import '../services/l10n.dart';

/// 画面を消すと録音が止まるときの、スマホ側の設定方法を案内する。
///
/// OPPO などのスマホは電池を長持ちさせるため、画面が消えたアプリを止めてしまう。
/// その対象から、このアプリを外してもらう。
Future<void> showBackgroundHelp(BuildContext context) => showDialog<void>(
  context: context,
  builder: (c) => AlertDialog(
    title: Text(tr('画面を消しても録音を続けるには', 'Keep recording with the screen off')),
    content: SingleChildScrollView(
      child: Text(
        tr(
          'スマホの電池を長持ちさせる機能が、画面が消えたアプリを止めてしまうことがあります。'
              '次の設定をすると止まりにくくなります（OPPO の場合）。\n\n'
              '1. スマホの「設定」を開く\n'
              '2.「アプリ」→「アプリ管理」→「議事録」を選ぶ\n'
              '3.「バッテリー使用」を開き、「バックグラウンドアクティビティを許可」をオンにする\n'
              '4. 設定のトップに戻り「バッテリー」を開き、「省電力モード」をオフにする\n\n'
              'あわせて、録音中は最近使ったアプリの一覧からこのアプリを消さないでください。'
              '機種によって言葉が少し違うことがあります。',
          'Battery saving features may stop apps while the screen is off. These settings help prevent that (for OPPO phones).\n\n1. Open the phone Settings\n2. Go to Apps > App management > Minutes (議事録)\n3. Open Battery usage and turn on Allow background activity\n4. Back in Settings, open Battery and turn off Power saving mode\n\nAlso, do not remove this app from the recent apps list while recording. Wording may differ slightly by phone model.',
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(c),
        child: Text(tr('閉じる', 'Close')),
      ),
    ],
  ),
);
