// The textures of one document's tiles (linux/runner/tiles.cc holds them).
import 'package:flutter/services.dart';

import '../engine/engine.dart';

class Placed {
  Placed(this.texture, this.col, this.row, this.twips, this.part);
  final int texture;
  final int col, row, twips, part;
}

class TileStore {
  TileStore(this.owner);

  static const _channel = MethodChannel('foundry/tiles');

  /// Which engine's slots these are.
  final int owner;
  final placed = <int, Placed>{};
  final _dropped = <int>{};

  int _key(int slot) => (owner << 32) | slot;

  Future<void> put(Tile t) async {
    final int? id;
    try {
      id = await _channel.invokeMethod<int>('update', {'key': _key(t.slot), 'width': t.width, 'height': t.height, 'pixels': t.pixels});
    } on MissingPluginException {
      return;
    }
    // Dropped while it was on its way.
    if (_dropped.remove(t.slot)) {
      _release(t.slot);
      return;
    }
    if (id != null) placed[t.slot] = Placed(id, t.col, t.row, t.twips, t.part);
  }

  void drop(int slot) {
    if (placed.remove(slot) != null) {
      _release(slot);
    } else {
      _dropped.add(slot);
    }
  }

  void _release(int slot) {
    _channel.invokeMethod<void>('drop', {'key': _key(slot)}).catchError((_) {});
  }

  void dispose() {
    for (final slot in placed.keys.toList()) {
      _release(slot);
    }
    placed.clear();
  }
}
