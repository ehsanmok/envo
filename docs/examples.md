---
title: Examples
section: Reference
order: 1
summary: Catalog of all 5 runnable Mojo examples included with envo v1.0.0.
---

# Runnable examples

All 5 files in `examples/` compile and run as part of `pixi run tests`. Run the full set with `pixi run examples`, or run an individual example using its Pixi task.

| # | File | Pixi task | Topics covered |
| :-: | :--- | :--- | :--- |
| 00 | `examples/example.mojo` | `pixi run example` | Quick-start tour: `getenv`, `getenv_as_or`, and `load_config` |
| 01 | `examples/01_env_and_dotenv.mojo` | `pixi run example-env` | Typed env reads, custom `EnvValue`, `ScopedEnv`, `environ`, and `.env` interpolation |
| 02 | `examples/02_layered_config.mojo` | `pixi run example-config` | Fluent `Envo[T]` across TOML, `.env`, OS env (`PREFIX_NESTED__KEY`), and CLI flags |
| 03 | `examples/03_secrets_and_validation.mojo` | `pixi run example-secrets` | `Secret` redaction, Docker/Kubernetes `*_FILE` mounts, and recursive `Validatable` |
| 04 | `examples/04_profiles_and_templates.mojo` | `pixi run example-profiles` | `with_profile` (`config.prod.toml`), `env_template[T]` (`.env.example`), and `env_help[T]` |
