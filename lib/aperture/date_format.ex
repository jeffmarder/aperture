defmodule Aperture.DateFormat do
  @moduledoc """
  How a site writes a date: a small fixed vocabulary, not free patterns.

      d  dd  do        the day: 9, 09, 9th
      M  MM  MMM MMMM  the month: 3, 03, Mar, March
      yyyy             the year
      EEE  EEEE        the weekday: Tue, Tuesday

  Any other letters must be quoted (`'Choose' EEEE`); everything else stands for itself. Names
  are English. A format is parsed once, when the map is loaded, into a list of tokens.
  """

  @months ~w(January February March April May June July August September October November December)
  @weekdays ~w(Monday Tuesday Wednesday Thursday Friday Saturday Sunday)
  @kinds %{
    "d" => :day,
    "dd" => :day,
    "do" => :day,
    "M" => :month,
    "MM" => :month,
    "MMM" => :month,
    "MMMM" => :month,
    "yyyy" => :year,
    "EEE" => :weekday,
    "EEEE" => :weekday
  }

  @doc "{:ok, tokens} or {:error, why}. A token is {:day | :month | :year | :weekday, form} or {:lit, text}."
  def parse(text) when is_binary(text) and text != "" do
    with {:ok, tokens} <- scan(text, []) do
      kinds = for {kind, _} <- tokens, kind != :lit, do: kind

      cond do
        kinds == [] -> {:error, "has no day, month or year in it"}
        kinds != Enum.uniq(kinds) -> {:error, "names the same part of the date twice"}
        true -> {:ok, tokens}
      end
    end
  end

  def parse(_), do: {:error, "must be a string such as MM/dd/yyyy"}

  defp scan("", acc), do: {:ok, Enum.reverse(acc)}

  defp scan("'" <> rest, acc) do
    case String.split(rest, "'", parts: 2) do
      [lit, rest] when lit != "" -> scan(rest, [{:lit, lit} | acc])
      _ -> {:error, "has a quote that is empty or never closed"}
    end
  end

  defp scan(text, acc) do
    case Regex.run(~r/^[A-Za-z]+/, text) do
      [word] ->
        case @kinds[word] do
          nil -> {:error, "does not know #{inspect(word)}; other text goes in '...'"}
          kind -> scan(String.replace_prefix(text, word, ""), [{kind, word} | acc])
        end

      nil ->
        {char, rest} = String.split_at(text, 1)
        scan(rest, [{:lit, char} | acc])
    end
  end

  @doc "Which parts of a date the format has: a list of :day, :month, :year, :weekday."
  def parts(tokens), do: for({kind, _} <- tokens, kind != :lit, do: kind)

  @doc "The date as the format writes it."
  def render(tokens, %Date{} = date), do: Enum.map_join(tokens, &part(&1, date))

  defp part({:lit, text}, _), do: text
  defp part({:day, "d"}, d), do: to_string(d.day)
  defp part({:day, "dd"}, d), do: pad(d.day)
  defp part({:day, "do"}, d), do: "#{d.day}#{ordinal(d.day)}"
  defp part({:month, "M"}, d), do: to_string(d.month)
  defp part({:month, "MM"}, d), do: pad(d.month)
  defp part({:month, "MMM"}, d), do: @months |> Enum.at(d.month - 1) |> String.slice(0, 3)
  defp part({:month, "MMMM"}, d), do: Enum.at(@months, d.month - 1)
  defp part({:year, "yyyy"}, d), do: d.year |> to_string() |> String.pad_leading(4, "0")
  defp part({:weekday, "EEEE"}, d), do: Enum.at(@weekdays, Date.day_of_week(d) - 1)
  defp part({:weekday, "EEE"}, d), do: {:weekday, "EEEE"} |> part(d) |> String.slice(0, 3)

  defp pad(n), do: n |> to_string() |> String.pad_leading(2, "0")

  defp ordinal(n) when n in 11..13, do: "th"
  defp ordinal(n), do: Enum.at(~w(th st nd rd th th th th th th), rem(n, 10))

  @doc "An anchored pattern, as text, that matches anything the format could write. The driver finds an element by it."
  def pattern(tokens), do: "^" <> Enum.map_join(tokens, &source(&1, false)) <> "$"

  @doc "Reads text written in the format: {:ok, %{year: _, month: _, day: _}} with nil for a part the format lacks, or :error."
  def read(tokens, text) when is_binary(text) do
    re = Regex.compile!("^" <> Enum.map_join(tokens, &source(&1, true)) <> "$")

    case Regex.named_captures(re, text) do
      nil ->
        :error

      found ->
        {:ok,
         %{
           year: number(found["year"]),
           month: number(found["month"]) || month(found["name"]),
           day: number(found["day"])
         }}
    end
  end

  def read(_, _), do: :error

  defp number(nil), do: nil
  defp number(digits), do: String.to_integer(digits)

  defp month(nil), do: nil
  defp month(name), do: Enum.find_index(@months, &String.starts_with?(&1, name)) + 1

  defp source({:lit, text}, _), do: Regex.escape(text)
  defp source({:day, "d"}, c), do: group("day", "\\d{1,2}", c)
  defp source({:day, "dd"}, c), do: group("day", "\\d{2}", c)
  defp source({:day, "do"}, c), do: group("day", "\\d{1,2}", c) <> "(?:st|nd|rd|th)"
  defp source({:month, "M"}, c), do: group("month", "\\d{1,2}", c)
  defp source({:month, "MM"}, c), do: group("month", "\\d{2}", c)
  defp source({:month, "MMM"}, c), do: group("name", names(@months, 3), c)
  defp source({:month, "MMMM"}, c), do: group("name", names(@months, 9), c)
  defp source({:year, "yyyy"}, c), do: group("year", "\\d{4}", c)
  defp source({:weekday, "EEE"}, _), do: "(?:" <> names(@weekdays, 3) <> ")"
  defp source({:weekday, "EEEE"}, _), do: "(?:" <> names(@weekdays, 9) <> ")"

  defp names(list, length), do: Enum.map_join(list, "|", &String.slice(&1, 0, length))

  defp group(name, source, true), do: "(?<#{name}>#{source})"
  defp group(_name, source, false), do: "(?:#{source})"
end
