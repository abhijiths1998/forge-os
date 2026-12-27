// Weld: the phone link for Forge OS. A window over KDE Connect's daemon, which
// does the pairing, the encryption and the network. `weld status|send|ring|
// clipboard` never gets here: the runner execs the command-line program.
import 'package:flutter/material.dart';

import 'ui/app.dart';

void main() => runApp(const WeldApp());
