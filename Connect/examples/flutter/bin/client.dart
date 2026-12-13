import 'dart:io';

import '../lib/ergon.dart';

Future<void> main(List<String> args) async {
  try {
    final client = ErgonClient(
      url: Platform.environment['ERGON_URL'] ?? 'http://127.0.0.1:4783',
      token: Platform.environment['ERGON_CLIENT_TOKEN'] ?? '',
    );
    final tools = (await client.connectedApps())['books'] ?? const <Tool>[];
    for (final tool in tools) {
      print('books.${tool.name} (${tool.effect.name})');
    }
    if (!tools.any((t) => t.name == 'searchBooks' && t.effect == Effect.read)) {
      throw const HttpException('search_unavailable');
    }
    final title = await client.call('books.searchBooks', {'query': 'Swift'}, readOnly: true);
    print(title);
    if (args.contains('--bookmark') && title == 'Swift by Example') {
      if (!tools.any((t) => t.name == 'bookmarkBook' && t.effect == Effect.approval)) {
        throw const HttpException('bookmark_unavailable');
      }
      print(await client.call('books.bookmarkBook', {'title': title}));
    }
  } on HttpException catch (error) {
    stderr.writeln(switch (error.message) {
      'denied' => 'Bookmark denied. No changes made.',
      'search_unavailable' => 'Book search is unavailable. Start a Books provider.',
      'bookmark_unavailable' => 'The current connection does not offer bookmarks.',
      _ => 'Books request failed. Check the shelf before retrying.',
    });
    exitCode = 1;
  } catch (_) {
    stderr.writeln('Check the gateway connection and client configuration.');
    exitCode = 1;
  }
}
