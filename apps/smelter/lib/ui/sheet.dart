// The first-open sheet (docs/design/setup-permissions/NewApp.dc.html): what
// the file is and where it came from, then Contained or Full access.
part of 'app.dart';

/// "today", "yesterday" or "on 12 Dec".
String _when(String iso, DateTime now) {
  final d = DateTime.tryParse(iso);
  if (d == null) return '';
  final days = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inHours / 24;
  if (days < 0.5) return ' today';
  if (days < 1.5) return ' yesterday';
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  return ' on ${d.day} ${months[d.month - 1]}${d.year == now.year ? '' : ' ${d.year}'}';
}

String _cameFrom(Manifest m) {
  final host = Uri.tryParse(m.about['from'] ?? '')?.host ?? '';
  final when = _when(m.about['date'] ?? '', DateTime.now());
  final how = host.isEmpty ? 'You added it from a file$when' : 'You downloaded it from ${clean(host, 80)}$when';
  return '$how. Nobody has checked this copy.';
}

class _Sheet extends StatefulWidget {
  const _Sheet(this.c, this.p, this.attempt, {super.key});
  final Controller c;
  final ForgePalette p;

  /// Counts the tries: each gets a new, empty password field.
  final int attempt;

  @override
  State<_Sheet> createState() => _SheetState();
}

class _SheetState extends State<_Sheet> {
  bool full = false;
  final give = <String>{};

  /// Thrown away after every attempt, with whatever it could undo back to.
  var password = TextEditingController();
  final field = FocusNode(debugLabel: 'password');

  Controller get c => widget.c;
  ForgePalette get p => widget.p;
  StillWater get s => StillWater.of(p);

  @override
  void didUpdateWidget(_Sheet old) {
    super.didUpdateWidget(old);
    if (old.attempt == widget.attempt) return;
    final spent = password..clear();
    password = TextEditingController();
    WidgetsBinding.instance.addPostFrameCallback((_) => spent.dispose());
    _toField();
  }

  /// `autofocus` alone takes no focus from whatever was just clicked.
  void _toField() => WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !full) return;
        field.requestFocus();
        // In a narrow window the field can be below what is shown.
        final here = field.context;
        if (here != null) Scrollable.ensureVisible(here, alignment: 0.8);
      });

  @override
  void dispose() {
    password.clear();
    password.dispose();
    field.dispose();
    super.dispose();
  }

  bool get _can => !c.deciding && !c.blocked && (!full || password.text.isNotEmpty);

  void _go() {
    if (!_can) return;
    Uint8List? secret;
    if (full) {
      secret = utf8.encode(password.text);
      password.clear();
    }
    c.decide(full: full, give: full ? const {} : {...give}, password: secret);
  }

  @override
  Widget build(BuildContext context) {
    final m = c.asking!;
    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= 700 && box.maxHeight >= 520;
      final about = _about(m, wide);
      final choices = _choices(m);
      if (!wide) {
        return Column(children: [
          Expanded(child: _Scrolled(children: [about, const SizedBox(height: 20), ...choices])),
          Padding(padding: const EdgeInsets.fromLTRB(24, 4, 24, 16), child: _buttons(m)),
        ]);
      }
      return Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980, maxHeight: 680),
          child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Container(
              width: box.maxWidth >= 900 ? 360 : 300,
              margin: const EdgeInsets.fromLTRB(12, 0, 0, 12),
              padding: const EdgeInsets.fromLTRB(32, 32, 32, 28),
              decoration: BoxDecoration(color: p.sidebar, borderRadius: BorderRadius.circular(24)),
              child: about,
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 4, 28, 24),
                child: Column(children: [
                  Expanded(child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: choices))),
                  const SizedBox(height: 12),
                  _buttons(m),
                ]),
              ),
            ),
          ]),
        ),
      );
    });
  }

  Widget _about(Manifest m, bool wide) {
    final path = m.about['path'] ?? '';
    final size = int.tryParse(m.about['size'] ?? '') ?? 0;
    Widget fact(String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 72, child: Text(label, style: s.small)),
            Expanded(child: Text(value, style: s.body)),
          ]),
        );
    final top = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      _AppTile(palette: p, name: m.name, icon: m.icon, size: 84),
      const SizedBox(height: 22),
      Semantics(
        header: true,
        child: Text('Open ${clean(m.name, 60)} for the first time?',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: weighted(500, size: wide ? 34 : 26, color: s.ink, height: 1.12, letterSpacing: -0.6)),
      ),
      const SizedBox(height: 10),
      Text(_cameFrom(m), style: s.body),
    ]);
    final facts = Column(mainAxisSize: MainAxisSize.min, children: [
      if (path.isNotEmpty) fact('File', clean(path.split('/').last, 120)),
      if (size > 0) fact('Size', sizeText(size)),
      fact('Maker', m.about['signed'] == 'yes' ? 'Signed, but not checked' : (m.format == 'appimage' ? 'Not signed' : 'Not checked')),
    ]);
    if (!wide) return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [top, const SizedBox(height: 8), facts]);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Expanded(child: SingleChildScrollView(child: top)),
      facts,
    ]);
  }

  List<Widget> _choices(Manifest m) {
    final folder = c.folder;
    final folderName = '${folder[0].toUpperCase()}${folder.substring(1)}';
    final wont = [
      for (final w in (m.about['wont'] ?? '').split(','))
        ?switch (w) {
          'etc' => 'It came with files for /etc, which were not installed.',
          'var' => 'It came with files for /var, which were not installed.',
          'multiarch' => 'Some of its libraries are in a folder this system does not search.',
          'unknown' => 'Anything it had for /etc or /var was not installed.',
          _ => null,
        },
    ];
    return [
      if (wont.isNotEmpty) ...[
        Container(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 12),
          decoration: BoxDecoration(color: s.fill, borderRadius: BorderRadius.circular(16)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('It may not start, or not fully work', style: s.strong),
            for (final line in wont) ...[const SizedBox(height: 4), Text(line, style: s.small)],
            const SizedBox(height: 4),
            Text('Full access does not add what is missing.', style: s.small),
          ]),
        ),
        const SizedBox(height: 12),
      ],
      _Option(
        palette: p,
        title: 'Contained',
        text: 'Its own box, with its own files. It gets nothing of yours unless you allow it.',
        on: !full,
        onTap: !c.deciding ? () => setState(() => full = false) : null,
      ),
      const SizedBox(height: 12),
      _Option(
        palette: p,
        title: 'Full access',
        text: 'Runs outside the box, as you. Needs your password.',
        on: full,
        onTap: c.deciding
            ? null
            : () {
                setState(() => full = true);
                _toField();
              },
      ),
      const SizedBox(height: 16),
      if (!full) ...[
        Text('To begin with, ${clean(m.name, 40)} may', style: weighted(650, size: 15, color: s.ink)),
        const SizedBox(height: 8),
        for (final (id, title, text) in [
          ('network', 'Use the internet', 'Off is safer. Turn it on if it has to go online.'),
          ('files', 'Open and save in $folderName', 'It can read, change and delete what is there.'),
          ('notifications', 'Send notifications', 'Shown with its name.'),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _Ring(palette: p, child: Material(
              color: s.fill,
              borderRadius: BorderRadius.circular(16),
              clipBehavior: Clip.antiAlias,
              child: CheckboxListTile(
                key: ValueKey('give-$id'),
                controlAffinity: ListTileControlAffinity.leading,
                visualDensity: const VisualDensity(vertical: -3),
                activeColor: p.accent,
                checkColor: p.onAccent,
                value: give.contains(id),
                onChanged: c.deciding ? null : (v) => setState(() => v! ? give.add(id) : give.remove(id)),
                title: Text(title, style: s.strong),
                subtitle: Text(text, style: s.small),
              ),
            )),
          ),
      ] else ...[
        Container(
          padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
          decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(20)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${clean(m.name, 40)} could do anything you can', style: weighted(700, size: 17, color: p.onAccent)),
            const SizedBox(height: 4),
            Text(
                'Read and delete your files, use your camera, microphone and screen, see passwords you copy, and '
                'use the internet. You can put it back in its box later, but that can\'t undo what it did.',
                style: weighted(500, size: 14, color: p.onAccent, height: 1.45)),
          ]),
        ),
        if (m.format != 'appimage') ...[
          const SizedBox(height: 10),
          // Nothing can gain rights under the overlay it runs in.
          Text('Anything in it that asks for the administrator password will not work.', style: s.small),
        ],
        const SizedBox(height: 14),
        Text('Your password', style: s.strong),
        const SizedBox(height: 8),
        TextField(
          key: ValueKey('password-${widget.attempt}'),
          controller: password,
          focusNode: field,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          readOnly: c.deciding,
          onChanged: (_) => setState(() {}),
          // Enter must not drop the focus, or Escape stops being heard.
          onEditingComplete: () {},
          onSubmitted: (_) => _go(),
        ),
      ],
    ];
  }

  /// The status sits between the buttons, as designed, and everything wraps
  /// rather than overflows with large text or a narrow window.
  Widget _buttons(Manifest m) => SizedBox(
        width: double.infinity,
        child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [
              _Ring(palette: p, child: _big('Move to trash', c.deciding ? null : c.trash)),
              if (c.sheetProblem.isNotEmpty)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 200),
                  child: Semantics(
                      liveRegion: true,
                      child: Text(c.sheetProblem, textAlign: TextAlign.center, style: s.small.copyWith(color: s.ink))),
                ),
              _Ring(palette: p, child: _big(full ? 'Open with full access' : 'Open contained', _can ? _go : null, filled: true)),
            ]),
      );

  Widget _big(String label, VoidCallback? onTap, {bool filled = false}) => FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          minimumSize: const Size(0, 46),
          padding: const EdgeInsets.symmetric(horizontal: 20),
          backgroundColor: filled ? p.accent : s.selected,
          foregroundColor: filled ? p.onAccent : s.ink,
          disabledBackgroundColor: (filled ? p.accent : s.selected).withValues(alpha: filled ? 0.45 : 0.08),
          disabledForegroundColor: (filled ? p.onAccent : s.ink).withValues(alpha: 0.7),
          textStyle: weighted(650, size: 14),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
          elevation: 0,
        ),
        child: Text(label),
      );
}

/// One of the two cards: a radio button the size of its words.
class _Option extends StatelessWidget {
  const _Option({required this.palette, required this.title, required this.text, required this.on, required this.onTap});
  final ForgePalette palette;
  final String title, text;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final s = StillWater.of(palette);
    return _Ring(palette: palette, child: Semantics(
      button: true,
      selected: on,
      enabled: onTap != null,
      inMutuallyExclusiveGroup: true,
      child: Material(
          color: on ? s.selected : s.fill,
          shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
              side: BorderSide(color: on ? palette.accent : Colors.transparent, width: 1.5)),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            focusColor: palette.accent.withValues(alpha: 0.22),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 15),
              child: Row(children: [
                Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(color: on ? palette.accent : s.ink.withValues(alpha: 0.5), width: on ? 6 : 2)),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(title, style: weighted(650, size: 16.5, color: onTap == null && !on ? s.dim : s.ink)),
                    const SizedBox(height: 2),
                    Text(text, style: s.small),
                  ]),
                ),
              ]),
            ),
          ),
        ),
    ));
  }
}

/// A clear ring around whatever the keyboard is on.
class _Ring extends StatefulWidget {
  const _Ring({required this.palette, required this.child});
  final ForgePalette palette;
  final Widget child;

  @override
  State<_Ring> createState() => _RingState();
}

class _RingState extends State<_Ring> {
  bool _focus = false;

  @override
  Widget build(BuildContext context) => Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (f) => setState(() => _focus = f && FocusManager.instance.highlightMode == FocusHighlightMode.traditional),
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: _focus ? widget.palette.text : Colors.transparent, width: 2),
          ),
          child: widget.child,
        ),
      );
}
