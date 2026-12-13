import 'dart:async';
import 'dart:convert';
import 'dart:io';

typedef Arguments = Map<String, Object>;
typedef _Json = Map<String, dynamic>;

final class _Expired implements Exception {}

void _check(bool valid) {
  if (!valid) throw const FormatException('Invalid Ergon message');
}

String _id(String name) {
  _check(RegExp(r'^[a-zA-Z][a-zA-Z0-9_]{0,31}$').hasMatch(name));
  return name;
}

String _text(String value) {
  _check(utf8.encode(value).length <= 4096);
  return value;
}

enum Effect { read, approval }

enum Kind { string, boolean, integer, number }

final class Tool {
  final String name;
  final String description;
  final Effect effect;
  final Map<String, Kind> fields;

  Tool(String name, this.description, this.effect, Map<String, Kind> fields)
    : name = _id(name),
      fields = Map.unmodifiable(fields) {
    _check(
      fields.length <= 8 && description.trim().isNotEmpty && utf8.encode(description).length <= 256,
    );
    fields.keys.forEach(_id);
  }

  factory Tool.fromJson(_Json data) {
    final schema = data['inputSchema'] as _Json;
    final properties = schema['properties'] as _Json;
    final required = schema['required'] as List;
    _check(
      data.length == 4 &&
          schema.length == 4 &&
          schema['type'] == 'object' &&
          schema['additionalProperties'] == false &&
          properties.length == required.length &&
          required.toSet().containsAll(properties.keys),
    );
    return Tool(data['name'], data['description'], Effect.values.byName(data['effect']), {
      for (final MapEntry(:key, :value) in properties.entries)
        key: Kind.values.byName((value as _Json)['type']),
    });
  }

  _Json toJson() => {
    'name': name,
    'description': description,
    'effect': effect.name,
    'inputSchema': {
      'type': 'object',
      'additionalProperties': false,
      'required': fields.keys.toList(),
      'properties': fields.map((key, value) => MapEntry(key, {'type': value.name})),
    },
  };

  Arguments validate(_Json values) {
    _check(values.length == fields.length);
    fields.forEach((key, kind) {
      final value = values[key];
      _check(switch (kind) {
        Kind.string => value is String && utf8.encode(value).length <= 4096,
        Kind.boolean => value is bool,
        Kind.number => value is num && value.isFinite,
        Kind.integer => value is int && value >= -9007199254740991 && value <= 9007199254740991,
      });
    });
    return Map.unmodifiable(values);
  }
}

abstract base class _Peer {
  final String _url;
  final String _token;

  _Peer(this._url, this._token) {
    _check(RegExp(r'^(https://[a-zA-Z0-9.-]+|http://127\.0\.0\.1)(:[0-9]{1,5})?$').hasMatch(_url));
    final uri = Uri.parse(_url);
    _check(uri.port > 0 && uri.port <= 65535 && RegExp(r'^[a-zA-Z0-9]{32,256}$').hasMatch(_token));
  }

  Future<dynamic> _post(String path, _Json data, String key) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    Future<dynamic> send() async {
      final request = await client.postUrl(Uri.parse('$_url/v1/$path'));
      request.followRedirects = false;
      request.headers.contentType = ContentType.json;
      request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      request.add(utf8.encode(jsonEncode(data)));
      final response = await request.close();
      final bytes = <int>[];
      await for (final chunk in response) {
        _check(bytes.length + chunk.length <= 1048576);
        bytes.addAll(chunk);
      }
      final body = jsonDecode(utf8.decode(bytes)) as _Json;
      if (response.statusCode != 200) {
        final code = body['error'];
        if (response.statusCode == 409 &&
            code == 'expired' &&
            (path == 'claim' || path == 'finish')) {
          throw _Expired();
        }
        throw HttpException(
          code is String && RegExp(r'^[a-z_]{1,24}$').hasMatch(code) ? code : 'invalid',
        );
      }
      _check(body.length == 1 && body.containsKey(key));
      return body[key];
    }

    try {
      return await send().timeout(Duration(seconds: path == 'call' ? 50 : 8));
    } finally {
      client.close(force: true);
    }
  }
}

final class ErgonClient extends _Peer {
  ErgonClient({required String url, required String token}) : super(url, token);

  Future<Map<String, List<Tool>>> connectedApps() async {
    final result = <String, List<Tool>>{};
    final apps = await _post('apps', {}, 'apps') as List;
    for (final app in apps.cast<_Json>()) {
      final id = _id(app['appId']);
      final tools = (app['tools'] as List).cast<_Json>().map(Tool.fromJson).toList();
      _check(
        app.length == 2 &&
            !result.containsKey(id) &&
            tools.length <= 16 &&
            tools.isNotEmpty &&
            tools.map((t) => t.name).toSet().length == tools.length,
      );
      result[id] = tools;
    }
    return result;
  }

  Future<String> call(String qualified, Arguments args, {bool readOnly = false}) async {
    final [app, name] = qualified.split('.');
    _check(args.length <= 8);
    args.forEach((key, value) {
      _id(key);
      if (value is String) {
        _text(value);
      } else if (value is int) {
        _check(value >= -9007199254740991 && value <= 9007199254740991);
      } else {
        _check(value is bool || value is double && value.isFinite);
      }
    });
    return _text(
      await _post('call', {
        'appId': _id(app),
        'name': _id(name),
        'arguments': args,
        if (readOnly) 'readOnly': true,
      }, 'value'),
    );
  }
}

final class ErgonProvider extends _Peer {
  final String appId;
  final List<Tool> tools;
  final Future<String> Function(String name, Arguments args) run;
  final Future<bool> Function(String caller, String name, Arguments args)? approve;
  String? _session;
  bool _busy = false;

  ErgonProvider({
    required String url,
    required String token,
    required String appId,
    required List<Tool> tools,
    required this.run,
    this.approve,
  }) : appId = _id(appId),
       tools = List.unmodifiable(tools),
       super(url, token) {
    _check(
      tools.isNotEmpty &&
          tools.length <= 16 &&
          tools.map((t) => t.name).toSet().length == tools.length,
    );
  }

  Future<void> register() async {
    _check(!_busy);
    _busy = true;
    try {
      _session = null;
      final session = await _post('register', {'appId': appId, 'tools': tools}, 'session');
      _check(session is String && RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(session));
      _session = session;
    } finally {
      _busy = false;
    }
  }

  Future<bool> poll() async {
    _check(!_busy && _session != null);
    _busy = true;
    try {
      final peer = {'appId': appId, 'session': _session};
      final job = await _post('poll', peer, 'job') as _Json?;
      if (job == null) return false;
      _check(job.length == 4);
      final id = job['id'];
      _check(id is String && RegExp(r'^[a-zA-Z0-9_-]{1,128}$').hasMatch(id));
      final result = await _execute(job);
      _check(await _post('finish', {...peer, 'id': id, ...result}, 'ok') == true);
      return true;
    } on _Expired {
      // A late response does not invalidate the session. Never retry this job.
      return false;
    } finally {
      _busy = false;
    }
  }

  Future<_Json> _execute(_Json job) async {
    final Tool tool;
    final Arguments args;
    try {
      final caller = _id(job['caller']);
      tool = tools.singleWhere((t) => t.name == job['name']);
      args = tool.validate(job['arguments']);
      if (tool.effect == Effect.approval) {
        if (await approve?.call(caller, tool.name, args) != true) {
          return {'ok': false, 'error': 'denied'};
        }
      }
    } catch (_) {
      return {'ok': false, 'error': 'failed'};
    }
    if (tool.effect == Effect.approval) {
      final action = {'appId': appId, 'session': _session, 'id': job['id']};
      _check(await _post('claim', action, 'ok') == true);
    }
    try {
      return {'ok': true, 'value': _text(await run(tool.name, args))};
    } catch (_) {
      return {'ok': false, 'error': 'failed'};
    }
  }
}
