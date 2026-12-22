"""Throughput benchmarks for envo v1.0.0 -- env access, .env, and layered config."""

from std.benchmark import Bench, BenchConfig, BenchId, Bencher, keep
from std.collections import List

from envo import (
    Envo,
    ScopedEnv,
    getenv,
    getenv_as_or,
    getenv_or,
    load_config,
    parse_dotenv,
)


@fieldwise_init
struct BenchConfig_(Defaultable, Movable):
    var host: String
    var port: Int
    var debug: Bool
    var max_conns: Int
    var db_url: String

    def __init__(out self):
        self.host = "localhost"
        self.port = 8080
        self.debug = False
        self.max_conns = 100
        self.db_url = "postgres://localhost/mydb"


def bench_getenv(mut bencher: Bencher) raises:
    @always_inline
    def call() raises:
        var v = getenv("PATH")
        keep(Bool(v))

    bencher.iter(call)


def bench_getenv_or(mut bencher: Bencher) raises:
    @always_inline
    def call() raises:
        var v = getenv_or("__ENVO_BENCH_MISSING__", "default")
        keep(v.byte_length())

    bencher.iter(call)


def bench_getenv_as_int(mut bencher: Bencher) raises:
    with ScopedEnv("__ENVO_BENCH_PORT__", "9090"):

        @always_inline
        def call() raises:
            var v = getenv_as_or[Int]("__ENVO_BENCH_PORT__", 8080)
            keep(v)

        bencher.iter(call)


def bench_parse_dotenv(mut bencher: Bencher) raises:
    comptime sample = """
# sample .env
HOST=0.0.0.0
PORT=8080
URL="http://${HOST}:${PORT}/${API_VER:-v1}"
DEBUG=false
MAX_CONNS=100
"""

    @always_inline
    def call() raises:
        var d = parse_dotenv(String(sample))
        keep(len(d))

    bencher.iter(call)


def bench_load_config_toml_only(mut bencher: Bencher) raises:
    @always_inline
    def call() raises:
        var cfg = load_config[BenchConfig_]("/tmp/envo_bench.toml")
        keep(cfg.port)

    bencher.iter(call)


def bench_load_config_with_env(mut bencher: Bencher) raises:
    with ScopedEnv("PORT", "9090"):

        @always_inline
        def call() raises:
            var cfg = load_config[BenchConfig_]("/tmp/envo_bench.toml")
            keep(cfg.port)

        bencher.iter(call)


def bench_envo_layered_in_memory(mut bencher: Bencher) raises:
    comptime toml = (
        'host = "localhost"\nport = 8080\ndebug = false\nmax_conns ='
        ' 100\ndb_url = "postgres://localhost/mydb"\n'
    )
    comptime dotenv_str = "PORT=9090\nDEBUG=true\n"

    @always_inline
    def call() raises:
        var args = List[String]()
        args.append("--port=7777")
        var loader = Envo[BenchConfig_]()
        loader.with_toml(String(toml))
        loader.with_dotenv(String(dotenv_str))
        loader.with_cli(args)
        var cfg = loader^.build()
        keep(cfg.port)

    bencher.iter(call)


def main() raises:
    var toml = (
        'host = "localhost"\nport = 8080\ndebug = false\nmax_conns ='
        ' 100\ndb_url = "postgres://localhost/mydb"\n'
    )
    with open("/tmp/envo_bench.toml", "w") as f:
        f.write(toml)

    var config = BenchConfig(max_iters=100_000)
    var bench = Bench(config^)

    bench.bench_function(bench_getenv, BenchId("getenv (PATH)"))
    bench.bench_function(
        bench_getenv_or, BenchId("getenv_or (missing -> default)")
    )
    bench.bench_function(
        bench_getenv_as_int, BenchId("getenv_as_or[Int] (present)")
    )
    bench.bench_function(
        bench_parse_dotenv, BenchId("parse_dotenv (5 keys + interpolation)")
    )
    bench.bench_function(
        bench_load_config_toml_only, BenchId("load_config (TOML file)")
    )
    bench.bench_function(
        bench_load_config_with_env, BenchId("load_config (TOML + OS env)")
    )
    bench.bench_function(
        bench_envo_layered_in_memory,
        BenchId("Envo[T] (TOML + .env + CLI in-memory)"),
    )

    bench.dump_report()
