import 'dart:convert';

import 'package:build/build.dart';
import 'package:build_test/build_test.dart';
import 'package:dart_zig/src/wasm_builder.dart';
import 'package:dart_zig/src/wasm_marker.dart';
import 'package:dart_zig/src/zig_sources_builder.dart';
import 'package:test/test.dart';

void main() {
  test(
    'SDK bundle reads tracked sources but excludes compiler caches',
    () async {
      await testBuilder(
        zigSourcesBuilder(BuilderOptions({})),
        {
          'dart_zig|zig/build.zig': 'build input',
          'dart_zig|zig/src/value.zig': 'source input',
          'dart_zig|zig/.zig-cache/cache.bin': 'ignored',
          'dart_zig|zig/zig-out/bin/old.wasm': 'ignored',
        },
        rootPackage: 'dart_zig',
        outputs: {
          'dart_zig|dart_zig_sources.bundle': decodedMatches(
            equals(
              jsonEncode({
                'build.zig': base64Encode(utf8.encode('build input')),
                'src/value.zig': base64Encode(utf8.encode('source input')),
              }),
            ),
          ),
        },
      );
    },
  );

  test(
    'builds real Wasm from graph inputs at the declared output path',
    () async {
      await testBuilder(
        wasmBuilder(BuilderOptions({})),
        {
          'dart_zig|web/answer.wasm.asset': '{}',
          'dart_zig|dart_zig_sources.bundle': '{}',
          'dart_zig|zig/build.zig': '''
const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = b.standardOptimizeOption(.{}),
    });
    const wasm = b.addExecutable(.{ .name = "answer", .root_module = module });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    b.step("wasm", "Wasm").dependOn(&b.addInstallArtifact(wasm, .{}).step);
}
''',
          'dart_zig|zig/src/main.zig':
              'export fn answer() i32 { return @embedFile("answer.txt")[0]; }',
          'dart_zig|zig/src/answer.txt': '*',
        },
        rootPackage: 'dart_zig',
        outputs: {
          'dart_zig|web/answer.wasm': predicate<List<int>>(
            (bytes) =>
                bytes.length > 8 &&
                bytes.take(8).join(',') == '0,97,115,109,1,0,0,0',
            'valid Wasm binary',
          ),
        },
      );
    },
  );

  group('parseZigDirectory', () {
    test('defaults to zig', () {
      expect(parseZigDirectory('{}', markerPath: 'web/app.wasm.asset'), 'zig');
      expect(parseZigDirectory('', markerPath: 'web/app.wasm.asset'), 'zig');
    });

    test('accepts an explicit project-relative directory', () {
      expect(
        parseZigDirectory(
          'zig_directory: native/wasm',
          markerPath: 'web/app.wasm.asset',
        ),
        'native/wasm',
      );
    });

    test('rejects unknown keys and paths outside the project', () {
      expect(
        () => parseZigDirectory(
          'zig_directory: zig\nother: true',
          markerPath: 'web/app.wasm.asset',
        ),
        throwsFormatException,
      );
      expect(
        () => parseZigDirectory(
          'zig_directory: ../outside',
          markerPath: 'web/app.wasm.asset',
        ),
        throwsFormatException,
      );
    });
  });
}
