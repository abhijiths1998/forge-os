// Only the views that changed are sent to the screen. The framework's frame
// composites every view, so one figure ticking in the panel had the dock, the
// desktop widgets and the overlay commit their unchanged pictures too: four
// frames of the whole screen where one had something new.

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

mixin ChangedViewsOnly on RendererBinding {
  /// The views with something repainted this frame; null outside one.
  Set<PipelineOwner>? _dirty;

  /// What the last frame sent, for tests.
  @visibleForTesting
  Set<PipelineOwner> lastPainted = const {};

  @override
  PipelineOwner createRootPipelineOwner() => _RootOwner(this);

  @override
  Iterable<RenderView> get renderViews {
    final dirty = _dirty;
    if (dirty == null) return super.renderViews;
    return super.renderViews.where((v) => dirty.contains(v.owner));
  }

  @override
  void drawFrame() {
    try {
      super.drawFrame();
    } finally {
      _dirty = null;
    }
  }
}

/// Notes who is about to be painted: the list is emptied by painting. Between
/// that and the semantics, which close the frame, [ChangedViewsOnly.renderViews]
/// is what gets composited.
final class _RootOwner extends PipelineOwner {
  _RootOwner(this._binding) : super(onSemanticsUpdate: (_) {});
  final ChangedViewsOnly _binding;

  @override
  void flushPaint() {
    final dirty = <PipelineOwner>{};
    visitChildren((view) {
      // ignore: invalid_use_of_protected_member
      if (view.nodesNeedingPaint.isNotEmpty) dirty.add(view);
    });
    super.flushPaint();
    _binding._dirty = _binding.lastPainted = dirty;
  }

  @override
  void flushSemantics() {
    _binding._dirty = null;
    super.flushSemantics();
  }
}

/// The shell's binding.
class ShellBinding extends WidgetsFlutterBinding with ChangedViewsOnly {
  static ShellBinding? _instance;

  static void ensureInitialized() => _instance ??= ShellBinding();
}
