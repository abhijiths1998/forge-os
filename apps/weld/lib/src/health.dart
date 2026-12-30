// What might stop a phone from showing up. Weld only looks, and changes one
// thing when asked: Forge's own firewall lets phones in.
import 'dart:io';

class Health {
  const Health({this.addresses = const [], this.firewall, this.ours = false, this.sshfs = true});

  /// This computer's addresses on local networks.
  final List<String> addresses;

  /// The firewall that is on, by name, or null.
  final String? firewall;

  /// It is Forge's own firewall that keeps phones out.
  final bool ours;
  final bool sshfs;

  static Future<Health> look() async {
    final addresses = <String>[];
    try {
      for (final i in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
        // Container and VM bridges aren't where a phone is.
        if (RegExp(r'^(docker|br-|veth|virbr|vmnet|podman|lxc)').hasMatch(i.name)) continue;
        addresses.addAll(i.addresses.map((a) => a.address));
      }
    } catch (_) {}
    final ours = oursBlocks(_read('/etc/forge-firewall.conf'));
    return Health(
        addresses: addresses, firewall: ours ? 'Forge’s' : await _firewall(), ours: ours, sshfs: _onPath('sshfs'));
  }

  /// Whether forge-firewall's settings keep phones out.
  static bool oursBlocks(String conf) =>
      RegExp(r'^enabled=yes$', multiLine: true).hasMatch(conf) && !RegExp(r'^phones=yes$', multiLine: true).hasMatch(conf);

  static String _read(String path) {
    try {
      return File(path).readAsStringSync();
    } on FileSystemException {
      return '';
    }
  }

  static bool _onPath(String command) =>
      (Platform.environment['PATH'] ?? '/usr/bin').split(':').any((d) => File('$d/$command').existsSync());

  static Future<String?> _firewall() async {
    try {
      if (File('/etc/ufw/ufw.conf').readAsStringSync().contains(RegExp(r'^ENABLED=yes', multiLine: true))) return 'ufw';
    } on FileSystemException {
      // No ufw.
    }
    for (final unit in ['firewalld', 'nftables', 'iptables']) {
      try {
        final r = await Process.run('systemctl', ['is-active', '--quiet', unit]).timeout(const Duration(seconds: 2));
        if (r.exitCode == 0) return unit;
      } catch (_) {
        break;
      }
    }
    return null;
  }

  /// What the user can run to let KDE Connect through, for their firewall.
  String? get openPorts => switch (firewall) {
        'ufw' => 'sudo ufw allow 1714:1764/tcp\nsudo ufw allow 1714:1764/udp',
        'firewalld' => 'sudo firewall-cmd --permanent --add-service=kdeconnect\nsudo firewall-cmd --reload',
        _ => null,
      };
}
