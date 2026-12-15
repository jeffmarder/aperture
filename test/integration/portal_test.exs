defmodule Aperture.Integration.PortalTest do
  @moduledoc "The broker gets a cookie banner and two dialogs out of the way by itself, and clicks nothing else."
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixturePortal.Store

  @moduletag :integration
  @moduletag timeout: 120_000

  defp dismissals do
    ".local/audit.jsonl"
    |> File.read!()
    |> String.split("\n", trim: true)
    |> Enum.map(&Jason.decode!/1)
    |> Enum.filter(&is_map_key(&1, "dismiss"))
  end

  test "dismissals are run by the broker, inside their container only, and recorded" do
    start("test/support/fixture_portal.yaml")
    before = length(dismissals())
    Store.reset()
    Aperture.Session.reset()
    c = connect()

    # A dismissal is not a tool.
    assert tools(c) == ~w(look mark_as_read)
    for name <- ~w(cookies newsletter survey dismiss), do: assert({:error, _} = call(c, name))

    # The banner was there when the page loaded. The page has two "Reject all" buttons; only the
    # one inside the banner was clicked.
    assert Store.get() == ["cookies_rejected"]

    # The newsletter dialog opens 400 ms after the page and covers it. The action is called
    # without a look first; the survey dialog opens after it.
    Process.sleep(700)
    assert {:ok, %{"state" => "done", "page" => page}} = call(c, "mark_as_read")
    refute page =~ "Quick survey"
    refute page =~ "Newsletter"

    assert Store.get() == ~w(cookies_rejected newsletter_declined read survey_closed)

    assert [
             %{"dismiss" => "cookies", "ok" => true},
             %{"dismiss" => "newsletter", "ok" => true},
             %{"dismiss" => "survey", "ok" => true}
           ] = Enum.drop(dismissals(), before) |> Enum.take(-3)
  end
end
