part of 'library.dart';

// 持久化的歌曲地址只标识资源。认证信息在发请求时生成。
class MediaServer extends SourceClient {
  MediaServer(super.type, super.address, super.user, super.password);
  static const pageSize = 100;
  bool get _sub => type == SourceType.openSubsonic;
  Future<void>? _session;
  late String _token;
  late String _userId;
  bool _allowDownload = false;

  String get _auth =>
      'MediaBrowser Client="KoolPlay", Device="${Platform.operatingSystem}", DeviceId="$id", Version="0.2.1"';
  Future<void> _login() async {
    final response = await client.post<Map>(
      root.resolve('Users/AuthenticateByName').toString(),
      data: {'Username': user, 'Pw': password},
      options: Options(
        headers: {'Authorization': _auth},
        responseType: ResponseType.json,
      ),
    );
    final data = response.data!;
    final account = data['User'] as Map;
    final userId = _validId(account['Id']);
    _token = data['AccessToken'] as String;
    if (!RegExp(r'^[A-Za-z0-9._~-]+$').hasMatch(_token)) {
      throw const FormatException();
    }
    _userId = userId;
    _allowDownload = account['Policy']?['EnableContentDownloading'] != false;
  }

  String _validId(dynamic value) {
    if (value is! String && value is! int) throw const FormatException();
    final s = value.toString();
    if (s.isEmpty ||
        s == '.' ||
        s == '..' ||
        s.contains(RegExp(r'[/\\?#\x00-\x1f]'))) {
      throw const FormatException();
    }
    return s;
  }

  Map<String, String> _subAuth() {
    final random = Random.secure();
    final salt = List.generate(
      12,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    return {
      'u': user,
      's': salt,
      't': md5.convert(utf8.encode('$password$salt')).toString(),
      'c': 'KoolPlay',
      'v': '1.16.1',
      'f': 'json',
    };
  }

  Future<Response<T>> _request<T>(
    String path,
    Map<String, String> params, {
    bool audio = false,
    bool download = false,
    String method = 'GET',
    String? range,
  }) async {
    for (var attempt = 0; ; attempt++) {
      final session = _sub ? null : (_session ??= _login());
      var ready = false;
      try {
        if (session != null) {
          await session;
          ready = true;
          if (download && !_allowDownload) {
            throw const FormatException('需要服务器授予下载权限才能入库');
          }
        }
        final uri = root
            .resolve(path)
            .replace(
              queryParameters: {
                ...params,
                if (path == 'Items') 'UserId': _userId,
                if (_sub) ..._subAuth(),
              },
            );
        return await client.request<T>(
          uri.toString(),
          options: Options(
            method: method,
            responseType: audio ? ResponseType.stream : ResponseType.json,
            headers: {
              if (!_sub) 'Authorization': '$_auth, Token="$_token"',
              if (type == SourceType.emby) 'X-Emby-Token': _token,
              if (audio) 'Accept-Encoding': 'identity',
              'Range': ?range,
            },
          ),
        );
      } catch (e) {
        if (session == null) rethrow;
        final unauthorized = e is DioException && e.response?.statusCode == 401;
        if (unauthorized || !ready) {
          if (identical(_session, session)) _session = null;
        }
        if (download && e is DioException && e.response?.statusCode == 403) {
          throw const FormatException('需要服务器授予下载权限才能入库');
        }
        if (!ready || !unauthorized || attempt > 0) rethrow;
      }
    }
  }

  Future<Map> _subCall(String action, Map<String, String> args) async {
    final r = await _request<Map>('rest/$action.view', args);
    final data = r.data!['subsonic-response'] as Map;
    if (data['status'] != 'ok') throw const FormatException();
    return data;
  }

  @override
  Future<List<Song>> list(String path) async {
    final offset = int.parse(Uri.parse(path).queryParameters['offset'] ?? '0');
    final (songs, more) = await page('', offset);
    if (more) {
      songs.add(
        Song(
          root
              .replace(queryParameters: {'offset': '${offset + pageSize}'})
              .toString(),
          folder: true,
          title: '下一页',
        ),
      );
    }
    return songs;
  }

  Future<(List<Song>, bool)> page(String keyword, int offset) async {
    final limit = '${pageSize + 1}';
    final List rows;
    if (_sub) {
      final data = await _subCall('search3', {
        'query': keyword,
        'artistCount': '0',
        'albumCount': '0',
        'songCount': limit,
        'songOffset': '$offset',
      });
      final result = data['searchResult3'] as Map;
      rows = result['song'] as List? ?? [];
    } else {
      final response = await _request<Map>('Items', {
        'Recursive': 'true',
        'IncludeItemTypes': 'Audio',
        'Fields': 'MediaSources',
        'SortBy': 'SortName',
        'SortOrder': 'Ascending',
        'StartIndex': '$offset',
        'Limit': limit,
        if (keyword.isNotEmpty) 'SearchTerm': keyword,
      });
      rows = response.data!['Items'] as List;
    }
    return (
      [for (final row in rows.take(pageSize)) _song(row as Map)],
      rows.length > pageSize,
    );
  }

  Song _song(Map row) {
    final item = _validId(row[_sub ? 'id' : 'Id']);
    final media = (row['MediaSources'] as List?)?.firstOrNull;
    final format =
        (row[_sub ? 'suffix' : 'Container'] ?? media?['Container'] ?? 'audio')
            .toString()
            .split(',')
            .first
            .toLowerCase();
    if (!RegExp(r'^[a-z0-9]{1,16}$').hasMatch(format)) {
      throw const FormatException();
    }
    final title = row[_sub ? 'title' : 'Name'] as String;
    final uri = root.resolve('tracks/${Uri.encodeComponent(item)}.$format');
    return Song(
      uri.toString(),
      title: title,
      artist: _sub
          ? row['artist'] ?? ''
          : (row['Artists'] as List?)?.join(' / ') ?? '',
      album: row[_sub ? 'album' : 'Album'] ?? '',
      bytes: (_sub ? row['size'] : media?['Size']) ?? 0,
      seconds: _sub
          ? row['duration'] ?? 0
          : ((row['RunTimeTicks'] as int? ?? 0) ~/ 10000000),
    );
  }

  @override
  Future<Response<ResponseBody>> audio(
    String path, {
    bool download = false,
    String method = 'GET',
    String? range,
  }) async {
    final name = Uri.parse(path).pathSegments.last;
    final item = _validId(name.substring(0, name.lastIndexOf('.')));
    final encoded = Uri.encodeComponent(item);
    if (_sub && download) {
      final account = await _subCall('getUser', {'username': user});
      if (account['user']['downloadRole'] != true) {
        throw const FormatException('需要服务器授予下载权限才能入库');
      }
    }
    final endpoint = _sub
        ? (download ? 'rest/download.view' : 'rest/stream.view')
        : (download ? 'Items/$encoded/Download' : 'Audio/$encoded/stream');
    final r = await _request<ResponseBody>(
      endpoint,
      {
        if (_sub) 'id': item,
        if (!download && !_sub) 'Static': 'true',
        if (!download && _sub) 'format': 'raw',
      },
      audio: true,
      download: download,
      method: method,
      range: range,
    );
    final mime = r.headers.value('content-type')?.toLowerCase() ?? '';
    if (mime.startsWith('text/') ||
        mime.contains('json') ||
        mime.contains('xml')) {
      await r.data!.stream.listen(null).cancel();
      throw const FormatException();
    }
    return r;
  }
}
