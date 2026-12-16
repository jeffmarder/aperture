defmodule Aperture.JobsTest do
  use ExUnit.Case, async: false
  alias Aperture.Jobs
  alias Aperture.Jobs.{Job, Run}

  @by %{email: "author@example.com"}
  @good %{
    "name" => "File a ticket",
    "map" => "fixture_desk.yaml",
    "instructions" => "Create a ticket with the subject {{subject}} and {{priority}} priority.",
    "fields" => "subject, priority"
  }

  setup do
    Aperture.TestSupport.ensure_repo()
    Aperture.TestSupport.runner_off()
    Aperture.Repo.delete_all(Aperture.Jobs.Request)
    Aperture.Repo.delete_all(Run)
    Aperture.Repo.delete_all(Aperture.Jobs.Batch)
    Aperture.Repo.delete_all(Job)
    :ok
  end

  test "the maps a job can use are the valid map files in the maps directory" do
    maps = Jobs.maps()
    assert {"fixture_desk.yaml", "fixture-desk"} in maps
    assert {"fixture_shop.yaml", "fixture-shop"} in maps
    assert {:ok, "test/support/fixture_desk.yaml"} = Jobs.map_path("fixture_desk.yaml")
    assert {:error, _} = Jobs.map_path("../../etc/passwd")
    assert {:error, _} = Jobs.map_path("sub/fixture_desk.yaml")
  end

  test "a job is a name, a map, instructions and the fields the instructions use" do
    assert {:ok, job} = Jobs.save(nil, @good, @by)
    assert Jobs.fields(job) == ~w(subject priority)
    assert job.created_by == "author@example.com"

    bad = fn changes -> Jobs.save(nil, Map.merge(@good, changes), @by) end
    assert {:error, "There is already a job called File a ticket."} = bad.(%{})
    assert {:error, "A job needs a name" <> _} = bad.(%{"name" => " "})
    assert {:error, "Choose one of the maps."} = bad.(%{"name" => "B", "map" => "nope.yaml"})
    assert {:error, "Choose one of the maps."} = bad.(%{"name" => "B", "map" => "../x.yaml"})

    assert {:error, "A job needs instructions" <> _} =
             bad.(%{"name" => "B", "instructions" => ""})

    assert {:error, "The instructions use {{priority}}, which is not one of the fields."} =
             bad.(%{"name" => "B", "fields" => "subject"})

    assert {:error, "The field extra is not used" <> _} =
             bad.(%{"name" => "B", "fields" => "subject priority extra"})

    assert {:error, ~s("Subject" is not a field name) <> _} =
             bad.(%{"name" => "B", "fields" => "Subject, priority"})

    assert {:ok, changed} =
             Jobs.save(job, %{@good | "name" => "File it"}, %{email: "x@example.com"})

    assert changed.id == job.id
    assert changed.created_by == "author@example.com"
  end

  test "starting a job puts the values into the instructions and queues a run" do
    {:ok, job} = Jobs.save(nil, @good, @by)
    operator = %{email: "op@example.com"}

    assert {:error, "priority is needed."} = Jobs.start(job, %{"subject" => "Jam"}, operator)

    assert {:error, "subject is needed."} =
             Jobs.start(job, %{"subject" => "  ", "priority" => "High"}, operator)

    assert {:error, "subject is longer than 500 characters."} =
             Jobs.start(
               job,
               %{"subject" => String.duplicate("x", 501), "priority" => "High"},
               operator
             )

    assert {:ok, run} =
             Jobs.start(
               job,
               %{"subject" => "Printer jam", "priority" => "High", "other" => "x"},
               operator
             )

    assert run.status == "queued"
    assert run.started_by == "op@example.com"
    assert run.prompt == "Create a ticket with the subject Printer jam and High priority."
    assert Jobs.values(run) == %{"subject" => "Printer jam", "priority" => "High"}
    assert Jobs.next_queued().id == run.id

    # A value cannot bring in another field's placeholder.
    assert {:ok, tricky} =
             Jobs.start(job, %{"subject" => "{{priority}}", "priority" => "Low"}, operator)

    assert tricky.prompt == "Create a ticket with the subject {{priority}} and Low priority."
  end

  test "a job can name the columns of a result, apart from its fields" do
    with_results = Map.put(@good, "results", "status, last_invoice")
    assert {:ok, job} = Jobs.save(nil, with_results, @by)
    assert Jobs.results(job) == ~w(status last_invoice)

    bad = fn results ->
      Jobs.save(nil, %{with_results | "results" => results, "name" => "B"}, @by)
    end

    assert {:error, ~s("Last-Invoice" is not a column name) <> _} = bad.("Last-Invoice")
    assert {:error, "subject is both a field and a result column" <> _} = bad.("status subject")

    assert {:error, "A job can have at most 10 result columns."} =
             bad.(Enum.map_join(1..11, ",", &"c#{&1}"))

    # A run keeps the columns its job had when it was started.
    {:ok, run} = Jobs.start(job, %{"subject" => "S", "priority" => "Low"}, @by)
    {:ok, _} = Jobs.save(job, %{with_results | "results" => "other"}, @by)
    assert Jobs.columns(Jobs.run(run.id)) == ~w(status last_invoice)
    assert Jobs.reported(run) == nil
  end

  test "a run as CSV has its values, what was reported, and no live formulas" do
    {:ok, job} = Jobs.save(nil, Map.put(@good, "results", "status,note"), @by)
    {:ok, run} = Jobs.start(job, %{"subject" => "=cmd()", "priority" => "Low"}, @by)
    [header, row, ""] = String.split(Jobs.csv(run), "\r\n")

    assert header ==
             "run,job,status,started_by,started_at,finished_at,priority,subject,status,note,reported,answer"

    assert row == "#{run.id},File a ticket,queued,author@example.com,,,Low,'=cmd(),,,no,"

    run =
      Jobs.mark(run,
        status: "done",
        result: "Done, all of it.",
        report: ~s({"status":"active","note":"+1 seat, paid"})
      )

    [_, row, ""] = String.split(Jobs.csv(run), "\r\n")
    assert row =~ ~s(,active,"'+1 seat, paid",yes,"Done, all of it.")
  end

  test "a list starts the job once for each row, or not at all" do
    {:ok, job} = Jobs.save(nil, Map.put(@good, "results", "ticket"), @by)
    start = fn text -> Jobs.start_batch(job, "/tmp/some dir/list.csv", text, @by) end

    assert {:error, ["The list needs a header row and at least one row under it."]} =
             start.("subject,priority\n")

    assert {:error,
            [
              "The header row lacks: priority. This job needs: subject, priority. The header row has: subject."
            ]} =
             start.("subject\nA\n")

    # What the header has is said, and a file that is not separated by commas is recognised.
    assert {:error, ["The header row lacks: subject, priority." <> rest]} =
             start.("Subject;Priority\nA;Low\n")

    assert rest =~ "The header row has: Subject;Priority. It looks separated by semicolons"
    assert {:error, [tabs]} = start.("subject\tpriority\nA\tLow\n")
    assert tabs =~ "It looks separated by tabs"

    # A column is a field's whatever its capitals; the output keeps the header as it was written.
    assert {:ok, capitals} = start.("Subject,PRIORITY,Customer\nJam,Low,Ada\n")
    assert [%{} = from_capitals] = Jobs.batch_runs(capitals)
    assert Jobs.values(from_capitals) == %{"subject" => "Jam", "priority" => "Low"}
    assert Jobs.batch_csv(capitals) =~ "Subject,PRIORITY,Customer,run,status,"

    assert {:error, ["The column subject is in the header row twice."]} =
             start.("Subject,subject,priority\nA,B,C\n")

    Aperture.Repo.delete_all(Run)

    assert {:error, ["The column subject is in the header row twice."]} =
             start.("subject,subject,priority\nA,B,C\n")

    assert {:error, ["A column in the header row has no name."]} =
             start.("subject,,priority\nA,B,C\n")

    assert {:error, ["The column status has a name the output uses" <> _]} =
             start.("subject,priority,status\nA,B,C\n")

    assert {:error, ["The column ticket has a name the output uses" <> _]} =
             start.("subject,priority,ticket\nA,B,C\n")

    assert {:error, ["A quoted cell in row 2 is never closed."]} =
             start.(~s(subject,priority\n"A,B\n))

    # Every bad row is named, and no row is started.
    assert {:error, ["Row 3: priority is needed.", "Row 4 has 3 cells; the header has 2."]} =
             start.("subject,priority\nA,Low\nB,\nC,High,extra\n")

    assert {:error, ["The list has 501 rows; at most 500 can be started at once."]} =
             start.("subject,priority\n" <> String.duplicate("A,Low\n", 501))

    assert Jobs.runs() == []

    assert {:ok, batch} = start.(" subject ,customer,priority\nJam,Ada,Low\n=cmd(),Bo,High\n")
    assert batch.file_name == "list.csv"
    assert [one, two] = Jobs.batch_runs(batch)
    assert {one.row, one.status, one.started_by} == {0, "queued", "author@example.com"}
    assert Jobs.values(one) == %{"subject" => "Jam", "priority" => "Low"}
    assert two.prompt == "Create a ticket with the subject =cmd() and High priority."
    assert Jobs.batch_counts(batch) == %{"queued" => 2}

    Jobs.mark(one, status: "done", result: "Filed.", report: ~s({"ticket":"T-1"}))

    assert Jobs.batch_csv(batch) ==
             "subject,customer,priority,run,status,ticket,reported,answer\r\n" <>
               "Jam,Ada,Low,#{one.id},done,T-1,yes,Filed.\r\n" <>
               "'=cmd(),Bo,High,#{two.id},queued,,no,\r\n"

    {:ok, plain} =
      Jobs.save(
        nil,
        %{"name" => "No fields", "map" => "fixture_desk.yaml", "instructions" => "Look."},
        @by
      )

    assert {:error, ["This job has no fields" <> _]} =
             Jobs.start_batch(plain, "l.csv", "a\nb\n", @by)
  end

  test "a run that was under way when the broker stopped is marked as not finished" do
    {:ok, job} = Jobs.save(nil, @good, @by)
    {:ok, run} = Jobs.start(job, %{"subject" => "S", "priority" => "Low"}, @by)
    {:ok, waiting} = Jobs.start(job, %{"subject" => "T", "priority" => "Low"}, @by)
    Jobs.mark(run, status: "running")
    Jobs.fail_interrupted()
    assert %{status: "failed", result: "The broker stopped while this ran."} = Jobs.run(run.id)

    assert %{status: "stopped", result: "The broker restarted before this started."} =
             Jobs.run(waiting.id)

    assert Jobs.next_queued() == nil
  end

  test "a run is done only if the agent had its tools, ended cleanly and gave an answer" do
    init = fn tools ->
      Jason.encode!(%{type: "system", subtype: "init", tools: tools, mcp_servers: []})
    end

    with_tools = init.(["mcp__aperture__look", "mcp__aperture__new_ticket"])
    said = ~s({"type":"result","result":"All done.","is_error":false})
    assert Jobs.outcome(0, with_tools <> "\n" <> said) == {"done", "All done."}

    # Claude Code carries on without a server it could not reach, and ends cleanly.
    assert Jobs.outcome(0, init.([]) <> "\n" <> said) ==
             {"failed", "The agent started without Aperture's tools, so it did nothing."}

    assert Jobs.outcome(1, with_tools <> "\n" <> said) == {"failed", "All done."}

    assert Jobs.outcome(0, ~s({"type":"result","result":"Out of turns.","is_error":true})) ==
             {"failed", "Out of turns."}

    assert Jobs.outcome(:timeout, "") == {"failed", "The agent ran out of time."}
    assert Jobs.outcome(137, "") == {"failed", "The agent ended without an answer (exit 137)."}
  end

  test "the agent's own record is read into calls, remarks and its last word" do
    assert Jobs.items(
             ~s({"type":"assistant","message":{"content":[{"type":"text","text":"Opening."},{"type":"tool_use","name":"mcp__aperture__new_ticket","input":{}}]}})
           ) ==
             [{:say, "Opening."}, {:call, "new_ticket", "{}"}]

    assert Jobs.items(~s({"type":"result","result":"Done.","is_error":false})) == [
             {:final, "Done.", false}
           ]

    assert Jobs.items("not json") == []
  end
end
