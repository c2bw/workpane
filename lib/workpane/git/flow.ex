defmodule Workpane.Git.Flow do
  @moduledoc false

  alias Workpane.Backend.Error
  alias Workpane.Git

  @topics ~w(feature release hotfix)
  @config_keys "^gitflow\\.(branch\\.|prefix\\.|initialized$)"

  def status(host, path) do
    with {:ok, edition} when edition in [:avh, :next] <- edition(host, path),
         {:ok, config} <- config(host, path) do
      case topics(edition, config) do
        nil -> {:ok, :unconfigured}
        topics -> {:ok, {:ready, edition, topics}}
      end
    end
  end

  def arguments(host, path, action, topic, name, options) when action in ~w(start finish) do
    case status(host, path) do
      {:ok, {:ready, edition, topics}} ->
        with {:ok, prefix} <- Map.fetch(topics, topic),
             :ok <- check_target(host, path, action, prefix <> name),
             {:ok, flags} <- tag_flags(host, path, action, topic, name, options.tag) do
          {:ok, command(edition, action, topic, name, flags, options.retention)}
        else
          :error -> Error.result(:invalid_input, "This Git Flow topic is not configured.")
          {:error, _} = error -> error
        end

      {:ok, :missing} ->
        Error.result(:git_failed, "git flow is not installed on this host.")

      {:ok, :unsupported} ->
        Error.result(:git_failed, "This host's Git Flow edition is unsupported.")

      {:ok, :unconfigured} ->
        Error.result(:git_failed, "Run git flow init in this repository first.")

      {:error, _} = error ->
        error
    end
  end

  defp edition(host, path) do
    with {:ok, result} <- Git.command(host, path, ["--list-cmds=others"], output_limit: 32_768) do
      case result do
        %{exit_status: 0, stdout: output, stdout_truncated?: false} ->
          # Only probe an external command. A repository alias named flow isn't Git Flow.
          if "flow" in :binary.split(output, "\n", [:global]),
            do: version(host, path),
            else: {:ok, :missing}

        _ ->
          Error.result(:git_failed)
      end
    end
  end

  defp version(host, path) do
    case Git.command(host, path, ["flow", "version"], output_limit: 2_048) do
      {:ok, %{exit_status: 0, stdout: version, stdout_truncated?: false}} ->
        cond do
          :binary.match(version, "AVH Edition") != :nomatch -> {:ok, :avh}
          :binary.match(version, "git-flow-next") != :nomatch -> {:ok, :next}
          true -> {:ok, :unsupported}
        end

      {:ok, %{stderr: "git: 'flow' is not a git command." <> _}} ->
        {:ok, :missing}

      {:ok, _} ->
        Error.result(:git_failed)

      {:error, _} = error ->
        error
    end
  end

  defp config(host, path) do
    case Git.command(host, path, ["config", "--null", "--get-regexp", @config_keys],
           output_limit: 32_768
         ) do
      {:ok, %{exit_status: 0, stdout: output, stdout_truncated?: false}} ->
        {:ok,
         output
         |> :binary.split(<<0>>, [:global, :trim_all])
         |> Map.new(fn entry ->
           case :binary.split(entry, "\n") do
             [key, value] -> {key, value}
             [key] -> {key, "true"}
           end
         end)}

      {:ok, %{exit_status: 1, stdout: "", stderr: ""}} ->
        {:ok, %{}}

      {:ok, _} ->
        Error.result(:git_failed)

      {:error, _} = error ->
        error
    end
  end

  defp topics(:next, %{"gitflow.initialized" => "true"} = config) do
    for topic <- @topics,
        Map.get(config, "gitflow.branch.#{topic}.type") == "topic",
        into: %{} do
      {topic, Map.get(config, "gitflow.branch.#{topic}.prefix", topic <> "/")}
    end
  end

  defp topics(
         _,
         %{
           "gitflow.branch.master" => production,
           "gitflow.branch.develop" => development,
           "gitflow.prefix.versiontag" => _
         } = config
       )
       when production != "" and development != "" and production != development do
    for topic <- @topics, Map.has_key?(config, "gitflow.prefix.#{topic}"), into: %{} do
      {topic, Map.fetch!(config, "gitflow.prefix.#{topic}")}
    end
  end

  defp topics(_, _), do: nil

  defp check_target(_, _, "start", _), do: :ok

  defp check_target(host, path, "finish", branch) do
    case Git.command(host, path, [
           "show-ref",
           "--verify",
           "--quiet",
           "--",
           "refs/heads/" <> branch
         ]) do
      {:ok, %{exit_status: 0}} -> :ok
      {:ok, _} -> Error.result(:invalid_input, "The exact local topic branch was not found.")
      {:error, _} = error -> error
    end
  end

  defp command(:avh, action, topic, name, flags, retention) do
    settings =
      if action == "finish",
        do: ~w(fetch push pushproduction pushdevelop pushtag keep keeplocal force-delete),
        else: ["fetch"]

    overrides = Enum.flat_map(settings, &["-c", "gitflow.#{topic}.#{action}.#{&1}=false"])

    overrides ++
      ["flow", topic, action] ++ retention_flags(:avh, action, retention) ++ flags ++ [name]
  end

  defp command(:next, action, topic, name, flags, retention) do
    remote_flags =
      if action == "finish", do: ~w(--no-fetch --no-push --no-pushtag), else: ["--no-fetch"]

    ["flow", topic, action] ++
      remote_flags ++ retention_flags(:next, action, retention) ++ flags ++ [name]
  end

  defp retention_flags(_, "start", _), do: []
  defp retention_flags(_, "finish", "keep"), do: ~w(--keep --keepremote --keeplocal)
  defp retention_flags(:avh, "finish", "remove"), do: ["--keepremote"]

  defp retention_flags(:next, "finish", "remove"),
    do: ~w(--no-keep --keepremote --no-keeplocal --no-force-delete)

  defp tag_flags(_, _, "finish", topic, _, "skip") when topic in ~w(release hotfix),
    do: {:ok, ["--notag"]}

  defp tag_flags(host, path, "finish", topic, name, _) when topic in ~w(release hotfix) do
    pattern = "^gitflow\\.#{topic}\\.finish\\.(message|messagefile)$"

    case Git.command(host, path, ["config", "--get-regexp", pattern, "."], output_limit: 2_048) do
      {:ok, %{exit_status: 0}} ->
        {:ok, []}

      {:ok, %{exit_status: 1, stderr: ""}} ->
        {:ok, ["-m", "#{String.capitalize(topic)} #{name}"]}

      {:ok, _} ->
        Error.result(:git_failed, "Git Flow tag settings could not be read.")

      {:error, _} = error ->
        error
    end
  end

  defp tag_flags(_, _, _, _, _, _), do: {:ok, []}
end
