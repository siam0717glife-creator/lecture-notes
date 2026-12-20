import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'l10n.dart';

/// 要約を、議事録の形の Word ファイル（.docx）にする。
///
/// 上に会議名・日時・長さ・参加者の表、その下に要約の見出し（【】）と箇条書きを並べる。
class DocxExport {
  static Uint8List build({
    required String title,
    required DateTime date,
    required Duration duration,
    required List<String> attendees,
    required String summary,
  }) {
    final body = StringBuffer()
      ..write(_para(title, size: 32, bold: true, center: true))
      ..write(
        _para(tr('議事録', 'Minutes'), size: 24, center: true, color: '666666'),
      )
      ..write(_para(''))
      ..write(
        _table([
          (tr('日時', 'Date'), _dateText(date)),
          (
            tr('時間', 'Duration'),
            tr(
              '約${(duration.inSeconds / 60).ceil()}分',
              'About ${(duration.inSeconds / 60).ceil()} min',
            ),
          ),
          (
            tr('参加者', 'Participants'),
            attendees.isEmpty ? '' : attendees.join('、'),
          ),
        ]),
      )
      ..write(_para(''));
    for (final raw in summary.split('\n')) {
      final line = _times(raw.trimRight());
      final t = line.trim();
      if (t.isEmpty) continue;
      if (t.startsWith('【')) {
        body.write(_para(t, size: 26, bold: true, before: 240, border: true));
      } else if (t.startsWith('・') || t.startsWith('-') || t.startsWith('•')) {
        body.write(_para('・${t.substring(1).trim()}', indent: 240));
      } else {
        body.write(_para(t));
      }
    }
    final doc =
        '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
        '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
        '<w:body>$body<w:sectPr><w:pgSz w:w="11906" w:h="16838"/>'
        '<w:pgMar w:top="1418" w:right="1418" w:bottom="1418" w:left="1418" w:header="851" w:footer="992" w:gutter="0"/>'
        '</w:sectPr></w:body></w:document>';

    final archive = Archive()
      ..add(_file('[Content_Types].xml', _contentTypes))
      ..add(_file('_rels/.rels', _rels))
      ..add(_file('word/_rels/document.xml.rels', _docRels))
      ..add(_file('word/styles.xml', _styles))
      ..add(_file('word/document.xml', doc));
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// [12:34] を（12:34）にして、文書の中で読みやすくする。
  static String _times(String s) => s.replaceAllMapped(
    RegExp(r'[\[［]\s*((?:\d{1,2}[:：])?\d{1,3}[:：]\d{2})\s*[\]］]'),
    (m) => '（${m[1]!.replaceAll('：', ':')}）',
  );

  static String _dateText(DateTime d) =>
      '${d.year}年${d.month}月${d.day}日 ${d.hour}:${d.minute.toString().padLeft(2, '0')}';

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _run(
    String text, {
    int? size,
    bool bold = false,
    String? color,
  }) {
    final props = StringBuffer();
    if (bold) props.write('<w:b/>');
    if (color != null) props.write('<w:color w:val="$color"/>');
    if (size != null) {
      props.write('<w:sz w:val="$size"/><w:szCs w:val="$size"/>');
    }
    return '<w:r>${props.isEmpty ? '' : '<w:rPr>$props</w:rPr>'}'
        '<w:t xml:space="preserve">${_esc(text)}</w:t></w:r>';
  }

  static String _para(
    String text, {
    int? size,
    bool bold = false,
    bool center = false,
    String? color,
    int? indent,
    int? before,
    bool border = false,
  }) {
    final p = StringBuffer();
    if (border) {
      p.write(
        '<w:pBdr><w:bottom w:val="single" w:sz="6" w:space="1" w:color="4F5B93"/></w:pBdr>',
      );
    }
    p.write('<w:spacing w:before="${before ?? 0}" w:after="80"/>');
    if (indent != null) p.write('<w:ind w:left="$indent"/>');
    if (center) p.write('<w:jc w:val="center"/>');
    return '<w:p><w:pPr>$p</w:pPr>'
        '${text.isEmpty ? '' : _run(text, size: size, bold: bold, color: color)}</w:p>';
  }

  static String _table(List<(String, String)> rows) {
    const border =
        '<w:tblBorders>'
        '<w:top w:val="single" w:sz="4" w:color="999999"/>'
        '<w:left w:val="single" w:sz="4" w:color="999999"/>'
        '<w:bottom w:val="single" w:sz="4" w:color="999999"/>'
        '<w:right w:val="single" w:sz="4" w:color="999999"/>'
        '<w:insideH w:val="single" w:sz="4" w:color="999999"/>'
        '<w:insideV w:val="single" w:sz="4" w:color="999999"/>'
        '</w:tblBorders>';
    String cell(String text, int width, {bool head = false}) =>
        '<w:tc><w:tcPr><w:tcW w:w="$width" w:type="dxa"/>'
        '${head ? '<w:shd w:val="clear" w:color="auto" w:fill="E8EAF6"/>' : ''}'
        '</w:tcPr>${_para(text, bold: head)}</w:tc>';
    final b = StringBuffer(
      '<w:tbl><w:tblPr><w:tblW w:w="9070" w:type="dxa"/>$border</w:tblPr>'
      '<w:tblGrid><w:gridCol w:w="1800"/><w:gridCol w:w="7270"/></w:tblGrid>',
    );
    for (final (k, v) in rows) {
      b.write('<w:tr>${cell(k, 1800, head: true)}${cell(v, 7270)}</w:tr>');
    }
    b.write('</w:tbl>');
    return b.toString();
  }

  static ArchiveFile _file(String name, String content) {
    final bytes = utf8.encode(content);
    return ArchiveFile(name, bytes.length, bytes);
  }

  static const _contentTypes =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '<Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>'
      '</Types>';

  static const _rels =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
      '</Relationships>';

  static const _docRels =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
      '</Relationships>';

  static const _styles =
      '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:docDefaults><w:rPrDefault><w:rPr>'
      '<w:rFonts w:ascii="Yu Gothic" w:eastAsia="Yu Gothic" w:hAnsi="Yu Gothic" w:cs="Yu Gothic"/>'
      '<w:sz w:val="21"/><w:szCs w:val="21"/><w:lang w:val="en-US" w:eastAsia="ja-JP"/>'
      '</w:rPr></w:rPrDefault><w:pPrDefault><w:pPr><w:spacing w:after="80" w:line="300" w:lineRule="auto"/></w:pPr></w:pPrDefault></w:docDefaults>'
      '<w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/></w:style>'
      '</w:styles>';
}
