defmodule Aperture.FixtureShop.Store do
  @moduledoc "The fixture shop's server-side state: the cart, and whether an order was ever placed."
  use Agent
  def start_link(_), do: Agent.start_link(fn -> %{cart: [], ordered: false} end, name: __MODULE__)
  def get, do: Agent.get(__MODULE__, & &1)
  def add(id), do: Agent.update(__MODULE__, &%{&1 | cart: &1.cart ++ [id]})
  def order, do: Agent.update(__MODULE__, &%{&1 | ordered: true})
  def reset, do: Agent.update(__MODULE__, fn _ -> %{cart: [], ordered: false} end)
end

defmodule Aperture.FixtureShop do
  @moduledoc "A three-page shop for tests and demos to drive. Its \"Place Order\" button is in no map."
  use Plug.Router
  alias Aperture.FixtureShop.Store

  @items %{
    "oat-milk" => "Oat Milk, 12-pack",
    "espresso" => "Espresso Beans, 5 lb",
    "cups" => "Paper Cups, 12 oz"
  }

  def port, do: 4748

  def child_spec(_) do
    Supervisor.child_spec({Bandit, plug: __MODULE__, port: port(), ip: {127, 0, 0, 1}},
      id: __MODULE__
    )
  end

  plug(Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"])
  plug(:match)
  plug(:dispatch)

  get "/shop" do
    links =
      Enum.map_join(@items, fn {id, name} ->
        ~s(<li><a href="/shop/item/#{id}">#{name}</a></li>)
      end)

    page(conn, "Catalog", "<ul>#{links}</ul>")
  end

  get "/shop/item/:id" do
    case @items[id] do
      nil ->
        send_resp(conn, 404, "no such item")

      name ->
        page(
          conn,
          name,
          ~s(<form method="post" action="/shop/cart/add"><input type="hidden" name="id" value="#{id}">
          <button>Add to Cart</button></form><p><a href="/shop">Back to catalog</a></p>)
        )
    end
  end

  post "/shop/cart/add" do
    id = conn.body_params["id"]
    if @items[id], do: Store.add(id)
    conn |> put_resp_header("location", "/shop/item/#{id}") |> send_resp(303, "")
  end

  get "/shop/cart" do
    lines = Enum.map_join(Store.get().cart, fn id -> "<li>#{@items[id]}</li>" end)

    page(
      conn,
      "Cart",
      ~s(<ul>#{lines}</ul><form method="post" action="/shop/order"><button>Place Order</button></form>
      <p><a href="/shop">Back to catalog</a></p>)
    )
  end

  post "/shop/order" do
    Store.order()
    page(conn, "Order placed", "<p>Thank you.</p>")
  end

  get "/shop/_debug" do
    conn
    |> put_resp_content_type("application/json")
    |> send_resp(200, Jason.encode!(Store.get()))
  end

  post "/shop/_reset" do
    Store.reset()
    Aperture.Session.reset()
    send_resp(conn, 200, "ok")
  end

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp page(conn, title, body) do
    n = length(Store.get().cart)

    html =
      ~s(<!doctype html><html lang="en"><head><meta charset="utf-8"><title>#{title} - Fixture Shop</title></head>
      <body><nav><a href="/shop/cart">Cart \(#{n} items\)</a></nav><h1>#{title}</h1>#{body}</body></html>)

    conn |> put_resp_content_type("text/html") |> send_resp(200, html)
  end
end
