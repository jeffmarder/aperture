defmodule Aperture.Integration.DeskTest do
  @moduledoc """
  The broker over MCP, with a real browser, against the fixture desk: a single-page app where every
  screen is at one URL and arrives late. One test: the steps depend on each other.
  """
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixtureDesk.Store

  @moduletag :integration
  @moduletag timeout: 120_000

  test "states by page content, typing, steps, waiting for where an action leads" do
    start("test/support/fixture_desk.yaml")
    Store.reset()
    c = connect()
    # Two people at the control room: one who may decide, and one who may only watch.
    approver = sign_in(~w(approver))
    watcher = sign_in(~w(operator))

    assert tools(c) ==
             ~w(back_to_tickets cancel create_ticket delete_ticket look new_ticket open_ticket pick_follow_up search_tickets set_due_date set_follow_up)

    # Three states share one URL; the heading tells them apart.
    assert {:ok,
            %{"state" => "list", "available" => ["new_ticket", "search_tickets", "open_ticket"]}} =
             call(c, "look")

    assert {:error, why} =
             call(c, "create_ticket", %{subject: "S", details: "D", priority: "Low"})

    assert why =~ "not available on this page (list)"

    # The form is drawn 300 ms after the click; the reply waits for it.
    assert {:ok, %{"state" => "form"}} = call(c, "new_ticket")

    assert {:ok, %{"state" => "ticket", "page" => page}} =
             call(c, "create_ticket", %{
               subject: "Printer jam",
               details: "Tray 2, since Monday.",
               priority: "High"
             })

    assert page =~ "Ticket #1"
    assert page =~ "Tray 2, since Monday."
    assert page =~ "Priority: High"

    assert %{"action" => "create_ticket", "to" => "ticket", "ok" => true, "steps_done" => 4} =
             last_audit()

    assert [%{id: 1, subject: "Printer jam", details: "Tray 2, since Monday.", priority: "High"}] =
             Store.get().tickets

    # A date is refused before the browser is touched unless it is a real day, written one way,
    # within the map's bounds.
    assert {:error, format} = call(c, "set_due_date", %{due: "03/09/2027"})
    assert format =~ "due must be a date written as YYYY-MM-DD"
    assert {:error, unreal} = call(c, "set_due_date", %{due: "2027-02-30"})
    assert unreal =~ "due must be a date written as YYYY-MM-DD"
    assert {:error, early} = call(c, "set_due_date", %{due: "2026-12-31"})
    assert early =~ "due must be on or after 2027-01-01"
    assert %{"action" => "set_due_date", "refused" => _} = last_audit()

    # The map allows 2028; the page's own field does not. The broker stops before saving.
    assert {:error, limit} = call(c, "set_due_date", %{due: "2028-01-15"})
    assert limit =~ "set_due_date failed at step 1: the page does not accept this date"
    assert %{"action" => "set_due_date", "ok" => false, "steps_done" => 0} = last_audit()
    assert [%{due: nil}] = Store.get().tickets

    assert {:ok, %{"state" => "ticket", "page" => due}} =
             call(c, "set_due_date", %{due: "2027-03-09"})

    assert due =~ "Due: 2027-03-09"
    assert [%{due: "2027-03-09"}] = Store.get().tickets

    # This field is plain text and wants MM/DD/YYYY. The agent still gives the day one way; the
    # broker writes it the site's way.
    assert {:ok, %{"state" => "ticket", "page" => follow}} =
             call(c, "set_follow_up", %{day: "2027-04-01"})

    assert follow =~ "Follow-up: 04/01/2027"
    assert [%{follow_up: "04/01/2027"}] = Store.get().tickets
    assert %{"action" => "set_follow_up", "args" => %{"day" => "2027-04-01"}} = last_audit()

    # The page's calendar opens on January 2027 and disables Sundays. A day it does not offer is
    # not chosen, and nothing is saved.
    assert {:error, sunday} = call(c, "pick_follow_up", %{day: "2027-03-07"})

    assert sunday =~
             ~s(pick_follow_up failed at step 2: expected exactly one button named "7", found 0)

    assert %{"action" => "pick_follow_up", "ok" => false, "steps_done" => 1} = last_audit()
    assert [%{follow_up: "04/01/2027"}] = Store.get().tickets

    # Two months on. March shows the first days of April too, disabled: "2" is on the page twice,
    # and only the one that can be chosen counts.
    assert {:ok, %{"state" => "ticket", "page" => march}} =
             call(c, "pick_follow_up", %{day: "2027-03-02"})

    assert march =~ "Follow-up: 03/02/2027"
    refute march =~ "Choose date"
    assert %{"action" => "pick_follow_up", "ok" => true, "steps_done" => 3} = last_audit()

    # Two months back, across the year.
    assert {:ok, %{"page" => november}} = call(c, "pick_follow_up", %{day: "2026-11-30"})
    assert november =~ "Follow-up: 11/30/2026"
    assert [%{follow_up: "11/30/2026"}] = Store.get().tickets

    assert {:error, bounds} = call(c, "pick_follow_up", %{day: "2025-12-31"})
    assert bounds =~ "day must be on or after 2026-01-01"

    # A commit action is held. An approver refuses it in the control room: nothing is deleted.
    person = Task.async(fn -> decide_when_held(:refuse, 0, 200, approver) end)
    assert {:error, refused} = call(c, "delete_ticket")
    assert refused =~ "a person refused delete_ticket"
    assert %{action: "delete_ticket", from: "ticket"} = Task.await(person)
    by = approver.email
    assert %{"decision" => "refuse", "by" => ^by} = last_audit()
    assert %{deleted: []} = Store.get()

    assert {:ok, %{"state" => "list"}} = call(c, "back_to_tickets")
    assert {:ok, %{"state" => "form"}} = call(c, "new_ticket")

    # An option outside the map's list is refused before the browser is touched.
    assert {:error, option} =
             call(c, "create_ticket", %{
               subject: "Door badge",
               details: "Lost.",
               priority: "Urgent"
             })

    assert option =~ "priority must be one of: Low, Normal, High"

    assert {:ok, %{"state" => "ticket"}} =
             call(c, "create_ticket", %{
               subject: "Door badge",
               details: "Lost.",
               priority: "Normal"
             })

    assert {:ok, %{"state" => "list"}} = call(c, "back_to_tickets")

    assert {:ok, %{"state" => "list", "page" => found}} =
             call(c, "search_tickets", %{query: "badge"})

    assert found =~ "#2 Door badge"
    refute found =~ "Printer jam"

    # An argument outside its pattern is refused before the browser is touched.
    assert {:error, pattern} = call(c, "open_ticket", %{title: "Door badge"})
    assert pattern =~ "does not match the allowed pattern"

    # An element that is not there is an error, never a guess; the audit says which step failed.
    assert {:error, missing} = call(c, "open_ticket", %{title: "#9 No such ticket"})
    assert missing =~ "found 0"
    assert %{"action" => "open_ticket", "ok" => false, "steps_done" => 0} = last_audit()

    assert {:ok, %{"state" => "ticket"}} = call(c, "open_ticket", %{title: "#2 Door badge"})

    assert %{tickets: [_, _], deleted: []} = Store.get()

    # Held: the caller is told so after its wait, nothing else can be done, and a request without
    # the token decides nothing.
    Application.put_env(:aperture, :hold_wait_ms, 300)

    assert {:ok, %{"available" => [], "held" => %{"action" => "delete_ticket"}}} =
             call(c, "delete_ticket")

    assert %{"action" => "delete_ticket", "held" => _} = last_audit()
    assert {:error, busy} = call(c, "back_to_tickets")
    assert busy =~ "waiting for a person's decision"
    assert {:ok, %{"held" => _}} = call(c, "look")

    held = Aperture.Session.held()
    decision = %{held: held.id, decision: "approve"}
    # Nobody signed in is sent to sign in. A request without the page's own token, as another
    # site's page would send it, is refused even from the approver's browser. Someone who is not
    # an approver is refused.
    assert {302, _} = web_post(browser(), "/decide", decision)
    assert web_forge(approver, "/decide", decision) == 403
    assert {403, only} = web_post(watcher, "/decide", decision)
    assert only =~ "Only an approver can do that."
    assert Aperture.Session.held().id == held.id
    assert %{deleted: []} = Store.get()

    # The page shows what is held, escaped. A person approves; the broker does it.
    assert {200, room} = web_get(approver, "/")
    assert room =~ "Waiting for approval: delete_ticket"
    assert room =~ "Ticket #2"
    assert room =~ "held for a person"
    assert room =~ "create_ticket"
    assert room =~ ~s(value="approve")

    # Someone who is not an approver sees what is held, and is not offered the decision.
    assert {200, watching} = web_get(watcher, "/")
    assert watching =~ "Waiting for approval: delete_ticket"
    assert watching =~ "An approver decides this."
    refute watching =~ ~s(value="approve")

    # The control room also shows the browser: the newest frame of the screencast, to people
    # who are signed in.
    assert {200, <<0xFF, 0xD8, _::binary>>} = web_get(approver, "/frame")
    assert {302, _} = web_get(browser(), "/frame")

    # The live page's scripts are served to a plain request, as a browser's script tag makes it.
    for script <- ~w(/app.js /assets/phoenix.min.js /assets/phoenix_live_view.min.js) do
      assert {200, _} = web_get(browser(), script)
    end

    assert {302, _} = web_get(browser(), "/")
    Application.put_env(:aperture, :hold_wait_ms, 20_000)
    waiting = Task.async(fn -> call(c, "look") end)
    decide_when_held(:approve, 300, 200, approver)

    assert {:ok, %{"state" => "list", "last_decision" => %{"outcome" => "approved and done"}}} =
             Task.await(waiting, 20_000)

    assert %{
             "action" => "delete_ticket",
             "ok" => true,
             "decision" => "approve",
             "to" => "list",
             "by" => ^by
           } = last_audit()

    assert {200, after_it} = web_get(approver, "/")
    assert after_it =~ "approved by #{by}, done"

    assert %{tickets: [%{id: 1}], deleted: [2]} = Store.get()
    assert Aperture.Session.held() == nil

    # Nobody decides: the held action is refused when it expires.
    assert {:ok, %{"state" => "ticket"}} = call(c, "open_ticket", %{title: "#1 Printer jam"})
    Application.put_env(:aperture, :hold_expiry_ms, 400)
    assert {:error, expired} = call(c, "delete_ticket")
    assert expired =~ "waited too long"
    assert %{"action" => "delete_ticket", "refused" => _} = last_audit()
    assert Aperture.Session.held() == nil
    assert %{tickets: [%{id: 1}], deleted: [2]} = Store.get()
  after
    Application.delete_env(:aperture, :hold_wait_ms)
    Application.delete_env(:aperture, :hold_expiry_ms)
  end

  @tag :tmp_dir
  test "a date goes only into a native date field", %{tmp_dir: dir} do
    # The same desk, with a map that wrongly sends a date to the ticket's subject, a text field.
    map =
      "test/support/fixture_desk.yaml"
      |> File.read!()
      |> String.replace("subject: {type: string, max_length: 80}", "subject: {type: date}")

    path = Path.join(dir, "desk.yaml")
    File.write!(path, map)
    start(path)
    Store.reset()
    c = connect()

    assert {:ok, %{"state" => "form"}} = call(c, "new_ticket")

    assert {:error, why} =
             call(c, "create_ticket", %{subject: "2027-03-09", details: "D", priority: "Low"})

    assert why =~ "create_ticket failed at step 1: the field is not a native date field"
    assert Store.get().tickets == []
  end
end
