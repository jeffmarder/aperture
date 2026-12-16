defmodule Aperture.Integration.RunsTest do
  @moduledoc """
  Jobs and runs end to end, with a real browser and real pages: an author defines a job, an
  operator starts it, a stand-in for the agent does it over MCP, an approver decides its commit.
  The stand-in takes the place of Claude Code in the container and of nothing else.
  """
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixtureDesk.Store
  alias Aperture.Jobs

  @moduletag :integration
  @moduletag timeout: 180_000

  setup do
    start("test/support/fixture_shop.yaml")
    Aperture.Repo.delete_all(Jobs.Request)
    Aperture.Repo.delete_all(Jobs.Run)
    Aperture.Repo.delete_all(Jobs.Job)
    Store.reset()
    Application.put_env(:aperture, :hold_wait_ms, 300)

    on_exit(fn ->
      # A test must not leave a run for the runner to carry on with under the next test.
      for run <- Jobs.runs(500),
          run.status in ~w(queued running),
          do: Aperture.Runner.stop(run.id)

      for key <- ~w(agent agent_stop fake_agent_script hold_wait_ms separate_approval)a,
          do: Application.delete_env(:aperture, key)
    end)

    author = sign_in(~w(author))

    {302, _} =
      web_post(author, "/jobs", %{
        name: "File and delete",
        map: "fixture_desk.yaml",
        instructions: "Create a ticket with the subject {{subject}}, then delete it.",
        fields: "subject"
      })

    [job] = Jobs.list()
    {:ok, job: job}
  end

  # Creates the ticket, asks to delete it, and reports what the broker said.
  defp file_and_delete(c, prompt) do
    [_, subject] = Regex.run(~r/with the subject (.+), then delete it/, prompt)
    {:ok, %{"state" => "form"}} = call(c, "new_ticket")

    {:ok, %{"state" => "ticket"}} =
      call(c, "create_ticket", %{subject: subject, details: "D", priority: "Low"})

    case call(c, "delete_ticket") do
      {:ok, %{"held" => _}} -> "I asked to delete it; it is waiting for a person."
      {:ok, %{"state" => "list"}} -> "Deleted."
      {:error, why} -> "Not deleted: #{why}"
    end
  end

  test "a job is started from the page, runs on its own map, and its commit waits for an approver",
       %{job: job} do
    agent_script(&file_and_delete/2)
    operator = sign_in(~w(operator approver))
    approver = sign_in(~w(approver))
    Application.put_env(:aperture, :separate_approval, true)

    assert {302, _} =
             web_post(operator, "/jobs/#{job.id}/start", %{"values[subject]" => "Printer jam"})

    [run] = Jobs.runs()
    assert run.started_by == operator.email

    # The broker was on the shop; the run moved it to the desk, and the agent's delete is held.
    held = wait_held()
    assert held.action == "delete_ticket"
    run = Jobs.run(run.id)
    assert run.status == "running"
    assert [%{subject: "Printer jam"}] = Store.get().tickets

    assert {200, page} = web_get(approver, "/runs/#{run.id}")
    assert page =~ "Run ##{run.id}: File and delete"
    assert page =~ "Waiting for approval: delete_ticket"
    assert page =~ ~s(value="approve")
    assert page =~ "Create a ticket with the subject Printer jam, then delete it."

    # The operator is an approver too, but started this run: with the setting on, not theirs to decide.
    assert {200, own} = web_get(operator, "/runs/#{run.id}")
    assert own =~ "You started this run, so another approver decides this."
    refute own =~ ~s(value="approve")
    assert {302, _} = web_post(operator, "/decide", %{held: held.id, decision: "approve"})
    assert Aperture.Session.held().id == held.id
    assert %{deleted: []} = Store.get()

    # The agent has already answered; the run is not over until the held action is decided.
    Process.sleep(1_000)
    assert Jobs.run(run.id).status == "running"

    assert {302, _} = web_post(approver, "/decide", %{held: held.id, decision: "approve"})
    run = await_run(run.id, ~w(done failed))
    assert run.status == "done"
    assert run.result == "I asked to delete it; it is waiting for a person."
    assert %{tickets: [], deleted: [1]} = Store.get()

    assert {200, after_it} = web_get(operator, "/runs/#{run.id}")
    assert after_it =~ "The agent&#39;s answer"
    assert after_it =~ "approved by #{approver.email}, done"
    assert after_it =~ "create_ticket"
    assert {200, list} = web_get(operator, "/runs")
    assert list =~ "File and delete"
    assert list =~ "done"
  end

  test "runs go one at a time in the order they were started, and can be stopped", %{job: job} do
    test = self()

    # The first run's agent waits until the test lets it go.
    agent_script(fn c, prompt ->
      send(test, {:agent, self(), prompt})

      receive do
        :go -> file_and_delete(c, prompt)
      end
    end)

    operator = sign_in(~w(operator))
    approver = sign_in(~w(approver))

    for subject <- ~w(First Second Third) do
      assert {302, _} =
               web_post(operator, "/jobs/#{job.id}/start", %{"values[subject]" => subject})
    end

    [third, second, first] = Jobs.runs()
    assert_receive {:agent, agent, prompt}, 30_000
    assert prompt =~ "with the subject First,"
    assert prompt =~ "You operate fixture-desk through the aperture tools"
    assert %{status: "running"} = Jobs.run(first.id)
    assert %{status: "queued"} = Jobs.run(second.id)
    assert {200, waiting} = web_get(operator, "/runs/#{second.id}")
    assert waiting =~ "Waiting for the run before it to finish."

    # The second is stopped before it starts; someone who is not an operator cannot stop anything.
    assert {403, _} = web_post(approver, "/runs/#{third.id}/stop", %{})
    assert {302, _} = web_post(operator, "/runs/#{second.id}/stop", %{})
    assert %{status: "stopped", result: "Stopped before it started."} = Jobs.run(second.id)

    send(agent, :go)
    decide_when_held(:refuse, 0, 300, approver)
    assert %{status: "done"} = await_run(first.id, ~w(done failed))
    assert [%{subject: "First"}] = Store.get().tickets

    # The third starts by itself, on a fresh session; it is stopped while its agent is working.
    assert_receive {:agent, _agent, third_prompt}, 30_000
    assert third_prompt =~ "with the subject Third,"
    assert %{status: "running"} = Jobs.run(third.id)
    assert {302, _} = web_post(operator, "/runs/#{third.id}/stop", %{})
    assert %{status: "stopped", result: "Stopped by a person."} = Jobs.run(third.id)
    assert Jobs.next_queued() == nil
  end

  test "a job whose map has gone wrong fails with the reason, and the next run still goes", %{
    job: job
  } do
    agent_script(fn _c, _prompt -> "Nothing to do." end)
    operator = sign_in(~w(operator))

    {:ok, broken} =
      Jobs.start(%{job | map: "no_such_map.yaml"}, %{"subject" => "S"}, %{email: operator.email})

    assert {302, _} = web_post(operator, "/jobs/#{job.id}/start", %{"values[subject]" => "S"})
    [ok, _] = Jobs.runs()

    assert %{status: "failed", result: "Its map is not valid: cannot read" <> _} =
             await_run(broken.id, ~w(done failed))

    assert %{status: "done", result: "Nothing to do."} = await_run(ok.id, ~w(done failed))
  end

  test "a job with result columns gives the agent a report tool, and the run keeps what it reports" do
    author = sign_in(~w(author))
    test = self()

    {302, _} =
      web_post(author, "/jobs", %{
        name: "Look up a ticket",
        map: "fixture_desk.yaml",
        instructions: "Find the ticket about {{topic}}.",
        fields: "topic",
        results: "found, note"
      })

    job = Enum.find(Jobs.list(), &(&1.name == "Look up a ticket"))

    agent_script(fn c, prompt ->
      send(test, {:prompt, prompt, tools(c)})

      # Not every column; a column that is not the job's; one too long; then all of them, twice,
      # with a formula in one.
      {:error, short} = call(c, "report", %{found: "no"})
      {:error, extra} = call(c, "report", %{found: "no", note: "", plan: "gold"})
      {:error, long} = call(c, "report", %{found: "no", note: String.duplicate("x", 2001)})
      {:ok, _} = call(c, "report", %{found: "no", note: "first try"})
      {:ok, _} = call(c, "report", %{found: "yes", note: "=SUM(A1:A9)"})
      send(test, {:refusals, short, extra, long})
      "Reported."
    end)

    operator = sign_in(~w(operator))

    assert {302, _} =
             web_post(operator, "/jobs/#{job.id}/start", %{"values[topic]" => "printers"})

    run = Enum.find(Jobs.runs(), &(&1.job_id == job.id))
    run = await_run(run.id, ~w(done failed))
    assert run.status == "done"

    assert_received {:prompt, prompt, tools}
    assert "report" in tools
    assert prompt =~ "call the report tool once with the result: found, note."
    assert_received {:refusals, short, extra, long}
    assert short =~ "note is missing or is not text"
    assert extra == "plan is not one of the columns."
    assert long == "note is longer than 2000 characters."

    # The later report replaced the earlier one.
    assert Jobs.reported(run) == %{"found" => "yes", "note" => "=SUM(A1:A9)"}

    assert {200, page} = web_get(operator, "/runs/#{run.id}")
    assert page =~ "<th>found</th>"
    assert page =~ "=SUM(A1:A9)"
    assert page =~ "kept as the run&#39;s result"
    assert page =~ "refused: note is longer than 2000 characters."
    assert page =~ "refused: note is missing or is not text"
    assert page =~ "refused: plan is not one of the columns."

    assert {200, file} = web_get(operator, "/runs/#{run.id}/result.csv")
    assert file =~ "topic,found,note,reported,answer\r\n"
    assert file =~ ",printers,yes,'=SUM(A1:A9),yes,Reported.\r\n"

    # Outside a run there is nothing to report to: the tool is not there, and a call is refused.
    c = connect()
    refute "report" in tools(c)
    assert {:error, _} = call(c, "report", %{found: "x", note: "y"})
    assert Jobs.reported(Jobs.run(run.id)) == %{"found" => "yes", "note" => "=SUM(A1:A9)"}
  end

  test "a run whose agent reports nothing says so", %{job: job} do
    {:ok, with_results} =
      Jobs.save(
        job,
        %{
          "name" => job.name,
          "map" => job.map,
          "instructions" => job.instructions,
          "fields" => job.fields,
          "results" => "outcome"
        },
        %{email: "a@example.com"}
      )

    agent_script(fn c, _prompt ->
      # This run's job has columns, so the tool is there; the agent does not use it.
      true = "report" in tools(c)
      "I forgot."
    end)

    operator = sign_in(~w(operator))
    {:ok, run} = Jobs.start(with_results, %{"subject" => "S"}, %{email: operator.email})
    run = await_run(run.id, ~w(done failed))
    assert Jobs.reported(run) == nil
    assert {200, page} = web_get(operator, "/runs/#{run.id}")
    assert page =~ "The agent reported no result."
    assert {200, file} = web_get(operator, "/runs/#{run.id}/result.csv")
    assert file =~ ",S,,no,I forgot.\r\n"
  end

  test "a list starts a run for each row, and comes back with what each row found", %{job: job} do
    {:ok, job} =
      Jobs.save(
        job,
        %{
          "name" => "File each",
          "map" => job.map,
          "instructions" => "Create a ticket with the subject {{subject}}.",
          "fields" => "subject",
          "results" => "ticket"
        },
        %{email: "a@example.com"}
      )

    # Files the ticket and reports its place in the list; the row about nothing fails on purpose.
    agent_script(fn c, prompt ->
      [_, subject] = Regex.run(~r/with the subject (.+)\.\n/, prompt)
      if subject == "Nothing", do: raise("the stand-in agent gives up")
      {:ok, %{"state" => "form"}} = call(c, "new_ticket")

      {:ok, %{"state" => "ticket"}} =
        call(c, "create_ticket", %{subject: subject, details: "D", priority: "Low"})

      {:ok, _} = call(c, "report", %{ticket: "filed " <> subject})
      "Filed."
    end)

    operator = sign_in(~w(operator))
    list = "customer,subject\r\nAda,Printer jam\r\nBo,Nothing\r\nCy,\"Screen, cracked\"\r\n"
    assert {:ok, batch} = Jobs.start_batch(job, "tickets.csv", list, %{email: operator.email})
    [first, second, third] = Jobs.batch_runs(batch)
    assert [0, 1, 2] == Enum.map([first, second, third], & &1.row)

    assert %{status: "done"} = await_run(first.id, ~w(done failed))

    assert %{status: "failed", result: "The run stopped unexpectedly."} =
             await_run(second.id, ~w(done failed))

    assert %{status: "done"} = await_run(third.id, ~w(done failed))

    # Each row ran on a fresh session of the desk; the desk itself kept what the earlier rows did.
    assert ["Printer jam", "Screen, cracked"] == Enum.map(Store.get().tickets, & &1.subject)

    assert {200, page} = web_get(operator, "/batches/#{batch.id}")
    assert page =~ "Batch ##{batch.id}: File each"
    assert page =~ "3 rows: 2 done, 1 failed."
    assert page =~ "filed Printer jam"
    refute page =~ "Stop the rows"

    assert {200, file} = web_get(operator, "/batches/#{batch.id}/result.csv")

    assert file ==
             "customer,subject,run,status,ticket,reported,answer\r\n" <>
               "Ada,Printer jam,#{first.id},done,filed Printer jam,yes,Filed.\r\n" <>
               "Bo,Nothing,#{second.id},failed,,no,The run stopped unexpectedly.\r\n" <>
               "Cy,\"Screen, cracked\",#{third.id},done,\"filed Screen, cracked\",yes,Filed.\r\n"

    assert {200, runs} = web_get(operator, "/runs")
    assert runs =~ "tickets.csv"
    assert runs =~ "(batch ##{batch.id})"
  end

  test "what the agent needs and the map lacks goes to an author as a request", %{job: job} do
    test = self()

    agent_script(fn c, _prompt ->
      send(test, {:tools, tools(c)})
      {:ok, %{"state" => "form"}} = call(c, "new_ticket")

      # A name that is no tool: the library answers, and the broker records the attempt.
      {:error, unknown} = call(c, "attach_file", %{path: "/etc/passwd"})
      {:error, empty} = call(c, "request_action", %{need: " "})
      {:error, extra} = call(c, "request_action", %{need: "x", also: "y"})

      {:ok, %{"passed_on" => true}} =
        call(c, "request_action", %{need: "Attach a file to the ticket, on the new ticket form."})

      # Asking made nothing available, and the map's own actions still work.
      {:error, _} = call(c, "attach_file", %{})

      {:ok, %{"state" => "ticket"}} =
        call(c, "create_ticket", %{subject: "S", details: "D", priority: "Low"})

      for n <- 2..5, do: {:ok, _} = call(c, "request_action", %{need: "Another thing, #{n}."})
      {:error, many} = call(c, "request_action", %{need: "A sixth."})
      send(test, {:refusals, unknown, empty, extra, many})
      "I filed the ticket but could not attach the file."
    end)

    operator = sign_in(~w(operator))
    author = sign_in(~w(author))
    assert {302, _} = web_post(operator, "/jobs/#{job.id}/start", %{"values[subject]" => "S"})
    [run] = Jobs.runs()
    run = await_run(run.id, ["done", "failed", "needs action"])

    assert_received {:tools, tools}
    assert "request_action" in tools
    refute "report" in tools
    assert_received {:refusals, unknown, empty, extra, many}
    assert unknown =~ "attach_file"
    assert empty =~ "need is missing"
    assert extra == "Give need and nothing else."
    assert many =~ "already asked 5 times"

    # It finished, and what it could do is done; the outcome has its own name.
    assert run.status == "needs action"
    assert run.result == "I filed the ticket but could not attach the file."
    assert [%{subject: "S"}] = Store.get().tickets

    assert [first | _] = asked = Jobs.asked(run)
    assert length(asked) == 5

    assert %{
             need: "Attach a file to the ticket, on the new ticket form.",
             state: "form",
             map: "fixture_desk.yaml",
             status: "open"
           } = first

    assert first.url =~ "127.0.0.1:4749"

    assert {200, page} = web_get(operator, "/runs/#{run.id}")
    assert page =~ "needs action"
    assert page =~ "The agent needed something the map does not have"
    assert page =~ "Attach a file to the ticket"
    assert page =~ "passed to an author as a request"
    assert page =~ "refused: there is no action called attach_file"
    assert page =~ "refused: need is missing"

    # Anyone signed in can read the requests; an author closes them.
    assert {200, list} = web_get(operator, "/requests")
    assert list =~ "Attach a file to the ticket"
    refute list =~ "The map has it now"
    assert {403, _} = web_post(operator, "/requests/#{first.id}", %{status: "done"})
    assert {200, for_author} = web_get(author, "/requests")
    assert for_author =~ "The map has it now"
    assert {400, _} = web_post(author, "/requests/#{first.id}", %{status: "whatever"})
    assert {302, _} = web_post(author, "/requests/#{first.id}", %{status: "done"})
    assert %{status: "done", closed_by: by} = Jobs.request(first.id)
    assert by == author.email
    assert {404, _} = web_post(author, "/requests/#{first.id}", %{status: "dismissed"})
    assert {200, open} = web_get(author, "/requests")
    refute open =~ "Attach a file to the ticket"
    assert {200, all} = web_get(author, "/requests?all")
    assert all =~ "done by #{author.email}"

    # Outside a run there is nobody to pass a request on from, and the tool is not listed.
    c = connect()
    refute "request_action" in tools(c)
    assert {:error, _} = call(c, "request_action", %{need: "x"})

    assert %{
             "action" => "request_action",
             "refused" => "there is no action called request_action"
           } = last_audit()

    assert length(Jobs.asked(run)) == 5
  end

  test "a run stopped just as the runner picks it up does not start its agent", %{job: job} do
    test = self()

    agent_script(fn _c, prompt ->
      send(test, {:agent, self(), prompt})

      receive do
        :go -> "Done."
      end
    end)

    operator = %{email: "op@example.com"}
    {:ok, first} = Jobs.start(job, %{"subject" => "First"}, operator)
    {:ok, second} = Jobs.start(job, %{"subject" => "Second"}, operator)
    assert_receive {:agent, _, _}, 30_000

    # Stopping the first lets the runner take the second at once; the second is stopped while
    # its session is still starting, before it is marked as running.
    assert :ok = Aperture.Runner.stop(first.id)
    assert :ok = Aperture.Runner.stop(second.id)
    refute_receive {:agent, _, _}, 6_000
    assert %{status: "stopped"} = Jobs.run(second.id)
    assert Jobs.running() == nil
  end

  test "what is left of a batch can be stopped", %{job: job} do
    test = self()

    agent_script(fn _c, _prompt ->
      send(test, {:agent, self()})

      receive do
        :go -> "Done."
      end
    end)

    operator = sign_in(~w(operator))
    approver = sign_in(~w(approver))
    list = "subject\nOne\nTwo\nThree\n"
    assert {:ok, batch} = Jobs.start_batch(job, "three.csv", list, %{email: operator.email})
    assert_receive {:agent, _agent}, 30_000

    assert {200, page} = web_get(operator, "/batches/#{batch.id}")
    assert page =~ "3 rows: 2 queued, 1 running."
    assert page =~ "Stop the rows that have not finished"

    assert {403, _} = web_post(approver, "/batches/#{batch.id}/stop", %{})
    assert {302, _} = web_post(operator, "/batches/#{batch.id}/stop", %{})
    assert ~w(stopped stopped stopped) == Enum.map(Jobs.batch_runs(batch), & &1.status)
    assert Jobs.next_queued() == nil
    assert Jobs.running() == nil
  end

  defp wait_held(tries \\ 300) do
    held =
      try do
        Aperture.Session.held()
      catch
        :exit, _ -> nil
      end

    cond do
      held -> held
      tries == 0 -> raise "nothing was held"
      true -> Process.sleep(100) && wait_held(tries - 1)
    end
  end
end
