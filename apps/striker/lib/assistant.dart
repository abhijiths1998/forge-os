// The assistant's window: the conversations at the left, the one that is open
// in the middle, what may be used in its settings. The thinking is
// `striker chat` (core/).
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'answer.dart';
import 'cards.dart';
import 'core.dart';

const _files = MethodChannel('forge/assistant');

typedef _Json = Map<String, dynamic>;

/// In the user's own browser, and only an https address.
Future<void> openInBrowser(String url) async {
  try {
    await Process.start('xdg-open', [url], mode: ProcessStartMode.detached);
  } on ProcessException {
    // No browser to ask; the address is on the screen to copy.
  }
}

class Assistant extends StatefulWidget {
  const Assistant({super.key, required this.core, required this.palette, this.open = openInBrowser});

  final Core core;
  final ForgePalette palette;

  /// Opens a link the user clicked.
  final Future<void> Function(String url) open;

  @override
  State<Assistant> createState() => _AssistantState();
}

class _AssistantState extends State<Assistant> {
  final _field = TextEditingController();
  late final _focus = FocusNode(onKeyEvent: _composerKey);
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  StreamSubscription<_Json>? _events;

  List<_Json> _chats = [];
  String _id = '';
  String _title = '';
  bool _keep = true;
  bool _tainted = false;
  bool _outside = false;

  /// The words of a search that waits for a click, as the user edits them.
  final _words = TextEditingController();
  final _server = TextEditingController();

  /// "Try it" with an address that is not saved yet: saved first.
  bool _tryNext = false;
  final _braveKey = TextEditingController();

  /// What is being sent out just now.
  String? _searching;

  /// What "look for one" or "try it" found.
  _Json? _webSaid;

  /// What is on the screen: entries as the core sends them.
  final _items = <_Json>[];
  _Json? _streaming;
  _Json? _question;
  final _attached = <String>[];
  _Json _settings = {};
  _Json _engine = {'state': 'off'};
  bool _busy = false;
  bool _think = false;
  bool _inSettings = false;
  int? _loading;
  String _loadingSaid = '';

  ForgePalette get p => widget.palette;

  @override
  void initState() {
    super.initState();
    _events = widget.core.events.listen(_event);
    _files.setMethodCallHandler((call) async {
      if (call.method == 'drop') _attach((call.arguments as List).cast<String>());
    });
  }

  @override
  void dispose() {
    _events?.cancel();
    _files.setMethodCallHandler(null);
    for (final d in [_field, _search, _scroll, _focus, _searchFocus, _words, _server, _braveKey]) {
      (d as dynamic).dispose();
    }
    super.dispose();
  }

  void _send(Map<String, Object?> m) => widget.core.send(m);

  void _event(_Json m) {
    if (!mounted) return;
    final atEnd = !_scroll.hasClients || _scroll.position.maxScrollExtent - _scroll.offset < 80;
    setState(() {
      switch (m['type']) {
        case 'chats':
          _chats = (m['chats'] as List).cast<_Json>();
        case 'chat':
          _id = m['id'] as String? ?? '';
          _title = m['title'] as String? ?? '';
          _keep = m['keep'] != false;
          _tainted = m['tainted'] == true;
          _outside = m['outside'] == true;
          _searching = null;
          _items
            ..clear()
            ..addAll((m['items'] as List? ?? []).cast<_Json>());
          _streaming = _question = null;
        case 'settings':
          // The field follows what is kept, not what is being typed.
          final server = (m['web'] as _Json?)?['server'] as String? ?? '';
          if (server != (_web['server'] ?? '') || (_settings.isEmpty && server.isNotEmpty)) _server.text = server;
          _settings = m;
          if (_tryNext) {
            _tryNext = false;
            _webSaid = {'ok': true, 'text': 'Trying…'};
            _send({'type': 'web_try'});
          }
        case 'searching':
          _searching = m['text'] as String?;
        case 'outside':
          _outside = true;
        case 'web_said':
          _webSaid = m;
          _tryNext = false;
        case 'engine':
          _engine = m;
        case 'loading':
          _loading = m['seconds'] as int? ?? 0;
          _loadingSaid = m['said'] as String? ?? '';
        case 'answering':
          _busy = true;
        case 'thinking':
          _loading = null;
          _searching = null;
        case 'chunk':
          _loading = null;
          if (_streaming == null) _items.add(_streaming = {'kind': 'assistant', 'text': ''});
          _streaming!['text'] += m['text'] as String? ?? '';
        case 'said':
          _streaming = null;
        // The answer so far is being asked for again: it leaves the screen.
        case 'retract':
          _items.remove(_streaming);
          _streaming = null;
        case 'entry':
          final e = m['entry'] as _Json;
          if (e['kind'] == 'read' || e['kind'] == 'web' || e['note'] != null) _streaming = null;
          if (e['kind'] == 'web') _searching = null;
          if (e['kind'] == 'read') _tainted = true;
          _items.add(e);
        case 'card':
          _streaming = null;
          final card = m['card'] as _Json;
          final c = CardData(card);
          final at = _items.lastIndexWhere((e) {
            if (e['kind'] != 'card') return false;
            final old = CardData(e['card'] as _Json);
            return old.id == c.id && old.group == c.group && (old.state == 'pending' || old.title == c.title);
          });
          final entry = {'kind': 'card', 'card': card};
          at < 0 ? _items.add(entry) : _items[at] = entry;
        case 'ask':
          _question = m;
          _words.text = m['search'] as String? ?? '';
        case 'asked':
          _question = null;
        case 'done':
          _busy = false;
          _loading = null;
          _streaming = _question = null;
          _searching = null;
      }
    });
    if (atEnd) _toEnd();
  }

  void _toEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  void _ask(String text) {
    text = text.trim();
    if ((text.isEmpty && _attached.isEmpty) || _busy) return;
    _send({'type': 'send', 'text': text, 'files': [..._attached], 'think': _think});
    setState(() {
      _busy = true;
      _attached.clear();
      if (_title.isEmpty) _title = text;
    });
    _field.clear();
    _focus.requestFocus();
    _toEnd();
  }

  void _regenerate() {
    if (_busy) return;
    setState(() => _busy = true);
    _send({'type': 'regenerate', 'think': _think});
  }

  void _stop() {
    if (_busy) _send({'type': 'stop'});
  }

  void _attach(List<String> paths) {
    setState(() {
      for (final path in paths) {
        if (!_attached.contains(path) && _attached.length < 4) _attached.add(path);
      }
      _inSettings = false;
    });
    _focus.requestFocus();
  }

  Future<void> _choose(String method) async {
    try {
      final chosen = await _files.invokeListMethod<String>(method) ?? [];
      if (!mounted || chosen.isEmpty) return;
      method == 'chooseFiles' ? _attach(chosen) : _send({'type': 'add_folder', 'path': chosen.first});
    } on MissingPluginException {
      // Tests.
    }
  }

  void _new() {
    if (_busy) _stop();
    _send({'type': 'new'});
    setState(() => _inSettings = false);
    _focus.requestFocus();
  }

  void _open(String id) {
    if (_busy) _stop();
    _send({'type': 'open', 'id': id});
    setState(() => _inSettings = false);
  }

  Future<void> _delete(String id, String title) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Delete this conversation?', style: weighted(700, size: 16, color: p.text)),
        content: Text(title, maxLines: 3, overflow: TextOverflow.ellipsis, style: weighted(500, size: 13, color: p.dimText)),
        actions: [
          Button(p, 'Keep it', () => Navigator.pop(context, false)),
          Button(p, 'Delete', () => Navigator.pop(context, true), filled: true),
        ],
      ),
    );
    if (yes == true) _send({'type': 'delete', 'id': id});
  }

  String get _lastAnswer => _items.lastWhere((e) => e['kind'] == 'assistant', orElse: () => {'text': ''})['text'] as String;

  void _escape() {
    if (_busy) {
      _stop();
    } else if (_inSettings) {
      setState(() => _inSettings = false);
      _focus.requestFocus();
    } else if (_search.text.isNotEmpty) {
      _search.clear();
      _send({'type': 'list', 'query': ''});
      _focus.requestFocus();
    }
  }

  /// Enter sends, Shift+Enter is a new line.
  KeyEventResult _composerKey(FocusNode _, KeyEvent e) {
    if (e.logicalKey != LogicalKeyboardKey.enter && e.logicalKey != LogicalKeyboardKey.numpadEnter) return KeyEventResult.ignored;
    if (HardwareKeyboard.instance.isShiftPressed) return KeyEventResult.ignored;
    if (e is KeyDownEvent) _ask(_field.text);
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
        const SingleActivator(LogicalKeyboardKey.keyN, control: true): _new,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true): _searchFocus.requestFocus,
        const SingleActivator(LogicalKeyboardKey.keyO, control: true): () => _choose('chooseFiles'),
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): _regenerate,
        const SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true): () => copy(_lastAnswer),
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () => setState(() => _inSettings = !_inSettings),
      },
      // Keeps the keys here when the field that had them leaves the screen.
      child: FocusScope(
        child: Material(
        color: p.window,
        child: LayoutBuilder(
          builder: (context, size) => Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            SizedBox(width: size.maxWidth < 800 ? 210 : 260, child: _sidebar()),
            Expanded(child: Column(children: [_head(), Expanded(child: _inSettings ? _settingsPage() : _conversation())])),
          ]),
        ),
      )),
    );
  }

  Widget _sidebar() => Material(
        color: p.sidebar,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SidebarHead(palette: p),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Button(p, 'New conversation', _new, icon: Icons.add_rounded, filled: true, tooltip: 'Ctrl+N'),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: TextField(
              key: const ValueKey('search'),
              controller: _search,
              focusNode: _searchFocus,
              style: weighted(500, size: 13, color: p.text),
              onChanged: (q) => _send({'type': 'list', 'query': q}),
              decoration: InputDecoration(hintText: 'Search (Ctrl+F)', prefixIcon: Icon(Icons.search_rounded, size: 17, color: p.dimText)),
            ),
          ),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(8, 0, 8, 8), children: [
              if (_chats.isEmpty)
                Padding(
                  padding: const EdgeInsets.all(10),
                  child: Text(_search.text.isEmpty ? 'Conversations you keep show here.' : 'Nothing found.', style: weighted(500, size: 12.5, color: p.dimText)),
                ),
              for (final c in _chats) _chatRow(c),
            ]),
          ),
        ]),
      );

  Widget _chatRow(_Json c) {
    final id = c['id'] as String;
    final title = c['title'] as String? ?? '';
    return CallbackShortcuts(
      bindings: {const SingleActivator(LogicalKeyboardKey.delete): () => _delete(id, title)},
      child: Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: id == _id ? p.selected : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: Row(children: [
            Expanded(
              child: InkWell(
                borderRadius: BorderRadius.circular(10),
                focusColor: p.accent.withValues(alpha: 0.35),
                onTap: () => _open(id),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(10, 8, 6, 8),
                  child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(id == _id ? 700 : 500, size: 13, color: p.text)),
                ),
              ),
            ),
            if (id == _id)
              IconButton(
                tooltip: 'Delete (Del)',
                visualDensity: VisualDensity.compact,
                onPressed: () => _delete(id, title),
                icon: Icon(Icons.delete_outline_rounded, size: 15, color: p.dimText),
              ),
          ]),
        ),
      ),
    );
  }

  static const _names = {'medium': 'Medium', 'large': 'Large', 'ollama': 'Ollama', 'none': 'No model'};

  /// A model llama.cpp runs is 'model' to the core, which says its name beside
  /// it.
  String? _name(String? model) {
    if (model != 'model') return _names[model];
    final said = (_engine['model_name'] ?? _settings['model_name']) as String?;
    return said == null || said.isEmpty ? 'The model' : said;
  }

  List<Widget> _engineState() {
    final state = _engine['state'] as String? ?? 'off';
    if (state == 'off') return const [];
    final name = _name(_engine['model'] as String?) ?? 'The model';
    final place = switch (_engine['place']) {
      'card' => ', on the graphics card',
      'shared' => ', on the graphics card and in memory',
      'processor' => ', on the processor',
      _ => '',
    };
    return [
      Flexible(child: Text(state == 'ready' ? '$name is in memory$place' : '$name is loading', maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 12, color: p.dimText))),
      const SizedBox(width: 8),
      Button(p, 'Stop', () => _send({'type': 'engine_stop'}), icon: Icons.power_settings_new_rounded, tooltip: 'Take the model out of memory'),
      const SizedBox(width: 10),
    ];
  }

  Widget _head() {
    final installed = (_settings['installed'] as List? ?? []).cast<String>();
    final model = _settings['model'] as String? ?? 'none';
    return SizedBox(
      height: 52,
      child: Stack(children: [
        const Positioned.fill(child: WindowDragArea()),
        Positioned.fill(
          left: 18,
          right: 12,
          child: Row(children: [
            Expanded(
              child: IgnorePointer(
                child: Text(_inSettings ? 'Settings' : (_title.isEmpty ? 'Striker' : _title),
                    maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(700, size: 14.5, color: p.text)),
              ),
            ),
            const SizedBox(width: 12),
            ..._engineState(),
            if (installed.length > 1)
              for (final m in installed)
                Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: Semantics(
                    selected: m == model,
                    child: Button(p, _name(m) ?? m, () => _send({'type': 'model', 'model': m}), key: ValueKey('model-$m'), filled: m == model),
                  ),
                )
            else
              Text(_name(model) ?? model, style: weighted(600, size: 12, color: p.dimText)),
            const SizedBox(width: 6),
            IconButton(
              tooltip: _keep ? "Don't keep this one" : 'This one is not kept',
              isSelected: !_keep,
              onPressed: () {
                setState(() => _keep = !_keep);
                _send({'type': 'keep', 'on': _keep});
              },
              icon: Icon(_keep ? Icons.save_outlined : Icons.visibility_off_rounded, size: 18, color: _keep ? p.dimText : p.accent),
            ),
            IconButton(
              tooltip: 'Settings (Ctrl+,)',
              onPressed: () => setState(() => _inSettings = !_inSettings),
              icon: Icon(_inSettings ? Icons.close_rounded : Icons.tune_rounded, size: 18, color: p.dimText),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _conversation() => Column(children: [
        if (!_keep) _line(Icons.visibility_off_rounded, 'This conversation is not kept: it goes when you leave it.'),
        if (_tainted) _line(Icons.shield_outlined, 'This conversation holds text from files, so every change asks for your click.'),
        if (_outside) _line(Icons.public_rounded, 'This conversation has read from the web: changes, and reading what is yours, ask for your click.'),
        if (_engine['state'] == 'off' && (_engine['why'] as String? ?? '').isNotEmpty) _line(Icons.info_outline_rounded, _engine['why'] as String),
        if (_engine['state'] == 'ready' && _engine['little_memory'] == true) _line(Icons.info_outline_rounded, 'Little memory is free: close some programs or answers will be slow'),
        Expanded(child: _items.isEmpty && !_busy ? _welcome() : _list()),
        _composer(),
      ]);

  Widget _line(IconData icon, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 4),
        child: Row(children: [
          Icon(icon, size: 13, color: p.dimText),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: weighted(500, size: 11.5, color: p.dimText))),
        ]),
      );

  /// Wide windows keep the text to a readable measure.
  Widget _column(Widget child) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: child));

  Widget _welcome() {
    const ideas = ['Explain what a workspace is', 'What is on my calendar this week?', 'Make it quieter', 'Find my notes about the budget in ~/Documents'];
    return SingleChildScrollView(
      padding: const EdgeInsets.all(18),
      child: _column(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const SizedBox(height: 32),
        Text('How can I help?', style: weighted(700, size: 22, color: p.text)),
        const SizedBox(height: 6),
        Text('Striker works on this computer. It goes online only when web search is on. I ask before reading a folder, and changes show with an Undo.', style: weighted(500, size: 13.5, color: p.dimText, height: 1.45)),
        const SizedBox(height: 18),
        for (final idea in ideas)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: GlassCard(
              palette: p,
              selected: true,
              radius: 14,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              onTap: () => _ask(idea),
              child: Text(idea, style: weighted(500, size: 13.5, color: p.text)),
            ),
          ),
      ])),
    );
  }

  Widget _list() {
    final last = _items.lastIndexWhere((e) => e['kind'] == 'assistant');
    final extra = _busy && _question == null && _streaming == null ? 1 : (_question == null ? 0 : 1);
    return ListView.builder(
      controller: _scroll,
      padding: const EdgeInsets.fromLTRB(18, 8, 18, 8),
      itemCount: _items.length + extra,
      itemBuilder: (context, i) => _column(Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: i == _items.length ? (_question == null ? _working() : _questionCard()) : _entry(_items[i], i == last && !_busy),
      )),
    );
  }

  Widget _working() {
    final moving = p.motion && !MediaQuery.disableAnimationsOf(context);
    return Row(children: [
      if (moving) ...[SizedBox(width: 12, height: 12, child: CircularProgressIndicator(strokeWidth: 2, color: p.accent)), const SizedBox(width: 8)],
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_searching != null ? '$_searching… (Esc stops)' : _loading == null ? 'Thinking… (Esc stops)' : 'Loading the model… $_loading s. A large one can take minutes. (Esc stops)',
              style: weighted(500, size: 12.5, color: p.dimText)),
          if (_loading != null && _loadingSaid.isNotEmpty) Text(_loadingSaid, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(500, size: 11.5, color: p.dimText)),
        ]),
      ),
    ]);
  }

  /// A search or a page that waits: the exact words or address, and where
  /// they go. Nothing takes the keyboard by itself, so that a key meant for
  /// something else can't send it.
  Widget _webCard() {
    final q = _question!;
    final search = q['search'] as String?;
    void answer(bool yes) {
      final words = _words.text.trim();
      if (yes && search != null && words.isEmpty) return;
      _send({'type': 'allow', 'id': q['id'], 'yes': yes, if (yes && search != null && words != search) 'words': words});
    }

    return GlassCard(
      palette: p,
      selected: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(q['text'] as String? ?? '', style: weighted(700, size: 13.5, color: p.text)),
        const SizedBox(height: 8),
        if (search != null) ...[
          ExcludeSemantics(child: Text('Exactly these words are sent. You can change them.', style: weighted(500, size: 12, color: p.dimText))),
          const SizedBox(height: 6),
          Semantics(
            label: 'Exactly these words are sent. You can change them.',
            child: TextField(
              key: const ValueKey('web-words'),
              controller: _words,
              maxLength: 200,
              style: weighted(500, size: 14, color: p.text),
              onSubmitted: (_) => answer(true),
              decoration: const InputDecoration(counterText: ''),
            ),
          ),
        ] else
          SelectableText(q['page'] as String? ?? '', style: weighted(500, size: 13.5, color: p.text, height: 1.45)),
        const SizedBox(height: 6),
        Text('Goes to ${q['to'] ?? ''}', style: weighted(500, size: 12, color: p.dimText)),
        const SizedBox(height: 10),
        Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
          Button(p, 'Answer without it', () => answer(false)),
          Button(p, search != null ? 'Search' : 'Open', () => answer(true), filled: true),
        ]),
      ]),
    );
  }

  /// The answer needs the web, which is off: only these buttons turn it on.
  Widget _offerCard() {
    final q = _question!;
    void answer(bool yes, {bool never = false}) => _send({'type': 'allow', 'id': q['id'], 'yes': yes, if (never) 'never': true});
    return GlassCard(
      palette: p,
      selected: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(q['text'] as String? ?? '', style: weighted(700, size: 13.5, color: p.text)),
        const SizedBox(height: 6),
        Text(q['to'] as String? ?? '', style: weighted(500, size: 12, color: p.dimText, height: 1.45)),
        const SizedBox(height: 10),
        Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
          Button(p, "Don't offer again", () => answer(false, never: true)),
          Button(p, 'Answer without it', () => answer(false)),
          Button(p, 'Turn on and search', () => answer(true), filled: true),
        ]),
      ]),
    );
  }

  Widget _questionCard() {
    final q = _question!;
    if (q['search'] != null || q['page'] != null) return _webCard();
    if (q['offer'] == true) return _offerCard();
    void answer(bool yes) => _send({'type': 'allow', 'id': q['id'], 'yes': yes});
    return GlassCard(
      palette: p,
      selected: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(q['text'] as String? ?? '', style: weighted(600, size: 13.5, color: p.text, height: 1.45)),
        const SizedBox(height: 12),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          Button(p, 'No', () => answer(false)),
          const SizedBox(width: 8),
          Button(p, 'Allow', () => answer(true), filled: true),
        ]),
      ]),
    );
  }

  Widget _entry(_Json e, bool last) {
    final text = e['text'] as String? ?? '';
    switch (e['kind']) {
      case 'user':
        final files = (e['files'] as List? ?? []).cast<String>();
        return Align(
          alignment: Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(left: 60, top: 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(16)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
              if (text.isNotEmpty) SelectableText(text, style: weighted(600, size: 14, color: textOn(p.accent), height: 1.4)),
              for (final f in files)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.attach_file_rounded, size: 13, color: textOn(p.accent)),
                  Flexible(child: Text(f, style: weighted(500, size: 12, color: textOn(p.accent)))),
                ]),
            ]),
          ),
        );
      case 'assistant':
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Answer(text, palette: p),
          if (!(_busy && identical(e, _streaming)))
            Row(children: [
              IconButton(tooltip: 'Copy (Ctrl+Shift+C)', visualDensity: VisualDensity.compact, onPressed: () => copy(text), icon: Icon(Icons.copy_rounded, size: 15, color: p.dimText)),
              if (last) IconButton(tooltip: 'Answer again (Ctrl+R)', visualDensity: VisualDensity.compact, onPressed: _regenerate, icon: Icon(Icons.refresh_rounded, size: 16, color: p.dimText)),
            ]),
        ]);
      case 'read':
        return Row(children: [
          Icon(Icons.description_outlined, size: 14, color: p.dimText),
          const SizedBox(width: 6),
          Expanded(child: Text(text, style: weighted(600, size: 12, color: p.dimText))),
        ]);
      case 'web':
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.public_rounded, size: 14, color: p.dimText),
          const SizedBox(width: 6),
          Expanded(child: SelectableText(text, style: weighted(600, size: 12, color: p.dimText))),
        ]);
      case 'sources':
        return _sources((e['pages'] as List? ?? []).cast<_Json>(), e['found'] == true);
      case 'card':
        final card = CardData(e['card'] as _Json);
        return ChangeCard(
          palette: p,
          card: card,
          onUndo: () => _send({'type': 'undo', 'card': card.id}),
          onAnswer: (yes) => _send({'type': 'confirm', 'card': card.id, 'yes': yes}),
        );
      default:
        final kind = e['note'] as String? ?? 'info';
        if (kind == 'setup') {
          return GlassCard(
            palette: p,
            child: Row(children: [
              Expanded(child: Text(text, style: weighted(500, size: 13.5, color: p.text, height: 1.45))),
              const SizedBox(width: 10),
              Button(p, 'Open Mettle', () => _send({'type': 'mettle'}), filled: true),
            ]),
          );
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (kind == 'error' || kind == 'warn') ...[Icon(Icons.info_outline_rounded, size: 14, color: kind == 'error' ? p.negative : p.dimText), const SizedBox(width: 6)],
          Expanded(
            child: SelectableText(text, style: weighted(500, size: kind == 'warn' ? 12 : 13.5, color: kind == 'error' ? p.negative : (kind == 'warn' ? p.dimText : p.text), height: 1.45)),
          ),
          // The last thing went wrong: try it again.
          if (kind == 'error' && !_busy && _items.isNotEmpty && identical(e, _items.last))
            Button(p, 'Try again', _regenerate, icon: Icons.refresh_rounded),
        ]);
    }
  }

  /// The pages that were really opened, or those a search found, as links.
  Widget _sources(List<_Json> pages, bool found) => Align(alignment: Alignment.centerLeft, child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(found ? 'Pages found' : 'Pages read', style: weighted(600, size: 11.5, color: p.dimText)),
        for (final page in pages) _link(page['url'] as String? ?? '', page['title'] as String? ?? ''),
      ]));

  Widget _link(String url, String title) {
    final uri = Uri.tryParse(url);
    final safe = uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
    return Tooltip(
      message: url,
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        focusColor: p.accent.withValues(alpha: 0.35),
        onTap: safe ? () => widget.open(url) : null,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.open_in_new_rounded, size: 13, color: p.accent),
            const SizedBox(width: 6),
            Flexible(child: Text(title.isEmpty ? url : title, maxLines: 1, overflow: TextOverflow.ellipsis, style: weighted(600, size: 12.5, color: p.accent))),
            const SizedBox(width: 6),
            Text(uri?.host ?? '', style: weighted(500, size: 11.5, color: p.dimText)),
          ]),
        ),
      ),
    );
  }

  _Json get _web => _settings['web'] as _Json? ?? const {};

  Widget _webSwitch() {
    final on = _web['chat'] == true;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Semantics(
          toggled: on,
          child: Button(
            p,
            on ? 'Web on' : 'Web off',
            _busy
                ? null
                : () {
                    setState(() => _settings = {..._settings, 'web': {..._web, 'chat': !on}});
                    _send({'type': 'chat_web', 'on': !on});
                  },
            key: const ValueKey('web-switch'),
            icon: on ? Icons.public_rounded : Icons.public_off_rounded,
            filled: on,
            tooltip: 'Web search for this conversation',
          ),
        ),
      ),
    );
  }

  Widget _composer() => Padding(
        padding: const EdgeInsets.fromLTRB(18, 4, 18, 14),
        child: _column(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (_attached.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Wrap(spacing: 6, runSpacing: 6, children: [
                for (final path in _attached)
                  InputChip(
                    label: Text(path.split('/').last),
                    tooltip: path,
                    deleteButtonTooltipMessage: 'Leave it out',
                    onDeleted: () => setState(() => _attached.remove(path)),
                  ),
              ]),
            ),
          Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            IconButton(tooltip: 'Attach files (Ctrl+O), or drop them here', onPressed: () => _choose('chooseFiles'), icon: Icon(Icons.attach_file_rounded, size: 19, color: p.dimText)),
            const SizedBox(width: 4),
            Expanded(
              child: TextField(
                key: const ValueKey('composer'),
                controller: _field,
                focusNode: _focus,
                autofocus: true,
                minLines: 1,
                maxLines: 6,
                maxLength: 8000,
                style: weighted(500, size: 14, color: p.text),
                decoration: const InputDecoration(hintText: 'Ask anything…  (Shift+Enter for a new line)', counterText: ''),
              ),
            ),
            const SizedBox(width: 6),
            if ((_settings['model'] as String?) case 'medium' || 'large') ...[
              IconButton(
                tooltip: _think ? 'Thinking longer: better, much slower' : 'Think longer before answering',
                isSelected: _think,
                onPressed: () => setState(() => _think = !_think),
                icon: Icon(_think ? Icons.psychology_rounded : Icons.psychology_outlined, size: 20, color: _think ? p.accent : p.dimText),
              ),
              const SizedBox(width: 2),
            ],
            _busy
                ? Button(p, 'Stop', _stop, icon: Icons.stop_rounded, tooltip: 'Esc')
                : Button(p, 'Send', () => _ask(_field.text), icon: Icons.arrow_upward_rounded, filled: true, tooltip: 'Enter'),
          ]),
          if (_web['on'] == true) _webSwitch(),
        ])),
      );

  Widget _settingsPage() {
    final installed = (_settings['installed'] as List? ?? []).cast<String>();
    final folders = (_settings['folders'] as List? ?? []).cast<String>();
    final model = _settings['model'] as String? ?? 'none';
    Widget note(String text) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(text, style: weighted(500, size: 12.5, color: p.dimText, height: 1.45)),
        );
    // [under]: a state too long to stand beside the name.
    Widget row(String name, String state, Widget? action, {bool under = false}) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: GlassCard(
            palette: p,
            radius: 12,
            padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 32),
              child: Row(children: [
                Expanded(
                  child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(name, style: weighted(600, size: 13.5, color: p.text)),
                    if (under) Text(state, style: weighted(500, size: 12.5, color: p.dimText)),
                  ]),
                ),
                if (!under) Text(state, style: weighted(500, size: 12.5, color: p.dimText)),
                if (action != null) ...[const SizedBox(width: 10), action],
              ]),
            ),
          ),
        );
    return ListView(padding: const EdgeInsets.all(18), children: [
      _column(Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        SectionLabel('Model', palette: p),
        note(installed.length > 1
            ? 'This conversation is answered by the one you pick. Only one is in memory at a time.'
            : (installed.isEmpty ? 'No model is set up: quick commands still work.' : 'One model is set up.')),
        for (final m in installed) row(_name(m) ?? m, '', m == model ? Icon(Icons.check_rounded, size: 18, color: p.accent) : Button(p, 'Use', () => _send({'type': 'model', 'model': m}))),
        Align(alignment: Alignment.centerLeft, child: Button(p, 'Set up models in Mettle', () => _send({'type': 'mettle'}), icon: Icons.open_in_new_rounded)),
        SectionLabel('Folders the assistant may read', palette: p),
        note('None until you allow one. Hidden, private and secret files are never read.'),
        for (final f in folders) row(f, '', Button(p, 'Remove', () => _send({'type': 'revoke', 'what': f}))),
        Align(alignment: Alignment.centerLeft, child: Button(p, 'Add a folder', () => _choose('chooseFolder'), icon: Icons.create_new_folder_outlined)),
        ..._webSettings(note, row),
        SectionLabel('Also', palette: p),
        for (final (key, name) in [('calendar', 'Calendar'), ('notes', 'Notes')])
          row(name, _settings[key] == true ? 'May be read' : 'Asks first', _settings[key] == true ? Button(p, 'Take back', () => _send({'type': 'revoke', 'what': key})) : null),
      ])),
    ]);
  }

  static const _sourceNames = {'builtin': 'Built in', 'server': 'Your own search server', 'wikipedia': 'Wikipedia', 'brave': 'Brave Search'};
  static const _sourceNotes = {
    'builtin': 'SearXNG on this computer. Asks several search engines for you.',
    'server': 'SearXNG, on this computer or one of yours.',
    'wikipedia': 'Nothing to set up.',
    'brave': 'With your own key.',
  };

  void _tryIt() {
    setState(() => _webSaid = {'ok': true, 'text': 'Trying…'});
    _send({'type': 'web_try'});
  }

  List<Widget> _webSettings(Widget Function(String) note, Widget Function(String, String, Widget?, {bool under}) row) {
    final on = _web['on'] == true;
    final source = _web['source'] as String? ?? 'builtin';
    void set(Map<String, Object?> what) {
      setState(() => _webSaid = null);
      _send({'type': 'web', ...what});
    }

    void saveServer() => set({'server': _server.text.trim()});
    void saveKey() {
      if (_braveKey.text.trim().isEmpty) return;
      _send({'type': 'web_key', 'key': _braveKey.text.trim()});
      _braveKey.clear();
    }

    Widget field(String id, TextEditingController c, String hint, VoidCallback submit, {bool secret = false}) => Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: TextField(
            key: ValueKey(id),
            controller: c,
            obscureText: secret,
            enableSuggestions: !secret,
            autocorrect: !secret,
            style: weighted(500, size: 13.5, color: p.text),
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(labelText: hint),
          ),
        );
    Widget buttons(List<Widget> list) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Wrap(spacing: 8, runSpacing: 8, children: list));

    return [
      SectionLabel('Web search', palette: p),
      note('Off unless you turn it on. Then the words of a search leave this computer, and each search shows them and where they go.'),
      row('Web search', on ? 'On' : 'Off', Button(p, on ? 'Turn off' : 'Turn on', () => set({'on': !on}), key: const ValueKey('web-on'))),
      if (!on)
        row('Offer it when a question needs it', _web['offer'] == false ? 'No' : 'Yes',
            Button(p, _web['offer'] == false ? 'Turn on' : 'Turn off', () => _send({'type': 'web_offer', 'on': _web['offer'] == false}), key: const ValueKey('web-offer'))),
      if (on) ...[
        for (final MapEntry(:key, :value) in _sourceNames.entries)
          row(value, _sourceNotes[key]!,
              key == source ? Semantics(label: 'In use', child: Icon(Icons.check_rounded, size: 18, color: p.accent)) : Button(p, 'Use', () => set({'source': key}), key: ValueKey('source-$key')), under: true),
        const SizedBox(height: 4),
        if (source == 'builtin') note('Searches through SearXNG on this computer, which asks Google, Wikipedia and others.'),
        if (source == 'server') ...[
          field('web-server', _server, 'Address, like http://127.0.0.1:8080 (Enter saves)', saveServer),
          buttons([
            Button(p, 'Save', saveServer, key: const ValueKey('save-server')),
            Button(p, 'Look for one on this computer', () {
              setState(() => _webSaid = null);
              _send({'type': 'web_look'});
            }),
          ]),
          row('Use Wikipedia when my server fails', _web['fallback'] == true ? 'Yes' : 'No',
              Button(p, _web['fallback'] == true ? 'Turn off' : 'Turn on', () => set({'fallback': _web['fallback'] != true}), key: const ValueKey('web-fallback'))),
        ],
        if (source == 'brave') ...[
          field('brave-key', _braveKey, _web['key'] == true ? 'A new key (Enter saves)' : 'Your Brave Search key (Enter saves)', saveKey, secret: true),
          buttons([Button(p, 'Save the key', saveKey)]),
          if (_web['key'] == true) row('A key is saved', '', Button(p, 'Remove', () => _send({'type': 'web_key', 'key': ''}), key: const ValueKey('remove-key'))),
        ],
        buttons([
          Button(p, 'Try it', () {
            if (source == 'server' && _server.text.trim() != (_web['server'] ?? '')) {
              _tryNext = true;
              return saveServer();
            }
            _tryIt();
          }, icon: Icons.play_arrow_rounded),
        ]),
        if (_webSaid != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: SelectableText(_webSaid!['text'] as String? ?? '', style: weighted(600, size: 12.5, color: _webSaid!['ok'] == true ? p.text : p.negative, height: 1.45)),
          ),
      ],
    ];
  }
}
