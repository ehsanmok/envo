---
title: "2. Layered config, secrets, and validation"
section: Tutorial
order: 2
summary: Compose TOML/YAML/JSON files, environment profiles, .env chains, OS env + *_FILE secrets, CLI flags, recursive Validatable checks, and .env.example generation.
---

# Layered config, secrets, and validation

`Envo[T]` populates a typed Mojo struct by applying partial overrides in order. Each layer updates only the keys it specifies, keeping nested defaults from earlier layers intact.

![envo layered configuration precedence](../diagrams/config-precedence.excalidraw.svg)

## Field name mapping

Compile-time reflection maps each struct field across config files, environment variables, and CLI flags (shown with `prefix="APP_"` and default `separator="__"`):

| Struct field | Config file key | Env var | CLI flag |
| :--- | :--- | :--- | :--- |
| `host` | `host` | `APP_HOST` | `--host` |
| `max_conns` | `max_conns` | `APP_MAX_CONNS` | `--max-conns` |
| `db.port` | `[db] port` | `APP_DB__PORT` | `--db.port` |
| `db.pool_size` | `[db] pool_size` | `APP_DB__POOL_SIZE` | `--db.pool-size` |

## Building a layered configuration with `Envo[T]`

Define nested config structs with `@fieldwise_init`, `Defaultable`, `Movable`, and (optionally) `Validatable`:

```mojo
from std.collections import List, Optional
from envo import Envo, Secret, Validatable, Validator


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable, Validatable):
    var host: String
    var port: UInt16
    var pool_size: Int
    var password: Secret

    def __init__(out self):
        self.host = "127.0.0.1"
        self.port = 5432
        self.pool_size = 16
        self.password = Secret()

    def validate(self, mut v: Validator):
        v.check_non_empty("host", self.host)
        v.check_range("port", Int(self.port), 1, 65535)
        v.check_range("pool_size", self.pool_size, 1, 256)


@fieldwise_init
struct AppConfig(Copyable, Defaultable, Movable, Validatable):
    var name: String
    var debug: Bool
    var tags: List[String]
    var timeout_sec: Optional[Float64]
    var db: DbConfig

    def __init__(out self):
        self.name = "billing-api"
        self.debug = False
        self.tags = List[String]()
        self.timeout_sec = None
        self.db = DbConfig()

    def validate(self, mut v: Validator):
        v.check_non_empty("name", self.name)


def load_app_config(cli_args: List[String]) raises -> AppConfig:
    var loader = Envo[AppConfig]()
    loader.with_profile("config.toml", profile_env="APP_ENV", base_required=False)
    loader.with_dotenv_profile[prefix="APP_"](dir=".", profile_env="APP_ENV")
    loader.with_env[prefix="APP_"]()
    loader.with_cli(cli_args)
    return loader^.build_validated()
```

### How each layer works

- `with_file(path, required=True)` detects `.toml`, `.yaml`/`.yml`, `.json`, and `.env` by filename or extension. For in-memory strings in unit tests, use `with_toml`, `with_yaml`, `with_json`, or `with_dotenv`.
- `with_profile("config.toml", profile_env="APP_ENV")` loads `config.toml` and, when `APP_ENV=prod` is set (or `default_profile="dev"` is passed), overlays `config.prod.toml` if it exists.
- `with_dotenv_profile[prefix="APP_"](dir=".", profile_env="APP_ENV")` overlays `.env`, `.env.{profile}`, and `.env.local` in order, skipping missing files.
- `with_env[prefix="APP_"]()` reads process env vars (and `*_FILE` secret mounts when `allow_file_suffix=True`, the default). Use `with_env_dict` to pass an explicit `Dict[String, String]`.
- `with_cli(args)` parses long flags (`--host val`, `--host=val`), boolean flags and negations (`--debug`, `--no-debug`), short flags and combined short booleans (`-p 8080`, `-dv`), nested dot paths (`--db.port=6432`), and comma-separated or repeated lists (`--tags=a,b --tags=c`).
- `build()` consumes the builder and returns `T`. `build_validated()` runs recursive `Validatable` checks across the root struct and nested structs, reporting dot-paths such as `db.pool_size: must be in range [1, 256]`.

## Direct one-shot helpers

When you do not need custom layer ordering, use the single-call helpers:

```mojo
from envo import from_dotenv, from_dotenv_file, from_env, from_env_dict, load_config

var from_file_env_cli = load_config[AppConfig, prefix="APP_"]("config.toml", args=cli_args)
var env_only = from_env[AppConfig, prefix="APP_"]()
var dotenv_only = from_dotenv_file[AppConfig, prefix="APP_"](".env")
```

## Redacted `Secret` and `*_FILE` mounts

Wrap credentials in `Secret` so they never leak into logs, `print()` statements, `to_dotenv()`, or `morph.to_json()` snapshots:

```mojo
from envo import Secret

var key = Secret("sk-live-12345")
print(key)           # [REDACTED]
print(key.expose())  # sk-live-12345
```

For Docker Swarm and Kubernetes secret volumes, `envo` supports both explicit `Secret.from_file("/run/secrets/db_password")` and automatic `*_FILE` resolution in `with_env` / `from_env`:

- If `APP_DB__PASSWORD` is unset and `APP_DB__PASSWORD_FILE=/run/secrets/db_password` is set, `envo` reads the file, trims a single trailing `\n` or `\r\n`, and assigns the `Secret`.
- `to_dotenv(cfg)` emits `[REDACTED]` for `Secret` fields by default; pass `expose_secrets=True` only when intentionally writing credentials.

## Generating `.env.example` and CLI/env help

Because `envo` knows every field, prefix, separator, and default value at compile time, it can generate templates and help tables directly from your config struct:

```mojo
from envo import describe_env, env_help, env_template

# Ready-to-commit .env.example template
print(env_template[AppConfig, prefix="APP_"]())

# Aligned CLI flag + env var + type + default table
print(env_help[AppConfig, prefix="APP_"]("billing-api"))

# Structured metadata list (field_path, env_var, cli_flag, type_name, is_secret, ...)
var specs = describe_env[AppConfig, prefix="APP_"]()
```
