// The right-hand panel: record (audio or screen, pause/resume), import a
// file, and the note's recordings with their transcripts.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';
import 'package:path/path.dart' as pth;

import 'store.dart';

const recRed = Color(0xFFFF5C6C);

class RecorderPanel extends StatefulWidget {
  const RecorderPanel({
    super.key,
    required this.note,
    required this.palette,
    required this.live,
    required this.doctor,
    required this.onToast,
    required this.onChanged,
    required this.onGoToNote,
    required this.onRecheck,
  });
  final Note note;
  final ForgePalette palette;
  final Live? live;
  final Doctor? doctor;
  final void Function(String) onToast;
  final VoidCallback onChanged;
  final void Function(String noteDir) onGoToNote;
  final VoidCallback onRecheck;

  @override
  State<RecorderPanel> createState() => _RecorderPanelState();
}

class _RecorderPanelState extends State<RecorderPanel> {
  late bool mic;
  late List<String> langs; // spoken in the recordings, in the order picked
  bool busy = false;
  String? setupText;
  String? setupProgress;

  @override
  void initState() {
    super.initState();
    final c = readConfig();
    mic = c['mic'] == '1';
    langs = parseLangs(c['langs'] ?? c['lang']).where(languages.containsKey).toList();
    if (langs.isEmpty) langs = ['en'];
  }

  void _saveDefaults() {
    final c = readConfig();
    c['mic'] = mic ? '1' : '0';
    c['langs'] = langs.join(',');
    c['lang'] = langs.length == 1 ? langs.first : 'auto'; // the Linux engine reads one
    writeConfig(c);
  }

  void _toggleLang(String l) {
    setState(() {
      if (langs.contains(l)) {
        if (langs.length > 1) langs.remove(l);
      } else {
        langs.add(l);
      }
    });
    _saveDefaults();
  }

  Future<void> _act(Future<String?> Function() f) async {
    setState(() => busy = true);
    final err = await f();
    if (!mounted) return;
    setState(() => busy = false);
    if (err != null) widget.onToast(err);
    widget.onChanged();
  }

  Future<void> _start(bool screen) async {
    _saveDefaults();
    await _act(() => startRecording(widget.note, screen: screen, mic: mic, langs: langs));
  }

  /// A captions recording: the saved box around the captions, or drag one now.
  Future<void> _startCaptions() async {
    _saveDefaults();
    var area = captionArea;
    if (area == null) {
      widget.onToast('Drag a box around where the captions appear.');
      area = await pickCaptionArea();
      if (area == null || !mounted) return;
    }
    await _act(() => startRecording(widget.note, screen: false, mic: mic, langs: langs, region: area));
  }

  Future<void> _import() async {
    const group = XTypeGroup(label: 'Audio or video', extensions: [
      'mp3', 'm4a', 'wav', 'ogg', 'opus', 'flac', 'aac', 'wma', 'mp4', 'mkv', 'webm', 'mov', 'avi',
    ]);
    final f = await openFile(acceptedTypeGroups: [group]);
    if (f == null) return;
    await importFile(widget.note, f.path, langs);
    widget.onToast('Transcribing ${pth.basename(f.path)}…');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    widget.onChanged();
  }

  Future<void> _setup() async {
    setState(() {
      setupText = 'Starting…';
      setupProgress = null;
    });
    try {
      await for (final s in setupModels(langs: langs)) {
        if (!mounted) return;
        setState(() => s.endsWith('%') ? setupProgress = s : setupText = s);
      }
      widget.onToast('Speech model ready');
    } catch (_) {
      widget.onToast('Download failed. Check your connection and try again.');
    }
    if (mounted) setState(() => setupText = null);
    widget.onRecheck();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final recs = recordingsOf(widget.note);
    final live = widget.live;
    final d = widget.doctor;
    return Container(
      color: p.sidebar,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 24),
        children: [
          if (d != null && (!d.engineFound || !d.whisper || !d.model)) ...[_setupCard(p, d), const SizedBox(height: 12)],
          if (live == null)
            _idleCard(p)
          else if (live.note == widget.note.dir)
            LiveCard(live: live, palette: p, busy: busy,
                onPause: () => _act(pauseRecording), onResume: () => _act(resumeRecording), onStop: () => _act(stopRecording))
          else
            _elsewhereCard(p, live),
          const SizedBox(height: 18),
          if (recs.isNotEmpty) ...[
            SectionLabel('RECORDINGS', palette: p),
            const SizedBox(height: 6),
            for (final r in recs)
              if (!r.state.live || live?.dir != r.dir)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: RecordingCard(rec: r, palette: p, onToast: widget.onToast, onChanged: widget.onChanged),
                ),
          ],
        ],
      ),
    );
  }

  Widget _setupCard(ForgePalette p, Doctor d) {
    final String msg;
    Widget? action;
    if (!d.engineFound) {
      msg = 'The recorder (forge-notes-rec) is missing. Reinstall Forge Notes.';
    } else if (!d.whisper) {
      msg = isWin ? 'Transcription is missing from this install. Reinstall Forge Notes.' : 'Transcription needs whisper.cpp:\nsudo pacman -S whisper-cpp';
    } else {
      msg = 'Transcription runs on this computer. It needs a one-time download of the speech model (550 MB).';
      action = setupText != null
          ? Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('$setupText ${setupProgress ?? ''}', style: TextStyle(color: p.dimText, fontSize: 12)),
              const SizedBox(height: 6),
              LinearProgressIndicator(
                value: setupProgress == null ? null : (double.tryParse(setupProgress!.replaceAll('%', '')) ?? 0) / 100,
                color: p.accent,
                backgroundColor: p.hover,
              ),
            ])
          : PillButton(palette: p, label: 'Download', icon: Icons.download_rounded, filled: true, onTap: _setup);
    }
    return GlassCard(
      palette: p,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.info_outline_rounded, color: p.accent, size: 18),
          const SizedBox(width: 8),
          Text('Set up transcription', style: TextStyle(color: p.text, fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 8),
        SelectableText(msg, style: TextStyle(color: p.dimText, height: 1.4)),
        if (action != null) ...[const SizedBox(height: 12), action],
      ]),
    );
  }

  Widget _idleCard(ForgePalette p) {
    final screenOk = widget.doctor?.screen ?? true;
    return GlassCard(
      palette: p,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Listen in', style: TextStyle(color: p.text, fontWeight: FontWeight.w700, fontSize: 15)),
        const SizedBox(height: 4),
        Text('Records what your computer plays: a class, meeting or video. Then writes a transcript and notes into this note.',
            style: TextStyle(color: p.dimText, fontSize: 12.5, height: 1.4)),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: _bigButton(p, Icons.mic_rounded, 'Audio', busy ? null : () => _start(false), recRed),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Tooltip(
              message: screenOk
                  ? 'Record the screen and its sound'
                  : isWin
                      ? 'Screen recording is missing from this install. Reinstall Forge Notes.'
                      : 'Needs gpu-screen-recorder:\nsudo pacman -S gpu-screen-recorder',
              child: _bigButton(p, Icons.screenshot_monitor_rounded, 'Screen', busy || !screenOk ? null : () => _start(true), p.accent),
            ),
          ),
          if (isWin) ...[
            const SizedBox(width: 8),
            Expanded(
              child: Tooltip(
                message: 'Film only the live captions (Teams, Zoom, Meet...) with the sound;\n'
                    'afterwards they become a transcript with who said what',
                child: _bigButton(p, Icons.closed_caption_rounded, 'Captions',
                    busy || !screenOk ? null : _startCaptions, const Color(0xFF7E57C2)),
              ),
            ),
          ],
        ]),
        if (isWin && captionArea != null)
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: busy ? null : () async {
                if (await pickCaptionArea() != null) widget.onToast('Captions area saved');
                setState(() {});
              },
              child: Text('Change captions area', style: TextStyle(color: p.dimText, fontSize: 12)),
            ),
          ),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: Text('Also my microphone', style: TextStyle(color: p.text, fontSize: 13))),
          Switch(value: mic, activeThumbColor: p.accent, onChanged: (v) => setState(() => mic = v)),
        ]),
        const SizedBox(height: 6),
        Text('Languages spoken', style: TextStyle(color: p.text, fontSize: 13)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final e in languages.entries)
            FilterChip(
              label: Text(e.value, style: TextStyle(fontSize: 12, color: langs.contains(e.key) ? Colors.white : p.text)),
              selected: langs.contains(e.key),
              showCheckmark: false,
              selectedColor: p.accent,
              backgroundColor: p.card,
              side: BorderSide.none,
              visualDensity: VisualDensity.compact,
              onSelected: (_) => _toggleLang(e.key),
            ),
        ]),
        ..._languageHints(p),
        const SizedBox(height: 10),
        PillButton(palette: p, label: 'Transcribe a file…', icon: Icons.upload_file_rounded, onTap: _import),
      ]),
    );
  }

  /// Under the language chips: what picking several means here, and the
  /// download for languages with a better model.
  List<Widget> _languageHints(ForgePalette p) {
    final d = widget.doctor;
    final small = TextStyle(color: p.dimText, fontSize: 12, height: 1.4);
    if (d == null || !d.engineFound) return const [];
    final out = <Widget>[];
    if (langs.length > 1) {
      out.add(Text(
        d.mixedLangs
            ? 'Each sentence is transcribed in whichever of these it is in.'
            : isWin
                ? 'Mixed languages need the newer transcriber: reinstall Forge Notes. Until then, one language is guessed for the whole recording.'
                : 'On Linux one language is guessed for the whole recording.',
        style: small,
      ));
    }
    final missing = d.mixedLangs ? langs.where((l) => !d.hasLangModel(l)).toList() : const <String>[];
    if (missing.isNotEmpty && d.whisper && d.model) {
      final mb = missing.fold<int>(0, (s, l) => s + langModels[l]!.mb);
      out.add(const SizedBox(height: 6));
      if (setupText != null) {
        out.addAll([
          Text('$setupText ${setupProgress ?? ''}', style: small),
          const SizedBox(height: 4),
          LinearProgressIndicator(
            value: setupProgress == null ? null : (double.tryParse(setupProgress!.replaceAll('%', '')) ?? 0) / 100,
            color: p.accent,
            backgroundColor: p.hover,
          ),
        ]);
      } else {
        out.add(Row(children: [
          Expanded(
            child: Text('Much better ${missing.map(languageName).join(' and ')}: a model trained on it ($mb MB).',
                style: small),
          ),
          const SizedBox(width: 8),
          PillButton(palette: p, label: 'Download', icon: Icons.download_rounded, onTap: _setup),
        ]));
      }
    }
    return [if (out.isNotEmpty) const SizedBox(height: 6), ...out];
  }

  Widget _bigButton(ForgePalette p, IconData icon, String label, VoidCallback? onTap, Color c) => Material(
        color: onTap == null ? p.hover : c.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 14),
            child: Column(children: [
              Icon(icon, color: onTap == null ? p.dimText : Colors.white),
              const SizedBox(height: 4),
              Text(label,
                  style: TextStyle(color: onTap == null ? p.dimText : Colors.white, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
      );

  Widget _elsewhereCard(ForgePalette p, Live live) {
    final title = titleOf(_readOr(pth.join(live.note, 'note.md')));
    return GlassCard(
      palette: p,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const PulseDot(),
          const SizedBox(width: 8),
          Expanded(
            child: Text('${live.state == RecState.paused ? 'Paused' : 'Recording'} in “$title”',
                style: TextStyle(color: p.text, fontWeight: FontWeight.w600)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(fmtDur(live.elapsed), style: TextStyle(color: p.dimText, fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(height: 10),
        Row(children: [
          PillButton(palette: p, label: 'Go to note', onTap: () => widget.onGoToNote(live.note)),
          const SizedBox(width: 8),
          PillButton(palette: p, label: 'Stop', icon: Icons.stop_rounded, onTap: busy ? null : () => _act(stopRecording)),
        ]),
      ]),
    );
  }
}

String _readOr(String path) {
  try {
    return File(path).readAsStringSync();
  } catch (_) {
    return '';
  }
}

// ---------------- live card ----------------

class LiveCard extends StatefulWidget {
  const LiveCard({super.key, required this.live, required this.palette, required this.busy,
      required this.onPause, required this.onResume, required this.onStop});
  final Live live;
  final ForgePalette palette;
  final bool busy;
  final VoidCallback onPause, onResume, onStop;

  @override
  State<LiveCard> createState() => _LiveCardState();
}

class _LiveCardState extends State<LiveCard> {
  final meter = LevelMeter();
  StreamSubscription<double>? _sub;
  final List<double> history = List<double>.filled(48, 0, growable: true);
  DateTime _lastSound = DateTime.now();

  @override
  void initState() {
    super.initState();
    meter.start();
    _sub = meter.levels.listen((v) {
      if (!mounted) return;
      if (widget.live.state == RecState.paused) v = 0;
      setState(() {
        history
          ..removeAt(0)
          ..add(v);
        if (v > 0.01) _lastSound = DateTime.now();
      });
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    meter.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final paused = widget.live.state == RecState.paused;
    final silent = !paused && DateTime.now().difference(_lastSound).inSeconds >= 15;
    return GlassCard(
      palette: p,
      selected: true,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (paused) Icon(Icons.pause_rounded, color: p.dimText, size: 16) else const PulseDot(),
          const SizedBox(width: 8),
          Text(
              paused
                  ? 'Paused'
                  : switch (widget.live.mode) {
                      'screen' => 'Recording screen',
                      'captions' => 'Recording captions',
                      _ => 'Recording audio',
                    },
              style: TextStyle(color: paused ? p.dimText : recRed, fontWeight: FontWeight.w700)),
        ]),
        const SizedBox(height: 8),
        Text(fmtDur(widget.live.elapsed),
            style: TextStyle(color: p.text, fontSize: 40, fontWeight: FontWeight.w300,
                fontFeatures: const [FontFeature.tabularFigures()])),
        const SizedBox(height: 10),
        SizedBox(
          height: 40,
          child: CustomPaint(painter: WavePainter(history, paused ? p.dimText : p.accent, recRed)),
        ),
        const SizedBox(height: 6),
        Text(
          paused
              ? 'Nothing is recorded while paused.'
              : silent
                  ? 'No sound for a while. Is the class playing, and not muted in the app or tab?'
                  : 'Hearing your computer’s sound.',
          style: TextStyle(color: silent ? const Color(0xFFFFC857) : p.dimText, fontSize: 12),
        ),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(
            child: PillButton(
              palette: p,
              label: paused ? 'Resume' : 'Pause',
              icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              onTap: widget.busy ? null : (paused ? widget.onResume : widget.onPause),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: recRed,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: widget.busy ? null : widget.onStop,
                child: const Padding(
                  padding: EdgeInsets.symmetric(vertical: 9),
                  child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.stop_rounded, color: Colors.white, size: 18),
                    SizedBox(width: 6),
                    Text('Stop', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600)),
                  ]),
                ),
              ),
            ),
          ),
        ]),
        const SizedBox(height: 8),
        Text('Keeps recording if you close the window. Super+Alt+Shift+N pauses.',
            style: TextStyle(color: p.dimText.withValues(alpha: 0.8), fontSize: 11)),
      ]),
    );
  }
}

class WavePainter extends CustomPainter {
  WavePainter(this.levels, this.low, this.high);
  final List<double> levels;
  final Color low, high;
  @override
  void paint(Canvas canvas, Size size) {
    final n = levels.length;
    final w = size.width / n;
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i < n; i++) {
      final v = math.sqrt(levels[i]);
      final h = math.max(3.0, v * size.height);
      paint
        ..color = Color.lerp(low, high, v)!.withValues(alpha: 0.35 + 0.65 * (i / n))
        ..strokeWidth = math.max(2.0, w * 0.55);
      final x = i * w + w / 2;
      canvas.drawLine(Offset(x, size.height / 2 - h / 2), Offset(x, size.height / 2 + h / 2), paint);
    }
  }

  @override
  bool shouldRepaint(covariant WavePainter old) => true;
}

class PulseDot extends StatefulWidget {
  const PulseDot({super.key, this.size = 10});
  final double size;
  @override
  State<PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<PulseDot> with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100))..repeat(reverse: true);
  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FadeTransition(
        opacity: Tween(begin: 0.35, end: 1.0).animate(_c),
        child: Container(
            width: widget.size, height: widget.size, decoration: const BoxDecoration(color: recRed, shape: BoxShape.circle)),
      );
}

// ---------------- a finished recording ----------------

class RecordingCard extends StatelessWidget {
  const RecordingCard({super.key, required this.rec, required this.palette, required this.onToast, required this.onChanged});
  final Recording rec;
  final ForgePalette palette;
  final void Function(String) onToast;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final p = palette;
    final st = rec.state;
    final prog = st == RecState.transcribing ? rec.progress : null;
    final icon = switch (rec.mode) {
      'screen' => Icons.screenshot_monitor_rounded,
      'captions' => Icons.closed_caption_rounded,
      'import' => Icons.upload_file_rounded,
      _ => Icons.mic_rounded,
    };
    final when = rec.when;
    final len = rec.length;
    final hasTranscript = rec.transcript.existsSync();
    return GlassCard(
      palette: p,
      padding: const EdgeInsets.all(12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, size: 18, color: p.dimText),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(when == null ? rec.stamp : fmtWhen(when),
                  style: TextStyle(color: p.text, fontWeight: FontWeight.w600, fontSize: 13)),
              Text(
                [
                  if (len != null) fmtDur(len),
                  if (rec.mode == 'import') rec.meta['source'] ?? 'file',
                  if (rec.fromTeams) 'Teams captions',
                  if (rec.mixed && (rec.meta['langs_heard'] ?? '').isNotEmpty)
                    rec.meta['langs_heard']!.split(',').map((e) => languageName(e.split(':').first)).join(', '),
                  st.label + (prog != null ? ' $prog%' : ''),
                ].join(' · '),
                style: TextStyle(
                    color: st == RecState.failed ? p.negative : (st.busy ? p.accent : p.dimText), fontSize: 12),
              ),
            ]),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            icon: Icon(Icons.more_horiz_rounded, color: p.dimText, size: 20),
            color: p.surface,
            onSelected: (v) async {
              switch (v) {
                case 'folder':
                  await openFolder(rec.dir);
                case 'redo':
                  await redoSummary(rec);
                  onToast('Writing AI notes again…');
                case 'again':
                  await retranscribe(rec);
                  onToast('Transcribing again…');
                case 'whisper':
                  await retranscribe(rec, whisper: true);
                  onToast('Transcribing from the sound…');
                case 'copy':
                  await Clipboard.setData(ClipboardData(text: rec.transcript.readAsStringSync()));
                  onToast('Transcript copied');
                case 'delete':
                  if (await _confirmDelete(context)) {
                    await trash(rec.dir);
                    onChanged();
                  }
              }
            },
            itemBuilder: (_) => [
              if (hasTranscript) const PopupMenuItem(value: 'copy', child: Text('Copy transcript')),
              if (hasTranscript && !st.busy) const PopupMenuItem(value: 'redo', child: Text('Rewrite AI notes')),
              if (rec.media != null && !st.busy)
                PopupMenuItem(
                  value: rec.fromTeams ? 'whisper' : 'again',
                  child: Text(rec.fromTeams
                      ? 'Transcribe from the sound instead'
                      : rec.hasCaptions && !rec.mixed
                          ? 'Use the Teams captions (who said what)'
                          : 'Transcribe again'),
                ),
              const PopupMenuItem(value: 'folder', child: Text('Show files')),
              const PopupMenuItem(value: 'delete', child: Text('Delete recording…')),
            ],
          ),
        ]),
        if (st.busy) ...[
          const SizedBox(height: 8),
          LinearProgressIndicator(value: prog == null ? null : prog / 100, color: p.accent, backgroundColor: p.hover),
        ],
        if (st == RecState.failed && rec.errorText != null) ...[
          const SizedBox(height: 8),
          SelectableText(rec.errorText!, style: TextStyle(color: p.dimText, fontFamily: 'monospace', fontSize: 11)),
        ],
        if (rec.media != null || hasTranscript) ...[
          const SizedBox(height: 10),
          Wrap(spacing: 6, runSpacing: 6, children: [
            if (rec.media != null)
              PillButton(palette: p, label: rec.mode == 'audio' ? 'Play' : 'Watch', icon: Icons.play_arrow_rounded,
                  onTap: () => openMedia(rec)),
            if (hasTranscript)
              PillButton(palette: p, label: 'Transcript', icon: Icons.subject_rounded,
                  onTap: () => showDialog<void>(context: context, builder: (_) => TranscriptDialog(rec: rec, palette: p))),
          ]),
        ],
      ]),
    );
  }

  Future<bool> _confirmDelete(BuildContext context) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          backgroundColor: palette.surface,
          title: const Text('Delete this recording?'),
          content: const Text('The audio/video and transcript move to the Trash. Notes already in the note stay.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Move to Trash')),
          ],
        ),
      ) ??
      false;
}

class TranscriptDialog extends StatefulWidget {
  const TranscriptDialog({super.key, required this.rec, required this.palette});
  final Recording rec;
  final ForgePalette palette;
  @override
  State<TranscriptDialog> createState() => _TranscriptDialogState();
}

class _TranscriptDialogState extends State<TranscriptDialog> {
  late final List<Segment> segs = widget.rec.segments();
  late final String plain = widget.rec.transcript.existsSync() ? widget.rec.transcript.readAsStringSync() : '';
  String q = '';

  @override
  Widget build(BuildContext context) {
    final p = widget.palette;
    final ql = q.toLowerCase();
    final shown = q.isEmpty
        ? segs
        : segs.where((s) => s.text.toLowerCase().contains(ql) || (s.speaker ?? '').toLowerCase().contains(ql)).toList();
    return Dialog(
      // Opaque: the glass surface lets the note show through the text.
      backgroundColor: p.surface.withValues(alpha: 1),
      insetPadding: const EdgeInsets.all(40),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
        child: Column(children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 18, 12, 8),
            child: Row(children: [
              Text('Transcript', style: TextStyle(color: p.text, fontSize: 18, fontWeight: FontWeight.w700)),
              const SizedBox(width: 16),
              Expanded(
                child: TextField(
                  autofocus: true,
                  style: TextStyle(color: p.text),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: 'Search',
                    hintStyle: TextStyle(color: p.dimText),
                    prefixIcon: Icon(Icons.search_rounded, color: p.dimText, size: 20),
                    filled: true,
                    fillColor: p.card,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide.none),
                  ),
                  onChanged: (v) => setState(() => q = v),
                ),
              ),
              IconButton(
                tooltip: 'Copy all',
                icon: Icon(Icons.copy_rounded, color: p.dimText),
                onPressed: () => Clipboard.setData(ClipboardData(text: plain)),
              ),
              IconButton(icon: Icon(Icons.close_rounded, color: p.dimText), onPressed: () => Navigator.pop(context)),
            ]),
          ),
          if (segs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text('Click a time to play from there.', style: TextStyle(color: p.dimText, fontSize: 12)),
              ),
            ),
          Expanded(
            child: segs.isEmpty
                ? SingleChildScrollView(
                    padding: const EdgeInsets.all(22),
                    child: SelectableText(plain, style: TextStyle(color: p.text, height: 1.6)),
                  )
                : SelectionArea(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(22, 8, 22, 22),
                      itemCount: shown.length,
                      itemBuilder: (_, i) => Padding(
                        // More room where the speaker changes.
                        padding: EdgeInsets.only(
                            top: i > 0 && shown[i].speaker != null && shown[i - 1].speaker != shown[i].speaker ? 12 : 4,
                            bottom: 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          SizedBox(
                            width: 70,
                            child: InkWell(
                              onTap: () => openMedia(widget.rec, at: shown[i].start),
                              child: Text(fmtDur(shown[i].start),
                                  style: TextStyle(color: p.accent, fontSize: 12.5,
                                      fontFeatures: const [FontFeature.tabularFigures()])),
                            ),
                          ),
                          Expanded(
                            child: Text.rich(
                              TextSpan(children: [
                                if (shown[i].lang != null && shown[i].lang!.isNotEmpty)
                                  TextSpan(
                                    text: '${shown[i].lang!.toUpperCase()}  ',
                                    style: TextStyle(color: p.dimText, fontSize: 11, fontWeight: FontWeight.w600),
                                  ),
                                // The name when the speaker changes, like a chat.
                                if (shown[i].speaker != null && (i == 0 || shown[i - 1].speaker != shown[i].speaker))
                                  TextSpan(
                                    text: '${shown[i].speaker}  ',
                                    style: TextStyle(color: _speakerColor(shown[i].speaker!, p), fontWeight: FontWeight.w700),
                                  ),
                                TextSpan(text: shown[i].text),
                              ]),
                              style: TextStyle(color: p.text, height: 1.5),
                            ),
                          ),
                        ]),
                      ),
                    ),
                  ),
          ),
        ]),
      ),
    );
  }
}

/// A steady colour per speaker (same name, same colour), readable on the
/// theme's background.
Color _speakerColor(String name, ForgePalette p) {
  var h = 0;
  for (final c in name.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  final dark = p.text.computeLuminance() > 0.5; // light text: dark theme
  return HSLColor.fromAHSL(1, (h % 360).toDouble(), 0.6, dark ? 0.72 : 0.38).toColor();
}
