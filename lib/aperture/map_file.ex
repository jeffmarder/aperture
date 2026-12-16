defmodule Aperture.MapFile do
  @moduledoc """
  Reads and checks a map file. Strict on purpose: an unknown key, a value of the wrong type, an
  unanchored pattern or a name used and not defined is an error, and all errors are reported
  together. YAML's implicit typing (`true` as a boolean, `1.0` as a number, `~` as nothing) cannot
  slip through, because every value's type is checked.

  The format, version 1:

      aperture_map: 1
      app: <name>
      origin: <scheme://host[:port]>     the only origin a page may be on
      start: </path>
      login: {start: </path>}            optional: sign in there first, with the broker's credential
      dismiss:                           optional: things the broker gets out of the way by itself
        <name>:
          in: <element>                  the banner or dialog
          click: <element>               one button inside it; never a param, never in another frame
      calendars:                         optional: calendars the page draws itself
        <calendar>:
          in: <element>                  optional: the dialog or region it is in
          month: {role: ..., format: MMMM yyyy}   the one element that says which month is showing
          next: <element>                the button to the following month
          previous: <element>            the button to the month before
          day: {role: ..., format: d}    how a day's cell is named; one that is disabled is never chosen
      states:
        <state>:
          url: <anchored pattern for the path>
          has: [<element>, ...]          optional: elements that must be present
          actions: [<action>, ...]
      actions:
        <action>:
          description: <text shown to the agent>
          params: {<param>: {type: string, max_length: N, pattern: ..., enum: [...]}
                   | {type: date, min: YYYY-MM-DD, max: YYYY-MM-DD}}
          commit: true | false           cannot be undone; waits for a person
          leads_to: [<state>, ...]       where the page should be afterwards
          click: <element>               exactly one of click, fill, select, steps
          fill: <element> with value: <text>
          select: <element> with option: <text>      a native dropdown, by the option's label
          pick: {calendar: <calendar>, date: {param: <date param>}}   a day in a drawn calendar
          steps: [{click: ...} | {fill: ...} | {select: ...} | {pick: ...}, ...]

  An element is `{role: ..., name: <text>}` or `{role: ..., name_matches: <pattern>}`, or, for a
  thing to click that has no role, `{text: <its exact visible text>}`. Any of them may have an
  `frame: <title>` when it is inside an iframe of that title. A text is a fixed string or
  `{param: <param>}`. A param that chooses an option must have an `enum`.

  A `date` param is a calendar day written as YYYY-MM-DD, optionally no earlier than `min` and no
  later than `max`. It can only be the value of a fill, and the field it fills must be a native
  date field (`<input type="date">`), unless the fill says how the site writes dates:
  `fill: {..., value: {param: <date param>}, format: MM/dd/yyyy}` types the day in that format
  into an ordinary text field. `Aperture.DateFormat` lists what a format may contain.

  A `pick` chooses a day in a calendar that is already open: the broker reads the month showing,
  clicks to the month wanted, checks it arrived, and clicks the day. A calendar's elements cannot
  be in a frame.
  """

  @version 1
  @click_roles ~w(link button checkbox radio option tab menuitem switch)
  @fill_roles ~w(textbox searchbox)
  @select_roles ~w(combobox listbox)
  @has_roles ~w(heading link button textbox searchbox combobox form dialog table list navigation main region alert status)
  @container_roles ~w(dialog alertdialog region banner complementary form)
  @month_roles ~w(heading button status)
  @day_roles ~w(button gridcell link option)
  @ops %{
    "click" => {@click_roles, nil},
    "fill" => {@fill_roles, "value"},
    "select" => {@select_roles, "option"}
  }
  @ident ~r/^[a-z][a-z0-9_]{0,39}$/
  @reserved ~w(look report request_action)
  @max_steps 10
  @day ~r/^\d{4}-\d{2}-\d{2}$/

  @doc "A calendar day written as YYYY-MM-DD: {:ok, date} or :error."
  def day(v) when is_binary(v) do
    with true <- Regex.match?(@day, v), {:ok, date} <- Date.from_iso8601(v) do
      {:ok, date}
    else
      _ -> :error
    end
  end

  def day(_), do: :error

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
    required = ~w(aperture_map app origin start states actions)
    states = if is_map(doc["states"]), do: doc["states"], else: %{}
    actions = if is_map(doc["actions"]), do: doc["actions"], else: %{}
    calendars = if is_map(doc["calendars"]), do: doc["calendars"], else: %{}

    used =
      states
      |> Map.values()
      |> Enum.flat_map(&if(is_map(&1) and is_list(&1["actions"]), do: &1["actions"], else: []))

    errors =
      keys(doc, ["calendars", "dismiss", "login" | required], required, "the map") ++
        login(doc["login"]) ++
        if(doc["aperture_map"] == @version, do: [], else: ["aperture_map must be #{@version}"]) ++
        string(doc["app"], "app") ++
        origin(doc["origin"]) ++
        if(is_binary(doc["start"]) and String.starts_with?(doc["start"], "/"),
          do: [],
          else: ["start must be a path beginning with /"]
        ) ++
        dismiss(doc["dismiss"]) ++
        calendars(doc["calendars"]) ++
        for(
          {name, _} <- calendars,
          not Enum.any?(Map.values(actions), fn a ->
            is_map(a) and Enum.any?(steps_of(a), &match?(%{"pick" => %{"calendar" => ^name}}, &1))
          end),
          do: "calendar #{name} is not used by any action"
        ) ++
        if(states == %{}, do: ["states must be a non-empty mapping"], else: []) ++
        if(actions == %{}, do: ["actions must be a non-empty mapping"], else: []) ++
        Enum.flat_map(states, fn {name, s} -> state(name, s, actions) end) ++
        Enum.flat_map(actions, fn {name, a} -> action(name, a, states, calendars) end) ++
        for(
          {name, _} <- actions,
          name not in used,
          do: "action #{name} is not exposed by any state"
        )

    if errors == [], do: {:ok, build(doc)}, else: {:error, errors}
  end

  # --- login ----------------------------------------------------------------------------------

  defp login(nil), do: []

  defp login(%{"start" => "/" <> _} = m) when map_size(m) == 1, do: []
  defp login(_), do: ["login must be {start: </path>}"]

  # --- dismissals -----------------------------------------------------------------------------

  defp dismiss(nil), do: []

  defp dismiss(m) when is_map(m) and m != %{} do
    Enum.flat_map(m, fn
      {name, d} when is_map(d) ->
        at = "dismiss #{name}"

        ident(name, at) ++
          keys(d, ~w(in click), ~w(in click), at) ++
          element(d["in"], @container_roles, :none, "#{at}: in", frame: true) ++
          element(d["click"], @click_roles, :none, "#{at}: click", frame: false, text: true)

      {name, _} ->
        ["dismiss #{name} must be a mapping"]
    end)
  end

  defp dismiss(_), do: ["dismiss must be a non-empty mapping"]

  # --- calendars ------------------------------------------------------------------------------

  defp calendars(nil), do: []

  defp calendars(m) when is_map(m) and m != %{} do
    Enum.flat_map(m, fn
      {name, c} when is_map(c) ->
        at = "calendar #{name}"

        ident(name, at) ++
          keys(c, ~w(in month next previous day), ~w(month next previous day), at) ++
          if(is_map_key(c, "in"),
            do: element(c["in"], @container_roles, :none, "#{at}: in", frame: false),
            else: []
          ) ++
          shown(c["month"], @month_roles, [:month, :year], [], "#{at}: month") ++
          element(c["next"], @click_roles, :none, "#{at}: next", frame: false, text: true) ++
          element(c["previous"], @click_roles, :none, "#{at}: previous", frame: false, text: true) ++
          shown(c["day"], @day_roles, [:day], [:month, :year], "#{at}: day")

      {name, _} ->
        ["calendar #{name} must be a mapping"]
    end)
  end

  defp calendars(_), do: ["calendars must be a non-empty mapping"]

  # An element whose name is a date, or part of one, in a format.
  defp shown(el, roles, required, optional, at) when is_map(el) do
    keys(el, ~w(role format), ~w(role format), at) ++
      if(el["role"] in roles,
        do: [],
        else: ["#{at}: role must be one of #{Enum.join(roles, ", ")}"]
      ) ++
      if(is_map_key(el, "format"),
        do: written(el["format"], required, optional, "#{at}: format"),
        else: []
      )
  end

  defp shown(_, _, _, _, at), do: ["#{at} must be {role: ..., format: ...}"]

  # --- states ---------------------------------------------------------------------------------

  defp state(name, s, actions) when is_map(s) do
    at = "state #{name}"

    ident(name, at) ++
      keys(s, ~w(url has actions), ~w(url actions), at) ++
      anchored(s["url"], "#{at}: url") ++
      has(s["has"], at) ++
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

  defp has(nil, _at), do: []

  defp has([_ | _] = list, at) do
    list
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {el, i} ->
      element(el, @has_roles, :none, "#{at}: has #{i}", frame: true, text: true)
    end)
  end

  defp has(_, at), do: ["#{at}: has must be a non-empty list"]

  # --- actions --------------------------------------------------------------------------------

  defp action(name, a, states, calendars) when is_map(a) do
    at = "action #{name}"
    params = if is_map(a["params"]), do: a["params"], else: %{}
    forms = Enum.filter(~w(click fill select pick steps), &is_map_key(a, &1))
    steps = steps_of(a)

    ident(name, at) ++
      if(name in @reserved, do: ["#{at}: the name is reserved"], else: []) ++
      keys(
        a,
        ~w(description params commit leads_to click fill select pick steps),
        ~w(description),
        at
      ) ++
      string(a["description"], "#{at}: description") ++
      if(is_nil(a["params"]) or is_map(a["params"]),
        do: [],
        else: ["#{at}: params must be a mapping"]
      ) ++
      Enum.flat_map(params, fn {p, spec} -> param(p, spec, at) end) ++
      if(a["commit"] in [nil, true, false], do: [], else: ["#{at}: commit must be true or false"]) ++
      leads_to(a["leads_to"], states, at) ++
      if(length(forms) == 1,
        do: [],
        else: ["#{at}: needs exactly one of click, fill, select, pick or steps"]
      ) ++
      if(is_map_key(a, "steps"), do: steps(a["steps"], params, calendars, at), else: []) ++
      for(
        op <- ~w(click fill select pick),
        is_map_key(a, op),
        e <- step(%{op => a[op]}, params, calendars, "#{at}: #{op}"),
        do: e
      ) ++
      for(
        {p, _} <- params,
        not Enum.any?(steps, &uses_param?(&1, p)),
        do: "#{at}: param #{p} is never used"
      ) ++
      for(
        %{"select" => %{"option" => %{"param" => p}}} <- steps,
        is_map(params[p]) and params[p]["type"] != "date" and not is_list(params[p]["enum"]),
        do: "#{at}: param #{p} chooses an option, so it needs an enum"
      ) ++
      for(
        {p, %{"type" => "date"}} <- params,
        Enum.any?(steps, &names_with?(&1, p)),
        do: "#{at}: param #{p} is a date, so it can only be the value of a fill"
      ) ++
      for(
        %{"fill" => %{"format" => _} = el} <- steps,
        not date_value?(el["value"], params),
        do: "#{at}: a fill with a format needs a date param as its value"
      )
  end

  defp action(name, _, _, _), do: ["action #{name} must be a mapping"]

  defp leads_to(nil, _states, _at), do: []

  defp leads_to([_ | _] = list, states, at),
    do:
      for(
        s <- list,
        not (is_binary(s) and is_map_key(states, s)),
        do: "#{at}: leads_to names #{inspect(s)}, which is not a state"
      )

  defp leads_to(_, _, at), do: ["#{at}: leads_to must be a non-empty list of states"]

  defp steps(list, params, calendars, at)
       when is_list(list) and list != [] and length(list) <= @max_steps do
    list
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {s, i} -> step(s, params, calendars, "#{at}: step #{i}") end)
  end

  defp steps(_, _, _, at), do: ["#{at}: steps must be a list of 1 to #{@max_steps} steps"]

  defp step(%{"pick" => pick} = s, params, calendars, at) when map_size(s) == 1 do
    case pick do
      %{"calendar" => c, "date" => %{"param" => p} = date}
      when map_size(pick) == 2 and map_size(date) == 1 ->
        if(is_map_key(calendars, c),
          do: [],
          else: ["#{at}: calendar #{inspect(c)} is not defined"]
        ) ++
          if(match?(%{"type" => "date"}, params[p]),
            do: [],
            else: ["#{at}: date must be a date param, and #{inspect(p)} is not one"]
          )

      _ ->
        ["#{at}: a pick is {calendar: <calendar>, date: {param: <date param>}}"]
    end
  end

  defp step(s, params, _calendars, at) when is_map(s) and map_size(s) == 1 do
    case Enum.at(s, 0) do
      {op, el} when is_map_key(@ops, op) ->
        {roles, extra} = @ops[op]

        element(el, roles, params, at,
          frame: true,
          extra: extra,
          text: op == "click",
          format: op == "fill"
        )

      _ ->
        [bad_step(at)]
    end
  end

  defp step(_, _, _, at), do: [bad_step(at)]

  defp bad_step(at),
    do: "#{at}: a step is {click: ...}, {fill: ...}, {select: ...} or {pick: ...}"

  # An element: a role, exactly one of name / name_matches, perhaps a frame, and for a fill or a
  # select the text to type or choose. `params` is :none where a param is not allowed.
  # An element with no role, found by its exact visible text. Only where a click can land.
  defp element(%{"text" => t} = el, _roles, params, at, opts) do
    if opts[:text] do
      keys(el, ["text"] ++ if(opts[:frame], do: ["frame"], else: []), [], at) ++
        text(t, params, "#{at}: text") ++ frame(el, at)
    else
      ["#{at}: text cannot find this kind of element; give a role and a name"]
    end
  end

  defp element(el, roles, params, at, opts) when is_map(el) do
    extra = opts[:extra]

    allowed =
      ~w(role name name_matches) ++
        if(opts[:frame], do: ["frame"], else: []) ++
        if(opts[:format], do: ["format"], else: []) ++ List.wrap(extra)

    keys(el, allowed, ["role"], at) ++
      if(el["role"] in roles,
        do: [],
        else: ["#{at}: role must be one of #{Enum.join(roles, ", ")}"]
      ) ++
      case {el["name"], el["name_matches"]} do
        {n, nil} when not is_nil(n) -> text(n, params, "#{at}: name")
        {nil, re} when not is_nil(re) -> regex(re, "#{at}: name_matches")
        {nil, nil} -> ["#{at}: needs name or name_matches"]
        _ -> ["#{at}: give name or name_matches, not both"]
      end ++
      frame(el, at) ++
      if(extra, do: text(el[extra], params, "#{at}: #{extra}"), else: []) ++
      if(opts[:format] && is_map_key(el, "format"),
        do: written(el["format"], [:day, :month, :year], [], "#{at}: format"),
        else: []
      )
  end

  defp element(_, _, _, at, _), do: ["#{at} must be a mapping"]

  # A date format with all the required parts of a date, and no part that is neither required nor
  # optional. A weekday may always come with them.
  defp written(format, required, optional, at) do
    case Aperture.DateFormat.parse(format) do
      {:ok, tokens} ->
        parts = Aperture.DateFormat.parts(tokens) -- [:weekday]

        if required -- parts == [] and parts -- (required ++ optional) == [],
          do: [],
          else: [
            "#{at} must have #{Enum.map_join(required, ", ", &"a #{&1}")}" <>
              if(optional == [], do: ", and no other part", else: "")
          ]

      {:error, why} ->
        ["#{at} #{why}"]
    end
  end

  defp frame(%{"frame" => f}, at) when not (is_binary(f) and f != ""),
    do: ["#{at}: frame must be the frame's title"]

  defp frame(_, _), do: []

  # A fixed string, or {param: <declared param>} where params are allowed.
  defp text(v, _params, _at) when is_binary(v) and v != "", do: []

  defp text(%{"param" => p} = m, params, at) when map_size(m) == 1 and is_map(params),
    do: if(is_map_key(params, p), do: [], else: ["#{at}: param #{inspect(p)} is not declared"])

  defp text(_, :none, at), do: ["#{at} must be a fixed string"]
  defp text(_, _, at), do: ["#{at} must be a string or {param: <name>}"]

  defp param(p, %{"type" => "date"} = spec, at) do
    at = "#{at}: param #{p}"

    ident(p, at) ++
      keys(spec, ~w(type min max), ~w(type), at) ++
      bound(spec["min"], "#{at}: min") ++
      bound(spec["max"], "#{at}: max") ++
      with {:ok, min} <- day(spec["min"]),
           {:ok, max} <- day(spec["max"]),
           :gt <- Date.compare(min, max) do
        ["#{at}: min is after max"]
      else
        _ -> []
      end
  end

  defp param(p, spec, at) when is_map(spec) do
    at = "#{at}: param #{p}"

    ident(p, at) ++
      keys(spec, ~w(type max_length pattern enum), ~w(type max_length), at) ++
      if(spec["type"] == "string", do: [], else: ["#{at}: type must be string or date"]) ++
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

  defp bound(nil, _at), do: []

  defp bound(v, at),
    do: if(day(v) == :error, do: ["#{at} must be a date written as YYYY-MM-DD"], else: [])

  defp steps_of(%{"steps" => list}) when is_list(list), do: Enum.filter(list, &is_map/1)

  defp steps_of(a),
    do: for(op <- ~w(click fill select pick), is_map_key(a, op), do: %{op => a[op]})

  defp uses_param?(step, p) do
    el = step["click"] || step["fill"] || step["select"] || step["pick"]

    is_map(el) and
      %{"param" => p} in [el["name"], el["value"], el["option"], el["text"], el["date"]]
  end

  # True when the step uses the param anywhere but as a fill's value.
  defp names_with?(step, p) do
    el = step["click"] || step["fill"] || step["select"]
    is_map(el) and %{"param" => p} in [el["name"], el["option"], el["text"]]
  end

  # --- small checks ---------------------------------------------------------------------------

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

  # --- the checked document, as the broker uses it ----------------------------------------------

  defp build(doc) do
    dismiss =
      for {name, d} <- Enum.sort(doc["dismiss"] || %{}) do
        %{name: name, within: target(d["in"]), click: target(d["click"])}
      end

    states =
      Map.new(doc["states"], fn {n, s} ->
        {n,
         %{
           url: Regex.compile!(s["url"]),
           has: Enum.map(s["has"] || [], &target/1),
           actions: s["actions"]
         }}
      end)

    actions =
      Map.new(doc["actions"], fn {n, a} ->
        {n,
         %{
           description: a["description"],
           commit: a["commit"] == true,
           leads_to: a["leads_to"] || [],
           params:
             Map.new(a["params"] || %{}, fn {p, s} ->
               {p,
                %{
                  type: if(s["type"] == "date", do: :date, else: :string),
                  max_length: s["max_length"],
                  pattern: s["pattern"] && Regex.compile!(s["pattern"]),
                  enum: s["enum"],
                  min: bound!(s["min"]),
                  max: bound!(s["max"])
                }}
             end),
           steps:
             for step <- steps_of(a), {op, el} <- step do
               built_step(op, el, a["params"])
             end
         }}
      end)

    calendars =
      Map.new(doc["calendars"] || %{}, fn {n, c} ->
        {n,
         %{
           within: c["in"] && target(c["in"]),
           month: named_by_date(c["month"]),
           next: target(c["next"]),
           previous: target(c["previous"]),
           day: named_by_date(c["day"])
         }}
      end)

    elements =
      Enum.map(dismiss, & &1.within) ++
        Enum.flat_map(Map.values(states), & &1.has) ++
        Enum.flat_map(Map.values(actions), & &1.steps)

    %{
      app: doc["app"],
      origin: doc["origin"],
      start: doc["start"],
      login: doc["login"] && doc["login"]["start"],
      dismiss: dismiss,
      calendars: calendars,
      states: states,
      actions: actions,
      # Every frame the map names, so the page shown to the agent can include them.
      frames:
        elements
        |> Enum.map(&Map.get(&1, :frame))
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()
        |> Enum.sort()
    }
  end

  defp named_by_date(el),
    do: %{role: el["role"], format: elem(Aperture.DateFormat.parse(el["format"]), 1)}

  defp built_step("pick", el, _params),
    do: %{op: "pick", calendar: el["calendar"], date: ref(el["date"])}

  defp built_step(op, el, params) do
    el
    |> target()
    |> Map.merge(%{
      op: op,
      value: ref(el["value"]),
      option: ref(el["option"]),
      # How the site writes a date, when the fill says so. Without it the driver requires a
      # native date field.
      format: el["format"] && elem(Aperture.DateFormat.parse(el["format"]), 1),
      date: (date_value?(el["value"], params) and not is_map_key(el, "format")) || nil
    })
  end

  defp target(el),
    do: %{
      role: el["role"],
      name: ref(el["name"]),
      name_re: el["name_matches"],
      text: ref(el["text"]),
      frame: el["frame"]
    }

  defp bound!(nil), do: nil
  defp bound!(v), do: elem(day(v), 1)

  defp date_value?(%{"param" => p}, %{} = params), do: match?(%{"type" => "date"}, params[p])
  defp date_value?(_, _), do: false

  defp ref(%{"param" => p}), do: {:param, p}
  defp ref(other), do: other
end
