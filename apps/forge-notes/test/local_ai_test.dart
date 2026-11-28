import 'package:flutter_test/flutter_test.dart';
import 'package:forge_notes/local_ai.dart';

String? pick({double ram = 0, double vram = 0}) =>
    recommendModel(Device(ramMb: (ram * 1024).round(), vramMb: (vram * 1024).round(), gpu: 'GPU'))?.model;

void main() {
  test('the graphics card decides when it has enough memory', () {
    expect(pick(ram: 32, vram: 24), 'qwen3:14b');
    expect(pick(ram: 32, vram: 16), 'qwen3:14b');
    expect(pick(ram: 16, vram: 12), 'qwen3:8b');
    expect(pick(ram: 16, vram: 8), 'qwen3:8b');
    expect(pick(ram: 24, vram: 6), 'qwen3:4b'); // RTX 3050 6 GB
    expect(pick(ram: 8, vram: 4), 'qwen3:4b');
  });

  test('without one, the memory does (the processor runs it)', () {
    expect(pick(ram: 32, vram: 2), 'qwen3:4b');
    expect(pick(ram: 15.6), 'qwen3:4b'); // "16 GB" as Windows reports it
    expect(pick(ram: 7.7), 'qwen3:1.7b');
    expect(pick(ram: 4), isNull);
  });

  test('the reason names the card or the memory', () {
    expect(recommendModel(const Device(ramMb: 16384, vramMb: 8192, gpu: 'RTX 4060'))!.why, 'your RTX 4060 (8 GB)');
    expect(recommendModel(const Device(ramMb: 16384, vramMb: 0))!.why, "this computer's 16 GB of memory");
  });

  test('model names as Ollama lists them', () {
    expect(fullModelName('qwen3'), 'qwen3:latest');
    expect(fullModelName('qwen3:8b'), 'qwen3:8b');
    expect(fullModelName('hf.co/user/model'), 'hf.co/user/model:latest');
  });

  test('pull progress adds up the files of a model', () {
    final pr = PullProgress();
    expect(pr.add({'status': 'pulling manifest'}), isNull);
    pr.add({'status': 'pulling a', 'digest': 'a', 'total': 300, 'completed': 150});
    pr.add({'status': 'pulling b', 'digest': 'b', 'total': 100});
    expect(pr.total, 400);
    expect(pr.fraction, closeTo(150 / 400, 1e-9));
    pr.add({'status': 'pulling a', 'digest': 'a', 'total': 300, 'completed': 300});
    pr.add({'status': 'pulling b', 'digest': 'b', 'total': 100, 'completed': 100});
    expect(pr.fraction, 1);
    expect(pr.done, isFalse);
    pr.add({'status': 'success'});
    expect(pr.done, isTrue);
    expect(PullProgress().add({'error': 'pull model manifest: file does not exist'}), contains('does not exist'));
  });

  test('sizes', () {
    expect(sizeText(1953925384), '2.0 GB');
    expect(sizeText(45960996), '46 MB');
  });
}
