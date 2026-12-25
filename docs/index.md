---
title: Overview
section: Getting Started
order: 1
summary: Typed process environment readers, .env interpolation, redacted secrets, and layered configuration across TOML, YAML, JSON, .env, OS env, and CLI for Mojo 1.3+.
---

# envo v1.0.0

`envo` is a Mojo 1.3+ configuration and environment library built on [`morph v1.0`](https://github.com/ehsanmok/morph).

You define a plain Mojo struct with `@fieldwise_init` and `Defaultable`, and `envo` populates it from config files (TOML, YAML, JSON), environment profiles, `.env` chains, OS environment variables, Docker or Kubernetes `*_FILE` secret mounts, and CLI flags using Mojo's compile-time `reflect[T]`. For single-variable lookups, `envo` provides typed parsers (`getenv_as[T]`), redacted `Secret` values, and `ScopedEnv` for isolated tests.

![envo layered configuration precedence](diagrams/config-precedence.excalidraw.svg)

## Capabilities

| Area | What `envo` provides |
| :--- | :--- |
| Typed env reads | `getenv`, `getenv_raw`, `getenv_or`, `require_env`, `has_env`, `setenv`, `unsetenv`, `environ`, plus `getenv_as[T]` and `require_env_as[T]` across scalars, `SIMD`, `Optional[T]`, `List[T]`, and custom `EnvValue` types. |
| Test isolation | `ScopedEnv` temporarily sets or unsets keys and restores the exact prior state on exit, even if the block raises an error. |
| `.env` files | Pure-Mojo parser supporting UTF-8 BOM, `export`, multiline quotes, escapes, `${VAR:-default}` / `${VAR-default}` / `${VAR:?message}` expansion, `load_dotenv`, `load_dotenv_chain`, and `to_dotenv`. |
| Redacted secrets | `Secret` prints `[REDACTED]` in `Writable` and `morph` encoders, exposes `.expose()` and `Secret.from_file(path)`, and resolves `*_FILE` env vars automatically. |
| Layered config | `Envo[T]` and `load_config[T]` overlay struct defaults, TOML/YAML/JSON files, profile overrides (`config.prod.toml`), `.env` chains, OS env vars, CLI flags (`--nested.field`, `--no-flag`, `-vf`), and recursive `Validatable` checks. |
| Introspection | `describe_env[T]`, `env_template[T]` (`.env.example` generator), and `env_help[T]` (aligned CLI and env reference table) derived at compile time from your struct. |

## Choose your starting point

| If you want to... | Start here |
| :--- | :--- |
| Install `envo` from `mojo-forge` and run your first config loader | [Getting started](getting-started.md) |
| Read typed env vars and parse or load `.env` files | [1. Env vars and .env files](tutorial/01-env-and-dotenv.md) |
| Fill a struct from files, `.env`, env vars and CLI flags | [2. Layered config](tutorial/02-layered-config.md) |
| Keep passwords out of logs and read mounted secret files | [3. Secrets](tutorial/03-secrets.md) |
| Reject a bad configuration at startup | [4. Validation](tutorial/04-validation.md) |
| Keep per-environment overrides | [5. Profiles](tutorial/05-profiles.md) |
| Take CLI flags and generate `.env.example` and help text | [6. CLI flags and templates](tutorial/06-cli-and-templates.md) |
| Test environment-driven code | [7. Testing with ScopedEnv](tutorial/07-testing-with-scopedenv.md) |
| Run the bundled examples with Pixi tasks | [Examples](examples.md) |
| Upgrade an existing `v0.2.x` project to `v1.0.0` | [Migrating from v0.2 to v1.0](migration-v1.md) |
| Browse every module, struct, trait, and function signature | [API Reference](envo/index.html) |
