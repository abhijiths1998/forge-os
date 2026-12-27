// Tongs: clipboard history, emoji and symbols in a glass overlay (Super+V).
// The process stays around hidden, so the next opening is instant.
import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'emoji.dart';
import 'history.dart';
import 'overlay.dart';
import 'store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(TongsApp(
    history: Cliphist(),
    store: Store(),
    emoji: rootBundle.loadString('assets/emoji.json').then(EmojiSet.parse),
  ));
}

class TongsApp extends StatefulWidget {
  const TongsApp({super.key, required this.history, required this.store, required this.emoji});

  final Cliphist history;
  final Store store;
  final Future<EmojiSet> emoji;

  @override
  State<TongsApp> createState() => _TongsAppState();
}

class _TongsAppState extends State<TongsApp> {
  // Read again at every opening: the theme may have changed.
  ForgePalette _palette = ForgePalette.current();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Tongs',
      debugShowCheckedModeBanner: false,
      color: Colors.transparent,
      theme: _palette.materialTheme(),
      themeAnimationDuration: Duration.zero,
      home: Scaffold(
        backgroundColor: Colors.transparent,
        body: Overlayed(
          palette: _palette,
          history: widget.history,
          store: widget.store,
          emoji: widget.emoji,
          onOpen: () => setState(() => _palette = ForgePalette.current()),
        ),
      ),
    );
  }
}
