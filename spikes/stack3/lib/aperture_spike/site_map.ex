defmodule ApertureSpike.SiteMap do
  @moduledoc """
  What a loaded map says: which state a URL is, which actions that state exposes, and whether a
  given call may go ahead. Pure functions over the map; the session asks, then acts.
  """

  @key {ApertureSpike, :map}

  def put(map), do: :persistent_term.put(@key, map)
  def get, do: :persistent_term.get(@key)

  @doc "The state a URL belongs to, or \"unknown\" (another origin or no match), which exposes nothing."
  def recognise(map, url) do
    uri = URI.parse(url || "")

    here =
      "#{uri.scheme}://#{uri.host}" <>
        if(uri.port in [nil, 80, 443], do: "", else: ":#{uri.port}")

    if here == map.origin do
      Enum.find_value(map.states, "unknown", fn {name, %{url: re}} ->
        if Regex.match?(re, uri.path || ""), do: name
      end)
    else
      "unknown"
    end
  end

  def actions_in(_map, "unknown"), do: []
  def actions_in(map, state), do: map.states[state].actions

  @doc ":ok, or {:refuse, reason}. Every reason is safe to show the agent."
  def check(map, state, name, args) do
    action = map.actions[name]
    here = actions_in(map, state)

    cond do
      is_nil(action) ->
        {:refuse, "there is no action called #{name}"}

      name not in here ->
        {:refuse,
         "#{name} is not available on this page (#{state}). Available here: #{Enum.join(here, ", ")}"}

      action.commit ->
        {:refuse,
         "#{name} cannot be undone and waits for a person's approval, which is not built yet"}

      true ->
        check_args(action.params, args)
    end
  end

  defp check_args(params, args) do
    extra = Map.keys(args) -- Map.keys(params)

    bad =
      Enum.find_value(params, fn {p, spec} ->
        v = args[p]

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
      end)

    cond do
      extra != [] -> {:refuse, "unknown argument: #{Enum.join(extra, ", ")}"}
      bad -> {:refuse, bad}
      true -> :ok
    end
  end

  @doc "The hand's command for an action that passed check/4."
  def command(action, args) do
    name =
      case action.act.name do
        {:param, p} -> args[p]
        other -> other
      end

    %{op: "click", role: action.act.role, name: name, name_re: action.act.name_re}
    |> Map.reject(fn {_, v} -> is_nil(v) end)
  end
end
