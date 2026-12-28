# Dependency Management

- Elixir ships with the official build tool [`mix`](https://hexdocs.pm/mix/Mix.html) and it manages dependencies for elixir projects.
  Open source libraries written in Elixir or Erlang are basically published at [hex.pm](https://hex.pm/).
  Usually elixir/mix project specifies its dependencies in `mix.exs` file.
- In antikythera, library dependencies are defined **in your antikythera instance**.
  Gear projects inherit dependencies of their antikythera instance, and have no means of specifying non-gear dependencies.
- This is the design decision made based on the following reasons:
    - Antikythera instances host multiple gears that are independent of each other.
    - If each gear could specify its own dependencies, those dependencies would conflict and disrupt execution of other gears.
    - In cases where multiple library candidates are found for a specific purpose,
      it is beneficial to choose one of them and share it by all gears in that you can reuse knowledge of that library.
- Therefore all libraries used by both an antikythera instance and gears are managed solely by the antikythera instance.
    - Conversely, it is the duty of antikythera instance administrators to carefully choose good libraries and manage their versions.
- In order to keep gears' dependencies in-sync with your antikythera instance,
  gear developers should periodically update their gears with `$ mix deps.update antikythera_instance_name`.
    - Update cycle should be determined by how often your antikythera instance is updated.
    - Note that unless some breaking changes are introduced to your antikythera instance by e.g. updating a library to an incompatible version,
      already compiled gears should continue to work.
    - This is an essential feature of antikythera that allows you to independently update antikythera instances and its gears!
      See [Deployment](https://hexdocs.pm/antikythera/deployment.html) for details.

## Libraries available from gears

- Available libraries must be defined in your antikythera instance's `mix.exs`, just as you do in normal mix projects.
- A gear project inherits its antikythera instance's dependencies, so all libraries listed in the antikythera instance are also available to its gears.
- If you have requests of libraries to include, consult your antikythera instance administrators.

### "Indirect" dependencies

- In antikythera instances, you can declare some dependencies as `:indirect` ones like so:

  ```elixir
  {:ranch, "1.4.0" , [indirect: true]},
  ```

- As the name suggests, you can use this special option to "lock" indirect dependencies defined in your dependencies.
    - Without this, versions of indirect dependencies become ambiguous in gear projects, potentially leading to unexpected behaviors.
    - Startup of indirect dependencies as runtime OTP applications are controlled by their "parent" dependencies.
      Neither antikythera instances nor their gears explicitly start them.

## Specifying other gears as dependencies

- Although gears cannot specify dependencies in general, they can declare dependency to other gears.
- For this purpose you can specify the names of gears that your gear depends on by `gear_deps/0` in gears' `mix.exs`.
    - For example, the following `gear_deps/0` declares dependency to `gear_a` and `gear_b`

      ```elixir
      defp gear_deps() do
        [
          {:gear_a, [git: "git@github.com:your-organization/gear_a.git"]},
          {:gear_b, "1.0.0", [organization: "your-organization"]}, # Private packages; see https://hex.pm/docs/private
        ]
      end
      ```

    - Note that `gear_deps/0` function can be module private.
- If you have any gear dependencies, you should also update them periodically,
  e.g. `$ mix deps.update antikythera_instance_name gear_a gear_b`.

## Tools

- Some development/test libraries are useful and recommended to include in your antikythera instance.
- Also check out [antikythera's `mix.exs`](https://github.com/access-company/antikythera/blob/master/mix.exs) as a reference.

### Static analysis using [dialyzer](https://www.erlang.org/doc/man/dialyzer.html)

- With [dialyxir](https://github.com/jeremyjh/dialyxir), you can run typecheck of your code by `$ mix dialyzer`.
    - `dialyxir` wraps the `dialyzer`, allowing it to conveniently run from mix projects.
- See [here](https://learnyousomeerlang.com/dialyzer) for details of success typing analysis.

### [ex_doc](https://github.com/elixir-lang/ex_doc) for documentations

- With `ex_doc`, you can generate nicely rendered HTML documents from your Elixir code.
- Elixir developers are always encouraged to add `@moduledoc`/`@doc`/`@typedoc` attributes to modules/functions/types to clearly express their intentions.
- You should consider hosting your generated HTMLs at somewhere visible to your organization.

### Test coverage reports

- Test coverage reports are also essential to monitor code quality.
    - Antikythera uses [`excoveralls`](https://github.com/parroty/excoveralls) as its coverage tool.
      See the documentation of the tool for configuration options using `coveralls.json` file.

### Overriding tool configurations per gear

- Gears have no `config/config.exs`; they use the mix configurations of the antikythera instance.
- An antikythera instance can let each gear override the configurations of some OTP applications
  (typically tools such as [`git_hooks`](https://hex.pm/packages/git_hooks)) by listing them in
  `:gear_overridable_config_apps` of `:antikythera` in its `config.exs`.
- Then a gear can put `gear_config.exs` (a normal mix config file) at its project root:

    ```elixir
    import Config

    config :git_hooks,
      auto_install: true,
      hooks: [
        pre_push: [tasks: [{:mix_task, :credo, ["--strict"]}]]
      ]
    ```

    - Configuring an application not listed in `:gear_overridable_config_apps` is an error.
    - The configurations are deep-merged into the instance's ones as in normal mix config files.
      Note that a list of 2-tuples with atom keys (e.g. `tasks: [{:file, "..."}]` of `git_hooks`) is a keyword list,
      and if the instance's value is also a keyword list, the two are merged instead of the gear's replacing it:
      the instance's entries whose keys also appear in the gear's list are dropped, and the others are kept.
      In particular, an empty list (`[]`) does not clear the instance's keyword list.
      Any other value (e.g. `tasks` in the example above, which contains a 3-tuple) replaces the instance's one;
      include the instance's entries in it to keep them (e.g. the instance's pre-push tasks).
    - Setting `auto_install: true` of `git_hooks` makes it install the hooks when it is compiled,
      overwriting the existing hooks (it keeps only one backup of each) and writing into the directory of `core.hooksPath` if set.
      The instance's own installation checks (if any) don't apply to it.
    - Only the `gear_config.exs` of the top-level gear project is read; those of gear dependencies are ignored.
    - `config_env/0` returns the Mix env in which the gear's `mix.exs` is loaded, i.e. `MIX_ENV` (`:dev` by default).
      It does not reflect the preferred env of the task (e.g. `:test` for `$ mix test` without `MIX_ENV`).
    - It assumes that dependencies are fetched into `deps/` at the project root (i.e. `MIX_DEPS_PATH` is not set).
    - Mix does not track `gear_config.exs`; recompile the affected dependency after changing it
      (e.g. `$ mix deps.compile git_hooks --force`).
      For `git_hooks`, `$ mix git_hooks.install` suffices if only `:hooks` is changed,
      but it does not apply compile-time configurations such as `:auto_install`.
