// The window: devices on the left, the chosen one's page on the right, and the
// states where there is nothing to choose from.
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:forge_ui/forge_ui.dart';

import '../src/client.dart';
import '../src/health.dart';
import '../src/model.dart';
import 'device_page.dart';
import 'parts.dart';
import 'platform.dart';

class WeldApp extends StatefulWidget {
  const WeldApp({super.key, this.client, this.desktop, this.health, this.palette});

  final WeldClient? client;
  final Desktop? desktop;
  final Future<Health> Function()? health;

  /// Fixed colours (tests); otherwise the desktop's theme, followed.
  final ForgePalette? palette;

  @override
  State<WeldApp> createState() => _WeldAppState();
}

class _WeldAppState extends State<WeldApp> {
  late final WeldClient client = widget.client ?? WeldClient();
  late final Desktop desktop = widget.desktop ?? Desktop();
  late ForgePalette _p = widget.palette ?? ForgePalette.current();
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  Health _health = const Health();
  String? _selected;
  String? _askedPlayers;
  bool _dragging = false;
  Timer? _themePoll;

  @override
  void initState() {
    super.initState();
    client.onChange = () {
      if (mounted) setState(_askPlayers);
    };
    client.start().then((_) => _look()).catchError((Object e) => _say('$e'));
    desktop.onDrop = (paths) {
      final d = _current;
      if (d == null || !d.paired || !d.reachable) {
        _say('Pick a paired, reachable device to send to.');
      } else {
        run(() => client.sendFiles(d.id, paths));
      }
    };
    desktop.onDragging = (over) => setState(() => _dragging = over);
    if (widget.palette == null) {
      _themePoll = Timer.periodic(const Duration(seconds: 3), (_) {
        final p = ForgePalette.current();
        if (p.theme.toJson().toString() != _p.theme.toJson().toString()) setState(() => _p = p);
      });
    }
  }

  @override
  void dispose() {
    _themePoll?.cancel();
    client.onChange = null;
    super.dispose();
  }

  Future<void> _look() async {
    final h = await (widget.health ?? Health.look)();
    if (mounted) setState(() => _health = h);
  }

  Future<void> _refresh() => run(() async {
        await client.search();
        await _look();
      });

  Future<void> _allowPhones() => run(() async {
        if (!await desktop.allowPhones()) throw WeldError('The firewall was not changed.');
        await client.search();
        await _look();
      });

  /// Runs a request; what went wrong is said, in words.
  Future<void> run(Future<void> Function() job) async {
    try {
      await job();
    } on WeldError catch (e) {
      _say(e.message);
    } catch (e) {
      _say('That didn’t work: $e');
    }
  }

  void _say(String message) {
    _messenger.currentState
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(
        behavior: SnackBarBehavior.floating,
        width: 440,
        backgroundColor: _p.surface,
        content: Text(message, maxLines: 4, style: TextStyle(color: _p.text, fontSize: 13)),
      ));
  }

  List<Device> get _devices => client.devices.values.toList()
    ..sort((a, b) {
      int rank(Device d) => d.pairing == Pairing.requestedByPeer
          ? 0
          : d.paired
              ? (d.reachable ? 1 : 3)
              : 2;
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });

  Device? get _current => client.devices[_selected] ?? _devices.firstOrNull;

  void _askPlayers() {
    final d = _current;
    if (d != null && d.has('kdeconnect_mprisremote') && _askedPlayers != d.id) {
      _askedPlayers = d.id;
      client.askPlayers(d.id);
    }
  }

  void _select(String id) => setState(() {
        _selected = id;
        _askPlayers();
      });

  void _move(int by) {
    final list = _devices;
    if (list.isEmpty) return;
    final i = list.indexWhere((d) => d.id == _current?.id);
    _select(list[(i + by) % list.length].id);
  }

  Future<void> _sendFiles() async {
    final d = _current;
    if (d == null || !d.paired || !d.reachable) return;
    await run(() async {
      final files = await desktop.pickFiles();
      if (files.isNotEmpty) await client.sendFiles(d.id, files);
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    return MaterialApp(
      scaffoldMessengerKey: _messenger,
      debugShowCheckedModeBanner: false,
      title: 'Weld',
      color: Colors.transparent,
      theme: p.materialTheme(),
      home: Scaffold(
        backgroundColor: p.window,
        body: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyO, control: true): _sendFiles,
            const SingleActivator(LogicalKeyboardKey.keyR, control: true): _refresh,
            const SingleActivator(LogicalKeyboardKey.f5): _refresh,
            const SingleActivator(LogicalKeyboardKey.arrowUp, alt: true): () => _move(-1),
            const SingleActivator(LogicalKeyboardKey.arrowDown, alt: true): () => _move(1),
            const SingleActivator(LogicalKeyboardKey.keyQ, control: true): () => windowChrome('close'),
          },
          child: Focus(
            autofocus: true,
            child: Stack(children: [
              LayoutBuilder(builder: (context, box) {
                final wide = box.maxWidth >= 720;
                return Row(children: [
                  if (wide) _sidebar(p),
                  Expanded(
                    child: Column(children: [
                      wide
                          ? const SizedBox(height: 16, child: WindowDragArea())
                          : WindowBar(palette: p, title: _current?.name ?? 'Weld', trailing: [_narrowPicker(p)]),
                      Expanded(child: _main(p)),
                    ]),
                  ),
                ]);
              }),
              if (_dragging) Positioned.fill(child: IgnorePointer(child: _dropHint(p))),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _dropHint(ForgePalette p) {
    final d = _current;
    final ok = d != null && d.paired && d.reachable;
    return Container(
      color: p.surface.withValues(alpha: 0.88),
      alignment: Alignment.center,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(ok ? Icons.file_upload_rounded : Icons.block_rounded, size: 44, color: p.accent),
        const SizedBox(height: 12),
        Text(ok ? 'Drop to send to ${d.name}' : 'No reachable device to send to',
            style: weighted(650, size: 16, color: p.text)),
      ]),
    );
  }

  Widget _narrowPicker(ForgePalette p) => PopupMenuButton<String>(
        tooltip: 'Devices',
        icon: Icon(Icons.devices_rounded, size: 18, color: p.text),
        onSelected: _select,
        itemBuilder: (_) => [
          for (final d in _devices) PopupMenuItem(value: d.id, child: Plain(d.name)),
        ],
      );

  Widget _sidebar(ForgePalette p) {
    final s = StillWater.of(p);
    final groups = <String, List<Device>>{
      'Paired': _devices.where((d) => d.paired && d.reachable).toList(),
      'Available': _devices.where((d) => !d.paired).toList(),
      'Offline': _devices.where((d) => d.paired && !d.reachable).toList(),
    };
    final current = _current?.id;
    return Container(
      width: 244,
      color: p.sidebar,
      child: Column(children: [
        SidebarHead(palette: p),
        Expanded(
          child: ListView(padding: const EdgeInsets.fromLTRB(10, 0, 10, 10), children: [
            for (final g in groups.entries)
              if (g.value.isNotEmpty) ...[
                Padding(padding: const EdgeInsets.only(left: 8), child: SectionLabel(g.key, palette: p)),
                for (final d in g.value) _deviceTile(p, d, d.id == current),
              ],
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(18, 8, 10, 12),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (client.state == DaemonState.running) ...[
                  Text('This computer', style: s.small),
                  Plain(client.announcedName, style: s.strong),
                ],
              ]),
            ),
            RoundButton(palette: p, icon: Icons.refresh_rounded, label: 'Look again (Ctrl+R)', onTap: _refresh),
          ]),
        ),
      ]),
    );
  }

  Widget _deviceTile(ForgePalette p, Device d, bool selected) {
    final s = StillWater.of(p);
    final state = switch (d.pairing) {
      Pairing.requestedByPeer => 'Wants to pair',
      Pairing.requested => 'Waiting for it…',
      Pairing.none => 'Not paired',
      Pairing.paired when !d.reachable => 'Not reachable',
      Pairing.paired when d.battery != null => '${d.battery} %${d.charging ? ', charging' : ''}',
      Pairing.paired => 'Connected',
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected ? p.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: ValueKey('device-${d.id}'),
          borderRadius: BorderRadius.circular(12),
          focusColor: p.hover,
          onTap: () => _select(d.id),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(children: [
              Icon(deviceIcon(d.type), size: 22, color: d.reachable ? p.text : p.dimText),
              const SizedBox(width: 10),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Plain(d.name, style: s.body),
                  Plain(state,
                      style: s.small.copyWith(color: d.pairing == Pairing.requestedByPeer ? p.accent : null)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _main(ForgePalette p) {
    switch (client.state) {
      case DaemonState.unknown:
        return StatePage(palette: p, icon: Icons.hourglass_empty_rounded, title: 'Looking…', message: '');
      case DaemonState.notInstalled:
        return StatePage(
          palette: p,
          icon: Icons.extension_off_rounded,
          title: 'KDE Connect isn’t installed',
          message: 'Weld links your phone through KDE Connect. Install it, and sshfs to browse the phone’s '
              'files, then press Look again.',
          children: [
            CommandLineBox(palette: p, command: 'sudo pacman -S kdeconnect sshfs'),
            const Text('On the phone, install the KDE Connect app (Android or iOS).', textAlign: TextAlign.center),
            const SizedBox(height: 14),
            PillButton(palette: p, label: 'Look again', filled: true, onTap: _refresh),
          ],
        );
      case DaemonState.stopped:
        return StatePage(
          palette: p,
          icon: Icons.link_off_rounded,
          title: 'KDE Connect isn’t running',
          message: 'Its background service finds your phone on the local network. Start it to link your devices.',
          children: [
            PillButton(palette: p, label: 'Start KDE Connect', filled: true, onTap: () => run(client.startDaemon)),
          ],
        );
      case DaemonState.running:
        final d = _current;
        if (d == null) return _noDevices(p);
        return DevicePage(
          key: ValueKey(d.id),
          palette: p,
          client: client,
          device: d,
          health: _health,
          run: run,
          allowPhones: _allowPhones,
          sendFiles: _sendFiles,
          open: (path) => run(() async {
            if (!await desktop.open(path)) throw WeldError('No app here opens folders.');
          }),
        );
    }
  }

  Widget _noDevices(ForgePalette p) {
    final offline = _health.addresses.isEmpty;
    return StatePage(
      palette: p,
      icon: offline ? Icons.wifi_off_rounded : Icons.phonelink_rounded,
      title: offline ? 'This computer isn’t on a network' : 'No devices yet',
      message: offline
          ? 'Connect to the same Wi-Fi or wired network as your phone, then press Look again.'
          : 'Open the KDE Connect app on your phone, on the same network as this computer '
              '(${_health.addresses.join(', ')}). Guest and public Wi-Fi often keep devices apart.',
      children: [
        if (!offline && _health.ours) ...[
          Text('The firewall on this computer is keeping phones out. Let them in to find and pair one.',
              textAlign: TextAlign.center, style: StillWater.of(p).body),
          const SizedBox(height: 10),
          PillButton(palette: p, label: 'Allow phones', filled: true, onTap: _allowPhones),
          const SizedBox(height: 10),
        ] else if (!offline && _health.firewall != null) ...[
          Text(
              'A firewall (${_health.firewall}) is on here and is probably blocking ports 1714–1764 '
              '(TCP and UDP). Weld doesn’t change it.${_health.openPorts == null ? '' : ' To open them yourself:'}',
              textAlign: TextAlign.center,
              style: StillWater.of(p).body),
          const SizedBox(height: 10),
          if (_health.openPorts != null) CommandLineBox(palette: p, command: _health.openPorts!),
        ],
        Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
          PillButton(palette: p, label: 'Look again', filled: !_health.ours, onTap: _refresh),
          if (!offline) Builder(builder: (context) => PillButton(palette: p, label: 'Add by address', onTap: () => _addAddress(context))),
        ]),
      ],
    );
  }

  Future<void> _addAddress(BuildContext context) async {
    final address = await showDialog<String>(context: context, builder: (_) => _AddressDialog(palette: _p));
    if (address == null || address.isEmpty) return;
    await run(() => client.setCustomAddresses({...client.customAddresses, address}.toList()));
  }
}

class _AddressDialog extends StatefulWidget {
  const _AddressDialog({required this.palette});

  final ForgePalette palette;

  @override
  State<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends State<_AddressDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _ok() => Navigator.pop(context, _text.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Add a device by address'),
        content: TextField(
          controller: _text,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'The phone’s IP address, such as 192.168.1.23'),
          onSubmitted: (_) => _ok(),
        ),
        actions: [
          PillButton(palette: widget.palette, label: 'Cancel', onTap: () => Navigator.pop(context)),
          PillButton(palette: widget.palette, label: 'Add', filled: true, onTap: _ok),
        ],
      );
}
