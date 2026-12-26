import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/lyrics.dart';
import 'package:koolplay/lyric_view.dart';

void main() {
  test('LRC 偏移、时间精度、重复段、翻译及空行', () {
    final v = Lyrics.parse(
      '\ufeff[ar:KoolPlay]\n[offset:+100]\n[00:01.2][00:10.00]甲\n[00:01.200]A\n[00:03:05]乙\n[00:07]\n[00:12.123]丙',
    );
    expect(v.lines.map((e) => e.time), [1100, 2950, 6900, 9900, 12023]);
    expect(v.indexAt(1099), -1);
    expect(v.indexAt(1100), 0);
    expect(v.lines[0].translations, ['A']);
    expect(v.lines[v.indexAt(7600)].text, '');
    expect(v.lines[v.indexAt(11500)].text, '甲');
    expect(v.indexAt(4000), 1);
  });
  test('增强 LRC 逐词时间与重复段偏移', () {
    final v = Lyrics.parse(
      '[00:01][00:05]<00:01.00>one <00:01.50>two<00:02.00>',
    );
    expect(v.lines.first.text, 'one two');
    expect(v.lines.first.words, [(1000, 'one '), (1500, 'two')]);
    expect(v.lines.last.words.last, (5500, 'two'));
  });
  test('纯文本与带 BOM 的 UTF16', () {
    expect(decodeLyric([255, 254, 65, 0]), 'A');
    expect(decodeLyric([254, 255, 0, 66]), 'B');
    final v = Lyrics.parse('[ti:title]\n第一段\n第二段');
    expect(v.timed, false);
    expect(v.lines.length, 2);
    expect(v.indexAt(10000), -1);
    expect(Lyrics.parse('[ar:x]').lines, isEmpty);
  });
  test('WebDAV 歌词按文件名配对，同名 LRC 优先并兼容旧队列', () {
    final v = Dav.parse(
      'https://example.org/dir/',
      '''<multistatus xmlns="DAV:">
    <response><href>/dir/a%20b.TXT</href></response>
    <response><href>/dir/a%20b.MP3</href></response>
    <response><href>/dir/a%20b.LRC</href><getetag>v2</getetag></response>
    <response><href>https://example.net/dir/a%20b.lrc</href></response>
    </multistatus>''',
    );
    expect(v.single.lyricUrl, 'https://example.org/dir/a%20b.LRC');
    expect(Song.from(v.single.toJson()).lyricVersion, 'v2');
    expect(Song.from(v.single.toJson().take(8).toList()).lyricUrl, isNull);
  });
  testWidgets('播放跟随、手动浏览后继续跟随、点击跳转及切歌', (tester) async {
    final doc = Lyrics.parse(
      List.generate(
        36,
        (i) => '[00:${i.toString().padLeft(2, '0')}]测试行 $i',
      ).join('\n'),
    );
    Duration? seek;
    Future<void> render(
      int second, {
      bool compact = false,
      Lyrics? data,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: LyricView(
              lyrics: data ?? doc,
              position: Duration(seconds: second),
              seek: (t) => seek = t,
              compact: compact,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await render(0);
    await render(18);
    expect(tester.getCenter(find.text('测试行 18')).dy, closeTo(268, 20));
    await tester.tap(find.text('测试行 19'));
    expect(seek, const Duration(seconds: 19));
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(find.text('回到当前行'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('回到当前行'), findsNothing);
    await render(1, compact: true);
    expect(tester.getCenter(find.text('测试行 1')).dy, closeTo(268, 20));
    await render(0, data: Lyrics.parse('没有时间戳'));
    expect(find.text('没有时间戳'), findsOneWidget);
  });
}
