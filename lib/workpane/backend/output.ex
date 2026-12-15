defmodule Workpane.Backend.Output do
  @moduledoc false
  alias Workpane.Backend.Result

  def new(limit) do
    stream = %{chunks: [], bytes: 0, truncated?: false}
    %{limit: limit, stdout: stream, stderr: stream}
  end

  def append(output, name, data) do
    stream = Map.fetch!(output, name)
    available = output.limit - stream.bytes
    size = min(byte_size(data), available)

    chunks =
      if size > 0,
        do: [:binary.copy(binary_part(data, 0, size)) | stream.chunks],
        else: stream.chunks

    Map.put(output, name, %{
      chunks: chunks,
      bytes: stream.bytes + size,
      truncated?: stream.truncated? or size < byte_size(data)
    })
  end

  def result(output, status, started) do
    {:ok,
     %Result{
       stdout: bytes(output.stdout),
       stderr: bytes(output.stderr),
       exit_status: status,
       duration_ms: System.monotonic_time(:millisecond) - started,
       stdout_truncated?: output.stdout.truncated?,
       stderr_truncated?: output.stderr.truncated?
     }}
  end

  defp bytes(stream), do: stream.chunks |> Enum.reverse() |> IO.iodata_to_binary()
end
