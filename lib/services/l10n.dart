import 'dart:ui';

/// 画面の言葉を、スマホの言語に合わせて日本語か英語で出す。
class L10n {
  /// テストなどで言語を固定するときに使う（true=日本語、false=英語）。
  static bool? override;

  /// スマホの言語が日本語なら true。それ以外は英語で表示する。
  static bool get isJa =>
      override ?? PlatformDispatcher.instance.locale.languageCode == 'ja';
}

/// 日本語と英語の文を渡すと、スマホの言語に合うほうを返す。
String tr(String ja, String en) => L10n.isJa ? ja : en;
