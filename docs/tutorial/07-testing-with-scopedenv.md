---
title: "7. Testing with ScopedEnv"
section: Tutorial
order: 7
summary: Test environment-driven code without leaking variables from one test into the next.
---

# 7. Testing with `ScopedEnv`

The environment is shared by the whole process. A test that calls `setenv` and then fails before `unsetenv` changes what the next test sees. `ScopedEnv` is a context manager that puts things back.

![ScopedEnv saves prior values on entry and restores them on both exits](../diagrams/scoped-env-lifecycle.excalidraw.svg)

On entry it records, for every key, whether it was unset or what it held. On exit it restores in reverse order, whether the block returned or raised. The error is not swallowed.

## Restoring after a failure

```mojo
from envo import ScopedEnv, getenv_or


def main() raises:
    with ScopedEnv("DEMO_MODE", "outer"):
        try:
            with ScopedEnv("DEMO_MODE", "inner"):
                print("inside:", getenv_or("DEMO_MODE", "-"))
                raise Error("test failed")
        except e:
            print("caught:", e)
        print("after: ", getenv_or("DEMO_MODE", "-"))
    print("end:   ", getenv_or("DEMO_MODE", "-"))
```

<!-- output -->
```text
inside: inner
caught: test failed
after:  outer
end:    -
```

## The ways to build one

| Form | Effect inside the block |
| :--- | :--- |
| `ScopedEnv("KEY", "value")` | sets one variable |
| `ScopedEnv(dict)` | sets every entry |
| `ScopedEnv.unset("KEY")` | removes one variable |
| `env.set("KEY", "value")` | adds another variable to set |
| `env.remove("KEY")` | adds another variable to remove |

Call `set` and `remove` before the `with` block. Nothing changes until the block is entered.

## A config loader under test

Test both what you set and what you left out. A variable from your own shell can otherwise make a test pass or fail on one machine only, so remove the ones you expect to be absent.

```mojo
from std.collections import Dict
from std.testing import assert_equal, assert_raises

from envo import Envo, ScopedEnv, Validatable, Validator


@fieldwise_init
struct Config(Defaultable, Movable, Validatable):
    var host: String
    var port: Int

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080

    def validate(self, mut v: Validator):
        v.check_range("port", self.port, 1024, 65535)


def load() raises -> Config:
    var loader = Envo[Config]()
    loader.with_env[prefix="APP_"]()
    return loader^.build_validated()


def test_defaults() raises:
    var env = ScopedEnv.unset("APP_HOST")
    env.remove("APP_PORT")
    with env:
        var cfg = load()
        assert_equal(cfg.host, "localhost")
        assert_equal(cfg.port, 8080)


def test_overrides() raises:
    var vars = Dict[String, String]()
    vars["APP_HOST"] = "example.test"
    vars["APP_PORT"] = "9000"
    with ScopedEnv(vars):
        var cfg = load()
        assert_equal(cfg.host, "example.test")
        assert_equal(cfg.port, 9000)


def test_privileged_port_is_rejected() raises:
    with ScopedEnv("APP_PORT", "80"):
        with assert_raises(contains="port: must be in [1024, 65535]"):
            _ = load()


def main() raises:
    test_defaults()
    test_overrides()
    test_privileged_port_is_rejected()
    print("3 tests passed")
```

<!-- output -->
```text
3 tests passed
```

## Tests that need no environment

`with_env_dict` and `from_env_dict` take a `Dict`, so nothing global changes. Use them for mapping and parsing rules, and keep `ScopedEnv` for code that reads the process itself.

```mojo
from std.collections import Dict
from std.testing import assert_equal

from envo import from_env_dict


@fieldwise_init
struct Config(Defaultable, Movable):
    var port: Int

    def __init__(out self):
        self.port = 8080


def main() raises:
    var vars = Dict[String, String]()
    vars["APP_PORT"] = "9000"
    assert_equal(from_env_dict[Config, prefix="APP_"](vars).port, 9000)
    print("ok")
```

<!-- output -->
```text
ok
```

## Common mistakes

- Creating a `ScopedEnv` and never entering it with `with`. No variable changes.
- Running tests that edit the environment on several threads at once. The environment is one per process, and `ScopedEnv` does not lock it.

That is the whole tutorial. Continue with the [examples](../examples.md) or the [API reference](https://ehsanmok.github.io/envo/envo/index.html).
