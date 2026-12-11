# webdev + Zig flow test

This project exercises the **unreleased builder from the local `dart_zig`
checkout**. No precompiled Wasm is checked in and no build/copy script is used.

With Dart and a supported Zig compiler on `PATH`:

```sh
cd example/webdev_example
dart pub get
dart run webdev serve --auto=refresh
```

Open the URL printed by webdev. The page should display **42**.

## Try an incremental rebuild

Change `42` to `43` in `zig/src/value.zig`. This is imported by the handler,
not the entrypoint itself. Wait for webdev's successful build: with
`--auto=refresh`, the page refreshes and displays **43**. No `zig build`,
binding regeneration, or Wasm copy is required for an implementation-only edit.

Restore `42` when finished. If handler signatures change, run the existing
`dart run dart_zig:dart_zig generate` command to update bindings; it leaves the
marked Wasm output to build_runner.

## Build for deployment

Stop the development server, then run:

```sh
dart run webdev build --output web:build/web
```

`build/web/` contains the HTML, compiled Dart entrypoint and
`webdev_example.wasm`. Serve that directory with your normal static web host.
The SDK source bundle is a build input, not a deployed asset.

## What wires it together

- `web/webdev_example.wasm.asset` marks the output and names the Zig directory.
- `build.yaml` enables `dart_zig:wasm` and includes Zig sources in the asset graph.
- The builder snapshots graph inputs, runs the Zig `wasm` target, and writes
  `web/webdev_example.wasm` into build_runner's cache.
- webdev serves the cached output and assembles deployment files.
- The generated Dart entrypoint loads `webdev_example.wasm` normally. There is
  no Node shim, patched `fetch`, or console-message success detector.

The Zig target must install `bin/<marker-basename>.wasm` under its build prefix,
as the standard `dart_zig init` build does. An empty marker uses `zig`; this
example spells out `zig_directory: zig`.

For an existing project, remove any previously generated source-tree
`web/webdev_example.wasm` once before enabling the marker. That path belongs
to the builder; build_runner will reject a conflicting source file rather than
overwrite it silently.

## Scope

This is a webdev/build_runner integration, not a Flutter build plugin. It
supports the stock local SDK dependency and local Zig dependencies within the
tracked Zig directory. URL dependencies and paths outside that tree are
rejected for now. Custom build scripts must not read undeclared host files.
Zig is still required on the build machine, not in the browser.
When switching Zig versions, stop webdev and run
`dart run build_runner clean` before rebuilding.
