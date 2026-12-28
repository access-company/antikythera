# Copyright(c) 2015-2024 ACCESS CO., LTD. All rights reserved.

import Config, only: [config: 2]

for {app, kw} <- Antikythera.MixConfig.all() do
  config(app, kw)
end

# Auxiliary variables.
repo_tmp_dir_basename = if System.get_env("ANTIKYTHERA_COMPILE_ENV") == "local", do: "local", else: :os.getpid()
repo_tmp_dir = Path.join([__DIR__, "..", "tmp", repo_tmp_dir_basename]) |> Path.expand()

config :antikythera, [
  # Name of the OTP application that runs as an antikythera instance.
  antikythera_instance_name: :antikythera, # `:antikythera` is used here only for testing.

  # Directory (which can be in a NFS volume) where antikythera's configuration files, build artifacts, etc. are stored.
  antikythera_root_dir: Path.join(repo_tmp_dir, "root"),

  # Directory where `Antikythera.Tmpdir.make/2` creates temporary workspaces for gear implementations.
  gear_tmp_dir: Path.join(repo_tmp_dir, "gear_tmp"),

  # Directory where log/snapshot files of persistent Raft consensus groups are stored.
  # (this is used by `AntikytheraCore.AsyncJob.RaftOptionsMaker`).
  raft_persistence_dir_parent: Path.join(repo_tmp_dir, "raft_fleet"),

  # Keyword list of deployments, where each deployment is a cluster of ErlangVMs to run an antikythera instance.
  # Each key is the name (atom) of a deployment and each value is the base domain of the deployment.
  # One can interact with a gear running in a deployment by accessing the subdomain of the base domain.
  # (To run blackbox tests against deployments, it's necessary to list all existing deployments here.)
  deployments: [
    dev:  "antikytheradev.example.com",
    prod: "antikythera.example.com"   ,
  ],

  # HTTP headers to be written to gear log. The headers must be specified in lower case.
  http_headers_to_log: [
    "accept-encoding", # To see whether client accepts gzip/deflate compression or not
  ],

  # URL of Content Delivery Network for static assets (such as CSS, JS, etc.).
  asset_cdn_endpoint: nil,

  # Whether to include detailed information about request and stacktrace in response body
  # returned by the default error handler for debugging purpose.
  # Note that gears using their own custom error handlers are not affected by this configuration item.
  return_detailed_info_on_error?: true,

  # Maximum limit of the timeout for gear actions in milliseconds.
  gear_action_max_timeout: 180_000,

  # Measure the time taken to install all gears at startup,
  # and if it exceeds this value, Antikythera write to the error log.
  gear_install_notify_threshold_in_seconds: nil,

  # Alert settings.
  alert: [
    email: [
      from: "antikythera@example.com",
    ],
  ],

  # Pluggable modules that implement `AntikytheraEal.*.Behaviour` behaviours.
  eal_impl_modules: [
    cluster_configuration: AntikytheraEal.ClusterConfiguration.StandAlone,
    log_storage:           AntikytheraEal.LogStorage.FileSystem          ,
    metrics_storage:       AntikytheraEal.MetricsStorage.Memory          ,
    alert_mailer:          AntikytheraEal.AlertMailer.MemoryInbox        ,
    asset_storage:         AntikytheraEal.AssetStorage.NoOp              ,
  ],

  # Applications which should start before starting antikythera.
  required_applications: [],

  # OTP applications whose mix configurations each gear can override in `gear_config.exs` at its project root.
  # The file is read only when the gear is the top-level mix project; that of a gear dependency is ignored.
  # Configuring any other application in the file is an error.
  # Defaults to `[]`, i.e. `gear_config.exs` is not read.
  gear_overridable_config_apps: [],
]

# Git hooks installed by `git_hooks` when it is compiled (i.e. on `mix deps.get && mix compile` in dev).
# Set only when antikythera is the toplevel mix project, since antikythera instances may `import_config` this file
# and the script does not exist in their (and their gears') repositories.
if Path.basename(Path.expand(Path.join([__DIR__, "..", ".."]))) != "deps" do
  # Install the hooks only into this repository's own hooks directory:
  # don't if this is not a git working tree (`git_hooks` would crash) or if `core.hooksPath` is set
  # (it may be a global hooks directory shared by all repositories).
  # Also don't replace a pre-push hook that is not installed by `git_hooks`
  # (`git_hooks` backs it up, but overwrites the backup with its own hook on the next installation),
  # nor such a hook's backup (e.g. made by `mix git_hooks.install`, which skips these checks).
  # `auto_install` is read only when the dev-only `git_hooks` is compiled; skip the checks in other envs.
  repo_dir = Path.join([__DIR__, ".."]) |> Path.expand()
  pre_push_hook_replaceable? = fn ->
    # Resolve the pre-push hook path in the same way as `git_hooks` (it differs from `.git/hooks/pre-push` in a worktree).
    # Don't merge stderr into the output, which must be only the path.
    case System.cmd("git", ["rev-parse", "--git-path", "hooks/pre-push"], cd: repo_dir) do
      {hook_path, 0} ->
        hook_path = Path.expand(String.trim(hook_path), repo_dir)
        Enum.all?([hook_path, hook_path <> ".pre_git_hooks_backup"], fn path ->
          case File.read(path) do
            {:ok, content}     -> String.contains?(content, "git_hooks.run")
            {:error, :enoent}  -> true
            {:error, _unknown} -> false
          end
        end)

      _error ->
        false
    end
  end
  # Don't install them in CI.
  # Nor with `MIX_DEPS_PATH` set: `git_hooks` installs them into the repository containing its dep directory.
  install_git_hooks? =
    Mix.env() == :dev and
      System.get_env("CI") in [nil, ""] and
      System.get_env("JENKINS_HOME") in [nil, ""] and
      System.get_env("MIX_DEPS_PATH") in [nil, ""] and
      File.exists?(Path.join(repo_dir, ".git")) and
      System.find_executable("git") != nil and
      match?({_, 1}, System.cmd("git", ["config", "core.hooksPath"], cd: repo_dir, stderr_to_stdout: true)) and
      pre_push_hook_replaceable?.()

  config :git_hooks, [
    auto_install: install_git_hooks?,
    # The installed hooks run `<mix_path> git_hooks.run <hook>`; `git_hooks` is available only in the dev env.
    mix_path: "MIX_ENV=dev mix",
    verbose: true,
    hooks: [
      pre_push: [
        tasks: [
          # Run in this mix process to read the refs being pushed from the stdin.
          {:mix_task, :run, ["--no-compile", "--no-deps-check", "--no-start", "script/git_hooks/gitleaks_pre_push.exs"]},
        ],
      ],
    ],
  ]
else
  # Don't let `git_hooks` install its default (empty) hooks into an instance's or a gear's repository
  # if it is their dependency (`auto_install` defaults to `true`).
  config :git_hooks, auto_install: false
end
