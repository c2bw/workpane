defmodule Workpane.Editor.Text do
  @moduledoc false

  alias Workpane.Backend.Error

  @bom <<239, 187, 191>>
  @limit 2 * 1024 * 1024

  def decode(bytes) when is_binary(bytes) do
    {bom?, body} =
      case bytes do
        <<@bom, rest::binary>> -> {true, rest}
        _ -> {false, bytes}
      end

    if String.valid?(body) and :binary.match(body, <<0>>) == :nomatch do
      stripped = :binary.replace(body, "\r\n", "", [:global])
      crlf? = byte_size(stripped) != byte_size(body)

      if String.contains?(stripped, "\r") or (crlf? and String.contains?(stripped, "\n")),
        do: Error.result(:unsupported, :mixed_line_endings),
        else:
          {:ok,
           %{
             text: String.replace(body, "\r\n", "\n"),
             eol: if(crlf?, do: :crlf, else: :lf),
             bom?: bom?
           }}
    else
      Error.result(:unsupported, :binary)
    end
  end

  def encode(text, %{eol: eol, bom?: bom?}) when is_binary(text) and byte_size(text) <= @limit do
    if String.valid?(text) and :binary.match(text, [<<0>>, "\r"]) == :nomatch do
      bytes = if eol == :crlf, do: String.replace(text, "\n", "\r\n"), else: text
      bytes = if bom?, do: @bom <> bytes, else: bytes
      if byte_size(bytes) <= @limit, do: {:ok, bytes}, else: Error.result(:too_large)
    else
      Error.result(:unsupported)
    end
  end

  def encode(_, _), do: Error.result(:too_large)
end
