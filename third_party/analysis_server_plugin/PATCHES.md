# Fushi local changes

Upstream: `analysis_server_plugin` 0.3.26 (pub.dev),
https://github.com/dart-lang/sdk/tree/main/pkg/analysis_server_plugin.
`lib/`, `LICENSE`, `README.md` and `CHANGELOG.md` are the published files.
`pubspec.yaml` drops `resolution: workspace` and the dev dependencies (the
upstream tests are not vendored).

## Keep the requested analysis scope (BUG-6161)

`lib/src/plugin_server.dart`, `_handleAnalysisSetConfigurations`: upstream
rebuilds the context collection from each existing context's root directory.
For `dart analyze <file>` the context root is the whole pub workspace, so the
plugin isolate analyzed every Dart file in the repository (14,210 files for
three named files) and a targeted analyze cost as much as a full one. The
patch rebuilds from `_computeEffectiveIncludedPaths()`, the same scope the
`setContextRoots` and `setAnalysisRoots` handlers use. Nothing else differs
from the published package.

## How it is used

The analysis server resolves the plugin entry package by itself. Every
`analysis_options.yaml` that mounts `fushi_lints` carries

```yaml
plugins:
  dependency_overrides:
    analysis_server_plugin:
      path: <relative>/third_party/analysis_server_plugin
```

`packages/fushi_lints/tool/gate.dart` rejects a mount without it.

## Upgrading and removal

`packages/fushi_lints/test/plugin_server_override_test.dart` fails when the
version here differs from the one in `packages/fushi_lints/pubspec.lock`:
copy the new upstream `lib/` and reapply the patch if it is still needed.
Remove this directory, the overrides and the gate check once an upstream
release rebuilds from the requested paths in that handler.
