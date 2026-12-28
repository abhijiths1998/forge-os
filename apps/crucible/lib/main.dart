// Crucible: Forge OS's setup. The screens run as the live user; everything
// that changes a disk is crucible-run's (see core/).
import 'dart:async';

import 'package:flutter/material.dart';

import 'app.dart';
import 'backend.dart';
import 'model.dart';

void main() {
  final model = Model(LiveBackend());
  runApp(CrucibleApp(model: model));
  unawaited(model.load());
}
