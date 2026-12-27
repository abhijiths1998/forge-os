// Bellows's settings, in ~/.config/bellows/settings.json.
import 'dart:convert';
import 'dart:io';

String _env(String name, String fallback) {
  final v = Platform.environment[name];
  return v == null || v.isEmpty ? fallback : v;
}

String get home => _env('HOME', '/');
String get configHome => _env('XDG_CONFIG_HOME', '$home/.config');
String get dataHome => _env('XDG_DATA_HOME', '$home/.local/share');

class Settings {
  const Settings({
    this.language = 'auto',
    this.model = 'auto',
    this.silenceSeconds = 2.0,
    this.maxSeconds = 60,
    this.useGpu = true,
    this.spokenCommands = true,
    this.capitalise = true,
  });

  /// A whisper language code, or 'auto'.
  final String language;

  /// A model id (models.dart), or 'auto'.
  final String model;

  /// Stop this long after the voice does.
  final double silenceSeconds;

  /// Stop at this length whatever happens.
  final int maxSeconds;
  final bool useGpu;

  /// "comma", "full stop", "new line"… become what they say.
  final bool spokenCommands;
  final bool capitalise;

  Settings copyWith({
    String? language,
    String? model,
    double? silenceSeconds,
    int? maxSeconds,
    bool? useGpu,
    bool? spokenCommands,
    bool? capitalise,
  }) =>
      Settings(
        language: language ?? this.language,
        model: model ?? this.model,
        silenceSeconds: silenceSeconds ?? this.silenceSeconds,
        maxSeconds: maxSeconds ?? this.maxSeconds,
        useGpu: useGpu ?? this.useGpu,
        spokenCommands: spokenCommands ?? this.spokenCommands,
        capitalise: capitalise ?? this.capitalise,
      );

  Map<String, Object> toJson() => {
        'language': language,
        'model': model,
        'silenceSeconds': silenceSeconds,
        'maxSeconds': maxSeconds,
        'useGpu': useGpu,
        'spokenCommands': spokenCommands,
        'capitalise': capitalise,
      };

  /// Anything missing or wrong falls back to the default.
  factory Settings.fromJson(Object? json) {
    const d = Settings();
    if (json is! Map) return d;
    T get<T>(String k, T fallback) => json[k] is T ? json[k] as T : fallback;
    final language = get('language', d.language);
    return Settings(
      // It goes on whisper's command line: a short code only.
      language: RegExp(r'^[a-z]{2,4}$').hasMatch(language) ? language : d.language,
      model: get('model', d.model),
      silenceSeconds: get<num>('silenceSeconds', d.silenceSeconds).toDouble().clamp(0.8, 6),
      maxSeconds: get<num>('maxSeconds', d.maxSeconds).round().clamp(10, 180),
      useGpu: get('useGpu', d.useGpu),
      spokenCommands: get('spokenCommands', d.spokenCommands),
      capitalise: get('capitalise', d.capitalise),
    );
  }

  static File get file => File('$configHome/bellows/settings.json');

  static Settings load() {
    try {
      return Settings.fromJson(jsonDecode(file.readAsStringSync()));
    } catch (_) {
      return const Settings();
    }
  }

  void save() {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(toJson()));
  }
}
