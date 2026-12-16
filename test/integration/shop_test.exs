defmodule Aperture.Integration.ShopTest do
  @moduledoc "The broker over MCP, with a real browser, against the fixture shop. One test: the steps depend on each other."
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixtureShop.Store

  @moduletag :integration
  @moduletag timeout: 120_000

  @all ~w(add_to_cart back_to_catalog look open_cart open_item)

  test "a call with a missing, extra or wrongly typed argument is refused by the broker and recorded" do
    start("test/support/fixture_shop.yaml")
    Store.reset()
    c = connect()

    # The MCP library used to answer these itself, and the audit log never heard of them.
    assert {:error, "name must be a non-empty string"} = call(c, "open_item")

    assert %{"action" => "open_item", "args" => %{}, "refused" => "name must be" <> _} =
             last_audit()

    assert {:error, "unknown argument: colour"} =
             call(c, "open_item", %{name: "Teapot", colour: "red"})

    assert %{"action" => "open_item", "args" => %{"colour" => "red"}, "refused" => _} =
             last_audit()

    assert {:error, "name must be a non-empty string"} = call(c, "open_item", %{name: 7})
    assert %{"action" => "open_item", "args" => %{"name" => 7}, "refused" => _} = last_audit()

    # A name that is no tool at all is answered by the library, and recorded here all the same.
    assert {:error, _} = call(c, "place_order", %{confirm: "yes"})

    assert %{
             "action" => "place_order",
             "args" => %{"confirm" => "yes"},
             "from" => "catalog",
             "refused" => "there is no action called place_order"
           } =
             last_audit()

    assert {:ok, %{"state" => "catalog"}} = call(c, "look")
  end

  test "a mapped task works; everything else is refused or does not exist" do
    start("test/support/fixture_shop.yaml")
    Store.reset()
    c = connect()

    assert tools(c) == @all
    assert {:ok, %{"state" => "catalog"}} = call(c, "look")

    # Listed, and refused on a page that does not expose it. The refusal is recorded.
    assert {:error, why} = call(c, "add_to_cart")
    assert why =~ "not available on this page (catalog)"
    assert %{"action" => "add_to_cart", "from" => "catalog", "refused" => _} = last_audit()

    assert {:error, long} = call(c, "open_item", %{name: String.duplicate("x", 81)})
    assert long =~ "longer than 80"

    assert {:ok, %{"state" => "item"}} = call(c, "open_item", %{name: "Oat Milk, 12-pack"})
    assert tools(c) == @all
    assert {:ok, _} = call(c, "add_to_cart")

    assert %{
             "action" => "add_to_cart",
             "ok" => true,
             "steps_done" => 1,
             "run" => run,
             "url" => url
           } =
             last_audit()

    assert run =~ ~r/^\d+-[0-9a-f]{6}$/
    assert url == "http://127.0.0.1:4748/shop/item/oat-milk"

    # Not in the map: not a tool. The shop has a "Place Order" button all the same.
    for name <- ~w(place_order click goto fill evaluate), do: assert({:error, _} = call(c, name))

    assert Store.get() == %{cart: ["oat-milk"], ordered: false}
  end
end
