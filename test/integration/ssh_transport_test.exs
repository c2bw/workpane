defmodule Workpane.SSHTransportTest do
  use ExUnit.Case, async: false
  require Record

  alias Workpane.Backend.{Error, Slots, SSH}
  alias Workpane.Backend.SSH.{Files, HostKey, Target, Trust}

  Record.defrecordp(:file_info, Record.extract(:file_info, from_lib: "kernel/include/file.hrl"))

  @moduletag :ssh_integration
  @root "/home/workpane/repo with 'quotes' & more"
  @name "-notes ; [é] 'draft' &.bin"
  @bytes <<?a, 0, ?b, 255, 13, 10>>

  setup_all do
    Ecto.Adapters.SQL.Sandbox.checkout(Workpane.Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Workpane.Repo, {:shared, self()})

    target = %Target{
      host: "127.0.0.1",
      port: System.fetch_env!("WORKPANE_TEST_SSH_PORT") |> String.to_integer(),
      user: "workpane",
      identity: {:directory, System.fetch_env!("WORKPANE_TEST_SSH_KEY_DIR")}
    }

    assert {:error, %Error{code: :untrusted_host, detail: candidate}} =
             retry(
               fn -> SSH.connect(target) end,
               &match?({:error, %Error{code: :untrusted_host}}, &1)
             )

    [_, fingerprint | _] =
      docker(["exec", container(), "ssh-keygen", "-lf", "/var/lib/workpane-test/host.pub"])
      |> String.split()

    assert %HostKey{host: "127.0.0.1", algorithm: "ssh-ed25519", fingerprint: ^fingerprint} =
             candidate

    assert target.port == candidate.port

    assert {:error, %Error{code: :invalid_input}} =
             Trust.approve(candidate, "incorrect fingerprint", nil)

    assert nil == Trust.approved(target.host, target.port)
    assert {:ok, ^candidate} = Trust.approve(candidate, fingerprint, nil)
    assert {:error, %Error{code: :conflict}} = Trust.approve(candidate, fingerprint, nil)
    {:ok, target: %{target | trusted_key: Trust.approved(target.host, target.port)}}
  end

  test "pinned key connects with a mounted private key and an explicit authentication agent", %{
    target: target
  } do
    assert {:ok, connection} = SSH.connect(target)
    assert :ok = SSH.close(connection)

    target = %{target | identity: {:agent, System.fetch_env!("WORKPANE_TEST_SSH_AGENT")}}
    assert {:ok, connection} = SSH.connect(target)
    assert :ok = SSH.close(connection)
  end

  @tag :tmp_dir
  test "verified endpoint still rejects an unauthorized identity", %{target: target, tmp_dir: dir} do
    assert {:error, %Error{code: :authentication_failed}} =
             SSH.connect(%{target | identity: {:directory, dir}})
  end

  test "verified session multiplexes bounded exec and binary-safe SFTP and replaces in the same directory",
       %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    original = @root <> "/" <> @name

    parent = self()

    sftp =
      Task.async(fn ->
        SSH.with_sftp(host, [], fn channel, deadline, _ ->
          send(parent, {:sftp_open, self()})

          receive do
            :read -> :ok
          after
            1_000 -> flunk("SFTP test coordination timed out")
          end

          path = String.to_charlist(original)

          assert {:ok, file_info(type: :regular, size: 6)} =
                   :ssh_sftp.read_file_info(channel, path, Slots.remaining(deadline))

          assert {:ok, entries} =
                   :ssh_sftp.list_dir(
                     channel,
                     String.to_charlist(@root),
                     Slots.remaining(deadline)
                   )

          assert String.to_charlist(@name) in entries
          assert {:ok, @bytes} = :ssh_sftp.read_file(channel, path, Slots.remaining(deadline))
          {:ok, :verified}
        end)
      end)

    assert_receive {:sftp_open, sftp_worker}, 3_000

    assert {:ok, status} =
             SSH.run(host, @root, :git, ["status", "--porcelain=v2", "-z", "--", @name])

    assert status.exit_status == 0
    assert status.stdout == "? " <> @name <> <<0>>
    assert status.stderr == ""
    send(sftp_worker, :read)
    assert {:ok, :verified} = Task.await(sftp)
    assert {:ok, listing} = Workpane.Files.list_dir(host, @root)
    assert %{name: @name, type: :regular} in listing.entries
    refute Enum.any?(listing.entries, &(&1.name == ".git"))
    assert {:ok, @bytes} = Files.read_file(host, original, output_limit: 6)
    assert {:error, %Error{code: :too_large}} = Files.read_file(host, original, output_limit: 5)

    assert {:ok, flood} = SSH.run(host, @root, :git, ["workpane-output"], output_limit: 65_536)
    assert flood.exit_status == 23
    assert flood.stdout == :binary.copy(<<0>>, 65_536)
    assert flood.stdout_truncated?
    assert flood.stderr == "boundary"
    refute flood.stderr_truncated?

    assert {:ok, %{stdout: root, exit_status: 0}} = SSH.run(host, "/", :realpath, [@root])
    assert root == @root <> <<0>>

    assert {:ok, %{stdout: name, exit_status: 0}} =
             SSH.run(host, @root, :temporary_file, [], mutation: true)

    name = String.trim_trailing(name, "\n")
    assert name =~ ~r/\A\.\/\.workpane\.[A-Za-z0-9]{12}\z/
    temp = @root <> "/" <> name
    new_bytes = <<255, 0, 10, 128, 32, 255>>
    on_exit(fn -> SSH.run(host, @root, :remove_temp, [name], mutation: true) end)

    assert {:ok, :written} =
             SSH.with_sftp(host, [mutation: true], fn channel, deadline, _ ->
               path = String.to_charlist(temp)
               dest = String.to_charlist(original)
               wait = fn -> Slots.remaining(deadline) end

               assert {:ok, file_info(type: :regular, size: 0, mode: mode)} =
                        :ssh_sftp.read_file_info(channel, path, wait.())

               assert Bitwise.band(mode, 0o777) == 0o600
               assert :ok = :ssh_sftp.write_file(channel, path, new_bytes, wait.())

               assert :ok =
                        :ssh_sftp.write_file_info(channel, path, file_info(mode: 0o750), wait.())

               assert {:ok, @bytes} = :ssh_sftp.read_file(channel, dest, wait.())
               assert :ok = :ssh_sftp.rename(channel, path, dest, wait.())
               {:ok, :written}
             end)

    assert {:ok, :verified} =
             SSH.with_sftp(host, [], fn channel, deadline, _ ->
               wait = fn -> Slots.remaining(deadline) end

               assert {:ok, ^new_bytes} =
                        :ssh_sftp.read_file(channel, String.to_charlist(original), wait.())

               assert {:ok, file_info(mode: mode)} =
                        :ssh_sftp.read_file_info(channel, String.to_charlist(original), wait.())

               assert Bitwise.band(mode, 0o777) == 0o750

               assert {:error, :no_such_file} =
                        :ssh_sftp.read_file_info(channel, String.to_charlist(temp), wait.())

               {:ok, :verified}
             end)
  end

  test "timeout cleans up channels, interruption leaves an ambiguous result, and restart requires the pinned key",
       %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)

    for _ <- 1..11 do
      assert {:error, %Error{code: :timeout}} =
               SSH.run(host, @root, :git, ["workpane-wait"], timeout: 125)
    end

    assert {:ok, %{exit_status: 0}} =
             SSH.run(host, @root, :git, ["status", "--porcelain=v2", "-z"])

    docker(["exec", container(), "rm", "-f", "/tmp/workpane-wait"])

    task =
      Task.async(fn ->
        SSH.run(host, @root, :git, ["workpane-wait"], mutation: true)
      end)

    assert :started =
             retry(
               fn ->
                 case System.cmd("docker", [
                        "exec",
                        container(),
                        "test",
                        "-f",
                        "/tmp/workpane-wait"
                      ]) do
                   {_, 0} -> :started
                   _ -> :waiting
                 end
               end,
               &(&1 == :started)
             )

    docker(["kill", container()])
    assert {:error, %Error{code: :outcome_unknown}} = Task.await(task)
    assert {:error, %Error{code: :disconnected}} = SSH.run(host, @root, :git, ["status", "-z"])
    docker(["start", container()])

    assert {:ok, new_host} = retry(fn -> SSH.connect(target) end, &match?({:ok, _}, &1))
    assert {:ok, %{exit_status: 0}} = SSH.run(new_host, @root, :git, ["status", "-z"])
    assert :ok = SSH.close(new_host)
  end

  test "guarded SSH replacement detects changed bytes and preserves mode", %{target: target} do
    alias Workpane.Editor.Write

    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    path = "editor.txt"
    absolute = @root <> "/" <> path
    assert {:ok, info} = Write.identity(host, absolute)
    identity = Write.identity_hash(info)
    assert {:ok, "editor fixture\r\n"} = Workpane.Files.read_file(host, @root, path)

    assert {:error, %Error{code: :conflict}} =
             Write.replace(host, @root, path, :crypto.hash(:sha256, "older"), identity, "draft")

    assert {:ok, _} =
             Write.replace(
               host,
               @root,
               path,
               :crypto.hash(:sha256, "editor fixture\r\n"),
               identity,
               "saved\r\n"
             )

    assert {:ok, "saved\r\n"} = Workpane.Files.read_file(host, @root, path)
    assert {:ok, after_save} = Write.identity(host, absolute)
    assert Bitwise.band(after_save.mode, 0o777) == 0o750
  end

  test "SSH Git mutations use a real bare upstream on the owning host", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)

    Workpane.GitWorkflow.exercise(
      host,
      @root,
      "/home/workpane/upstream.git",
      "/home/workpane/peer"
    )
  end

  test "workspace scope rejects SSH symlinks to neighboring roots and direct Git metadata", %{
    target: target
  } do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    path = @root <> "/outside fixture"

    docker([
      "exec",
      "-u",
      "workpane",
      container(),
      "ln",
      "-s",
      "/home/workpane/plain folder",
      path
    ])

    on_exit(fn -> docker(["exec", "-u", "workpane", container(), "unlink", path]) end)

    assert {:error, %Error{code: :outside_root}} =
             Workpane.Files.list_dir(host, @root, "outside fixture")

    assert {:error, %Error{code: :outside_root}} =
             Workpane.Files.read_file(host, @root, ".git/config")

    assert {:ok, listing} = Workpane.Files.list_dir(host, @root)
    assert %{name: "outside fixture", type: :symlink} in listing.entries
  end

  test "file operations share one SFTP channel", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    path = @root <> "/editor.txt"

    assert {:ok, _} = Files.read_file(host, path)
    assert [channel] = channels(host)

    1..3
    |> Enum.map(fn _ -> Task.async(fn -> Files.read_file(host, path) end) end)
    |> Task.await_many()
    |> Enum.each(&assert({:ok, _} = &1))

    assert {:ok, %{type: :regular}} = Files.stat(host, path)
    assert [^channel] = channels(host)

    assert :ok = SSH.close(host)
    assert {:error, %SShip.Error{reason: :closed}} = SShip.stat(host.sftp, path)
  end

  test "large directories are truncated", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    large = "/home/workpane/large-directory"
    on_exit(fn -> docker(["exec", container(), "rm", "-rf", large]) end)
    script = "mkdir #{large} && cd #{large} && seq 10001 | xargs touch"
    docker(["exec", "-u", "workpane", container(), "sh", "-c", script])

    assert {:ok, listing} = Workpane.Files.list_dir(host, large)
    assert length(listing.entries) == 1_000
    assert listing.truncated?
  end

  test "reads refuse symlinks, directories and files over 2 MiB", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    link = "/home/workpane/read-link"
    large = "/home/workpane/read-large"
    on_exit(fn -> docker(["exec", container(), "rm", "-f", link, large]) end)
    docker(["exec", "-u", "workpane", container(), "ln", "-s", @root <> "/editor.txt", link])

    size = 2 * 1024 * 1024
    truncate = &docker(["exec", "-u", "workpane", container(), "truncate", "-s", "#{&1}", large])
    truncate.(size)
    assert {:ok, bytes} = Files.read_file(host, large)
    assert bytes == :binary.copy(<<0>>, size)
    truncate.(size + 1)
    assert {:error, %Error{code: :too_large}} = Files.read_file(host, large)

    assert {:error, %Error{code: :unsupported}} = Files.read_file(host, link)
    assert {:error, %Error{code: :unsupported}} = Files.read_file(host, @root)
    assert {:error, %Error{code: :not_found}} = Files.read_file(host, link <> "-missing")
  end

  test "a temporary write that loses its reply has an unknown outcome", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    path = "/home/workpane/unanswered"
    on_exit(fn -> docker(["exec", container(), "rm", "-f", path]) end)
    # Opens the channel first, so that the write itself is what goes unanswered.
    assert {:ok, %{type: :directory}} = Files.stat(host, @root)

    docker(["pause", container()])

    try do
      write = Task.async(fn -> Files.write_temp(host, path, "draft", 0o600) end)
      Process.sleep(300)
      :ssh.close(host.connection)
      assert {:error, %Error{code: :outcome_unknown}} = Task.await(write)
    after
      docker(["unpause", container()])
    end

    assert {:error, %Error{code: :disconnected}} = Files.stat(host, @root)
  end

  test "a single SSH endpoint has four operation slots", %{target: target} do
    assert {:ok, host} = SSH.connect(target)
    on_exit(fn -> SSH.close(host) end)
    parent = self()

    tasks =
      for _ <- 1..4 do
        Task.async(fn ->
          SSH.with_sftp(host, [], fn _channel, _deadline, _limit ->
            send(parent, {:open, self()})

            receive do
              :finish -> {:ok, :finished}
            after
              3_000 -> flunk("Expected the test to release this SFTP channel")
            end
          end)
        end)
      end

    workers =
      for _ <- 1..4 do
        assert_receive {:open, worker}, 3_000
        worker
      end

    assert {:error, %Error{code: :busy}} = SSH.run(host, @root, :git, ["status", "-z"])
    Enum.each(workers, &send(&1, :finish))
    Enum.each(tasks, fn task -> assert {:ok, :finished} = Task.await(task) end)
    assert {:ok, %{exit_status: 0}} = SSH.run(host, @root, :git, ["status", "-z"])
  end

  test "a real host key change blocks access until exact explicit approval", %{target: target} do
    original = "/var/lib/workpane-test/host"
    backup = original <> ".backup"

    on_exit(fn ->
      docker(["exec", container(), "mv", backup, original])
      docker(["exec", container(), "rm", "-f", original <> ".pub"])
      docker(["restart", container()])
      assert {:ok, restored} = retry(fn -> SSH.connect(target) end, &match?({:ok, _}, &1))
      SSH.close(restored)
    end)

    docker(["exec", container(), "mv", original, backup])
    docker(["exec", container(), "rm", "-f", original <> ".pub"])
    docker(["exec", container(), "ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", original])
    docker(["restart", container()])

    assert {:error, %Error{code: :host_key_changed, detail: actual}} =
             retry(
               fn -> SSH.connect(target) end,
               &match?({:error, %Error{code: :host_key_changed}}, &1)
             )

    refute actual.blob == target.trusted_key.blob
    assert {:error, %Error{code: :host_key_changed}} = SSH.connect(target)
    assert {:ok, host} = SSH.connect(%{target | trusted_key: actual})
    assert :ok = SSH.close(host)
  end

  defp channels(host) do
    for channel <- :ssh.connection_info(host.connection, [:channels])[:channels],
        do: channel[:local_id]
  end

  defp container, do: System.fetch_env!("WORKPANE_TEST_SSH_CONTAINER")

  defp docker(argv) do
    {output, status} = System.cmd("docker", argv, stderr_to_stdout: true)
    assert status == 0, output
    output
  end

  defp retry(fun, ready?, remaining \\ 30) do
    result = fun.()

    if ready?.(result) or remaining == 0 do
      result
    else
      Process.sleep(100)
      retry(fun, ready?, remaining - 1)
    end
  end
end
