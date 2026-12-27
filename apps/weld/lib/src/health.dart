// What might stop a phone from showing up. Weld only looks: it never changes
// the network or the firewall.
import 'dart:io';

class Health {
  const Health({this.addresses = const [], this.firewall, this.sshfs = true});

  /// This computer's addresses on local networks.
  final List<String> addresses;

  /// The firewall that is on, by name, or null.
  final String? firewall;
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
    return Health(addresses: addresses, firewall: await _firewall(), sshfs: _onPath('sshfs'));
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
