// Run with Dart against a dedicated test gateway and disposable tokens.
import 'dart:io';

import '../lib/books.dart';
import '../lib/ergon.dart';

void expect(bool condition) {
  if (!condition) throw StateError('Unexpected Books result');
}

Future<void> main() async {
  final url = Platform.environment['ERGON_URL'] ?? 'http://127.0.0.1:4783';
  final client = ErgonClient(url: url, token: Platform.environment['ERGON_CLIENT_TOKEN']!);
  final saved = <String>{};
  var requests = 0;
  final provider = ErgonProvider(
    url: url,
    token: Platform.environment['ERGON_PROVIDER_TOKEN']!,
    appId: 'books',
    tools: bookTools,
    approve: (caller, name, args) async {
      expect(caller == 'assistant' && name == 'bookmarkBook' && args['title'] == books.first);
      return ++requests == 2;
    },
    run: (name, args) async {
      if (name == 'searchBooks' && args['query'] == 'Swift') return books.first;
      saved.add(args['title'] as String);
      return 'Bookmarked ${args['title']}';
    },
  );
  await provider.register();
  final tools = (await client.connectedApps())['books']!;
  expect(tools.length == 2 && tools.last.effect == Effect.approval);

  Future<String> call(String name, Arguments args) async {
    final result = await Future.wait<Object>([
      client.call('books.$name', args),
      () async {
        for (var attempt = 0; attempt < 20; attempt++) {
          if (await provider.poll()) return true;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        throw StateError('No job received');
      }(),
    ]);
    return result.first as String;
  }

  final title = await call('searchBooks', {'query': 'Swift'});
  expect(title == books.first && requests == 0);
  try {
    await call('bookmarkBook', {'title': title});
    throw StateError('Denial was ignored');
  } on HttpException catch (error) {
    expect(error.message == 'denied' && saved.isEmpty);
  }
  expect(await call('bookmarkBook', {'title': title}) == 'Bookmarked $title');
  expect(requests == 2 && saved.single == title);
  print('Discovery, read, denial and approved bookmark passed.');
}
