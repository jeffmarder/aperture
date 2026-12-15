defmodule ApertureSpike.SiteMap do
  @moduledoc """
  The map of one app surface, as plain data: recognisable states, the affordances each state
  exposes, and how the hand performs each affordance. Nothing outside this map can be done.
  (In the real thing this is a YAML/JSON file; here it is inline.)
  """

  def map do
    %{
      app: "fixture-shop",
      start: "/shop",
      states: %{
        "catalog" => %{url: ~r{/shop$}, affordances: ~w(open_item open_cart)},
        "item" => %{
          url: ~r{/shop/item/[a-z-]+$},
          affordances: ~w(add_to_cart back_to_catalog open_cart)
        },
        "cart" => %{url: ~r{/shop/cart$}, affordances: ~w(back_to_catalog)}
      },
      affordances: %{
        "open_item" => %{
          description: "Open a product's page from the catalog, by its exact name as shown.",
          params: %{name: {:required, :string}},
          act: %{op: "click", role: "link", name: {:param, :name}}
        },
        "add_to_cart" => %{
          description: "Add one of the product on this page to the cart.",
          params: %{},
          act: %{op: "click", role: "button", name: "Add to Cart"}
        },
        "back_to_catalog" => %{
          description: "Go back to the catalog.",
          params: %{},
          act: %{op: "click", role: "link", name: "Back to catalog"}
        },
        "open_cart" => %{
          description: "Open the cart page.",
          params: %{},
          act: %{op: "click", role: "link", name_re: "^Cart \\("}
        }
      }
    }
  end

  @doc "The state a URL belongs to, or \"unknown\" (which exposes nothing: fail closed)."
  def recognise(url) do
    path = URI.parse(url || "").path || ""

    Enum.find_value(map().states, "unknown", fn {name, %{url: re}} ->
      if Regex.match?(re, path), do: name
    end)
  end

  def affordances_in("unknown"), do: []
  def affordances_in(state), do: map().states[state].affordances
end
