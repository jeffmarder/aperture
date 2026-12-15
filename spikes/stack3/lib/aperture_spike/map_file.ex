defmodule ApertureSpike.MapFile do
  @moduledoc """
  Reads and checks a map file. Strict on purpose: an unknown key, a value of the wrong type, an
  unanchored pattern or a name used and not defined is an error, and all errors are reported
  together. YAML's implicit typing (`true` as a boolean, `1.0` as a number, `~` as nothing) cannot
  slip through, because every value's type is checked.
  """

  @version 1
  @roles ~w(link button textbox searchbox checkbox radio combobox option tab menuitem switch)
  @ident ~r/^[a-z][a-z0-9_]{0,39}$/
  @reserved ~w(look)

  @doc "Returns {:ok, map} or {:error, [message]}."
  def load(path) do
    case File.read(path) do
      {:ok, text} -> parse(text)
      {:error, why} -> {:error, ["cannot read #{path}: #{:file.format_error(why)}"]}
    end
  end

  def load!(path) do
    case load(path) do
      {:ok, map} -> map
      {:error, errors} -> raise "Invalid map #{path}:\n  " <> Enum.join(errors, "\n  ")
    end
  end

  def parse(text) do
    case YamlElixir.read_from_string(text) do
      {:ok, doc} when is_map(doc) -> validate(doc)
      {:ok, _} -> {:error, ["the file must be a mapping"]}
      {:error, e} -> {:error, ["not valid YAML: #{inspect(e)}"]}
    end
  end

  def validate(doc) do
    states = if is_map(doc["states"]), do: doc["states"], else: %{}
    actions = if is_map(doc["actions"]), do: doc["actions"], else: %{}

    used =
      states
      |> Map.values()
      |> Enum.flat_map(&if(is_map(&1) and is_list(&1["actions"]), do: &1["actions"], else: []))

    errors =
      keys(
        doc,
        ~w(aperture_map app origin start states actions),
        ~w(aperture_map app origin start states actions),
        "the map"
      ) ++
        if(doc["aperture_map"] == @version, do: [], else: ["aperture_map must be #{@version}"]) ++
        string(doc["app"], "app") ++
        origin(doc["origin"]) ++
        if(is_binary(doc["start"]) and String.starts_with?(doc["start"], "/"),
          do: [],
          else: ["start must be a path beginning with /"]
        ) ++
        if(states == %{}, do: ["states must be a non-empty mapping"], else: []) ++
        if(actions == %{}, do: ["actions must be a non-empty mapping"], else: []) ++
        Enum.flat_map(states, fn {name, s} -> state(name, s, actions) end) ++
        Enum.flat_map(actions, fn {name, a} -> action(name, a) end) ++
        for(
          {name, _} <- actions,
          name not in used,
          do: "action #{name} is not exposed by any state"
        )

    if errors == [], do: {:ok, build(doc)}, else: {:error, errors}
  end

  defp state(name, s, actions) when is_map(s) do
    at = "state #{name}"

    ident(name, at) ++
      keys(s, ~w(url actions), ~w(url actions), at) ++
      anchored(s["url"], "#{at}: url") ++
      case s["actions"] do
        list when is_list(list) ->
          for a <- list,
              not (is_binary(a) and is_map_key(actions, a)),
              do: "#{at}: action #{inspect(a)} is not defined"

        _ ->
          ["#{at}: actions must be a list"]
      end
  end

  defp state(name, _, _), do: ["state #{name} must be a mapping"]

  defp action(name, a) when is_map(a) do
    at = "action #{name}"
    params = if is_map(a["params"]), do: a["params"], else: %{}

    ident(name, at) ++
      if(name in @reserved, do: ["#{at}: the name is reserved"], else: []) ++
      keys(a, ~w(description params click commit), ~w(description click), at) ++
      string(a["description"], "#{at}: description") ++
      if(is_nil(a["params"]) or is_map(a["params"]),
        do: [],
        else: ["#{at}: params must be a mapping"]
      ) ++
      Enum.flat_map(params, fn {p, spec} -> param(p, spec, at) end) ++
      if(a["commit"] in [nil, true, false], do: [], else: ["#{at}: commit must be true or false"]) ++
      click(a["click"], params, at) ++
      for({p, _} <- params, not uses_param?(a["click"], p), do: "#{at}: param #{p} is never used")
  end

  defp action(name, _), do: ["action #{name} must be a mapping"]

  defp param(p, spec, at) when is_map(spec) do
    at = "#{at}: param #{p}"

    ident(p, at) ++
      keys(spec, ~w(type max_length pattern enum), ~w(type max_length), at) ++
      if(spec["type"] == "string", do: [], else: ["#{at}: type must be string"]) ++
      if(is_integer(spec["max_length"]) and spec["max_length"] in 1..1000,
        do: [],
        else: ["#{at}: max_length must be 1 to 1000"]
      ) ++
      if(is_nil(spec["pattern"]), do: [], else: anchored(spec["pattern"], "#{at}: pattern")) ++
      case spec["enum"] do
        nil ->
          []

        [_ | _] = l ->
          if Enum.all?(l, &is_binary/1), do: [], else: ["#{at}: enum must be a list of strings"]

        _ ->
          ["#{at}: enum must be a non-empty list of strings"]
      end
  end

  defp param(p, _, at), do: ["#{at}: param #{p} must be a mapping"]

  defp click(c, params, at) when is_map(c) do
    at = "#{at}: click"

    keys(c, ~w(role name name_matches), ~w(role), at) ++
      if(c["role"] in @roles,
        do: [],
        else: ["#{at}: role must be one of #{Enum.join(@roles, ", ")}"]
      ) ++
      case {c["name"], c["name_matches"]} do
        {n, nil} when is_binary(n) and n != "" ->
          []

        {%{"param" => p} = m, nil} when map_size(m) == 1 ->
          if is_map_key(params, p), do: [], else: ["#{at}: param #{inspect(p)} is not declared"]

        {nil, re} when not is_nil(re) ->
          regex(re, "#{at}: name_matches")

        {nil, nil} ->
          ["#{at}: needs name or name_matches"]

        {_, nil} ->
          ["#{at}: name must be a string or {param: <name>}"]

        _ ->
          ["#{at}: give name or name_matches, not both"]
      end
  end

  defp click(_, _, at), do: ["#{at}: click must be a mapping"]

  defp uses_param?(%{"name" => %{"param" => p}}, p), do: true
  defp uses_param?(_, _), do: false

  defp keys(m, allowed, required, at) when is_map(m) do
    for(k <- Map.keys(m), k not in allowed, do: "#{at}: unknown key #{inspect(k)}") ++
      for k <- required, not is_map_key(m, k), do: "#{at}: #{k} is missing"
  end

  defp keys(_, _, _, at), do: ["#{at} must be a mapping"]

  defp string(v, _at) when is_binary(v) and v != "", do: []
  defp string(v, at), do: ["#{at} must be a string (got #{inspect(v)})"]

  defp ident(name, at),
    do:
      if(is_binary(name) and Regex.match?(@ident, name),
        do: [],
        else: ["#{at}: names are lowercase letters, digits and _"]
      )

  defp regex(v, at) when is_binary(v) do
    case Regex.compile(v) do
      {:ok, _} -> []
      {:error, {why, _}} -> ["#{at}: not a valid pattern (#{why})"]
    end
  end

  defp regex(v, at), do: ["#{at} must be a string (got #{inspect(v)})"]

  defp anchored(v, at) when is_binary(v) do
    regex(v, at) ++
      if(String.starts_with?(v, "^") and String.ends_with?(v, "$"),
        do: [],
        else: ["#{at}: must start with ^ and end with $"]
      )
  end

  defp anchored(v, at), do: ["#{at} must be a string (got #{inspect(v)})"]

  defp origin(v) when is_binary(v) do
    case URI.parse(v) do
      %URI{scheme: s, host: h, path: p, query: nil, fragment: nil}
      when s in ["http", "https"] and is_binary(h) and h != "" and p in [nil, ""] ->
        []

      _ ->
        ["origin must be scheme://host[:port] with no path"]
    end
  end

  defp origin(_), do: ["origin must be a string"]

  defp build(doc) do
    %{
      app: doc["app"],
      origin: doc["origin"],
      start: doc["start"],
      states:
        Map.new(doc["states"], fn {n, s} ->
          {n, %{url: Regex.compile!(s["url"]), actions: s["actions"]}}
        end),
      actions:
        Map.new(doc["actions"], fn {n, a} ->
          c = a["click"]

          name =
            case c["name"] do
              %{"param" => p} -> {:param, p}
              other -> other
            end

          {n,
           %{
             description: a["description"],
             commit: a["commit"] == true,
             params:
               Map.new(a["params"] || %{}, fn {p, s} ->
                 {p,
                  %{
                    max_length: s["max_length"],
                    pattern: s["pattern"] && Regex.compile!(s["pattern"]),
                    enum: s["enum"]
                  }}
               end),
             act: %{op: "click", role: c["role"], name: name, name_re: c["name_matches"]}
           }}
        end)
    }
  end
end
