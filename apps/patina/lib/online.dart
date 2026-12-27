// Online wallpapers on the Wallpapers page: source tabs, search, more
// results as you scroll, Download (then Set), and the credit under each
// picture. Everything is fetched by the wallpaper engine (hearthctl), with
// its cache, rate limits and download cap; keys are kept by it too.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:forge_ui/forge_ui.dart';

import 'engine.dart';

const _sources = {'wallhaven': 'Wallhaven', 'nasa': 'NASA', 'unsplash': 'Unsplash', 'pexels': 'Pexels'};

class OnlinePane extends StatefulWidget {
  const OnlinePane({super.key, required this.palette, required this.onSet});

  final ForgePalette palette;

  /// A downloaded file to show (the page sets it and refreshes the library).
  final Future<void> Function(String path) onSet;

  @override
  State<OnlinePane> createState() => _OnlinePaneState();
}

class _OnlinePaneState extends State<OnlinePane> {
  String _source = 'wallhaven';
  bool _anime = false;
  final _query = TextEditingController();
  final _scroll = ScrollController();
  final List<OnlineItem> _items = [];
  final Map<String, String> _downloaded = {}; // id → file
  int _page = 0;
  bool _loading = false;
  bool _end = false;
  String? _error;
  String _status = '';

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.position.extentAfter < 400) _more();
    });
    _search();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _query.dispose();
    super.dispose();
  }

  void _search() {
    setState(() {
      _items.clear();
      _page = 0;
      _end = false;
      _error = null;
    });
    _more();
  }

  Future<void> _more() async {
    if (_loading || _end) return;
    setState(() => _loading = true);
    final (items, error) = await Engine.search(_source, _query.text, anime: _anime, page: _page + 1);
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = error;
      if (items.isEmpty) _end = true;
      _items.addAll(items);
      _page++;
    });
  }

  Future<void> _get(OnlineItem item) async {
    final have = _downloaded[item.id];
    if (have != null) {
      await widget.onSet(have);
      return;
    }
    setState(() => _status = 'Downloading ${item.title}…');
    final (file, error) = await Engine.download(item);
    if (!mounted) return;
    setState(() {
      if (file != null) _downloaded[item.id] = file;
      _status = error ?? 'Downloaded: press Set to use it';
    });
  }

  Future<void> _keys() async {
    await showDialog<void>(context: context, builder: (c) => _KeysDialog(palette: widget.palette));
    _search();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(24, 6, 24, 0),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          for (final MapEntry(key: id, value: name) in _sources.entries)
            ChoiceChip(
              label: Text(name),
              selected: id == _source,
              onSelected: (_) {
                _source = id;
                _search();
              },
            ),
          if (_source == 'wallhaven')
            FilterChip(
              label: const Text('Anime'),
              selected: _anime,
              onSelected: (v) {
                _anime = v;
                _search();
              },
            ),
          TextButton.icon(onPressed: _keys, icon: const Icon(Icons.key_rounded, size: 16), label: const Text('Keys')),
        ]),
      ),
      if (_source != 'nasa')
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 10, 24, 0),
          child: TextField(
            controller: _query,
            style: TextStyle(color: p.text),
            decoration: InputDecoration(
              isDense: true,
              prefixIcon: const Icon(Icons.search_rounded, size: 18),
              hintText: 'Search ${_sources[_source]} (empty: the best of it)',
            ),
            onSubmitted: (_) => _search(),
          ),
        ),
      if (_error != null)
        Padding(padding: const EdgeInsets.fromLTRB(24, 12, 24, 0), child: Text(_error!, style: TextStyle(color: p.dimText))),
      Expanded(
        child: GridView.builder(
          controller: _scroll,
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 260, mainAxisSpacing: 12, crossAxisSpacing: 12, childAspectRatio: 1.25),
          itemCount: _items.length + (_loading ? 1 : 0),
          itemBuilder: (context, i) {
            if (i >= _items.length) {
              return Center(child: Text('Looking…', style: TextStyle(color: p.dimText)));
            }
            final it = _items[i];
            final done = _downloaded.containsKey(it.id);
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Stack(fit: StackFit.expand, children: [
                    if (it.thumbnail != null)
                      Image.file(File(it.thumbnail!), fit: BoxFit.cover, cacheWidth: 400,
                          errorBuilder: (_, _, _) => Container(color: p.sidebar))
                    else
                      Container(color: p.sidebar),
                    Positioned(
                      right: 6,
                      bottom: 6,
                      child: PillButton(
                        palette: p,
                        label: done ? 'Set' : 'Download',
                        icon: done ? Icons.wallpaper_rounded : Icons.download_rounded,
                        filled: done,
                        onTap: () => _get(it),
                      ),
                    ),
                  ]),
                ),
              ),
              const SizedBox(height: 4),
              Text(it.credit, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11, color: p.dimText)),
            ]);
          },
        ),
      ),
      if (_status.isNotEmpty)
        Padding(padding: const EdgeInsets.fromLTRB(24, 0, 24, 10), child: Text(_status, style: TextStyle(fontSize: 12, color: p.dimText))),
    ]);
  }
}

class _KeysDialog extends StatefulWidget {
  const _KeysDialog({required this.palette});

  final ForgePalette palette;

  @override
  State<_KeysDialog> createState() => _KeysDialogState();
}

class _KeysDialogState extends State<_KeysDialog> {
  final _fields = {for (final s in _sources.keys) s: TextEditingController()};
  Map<String, bool> _have = {};
  bool _nsfw = false;

  static const _where = {
    'wallhaven': 'Optional: wallhaven.cc → Settings → Account (only needed beyond SFW)',
    'nasa': 'Optional: api.nasa.gov (DEMO_KEY is used without one)',
    'unsplash': 'Needed: unsplash.com/developers → New application → Access Key',
    'pexels': 'Needed: pexels.com/api → Your API key',
  };

  @override
  void initState() {
    super.initState();
    Engine.keys().then((k) {
      if (mounted) setState(() => (_have = k, _nsfw = k['wallhaven-nsfw'] == true));
    });
  }

  Future<void> _save() async {
    for (final MapEntry(key: s, value: c) in _fields.entries) {
      if (c.text.trim().isNotEmpty) await Engine.setKey(s, c.text.trim());
    }
    await Engine.setKey('wallhaven-nsfw', _nsfw ? 'on' : 'off');
    if (mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    return AlertDialog(
      backgroundColor: p.window,
      title: Text('API keys', style: TextStyle(color: p.text)),
      content: SizedBox(
        width: 480,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Kept in ~/.config/forge/wallpapers.toml, readable only by you.', style: TextStyle(fontSize: 12, color: p.dimText)),
          for (final s in _sources.keys) ...[
            const SizedBox(height: 10),
            TextField(
              controller: _fields[s],
              obscureText: true,
              style: TextStyle(color: p.text),
              decoration: InputDecoration(
                isDense: true,
                labelText: '${_sources[s]}${_have[s] == true ? ' (a key is set; type to replace it)' : ''}',
                helperText: _where[s],
              ),
            ),
          ],
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: Text('Wallhaven beyond SFW (needs your key)', style: TextStyle(color: p.text, fontSize: 13)),
            ),
            Switch(value: _nsfw, onChanged: (v) => setState(() => _nsfw = v)),
          ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
