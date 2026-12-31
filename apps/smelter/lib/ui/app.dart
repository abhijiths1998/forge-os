// The window: home (drop a file, what is installed), the package's page,
// progress, and what came of it.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart'; // ignore: deprecated_member_use
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../core/base.dart';
import '../core/inspect.dart';
import '../core/install.dart';
import 'controller.dart';

part 'sheet.dart';

class SmelterApp extends StatelessWidget {
  const SmelterApp({super.key, required this.controller, required this.palette});

  final Controller controller;
  final ForgePalette palette;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Smelter',
        debugShowCheckedModeBanner: false,
        theme: palette.materialTheme(),
        home: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): controller.back,
            const SingleActivator(LogicalKeyboardKey.keyO, control: true): controller.chooseFile,
            const SingleActivator(LogicalKeyboardKey.keyW, control: true): () => windowChrome('close'),
          },
          child: Focus(
            autofocus: true,
            child: Scaffold(
              backgroundColor: palette.window,
              body: ListenableBuilder(listenable: controller, builder: (context, _) => _Page(controller, palette)),
            ),
          ),
        ),
      );
}

class _Page extends StatelessWidget {
  const _Page(this.c, this.p);
  final Controller c;
  final ForgePalette p;

  TextStyle get body => TextStyle(fontSize: 13.5, color: p.text, height: 1.4, fontWeight: FontWeight.w500);
  TextStyle get small => TextStyle(fontSize: 12.5, color: p.dimText, height: 1.4);
  TextStyle get title => TextStyle(fontSize: 20, color: p.text, fontWeight: FontWeight.w700, height: 1.25);

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      WindowBar(palette: p, title: 'Smelter', trailing: [
        if (c.stage != Stage.home && c.stage != Stage.working)
          IconButton(
              tooltip: 'Home (Esc)', iconSize: 18, color: p.dimText, onPressed: c.home, icon: const Icon(Icons.home_rounded)),
      ]),
      Expanded(
        child: switch (c.stage) {
          Stage.home => _home(context),
          Stage.reading => _centre([
              _spinner(context),
              const SizedBox(height: 16),
              Text('Reading ${clean(c.doing, 80)}', style: body),
              Text('Nothing in it is run.', style: small),
            ]),
          Stage.package => _package(context),
          Stage.working => _working(context),
          Stage.done => _done(context),
          Stage.sheet => _Sheet(c, p, c.attempt, key: ValueKey(c.asking!.id)),
          Stage.failed => _centre([
              Icon(Icons.error_outline_rounded, size: 44, color: p.negative),
              const SizedBox(height: 12),
              Text('That did not work', style: title),
              const SizedBox(height: 8),
              SelectableText(c.error, style: body, textAlign: TextAlign.center),
              const SizedBox(height: 20),
              _Button(palette: p, label: 'Back', filled: true, onTap: c.back),
            ]),
        },
      ),
    ]);
  }

  Widget _centre(List<Widget> children) => Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(32),
          child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Column(mainAxisSize: MainAxisSize.min, children: children)),
        ),
      );

  Widget _spinner(BuildContext context) => MediaQuery.disableAnimationsOf(context) || !p.motion
      ? Icon(Icons.hourglass_top_rounded, size: 32, color: p.accent)
      : SizedBox(width: 32, height: 32, child: CircularProgressIndicator(strokeWidth: 3, color: p.accent));

  Widget _column(List<Widget> children) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          // The bar stays visible: a long page must say there is more below.
          child: _Scrolled(children: children),
        ),
      );

  Widget _card(Widget child, {Color? color}) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: color ?? p.card, borderRadius: BorderRadius.circular(16)),
        child: child,
      );

  Widget _tile(String name, Object? icon, double size) => _AppTile(palette: p, name: name, icon: icon, size: size);

  // --- Home

  Widget _home(BuildContext context) => _column([
        if (c.note.isNotEmpty) _card(Text(c.note, style: body), color: p.selected),
        for (final l in c.leftovers) _leftover(l),
        _card(Padding(
          padding: const EdgeInsets.symmetric(vertical: 28),
          child: Column(children: [
            Icon(Icons.move_to_inbox_rounded, size: 40, color: p.accent),
            const SizedBox(height: 10),
            Text('Drop a package here', style: title),
            const SizedBox(height: 4),
            Text('AppImage, Flatpak, Arch, Debian, RPM, Windows and Android', style: small, textAlign: TextAlign.center),
            const SizedBox(height: 18),
            _Button(
                palette: p, label: 'Open a file…', icon: Icons.folder_open_rounded, filled: true, onTap: c.chooseFile),
          ]),
        )),
        SectionLabel('Installed with Smelter', palette: p),
        if (c.installed.isEmpty)
          Text('Nothing yet. What you install here is listed, so you can take it out again.', style: small),
        for (final m in c.installed) _row(context, m),
      ]);

  /// Offered apart from the removal, and nothing happens to it unless asked.
  Widget _leftover(Leftover l) => _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('${l.name} left files in its box', style: title),
        const SizedBox(height: 4),
        Text(
            'What it saved or changed in the home folder of its own, settings included. It is kept unless you '
            'delete it, and deleting cannot be undone.',
            style: body),
        const SizedBox(height: 4),
        SelectableText(_short(l.path), style: small),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _Button(palette: p, label: 'Keep them', filled: true, onTap: () => c.keepLeftover(l)),
          _Button(palette: p, label: 'Delete them', onTap: () => c.deleteLeftover(l)),
        ]),
      ]));

  Widget _row(BuildContext context, Manifest m) => _card(Row(children: [
        _tile(m.name, m.icon, 36),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(m.name, style: body, overflow: TextOverflow.ellipsis),
            Text(
                [
                  Format.values.where((f) => f.name == m.format).firstOrNull?.label ?? 'Arch repositories',
                  if (m.version.isNotEmpty) m.version,
                ].join(' · '),
                style: small,
                overflow: TextOverflow.ellipsis),
          ]),
        ),
        const SizedBox(width: 8),
        if (m.launch.isNotEmpty) _Button(palette: p, label: 'Open', onTap: () => c.open(m)),
        const SizedBox(width: 8),
        Tooltip(
          message: m.keep,
          child: _Button(palette: p, label: 'Remove', onTap: m.removable ? () => _confirmRemove(context, m) : null),
        ),
      ]));

  Future<void> _confirmRemove(BuildContext context, Manifest m) async {
    // A box's own files are offered afterwards, once it is known they are there.
    final hasData = m.system == 'flatpak' || m.env.containsKey('WINEPREFIX');
    var data = false;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, set) => AlertDialog(
          backgroundColor: p.surface,
          title: Text('Remove ${m.name}?', style: title),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                m.system == 'pacman'
                    ? 'You will be asked for your password. Dependencies it brought stay installed.'
                    : 'Takes out what was added. Your documents stay.',
                style: body),
            if (hasData)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: data,
                onChanged: (v) => set(() => data = v ?? false),
                title: Text('Also delete its data and saved files', style: body),
              ),
          ]),
          actions: [
            TextButton(autofocus: true, onPressed: () => Navigator.pop(context, false), child: const Text('Keep it')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remove')),
          ],
        ),
      ),
    );
    if (yes == true) await c.remove(m, deleteData: data);
  }

  // --- The package

  Widget _header(Info i) => Row(children: [
        _tile(i.name, i.icon, 64),
        const SizedBox(width: 16),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(i.name, style: title, maxLines: 2, overflow: TextOverflow.ellipsis),
            Text(
                [
                  i.format.label,
                  if (i.version.isNotEmpty) i.version,
                  sizeText(i.fileSize),
                  if (i.installedSize > i.fileSize) '${sizeText(i.installedSize)} unpacked',
                ].join(' · '),
                style: small),
            if (i.description.isNotEmpty)
              Text(i.description, style: small, maxLines: 2, overflow: TextOverflow.ellipsis),
          ]),
        ),
      ]);

  String _short(String path) {
    final home = c.env.vars['HOME'];
    return home != null && path.startsWith('$home/') ? '~${path.substring(home.length)}' : path;
  }

  Widget _fact(String label, String value) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          SizedBox(width: 92, child: Text(label, style: small)),
          Expanded(child: SelectableText(value, style: body)),
        ]),
      );

  Widget _bullets(List<String> lines, IconData icon, Color color) => Column(children: [
        for (final line in lines)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 16, color: color)),
              const SizedBox(width: 10),
              Expanded(child: Text(line, style: body)),
            ]),
          ),
      ]);

  Widget _more(String label, String text) => Theme(
        data: ThemeData(brightness: p.dark ? Brightness.dark : Brightness.light, dividerColor: Colors.transparent),
        child: Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(16)),
          child: Material(
            type: MaterialType.transparency,
            child: ExpansionTile(
              title: Text(label, style: body),
              iconColor: p.text,
              collapsedIconColor: p.dimText,
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
              expandedAlignment: Alignment.topLeft,
              children: [
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 180),
                  child: SingleChildScrollView(
                      child: SelectableText(text,
                          style: TextStyle(fontFamily: 'monospace', fontSize: 11.5, color: p.text, height: 1.4))),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _package(BuildContext context) {
    final i = c.info!;
    final better = [...i.alternatives, ...?c.aur];
    final foreign = i.format == Format.deb || i.format == Format.rpm;
    return Column(children: [
      Expanded(
        child: _column([
          _header(i),
          const SizedBox(height: 16),
          if (i.refusal.isNotEmpty)
            _card(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(
                      i.needs.isNotEmpty
                          ? 'Wine is needed first'
                          : foreign
                              ? 'This file cannot be installed here'
                              : 'Smelter cannot install this',
                      style: body.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  _bullets([i.refusal], Icons.block_rounded, p.negative),
                ]),
                color: p.negative.withValues(alpha: 0.16)),
          if (i.powers.isNotEmpty)
            _card(
                Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('What it can change on this computer', style: body.copyWith(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 6),
                  _bullets(i.powers, Icons.shield_outlined, p.negative),
                ]),
                color: p.negative.withValues(alpha: 0.16)),
          if (foreign) _better(i, better),
          if (i.steps.isNotEmpty && i.installable)
            _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(better.isEmpty ? 'What will happen' : 'If you use this file instead',
                  style: body.copyWith(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              _bullets(i.steps, Icons.arrow_forward_rounded, p.accent),
            ])),
          if (i.replaces.isNotEmpty)
            _card(_bullets([i.replaces], Icons.swap_horiz_rounded, p.negative), color: p.negative.withValues(alpha: 0.16)),
          if (i.warnings.isNotEmpty && i.installable)
            _card(_bullets(i.warnings, Icons.warning_amber_rounded, p.negative)),
          _card(Column(children: [
            _fact('Came from', i.origin ?? 'Not recorded'),
            if (i.format != Format.unknown && i.format != Format.dmg && i.format != Format.macpkg)
              _fact('Signature', i.signature),
            _fact('File', clean(_short(i.path), 300)),
          ])),
          if (i.script.isNotEmpty) _more('Install script (${'\n'.allMatches(i.script).length + 1} lines, runs as administrator)', i.script),
          if (i.files.isNotEmpty)
            _more('Files it contains (${i.fileCount})',
                '${i.files.take(500).join('\n')}${i.fileCount > 500 ? '\n…' : ''}'),
        ]),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 592),
          child: Row(children: [
            Expanded(child: Text(c.note, style: small)),
            _Button(palette: p, label: i.installable ? 'Cancel' : 'Close', onTap: c.home),
            if (i.needs.isNotEmpty) ...[
              const SizedBox(width: 8),
              _Button(palette: p, label: 'Install Wine', filled: true, onTap: c.installNeeded),
            ],
            if (c.result != null && c.result!.launch.isNotEmpty) ...[
              const SizedBox(width: 8),
              _Button(palette: p, label: 'Open installed', onTap: () => c.open(c.result!)),
            ],
            for (final (n, choice) in i.choices.indexed.toList().reversed) ...[
              const SizedBox(width: 8),
              _Button(
                key: ValueKey('${i.path}-${choice.id}'),
                palette: p,
                label: choice.label,
                // Where there is a better source, that is the main button;
                // replacing something is never the easy one.
                filled: n == 0 && i.alternatives.isEmpty && i.replaces.isEmpty,
                onTap: () => c.install(choice.id),
              ),
            ],
          ]),
        ),
      ),
    ]);
  }

  Widget _better(Info i, List<Alternative> better) => _card(
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(better.isEmpty ? 'Not found in your package lists' : 'Better: get it made for this system',
              style: body.copyWith(fontWeight: FontWeight.w700)),
          const SizedBox(height: 4),
          Text(
              better.isEmpty
                  ? 'The Arch repositories and Flathub have nothing called ${i.package}.'
                  : 'It gets the right libraries and updates with the system.',
              style: small),
          for (final (n, a) in better.indexed)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(children: [
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(a.name, style: body),
                    Text(
                        [a.source, if (a.version.isNotEmpty) a.version, if (a.installed) 'already installed'].join(' · '),
                        style: small),
                  ]),
                ),
                if (a.kind == 'aur')
                  SelectableText('yay -S ${a.name}', style: body.copyWith(fontFamily: 'monospace'))
                else
                  _Button(palette: p, label: 'Install', filled: n == 0, onTap: () => c.installAlternative(a)),
              ]),
            ),
          const SizedBox(height: 12),
          if (c.aur == null)
            Row(children: [
              Expanded(child: Text('Checking the AUR sends the name "${i.package}" to aur.archlinux.org.', style: small)),
              const SizedBox(width: 8),
              _Button(
                  palette: p, label: c.askingAur ? 'Checking…' : 'Check the AUR', onTap: c.askingAur ? null : c.askTheAur),
            ])
          else if (c.aur!.isEmpty)
            Text('The AUR has no package called ${i.package}.', style: small),
        ]),
      );

  // --- Progress and after

  Widget _working(BuildContext context) => _centre([
        _spinner(context),
        const SizedBox(height: 16),
        Text(c.doing, style: title, textAlign: TextAlign.center),
        const SizedBox(height: 4),
        Semantics(liveRegion: true, child: Text(c.log.isEmpty ? 'Starting' : c.log.last, style: body, textAlign: TextAlign.center)),
        const SizedBox(height: 16),
        if (c.log.length > 1)
          Container(
            width: 480,
            height: 120,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: p.card, borderRadius: BorderRadius.circular(16)),
            child: SingleChildScrollView(
                reverse: true,
                child: Align(alignment: Alignment.topLeft, child: Text(c.log.join('\n'), style: small))),
          ),
      ]);

  Widget _done(BuildContext context) {
    final m = c.result!;
    return _centre([
      _tile(m.name, m.icon, 72),
      const SizedBox(height: 14),
      Text(c.started ? 'Opening ${m.name}' : '${m.name} is installed', style: title, textAlign: TextAlign.center),
      const SizedBox(height: 6),
      Text(
          m.system == 'waydroid' || m.launch.isNotEmpty
              ? 'You will find it in the launcher.'
              : 'It has no window of its own to open.',
          style: small),
      if (!m.removable) Text(m.keep, style: small, textAlign: TextAlign.center),
      if (c.note.isNotEmpty) Text(c.note, style: small, textAlign: TextAlign.center),
      const SizedBox(height: 22),
      Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
        if (m.launch.isNotEmpty && !c.started) _Button(palette: p, label: 'Open', filled: true, onTap: () => c.open(m)),
        if (m.removable) _Button(palette: p, label: 'Remove', onTap: () => _confirmRemove(context, m)),
        _Button(palette: p, label: 'Done', onTap: c.home),
      ]),
    ]);
  }
}

class _Scrolled extends StatefulWidget {
  const _Scrolled({required this.children});
  final List<Widget> children;

  @override
  State<_Scrolled> createState() => _ScrolledState();
}

class _ScrolledState extends State<_Scrolled> {
  final _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scrollbar(
        controller: _controller,
        thumbVisibility: true,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView(
              controller: _controller, padding: const EdgeInsets.fromLTRB(24, 8, 24, 24), children: widget.children),
        ),
      );
}

/// A [PillButton] with a visible keyboard focus ring.
class _Button extends StatefulWidget {
  const _Button({super.key, required this.palette, required this.label, required this.onTap, this.filled = false, this.icon});
  final IconData? icon;
  final ForgePalette palette;
  final String label;
  final VoidCallback? onTap;
  final bool filled;

  @override
  State<_Button> createState() => _ButtonState();
}

class _ButtonState extends State<_Button> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (f) => setState(() => _focus = f && FocusManager.instance.highlightMode == FocusHighlightMode.traditional),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: _focus ? widget.palette.text : Colors.transparent, width: 2),
          ),
          child: PillButton(
              palette: widget.palette, label: widget.label, icon: widget.icon, filled: widget.filled, onTap: widget.onTap),
        ),
      );
}

/// An app's picture, or its first letter.
class _AppTile extends StatelessWidget {
  const _AppTile({required this.palette, required this.name, required this.icon, required this.size});
  final ForgePalette palette;
  final String name;
  final Object? icon;
  final double size;

  /// The picture's own header says it is small enough to decode.
  bool _smallFile(String path) {
    try {
      final f = File(path).openSync();
      try {
        final length = f.lengthSync();
        return length <= 2 << 20 && smallPng(f.readSync(length));
      } finally {
        f.closeSync();
      }
    } on FileSystemException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final letter = Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(color: palette.selected, borderRadius: BorderRadius.circular(size / 4)),
      // "org.example.Game" is a G, not an O.
      child: Text(name.isEmpty ? '?' : (name.contains(' ') ? name : name.split('.').last).characters.firstOrNull?.toUpperCase() ?? '?',
          style: TextStyle(fontSize: size * 0.45, fontWeight: FontWeight.w700, color: palette.text)),
    );
    final image = switch (icon) {
      final Uint8List bytes when smallPng(bytes) => Image.memory(bytes,
          // Small icons are scaled up to the tile, not drawn as a speck.
          width: size, height: size, fit: BoxFit.contain, cacheWidth: (size * 2).round(), errorBuilder: (_, _, _) => letter),
      final String path when path.endsWith('.png') && _smallFile(path) => Image.file(File(path),
          width: size, height: size, fit: BoxFit.contain, cacheWidth: (size * 2).round(), errorBuilder: (_, _, _) => letter),
      _ => null,
    };
    return image ?? letter;
  }
}
