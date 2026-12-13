import 'dart:io';

import '../lib/ergon.dart';

Future<void> main(List<String> args) async {
  final client = ErgonClient(
    url: Platform.environment['ERGON_URL'] ?? 'http://127.0.0.1:4783',
    token: Platform.environment['ERGON_CLIENT_TOKEN']!,
  );
  final tools = (await client.connectedApps())['books'];
  if (tools == null) throw StateError('Books is offline');
  for (final tool in tools) {
    print('books.${tool.name} (${tool.effect.name})');
  }
  final title = await client.call('books.searchBooks', {'query': 'Swift'}, readOnly: true);
  print(title);
  if (args.contains('--bookmark') && title == 'Swift by Example') {
    print(await client.call('books.bookmarkBook', {'title': title}));
  }
}
