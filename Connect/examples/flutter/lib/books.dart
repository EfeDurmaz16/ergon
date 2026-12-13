import 'ergon.dart';

const books = ['Swift by Example', 'A Guide to Urban Trees'];

final bookTools = [
  Tool('searchBooks', 'Find a book by a keyword in its title.', Effect.read, {
    'query': Kind.string,
  }),
  Tool('bookmarkBook', 'Bookmark an exact book title.', Effect.approval, {'title': Kind.string}),
];
