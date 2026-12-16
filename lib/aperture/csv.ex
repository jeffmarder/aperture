defmodule Aperture.CSV do
  @moduledoc """
  Writes CSV for a person to open. What a run reports was read from a site by an agent, so it is
  not trusted: a cell that a spreadsheet would take for a formula is written as text.
  """

  @doc "Rows (lists of values) as CSV text, with CRLF line ends."
  def encode(rows),
    do: Enum.map_join(rows, &(Enum.map_join(&1, ",", fn v -> cell(v) end) <> "\r\n"))

  @doc "One cell: nil is empty; a leading =, +, -, @, tab or return gets a ' before it; quoted where needed."
  def cell(nil), do: ""

  def cell(value) do
    text = value |> to_string() |> plain()

    if String.contains?(text, [",", "\"", "\n", "\r"]),
      do: "\"" <> String.replace(text, "\"", "\"\"") <> "\"",
      else: text
  end

  defp plain(<<c, _::binary>> = text) when c in [?=, ?+, ?-, ?@, ?\t, ?\r], do: "'" <> text
  defp plain(text), do: text
end
