# Copyright(c) 2015-2024 ACCESS CO., LTD. All rights reserved.

# Change in `mix_common.exs` should trigger full compilation of the antikythera project
# (see also `Mix.Tasks.Compile.PropagateFileModifications`)
mix_path = Path.join(__DIR__, "mix.exs")
mix_common_path = Path.join(__DIR__, "mix_common.exs")

if File.stat!(mix_path).mtime < File.stat!(mix_common_path).mtime do
  File.touch!(mix_path)
end

# It's allowed to load `mix_common.exs` multiple times in case it is changed after successful deps.update.
# We temporarily disable "redefining module" warning.
Code.compiler_options(ignore_module_conflict: true)
Code.require_file(mix_common_path)
Code.compiler_options(ignore_module_conflict: false)

# Cleanup too-old entries in tmp/ (if any)
case File.ls(Path.join(__DIR__, "tmp")) do
  {:error, :enoent} ->
    :ok

  {:ok, entries} ->
    one_day_ago_in_seconds = System.system_time(:second) - 24 * 60 * 60

    Enum.each(entries, fn entry ->
      path = Path.join([__DIR__, "tmp", entry])

      if File.stat!(path, time: :posix).mtime < one_day_ago_in_seconds do
        IO.puts("Removing old entry in tmp/ : #{path}")
        File.rm_rf!(path)
      end
    end)
end

defmodule Antikythera.Mixfile do
  use Mix.Project

  @github_url "https://github.com/access-company/antikythera"

  # Rewrite the followings to the new version when you release a new version.
  @project_version Antikythera.MixCommon.version_with_last_commit_info("0.6.1")
  @doc_version "master"

  def project() do
    [
      app: :antikythera,
      version: @project_version,
      elixirc_paths: elixirc_paths(),
      # Put `:croma` after `:elixir` (as gear projects do) so that `Croma.New1Existence.has_new1?/1` doesn't raise
      # for type modules generated concurrently by multiple files (e.g. test files compiled in parallel).
      compilers: Mix.compilers() ++ [:croma],
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      source_url: @github_url,
      homepage_url: @github_url,
      description: "An Elixir framework to build your own in-house PaaS (Platform as a Service).",
      package: package(),
      docs: docs()
    ] ++ Antikythera.MixCommon.common_project_settings()
  end

  def cli() do
    Antikythera.MixCommon.cli_settings()
  end

  def application() do
    [
      mod: {AntikytheraCore, []},
      applications:
        Antikythera.MixCommon.antikythera_runtime_dependency_applications(deps()) ++
          Application.fetch_env!(:antikythera, :required_applications)
    ]
  end

  defp elixirc_paths() do
    default = ["lib", "core", "eal"]

    additional =
      if System.get_env("ANTIKYTHERA_COMPILE_ENV") in [nil, "local"], do: ["local"], else: []

    default ++ additional
  end

  defp deps() do
    # In order to uniquely determine which versions of libraries are used by gears,
    # antikythera explicitly specify exact versions of all deps, including indirect ones
    # (otherwise versions of indirect deps become ambiguous in gear projects).
    [
      # The following libraries are included to realize antikythera's features;
      # these are considered as implementation details of antikythera and thus must not be used by gear implementations.
      {:cowboy, "2.16.1", [antikythera_internal: true]},
      {:cowlib, "2.17.1", [antikythera_internal: true]},
      {:hackney, "1.25.0", [antikythera_internal: true]},
      {:calliope,
       [
         git: "git@github.com:access-company/calliope.git",
         ref: "29d15fb0fdfd46ba8d3e03b73e2ec36661796f74",
         antikythera_internal: true
       ]},
      {:pool_sup, "0.7.0", [antikythera_internal: true]},
      {:raft_fleet, "0.11.0", [antikythera_internal: true]},
      {:rafted_value, "0.12.0", [antikythera_internal: true]},
      {:syn, "3.4.0", [antikythera_internal: true]},
      {:fast_xml, "1.1.57", [antikythera_internal: true]},
      {:foretoken, "0.3.0", [antikythera_internal: true]},
      {:recon, "2.5.6", [antikythera_internal: true]},

      # The following libraries are used by both antikythera itself and gears.
      {:poison, "6.0.0"},
      {:jason, "1.4.5"},
      {:gettext, "0.17.1"},
      {:croma, "0.13.0"},
      {:logger_backends, "1.0.1"},
      {:ex_json_schema, "0.11.4"},
      # Required by ex_json_schema (optionally used by jason and poison); exposed so that gears can use Decimal.
      # `override: true` is needed because poison optionally requires decimal ~> 2.1.
      # Gears may use Decimal directly, but must not use poison's Decimal feature; it is unverified against 3.x.
      {:decimal, "3.1.2", [override: true]},

      # tools
      {:exsync, "0.4.1", [only: :dev]},
      {:ex_doc, "0.40.1", [only: :dev, runtime: false]},
      {:dialyxir, "1.4.7", [only: :dev, runtime: false]},
      {:credo, "1.7.17", [only: :dev, runtime: false]},
      {:mix_test_watch, "1.4.0", [only: :dev, runtime: false]},
      # Both are mocking libraries for tests. `mimic` is recommended for new tests since
      # it also supports `async: true`, while `meck` is kept for existing gears.
      {:meck, "1.1.1", [only: :test]},
      {:mimic, "1.7.4", [only: :test]},
      {:excoveralls, "0.18.5", [only: :test]},
      {:stream_data, "1.3.0", [only: :test]},
      {:yaml_elixir, "2.11.0", [only: :test]},
      # as a websocket client implementation to use during test (including upgrade_compatibility_test)
      {:websocket_client, "1.6.1", [only: :test]},

      # indirect deps
      # cowboy
      {:ranch, "1.8.1", [indirect: true]},
      # hackney
      # hackney 1.x requires ~> 2.15.0, but it only calls `certifi:cacerts/0`, which this version also provides.
      {:certifi, "2.18.0", [indirect: true, override: true]},
      # hackney
      {:ssl_verify_fun, "1.1.9", [indirect: true]},
      # hackney
      {:idna, "6.1.1", [indirect: true]},
      # hackney
      {:metrics, "1.0.1", [indirect: true]},
      # hackney
      {:mimerl, "1.4.0", [indirect: true]},
      # hackney
      {:parse_trans, "3.4.1", [indirect: true]},
      # idna
      {:unicode_util_compat, "0.7.1", [indirect: true]},
      # fast_xml
      {:p1_utils, "1.0.28", [indirect: true]},

      # indirect tool deps
      # credo
      {:bunt, "1.0.0", [indirect: true, only: :dev]},
      # ex_doc
      {:earmark_parser, "1.4.44", [indirect: true, only: :dev]},
      # ex_doc
      {:makeup_elixir, "1.0.1", [indirect: true, only: :dev]},
      # ex_doc
      {:makeup_erlang, "1.0.3", [indirect: true, only: :dev]},
      # makeup_elixir
      {:makeup, "1.2.1", [indirect: true, only: :dev]},
      # makeup
      {:nimble_parsec, "1.4.2", [indirect: true, only: :dev]},
      # credo, exsync and mix_test_watch
      {:file_system, "1.1.1", [indirect: true, only: :dev]},
      # dialyxir
      {:erlex, "0.2.8", [indirect: true, only: :dev]},
      # yaml_elixir
      {:yamerl, "0.10.0", [indirect: true, only: :test]}
    ]
  end

  defp package() do
    [
      licenses: ["Apache 2.0"],
      maintainers: ["antikythera-gr@access-company.com"],
      links: %{"GitHub" => @github_url},
      files: [
        "config",
        "core",
        "eal",
        "lib",
        "local",
        "priv",
        "rel",
        "CHANGELOG.md",
        "LICENSE",
        "mix_common.exs",
        "mix.exs",
        "README.md"
      ]
    ]
  end

  defp docs() do
    [
      assets: %{"doc_src/assets" => "assets"},
      extras: [
        "README.md",
        "STYLE_GUIDE.md",
        "CONTRIBUTING.md",
        "doc_src/getting_started.md",
        "doc_src/development_environment.md",
        "doc_src/library_dependencies.md",
        {:"doc_src/gear_developers/README.md", [filename: "gear_developers"]},
        "doc_src/gear_developers/deployment.md",
        "doc_src/gear_developers/routing.md",
        "doc_src/gear_developers/g2g.md",
        "doc_src/gear_developers/controller.md",
        "doc_src/gear_developers/dynamic_html.md",
        "doc_src/gear_developers/websocket.md",
        "doc_src/gear_developers/async_job.md",
        "doc_src/gear_developers/executor_pool.md",
        "doc_src/gear_developers/logging.md",
        "doc_src/gear_developers/metrics_reporting.md",
        "doc_src/gear_developers/alerting.md",
        "doc_src/gear_developers/gear_config.md",
        "doc_src/gear_developers/i18n.md",
        "doc_src/gear_developers/testing.md",
        "doc_src/gear_developers/must_nots.md",
        "doc_src/gear_developers/limitations.md"
      ],
      groups_for_extras: [
        Basics: Path.wildcard("doc_src/*.md"),
        "Antikythera Instance Administration":
          Path.wildcard("doc_src/instance_administrators/*.md"),
        "Gear Development": Path.wildcard("doc_src/gear_developers/*.md")
      ],
      source_ref: @doc_version
    ]
  end
end
