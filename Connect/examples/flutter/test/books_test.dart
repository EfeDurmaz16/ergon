import 'package:ergon_books/books.dart';
import 'package:ergon_books/ergon.dart';
import 'package:ergon_books/main.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('local checks reject injected approvals and altered arguments', () {
    final tool = bookTools.last;
    expect(() => tool.validate({'title': 42}), throwsFormatException);
    expect(() => tool.validate({'title': books.first, 'approved': true}), throwsFormatException);
    final frozen = tool.validate({'title': books.first});
    expect(() => frozen['title'] = books.last, throwsUnsupportedError);
    final count = Tool('counter', 'Count', Effect.read, {'n': Kind.integer});
    expect(() => count.validate({'n': -9223372036854775808}), throwsFormatException);
  });

  test('tokens stay on an approved transport', () {
    for (final url in ['http://example.org', 'http://127.0.0.1@example.org', 'https://host/path']) {
      expect(() => ErgonClient(url: url, token: 't' * 32), throwsFormatException);
    }
    expect(() => ErgonClient(url: 'https://example.org', token: 'short'), throwsFormatException);
  });

  testWidgets('compact approval shows exact title and caller, with a separate denial', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(375, 667);
    addTearDown(tester.view.reset);
    final decisions = <bool>[];
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xfffdfdfd),
        builder: (context, _) => MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: BookmarkPrompt('assistant', books.first, decisions.add),
        ),
      ),
    );
    expect(find.textContaining('assistant'), findsOneWidget);
    expect(find.textContaining(books.first), findsOneWidget);
    expect(decisions, isEmpty);
    await tester.tap(find.text('Deny'));
    expect(decisions, [false]);
    await tester.tap(find.text('Save'));
    expect(decisions, [false, true]);
  });
}
