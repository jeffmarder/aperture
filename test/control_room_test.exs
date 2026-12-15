defmodule Aperture.ControlRoomTest do
  use ExUnit.Case, async: true
  import Plug.Test
  alias Aperture.ControlRoom

  setup_all do
    ControlRoom.init_token()
    :ok
  end

  defp request(method, path, body \\ nil) do
    conn(method, path, body)
    |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")
    |> ControlRoom.call(ControlRoom.init([]))
  end

  # These never reach the session: the token is checked first.
  test "nothing is served without the token" do
    assert request(:get, "/").status == 403
    assert request(:get, "/?t=wrong").status == 403
    assert request(:post, "/decide", "id=x&decision=approve").status == 403
    assert request(:post, "/decide", "t=wrong&id=x&decision=approve").status == 403
  end

  test "a decision must be approve or refuse" do
    assert request(:post, "/decide", "t=#{ControlRoom.token()}&id=x&decision=maybe").status == 400
  end

  test "the page says what the agent can do, what is held, and what happened; all of it escaped" do
    {:ok, map} = Aperture.MapFile.load("test/support/fixture_desk.yaml")
    info = %{run: "r1", state: "ticket", url: "http://127.0.0.1:4749/desk", frames: nil}

    held = %{
      id: "h1",
      action: "delete_ticket",
      args: %{"note" => "<script>alert(1)</script>"},
      from: "ticket",
      since: "2026-12-15T10:00:00Z",
      expires: "2026-12-15T10:10:00Z",
      page: "- heading \"Ticket #1\" <b>"
    }

    entries = [
      %{
        "ts" => "2026-12-15T10:00:00.000Z",
        "action" => "new_ticket",
        "args" => %{},
        "ok" => true,
        "to" => "form"
      },
      %{
        "ts" => "2026-12-15T10:00:01.000Z",
        "action" => "open_ticket",
        "args" => %{"title" => "<i>x"},
        "refused" => "no"
      },
      %{"ts" => "2026-12-15T10:00:02.000Z", "dismiss" => "cookies", "ok" => true}
    ]

    html = ControlRoom.page(info, held, map, entries)
    assert html =~ "Waiting for you: delete_ticket"
    assert html =~ "held for a person each time"
    assert html =~ "The screencast is off."
    assert html =~ "done, now on form"
    assert html =~ "refused: no"
    assert html =~ "dismissed cookies"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert(1)"
    refute html =~ "<i>x"
    refute html =~ "<b>"
  end
end
