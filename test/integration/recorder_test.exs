defmodule Aperture.Integration.RecorderTest do
  @moduledoc """
  The recorder end to end on the fixture shop: a walk through the site is recorded, the draft it
  gives is loaded as the broker's map, and an agent's calls work through it.
  """
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixtureShop.Store

  @moduletag :integration
  @moduletag timeout: 120_000

  @tag :tmp_dir
  test "a walk through the shop becomes a map the broker can run", %{tmp_dir: dir} do
    start("test/support/fixture_shop.yaml")
    Store.reset()

    steps = [
      %{role: "link", name: "Oat Milk, 12-pack"},
      %{text: "Add to Cart"},
      %{role: "link", name: "Back to catalog"},
      %{role: "link", name: "Cart (1 items)"},
      # On the page, and never to be in a map made for an agent. The author takes it out.
      %{role: "button", name: "Place Order"}
    ]

    node = System.find_executable("node")
    walk = Application.app_dir(:aperture, "priv/driver/record.walk.mjs")
    {out, 0} = System.cmd(node, [walk, "http://127.0.0.1:4748/shop", Jason.encode!(steps)])
    recording = out |> String.split("\n", trim: true) |> List.last() |> Jason.decode!()

    # The recorder really did those things: that is what a recording is.
    assert %{ordered: true} = Store.get()
    assert length(recording["events"]) == 5
    refute Enum.any?(recording["events"], & &1["problem"])

    {yaml, notes} = Aperture.Recorder.draft(recording)
    assert notes == []
    assert {:ok, map} = Aperture.MapFile.parse(yaml)

    assert Map.keys(map.actions) |> Enum.sort() ==
             ~w(add_to_cart back_to_catalog cart_1_items oat_milk_12_pack place_order)

    assert map.actions["oat_milk_12_pack"].leads_to == ["shop_item_oat_milk"]
    assert map.states["shop_cart"].actions == ["place_order"]

    # The author's part: the order button is not for the agent.
    yaml = String.replace(yaml, ~r/  place_order:\n(    .*\n)+/, "")
    yaml = String.replace(yaml, "actions: [place_order]", "actions: []")
    path = Path.join(dir, "recorded_shop.yaml")
    File.write!(path, yaml)

    Store.reset()
    start(path)
    c = connect()
    assert tools(c) == ~w(add_to_cart back_to_catalog cart_1_items look oat_milk_12_pack)
    assert {:ok, %{"state" => "shop"}} = call(c, "look")
    assert {:ok, %{"state" => "shop_item_oat_milk"}} = call(c, "oat_milk_12_pack")
    assert {:ok, _} = call(c, "add_to_cart")
    assert %{cart: [_one], ordered: false} = Store.get()
    assert {:ok, %{"state" => "shop"}} = call(c, "back_to_catalog")

    # A page the walk never reached is no state of the draft: nothing is offered there.
    assert {:error, why} = call(c, "add_to_cart")
    assert why =~ "not available on this page (shop)"
    assert {:error, _} = call(c, "place_order")
  end
end
