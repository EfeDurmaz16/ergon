import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';

import 'books.dart';
import 'ergon.dart';

const _channel = MethodChannel('dev.ergon/books');
const _accent = Color(0xff1e56f0);

const _muted = Color(0xff6f6f6f);
const _paper = Color(0xfffdfdfd);
const _ink = Color(0xff1f1f1f);

void main() => runApp(const Shelf());

class Shelf extends StatefulWidget {
  const Shelf({super.key});
  @override
  State<Shelf> createState() => _ShelfState();
}

class _ShelfState extends State<Shelf> {
  final saved = <String>{};
  late final AppLifecycleListener listener;
  ({String caller, String title, Completer<bool> answer})? prompt;
  String status = 'Connecting…';
  bool get active => mounted && WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  @override
  void initState() {
    super.initState();
    listener = AppLifecycleListener(onInactive: cancel);
    unawaited(connect());
  }

  void cancel() {
    final answer = prompt?.answer;
    if (answer != null && !answer.isCompleted) answer.complete(false);
  }

  @override
  void dispose() {
    listener.dispose();
    cancel();
    super.dispose();
  }

  Future<void> connect() async {
    try {
      final token = await _channel.invokeMethod<String>('providerToken');
      if (token == null) throw StateError('Missing provider token');
      final provider = ErgonProvider(
        url: const String.fromEnvironment('ERGON_URL', defaultValue: 'http://127.0.0.1:4783'),
        token: token,
        appId: 'books',
        tools: bookTools,
        approve: (caller, name, args) async {
          if (!active ||
              caller != 'assistant' ||
              name != 'bookmarkBook' ||
              !books.contains(args['title']))
            return false;
          final answer = Completer<bool>();
          setState(() => prompt = (caller: caller, title: args['title'] as String, answer: answer));
          final accepted = await answer.future.timeout(
            const Duration(seconds: 35),
            onTimeout: () => false,
          );
          if (mounted) setState(() => prompt = null);
          return accepted && active;
        },
        run: (name, args) async {
          if (!active) throw StateError('Inactive');
          if (name == 'searchBooks') {
            return (await _channel.invokeMethod<String>('searchBooks', args['query']))!;
          }
          final title = args['title'] as String;
          if (name != 'bookmarkBook' || !books.contains(title)) throw StateError('Invalid book');
          setState(() => saved.add(title));
          return 'Bookmarked $title';
        },
      );
      await provider.register();
      if (mounted) setState(() => status = 'Connected. Keep Books open to receive requests.');
      while (mounted) {
        if (active) await provider.poll();
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } catch (_) {
      if (mounted) setState(() => status = 'Disconnected. Check the gateway and relaunch Books.');
    }
  }

  @override
  Widget build(BuildContext context) => WidgetsApp(
    color: _paper,
    debugShowCheckedModeBanner: false,
    textStyle: const TextStyle(color: _ink, fontSize: 17, height: 1.3),
    builder: (context, _) => ColoredBox(
      color: _paper,
      child: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text('Books', style: TextStyle(fontSize: 32, fontWeight: FontWeight.w600)),
            const SizedBox(height: 8),
            Text(status, style: const TextStyle(color: _muted)),
            const SizedBox(height: 32),
            if (prompt case final request?)
              BookmarkPrompt(request.caller, request.title, (approved) {
                if (!request.answer.isCompleted) request.answer.complete(approved);
              }),
            for (final title in books) ...[
              Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
              if (saved.contains(title)) const Text('Bookmarked', style: TextStyle(color: _accent)),
              const SizedBox(height: 24),
            ],
          ],
        ),
      ),
    ),
  );
}

class BookmarkPrompt extends StatelessWidget {
  const BookmarkPrompt(this.caller, this.title, this.answer, {super.key});
  final String caller;
  final String title;
  final ValueChanged<bool> answer;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Semantics(
        liveRegion: true,
        child: Text('$caller wants to bookmark “$title” in this session.'),
      ),
      const SizedBox(height: 16),
      Wrap(
        spacing: 8,
        children: [
          for (final save in [true, false])
            Semantics(
              button: true,
              child: GestureDetector(
                onTap: () => answer(save),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
                  decoration: BoxDecoration(
                    color: save ? _accent : const Color(0xfff1f1f1),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    save ? 'Save' : 'Deny',
                    style: TextStyle(color: save ? _paper : _ink),
                  ),
                ),
              ),
            ),
        ],
      ),
      const SizedBox(height: 32),
    ],
  );
}
