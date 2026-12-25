---
title: Getting Started
section: Getting Started
order: 2
summary: Install envo v1.0.0 from mojo-forge via Pixi and run your first typed env lookup, .env load, and layered configuration pipeline.
---

# Getting started

## 1. Install `envo` from `mojo-forge`

Add `https://prefix.dev/mojo-forge` to your project's `pixi.toml` and depend on `envo`:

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

Run `pixi install`:

```bash
pixi install
```

To track `main` directly from git, add `preview = ["pixi-build"]` under `[workspace]` and use:

```toml
[dependencies]
envo = { git = "https://github.com/ehsanmok/envo.git", branch = "main" }
```

## 2. Five-minute tour

The top-level `envo` package re-exports all public types and functions:

```mojo
from std.collections import List

from envo import (
    Envo,
    Secret,
    Validatable,
    Validator,
    getenv_as_or,
    load_config,
)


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
    # 1. Typed single-variable lookup with fallback
    var workers = getenv_as_or[Int]("WORKERS", 4)

    # 2. Fluent layered configuration (file -> profile -> .env -> env -> CLI)
    var args = List[String]()
    args.append("--db.port=6432")

    var loader = Envo[AppConfig]()
    loader.with_profile("config.toml", profile_env="APP_ENV", base_required=False)
    loader.with_dotenv_file(".env", required=False)
    loader.with_env[prefix="APP_"]()
    loader.with_cli(args)
    var cfg = loader^.build_validated()

    print("Service:", cfg.name, "workers:", workers, "db:", cfg.db.host, cfg.db.port)
    print("Password (safe to log):", cfg.db.password)  # [REDACTED]
```

## 3. One-shot `load_config`

When you only need a config file (`.toml`, `.yaml`/`.yml`, `.json`, or `.env`) overlaid with OS environment variables and optional CLI arguments, call `load_config[T]` directly:

```mojo
var cfg = load_config[AppConfig, prefix="APP_"]("config.toml", args=args^)
```

## 4. Running inside a clone of `envo`

Inside a local checkout, pass `-I .` when invoking `mojo`, or run the Pixi tasks:

```bash
pixi run tests           # all 5 test suites + all 5 runnable examples
pixi run examples        # run every file under examples/
pixi run bench           # build (-O3) and run benchmarks
pixi run -e dev format   # format with mojo format
pixi run -e dev docs     # preview mojodoc documentation locally
```

Next, read [1. Env vars and .env files](tutorial/01-env-and-dotenv.md) for typed single-variable access, custom `EnvValue` types, and `.env` variable expansion. The tutorial has seven chapters and ends with testing.
