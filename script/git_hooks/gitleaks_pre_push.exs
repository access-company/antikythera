# Run as a `pre_push` task of `git_hooks` (see `config/config.exs`) by `mix run` in the hook's mix process,
# whose stdin is that of the git hook, i.e. the refs being pushed ("<local ref> <local sha> <remote ref> <remote sha>" per line).
# (`git_hooks` doesn't pass the stdin to `{:file, _}` tasks.)
# Scans only the commits of the pushed refs that are not on any remote with `gitleaks.sh`.

pushed_shas =
  IO.stream(:stdio, :line)
  |> Enum.flat_map(fn line ->
    case String.split(line) do
      # Skip deleted refs, whose local sha is all zeros. Accept only hex shas, since they are passed to `--log-opts`.
      [_local_ref, local_sha, _remote_ref, _remote_sha] ->
        if local_sha =~ ~r/\A[0-9a-f]*[1-9a-f][0-9a-f]*\z/, do: [local_sha], else: []

      _ ->
        []
    end
  end)

case pushed_shas do
  [] ->
    :ok

  _ ->
    script = Path.join(__DIR__, "gitleaks.sh")

    case System.cmd("sh", [script | pushed_shas], into: IO.stream(:stdio, :line)) do
      {_, 0}      -> :ok
      {_, status} -> exit({:shutdown, status})
    end
end
