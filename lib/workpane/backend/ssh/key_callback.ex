defmodule Workpane.Backend.SSH.KeyCallback do
  @moduledoc false
  @behaviour :ssh_client_key_api
  alias Workpane.Backend.SSH.HostKey

  @impl true
  def is_host_key(key, _peer, port, _negotiation_algorithm, opts) do
    %{target: target, owner: owner, ref: ref} = settings(opts)
    candidate = HostKey.presented(target.host, port, key)

    cond do
      port != target.port ->
        {:error, :unexpected_endpoint}

      HostKey.matches?(target.trusted_key, candidate) ->
        true

      true ->
        send(owner, {ref, candidate})
        {:error, :unapproved_host_key}
    end
  end

  @impl true
  def user_key(algorithm, opts) do
    case settings(opts).target.identity do
      {:directory, _} -> :ssh_file.user_key(algorithm, opts)
      {:agent, path} -> :ssh_agent.user_key(algorithm, agent_opts(opts, path))
    end
  end

  @impl true
  def sign(blob, data, opts) do
    {:agent, path} = settings(opts).target.identity
    :ssh_agent.sign(blob, data, agent_opts(opts, path))
  end

  @impl true
  def add_host_key(_, _, _, _), do: {:error, :explicit_approval_required}

  defp settings(opts), do: opts |> Keyword.fetch!(:key_cb_private) |> Keyword.fetch!(:workpane)

  defp agent_opts(opts, path) do
    private = Keyword.fetch!(opts, :key_cb_private)

    Keyword.put(
      opts,
      :key_cb_private,
      Keyword.put(private, :socket_path, String.to_charlist(path))
    )
  end
end
