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
    Aperture.Repo.delete_all(Run)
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
