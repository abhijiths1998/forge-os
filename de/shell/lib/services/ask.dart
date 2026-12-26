// The launcher's conversation with the local model: what was asked, how far
// the answer is, and the few turns a follow-up takes along. The work is in
// the bridge (Rust, off this thread); nothing here is saved.

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:forge_bridge/forge_bridge.dart';

const _starts = {
  'who', "who's", 'what', "what's", 'when', "when's", 'where', "where's", 'why', 'how', "how's", 'which', 'whose', 'is', 'are', 'am', 'was',
  'were', 'can', 'could', 'do', 'does', 'did', 'should', 'would', 'will', 'explain', 'summarise', 'summarize', 'tell',
};

/// Whether what is typed reads like a question (then "Ask" comes first).
bool readsLikeQuestion(String text) {
  final t = text.trim().toLowerCase();
  if (t.length > 3 && (t.endsWith('?') || t.endsWith('？'))) return true;
  final words = t.split(RegExp(r'\s+'));
  return words.length >= 3 && _starts.contains(words.first);
}

/// "1.2 of 2.5 GB".
String progressText(BigInt done, BigInt total) =>
    '${(done.toDouble() / 1e9).toStringAsFixed(1)} of ${(total.toDouble() / 1e9).toStringAsFixed(1)} GB';

class AskController extends ChangeNotifier {
  /// Counts across launchers, so a late answer never lands in a newer one.
  static int _last = 0;

  String question = '';
  String answer = '';

  /// Null: nothing has been asked.
  AskKind? phase;
  String detail = '';
  String size = '';
  bool fromFiles = false;

  /// For "no Ollama": it is installed, only not running.
  bool installed = false;
  BigInt done = BigInt.zero, total = BigInt.zero;
  List<TextHit> sources = const [];
  final _turns = <AskTurn>[];

  var _previous = const <String>[];
  var _model = '';
  var _skip = const <String>[];
  StreamSubscription<AskEvent>? _events;

  bool get active => phase != null;
  bool get running => switch (phase) {
        AskKind.searching || AskKind.sources || AskKind.loading || AskKind.thinking || AskKind.chunk || AskKind.pulling => true,
        _ => false,
      };
  List<AskTurn> get turns => List.unmodifiable(_turns);

  void _keep() {
    if (answer.trim().isNotEmpty) {
      _turns.add(AskTurn(question: question, answer: answer.trim(), fromFiles: fromFiles));
      if (_turns.length > 3) _turns.removeAt(0);
      _previous = [for (final s in sources) s.path];
    }
  }

  void ask(String text, {String model = '', List<String> skip = const []}) {
    _keep();
    question = text.trim();
    _model = model;
    _skip = skip;
    _start();
  }

  /// The same question again (after a download, or on the processor).
  void again({bool processor = false}) => _start(processor: processor);

  void _start({bool processor = false}) {
    answer = detail = size = '';
    sources = const [];
    fromFiles = false;
    phase = AskKind.thinking;
    final seq = _next();
    _listen(seq, askLocal(seq: BigInt.from(seq), question: question, history: [..._turns], previous: _previous, model: _model, skip: _skip, processor: processor));
  }

  /// Downloads the model: only ever from the row that says so.
  void download() {
    phase = AskKind.pulling;
    done = total = BigInt.zero;
    final seq = _next();
    _listen(seq, pullModel(seq: BigInt.from(seq), model: detail));
  }

  /// Stops whatever runs and takes the next number.
  int _next() {
    final seq = ++_last;
    cancelAsk(seq: BigInt.from(seq));
    _events?.cancel();
    _events = null;
    notifyListeners();
    return seq;
  }

  void _listen(int seq, Stream<AskEvent> stream) {
    _events = stream.listen((e) {
      if (seq == _last) _apply(e);
    }, onError: (Object error) {
      if (seq != _last) return;
      phase = AskKind.failed;
      detail = '$error';
      notifyListeners();
    });
  }

  void _apply(AskEvent e) {
    switch (e.kind) {
      case AskKind.chunk:
        answer += e.text;
      case AskKind.sources:
        sources = e.sources;
        fromFiles = true;
      case AskKind.pulling:
        done = e.done;
        total = e.total;
      case AskKind.pulled:
        _start();
        return;
      case AskKind.done:
        fromFiles = e.fromFiles;
      case AskKind.noOllama:
        installed = e.fromFiles;
        detail = e.text;
      default:
        detail = e.text;
        size = e.size;
    }
    phase = e.kind;
    notifyListeners();
  }

  /// Esc: what has arrived stays.
  void stop() {
    if (!running) return;
    phase = AskKind.stopped;
    _next();
  }

  void clear() {
    if (!active && _turns.isEmpty) return;
    phase = null;
    question = answer = detail = '';
    sources = const [];
    _previous = const [];
    _turns.clear();
    _next();
  }
}
