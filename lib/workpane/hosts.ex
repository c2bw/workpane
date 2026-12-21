defmodule Workpane.Hosts do
  @moduledoc "Persists host profiles and resolves explicitly configured credentials."
  import Ecto.Query

  alias Workpane.{HostConnection, HostPoller, Repo}
  alias Workpane.Backend.{Error, PathScope}
  alias Workpane.Backend.SSH.{Target, Trust}
  alias Workpane.Hosts.Host
  alias Workpane.Workspaces.Workspace

  def list, do: Repo.all(from h in Host, order_by: [asc: h.label, asc: h.id])
  def get(id), do: Repo.get(Host, id)

  def create(attrs) do
    with {:ok, host} <- %Host{} |> Host.changeset(attrs) |> Repo.insert() do
      HostConnection.ensure_started(host)
      {:ok, host}
    end
  end

  def update(%Host{} = host, attrs) do
    with {:ok, updated} <- host |> Host.changeset(attrs) |> Repo.update() do
      HostConnection.reload(updated)
      {:ok, updated}
    end
  end

  def delete(%Host{} = host) do
    result =
      Repo.transact(fn ->
        if Repo.exists?(from w in Workspace, where: w.host_id == ^host.id) do
          Error.result(:conflict)
        else
          Repo.delete(host)
        end
      end)

    with {:ok, deleted} <- result do
      HostPoller.stop(host.id)
      HostConnection.stop(host.id)
      {:ok, deleted}
    end
  end

  def change(%Host{} = host, attrs \\ %{}), do: Host.changeset(host, attrs)

  def local_roots, do: Application.get_env(:workpane, :local_roots, [])

  def connect(%Host{type: :local, roots: requested}) do
    with {:ok, allowed} <- canonical_roots(:local, local_roots()),
         {:ok, roots} <- canonical_roots(:local, requested),
         true <-
           allowed != [] and
             Enum.all?(roots, fn root -> Enum.any?(allowed, &PathScope.within?(root, &1)) end),
         {:ok, capabilities} <- capabilities(:local) do
      {:ok, :local, roots, capabilities}
    else
      false -> Error.result(:outside_root)
      {:error, _} = error -> error
    end
  end

  def connect(%Host{type: :ssh} = host) do
    alias Workpane.Backend.SSH

    with {:ok, identity} <- identity(host) do
      target = %Target{
        host: host.hostname,
        port: host.port,
        user: host.username,
        identity: identity,
        trusted_key: Trust.approved(host.hostname, host.port)
      }

      case SSH.connect(target) do
        {:ok, connection} ->
          case verify_ssh(connection, host.roots) do
            {:ok, _, _, _} = ready ->
              ready

            {:error, _} = error ->
              SSH.close(connection)
              error
          end

        {:error, %Error{code: code, detail: candidate}}
        when code in [:untrusted_host, :host_key_changed] ->
          Error.result(code, %{candidate: candidate, previous: target.trusted_key})

        {:error, _} = error ->
          error
      end
    end
  end

  defp verify_ssh(connection, roots) do
    with {:ok, roots} <- canonical_roots(connection, roots),
         {:ok, capabilities} <- capabilities(connection) do
      {:ok, connection, roots, capabilities}
    end
  end

  defp canonical_roots(connection, roots) do
    result =
      Enum.reduce_while(roots, {:ok, []}, fn root, {:ok, resolved} ->
        with {:ok, absolute} <- PathScope.canonical(connection, root),
             {:ok, %{type: :directory}} <- Workpane.Files.stat_absolute(connection, absolute) do
          {:cont, {:ok, [absolute | resolved]}}
        else
          {:ok, _} -> {:halt, Error.result(:invalid_input)}
          {:error, _} = error -> {:halt, error}
        end
      end)

    case result do
      {:ok, values} -> {:ok, values |> Enum.reverse() |> Enum.uniq()}
      error -> error
    end
  end

  defp capabilities(connection) do
    with {:ok, %{exit_status: 0, stdout: paths}} <-
           PathScope.run(connection, "/", :probe, [], output_limit: 4_096, timeout: 3_000) do
      tools = paths |> String.split("\n", trim: true) |> Enum.map(&Path.basename/1)

      git =
        case PathScope.run(connection, "/", :git, ["--version"],
               output_limit: 512,
               timeout: 3_000
             ) do
          {:ok, %{exit_status: 0, stdout: version}} when is_binary(version) ->
            if String.valid?(version), do: String.trim(version), else: nil

          _ ->
            nil
        end

      {:ok, %{git: git, search?: "rg" in tools, inotify?: "inotifywait" in tools}}
    else
      {:ok, _} -> Error.result(:unsupported)
      {:error, _} = error -> error
    end
  end

  defp identity(%Host{auth_mode: :directory, credential_ref: reference}) do
    base = Application.get_env(:workpane, :ssh_credential_dir, "/ssh")

    with {:ok, root} <- PathScope.canonical(:local, base),
         {:ok, directory} <- Workpane.Files.directory(:local, root, reference),
         {:ok, %{type: :regular}} <- File.lstat(Path.join(directory, "id_ed25519")) do
      {:ok, {:directory, directory}}
    else
      _ -> Error.result(:permission_denied)
    end
  end

  defp identity(%Host{auth_mode: :agent}) do
    case Application.get_env(:workpane, :ssh_agent_socket) do
      nil -> Error.result(:unsupported)
      socket -> {:ok, {:agent, socket}}
    end
  end
end
