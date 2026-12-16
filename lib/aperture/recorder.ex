defmodule Aperture.Recorder do
  @moduledoc """
  Turns what an author did in the recording browser into the draft of a map. The driver's
  recorder (`priv/driver/record.mjs`) notes each click, each field typed into and each dropdown
  chosen from, as a map would find it. This module writes those notes down in the map format.

  The draft is a starting point for a person, not a finished map. Whenever anything usable was
  recorded it is a map that validates, so it can be loaded and tried, but the author still decides what each action is
  called and described as, which ones cannot be undone, which steps belong together as one
  action, and how widely each page's address should match. What was recorded but cannot be
  used is listed at the end, with the reason.
  """

  @click_roles ~w(link button checkbox radio option tab menuitem switch)
  @fill_roles ~w(textbox searchbox)
  @select_roles ~w(combobox listbox)
  @reserved ~w(look report request_action)

  @doc """
  The draft for a recording (`%{"start" => url, "events" => [...]}`), as `{yaml, notes}`. `notes`
  are for the author: what was left out and why. The YAML passes `Aperture.MapFile.parse/1`
  unless nothing usable was recorded: a map with no actions is not a map.
  """
  def draft(%{"start" => start, "events" => events}, app \\ nil) when is_list(events) do
    uri = URI.parse(start)
    origin = origin(uri)

    {usable, notes} =
      events
      |> Enum.map(&classify(&1, origin))
      |> Enum.split_with(&match?({:ok, _}, &1))

    usable = Enum.map(usable, fn {:ok, e} -> e end)
    notes = notes |> Enum.map(fn {:skip, why} -> why end) |> Enum.uniq()

    # Each distinct thing done is one action, wherever and however often it was done.
    actions = name_actions(usable)

    paths =
      [
        path(start)
        | Enum.flat_map(usable, &[path(&1.url) | List.wrap(&1.after && path(&1.after))])
      ]
      |> Enum.uniq()

    states = name_states(paths)

    yaml =
      [
        "# A draft map, written by the recorder from what was clicked, typed into and chosen from.",
        "# It validates, but it is a draft. Before an agent uses it, go through it:",
        "#   - give each action a name and a description that say what it is for;",
        "#   - mark with `commit: true` every action that cannot be undone;",
        "#   - join the steps of one task (fill, fill, click) into one action with `steps`;",
        "#   - widen a page's `url` where many addresses are the same kind of page;",
        "#   - where a name holds something that changes (a count, a date), use `name_matches`.",
        "aperture_map: 1",
        "app: #{q(app || slug(uri.host || "app", "app"))}",
        "origin: #{q(origin)}",
        "start: #{q(path(start))}",
        "",
        "states:"
      ] ++
        Enum.flat_map(states, fn {p, name} ->
          here = for {key, a} <- actions, p in a.paths, do: {key, a.name}
          here = here |> Enum.map(&elem(&1, 1)) |> Enum.sort()

          [
            "  #{name}:",
            "    url: #{q("^" <> Regex.escape(p) <> "$")}",
            "    actions: [#{Enum.join(here, ", ")}]"
          ]
        end) ++
        ["", "actions:"] ++
        if(actions == [],
          do: [],
          else: Enum.flat_map(Enum.sort_by(actions, fn {_, a} -> a.name end), &action(&1, states))
        ) ++
        if(notes == [],
          do: [],
          else: ["", "# Recorded, but not in the map:"] ++ Enum.map(notes, &("#   - " <> &1))
        )

    {Enum.join(yaml, "\n") <> "\n", notes}
  end

  # --- what a recorded thing can be in a map ------------------------------------------------------

  defp classify(%{"problem" => why} = e, _origin), do: {:skip, "#{seen(e)}: #{why}."}

  defp classify(%{"kind" => kind, "url" => url} = e, origin) do
    role = e["role"]

    cond do
      origin(URI.parse(url)) != origin ->
        {:skip, "#{seen(e)}: it is on #{origin(URI.parse(url))}, and a map covers one origin."}

      kind == "click" and is_binary(e["text"]) ->
        {:ok, event(e, {:text, e["text"]})}

      kind == "click" and role in @click_roles ->
        {:ok, event(e, {:role, role, e["name"]})}

      kind == "fill" and role in @fill_roles ->
        {:ok, event(e, {:role, role, e["name"]})}

      kind == "select" and role in @select_roles and e["options"] not in [nil, []] ->
        {:ok, event(e, {:role, role, e["name"]})}

      true ->
        {:skip, "#{seen(e)}: a map cannot #{kind} a #{role || "thing with no role"}."}
    end
  end

  defp classify(_, _origin), do: {:skip, "something the recorder could not read."}

  defp event(e, element) do
    after_url = if e["kind"] == "click" and is_binary(e["after"]), do: e["after"]

    %{
      kind: e["kind"],
      element: element,
      frame: e["frame"],
      options: e["options"],
      url: e["url"],
      after: after_url
    }
  end

  defp seen(e) do
    what =
      cond do
        is_binary(e["text"]) -> "the text #{inspect(e["text"])}"
        e["role"] && e["name"] -> "the #{e["role"]} #{inspect(e["name"])}"
        e["seen_role"] && e["seen_name"] -> "the #{e["seen_role"]} #{inspect(e["seen_name"])}"
        e["seen_text"] not in [nil, ""] -> "the thing that reads #{inspect(e["seen_text"])}"
        true -> "a thing with no name"
      end

    where = if is_binary(e["url"]), do: " on #{path(e["url"])}", else: ""
    "#{e["kind"] || "something"} #{what}#{where}"
  end

  # --- names ----------------------------------------------------------------------------------

  # One action for each distinct {kind, element, frame}, in the order first done.
  defp name_actions(events) do
    events
    |> Enum.group_by(&{&1.kind, &1.element, &1.frame})
    |> Enum.sort_by(fn {key, _} ->
      Enum.find_index(events, &({&1.kind, &1.element, &1.frame} == key))
    end)
    |> Enum.reduce([], fn {key, group}, done ->
      first = hd(group)
      taken = Enum.map(done, fn {_, a} -> a.name end)

      action = %{
        name: unique(wanted(first), taken ++ @reserved),
        kind: first.kind,
        element: first.element,
        frame: first.frame,
        options: group |> Enum.flat_map(&List.wrap(&1.options)) |> Enum.uniq(),
        paths: group |> Enum.map(&path(&1.url)) |> Enum.uniq(),
        after: group |> Enum.flat_map(&List.wrap(&1.after && path(&1.after))) |> Enum.uniq()
      }

      done ++ [{key, action}]
    end)
  end

  defp wanted(%{kind: kind, element: element}) do
    said =
      case element do
        {:text, text} -> text
        {:role, _role, name} -> name
      end

    prefix = %{"click" => "", "fill" => "fill_", "select" => "choose_"}[kind]
    slug(prefix <> said, %{"click" => "click", "fill" => "fill", "select" => "choose"}[kind])
  end

  defp name_states(paths) do
    Enum.reduce(paths, [], fn p, done ->
      done ++ [{p, unique(slug(p, "home"), Enum.map(done, &elem(&1, 1)))}]
    end)
  end

  # A name the map format accepts, made from any text: lowercase letters, digits and _.
  defp slug(text, fallback) do
    s =
      text
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")
      |> String.slice(0, 32)
      |> String.trim("_")

    cond do
      s == "" -> fallback
      Regex.match?(~r/^[a-z]/, s) -> s
      true -> String.slice(fallback <> "_" <> s, 0, 36)
    end
  end

  defp unique(name, taken) do
    if name in taken do
      Enum.find_value(2..999, fn n -> if "#{name}_#{n}" not in taken, do: "#{name}_#{n}" end)
    else
      name
    end
  end

  # --- writing --------------------------------------------------------------------------------

  defp action({_key, a}, states) do
    leads = for p <- a.after, {^p, name} <- states, do: name
    changes = match?({:role, _, _}, a.element) and Regex.match?(~r/\d/, elem(a.element, 2))

    if(changes,
      do: ["  # This name has a number in it. If it changes, use name_matches."],
      else: []
    ) ++
      ["  #{a.name}:", "    description: #{q(description(a))}"] ++
      params(a) ++
      ["    #{a.kind}: #{element(a)}"] ++
      if(leads == [], do: [], else: ["    leads_to: [#{Enum.join(leads, ", ")}]"])
  end

  defp description(%{kind: "click"} = a), do: "Click #{thing(a)}."
  defp description(%{kind: "fill"} = a), do: "Type into #{thing(a)}."
  defp description(%{kind: "select"} = a), do: "Choose an option in #{thing(a)}."

  defp thing(%{element: {:text, text}}), do: "the text #{inspect(text)}"
  defp thing(%{element: {:role, role, name}}), do: "the #{role} #{inspect(name)}"

  defp params(%{kind: "fill"}),
    do: ["    params:", "      value: {type: string, max_length: 200}"]

  defp params(%{kind: "select", options: options}) do
    longest = options |> Enum.map(&String.length/1) |> Enum.max()

    [
      "    params:",
      "      option: {type: string, max_length: #{min(max(longest, 1), 1000)}, enum: [#{Enum.map_join(options, ", ", &q/1)}]}"
    ]
  end

  defp params(_), do: []

  defp element(%{element: element, kind: kind, frame: frame}) do
    found =
      case element do
        {:text, text} -> ["text: #{q(text)}"]
        {:role, role, name} -> ["role: #{role}", "name: #{q(name)}"]
      end

    value =
      case kind do
        "fill" -> ["value: {param: value}"]
        "select" -> ["option: {param: option}"]
        _ -> []
      end

    "{" <>
      Enum.join(found ++ if(frame, do: ["frame: #{q(frame)}"], else: []) ++ value, ", ") <> "}"
  end

  # Text as a YAML scalar that cannot be read as anything but that text.
  defp q(text), do: Jason.encode!(text)

  defp path(url), do: URI.parse(url).path || "/"

  defp origin(%URI{scheme: scheme, host: host, port: port}) do
    default = %{"http" => 80, "https" => 443}[scheme]
    "#{scheme}://#{host}" <> if(port && port != default, do: ":#{port}", else: "")
  end
end
