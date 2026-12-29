// Publish Forge: the publisher's one window (docs/PUBLISHING.md). Which
// version, what changed, how the build on GitHub stands, and one button.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'home.dart';
import 'publisher.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  // The .desktop file that `utils/publish.sh setup` writes names the checkout.
  final checkout = Platform.environment['FORGE_PUBLISH_CHECKOUT'] ?? Directory.current.path;
  runApp(PublishApp(publisher: Publisher(scriptIn(checkout))));
}

class PublishApp extends StatefulWidget {
  const PublishApp({super.key, required this.publisher});
  final Publisher publisher;

  @override
  State<PublishApp> createState() => _PublishAppState();
}

class _PublishAppState extends State<PublishApp> {
  var _palette = ForgePalette.current();
  StreamSubscription<FileSystemEvent>? _theme;

  @override
  void initState() {
    super.initState();
    final folder = ForgeTheme.currentFile.parent;
    if (folder.existsSync()) {
      _theme = folder.watch().where(ForgeTheme.isThemeChange).listen((_) {
        if (mounted) setState(() => _palette = ForgePalette.current());
      });
    }
    widget.publisher.refresh();
  }

  @override
  void dispose() {
    _theme?.cancel();
    widget.publisher.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Publish Forge',
    debugShowCheckedModeBanner: false,
    theme: _palette.materialTheme(),
    color: Colors.transparent,
    home: Home(publisher: widget.publisher, palette: _palette),
  );
}
