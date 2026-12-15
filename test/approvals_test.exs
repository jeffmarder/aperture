defmodule Aperture.ApprovalsTest do
  use ExUnit.Case, async: true
  import Plug.Test
  alias Aperture.Approvals

  setup_all do
    Approvals.init_token()
    :ok
  end

  defp request(method, path, body \\ nil) do
    conn(method, path, body)
    |> Plug.Conn.put_req_header("content-type", "application/x-www-form-urlencoded")
    |> Approvals.call(Approvals.init([]))
  end

  # These never reach the session: the token is checked first.
  test "nothing is served without the token" do
    assert request(:get, "/").status == 403
    assert request(:get, "/?t=wrong").status == 403
    assert request(:post, "/decide", "id=x&decision=approve").status == 403
    assert request(:post, "/decide", "t=wrong&id=x&decision=approve").status == 403
  end

  test "a decision must be approve or refuse" do
    assert request(:post, "/decide", "t=#{Approvals.token()}&id=x&decision=maybe").status == 400
  end
end
