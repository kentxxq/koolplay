import 'dart:convert';

/// 时间均为音乐播放位置，单位为毫秒。
class LyricLine {
  final int time;
  final String text;
  final List<(int, String)> words;
  final List<String> translations = [];
  LyricLine(this.time, this.text, [this.words = const []]);
}

class Lyrics {
  final List<LyricLine> lines;
  final bool timed;
  const Lyrics(this.lines, this.timed);
  static const empty = Lyrics([], false);
  int indexAt(int ms) {
    if (!timed) return -1;
    int lo = 0, hi = lines.length;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (lines[mid].time <= ms) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo - 1;
  }

  static final _line = RegExp(
    r'^\[(\d{1,4}):([0-5]?\d)(?:[.:](\d{1,3}))?\]\s*',
  );
  static final _word = RegExp(r'<(\d{1,4}):([0-5]?\d)(?:[.:](\d{1,3}))?>');
  static final _tag = RegExp(
    r'^\[[a-z][a-z0-9_-]*:.*?\]$',
    caseSensitive: false,
  );
  static Lyrics parse(String input) {
    final src = input.replaceAll('\u0000', '').replaceFirst('\ufeff', '');
    final offset =
        int.tryParse(
          RegExp(
                r'\[offset:\s*([+-]?\d+)\s*\]',
                caseSensitive: false,
              ).firstMatch(src)?[1] ??
              '',
        ) ??
        0;
    int stamp(Match m) =>
        int.parse(m[1]!) * 60000 +
        int.parse(m[2]!) * 1000 +
        int.parse((m[3] ?? '').padRight(3, '0')) -
        offset;
    final byTime = <int, LyricLine>{};
    final plain = <LyricLine>[];
    for (var row in const LineSplitter().convert(src)) {
      row = row.trim();
      if (row.isEmpty || _tag.hasMatch(row)) continue;
      final times = <int>[];
      for (
        var m = _line.firstMatch(row);
        m != null;
        m = _line.firstMatch(row)
      ) {
        times.add(stamp(m));
        row = row.substring(m.end);
      }
      if (times.isEmpty) {
        if (!row.startsWith(RegExp(r'^\[\d+:'))) plain.add(LyricLine(0, row));
        continue;
      }
      final parts = _word.allMatches(row).toList();
      final label = row.replaceAll(_word, '').trim();
      for (final time in times) {
        final old = byTime[time];
        if (old != null && old.text.isNotEmpty) {
          if (label.isNotEmpty &&
              label != old.text &&
              !old.translations.contains(label)) {
            old.translations.add(label);
          }
          continue;
        }
        final words = <(int, String)>[];
        if (parts.isNotEmpty && parts.first.start != 0) {
          words.add((time, row.substring(0, parts.first.start)));
        }
        for (var i = 0; i < parts.length; i++) {
          final part = parts[i];
          final value = row.substring(
            part.end,
            i + 1 < parts.length ? parts[i + 1].start : row.length,
          );
          if (value.isNotEmpty) {
            words.add((stamp(part) + time - times.first, value));
          }
        }
        byTime[time] = LyricLine(time, label, words);
      }
    }
    if (!byTime.values.any((l) => l.text.isNotEmpty)) {
      return Lyrics(plain, false);
    }
    final lines = byTime.values.toList()
      ..sort((a, b) => a.time.compareTo(b.time));
    return Lyrics(lines, true);
  }
}

String decodeLyric(List<int> data) {
  if (data.length >= 2 &&
      ((data[0] == 255 && data[1] == 254) ||
          (data[0] == 254 && data[1] == 255))) {
    final le = data.first == 255;
    return String.fromCharCodes([
      for (int i = 2; i + 1 < data.length; i += 2)
        le ? data[i] + 256 * data[i + 1] : data[i + 1] + 256 * data[i],
    ]);
  }
  return utf8.decode(data);
}
