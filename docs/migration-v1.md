---
title: Migrating from v0.2 to v1.0
section: Reference
order: 2
summary: Upgrade checklist from envo v0.2.3 (morph 0.2) to envo v1.0.0 (Mojo 1.3+ and morph 1.0).
---

# Migrating from `v0.2.x` to `v1.0.0`

`envo v1.0.0` targets Mojo 1.3.0+ (`mojo >=1.3.0,<2.0.0`) and updates `morph` to `morph >=1.0.0,<2.0.0`. Existing calls to `getenv`, `getenv_or`, and `load_config[T](path, args=...)` keep working without source changes. `load_config` also adds YAML, JSON, and `.env` support, nested structs, full Mojo 1.3 type coverage, and extended CLI flags.

## 1. Update `pixi.toml`

Bump `envo` to `>=1.0.0,<2.0.0` and include `mojo-forge` in your channel list:

```toml
[workspace]
channels = [
  "https://prefix.dev/mojo-forge",
  "https://conda.modular.com/max",
  "conda-forge",
]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
envo = ">=1.0.0,<2.0.0"
```

## 2. Backwards-compatible core API

All three `v0.2.x` entry points keep their signatures and semantics:

- `getenv(name) -> Optional[String]` still treats unset and empty (`""`) variables as `None`.
- `getenv_or(name, default) -> String` is unchanged.
- `load_config[T](path, args=None) raises -> T` now also accepts optional `prefix` and `separator` compile-time parameters (`load_config[T, prefix="APP_"]("config.toml")`) and auto-detects `.toml`, `.yaml`/`.yml`, `.json`, and `.env`.

## 3. Replace manual FFI `setenv` / `unsetenv` in tests

If your tests used `external_call["setenv", ...]` to isolate environment variables, switch to `ScopedEnv`:

```mojo
# v0.2.x
# _ = external_call["setenv", Int](...)

# v1.0.0
from envo import ScopedEnv

with ScopedEnv("PORT", "9090"):
    var cfg = load_config[ServerConfig]("config.toml")
```

## 4. New v1.0.0 APIs to adopt

- Replace `atol(getenv_or("PORT", "8080"))` with `getenv_as_or[UInt16]("PORT", 8080)` or `require_env_as[UInt16]("PORT")`.
- Use `Envo[T]` with `with_profile`, `with_dotenv_profile`, `with_env[prefix="APP_"]`, `with_cli`, and `build_validated()` when loading from multiple sources.
- Store API keys and passwords in `Secret` so logs and debug dumps print `[REDACTED]` and `*_FILE` secret mounts resolve automatically.
- Call `env_template[T, prefix="APP_"]()` to generate `.env.example` from your config struct, and `env_help[T](prog)` for CLI and env reference output.
