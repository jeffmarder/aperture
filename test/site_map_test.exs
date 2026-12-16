defmodule Aperture.SiteMapTest do
  use ExUnit.Case, async: true
  alias Aperture.{MapFile, SiteMap}

  setup_all do
    {:ok, map} =
      MapFile.parse("""
      aperture_map: 1
      app: t
      origin: http://127.0.0.1:1
      start: /a
      states:
        a: {url: ^/a$, actions: [open, pay]}
        b: {url: ^/b$, actions: [back]}
      actions:
        open:
          description: Open.
          params:
            name: {type: string, max_length: 5, pattern: '^[a-z]+$'}
          click: {role: link, name: {param: name}}
        pay:
          description: Pay.
          commit: true
          click: {role: button, name: Pay}
        back:
          description: Back.
          click: {role: link, name: Back}
      """)

    {:ok, map: map}
  end

  test "a URL's candidate states are those on the map's origin whose path matches", %{map: map} do
    assert [{"a", []}] = SiteMap.candidates(map, "http://127.0.0.1:1/a")
    assert [] = SiteMap.candidates(map, "http://127.0.0.1:1/a/x")
    assert [] = SiteMap.candidates(map, "http://127.0.0.1:2/a")
    assert [] = SiteMap.candidates(map, "https://127.0.0.1:1/a")
    assert [] = SiteMap.candidates(map, "http://evil.example/a")
    assert [] = SiteMap.candidates(map, nil)
  end

  test "exactly one matching state is the state; none or several is unknown" do
    assert SiteMap.pick(["a"]) == "a"
    assert SiteMap.pick([]) == "unknown"
    assert SiteMap.pick(["a", "b"]) == "unknown"
  end

  test "states at one URL carry the elements that tell them apart" do
    {:ok, desk} = MapFile.load("test/support/fixture_desk.yaml")

    names =
      desk
      |> SiteMap.candidates("http://127.0.0.1:4749/desk")
      |> Enum.map(&elem(&1, 0))
      |> Enum.sort()

    assert names == ["form", "list", "ticket"]

    assert SiteMap.command(hd(desk.states["ticket"].has)) == %{
             role: "heading",
             name_re: "^Ticket #\\d+$"
           }
  end

  test "an unknown page exposes nothing", %{map: map} do
    assert SiteMap.actions_in(map, "unknown") == []
    assert {:refuse, _} = SiteMap.check(map, "unknown", "back", %{})
  end

  test "an action is allowed only on a page that exposes it", %{map: map} do
    assert :ok = SiteMap.check(map, "b", "back", %{})
    assert {:refuse, why} = SiteMap.check(map, "a", "back", %{})
    assert why =~ "not available on this page (a)"
    assert {:refuse, "there is no action called goto"} = SiteMap.check(map, "a", "goto", %{})
  end

  test "a commit action is held for a person where it is exposed, and refused elsewhere", %{
    map: map
  } do
    assert :hold = SiteMap.check(map, "a", "pay", %{})
    assert {:refuse, _} = SiteMap.check(map, "a", "pay", %{"extra" => "x"})
    assert {:refuse, _} = SiteMap.check(map, "b", "pay", %{})
  end

  test "arguments are checked against the map", %{map: map} do
    assert :ok = SiteMap.check(map, "a", "open", %{"name" => "abc"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => 5})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "abcdef"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "AB"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "abc", "url" => "x"})
  end

  test "a date argument is a real day, written one way, within the map's bounds" do
    {:ok, desk} = MapFile.load("test/support/fixture_desk.yaml")
    check = &SiteMap.check(desk, "ticket", "set_due_date", %{"due" => &1})

    assert :ok = check.("2027-01-01")
    assert :ok = check.("2028-06-30")
    assert {:refuse, "due must be on or after 2027-01-01"} = check.("2026-12-31")
    assert {:refuse, "due must be on or before 2028-06-30"} = check.("2028-07-01")

    for bad <- ["03/09/2027", "2027-02-30", "2027-3-9", "2027-03-09T10:00", "+2027-03-09", "", 5] do
      assert {:refuse, "due must be a date written as YYYY-MM-DD"} = check.(bad)
    end

    assert SiteMap.commands(desk.actions["set_due_date"], %{"due" => "2027-03-09"}) == [
             %{op: "fill", role: "textbox", name: "Due date", value: "2027-03-09", date: true},
             %{op: "click", role: "button", name: "Save due date"}
           ]
  end

  test "a date is written in the site's format before the driver sees it" do
    {:ok, desk} = MapFile.load("test/support/fixture_desk.yaml")

    assert SiteMap.commands(desk.actions["set_follow_up"], %{"day" => "2027-03-09"}) == [
             %{op: "fill", role: "textbox", name: "Follow-up date", value: "03/09/2027"},
             %{op: "click", role: "button", name: "Save follow-up"}
           ]
  end

  test "choosing a day in a calendar: the clicks to the month, a check, then the day" do
    {:ok, desk} = MapFile.load("test/support/fixture_desk.yaml")
    calendar = desk.calendars["follow_up"]
    within = %{role: "dialog", name: "Choose date"}

    assert SiteMap.commands(desk.actions["pick_follow_up"], %{"day" => "2027-03-02"}) == [
             %{op: "click", role: "button", name: "Open calendar"},
             %{op: "pick", calendar: "follow_up", date: "2027-03-02"},
             %{op: "click", role: "button", name: "Save follow-up"}
           ]

    assert SiteMap.month_shown(calendar) == %{
             op: "text",
             role: "heading",
             name_re: Aperture.DateFormat.pattern(calendar.month.format),
             within: within
           }

    next = %{op: "click", role: "button", name: "Next month", within: within}
    back = %{op: "click", role: "button", name: "Previous month", within: within}
    arrived = &%{op: "text", role: "heading", name: &1, within: within}
    day = &%{op: "click", role: "button", name: &1, enabled: true, within: within}

    assert SiteMap.pick(calendar, "2027-03-02", "January 2027") ==
             {:ok, [next, next, arrived.("March 2027"), day.("2")]}

    assert SiteMap.pick(calendar, "2026-11-30", "January 2027") ==
             {:ok, [back, back, arrived.("November 2026"), day.("30")]}

    assert SiteMap.pick(calendar, "2027-01-15", "January 2027") ==
             {:ok, [arrived.("January 2027"), day.("15")]}

    assert {:error, far} = SiteMap.pick(calendar, "2027-01-15", "January 2021")
    assert far =~ "more than 60 months"
    assert {:error, unread} = SiteMap.pick(calendar, "2027-01-15", "Enero 2027")
    assert unread =~ "the map's format does not fit"
  end

  test "the driver's commands carry the arguments, in order, and nothing the map did not name", %{
    map: map
  } do
    assert SiteMap.commands(map.actions["open"], %{"name" => "abc"}) == [
             %{op: "click", role: "link", name: "abc"}
           ]

    {:ok, desk} = MapFile.load("test/support/fixture_desk.yaml")

    assert SiteMap.commands(desk.actions["create_ticket"], %{
             "subject" => "S",
             "details" => "D",
             "priority" => "High"
           }) ==
             [
               %{op: "fill", role: "textbox", name: "Subject", value: "S"},
               %{op: "fill", role: "textbox", name: "Details", value: "D"},
               %{op: "select", role: "combobox", name: "Priority", option: "High"},
               %{op: "click", role: "button", name: "Create"}
             ]
  end
end
