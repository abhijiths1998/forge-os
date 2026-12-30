// Etch: notes that can listen. Write notes; record a class, meeting or
// your screen into a note, and get its transcript and AI notes added to it.
import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import 'editor.dart';
import 'engine.dart';
import 'local_ai.dart';
import 'paths.dart';
import 'recorder.dart';
import 'store.dart';

void main() => runApp(const NotesApp());

class NotesApp extends StatefulWidget {
  const NotesApp({super.key});
  @override
  State<NotesApp> createState() => _NotesAppState();
}

class _NotesAppState extends State<NotesApp> {
  static const _window = MethodChannel('forge/window');
  ForgePalette _p = ForgePalette.current();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  final _navigator = GlobalKey<NavigatorState>();
  final _editorKey = GlobalKey<NoteEditorState>();
  final _search = TextEditingController();
  final _searchFocus = FocusNode();

  List<Note> notes = [];
  String? openDir;
  Live? live;
  Doctor? doc;
  bool panel = true;
  /// A narrow window has no room for the note and its recordings side by
  /// side: the recordings take the note's place while asked for.
  bool _narrow = false, _narrowPanel = false;
  Timer? _tick, _themePoll;
  int _n = 0;
  String _shown = '';
  AppLifecycleListener? _exit;

  @override
  void initState() {
    super.initState();
    _window.setMethodCallHandler((call) async {
      if (call.method == 'willClose') _editorKey.currentState?.flush();
      return null;
    });
    // Windows: closing the window asks the app first, so the note is saved.
    if (isWin) {
      _exit = AppLifecycleListener(onExitRequested: () async {
        _editorKey.currentState?.flush();
        return AppExitResponse.exit;
      });
    }
    _reload();
    if (notes.isNotEmpty) openDir = notes.first.dir;
    live = liveRecording();
    if (live != null) openDir = live!.note;
    _recheck();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick());
    _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
      final p = ForgePalette.current();
      if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    _themePoll?.cancel();
    _exit?.dispose();
    super.dispose();
  }

  Future<void> _recheck() async {
    final d = await doctor();
    if (mounted) setState(() => doc = d);
  }

  void _reload() {
    notes = listNotes();
    if (openDir != null && !notes.any((n) => n.dir == openDir)) openDir = null;
  }

  void _onTick() {
    _n++;
    live = liveRecording();
    if (_n % 2 == 0) {
      _mergeFinished();
      if (_n % 10 == 0) _recoverStale();
      if (isWin && _n % 4 == 0) _checkTeamsCall();
      _editorKey.currentState?.reloadIfChangedOnDisk();
      _reload();
    }
    // A rebuild is a frame on screen: only when there is something new to see.
    final now = _snapshot();
    if (now != _shown) setState(() => _shown = now);
  }

  /// What the clock can change: the recording, the notes, their ages and the
  /// open note's recordings.
  String _snapshot() {
    final open = _open;
    return [
      if (live case final l?) '${l.state} ${l.note} ${l.elapsed.inSeconds}',
      for (final n in notes)
        '${n.dir} ${n.title} ${n.preview} ${n.recordingCount} ${n.modified} ${fmtRelative(n.modified)}',
      if ((_narrow ? _narrowPanel : panel) && open != null)
        for (final r in recordingsOf(open)) '${r.dir} ${r.state} ${r.progress} ${r.media?.path} ${r.summaryText?.hashCode}',
    ].join('\n');
  }

  /// Finished recordings' AI notes go into their note, once.
  void _mergeFinished() {
    for (final n in notes) {
      final u = unmergedOf(n);
      if (u.isEmpty) continue;
      var saved = false;
      if (n.dir == openDir && _editorKey.currentState != null) {
        saved = _editorKey.currentState!.edit(u.applyTo);
      } else {
        try {
          n.file.writeAsStringSync(u.applyTo(n.file.readAsStringSync()));
          saved = true;
        } catch (_) {}
      }
      if (saved) {
        u.markDone();
        _toast('AI notes added to “${n.title}”');
      }
    }
  }

  /// A recording whose recorder died (crash, logout): let the engine keep
  /// what it got and process it.
  bool _recovering = false;
  Future<void> _recoverStale() async {
    if (_recovering || live != null) return;
    final stuck = notes.any((n) => recordingsOf(n).any((r) => r.state.live));
    if (!stuck) return;
    _recovering = true;
    await recoverRecording();
    _recovering = false;
  }

  /// Windows: when a Teams call starts, offer to record it; when it ends,
  /// offer to stop a recording made for it. Off with teams_detect=0.
  bool _inCall = false, _checkingCall = false;
  String? _callRecording; // the recording started for a Teams call
  Future<void> _checkTeamsCall() async {
    if (_checkingCall || readConfig()['teams_detect'] == '0') return;
    _checkingCall = true;
    final now = await teamsInCall();
    _checkingCall = false;
    if (!mounted || now == _inCall) return;
    _inCall = now;
    if (now && live == null) {
      _offer('Teams call started. Record it with who said what?', 'Record', () => _quickRecord(teamsCall: true));
    } else if (!now && live != null && live!.dir == _callRecording) {
      _callRecording = null;
      _offer('The Teams call ended.', 'Stop recording', () async {
        final e = await stopRecording();
        if (e != null) _toast(e);
      });
    }
  }

  void _offer(String msg, String action, VoidCallback onTap) => _messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg, style: TextStyle(color: _p.text)),
      action: SnackBarAction(label: action, textColor: _p.accent, onPressed: onTap),
      duration: const Duration(seconds: 30),
      backgroundColor: _p.surface,
      behavior: SnackBarBehavior.floating,
      width: 460,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));

  Note? get _open => notes.where((n) => n.dir == openDir).firstOrNull;

  void _toast(String msg) => _messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Text(msg, style: TextStyle(color: _p.text)),
      backgroundColor: _p.surface,
      behavior: SnackBarBehavior.floating,
      width: 420,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ));

  void _select(String dir) {
    _editorKey.currentState?.flush();
    setState(() {
      openDir = dir;
      _reload();
    });
  }

  void _newNote({String title = 'Untitled'}) {
    _editorKey.currentState?.flush();
    final n = createNote(title: title);
    _search.clear();
    setState(() {
      _reload();
      openDir = n.dir;
    });
  }

  /// [teamsCall]: a note "Teams call · (date)", with the microphone (your
  /// own voice isn't in what the speakers play).
  Future<void> _quickRecord({bool teamsCall = false}) async {
    if (live != null) {
      _select(live!.note);
      return;
    }
    // The engine makes the note and starts, or cleans up if it can't.
    _editorKey.currentState?.flush();
    // A Teams call with a captions area set: film the captions too.
    final err = teamsCall
        ? await quickRecording(title: 'Teams call', mic: true, region: isWin ? captionArea : null)
        : await quickRecording();
    if (err != null) {
      _toast(err);
      return;
    }
    if (teamsCall) _callRecording = liveRecording()?.dir;
    _search.clear();
    setState(() {
      panel = true;
      live = liveRecording();
      _reload();
      if (live != null) openDir = live!.note;
    });
  }

  Future<void> _deleteNote(Note n) async {
    final ok = await showDialog<bool>(
      context: _navigator.currentContext!,
      builder: (c) => AlertDialog(
        backgroundColor: _p.surface,
        title: const Text('Delete this note?'),
        content: Text('“${n.title}” and its recordings move to the Trash.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Move to Trash')),
        ],
      ),
    );
    if (ok != true) return;
    if (live?.note == n.dir) {
      _toast('Stop the recording first.');
      return;
    }
    if (await trash(n.dir)) {
      setState(() {
        openDir = null;
        _reload();
        if (notes.isNotEmpty) openDir = notes.first.dir;
      });
    } else {
      _toast('Could not move it to the Trash.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'Etch',
      color: Colors.transparent,
      theme: p.materialTheme().copyWith(dialogTheme: DialogThemeData(backgroundColor: p.surface)),
      scaffoldMessengerKey: _messenger,
      navigatorKey: _navigator,
      home: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyN, control: true): _newNote,
          const SingleActivator(LogicalKeyboardKey.keyF, control: true): () => _searchFocus.requestFocus(),
          const SingleActivator(LogicalKeyboardKey.keyR, control: true, shift: true): _quickRecord,
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            // Windows has no blur behind the window, so it is drawn solid there.
            backgroundColor: isWin ? p.window.withValues(alpha: 1) : p.window,
            body: LayoutBuilder(builder: (context, box) {
              _narrow = box.maxWidth < 880;
              final recordings = _open != null && (_narrow ? _narrowPanel : panel);
              return Row(children: [
                SizedBox(width: _narrow ? 230 : 290, child: _sidebar(p)),
                if (!_narrow) ...[
                  Expanded(child: _main(p)),
                  if (recordings) SizedBox(width: 340, child: _recorder(p)),
                ] else
                  Expanded(
                    child: Stack(children: [
                      // Kept alive, so what was typed is not lost.
                      Offstage(offstage: recordings, child: _main(p)),
                      if (recordings)
                        Column(children: [
                          Align(
                            alignment: Alignment.centerLeft,
                            child: TextButton.icon(
                              onPressed: () => setState(() => _narrowPanel = false),
                              icon: const Icon(Icons.arrow_back_rounded, size: 18),
                              label: const Text('Back to the note'),
                            ),
                          ),
                          Expanded(child: _recorder(p)),
                        ]),
                    ]),
                  ),
              ]);
            }),
          ),
        ),
      ),
    );
  }

  Widget _recorder(ForgePalette p) => RecorderPanel(
        key: ValueKey(_open!.dir),
        note: _open!,
        palette: p,
        live: live,
        doctor: doc,
        onToast: _toast,
        onChanged: () => setState(() {
          live = liveRecording();
          _reload();
        }),
        onGoToNote: _select,
        onRecheck: _recheck,
      );

  Widget _sidebar(ForgePalette p) {
    final q = _search.text.toLowerCase().trim();
    final shown = q.isEmpty
        ? notes
        : notes.where((n) => n.title.toLowerCase().contains(q) || readNote(n).toLowerCase().contains(q)).toList();
    return Container(
      color: p.sidebar,
      padding: EdgeInsets.fromLTRB(12, isWin ? 14 : 0, 12, 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // Windows draws its own title bar.
        if (!isWin) Transform.translate(offset: const Offset(-12, 0), child: SidebarHead(palette: p)),
        Row(children: [
          Icon(Icons.edit_note_rounded, color: p.accent),
          const SizedBox(width: 8),
          Expanded(child: Text('Notes', style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w700))),
          IconButton(
            tooltip: 'Settings',
            icon: Icon(Icons.tune_rounded, color: p.dimText, size: 20),
            onPressed: () => showDialog<void>(
              context: _navigator.currentContext!,
              builder: (_) => SettingsDialog(palette: p, doctor: doc),
            ).then((_) => _recheck()),
          ),
        ]),
        const SizedBox(height: 10),
        if (live != null) ...[_livePill(p, live!), const SizedBox(height: 10)],
        Row(children: [
          Expanded(child: PillButton(palette: p, label: 'New note', icon: Icons.add_rounded, filled: true, onTap: _newNote)),
          const SizedBox(width: 8),
          Tooltip(
            message: 'New note and start recording (Ctrl+Shift+R)',
            child: Material(
              color: live == null ? recRed : p.hover,
              shape: const CircleBorder(),
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: live == null ? _quickRecord : null,
                child: Padding(
                  padding: const EdgeInsets.all(9),
                  child: Icon(Icons.mic_rounded, size: 18, color: live == null ? Colors.white : p.dimText),
                ),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 10),
        TextField(
          controller: _search,
          focusNode: _searchFocus,
          style: TextStyle(color: p.text, fontSize: 13.5),
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Search notes',
            hintStyle: TextStyle(color: p.dimText),
            prefixIcon: Icon(Icons.search_rounded, color: p.dimText, size: 18),
            filled: true,
            fillColor: p.card,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: shown.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(top: 16),
                  child: Text(q.isEmpty ? 'No notes yet.' : 'Nothing matches.', style: TextStyle(color: p.dimText)),
                )
              : ListView.builder(
                  itemCount: shown.length,
                  itemBuilder: (_, i) => _noteTile(p, shown[i]),
                ),
        ),
      ]),
    );
  }

  Widget _livePill(ForgePalette p, Live l) {
    final paused = l.state == RecState.paused;
    return Material(
      color: recRed.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => _select(l.note),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
          child: Row(children: [
            if (paused) Icon(Icons.pause_rounded, size: 14, color: p.dimText) else const PulseDot(),
            const SizedBox(width: 8),
            Expanded(
              child: Text('${paused ? 'Paused' : 'Recording'}  ${fmtDur(l.elapsed)}',
                  style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontFeatures: const [FontFeature.tabularFigures()])),
            ),
            IconButton(
              tooltip: paused ? 'Resume' : 'Pause',
              visualDensity: VisualDensity.compact,
              icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 18, color: p.text),
              onPressed: () async {
                final e = await (paused ? resumeRecording() : pauseRecording());
                if (e != null) _toast(e);
              },
            ),
            IconButton(
              tooltip: 'Stop',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.stop_rounded, size: 18, color: recRed),
              onPressed: () async {
                final e = await stopRecording();
                if (e != null) _toast(e);
              },
            ),
          ]),
        ),
      ),
    );
  }

  Widget _noteTile(ForgePalette p, Note n) {
    final sel = n.dir == openDir;
    final recording = live?.note == n.dir;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Material(
        color: sel ? p.accent.withValues(alpha: 0.18) : Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          hoverColor: p.hover,
          onTap: () => _select(n.dir),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(
                  child: Text(n.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 13.5)),
                ),
                if (recording)
                  const Padding(padding: EdgeInsets.only(left: 6), child: PulseDot(size: 8))
                else if (n.recordingCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: Icon(Icons.graphic_eq_rounded, size: 14, color: p.dimText),
                  ),
              ]),
              const SizedBox(height: 2),
              Text(
                n.preview.isEmpty ? fmtRelative(n.modified) : '${fmtRelative(n.modified)}  ${n.preview}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: p.dimText, fontSize: 12, height: 1.35),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _main(ForgePalette p) {
    final n = _open;
    if (n == null) return _welcome(p);
    return NoteEditor(
      key: _editorKey,
      note: n,
      palette: p,
      onSaved: () => setState(_reload),
      onSaveFailed: _toast,
      toolbarTrailing: [
        IconButton(
          tooltip: panel && !_narrow ? 'Hide recordings' : 'Record & recordings',
          onPressed: () => setState(() => _narrow ? _narrowPanel = true : panel = !panel),
          icon: Badge(
            isLabelVisible: live != null && (_narrow || !panel),
            backgroundColor: recRed,
            smallSize: 8,
            child: Icon(panel && !_narrow ? Icons.view_sidebar_rounded : Icons.mic_none_rounded, color: p.dimText, size: 20),
          ),
        ),
        PopupMenuButton<String>(
          tooltip: 'More',
          icon: Icon(Icons.more_vert_rounded, color: p.dimText, size: 20),
          color: p.surface,
          onSelected: (v) {
            switch (v) {
              case 'folder':
                openFolder(n.dir);
              case 'copy':
                Clipboard.setData(ClipboardData(text: n.file.readAsStringSync()));
                _toast('Note copied as Markdown');
              case 'delete':
                _deleteNote(n);
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'copy', child: Text('Copy as Markdown')),
            PopupMenuItem(value: 'folder', child: Text('Show files')),
            PopupMenuItem(value: 'delete', child: Text('Delete note…')),
          ],
        ),
      ],
    );
  }

  Widget _welcome(ForgePalette p) {
    Widget step(IconData i, String a, String b) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(i, color: p.accent),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(a, style: TextStyle(color: p.text, fontWeight: FontWeight.w600)),
                Text(b, style: TextStyle(color: p.dimText, height: 1.4)),
              ]),
            ),
          ]),
        );
    return Center(
      // Scrolls when the window is too short for it.
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Notes that can listen.', style: TextStyle(color: p.text, fontSize: 26, fontWeight: FontWeight.w700)),
          const SizedBox(height: 18),
          step(Icons.edit_note_rounded, 'Write', 'Plain Markdown notes, saved as you type in Documents/Forge Notes.'),
          step(Icons.mic_rounded, 'Record a class, meeting or video',
              'Audio or the whole screen, with pause. Leave it running and get on with your work.'),
          step(
              Icons.auto_awesome_rounded,
              'Get the notes',
              claudeExe() != null || findOllama() != null || (nvidiaApiKey()?.isNotEmpty ?? false)
                  ? 'It transcribes on this computer, then AI notes (summary, deadlines, key terms) land in the note.'
                  : 'It transcribes on this computer, and the transcript lands in the note.'),
          const SizedBox(height: 22),
          Wrap(spacing: 10, runSpacing: 10, children: [
            PillButton(palette: p, label: 'New note', icon: Icons.add_rounded, filled: true, onTap: _newNote),
            PillButton(palette: p, label: 'New note and record', icon: Icons.mic_rounded, onTap: _quickRecord),
          ]),
        ]),
        ),
      ),
    );
  }
}

class SettingsDialog extends StatefulWidget {
  const SettingsDialog({super.key, required this.palette, required this.doctor});
  final ForgePalette palette;
  final Doctor? doctor;
  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final Map<String, String> c = readConfig();
  late String ai = c['ai'] ?? 'auto';
  late String style = const {'precise', 'standard', 'detailed'}.contains(c['style']) ? c['style']! : 'standard';
  late final model = TextEditingController(text: c['ollama_model'] ?? '');
  late String notesLang = c['notes_lang'] ?? 'English';
  late bool teamsCaptions = c['teams_captions'] != '0';
  late bool teamsDetect = c['teams_detect'] != '0';
  late final nvidiaModelController = TextEditingController(text: c['nvidia_model'] ?? '');
  late final nvidiaApiKeyController = TextEditingController(text: c['nvidia_api_key'] ?? '');
  List<String>? _nvidiaModels; // null = not loaded / load failed
  bool _loadingModels = false;
  String? _modelsError;
  ModelChoice? fits;

  @override
  void initState() {
    super.initState();
    detectDevice().then((d) {
      if (mounted) setState(() => fits = recommendModel(d));
    });
    if (_hasNvidiaKey) _loadNvidiaModels();
  }

  bool get _hasNvidiaKey =>
      (c['nvidia_api_key'] ?? '').trim().isNotEmpty || (Platform.environment['NVIDIA_API_KEY']?.isNotEmpty ?? false);

  /// Fills the model dropdown from the key's live /v1/models list.
  Future<void> _loadNvidiaModels() async {
    if (_loadingModels) return;
    setState(() {
      _loadingModels = true;
      _modelsError = null;
    });
    try {
      final models = await nvidiaModels();
      if (!mounted) return;
      setState(() {
        _nvidiaModels = models;
        _loadingModels = false;
        if (models.isEmpty) _modelsError = 'build.nvidia.com listed no models for this key.';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _modelsError = '$e';
        _loadingModels = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final d = widget.doctor;
    String avail(bool? ok) => ok == null ? '' : (ok ? '' : ' (not found)');
    return AlertDialog(
      backgroundColor: p.surface,
      title: const Text('Settings'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          SectionLabel('AI NOTES FROM RECORDINGS', palette: p),
          const SizedBox(height: 8),
          Segmented<String>(
            palette: p,
            // "Local" is Ollama: not offered until it is installed.
            options: {'auto': 'Auto', 'claude': 'Claude', if (findOllama() != null || ai == 'ollama') 'ollama': 'Local', 'none': 'Off', 'nvidia': 'NVIDIA'},
            value: ai,
            onChanged: (v) => setState(() => ai = v),
          ),
          const SizedBox(height: 8),
          Text(
            switch (ai) {
              'claude' => 'Uses the Claude Code CLI you are signed in to${avail(d?.claude)}. Best notes; the transcript is sent to Claude.',
              'ollama' => 'Uses Ollama on this computer${avail(d?.ollama)}. Private, slower on small models. '
                  '${d == null || d.localReady ? '' : isWin ? 'Not set up yet: run Etch setup again and tick AI notes.' : 'Not set up yet: ollama pull ${fits?.model ?? 'qwen3:4b'}'}',
              'nvidia' => 'Uses NVIDIA\'s cloud API (build.nvidia.com); the transcript is sent to NVIDIA. Needs an API key.',
              'none' => 'Transcript only.',
              _ => 'Claude if it is installed, ${findOllama() != null ? 'else the local model, ' : ''}else transcript only.${d == null ? '' : ' Now: ${d.ai}.'}',
            },
            style: TextStyle(color: p.dimText, fontSize: 12.5, height: 1.4),
          ),
          const SizedBox(height: 14),
          Segmented<String>(
            palette: p,
            options: const {'precise': 'Precise', 'standard': 'Standard', 'detailed': 'Detailed'},
            value: style,
            onChanged: (v) => setState(() => style = v),
          ),
          const SizedBox(height: 8),
          Text(
            switch (style) {
              'precise' => 'Terse, factual notes: a short summary, action items and key terms only.',
              'detailed' => 'Study-guide notes: emoji-headed sections, tables, code blocks and an exam-style takeaway checklist.',
              _ => 'Balanced notes: summary, action items, detailed notes, key terms, Q&A and to-review.',
            },
            style: TextStyle(color: p.dimText, fontSize: 12.5, height: 1.4),
          ),
          if (ai == 'ollama' || ai == 'auto' && findOllama() != null) ...[
            const SizedBox(height: 14),
            TextField(
              controller: model,
              style: TextStyle(color: p.text),
              decoration: InputDecoration(
                labelText: 'Local model',
                hintText: 'Same as Forge Mind (qwen3:4b)',
                helperText: fits == null ? null : 'Fits this computer: ${fits!.model} (${fits!.downloadGb} GB)',
                helperStyle: TextStyle(color: p.dimText),
                hintStyle: TextStyle(color: p.dimText),
              ),
            ),
          ],
          if (ai == 'nvidia') ...[
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: _nvidiaModels == null
                      ? TextField(
                          controller: nvidiaModelController,
                          style: TextStyle(color: p.text),
                          decoration: InputDecoration(
                            labelText: 'NVIDIA model',
                            hintText: defaultNvidiaModel,
                            helperText: 'Any model id from build.nvidia.com; empty = $defaultNvidiaModel',
                            helperStyle: TextStyle(color: p.dimText),
                            hintStyle: TextStyle(color: p.dimText),
                          ),
                        )
                      : Builder(builder: (context) {
                          final current = nvidiaModelController.text.trim();
                          final effective = current.isEmpty ? defaultNvidiaModel : current;
                          final items = {...?_nvidiaModels, defaultNvidiaModel, effective}.toList()..sort();
                          return DropdownButtonFormField<String>(
                            initialValue: effective,
                            isExpanded: true,
                            menuMaxHeight: 420,
                            dropdownColor: p.surface,
                            style: TextStyle(color: p.text, fontSize: 14),
                            decoration: InputDecoration(
                              labelText: 'NVIDIA model',
                              helperText: 'Free models on build.nvidia.com (this key’s catalog)',
                              helperStyle: TextStyle(color: p.dimText),
                            ),
                            items: [
                              for (final m in items)
                                DropdownMenuItem(value: m, child: Text(m, overflow: TextOverflow.ellipsis)),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              setState(() => nvidiaModelController.text = v);
                            },
                          );
                        }),
                ),
                IconButton(
                  tooltip: 'Reload models from build.nvidia.com',
                  onPressed: _loadingModels ? null : _loadNvidiaModels,
                  icon: _loadingModels
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : Icon(Icons.refresh, color: p.dimText),
                ),
              ],
            ),
            if (_modelsError != null) ...[
              const SizedBox(height: 6),
              Text(_modelsError!, style: TextStyle(color: Theme.of(context).colorScheme.error, fontSize: 11.5, height: 1.35)),
            ],
            const SizedBox(height: 14),
            TextField(
              controller: nvidiaApiKeyController,
              style: TextStyle(color: p.text),
              decoration: InputDecoration(
                labelText: 'NVIDIA API Key',
                hintText: 'nvapi-... (from build.nvidia.com)',
                helperText: c['nvidia_api_key']?.isNotEmpty == true
                    ? 'Saved'
                    : (Platform.environment['NVIDIA_API_KEY']?.isNotEmpty ?? false)
                        ? 'Not saved: using \$NVIDIA_API_KEY from the environment'
                        : 'Not set',
                helperStyle: TextStyle(color: p.dimText),
                hintStyle: TextStyle(color: p.dimText),
              ),
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
            ),
          ],
          if (ai != 'none')
            Row(children: [
              Expanded(
                child: Text('Write notes in (for recordings in several languages)',
                    style: TextStyle(color: p.text, fontSize: 13)),
              ),
              DropdownButton<String>(
                value: notesLang,
                underline: const SizedBox(),
                dropdownColor: p.surface,
                style: TextStyle(color: p.text, fontSize: 13),
                items: [
                  for (final l in {'English', 'Malayalam', 'Tamil', 'Hindi', notesLang})
                    DropdownMenuItem(value: l, child: Text(l)),
                ],
                onChanged: (v) => setState(() => notesLang = v ?? 'English'),
              ),
            ]),
          if (isWin) ...[
            const SizedBox(height: 20),
            SectionLabel('MICROSOFT TEAMS', palette: p),
            const SizedBox(height: 4),
            Row(children: [
              Expanded(child: Text('Who said what, from Teams live captions', style: TextStyle(color: p.text, fontSize: 13))),
              Switch(value: teamsCaptions, activeThumbColor: p.accent, onChanged: (v) => setState(() => teamsCaptions = v)),
            ]),
            Text(
              d != null && !d.teamsCaptions
                  ? 'Missing from this install. Reinstall Etch.'
                  : 'Turn on live captions in the meeting (More > Language and speech). The transcript then '
                      'comes from Teams, with each speaker’s name, instead of from the sound.',
              style: TextStyle(color: p.dimText, fontSize: 12.5, height: 1.4),
            ),
            Row(children: [
              Expanded(child: Text('Offer to record when a Teams call starts', style: TextStyle(color: p.text, fontSize: 13))),
              Switch(value: teamsDetect, activeThumbColor: p.accent, onChanged: (v) => setState(() => teamsDetect = v)),
            ]),
          ],
          const SizedBox(height: 20),
          SectionLabel('WHERE NOTES LIVE', palette: p),
          const SizedBox(height: 6),
          Row(children: [
            Expanded(child: SelectableText(notesRoot, style: TextStyle(color: p.text, fontSize: 13))),
            IconButton(
              tooltip: 'Open',
              icon: Icon(Icons.folder_open_rounded, color: p.dimText),
              onPressed: () => openFolder(notesRoot),
            ),
          ]),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            c['ai'] = ai;
            c['style'] = style;
            c['ollama_model'] = model.text.trim();
            c['notes_lang'] = notesLang;
            if (isWin) {
              c['teams_captions'] = teamsCaptions ? '1' : '0';
              c['teams_detect'] = teamsDetect ? '1' : '0';
            }
            c['nvidia_model'] = nvidiaModelController.text.trim();
            c['nvidia_api_key'] = nvidiaApiKeyController.text.trim(); // empty = forget it
            writeConfig(c);
            Navigator.pop(context);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
