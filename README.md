<p align="center">
  <img src="docs/favicon.svg" alt="envo logo" width="104" height="104">
</p>

<h1 align="center">envo</h1>

<p align="center">
  <a href="https://prefix.dev/channels/mojo-forge/packages/envo"><img src="https://img.shields.io/badge/mojo--forge-v1.0.0-10b981?style=flat-square" alt="mojo-forge v1.0.0"></a>
  <a href="https://github.com/ehsanmok/envo/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/envo/ci.yml?branch=main&label=CI&style=flat-square" alt="CI"></a>
  <a href="https://ehsanmok.github.io/envo/"><img src="https://img.shields.io/github/actions/workflow/status/ehsanmok/envo/docs.yaml?branch=main&label=docs&style=flat-square" alt="Docs"></a>
  <a href="https://docs.modular.com/mojo/"><img src="https://img.shields.io/badge/Mojo-1.3%2B-6366f1?style=flat-square" alt="Mojo 1.3+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-eab308?style=flat-square" alt="License: MIT"></a>
</p>

<p align="center">
  Typed environment variables, <code>.env</code> interpolation, redacted secrets, and layered configuration for Mojo 1.3+.<br>
  Overlays struct defaults, TOML/YAML/JSON files, profiles, <code>.env</code> chains, OS env + <code>*_FILE</code> secrets, CLI flags, and validation.<br>
  Guides and API reference at <a href="https://ehsanmok.github.io/envo/">ehsanmok.github.io/envo</a>.
</p>

```mojo
from envo import Envo, Secret, Validatable, Validator, getenv_as_or


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable, Validatable):
    var host: String
    var port: UInt16
    var password: Secret

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.password = Secret()

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)


@fieldwise_init
struct AppConfig(Copyable, Defaultable, Movable, Validatable):
    var name: String
    var debug: Bool
    var db: DbConfig

    def __init__(out self):
        self.name = "my-service"
        self.debug = False
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)


def main() raises:
    var workers = getenv_as_or[Int]("WORKERS", 4)

    var loader = Envo[AppConfig]()
    loader.with_profile("config.toml", profile_env="APP_ENV", base_required=False)
    loader.with_dotenv_file(".env", required=False)
    loader.with_env[prefix="APP_"]()
    var cfg = loader^.build_validated()

    print(cfg.name, workers, cfg.db.host, cfg.db.port, cfg.db.password)  # [REDACTED]
```

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/diagrams/config-precedence.dark.excalidraw.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/diagrams/config-precedence.excalidraw.svg">
    <img src="docs/diagrams/config-precedence.excalidraw.svg" alt="envo v1.0.0 layered configuration precedence" width="760">
  </picture>
</p>

## What envo provides

`envo` is written in pure Mojo 1.3+ on top of [`morph v1.0`](https://github.com/ehsanmok/morph) with no C build steps or code generation. Compile-time struct introspection runs through `reflect[T]` and retroactive `__extension` conformances. Packages build on `linux-64` and `osx-arm64`.

- `envo.env` covers raw and non-empty reads (`getenv`, `getenv_raw`, `getenv_or`, `require_env`, `has_env`, `setenv`, `unsetenv`, `environ`), strict typed readers (`getenv_as[T]`, `getenv_as_or[T]`, `require_env_as[T]`) through `EnvValue`, and the `ScopedEnv` context manager for test isolation. Built-in `EnvValue` conformances include `String`, `Bool`, all `SIMD` scalar and vector widths (`Int`, `UInt`, `Int8` to `Int64`, `UInt8` to `UInt64`, `Float16`/`Float32`/`Float64`), `Optional[T]`, `List[T]`, and `Secret`.
- `envo.dotenv` includes a pure-Mojo `.env` parser, interpolator (`$VAR`, `${VAR}`, `${VAR:-default}`, `${VAR-default}`, `${VAR:?message}`), process loader (`load_dotenv`, `load_dotenv_chain`), and struct emitter (`to_dotenv`, `to_dotenv_file`).
- `envo.secret` adds `Secret`, which always prints `[REDACTED]` in `Writable` and `morph` encoders, exposes `.expose()` and `Secret.from_file(path)`, and resolves Docker and Kubernetes `*_FILE` environment variables automatically.
- `envo.loader` provides one-shot `load_config[T]` (`.toml`, `.yaml`/`.yml`, `.json`, `.env`), `from_env[T]`, `from_dotenv[T]`, and the `Envo[T]` builder with environment profiles (`config.prod.toml`), `.env` chains, nested structs (`APP_DB__PORT`, `--db.port=5432`), CLI flags (`--flag=val`, `--no-flag`, `-vf`), and recursive `Validatable` checks via `build_validated()`.
- `envo.introspect` derives `describe_env[T]`, `.env.example` templates (`env_template[T]`), and aligned CLI and env help tables (`env_help[T]`) from your config struct at compile time.

## Install

Add `envo` from [mojo-forge](https://prefix.dev/channels/mojo-forge/packages/envo) to your `pixi.toml`:

```toml
[workspace]
channels = [
  "https://prefix.dev/mojo-forge",
  "https://conda.modular.com/max",
  "conda-forge",
]
platforms = ["linux-64", "osx-arm64"]

[dependencies]
mojo = ">=1.3.0,<2.0.0"
envo = ">=1.0.0,<2.0.0"
```

```bash
pixi install
```

Requires [pixi](https://pixi.sh). To track `main` directly from git, add `preview = ["pixi-build"]` under `[workspace]` and use:

```toml
[dependencies]
envo = { git = "https://github.com/ehsanmok/envo.git", branch = "main" }
```

## Field mapping

With `prefix="APP_"` and the default nested separator `"__"`:

| Struct field | Config file key | Env var | CLI flag |
| :--- | :--- | :--- | :--- |
| `host` | `host` | `APP_HOST` | `--host` |
| `max_conns` | `max_conns` | `APP_MAX_CONNS` | `--max-conns` |
| `db.port` | `[db] port` | `APP_DB__PORT` | `--db.port` |
| `db.password` | `[db] password` | `APP_DB__PASSWORD` / `APP_DB__PASSWORD_FILE` | `--db.password` |

## Documentation

| Guide | Topics |
| :--- | :--- |
| [Overview](docs/index.md) | Package layout and capabilities |
| [Getting started](docs/getting-started.md) | Installation from `mojo-forge`, five-minute tour, and local commands |
| [1. Env vars and .env files](docs/tutorial/01-env-and-dotenv.md) | `getenv_as`, custom `EnvValue`, `.env` interpolation, `load_dotenv` |
| [2. Layered config](docs/tutorial/02-layered-config.md) | `Envo[T]`, layer order, nested structs, `load_config`, `from_env` |
| [3. Secrets](docs/tutorial/03-secrets.md) | `Secret` redaction, `expose`, `*_FILE` mounts |
| [4. Validation](docs/tutorial/04-validation.md) | `Validatable`, `build_validated`, field paths |
| [5. Profiles](docs/tutorial/05-profiles.md) | `with_profile`, `with_dotenv_profile` |
| [6. CLI flags and templates](docs/tutorial/06-cli-and-templates.md) | `with_cli`, `env_template`, `env_help`, `describe_env` |
| [7. Testing with ScopedEnv](docs/tutorial/07-testing-with-scopedenv.md) | `ScopedEnv`, test isolation |
| [Examples](docs/examples.md) | Catalog of all 5 runnable examples and Pixi tasks |
| [Migrating from v0.2 to v1.0](docs/migration-v1.md) | Upgrade checklist from `v0.2.3` to `v1.0.0` |

## Examples

Run all 5 examples with `pixi run examples`, or individual tasks (`pixi run example` through `pixi run example-profiles`). See [`docs/examples.md`](docs/examples.md) for the catalog covering typed env reads, `.env` interpolation, layered `Envo[T]` config, `Secret` redaction and `*_FILE` mounts, validation, profiles, and `.env.example` generation.

## Development

```bash
pixi run tests          # all 5 test suites + all 5 runnable examples
pixi run examples       # run all 5 examples
pixi run bench          # build (-O3) and run benchmarks
pixi run -e dev format  # format with mojo format
pixi run -e dev docs    # preview mojodoc documentation locally
```

## License

[MIT](LICENSE)
