defmodule Aperture.Integration.PortalTest do
  @moduledoc "The broker gets a cookie banner and three dialogs out of the way by itself, clicks nothing else, and reaches into frames the map names."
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
    assert tools(c) == ~w(look mark_as_read send_feedback)

    for name <- ~w(cookies newsletter privacy survey dismiss),
        do: assert({:error, _} = call(c, name))

    # The banner and the privacy frame were there when the page loaded. The page has two
    # "Reject all" buttons; only the one inside the banner was clicked. The privacy dialog is in a
    # frame from another origin. What the agent is shown includes the feedback frame.
    assert {:ok, %{"state" => "inbox", "page" => page}} = call(c, "look")
    assert ~w(cookies_rejected privacy_decline) -- Store.get() == []
    assert page =~ ~s(frame "Feedback")
    assert page =~ ~s(textbox "Comment")
    refute page =~ "Privacy choices"

    # The newsletter dialog opens 400 ms after the page and covers it. An action in a frame is
    # called without a look first.
    Process.sleep(700)

    assert {:ok, %{"page" => sent}} =
             call(c, "send_feedback", %{comment: "More oat milk, please."})

    assert sent =~ "Thanks for your comment."

    # The survey dialog opens after this action.
    assert {:ok, %{"state" => "done", "page" => page}} = call(c, "mark_as_read")
    refute page =~ "Quick survey"
    refute page =~ "Newsletter"

    # Everything that was clicked, and nothing else: no "Accept all", no "Agree", no "Subscribe",
    # and not the other "Reject all".
    assert Enum.sort(Store.get()) ==
             Enum.sort(
               ~w(cookies_rejected privacy_decline newsletter_declined read survey_closed) ++
                 ["feedback:More oat milk, please."]
             )

    assert Enum.take(Store.get(), -2) == ~w(read survey_closed)

    done = Enum.drop(dismissals(), before)
    assert Enum.all?(done, & &1["ok"])

    assert done |> Enum.map(& &1["dismiss"]) |> Enum.sort() ==
             ~w(cookies newsletter privacy survey)
  end
end
