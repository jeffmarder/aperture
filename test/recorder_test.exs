defmodule Aperture.RecorderTest do
  use ExUnit.Case, async: true
  alias Aperture.{MapFile, Recorder}

  @shop "http://127.0.0.1:4748"

  defp click(role, name, on, to),
    do: %{
      "kind" => "click",
      "role" => role,
      "name" => name,
      "url" => @shop <> on,
      "after" => to && @shop <> to
    }

  test "a recording becomes a map that validates, with a page for each address and an action for each thing done" do
    recording = %{
      "start" => @shop <> "/shop",
      "events" => [
        click("link", "Teapot", "/shop", "/shop/item/teapot"),
        %{
          "kind" => "click",
          "text" => "Add to Cart",
          "seen_role" => "paragraph",
          "url" => @shop <> "/shop/item/teapot",
          "after" => @shop <> "/shop/item/teapot"
        },
        click("link", "Back to catalog", "/shop/item/teapot", "/shop"),
        click("link", "Cart (1)", "/shop", "/shop/cart"),
        # Done again, from another page: the same action, on both pages.
        click("link", "Back to catalog", "/shop/cart", "/shop")
      ]
    }

    {yaml, notes} = Recorder.draft(recording, "shop")
    assert notes == []
    assert {:ok, map} = MapFile.parse(yaml)
    assert map.app == "shop"
    assert map.origin == @shop
    assert map.start == "/shop"

    assert Map.keys(map.states) |> Enum.sort() == ~w(shop shop_cart shop_item_teapot)
    assert map.states["shop"].actions |> Enum.sort() == ~w(cart_1 teapot)

    assert map.states["shop_item_teapot"].actions |> Enum.sort() ==
             ~w(add_to_cart back_to_catalog)

    assert map.states["shop_cart"].actions == ~w(back_to_catalog)

    assert Map.keys(map.actions) |> Enum.sort() == ~w(add_to_cart back_to_catalog cart_1 teapot)
    assert map.actions["teapot"].leads_to == ["shop_item_teapot"]
    assert map.actions["back_to_catalog"].leads_to == ["shop"]
    refute map.actions["teapot"].commit

    # A page's address is matched whole, and literally.
    assert yaml =~ ~S|url: "^/shop/item/teapot$"|
    assert yaml =~ ~S|click: {text: "Add to Cart"}|
    assert yaml =~ ~S|click: {role: link, name: "Cart (1)"}|
    assert yaml =~ "# This name has a number in it. If it changes, use name_matches.\n  cart_1:"
    assert yaml =~ "mark with `commit: true` every action that cannot be undone"

    # The draft finds the same states as a map written by hand would.
    assert [{"shop_cart", []}] = Aperture.SiteMap.candidates(map, @shop <> "/shop/cart")
    assert [] = Aperture.SiteMap.candidates(map, @shop <> "/shop/item/mug")
    assert :ok = Aperture.SiteMap.check(map, "shop", "teapot", %{})
  end

  test "fields take a value, dropdowns take one of their options, and a frame is named" do
    recording = %{
      "start" => "https://desk.example/desk",
      "events" => [
        %{
          "kind" => "fill",
          "role" => "textbox",
          "name" => "Subject",
          "url" => "https://desk.example/desk"
        },
        %{
          "kind" => "fill",
          "role" => "searchbox",
          "name" => "Search tickets",
          "url" => "https://desk.example/desk"
        },
        %{
          "kind" => "select",
          "role" => "combobox",
          "name" => "Priority",
          "options" => ["Low", "Normal", "High"],
          "url" => "https://desk.example/desk"
        },
        %{
          "kind" => "click",
          "role" => "button",
          "name" => "Decline",
          "frame" => "Privacy choices",
          "url" => "https://desk.example/desk",
          "after" => "https://desk.example/desk"
        }
      ]
    }

    {yaml, []} = Recorder.draft(recording)
    assert {:ok, map} = MapFile.parse(yaml)
    assert map.app == "desk_example"
    assert map.origin == "https://desk.example"

    assert Map.keys(map.actions) |> Enum.sort() ==
             ~w(choose_priority decline fill_search_tickets fill_subject)

    assert %{"value" => %{type: :string, max_length: 200}} = map.actions["fill_subject"].params

    assert %{"option" => %{enum: ["Low", "Normal", "High"], max_length: 6}} =
             map.actions["choose_priority"].params

    assert yaml =~ ~S|fill: {role: textbox, name: "Subject", value: {param: value}}|
    assert yaml =~ ~S|select: {role: combobox, name: "Priority", option: {param: option}}|
    assert yaml =~ ~S|click: {role: button, name: "Decline", frame: "Privacy choices"}|

    assert :ok = Aperture.SiteMap.check(map, "desk", "choose_priority", %{"option" => "High"})

    assert {:refuse, _} =
             Aperture.SiteMap.check(map, "desk", "choose_priority", %{"option" => "Urgent"})
  end

  test "what cannot be used is left out and listed with the reason" do
    recording = %{
      "start" => @shop <> "/shop",
      "events" => [
        %{
          "kind" => "click",
          "problem" => "2 elements are a button named \"Remove\"; a map needs exactly one",
          "seen_role" => "button",
          "seen_name" => "Remove",
          "url" => @shop <> "/shop"
        },
        %{
          "kind" => "click",
          "role" => "heading",
          "name" => "Catalog",
          "url" => @shop <> "/shop",
          "after" => @shop <> "/shop"
        },
        %{
          "kind" => "click",
          "role" => "link",
          "name" => "Partner",
          "url" => "https://elsewhere.example/x",
          "after" => "https://elsewhere.example/x"
        },
        %{
          "kind" => "select",
          "role" => "combobox",
          "name" => "Empty",
          "options" => [],
          "url" => @shop <> "/shop"
        },
        %{"kind" => "error", "problem" => "the page went away"},
        click("link", "Teapot", "/shop", "/shop/item/teapot")
      ]
    }

    {yaml, notes} = Recorder.draft(recording)
    assert {:ok, map} = MapFile.parse(yaml)
    assert Map.keys(map.actions) == ["teapot"]

    assert notes == [
             ~s(click the button "Remove" on /shop: 2 elements are a button named "Remove"; a map needs exactly one.),
             ~s(click the heading "Catalog" on /shop: a map cannot click a heading.),
             ~s(click the link "Partner" on /x: it is on https://elsewhere.example, and a map covers one origin.),
             ~s(select the combobox "Empty" on /shop: a map cannot select a combobox.),
             "error a thing with no name: the page went away."
           ]

    assert yaml =~ "# Recorded, but not in the map:\n#   - click the button \"Remove\" on /shop"
  end

  test "names are always ones the format takes, whatever the site calls things" do
    recording = %{
      "start" => "http://localhost:8080/",
      "events" => [
        %{
          "kind" => "click",
          "role" => "button",
          "name" => "→",
          "url" => "http://localhost:8080/",
          "after" => "http://localhost:8080/"
        },
        %{
          "kind" => "click",
          "role" => "button",
          "name" => "2 items",
          "url" => "http://localhost:8080/",
          "after" => "http://localhost:8080/"
        },
        %{
          "kind" => "click",
          "role" => "button",
          "name" => "Look",
          "url" => "http://localhost:8080/",
          "after" => "http://localhost:8080/"
        },
        %{
          "kind" => "click",
          "role" => "link",
          "name" => "Look",
          "url" => "http://localhost:8080/",
          "after" => "http://localhost:8080/"
        },
        %{
          "kind" => "click",
          "role" => "button",
          "name" => String.duplicate("Very long name ", 10) <> "with \"quotes\": and #yaml",
          "url" => "http://localhost:8080/",
          "after" => "http://localhost:8080/"
        }
      ]
    }

    {yaml, []} = Recorder.draft(recording)
    assert {:ok, map} = MapFile.parse(yaml)
    assert map.origin == "http://localhost:8080"
    assert Map.keys(map.states) == ["home"]
    names = Map.keys(map.actions)
    assert length(names) == 5
    assert "click" in names
    assert "click_2_items" in names
    # "look" is the broker's own tool, so neither thing called Look takes that name.
    assert "look_2" in names and "look_3" in names
    refute "look" in names
    assert Enum.all?(names, &Regex.match?(~r/^[a-z][a-z0-9_]{0,39}$/, &1))
  end

  test "a recording with nothing usable is not a map yet, for the one reason that it has no actions" do
    {yaml, []} = Recorder.draft(%{"start" => @shop <> "/shop", "events" => []})
    assert {:error, errors} = MapFile.parse(yaml)
    assert errors == ["actions must be a non-empty mapping"]
  end
end
