---
title: "5. Profiles"
section: Tutorial
order: 5
summary: Keep one base config and small per-environment overrides for TOML, YAML, JSON and .env files.
---

# 5. Profiles

Development and production share most settings. A profile is a second file that states only what differs, chosen by an environment variable.

## `with_profile`

`with_profile("config.toml")` loads `config.toml`, then reads `APP_ENV`. When that is `prod`, it overlays `config.prod.toml`.

![How with_profile decides which override file to apply](../diagrams/profile-resolution.excalidraw.svg)

```mojo
from envo import Envo, ScopedEnv


@fieldwise_init
struct Config(Defaultable, Movable):
    var workers: Int
    var cache_url: String

    def __init__(out self):
        self.workers = 1
        self.cache_url = "redis://127.0.0.1:6379"


def load(default_profile: String = "") raises:
    var loader = Envo[Config]()
    loader.with_profile(
        "/tmp/envo_tut05.toml",
        profile_env="APP_ENV",
        default_profile=default_profile,
    )
    var cfg = loader^.build()
    print(cfg.workers, cfg.cache_url)


def main() raises:
    with open("/tmp/envo_tut05.toml", "w") as f:
        f.write('workers = 4\ncache_url = "redis://localhost:6379"\n')
    with open("/tmp/envo_tut05.prod.toml", "w") as f:
        f.write("workers = 32\n")
    with open("/tmp/envo_tut05.dev.toml", "w") as f:
        f.write("workers = 2\n")

    with ScopedEnv.unset("APP_ENV"):
        load()
        load(default_profile="dev")
    with ScopedEnv("APP_ENV", "prod"):
        load(default_profile="dev")
    with ScopedEnv("APP_ENV", "staging"):
        load()
```

<!-- output -->
```text
4 redis://localhost:6379
2 redis://localhost:6379
32 redis://localhost:6379
4 redis://localhost:6379
```

The `prod` file changed `workers` and left `cache_url` alone. There is no `staging` file, so that run keeps the base values without an error. The base file is required unless you pass `base_required=False`.

## `.env` profiles

`with_dotenv_profile(dir=".")` applies `.env`, then `.env.{profile}`, then `.env.local`. Each is optional, and later files win. `.env.local` is applied for every profile, which suits machine-specific values that you do not commit.

```mojo
from std.os import makedirs

from envo import Envo, ScopedEnv


@fieldwise_init
struct Config(Defaultable, Movable):
    var host: String
    var port: Int
    var debug: Bool

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080
        self.debug = False


def main() raises:
    var dir = "/tmp/envo_tut05_env"
    makedirs(dir, exist_ok=True)
    with open(dir + "/.env", "w") as f:
        f.write("APP_HOST=base\nAPP_PORT=1000\n")
    with open(dir + "/.env.prod", "w") as f:
        f.write("APP_HOST=prod\n")
    with open(dir + "/.env.local", "w") as f:
        f.write("APP_DEBUG=true\n")

    with ScopedEnv("APP_ENV", "prod"):
        var loader = Envo[Config]()
        loader.with_dotenv_profile[prefix="APP_"](dir=dir)
        var cfg = loader^.build()
        print(cfg.host, cfg.port, cfg.debug)
```

<!-- output -->
```text
prod 1000 True
```

This reads the files straight into the struct. The process environment is not changed, unlike `load_dotenv`.

Each file is expanded on its own here. A `${VAR}` in `.env.local` does not see keys from `.env`; it can see the process environment. If files need to reference each other, use `load_dotenv_chain` from [chapter 1](01-env-and-dotenv.md) followed by `with_env`.

## Putting the layers in order

A service that uses everything so far loads in this order:

```mojo
from std.collections import List

from envo import Envo, ScopedEnv


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int

    def __init__(out self):
        self.port = 8080


def load(args: List[String]) raises -> Config:
    var loader = Envo[Config]()
    loader.with_profile("config.toml", base_required=False)
    loader.with_dotenv_profile[prefix="APP_"]()
    loader.with_env[prefix="APP_"]()
    loader.with_cli(args)
    return loader^.build_validated()


def main() raises:
    var env = ScopedEnv.unset("APP_ENV")
    env.set("APP_PORT", "9000")
    with env:
        print(load(List[String]()).port)
```

<!-- output -->
```text
9000
```

Next: [6. CLI flags and templates](06-cli-and-templates.md).
