defmodule ApertureSpike.MapFileTest do
  use ExUnit.Case, async: true
  alias ApertureSpike.MapFile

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
    assert {:ok, map} = MapFile.load("maps/fixture-shop.yaml")
    assert Map.keys(map.actions) == ~w(add_to_cart back_to_catalog open_cart open_item)
    assert map.actions["open_item"].act.name == {:param, "name"}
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
    assert {:ok, %{actions: %{"go" => %{act: %{name: "no"}}}}} =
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

  test "all errors are reported together" do
    assert {:error, errors} = MapFile.parse("aperture_map: 2\napp: 3\n")
    assert length(errors) >= 5
  end
end
