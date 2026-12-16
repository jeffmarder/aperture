defmodule Aperture.CSV do
  @moduledoc """
  Writes CSV for a person to open. What a run reports was read from a site by an agent, so it is
  not trusted: a cell that a spreadsheet would take for a formula is written as text.
  """

  @doc "Rows (lists of values) as CSV text, with CRLF line ends."
  def encode(rows),
    do: Enum.map_join(rows, &(Enum.map_join(&1, ",", fn v -> cell(v) end) <> "\r\n"))

  @doc """
  Reads CSV text into rows of cells. Cells may be quoted, with "" for a quote, and may then hold
  commas and line ends. A byte-order mark at the start and lines with nothing on them are left
  out. {:ok, rows} or {:error, reason}.
  """
  def decode(text) when is_binary(text) do
    text = String.replace_prefix(text, <<0xEF, 0xBB, 0xBF>>, "")

    if String.valid?(text),
      do: rows(text, [], [], []),
      else: {:error, "The file is not text in UTF-8."}
  end

  # rows(rest, cell so far (reversed iodata), cells of this row (reversed), rows (reversed))
  defp rows("", [], [], rows), do: {:ok, Enum.reverse(rows)}
  defp rows("", cell, row, rows), do: {:ok, Enum.reverse(end_row(cell, row, rows))}
  defp rows("\r\n" <> rest, cell, row, rows), do: rows(rest, [], [], end_row(cell, row, rows))
  defp rows("\n" <> rest, cell, row, rows), do: rows(rest, [], [], end_row(cell, row, rows))
  defp rows("," <> rest, cell, row, rows), do: rows(rest, [], [text(cell) | row], rows)
  defp rows("\"" <> rest, [], row, rows), do: quoted(rest, [], row, rows)

  defp rows(<<c::utf8, rest::binary>>, cell, row, rows),
    do: rows(rest, [<<c::utf8>> | cell], row, rows)

  defp quoted("", _cell, _row, rows),
    do: {:error, "A quoted cell in row #{length(rows) + 1} is never closed."}

  defp quoted("\"\"" <> rest, cell, row, rows), do: quoted(rest, ["\"" | cell], row, rows)
  defp quoted("\"" <> rest, cell, row, rows), do: rows(rest, [:quoted | cell], row, rows)

  defp quoted(<<c::utf8, rest::binary>>, cell, row, rows),
    do: quoted(rest, [<<c::utf8>> | cell], row, rows)

  # A line with nothing on it is not a row.
  defp end_row([], [], rows), do: rows
  defp end_row(cell, row, rows), do: [Enum.reverse([text(cell) | row]) | rows]

  defp text(cell),
    do: cell |> Enum.reject(&(&1 == :quoted)) |> Enum.reverse() |> IO.iodata_to_binary()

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
