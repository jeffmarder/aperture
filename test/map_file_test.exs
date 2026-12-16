defmodule Aperture.MapFileTest do
  use ExUnit.Case, async: true
  alias Aperture.MapFile

  @good """
  aperture_map: 1
  app: t
  origin: http://127.0.0.1:1
  start: /a
  states:
    a: {url: ^/a$, actions: [go]}
  actions:
    go:
      description: Go.
      click: {role: link, name: Go}
  """

  defp errors(text) do
    assert {:error, errors} = MapFile.parse(text)
    Enum.join(errors, "\n")
  end

  defp with_line(old, new), do: String.replace(@good, old, new)

  test "the fixture shop's map is valid" do
    assert {:ok, map} = MapFile.load("test/support/fixture_shop.yaml")
    assert Map.keys(map.actions) == ~w(add_to_cart back_to_catalog open_cart open_item)
    assert [%{op: "click", role: "link", name: {:param, "name"}}] = map.actions["open_item"].steps
  end

  test "a minimal map is valid" do
    assert {:ok, %{start: "/a"}} = MapFile.parse(@good)
  end

  test "unknown keys are errors, at every level" do
    assert errors(@good <> "extra: 1\n") =~ ~s(unknown key "extra")

    assert errors(
             with_line(
               "click: {role: link, name: Go}",
               "click: {role: link, name: Go, selector: a}"
             )
           ) =~ ~s(unknown key "selector")
  end

  test "YAML's implicit typing does not slip through" do
    # This parser follows YAML 1.2: `no` stays the string "no" (checked here), while true, numbers
    # and ~ become other types, which the validator refuses wherever a string is expected.
    assert {:ok, %{actions: %{"go" => %{steps: [%{name: "no"}]}}}} =
             MapFile.parse(with_line("name: Go}", "name: no}"))

    assert errors(with_line("name: Go}", "name: true}")) =~ "name must be a string"
    assert errors(with_line("name: Go}", "name: 12}")) =~ "name must be a string"
    assert errors(with_line("name: Go}", "name: ~}")) =~ "needs name or name_matches"

    assert errors(with_line("description: Go.", "description: 1.0")) =~
             "description must be a string"

    assert errors(with_line("aperture_map: 1", ~s(aperture_map: "1"))) =~ "aperture_map must be 1"
  end

  test "a state's url must be an anchored, valid pattern" do
    assert errors(with_line("url: ^/a$", "url: /a")) =~ "must start with ^ and end with $"
    assert errors(with_line("url: ^/a$", "url: '^/a($'")) =~ "not a valid pattern"
  end

  test "names used and not defined, and defined and not used" do
    assert errors(with_line("actions: [go]", "actions: [go, buy]")) =~
             ~s(action "buy" is not defined)

    assert errors(with_line("actions: [go]", "actions: []")) =~
             "action go is not exposed by any state"
  end

  test "a click names one role and exactly one way to find the element" do
    assert errors(with_line("role: link", "role: div")) =~ "role must be one of"
    assert errors(with_line("name: Go}", "name: Go, name_matches: ^G}")) =~ "not both"

    assert errors(with_line("click: {role: link, name: Go}", "click: {role: link}")) =~
             "needs name or name_matches"

    assert errors(with_line("name: Go}", "name: {param: x}}")) =~ ~s(param "x" is not declared)
  end

  test "an action needs a click; other operations do not exist" do
    assert errors(with_line("click: {role: link, name: Go}", "goto: /anywhere")) =~
             ~s(unknown key "goto")
  end

  test "reserved and malformed names" do
    assert errors(String.replace(@good, "go", "look")) =~ "reserved"
    assert errors(String.replace(@good, "go", "Go-Now")) =~ "lowercase"
  end

  test "the origin has no path, and commit is a boolean" do
    assert errors(with_line("origin: http://127.0.0.1:1", "origin: http://127.0.0.1:1/x")) =~
             "origin must be"

    assert errors(with_line("description: Go.", "description: Go.\n    commit: maybe")) =~
             "commit must be true or false"
  end

  test "the fixture desk's map is valid: content states, typing, steps, where actions lead" do
    assert {:ok, map} = MapFile.load("test/support/fixture_desk.yaml")
    assert [%{role: "heading", name: "Tickets"}] = map.states["list"].has
    assert map.actions["create_ticket"].leads_to == ["ticket"]
    assert map.actions["delete_ticket"].commit
    assert %{type: :date, max: ~D[2028-06-30]} = map.actions["set_due_date"].params["due"]

    assert [
             %{op: "fill", value: {:param, "subject"}},
             %{op: "fill"},
             %{op: "select", option: {:param, "priority"}},
             %{op: "click", name: "Create"}
           ] =
             map.actions["create_ticket"].steps
  end

  test "an action has exactly one of click, fill, select or steps" do
    both =
      with_line(
        "click: {role: link, name: Go}",
        "click: {role: link, name: Go}\n    fill: {role: textbox, name: A, value: b}"
      )

    assert errors(both) =~ "needs exactly one of click, fill, select, pick or steps"

    assert errors(with_line("click: {role: link, name: Go}", "steps: []")) =~
             "steps must be a list of 1 to 10"

    assert errors(with_line("click: {role: link, name: Go}", "steps: [{press: Enter}]")) =~
             "a step is {click: ...}, {fill: ...}, {select: ...} or {pick: ...}"
  end

  test "a fill needs a field role and a value" do
    assert errors(with_line("click: {role: link, name: Go}", "fill: {role: textbox, name: A}")) =~
             "value must be a string or {param: <name>}"

    assert errors(
             with_line("click: {role: link, name: Go}", "fill: {role: button, name: A, value: b}")
           ) =~ "role must be one of textbox, searchbox"
  end

  test "leads_to and has name things that exist" do
    assert errors(with_line("description: Go.", "description: Go.\n    leads_to: [nowhere]")) =~
             ~s(leads_to names "nowhere")

    assert errors(with_line("url: ^/a$,", "url: ^/a$, has: [{role: blink, name: X}],")) =~
             "has 1: role must be one of"

    assert errors(with_line("url: ^/a$,", "url: ^/a$, has: [],")) =~
             "has must be a non-empty list"
  end

  test "the fixture portal's map is valid: dismissals" do
    assert {:ok, map} = MapFile.load("test/support/fixture_portal.yaml")

    assert [
             %{
               name: "cookies",
               within: %{role: "region", name: "Cookie consent"},
               click: %{role: "button", name: "Reject all"}
             }
             | _
           ] =
             map.dismiss

    assert {:ok, %{dismiss: []}} = MapFile.load("test/support/fixture_shop.yaml")
  end

  test "a dismissal is a container and a fixed button inside it, nothing else" do
    ok = "dismiss:\n  x:\n    in: {role: dialog, name: A}\n    click: {role: button, name: B}\n"
    assert {:ok, _} = MapFile.parse(ok <> @good)

    bad = fn from, to -> ok |> String.replace(from, to) |> Kernel.<>(@good) |> errors() end
    assert bad.("name: B", "name: {param: p}") =~ "dismiss x: click: name must be a fixed string"
    assert bad.("role: dialog", "role: button") =~ "dismiss x: in: role must be one of dialog"
    assert bad.("role: button", "role: textbox") =~ "dismiss x: click: role must be one of link"
    assert bad.("    click: {role: button, name: B}\n", "") =~ "dismiss x: click is missing"

    assert bad.(
             "click: {role: button, name: B}",
             "click: {role: button, name: B}\n    commit: true"
           ) =~ ~s(unknown key "commit")
  end

  test "a select chooses a fixed option, or a param limited by an enum" do
    sel = fn option, params ->
      with_line(
        "click: {role: link, name: Go}",
        "#{params}select: {role: combobox, name: Size, option: #{option}}"
      )
    end

    assert {:ok, %{actions: %{"go" => %{steps: [%{op: "select", option: "Large"}]}}}} =
             MapFile.parse(sel.("Large", ""))

    enum = "params: {size: {type: string, max_length: 9, enum: [S, L]}}\n    "
    assert {:ok, _} = MapFile.parse(sel.("{param: size}", enum))
    free = "params: {size: {type: string, max_length: 9}}\n    "

    assert errors(sel.("{param: size}", free)) =~
             "param size chooses an option, so it needs an enum"

    assert errors(
             with_line(
               "click: {role: link, name: Go}",
               "select: {role: button, name: Size, option: L}"
             )
           ) =~ "role must be one of combobox, listbox"

    assert errors(
             with_line("click: {role: link, name: Go}", "select: {role: combobox, name: Size}")
           ) =~ "option must be a string"
  end

  test "an element can be inside a frame named by its title" do
    assert {:ok, map} = MapFile.parse(with_line("name: Go}", "name: Go, frame: Chat}"))
    assert map.frames == ["Chat"]
    assert [%{frame: "Chat"}] = map.actions["go"].steps

    assert errors(with_line("name: Go}", "name: Go, frame: 3}")) =~
             "frame must be the frame's title"

    assert {:ok, portal} = MapFile.load("test/support/fixture_portal.yaml")
    assert portal.frames == ["Feedback", "Privacy choices"]
  end

  test "a dismissal's button cannot name another frame than its container" do
    d =
      "dismiss:\n  x:\n    in: {role: dialog, name: A, frame: F}\n    click: {role: button, name: B, frame: G}\n"

    assert errors(d <> @good) =~ ~s(dismiss x: click: unknown key "frame")
  end

  test "a thing to click that has no role can be found by its exact text" do
    assert {:ok, %{actions: %{"go" => %{steps: [%{op: "click", text: "Go", role: nil}]}}}} =
             MapFile.parse(with_line("click: {role: link, name: Go}", "click: {text: Go}"))

    assert errors(with_line("click: {role: link, name: Go}", "click: {text: Go, role: link}")) =~
             ~s(unknown key "role")

    assert errors(with_line("click: {role: link, name: Go}", "fill: {text: Go, value: x}")) =~
             "text cannot find this kind of element"
  end

  test "a login is a path to start signing in at, and nothing else" do
    assert {:ok, %{login: "/in"}} = MapFile.parse("login: {start: /in}\n" <> @good)
    assert {:ok, %{login: nil}} = MapFile.parse(@good)

    assert errors("login: {start: https://elsewhere.example/in}\n" <> @good) =~
             "login must be {start: </path>}"

    assert errors("login: {start: /in, password: hunter2}\n" <> @good) =~
             "login must be {start: </path>}"
  end

  test "a date param has optional bounds and nothing else, and is only a fill's value" do
    date = fn spec, step ->
      with_line("click: {role: link, name: Go}", "params: {day: #{spec}}\n    #{step}")
    end

    fill = "fill: {role: textbox, name: Due, value: {param: day}}"

    assert {:ok, %{actions: %{"go" => %{params: %{"day" => day}, steps: [step]}}}} =
             MapFile.parse(date.("{type: date, min: 2027-01-01, max: 2027-12-31}", fill))

    assert %{type: :date, min: ~D[2027-01-01], max: ~D[2027-12-31]} = day
    assert %{op: "fill", value: {:param, "day"}, date: true} = step

    assert {:ok, %{actions: %{"go" => %{params: %{"day" => %{min: nil, max: nil}}}}}} =
             MapFile.parse(date.("{type: date}", fill))

    assert errors(date.("{type: date, min: 01/02/2027}", fill)) =~
             "param day: min must be a date written as YYYY-MM-DD"

    assert errors(date.("{type: date, max: 2027-02-30}", fill)) =~ "param day: max must be a date"

    assert errors(date.("{type: date, min: 2027-06-01, max: 2027-01-01}", fill)) =~
             "min is after max"

    assert errors(date.("{type: date, max_length: 10}", fill)) =~ ~s(unknown key "max_length")

    assert errors(date.("{type: datetime, max_length: 10}", fill)) =~
             "type must be string or date"

    assert errors(date.("{type: date}", "click: {role: link, name: {param: day}}")) =~
             "param day is a date, so it can only be the value of a fill"

    assert errors(
             date.("{type: date}", "select: {role: combobox, name: D, option: {param: day}}")
           ) =~ "param day is a date, so it can only be the value of a fill"

    # A string param's fill is not marked as a date.
    assert {:ok, %{actions: %{"go" => %{steps: [text]}}}} =
             MapFile.parse(date.("{type: string, max_length: 10}", fill))

    assert text.date == nil
  end

  test "a fill can say how the site writes a date" do
    fill = fn format, type ->
      with_line(
        "click: {role: link, name: Go}",
        "params: {day: {type: #{type}}}\n    fill: {role: textbox, name: Due, value: {param: day}, format: #{format}}"
      )
    end

    assert {:ok, %{actions: %{"go" => %{steps: [step]}}}} =
             MapFile.parse(fill.("MM/dd/yyyy", "date"))

    assert step.date == nil
    assert Aperture.DateFormat.render(step.format, ~D[2027-03-09]) == "03/09/2027"

    assert errors(fill.("MM/yyyy", "date")) =~
             "format must have a day, a month, a year, and no other part"

    assert errors(fill.("DD/MM/YYYY", "date")) =~ ~s(format does not know "DD")

    assert errors(fill.("MM/dd/yyyy", "string, max_length: 10")) =~
             "a fill with a format needs a date param as its value"

    assert errors(
             with_line(
               "click: {role: link, name: Go}",
               "click: {role: link, name: Go, format: d}"
             )
           ) =~ ~s(unknown key "format")
  end

  test "a calendar the page draws, and a pick in it" do
    calendar = """
    calendars:
      cal:
        in: {role: dialog, name: Choose date}
        month: {role: heading, format: MMMM yyyy}
        next: {role: button, name: Next}
        previous: {role: button, name: Back}
        day: {role: gridcell, format: "EEEE, MMMM do, yyyy"}
    """

    pick = "params: {day: {type: date}}\n    pick: {calendar: cal, date: {param: day}}"
    good = calendar <> with_line("click: {role: link, name: Go}", pick)

    assert {:ok, map} = MapFile.parse(good)
    assert [%{op: "pick", calendar: "cal", date: {:param, "day"}}] = map.actions["go"].steps
    assert %{within: %{role: "dialog"}, next: %{name: "Next"}} = map.calendars["cal"]

    assert Aperture.DateFormat.render(map.calendars["cal"].month.format, ~D[2027-03-09]) ==
             "March 2027"

    assert {:ok, %{calendars: %{}}} = MapFile.parse(@good)

    bad = fn from, to -> good |> String.replace(from, to) |> errors() end

    assert bad.("format: MMMM yyyy", "format: MMMM d yyyy") =~
             "calendar cal: month: format must have a month, a year, and no other part"

    assert bad.(~s(format: "EEEE, MMMM do, yyyy"), "format: MMMM yyyy") =~
             "calendar cal: day: format must have a day"

    assert bad.("role: gridcell", "role: textbox") =~ "calendar cal: day: role must be one of"

    assert bad.("role: heading, format", "role: heading, name: X, format") =~
             ~s(unknown key "name")

    assert bad.("    previous: {role: button, name: Back}\n", "") =~
             "calendar cal: previous is missing"

    assert bad.("name: Next}", "name: Next, frame: F}") =~
             ~s(calendar cal: next: unknown key "frame")

    assert bad.("calendar: cal,", "calendar: other,") =~ ~s(calendar "other" is not defined)
    assert bad.("calendar: cal,", "calendar: other,") =~ "calendar cal is not used by any action"
    assert bad.("{type: date}", "{type: string, max_length: 10}") =~ "date must be a date param"
    assert bad.("date: {param: day}", "date: 2027-03-09") =~ "a pick is {calendar: <calendar>"

    assert bad.("date: {param: day}}", "date: {param: day}, selector: x}") =~
             "a pick is {calendar:"
  end

  test "all errors are reported together" do
    assert {:error, errors} = MapFile.parse("aperture_map: 2\napp: 3\n")
    assert length(errors) >= 5
  end
end
