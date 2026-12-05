# Examples

All examples use the current local package through path dependencies. Use Zig
0.15.2 or 0.16.0; put the selected compiler on `PATH` before generating or building.
The three Flutter examples require Flutter 3.47.0 or newer and use
`package:material_ui/material_ui.dart` for Material widgets.

## Choose a starting point

| Examples | Purpose |
| --- | --- |
| `minimal_example` | Direct synchronous FFI; intentionally no session |
| `calls_example`, `isolates_example`, `memory_transport_example` | Typed session calls, isolate ownership, and injectable transport |
| `streams_example`, `signals_state_example`, `attachments_example` | Credited streams, notifications, cached state, and binary ownership |
| `callbacks_example`, `native_ownership_example` | Dart callbacks and native object ownership |
| `lifecycle_example`, `diagnostics_example` | Shutdown, restart, cancellation, and logging |
| `native_requests_example` | Low-level native-to-Dart bridge and streamed replies |
| `runtime_features_example` | Deliberately hand-authored protocol covering runtime boundaries |
| `web_example` | Matching native and WebAssembly session calls |
| `fractal_flutter_example`, `particle_stream_flutter_example`, `typed_signal_flutter_example` | Flutter rendering, streams, and typed events |

Simple generated operations use positional arguments. Complex configuration
records remain named records where that is clearer. The direct-FFI, bridge,
callback, and custom-protocol demonstrations retain their distinct integration
boundaries rather than being rewritten as ordinary handlers.

## Verify every example

From the repository root:

```sh
sh tool/verify_examples.sh
```

This resolves dependencies and regenerates every example, runs the root tests and
all standalone native examples, executes the two Web/Wasm runners, and analyzes
and builds all three Flutter examples for Web and Linux.

It requires Dart, Flutter, Linux desktop build dependencies, Node for the Web
test runners, and a supported Zig compiler. Build success is not a substitute for
interactive Flutter UI testing, and this command does not test Android, iOS,
macOS, or Windows. It does not commit or publish anything.

CI runs `sh tool/verify.sh`, which tests library subsystems directly without
building or running these examples. Example verification is opt-in through
`sh tool/verify_examples.sh`; each example's README also gives its individual commands.
