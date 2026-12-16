defmodule Aperture.SiteMap do
  @moduledoc """
  What a loaded map says: which states a URL could be, which actions a state exposes, and whether
  a given call may go ahead. Pure functions over the map; the session asks, then acts.
  """

  @key {Aperture, :map}
  # A calendar is never clicked through more months than this.
  @max_months 60

  def put(map), do: :persistent_term.put(@key, map)
  def get, do: :persistent_term.get(@key)

  @doc """
  The states a URL could be: those on the map's origin whose path pattern matches, each with the
  elements it requires on the page. Another origin, or no match, is the empty list.
  """
  def candidates(map, url) do
    uri = URI.parse(url || "")

    here =
      "#{uri.scheme}://#{uri.host}" <>
        if(uri.port in [nil, 80, 443], do: "", else: ":#{uri.port}")

    if here == map.origin do
      for {name, %{url: re, has: has}} <- map.states,
          Regex.match?(re, uri.path || ""),
          do: {name, has}
    else
      []
    end
  end

  @doc "Exactly one matching state is that state. None, or more than one, is \"unknown\"."
  def pick([name]), do: name
  def pick(_), do: "unknown"

  def actions_in(_map, "unknown"), do: []
  def actions_in(map, state), do: map.states[state].actions

  @doc ":ok, :hold (a commit action, which waits for a person) or {:refuse, reason}. Every reason is safe to show the agent."
  def check(map, state, name, args) do
    action = map.actions[name]
    here = actions_in(map, state)

    cond do
      is_nil(action) ->
        {:refuse, "there is no action called #{name}"}

      name not in here ->
        {:refuse,
         "#{name} is not available on this page (#{state}). Available here: #{Enum.join(here, ", ")}"}

      true ->
        # A commit is held for a person, and only once its arguments have passed.
        with :ok <- check_args(action.params, args), do: if(action.commit, do: :hold, else: :ok)
    end
  end

  defp check_args(params, args) do
    extra = Map.keys(args) -- Map.keys(params)

    bad =
      Enum.find_value(params, fn {p, spec} -> bad_arg(p, spec, args[p]) end)

    cond do
      extra != [] -> {:refuse, "unknown argument: #{Enum.join(extra, ", ")}"}
      bad -> {:refuse, bad}
      true -> :ok
    end
  end

  # A date is a real calendar day, written one way, within the map's bounds.
  defp bad_arg(p, %{type: :date} = spec, v) do
    case Aperture.MapFile.day(v) do
      {:ok, day} ->
        cond do
          spec.min && Date.compare(day, spec.min) == :lt ->
            "#{p} must be on or after #{spec.min}"

          spec.max && Date.compare(day, spec.max) == :gt ->
            "#{p} must be on or before #{spec.max}"

          true ->
            nil
        end

      :error ->
        "#{p} must be a date written as YYYY-MM-DD"
    end
  end

  defp bad_arg(p, spec, v) do
    cond do
      not is_binary(v) or v == "" ->
        "#{p} must be a non-empty string"

      String.length(v) > spec.max_length ->
        "#{p} is longer than #{spec.max_length} characters"

      spec.pattern && not Regex.match?(spec.pattern, v) ->
        "#{p} does not match the allowed pattern"

      spec.enum && v not in spec.enum ->
        "#{p} must be one of: #{Enum.join(spec.enum, ", ")}"

      true ->
        nil
    end
  end

  @doc "The driver's commands for an action that passed check/4, in order."
  def commands(action, args), do: Enum.map(action.steps, &command(&1, args))

  @doc "One driver command from a step or a required element, with arguments filled in."
  def command(step, args \\ %{}) do
    step
    |> Map.new(fn
      {k, {:param, p}} -> {k, args[p]}
      kv -> kv
    end)
    |> written()
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end

  @doc "The driver's command to read which month a calendar shows: the text of the one element named like a month."
  def month_shown(cal),
    do:
      scoped(cal, %{
        op: "text",
        role: cal.month.role,
        name_re: Aperture.DateFormat.pattern(cal.month.format)
      })

  @doc """
  The driver's commands to choose `date` (YYYY-MM-DD) in a calendar that shows `shown`: the clicks
  to the month, a look for the month's name, which fails unless the calendar got there, and a
  click on the day's cell, which must be enabled. {:ok, commands} or {:error, reason}.
  """
  def pick(cal, date, shown) do
    {:ok, day} = Aperture.MapFile.day(date)
    written = &Aperture.DateFormat.render(&1.format, day)

    case Aperture.DateFormat.read(cal.month.format, shown) do
      {:ok, %{year: year, month: month}} ->
        months = (day.year - year) * 12 + day.month - month
        turn = Map.put(command(if(months > 0, do: cal.next, else: cal.previous)), :op, "click")

        if abs(months) > @max_months do
          {:error, "the calendar shows #{shown}, more than #{@max_months} months from #{date}"}
        else
          {:ok,
           Enum.map(
             List.duplicate(turn, abs(months)) ++
               [
                 %{op: "text", role: cal.month.role, name: written.(cal.month)},
                 %{op: "click", role: cal.day.role, name: written.(cal.day), enabled: true}
               ],
             &scoped(cal, &1)
           )}
        end

      :error ->
        {:error,
         "the calendar's month reads #{inspect(shown)}, which the map's format does not fit"}
    end
  end

  defp scoped(%{within: nil}, cmd), do: cmd
  defp scoped(%{within: within}, cmd), do: Map.put(cmd, :within, command(within))

  # A date going into a field that wants it in the site's own format.
  defp written(%{format: [_ | _] = format, value: value} = cmd) do
    {:ok, day} = Aperture.MapFile.day(value)
    %{cmd | value: Aperture.DateFormat.render(format, day), format: nil}
  end

  defp written(cmd), do: cmd
end
