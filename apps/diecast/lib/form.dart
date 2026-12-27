// The form for a new app, and for editing one.
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'core/site.dart';
import 'core/store.dart';
import 'core/urls.dart';
import 'looking.dart';
import 'parts.dart';

/// Offered by name; nothing is asked of them until one is chosen.
const suggestions = [
  ('Gmail', 'https://mail.google.com/'),
  ('Google Calendar', 'https://calendar.google.com/'),
  ('YouTube', 'https://www.youtube.com/'),
  ('WhatsApp', 'https://web.whatsapp.com/'),
  ('Telegram', 'https://web.telegram.org/'),
  ('Discord', 'https://discord.com/app'),
  ('Slack', 'https://app.slack.com/'),
  ('Teams', 'https://teams.microsoft.com/'),
  ('Outlook', 'https://outlook.live.com/mail/'),
  ('Notion', 'https://www.notion.so/'),
  ('Figma', 'https://www.figma.com/'),
  ('GitHub', 'https://github.com/'),
  ('Spotify', 'https://open.spotify.com/'),
  ('ChatGPT', 'https://chatgpt.com/'),
  ('Claude', 'https://claude.ai/'),
];

class AppForm extends StatefulWidget {
  const AppForm({
    super.key,
    required this.palette,
    required this.store,
    required this.onSaved,
    this.editing,
    this.browser,
    this.startUrl,
    this.onCancel,
  });

  final ForgePalette palette;
  final Store store;
  final WebApp? editing;
  final String? startUrl;

  /// The name of the installed browser.
  final String? browser;
  final ValueChanged<WebApp> onSaved;
  final VoidCallback? onCancel;

  @override
  State<AppForm> createState() => _AppFormState();
}

class _AppFormState extends State<AppForm> {
  late final _address = TextEditingController(text: widget.editing != null ? '${widget.editing!.url}' : widget.startUrl);
  late final _name = TextEditingController(text: widget.editing?.name);
  late bool _shared = widget.editing?.shared ?? false;

  Found? _found;

  /// The address [_found] belongs to, as typed.
  String? _foundFor;

  /// The chosen icon; -1 keeps the app's own (editing).
  int _icon = 0;
  bool _busy = false;
  bool _allowHttp = false;
  String? _error;
  bool _insecure = false;

  /// A newer lookup makes an older one's answer unwanted.
  int _turn = 0;

  bool get _editing => widget.editing != null;

  @override
  void initState() {
    super.initState();
    if (widget.startUrl != null) WidgetsBinding.instance.addPostFrameCallback((_) => _lookUp());
  }

  @override
  void dispose() {
    _address.dispose();
    _name.dispose();
    super.dispose();
  }

  Uri? _url() {
    try {
      final url = normaliseUrl(_address.text, allowHttp: _allowHttp || widget.editing?.url.scheme == 'http');
      setState(() {
        _error = null;
        _insecure = false;
      });
      return url;
    } on Refused catch (e) {
      setState(() {
        _error = e.message;
        _insecure = e.insecure;
      });
      return null;
    }
  }

  Future<void> _lookUp({String? name}) async {
    final url = _url();
    if (url == null) return;
    final turn = ++_turn;
    setState(() => _busy = true);
    try {
      final found = await findSite(url, _allowHttp);
      if (!mounted || turn != _turn) return;
      setState(() {
        _found = found;
        _foundFor = _address.text;
        _icon = 0;
        if (!_editing) _name.text = name ?? found.site.name;
        _busy = false;
      });
    } on Refused catch (e) {
      if (!mounted || turn != _turn) return;
      setState(() {
        _error = e.message;
        _insecure = e.insecure;
        _busy = false;
      });
    } catch (e) {
      if (!mounted || turn != _turn) return;
      setState(() {
        _error = 'Could not read the site: $e';
        _busy = false;
      });
    }
  }

  bool get _ready => !_busy && (_editing || _found != null && _foundFor == _address.text);

  void _save() {
    final url = _url();
    if (url == null) return;
    final found = _foundFor == _address.text ? _found : null;
    final icon = found != null && _icon >= 0 && _icon < found.site.icons.length ? found.site.icons[_icon].png : null;
    try {
      final app = _editing
          ? widget.store.update(widget.editing!.id, name: _name.text, url: url, icon: icon)
          : widget.store.add(name: _name.text, url: url, shared: _shared, icon: icon);
      widget.onSaved(app);
    } on Refused catch (e) {
      setState(() => _error = e.message);
    } on Exception catch (e) {
      setState(() => _error = 'Could not save: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette, s = StillWater.of(p);
    final found = _foundFor == _address.text ? _found : null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(_editing ? 'Edit ${widget.editing!.name}' : 'Turn a website into an app',
          style: weighted(700, size: 22, color: s.ink)),
      const SizedBox(height: 4),
      Text(
          _editing
              ? 'Change its name, address or icon.'
              : 'It gets its own window, icon and place in the launcher.',
          style: s.small),
      const SizedBox(height: 18),
      Row(children: [
        Expanded(
          child: TextField(
            key: const ValueKey('address'),
            controller: _address,
            autofocus: true,
            style: s.body,
            decoration: const InputDecoration(hintText: 'Paste an address, such as mail.example.com'),
            onChanged: (_) => setState(() {
              _turn++;
              _busy = false;
              _error = null;
              _insecure = false;
              _allowHttp = false;
            }),
            onSubmitted: (_) => _lookUp(),
          ),
        ),
        const SizedBox(width: 10),
        PillButton(
          palette: p,
          label: _busy ? 'Looking…' : (_editing ? 'Find icons' : 'Look up'),
          filled: !_ready,
          onTap: _busy ? null : _lookUp,
        ),
      ]),
      if (_busy)
        const Padding(padding: EdgeInsets.only(top: 8), child: LinearProgressIndicator(minHeight: 2)),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Semantics(
            liveRegion: true,
            child: Row(children: [
              Icon(Icons.warning_amber_rounded, size: 18, color: p.negative),
              const SizedBox(width: 8),
              Expanded(child: Text(_error!, style: s.small.copyWith(color: s.ink))),
              if (_insecure)
                TextButton(
                  onPressed: () {
                    _allowHttp = true;
                    _lookUp();
                  },
                  child: const Text('Use it anyway'),
                ),
            ]),
          ),
        ),
      if (found?.site.note != null)
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text('The site could not be read (${found!.site.note}) You can still make the app.', style: s.small),
        ),
      if (found != null || _editing) ...[const SizedBox(height: 18), _details(p, s, found)],
      if (!_editing && found == null) ...[
        const SizedBox(height: 24),
        Text('Or start with one of these', style: s.strong),
        const SizedBox(height: 10),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (name, url) in suggestions)
            PillButton(
              palette: p,
              label: name,
              onTap: () {
                _address.text = url;
                _lookUp(name: name);
              },
            ),
        ]),
      ],
    ]);
  }

  Widget _details(ForgePalette p, StillWater s, Found? found) {
    final Widget preview;
    if (found != null && _icon >= 0) {
      preview = _picture(found.previews.isEmpty ? found.fallback : found.previews[_icon], 96);
    } else {
      preview = AppIcon(store: widget.store, id: widget.editing!.id, size: 96);
    }
    return GlassCard(
      palette: p,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          preview,
          const SizedBox(width: 18),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              TextField(
                key: const ValueKey('name'),
                controller: _name,
                style: s.body,
                decoration: const InputDecoration(labelText: 'Name'),
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) {
                  if (_ready) _save();
                },
              ),
              if (found != null && (found.previews.length > 1 || _editing && found.previews.isNotEmpty)) ...[
                const SizedBox(height: 10),
                Wrap(spacing: 6, runSpacing: 6, children: [
                  if (_editing) _choice(p, -1, AppIcon(store: widget.store, id: widget.editing!.id, size: 32), 'Keep the icon'),
                  for (var i = 0; i < found.previews.length; i++)
                    _choice(p, i, _picture(found.previews[i], 32), _describe(found.site.icons[i])),
                ]),
              ] else if (found != null && found.previews.isEmpty) ...[
                const SizedBox(height: 8),
                Text('The site offers no icon that can be used.', style: s.small),
              ],
            ]),
          ),
        ]),
        const SizedBox(height: 14),
        if (!_editing)
          RadioGroup<bool>(
            groupValue: _shared,
            onChanged: (v) => setState(() => _shared = v ?? false),
            child: Column(children: [
              const RadioListTile<bool>(
                value: false,
                contentPadding: EdgeInsets.zero,
                title: Text('Keep sign-in separate'),
                subtitle: Text('Its own cookies and accounts, apart from your browser. You sign in once.'),
              ),
              RadioListTile<bool>(
                value: true,
                contentPadding: EdgeInsets.zero,
                title: Text('Share with ${widget.browser ?? 'the browser'}'),
                subtitle: const Text('Uses your normal browser profile, already signed in.'),
              ),
            ]),
          )
        else
          Text(
              widget.editing!.shared
                  ? 'Shares the browser\'s sign-in. To change that, remove it and make it again.'
                  : 'Keeps its own sign-in. To change that, remove it and make it again.',
              style: s.small),
        const SizedBox(height: 14),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          if (widget.onCancel != null) ...[
            TextButton(onPressed: widget.onCancel, child: const Text('Cancel')),
            const SizedBox(width: 8),
          ],
          FilledButton(
            key: const ValueKey('save'),
            onPressed: _ready && _name.text.trim().isNotEmpty ? _save : null,
            child: Text(_editing ? 'Save' : 'Create'),
          ),
        ]),
      ]),
    );
  }

  String _describe(SiteIcon icon) =>
      '${switch (icon.source) { IconSource.manifest => 'App manifest', IconSource.appleTouch => 'Touch icon', IconSource.favicon => 'Favicon' }}, ${icon.side} px';

  Widget _picture(Uint8List png, double size) => Image.memory(png,
      width: size, height: size, filterQuality: FilterQuality.medium, gaplessPlayback: true);

  Widget _choice(ForgePalette p, int i, Widget picture, String label) => Tooltip(
        message: label,
        child: Semantics(
          selected: _icon == i,
          button: true,
          label: label,
          child: Material(
            color: _icon == i ? p.selected : Colors.transparent,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(() => _icon = i),
              child: Padding(padding: const EdgeInsets.all(5), child: picture),
            ),
          ),
        ),
      );
}
