---
title: "6. CLI flags and templates"
section: Tutorial
order: 6
summary: Override any field from the command line, and generate .env.example and help text from the same struct.
---

# 6. CLI flags and templates

The struct already names every setting. envo derives command-line flags from it, and can print the matching `.env.example` and help table so they do not drift from the code.

## Flags

`with_cli` takes the arguments without the program name. Each one is classified like this.

![How envo reads one command-line argument](../diagrams/cli-flag-parsing.excalidraw.svg)

```mojo
from std.collections import List

from envo import Envo


@fieldwise_init
struct DbConfig(Copyable, Defaultable, Movable):
    var port: Int

    def __init__(out self):
        self.port = 5432


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int
    var debug: Bool
    var verbose: Bool
    var tags: List[String]
    var db: DbConfig

    def __init__(out self):
        self.port = 8080
        self.debug = True
        self.verbose = False
        self.tags = List[String]()
        self.db = DbConfig()


def main() raises:
    var args = List[String]()
    args.append("-p")
    args.append("9000")
    args.append("--no-debug")
    args.append("--db.port=6432")
    args.append("--tags=a,b")
    args.append("--tags")
    args.append("c")
    args.append("-v")

    var loader = Envo[Config]()
    loader.with_cli(args)
    var cfg = loader^.build()

    print("port:   ", cfg.port)
    print("debug:  ", cfg.debug)
    print("verbose:", cfg.verbose)
    print("db.port:", cfg.db.port)
    print("tags:   ", len(cfg.tags), cfg.tags[0], cfg.tags[1], cfg.tags[2])
```

<!-- output -->
```text
port:    9000
debug:   False
verbose: True
db.port: 6432
tags:    3 a b c
```

Values can be written `--port 9000` or `--port=9000`. A repeated list flag appends, and the first one on the command line replaces whatever earlier layers put there.

## Short flags

A short flag matches the first letter of a top-level field. When two fields share a letter, the one declared first gets it. Booleans can be combined, so `-dv` sets both `debug` and `verbose`. Anything wrong raises.

```mojo
from std.collections import List

from envo import Envo


@fieldwise_init
struct Config(Defaultable, Movable):
    var debug: Bool
    var verbose: Bool
    var name: String

    def __init__(out self):
        self.debug = False
        self.verbose = False
        self.name = "svc"


def attempt(arg: String) raises:
    var args = List[String]()
    args.append(arg)
    var loader = Envo[Config]()
    try:
        loader.with_cli(args)
        var cfg = loader^.build()
        print(arg, "-> debug:", cfg.debug, "verbose:", cfg.verbose)
    except e:
        print(e)


def main() raises:
    attempt("-dv")
    attempt("--nope")
    attempt("--no-name")
    attempt("-dn")
    attempt("serve")
```

<!-- output -->
```text
-dv -> debug: True verbose: True
Unknown flag: --nope
envo: --no-name is only valid for boolean flags
envo: combined short flag -n must be boolean
Expected --flag or -x, got: serve
```

`with_cli` treats every argument as a setting, so positional arguments such as `serve` are an error. Remove them first. To pass the real command line:

```mojo
from std.collections import List
from std.sys import argv

from envo import Envo


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int

    def __init__(out self):
        self.port = 8080


def main() raises:
    var raw = argv()
    var args = List[String]()
    for i in range(1, len(raw)):
        args.append(String(raw[i]))

    var loader = Envo[Config]()
    loader.with_cli(args)
    print(loader^.build().port)
```

<!-- output -->
```text
8080
```

`apply_cli_args(cfg, args)` does the same to a struct you already have.

## `.env.example` and help text

```mojo
from std.collections import List, Optional

from envo import Secret, env_help, env_template


@fieldwise_init
struct CacheConfig(Copyable, Defaultable, Movable):
    var url: String
    var ttl_sec: Int

    def __init__(out self):
        self.url = "redis://127.0.0.1:6379"
        self.ttl_sec = 300


@fieldwise_init
struct WorkerConfig(Defaultable, Movable):
    var concurrency: Int
    var region: Optional[String]
    var signing_key: Secret
    var cache: CacheConfig

    def __init__(out self):
        self.concurrency = 4
        self.region = None
        self.signing_key = Secret()
        self.cache = CacheConfig()


def main() raises:
    print(env_template[WorkerConfig, prefix="WORKER_"]())
    print(env_help[WorkerConfig, prefix="WORKER_"]("worker"))
```

<!-- output -->
```text
# Configuration template for WorkerConfig
WORKER_CONCURRENCY=4  # Int
# WORKER_REGION=  # Optional[String]
# Secret (or set WORKER_SIGNING_KEY_FILE)
WORKER_SIGNING_KEY=<secret>
WORKER_CACHE__URL=redis://127.0.0.1:6379  # String
WORKER_CACHE__TTL_SEC=300  # Int

Usage: worker [OPTIONS]

Options (CLI > env > file > defaults):
  --concurrency    WORKER_CONCURRENCY     Int               [default: 4]
  --region         WORKER_REGION          Optional[String]  [optional]
  --signing-key    WORKER_SIGNING_KEY     Secret            [default: <secret>]
  --cache.url      WORKER_CACHE__URL      String            [default: redis://127.0.0.1:6379]
  --cache.ttl-sec  WORKER_CACHE__TTL_SEC  Int               [default: 300]
```

The template is a starting point to edit, not a file to load unchanged:

- `<secret>` is a placeholder. Loaded as it stands, the secret is the text `<secret>`.
- A field whose default is empty (an empty string or list) produces `NAME=  # Type`. The `.env` parser reads `# Type` as the value of that line. Fill it in or delete the line.

The header of the help table states the usual precedence. As [chapter 2](02-layered-config.md) showed, the real one is your call order.

## Field metadata

`describe_env` returns the data behind both outputs, for your own formats.

```mojo
from envo import Secret, describe_env


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int
    var token: Secret

    def __init__(out self):
        self.port = 8080
        self.token = Secret()


def main() raises:
    var specs = describe_env[Config, prefix="APP_"]()
    for i in range(len(specs)):
        ref spec = specs[i]
        print(spec.field_path, spec.env_var, spec.cli_flag, spec.type_name, spec.is_secret)
```

<!-- output -->
```text
port APP_PORT --port Int False
token APP_TOKEN --token Secret True
```

Next: [7. Testing with ScopedEnv](07-testing-with-scopedenv.md).
