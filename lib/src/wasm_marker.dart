import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// Reads and validates the deliberately small WebAssembly marker format.
String parseZigDirectory(String source, {required String markerPath}) {
  final config = loadYaml(source);
  if (config == null) return 'zig';
  if (config is! YamlMap || config.keys.any((key) => key != 'zig_directory')) {
    throw FormatException(
      'Expected a YAML mapping containing only optional zig_directory',
      markerPath,
    );
  }
  final directory = config['zig_directory'] ?? 'zig';
  if (directory is! String ||
      p.posix.isAbsolute(directory) ||
      directory.contains(r'\') ||
      directory.contains(':') ||
      p.posix.normalize(directory) != directory ||
      directory == '.' ||
      directory == '..' ||
      directory.startsWith('../')) {
    throw FormatException(
      'zig_directory must be a relative directory inside the project',
      markerPath,
    );
  }
  return directory;
}
