# Embedding Dart in Zig

A Zig executable that hosts the Dart VM: Zig starts the VM, loads a Dart
script, runs its `main`, and then calls a Dart function with arguments and
reads the result back.

```
Zig host (src/main.zig)
  -> libdart_dll.so (shared Dart VM + embedding API)
  -> dart/main.dart (main(), add())
```

## Does Zig build the Dart engine?

No. The Dart VM is a large C++ runtime, and the engine is not built here. The
official Dart SDK ships only the `dart` executable (the VM statically linked
in), not a shared VM library, so this example downloads a prebuilt shared VM
from [dart_shared_library](https://github.com/fuzzybinary/dart_shared_library)
(Dart 3.8.2, Linux x64). Zig compiles only the host program. The host
compiles against the vendored `dart_api.h` in `zig/vendor/dart`, which is
newer than the library, and links against `libdart_dll.so`.

If you had the Dart VM sources, you could build the shared library yourself
with their GN/Ninja toolchain; Zig would still only build your host code.

## How embedding works

1. `DartDll_Initialize` starts the VM.
2. `DartDll_LoadScript` loads `dart/main.dart` and creates the main isolate.
3. The host enters the isolate (`Dart_EnterIsolate`) and a scope
   (`Dart_EnterScope`); the embedding API may only be used on that isolate
   thread inside a scope.
4. `Dart_RootLibrary` returns the loaded library, `DartDll_RunMain` invokes
   `main`, and `Dart_GetField` + `Dart_InvokeClosure` call `add(20, 22)`.
5. Zig converts the returned `Dart_Handle` to an integer with
   `Dart_IntegerToInt64`.
6. `Dart_ShutdownIsolate` tears down the isolate, then `DartDll_Shutdown`
   stops the VM.

Dart functions called from native code need `@pragma('vm:entry-point')`.

## Run

Linux x64:

```sh
sh tool/fetch_dart_dll.sh
zig build run
```

The fetch script downloads about 110 MB into `.dart_tool/dart_dll` (ignored by
git) and verifies its SHA-256. `zig build` links against
`.dart_tool/dart_dll`; pass `-Ddart-dll=<path>` to use a different extraction.

The build resolves the host target without a libc version, so Zig uses its
bundled glibc CRT instead of the host one (GCC 16's CRT carries `.sframe`
relocations Zig cannot link). Pass `-Dtarget=<query>` to cross-compile.

## Caveats

- The prebuilt VM is pinned to Dart 3.8.2; the `dart` script must stay
  compatible with that VM. The vendored header is newer, so the host may
  only call embedding symbols that the 3.8.2 library exports. Newer-only
  declarations compile but fail to link. The host does not call
  `Dart_Initialize` itself, so the newer initialize-params versions in the
  header do not affect it; `DartDll_Initialize` builds them inside the
  library.
- Only the Linux x64 artifact is fetched. Other platforms need their own
  shared VM build.
- The Dart-side API is ordinary Dart code. Zig drives it through the embedding
  API rather than generating `@Native external` declarations; for that FFI
  style, see `example/minimal_example`.
