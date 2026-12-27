// What a paired device may do, one switch each. A capability is one or more
// of KDE Connect's plugins; its sentence says what turning it on allows.

class Capability {
  const Capability(this.id, this.title, this.sentence, this.plugins, {this.safeOff = false});

  final String id;
  final String title;
  final String sentence;
  final List<String> plugins;

  /// Turned off when the device is paired, until the user turns it on.
  final bool safeOff;
}

const capabilities = <Capability>[
  Capability('battery', 'Battery', 'Shows the device’s battery here.', ['kdeconnect_battery']),
  Capability('notifications', 'Notifications', 'Shows the device’s notifications here, to dismiss or answer.',
      ['kdeconnect_notifications']),
  Capability(
      'share',
      'Files and links',
      'Lets the device send files to Downloads; a link it shares opens in your browser at once.',
      ['kdeconnect_share']),
  Capability('clipboard', 'Clipboard', 'Lets you send your clipboard, and lets the device replace it with its own.',
      ['kdeconnect_clipboard']),
  Capability('ring', 'Ring the device', 'Lets you make the device ring so you can find it.', ['kdeconnect_findmyphone']),
  Capability('find', 'Ring this computer', 'Lets the device play a sound on this computer.',
      ['kdeconnect_findthisdevice']),
  Capability('files', 'Browse its files', 'Lets you open the device’s files from this computer.', ['kdeconnect_sftp']),
  Capability('playback', 'Now playing', 'Lets you see and control what the device is playing.',
      ['kdeconnect_mprisremote']),
  Capability('itsvolume', 'Its volume', 'Lets you change the device’s volume, if it offers that.',
      ['kdeconnect_remotesystemvolume']),
  Capability('media', 'Control media here', 'Lets the device see, play, pause and skip media on this computer.',
      ['kdeconnect_mpriscontrol']),
  Capability('volume', 'Control volume here', 'Lets the device change this computer’s volume.',
      ['kdeconnect_systemvolume']),
  Capability('theircommands', 'Its commands', 'Lets you run the commands the device offers.',
      ['kdeconnect_remotecommands']),
  Capability(
      'input',
      'Remote input',
      'Lets the device move the pointer and type on this computer, as if it were you.',
      [
        'kdeconnect_mousepad',
        'kdeconnect_presenter',
        'kdeconnect_digitizer',
        'kdeconnect_shareinputdevices',
        'kdeconnect_shareinputdevicesremote',
      ],
      safeOff: true),
  Capability('commands', 'Run commands', 'Lets the device run, on this computer, the commands you list below.',
      ['kdeconnect_runcommand'],
      safeOff: true),
  Capability('lock', 'Lock and unlock', 'Lets the device lock and unlock this computer’s screen.',
      ['kdeconnect_lockdevice'],
      safeOff: true),
  Capability('monitor', 'Extra screen', 'Lets the device act as a second screen of this computer.',
      ['kdeconnect_virtualmonitor'],
      safeOff: true),
];

/// The automatic half of the clipboard: a setting, not a plugin.
const autoClipboardSentence =
    'Sends everything you copy here to the device by itself (passwords marked by a password manager excepted).';

/// Commands offered ready-made; each stays out of the list until added.
const presetCommands = <(String, String, String)>[
  ('weld-lock', 'Lock the screen', 'loginctl lock-session'),
  ('weld-suspend', 'Sleep', 'systemctl suspend'),
  ('weld-mute', 'Mute or unmute', 'wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle'),
  ('weld-poweroff', 'Shut down', 'systemctl poweroff'),
];
