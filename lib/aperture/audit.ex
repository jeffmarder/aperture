defmodule Aperture.Audit do
  @moduledoc "Reading the audit log. The session writes it; nothing else does."

  @path ".local/audit.jsonl"

  @doc "The last `count` entries of a run, oldest first."
  def recent(run, count) do
    case File.read(@path) do
      {:ok, text} ->
        text
        |> String.split("\n", trim: true)
        |> Enum.reverse()
        |> Stream.flat_map(fn line ->
          case Jason.decode(line) do
            {:ok, %{"run" => ^run} = entry} -> [entry]
            _ -> []
          end
        end)
        |> Enum.take(count)
        |> Enum.reverse()

      _ ->
        []
    end
  end
end
