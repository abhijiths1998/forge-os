// The frame every screen sits in: the still water behind, which the sun rises
// over as the install goes on; the two pills; the title on the left and the
// card on the right. Sizes are the design's at 1280×800 and give way down to
// 1024×600.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'look.dart';
import 'model.dart';
import 'names.dart';
import 'screens.dart';

const _window = MethodChannel('forge/setup');

class CrucibleApp extends StatefulWidget {
  const CrucibleApp({super.key, required this.model, this.palette, this.wallpapers, this.still});

  final Model model;

  /// Fixed for tests; otherwise the desktop's theme, followed.
  final ForgePalette? palette;

  /// Where night.jpg and dawn.jpg are.
  final String? wallpapers;

  /// Reduced motion, forced (tests).
  final bool? still;

  @override
  State<CrucibleApp> createState() => _CrucibleAppState();
}

class _CrucibleAppState extends State<CrucibleApp> {
  late ForgePalette _p = widget.palette ?? ForgePalette.current();
  Timer? _themePoll;
  Screen? _shown;

  Model get m => widget.model;

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
    if (widget.palette == null) {
      _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
        final p = ForgePalette.current();
        if (p.dark != _p.dark) setState(() => _p = p);
      });
    }
  }

  @override
  void dispose() {
    _themePoll?.cancel();
    m.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (m.screen != _shown) {
      _shown = m.screen;
      // While the disk is being written the window stays.
      _window.invokeMethod('busy', m.screen == Screen.install).catchError((_) => null);
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: appName,
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: _p.dark ? Brightness.dark : Brightness.light,
        fontFamily: fontFamily,
        colorScheme: ColorScheme.fromSeed(seedColor: Look.peach, brightness: _p.dark ? Brightness.dark : Brightness.light),
      ),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(data: media.copyWith(disableAnimations: widget.still ?? media.disableAnimations), child: child!);
      },
      home: Look(
        dark: _p.dark,
        child: Scaffold(
          backgroundColor: const Color(0xFF1B2144),
          body: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () => m.canBack ? m.back() : null},
            child: _Page(m: m, wallpapers: widget.wallpapers ?? Platform.environment['CRUCIBLE_WALLPAPERS'] ?? '/usr/share/wallpapers/ForgeStillWater/contents/times', palette: _p),
          ),
        ),
      ),
    );
  }
}

class _Sky extends StatelessWidget {
  const _Sky(this.folder, this.name);

  final String folder, name;

  @override
  Widget build(BuildContext context) {
    final dawn = name == 'dawn';
    return Image.file(
      File('$folder/$name.jpg'),
      fit: BoxFit.cover,
      cacheWidth: 1920,
      excludeFromSemantics: true,
      // Without the wallpaper, the same two skies as plain colour.
      errorBuilder: (_, _, _) => DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: dawn ? const [Color(0xFF4C6190), Color(0xFFE9C3B8), Color(0xFF4D5F88)] : const [Color(0xFF0D1330), Color(0xFF2A3A63), Color(0xFF0F1736)],
          ),
        ),
      ),
    );
  }
}

/// How far the sun is up.
double dawnOf(Model m) => switch (m.screen) {
      Screen.done => 1,
      Screen.install || Screen.failed => m.percent / 100 * 0.9,
      _ => 0,
    };

class _Page extends StatelessWidget {
  const _Page({required this.m, required this.wallpapers, required this.palette});

  final Model m;
  final String wallpapers;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final still = MediaQuery.of(context).disableAnimations;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      final wide = w >= 1240;
      final side = w >= 1000 ? (wide ? 360.0 : 250.0) : 0.0;
      final margin = wide ? 72.0 : 32.0;
      final cardLeft = side == 0 ? 16.0 : margin + side + (wide ? 68 : 24);
      final cardWidth = (w - cardLeft - (wide ? 72 : 16)).clamp(0, 708).toDouble();
      final tall = h >= 760;
      final top = tall ? 92.0 : 68.0;
      // The title on the left stays white: it is on the darkened sky.
      final onSky = l.body.copyWith(color: const Color(0xFFF3F1F6), shadows: const [Shadow(color: Color(0x80101430), blurRadius: 12)]);
      return Stack(children: [
        Positioned.fill(child: _Sky(wallpapers, 'night')),
        Positioned.fill(
          child: AnimatedOpacity(
            key: const ValueKey('dawn'),
            opacity: dawnOf(m),
            duration: still ? Duration.zero : const Duration(milliseconds: 900),
            child: _Sky(wallpapers, 'dawn'),
          ),
        ),
        const Positioned.fill(
          child: DecoratedBox(decoration: BoxDecoration(gradient: LinearGradient(stops: [0, 0.55, 1], colors: [Color(0xB3141836), Color(0x33141836), Color(0x00141836)]))),
        ),
        const Positioned.fill(child: WindowDragArea()),
        Positioned(
          left: 16,
          top: 16,
          child: Glass(
            radius: 21,
            child: SizedBox(
              height: 42,
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                const SizedBox(width: 8),
                ExcludeFocus(
                  child: WindowDots(palette: palette, onClose: m.screen == Screen.install ? () {} : null),
                ),
                const SizedBox(width: 6),
                Icon(Icons.local_fire_department_outlined, size: 19, color: l.accentInk),
                const SizedBox(width: 8),
                Text(appName, style: l.strong),
                const SizedBox(width: 18),
              ]),
            ),
          ),
        ),
        Positioned(
          right: 16,
          top: 16,
          child: Glass(
            radius: 21,
            child: Container(
              height: 42,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                if (m.machine.network.isNotEmpty) ...[
                  ConstrainedBox(constraints: const BoxConstraints(maxWidth: 260), child: Text(m.machine.network, style: l.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 16),
                ],
                Text(m.machine.power, style: l.body),
              ]),
            ),
          ),
        ),
        if (side > 0) ...[
          Positioned(
            left: margin,
            top: tall ? 150 : 96,
            width: side,
            child: IgnorePointer(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Semantics(
                  header: true,
                  child: Text(heads[m.screen]!,
                      style: onSky.copyWith(fontSize: wide ? 46 : 32, height: 1.08, letterSpacing: wide ? -1.4 : -0.9, fontVariations: const [FontVariation('wght', 300)])),
                ),
                const SizedBox(height: 20),
                Text(leadOf(m), style: onSky.copyWith(fontSize: wide ? 16 : 14.5, height: 1.55, color: const Color(0xFFECEAF3))),
              ]),
            ),
          ),
          Positioned(
            left: margin,
            bottom: tall ? 64 : 24,
            width: side,
            child: IgnorePointer(
              child: Semantics(
                label: 'Step ${m.step + 1} of 6: ${stepNames[m.step]}',
                child: ExcludeSemantics(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      for (var i = 0; i < stepNames.length; i++) ...[
                        if (i > 0) const SizedBox(width: 6),
                        Expanded(
                          child: Container(height: 4, decoration: BoxDecoration(color: i <= m.step ? Look.peach : const Color(0x40FFFFFF), borderRadius: BorderRadius.circular(2))),
                        ),
                      ],
                    ]),
                    const SizedBox(height: 10),
                    Text(stepNames[m.step], style: onSky.copyWith(fontVariations: const [FontVariation('wght', 600)])),
                  ]),
                ),
              ),
            ),
          ),
        ],
        Positioned(
          left: cardLeft,
          top: top,
          width: cardWidth,
          height: h - top - (tall ? 64 : 16),
          child: Glass(radius: 28, padding: EdgeInsets.fromLTRB(tall ? 25 : 17, tall ? 25 : 17, tall ? 20 : 12, tall ? 25 : 17), child: _Card(m, title: side == 0 ? heads[m.screen] : null)),
        ),
      ]);
    });
  }
}

class _Card extends StatelessWidget {
  const _Card(this.m, {this.title});

  final Model m;

  /// Shown in the card when there is no room beside it.
  final String? title;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final content = switch (m.screen) {
      Screen.welcome => welcome(context, m),
      Screen.disk => diskScreen(context, m),
      Screen.partitions => partitions(context, m),
      Screen.you => you(context, m),
      Screen.check => check(context, m),
      Screen.done => done(context, m),
      Screen.failed => failed(context, m),
      Screen.install => const <Widget>[],
    };
    final nextText = switch (m.screen) {
      Screen.check => m.summary?['button'] as String? ?? 'Install',
      Screen.done || Screen.failed => 'Restart',
      _ => 'Next',
    };
    return FocusTraversalGroup(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (title != null) ...[Padding(padding: const EdgeInsets.all(3), child: Text(title!, style: l.strong.copyWith(fontSize: 22))), const SizedBox(height: 9)],
        Expanded(
          child: m.screen == Screen.install
              ? LayoutBuilder(
                  builder: (context, box) => SingleChildScrollView(
                    child: ConstrainedBox(constraints: BoxConstraints(minHeight: box.maxHeight), child: SizedBox(height: box.maxHeight < 300 ? 300 : box.maxHeight, child: Installing(m))),
                  ),
                )
              // A new screen starts at its top, with fresh fields.
              : _Scrolled(key: ValueKey(m.screen), children: content),
        ),
        if (pinned(context, m) case final tick?) Padding(padding: const EdgeInsets.only(top: 8, left: 3, right: 3), child: tick),
        const SizedBox(height: 13),
        Padding(
          padding: const EdgeInsets.fromLTRB(3, 0, 8, 3),
          child: Row(children: [
            if (m.canBack) ...[Btn('Back', onTap: m.back), const SizedBox(width: 12)],
            Expanded(child: Text(m.screen == Screen.install ? 'Please don’t turn off the computer.' : '', style: l.small)),
            if (m.screen != Screen.install) Btn(nextText, kind: Kind.primary, onTap: m.canNext ? m.next : null),
          ]),
        ),
      ]),
    );
  }
}

/// The card's content, with a scroll bar in sight whenever there is more than
/// fits.
class _Scrolled extends StatefulWidget {
  const _Scrolled({super.key, required this.children});

  final List<Widget> children;

  @override
  State<_Scrolled> createState() => _ScrolledState();
}

class _ScrolledState extends State<_Scrolled> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RawScrollbar(
        controller: _scroll,
        thumbVisibility: true,
        thickness: 4,
        radius: const Radius.circular(2),
        thumbColor: Look.of(context).ink.withValues(alpha: 0.35),
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.fromLTRB(3, 3, 8, 3),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: widget.children),
          ),
        ),
      );
}
