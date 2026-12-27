import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:koolplay/audio_files.dart';
import 'package:koolplay/library.dart';
import 'package:koolplay/vault.dart';

void main() {
  for (final type in SourceType.values.where((t) => t != SourceType.webdav)) {
    test('${type.label} 分页、搜索、分段试听、权限校验与重新打开', () async {
      final dir = await (Directory(
        'debug',
      )..createSync()).createTemp('tmpfile-AI-media-');
      final db = Store(File('${dir.path}/store.db'));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final root = 'http://127.0.0.1:${server.port}/base/';
      final sub = type == SourceType.openSubsonic;
      final vault = Vault(db, Directory('${dir.path}/local'), null, () {});
      final copy = Vault(db, vault.dir, null, () {});
      final files = AudioFiles(vault, (_) {});
      final http = HttpClient();
      addTearDown(() async {
        http.close(force: true);
        await files.close();
        vault.close();
        copy.close();
        await server.close(force: true);
        await db.close();
        await dir.delete(recursive: true);
      });
      await db.setup();
      await vault.open((_) async => null);
      await files.init();
      var allowed = false,
          downloads = 0,
          logins = 0,
          expired = false,
          invalid = false;
      server.listen((req) async {
        final path = req.uri.path;
        final query = req.uri.queryParameters;
        final out = req.response;
        out.headers.contentType = ContentType('audio', 'mpeg');
        final body = await utf8.decoder.bind(req).join();
        void json(Object value) {
          out.headers.contentType = ContentType.json;
          out.write(jsonEncode(value));
        }

        if (sub) {
          expect(query['u'], 'fake_user');
          expect(
            query['t'],
            md5.convert(utf8.encode('fake_password${query["s"]}')).toString(),
          );
          expect(req.uri.toString(), isNot(contains('fake_password')));
        } else if (path == '/base/Users/AuthenticateByName') {
          logins++;
          expect(jsonDecode(body)['Pw'], 'fake_password');
          json({
            'AccessToken': 'fake_key',
            'User': {
              'Id': '123',
              'Policy': {'EnableContentDownloading': allowed},
            },
          });
          await out.close();
          return;
        } else {
          expect(req.headers.value('authorization'), contains('fake_key'));
          if (expired) {
            expired = false;
            out.statusCode = 401;
            await out.close();
            return;
          }
        }
        if (path == (sub ? '/base/rest/search3.view' : '/base/Items')) {
          final keyword = query[sub ? 'query' : 'SearchTerm'] ?? '';
          if (!sub) expect(query['UserId'], '123');
          final start = int.parse(query[sub ? 'songOffset' : 'StartIndex']!);
          final rows = List.generate(keyword.isEmpty && start == 0 ? 101 : 1, (
            i,
          ) {
            final key = invalid ? '../bad' : '${start + i}';
            return sub
                ? {
                    'id': key,
                    'title': '歌曲',
                    'artist': '歌手',
                    'duration': 42,
                    'size': 6,
                    'suffix': 'mp3',
                  }
                : {
                    'Id': key,
                    'Name': '歌曲',
                    'Artists': ['歌手'],
                    'RunTimeTicks': 420000000,
                    'MediaSources': [
                      {'Container': 'mp3', 'Size': 6},
                    ],
                  };
          });
          json(
            sub
                ? {
                    'subsonic-response': {
                      'status': 'ok',
                      'searchResult3': {'song': rows},
                    },
                  }
                : {'Items': rows},
          );
        } else if (path == '/base/rest/getUser.view') {
          json({
            'subsonic-response': {
              'status': 'ok',
              'user': {'downloadRole': allowed},
            },
          });
        } else if (path ==
            (sub ? '/base/rest/stream.view' : '/base/Audio/0/stream')) {
          expect(req.headers.value('range'), 'bytes=2-');
          out.statusCode = 206;
          out.headers.set('content-range', 'bytes 2-5/6');
          out.add(utf8.encode('3456'));
        } else if (path ==
            (sub ? '/base/rest/download.view' : '/base/Items/0/Download')) {
          downloads++;
          if (invalid) {
            json({'error': 'failed'});
          } else {
            out.add(utf8.encode('123456'));
          }
        } else {
          out.statusCode = 404;
        }
        await out.close();
      });
      MusicSource source() => MusicSource(
        type.label,
        type.connect(root, 'fake_user', 'fake_password'),
      );
      final src = source();
      vault.sources[src.id] = src;
      final rows = await src.list(root);
      expect(rows.length, 101);
      expect(rows.last.folder, isTrue);
      expect((await src.list(rows.last.original)).single.name, '100.mp3');
      final song = rows.first;
      expect(song.artist, '歌手');
      expect(song.seconds, 42);
      expect(song.sourceId, src.id);
      final request = await http.getUrl(Uri.parse(files.open(song)));
      request.headers.set('range', 'bytes=2-');
      final response = await request.close();
      expect(response.statusCode, 206);
      expect(await utf8.decoder.bind(response).join(), '3456');
      await expectLater(vault.import(song), throwsFormatException);
      expect(downloads, 0);
      expect(vault.objects, isEmpty);
      allowed = true;
      expired = !sub;
      final api = src.connection as MediaServer;
      final (hits, more) = await api.page('歌手', 0);
      expect(hits.single.scoped(src.id).url, song.url);
      expect(more, isFalse);
      expect(logins, sub ? 0 : 2);
      invalid = true;
      await expectLater(api.page('歌手', 0), throwsFormatException);
      await expectLater(vault.import(song), throwsFormatException);
      expect(vault.objects, isEmpty);
      invalid = false;
      await vault.import(song);
      vault.music.setLiked([song], true);
      await vault.commit();
      final manifest = await vault.file('library.json').readAsString();
      expect(manifest, isNot(contains('fake_key')));
      expect(manifest, isNot(contains('fake_password')));
      await copy.open((id) async {
        expect(id, src.id);
        return 'fake_password';
      });
      expect(copy.sources.values.single.connection.type, type);
      expect(copy.music.liked.single.url, song.url);
      expect(await copy.file(copy.audio(song)).readAsString(), '123456');
    });
  }
}
