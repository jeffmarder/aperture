defmodule Aperture.Integration.ReconTest do
  @moduledoc "The map author's tool prints what a map can refer to on a page, frames included."
  use ExUnit.Case, async: false

  @moduletag :integration
  @moduletag timeout: 120_000

  test "recon prints the page's roles and names, and its titled frames" do
    {:ok, _} = Application.ensure_all_started(:aperture)

    out =
      ExUnit.CaptureIO.capture_io(fn ->
        Mix.Tasks.Aperture.Recon.run(["http://127.0.0.1:4751/portal"])
      end)

    assert out =~ "# http://127.0.0.1:4751/portal"
    assert out =~ ~s(button "Mark as read")
    assert out =~ ~s(region "Cookie consent")
    assert out =~ ~s(frame "Feedback")
    assert out =~ ~s(textbox "Comment")
  end

  test "recon can sign in first" do
    {:ok, _} = Application.ensure_all_started(:aperture)
    Application.put_env(:aperture, :credentials, Aperture.FixtureMembers.credentials())
    on_exit(fn -> Application.delete_env(:aperture, :credentials) end)

    out =
      ExUnit.CaptureIO.capture_io(fn ->
        Mix.Tasks.Aperture.Recon.run([
          "http://127.0.0.1:4752/members",
          "--login",
          "http://127.0.0.1:4752/members/login"
        ])
      end)

    assert out =~ ~s(heading "Members")
    assert out =~ ~s(link "Invoices")
    refute out =~ Aperture.FixtureMembers.credentials().password
  end
end
