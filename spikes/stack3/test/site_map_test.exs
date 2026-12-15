defmodule ApertureSpike.SiteMapTest do
  use ExUnit.Case, async: true
  alias ApertureSpike.{MapFile, SiteMap}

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

  test "a URL is recognised by origin and path; anything else is unknown", %{map: map} do
    assert SiteMap.recognise(map, "http://127.0.0.1:1/a") == "a"
    assert SiteMap.recognise(map, "http://127.0.0.1:1/a/x") == "unknown"
    assert SiteMap.recognise(map, "http://127.0.0.1:2/a") == "unknown"
    assert SiteMap.recognise(map, "https://127.0.0.1:1/a") == "unknown"
    assert SiteMap.recognise(map, "http://evil.example/a") == "unknown"
    assert SiteMap.recognise(map, nil) == "unknown"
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

  test "a commit action is refused even where it is exposed", %{map: map} do
    assert {:refuse, why} = SiteMap.check(map, "a", "pay", %{})
    assert why =~ "waits for a person"
  end

  test "arguments are checked against the map", %{map: map} do
    assert :ok = SiteMap.check(map, "a", "open", %{"name" => "abc"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => 5})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "abcdef"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "AB"})
    assert {:refuse, _} = SiteMap.check(map, "a", "open", %{"name" => "abc", "url" => "x"})
  end

  test "the hand's command carries the argument, and nothing the map did not name", %{map: map} do
    assert SiteMap.command(map.actions["open"], %{"name" => "abc"}) == %{
             op: "click",
             role: "link",
             name: "abc"
           }
  end
end
