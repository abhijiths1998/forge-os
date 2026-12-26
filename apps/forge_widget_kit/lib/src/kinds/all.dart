// Every built-in widget kind.

import 'package:flutter/material.dart';

import '../kit.dart';
import 'clock.dart';
import 'countdown.dart';
import 'focus.dart';
import 'note.dart';
import 'system.dart';
import 'todo.dart';
import 'upnext.dart';
import 'world.dart';

void registerWidgets() {
  for (final k in [bigClockKind, clockKind, worldKind, countdownKind, systemKind, thermalKind, storageKind, batteryKind, upNextKind, todoKind, noteKind, focusKind]) {
    widgetKinds[k.id] = k;
  }
  // A widget that throws while building shows a quiet note in its card
  // instead of Flutter's red box.
  ErrorWidget.builder = (details) => Center(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: Text(
            'This widget hit an error:\n${details.exceptionAsString()}',
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 11, color: Color(0xFFE57373)),
          ),
        ),
      );
}
