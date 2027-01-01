import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';

Future<void> main(List<String> args) => build(args, (input, output) async {
  if (!input.config.buildCodeAssets) return;
  final code = input.config.code;
  final os = code.targetOS;
  final target = switch ((os, code.targetArchitecture)) {
    (OS.windows, Architecture.x64) => 'x86_64-pc-windows-msvc',
    (OS.macOS, Architecture.arm64) => 'aarch64-apple-darwin',
    (OS.macOS, Architecture.x64) => 'x86_64-apple-darwin',
    (OS.linux, Architecture.arm64) => 'aarch64-unknown-linux-gnu',
    (OS.linux, Architecture.x64) => 'x86_64-unknown-linux-gnu',
    (OS.android, Architecture.arm) => 'armv7-linux-androideabi',
    (OS.android, Architecture.arm64) => 'aarch64-linux-android',
    (OS.android, Architecture.x64) => 'x86_64-linux-android',
    (OS.iOS, Architecture.arm64) =>
      code.iOS.targetSdk == IOSSdk.iPhoneOS
          ? 'aarch64-apple-ios'
          : 'aarch64-apple-ios-sim',
    (OS.iOS, Architecture.x64) => 'x86_64-apple-ios',
    _ => throw UnsupportedError('Rust target: $os ${code.targetArchitecture}'),
  };
  final env = <String, String>{};
  if (os == OS.android) {
    final key = target.toUpperCase().replaceAll('-', '_');
    final clangTarget = target.replaceFirst('armv7-', 'armv7a-');
    env['CARGO_TARGET_${key}_LINKER'] = code.cCompiler!.compiler.toFilePath();
    env['CARGO_TARGET_${key}_RUSTFLAGS'] =
        '-C link-arg=--target=$clangTarget${code.android.targetNdkApi} '
        '-C link-arg=-Wl,-z,max-page-size=16384';
  } else if (os == OS.iOS) {
    env['IPHONEOS_DEPLOYMENT_TARGET'] = '${code.iOS.targetVersion}.0';
  }

  final root = input.packageRoot.resolve('rust/');
  output.dependencies.addAll([
    root.resolve('Cargo.toml'),
    root.resolve('Cargo.lock'),
    ...Directory.fromUri(
      root.resolve('src/'),
    ).listSync(recursive: true).whereType<File>().map((file) => file.uri),
  ]);
  final build = await Process.run(
    'cargo',
    [
      'build',
      '--release',
      '--locked',
      '--target',
      target,
      '--target-dir',
      'target',
    ],
    workingDirectory: root.toFilePath(),
    environment: env,
  );
  if (build.exitCode != 0) {
    throw StateError('cargo build ($target)\n${build.stderr}');
  }
  final name = os.dylibFileName('easycopy_core');
  final library = File.fromUri(root.resolve('target/$target/release/$name'));
  final bundled = await library.copy(
    input.outputDirectory.resolve(name).toFilePath(),
  );
  output.assets.code.add(
    CodeAsset(
      package: input.packageName,
      name: 'services/native_engine.dart',
      linkMode: DynamicLoadingBundled(),
      file: bundled.uri,
    ),
  );
});
