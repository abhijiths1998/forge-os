import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/captions.dart';

const start = 1000000;

String cap(String id, int t, String speaker, String text) =>
    jsonEncode({'id': id, 't': start + t, 'u': start + t, 'speaker': speaker, 'text': text});

List<String> lines(List<CaptionLine> l) => [for (final c in l) '${c.start.inSeconds} ${c.speaker}: ${c.text}'];

void main() {
  test('the last version of each caption, in order, with who said it', () {
    final jsonl = [
      cap('a', 1000, 'Asha Rao', 'Hi every'),
      cap('b', 4000, 'Ben Ito', 'Morning.'),
      cap('a', 1000, 'Asha Rao', 'Hi everyone, let us start.'), // revised later
    ].join('\n');
    expect(lines(captionsFrom(jsonl, startMs: start)), ['1 Asha Rao: Hi everyone, let us start.', '4 Ben Ito: Morning.']);
  });

  test('a caption with no name continues the previous speaker', () {
    final jsonl = [cap('a', 0, 'Asha Rao', 'First point.'), cap('b', 2000, '', 'Second point.')].join('\n');
    expect(lines(captionsFrom(jsonl, startMs: start)), ['0 Asha Rao: First point.', '2 Asha Rao: Second point.']);
  });

  test('paused time is left out and the rest moves up', () {
    final jsonl = [
      cap('a', 1000, 'A', 'before'),
      cap('b', 12000, 'B', 'while paused'),
      cap('c', 30000, 'A', 'after'),
    ].join('\n');
    final l = captionsFrom(jsonl, startMs: start, pauses: [(start + 10000, start + 20000)]);
    expect(lines(l), ['1 A: before', '20 A: after']);
  });

  test('captions from before the start or after the end are dropped', () {
    final jsonl = [cap('a', -60000, 'A', 'old'), cap('b', 1000, 'B', 'kept'), cap('c', 90000, 'A', 'late')].join('\n');
    expect(lines(captionsFrom(jsonl, startMs: start, endMs: start + 60000)), ['1 B: kept']);
  });

  test('Teams rebuilding an entry does not repeat it', () {
    final jsonl = [
      cap('a', 1000, 'A', 'We ship on Friday'),
      cap('a2', 1500, 'A', 'We ship on Friday'), // same words, new entry
      cap('a3', 2000, 'A', 'We ship on Friday, after QA.'), // grew
    ].join('\n');
    expect(lines(captionsFrom(jsonl, startMs: start)), ['1 A: We ship on Friday, after QA.']);
  });

  test('a cut-off last line is ignored', () {
    final jsonl = '${cap('a', 0, 'A', 'ok')}\n{"id":"b","t":';
    expect(captionsFrom(jsonl, startMs: start), hasLength(1));
  });

  test('srt and plain text', () {
    final l = [
      CaptionLine(const Duration(seconds: 1), 'Asha', 'Hello.'),
      CaptionLine(const Duration(seconds: 3), 'Asha', 'Agenda first.'),
      CaptionLine(const Duration(minutes: 1, seconds: 5), 'Ben', 'Sure.'),
    ];
    expect(captionsToSrt(l), startsWith('1\n00:00:01,000 --> 00:00:03,000\nAsha: Hello.\n\n2\n00:00:03,000 --> 00:00:18,000\n'));
    expect(captionsToText(l), 'Asha: Hello. Agenda first.\nBen: Sure.\n');
  });

  test('splitSpeaker', () {
    expect(splitSpeaker('Asha Rao: we ship Friday'), ('Asha Rao', 'we ship Friday'));
    expect(splitSpeaker('no name here'), (null, 'no name here'));
  });

  test('Teams in a call: its microphone stop time is 0', () {
    const base = r'HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\microphone';
    const idle = '$base\\MSTeams_8wekyb3d8bbwe\r\n    LastUsedTimeStop    REG_QWORD    0x1dd5fb850802332\r\n';
    const inCall = '$base\\MSTeams_8wekyb3d8bbwe\r\n    LastUsedTimeStop    REG_QWORD    0x0\r\n';
    const other = '$base\\Microsoft.WindowsSoundRecorder_8wekyb3d8bbwe\r\n    LastUsedTimeStop    REG_QWORD    0x0\r\n';
    const classic = '$base\\NonPackaged\\C:#Users#me#AppData#Local#Microsoft#Teams#current#Teams.exe\r\n'
        '    LastUsedTimeStop    REG_QWORD    0x0\r\n';
    expect(teamsInCallFrom(idle), isFalse);
    expect(teamsInCallFrom(inCall), isTrue);
    expect(teamsInCallFrom(other + idle), isFalse);
    expect(teamsInCallFrom(classic), isTrue);
  });
}
