// The frame every screen sits in: the pills along the top, the title and the
// steps on the left, the screen's card on the right
// (docs/design/crucible/Main.dc.html), all from the desktop's theme. The sun is
// the desktop's own Still Water wallpaper, which comes up as the install goes
// on. Sizes are the design's at 1280×800 and give way down to 1024×600.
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

  /// Where the Still Water wallpaper's pictures are (night, dawn, day).
  final String? wallpapers;

  /// Reduced motion, forced (tests).
  final bool? still;

  @override
  State<CrucibleApp> createState() => _CrucibleAppState();
}

class _CrucibleAppState extends State<CrucibleApp> {
  late ForgePalette _p = widget.palette ?? ForgePalette.current();
  Timer? _themePoll;
  String _clock = _clockText(DateTime.now());
  Screen? _shown;

  Model get m => widget.model;

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
    if (widget.palette == null) {
      _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
        final p = ForgePalette.current();
        // Follows theme.json as the other apps do; the clock moves with it.
        final now = _clockText(DateTime.now());
        if (p.theme.toJson().toString() != _p.theme.toJson().toString() || now != _clock) setState(() {
          _p = p;
          _clock = now;
        });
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
      color: Colors.transparent,
      theme: _p.materialTheme(),
      builder: (context, child) {
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: media.copyWith(
            disableAnimations: widget.still ?? (media.disableAnimations || !_p.motion),
            textScaler: m.largeText ? const TextScaler.linear(1.25) : null,
          ),
          child: Look(palette: _p, child: child!),
        );
      },
      home: Scaffold(
        backgroundColor: Colors.transparent,
        body: CallbackShortcuts(
          bindings: {const SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true): () => m.canBack ? m.back() : null},
          child: _Page(m: m, clock: _clock, wallpapers: widget.wallpapers ?? Platform.environment['CRUCIBLE_WALLPAPERS'] ?? '/usr/share/wallpapers/ForgeStillWater/contents/times'),
        ),
      ),
    );
  }
}

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String _clockText(DateTime t) => '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}   ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

/// One time of the desktop's wallpaper; nothing if it isn't there.
class _Sky extends StatelessWidget {
  const _Sky(this.folder, this.name);

  final String folder, name;

  @override
  Widget build(BuildContext context) =>
      Image.file(File('$folder/$name.jpg'), fit: BoxFit.cover, cacheWidth: 1920, excludeFromSemantics: true, errorBuilder: (_, _, _) => const SizedBox.shrink());
}

/// How far the sun is up.
double dawnOf(Model m) => switch (m.screen) {
      Screen.done => 1,
      Screen.install || Screen.failed => m.percent / 100 * 0.9,
      _ => 0,
    };

/// A small piece of the top edge.
class _Pill extends StatelessWidget {
  const _Pill({required this.children, this.padding = const EdgeInsets.symmetric(horizontal: 16)});

  final List<Widget> children;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Container(
        height: 36,
        padding: padding,
        decoration: BoxDecoration(color: Look.of(context).fill, borderRadius: BorderRadius.circular(18)),
        child: Row(mainAxisSize: MainAxisSize.min, children: children),
      );
}

/// The six steps and where this is among them.
class _Steps extends StatelessWidget {
  const _Steps(this.names, this.at, {required this.roomy});

  final List<String> names;
  final int at;
  final bool roomy;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    return Semantics(
      label: 'Step ${at + 1} of ${names.length}: ${names[at]}',
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(color: l.fill, borderRadius: BorderRadius.circular(l.radius)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            for (var i = 0; i < names.length; i++)
              Container(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: roomy ? 6 : 2),
                decoration: BoxDecoration(color: i == at ? l.selected : Colors.transparent, borderRadius: BorderRadius.circular(11)),
                child: Row(children: [
                  Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: i <= at ? l.accent : l.wash(0.22))),
                  const SizedBox(width: 12),
                  Expanded(child: Text(names[i], maxLines: 1, overflow: TextOverflow.ellipsis, style: i == at ? l.strong : l.body.copyWith(color: i < at ? l.ink : l.dim))),
                ]),
              ),
          ]),
        ),
      ),
    );
  }
}

class _Page extends StatelessWidget {
  const _Page({required this.m, required this.clock, required this.wallpapers});

  final Model m;
  final String clock, wallpapers;

  @override
  Widget build(BuildContext context) {
    final l = Look.of(context);
    final p = l.palette;
    final still = MediaQuery.of(context).disableAnimations;
    // Night turning to dawn in the dark theme, dawn to day in the light one,
    // so that the ink stays readable over it.
    final (before, after) = p.dark ? ('night', 'dawn') : ('dawn', 'day');
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth, h = box.maxHeight;
      final wide = w >= 1240;
      final side = w >= 1000 ? (wide ? 350.0 : 260.0) : 0.0;
      final margin = wide ? 56.0 : 28.0;
      final cardLeft = side == 0 ? 16.0 : margin + side + (wide ? 50 : 24);
      final cardWidth = (w - cardLeft - (wide ? 28 : 16)).clamp(0, 800).toDouble();
      final tall = h >= 760;
      final top = tall ? 64.0 : 54.0;
      final bottom = tall ? 28.0 : 12.0;
      return Stack(children: [
        // Under Hearth the glass, and the wallpaper through it, are the
        // compositor's. Elsewhere the app brings the same wallpaper under it.
        if (!ForgePalette.onForgeGlass) Positioned.fill(child: _Sky(wallpapers, before)),
        Positioned.fill(
          child: AnimatedOpacity(
            key: const ValueKey('dawn'),
            opacity: dawnOf(m),
            duration: still ? Duration.zero : const Duration(milliseconds: 900),
            child: _Sky(wallpapers, after),
          ),
        ),
        Positioned.fill(child: ColoredBox(color: p.window)),
        const Positioned(left: 0, right: 0, top: 0, height: 56, child: WindowDragArea()),
        Positioned(
          left: 14,
          top: 12,
          child: _Pill(padding: const EdgeInsets.only(left: 6, right: 16), children: [
            WindowDots(palette: p, onClose: m.screen == Screen.install ? () {} : null),
            const SizedBox(width: 10),
            Text(appName, style: l.strong),
          ]),
        ),
        if (w >= 900) Positioned(left: 0, right: 0, top: 12, child: Center(child: _Pill(children: [Text(clock, style: l.body)]))),
        Positioned(
          right: 14,
          top: 12,
          child: _Pill(children: [
            if (m.machine.network.isNotEmpty) ...[
              ConstrainedBox(constraints: const BoxConstraints(maxWidth: 220), child: Text(m.machine.network, style: l.body, maxLines: 1, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 14),
            ],
            Text(m.machine.power, style: l.body),
          ]),
        ),
        if (side > 0) ...[
          Positioned(
            left: margin,
            top: tall ? 128 : 78,
            width: side,
            bottom: bottom,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: IgnorePointer(
                  child: SingleChildScrollView(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Semantics(
                        header: true,
                        child: Text(headOf(m),
                            style: l.body.copyWith(fontSize: wide && tall ? 44 : 30, height: 1.1, letterSpacing: -1, fontVariations: const [FontVariation('wght', 300)])),
                      ),
                      SizedBox(height: tall ? 18 : 10),
                      Text(leadOf(m), style: l.body.copyWith(fontSize: tall ? 16 : 14, height: 1.5)),
                    ]),
                  ),
                ),
              ),
              if (m.screen != Screen.start) ...[
                const SizedBox(height: 8),
                SizedBox(width: side.clamp(0, 300).toDouble(), child: _Steps(stepNames(m), m.step, roomy: tall)),
              ],
            ]),
          ),
        ],
        Positioned(
          left: cardLeft,
          top: top,
          width: cardWidth,
          height: h - top - bottom,
          child: Material(type: MaterialType.transparency, child: _Card(m, title: side == 0 ? headOf(m) : null)),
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
      Screen.start => start(context, m),
      Screen.welcome => welcome(context, m),
      Screen.disk => diskScreen(context, m),
      Screen.partitions => partitions(context, m),
      Screen.you => you(context, m),
      Screen.programs => programs(context, m),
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
            if (m.screen != Screen.install && m.screen != Screen.start) Btn(nextText, primary: true, onTap: m.canNext ? m.next : null),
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
        thumbColor: Look.of(context).wash(0.35),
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
