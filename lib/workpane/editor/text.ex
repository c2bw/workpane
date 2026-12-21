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
      case classify_eol(body) do
        :lf ->
          {:ok, %{text: body, eol: :lf, bom?: bom?}}

        :crlf ->
          {:ok, %{text: String.replace(body, "\r\n", "\n"), eol: :crlf, bom?: bom?}}

        :mixed ->
          Error.result(:unsupported, :mixed_line_endings)
      end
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

  defp classify_eol(body) do
    case :binary.matches(body, "\r") do
      [] ->
        :lf

      cr_matches ->
        cr_count = length(cr_matches)
        crlf_count = body |> :binary.matches("\r\n") |> length()
        lf_count = body |> :binary.matches("\n") |> length()
        if cr_count == crlf_count and lf_count == crlf_count, do: :crlf, else: :mixed
    end
  end
end
