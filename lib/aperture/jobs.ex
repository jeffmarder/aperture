defmodule Aperture.Jobs do
  @moduledoc """
  Jobs and their runs. A map says what may be done on a site; a job says what to do this time: which
  map, what the agent is asked, and which values the person starting it fills in. A job cannot
  widen what its map allows.

  Runs go one at a time, in the order they were started: there is one browser session.
  """
  import Ecto.Query
  alias Aperture.Jobs.{Batch, Job, Request, Run}
  alias Aperture.Repo

  @ident ~r/^[a-z][a-z0-9_]{0,39}$/
  @placeholder ~r/\{\{\s*([^}\s]*)\s*\}\}/
  @max_fields 10
  @max_value 500

  # --- maps ------------------------------------------------------------------------------------

  @doc "The map files a job can use: every file in the maps directory that validates, with its application's name."
  def maps do
    for path <- Path.wildcard(Path.join(Aperture.maps_dir(), "*.yaml")),
        {:ok, map} <- [Aperture.MapFile.load(path)],
        do: {Path.basename(path), map.app}
  end

  @doc "Where a job's map file is. The name is a bare file name: it cannot lead out of the maps directory."
  def map_path(name) do
    if Regex.match?(~r/^[A-Za-z0-9_-]+\.yaml$/, name),
      do: {:ok, Path.join(Aperture.maps_dir(), name)},
      else: {:error, "#{inspect(name)} is not a map file's name"}
  end

  # --- jobs ------------------------------------------------------------------------------------

  def list, do: Repo.all(from j in Job, order_by: j.name)
  def get(id), do: Repo.get(Job, id)
  def fields(%Job{fields: fields}), do: String.split(fields, ",", trim: true)
  def results(%Job{results: results}), do: String.split(results, ",", trim: true)

  @doc """
  Adds a job, or changes one. `attrs` has name, map, instructions, fields and results (names
  separated by commas or spaces). The results are the columns of what the agent reports. It may
  have `credential`: the name of the stored credential its runs sign in with.
  """
  def save(job, attrs, %{email: by}) do
    name = attrs |> Map.get("name", "") |> String.trim()
    instructions = attrs |> Map.get("instructions", "") |> String.trim()
    fields = attrs |> Map.get("fields", "") |> String.split(~r/[,\s]+/, trim: true) |> Enum.uniq()

    results =
      attrs |> Map.get("results", "") |> String.split(~r/[,\s]+/, trim: true) |> Enum.uniq()

    used = @placeholder |> Regex.scan(instructions) |> Enum.map(&List.last/1) |> Enum.uniq()
    map = Map.get(attrs, "map", "")

    credential =
      case attrs |> Map.get("credential", "") |> to_string() |> String.trim() do
        "" -> nil
        name -> name
      end

    problem =
      cond do
        name == "" or String.length(name) > 80 ->
          "A job needs a name of at most 80 characters."

        map not in Enum.map(maps(), &elem(&1, 0)) ->
          "Choose one of the maps."

        instructions == "" or String.length(instructions) > 4000 ->
          "A job needs instructions of at most 4000 characters."

        length(fields) > @max_fields ->
          "A job can have at most #{@max_fields} fields."

        bad = Enum.find(fields, &(not Regex.match?(@ident, &1))) ->
          "#{inspect(bad)} is not a field name: use lowercase letters, digits and _."

        missing = Enum.find(used, &(&1 not in fields)) ->
          "The instructions use {{#{missing}}}, which is not one of the fields."

        unused = Enum.find(fields, &(&1 not in used)) ->
          "The field #{unused} is not used in the instructions: write {{#{unused}}} where its value goes."

        length(results) > @max_fields ->
          "A job can have at most #{@max_fields} result columns."

        bad = Enum.find(results, &(not Regex.match?(@ident, &1))) ->
          "#{inspect(bad)} is not a column name: use lowercase letters, digits and _."

        both = Enum.find(results, &(&1 in fields)) ->
          "#{both} is both a field and a result column: give them different names."

        why = credential && credential_problem(credential, map) ->
          why

        true ->
          nil
      end

    if problem do
      {:error, problem}
    else
      (job || %Job{created_by: by})
      |> Ecto.Changeset.change(
        name: name,
        map: map,
        instructions: instructions,
        fields: Enum.join(fields, ","),
        results: Enum.join(results, ","),
        credential: credential
      )
      |> Ecto.Changeset.unique_constraint(:name)
      |> Repo.insert_or_update()
      |> case do
        {:ok, job} -> {:ok, job}
        {:error, _} -> {:error, "There is already a job called #{name}."}
      end
    end
  end

  # A job may name only a credential for its own map's site.
  defp credential_problem(name, map_file) do
    with {:ok, path} <- map_path(map_file),
         {:ok, map} <- Aperture.MapFile.load(path),
         :ok <- Aperture.Credentials.check(name, map) do
      nil
    else
      {:error, why} when is_binary(why) -> why
      _ -> "Choose one of the maps."
    end
  end

  @doc "What the agent is asked, with the values in place. {:ok, prompt} or {:error, reason}."
  def prompt(%Job{} = job, values) when is_map(values) do
    bad =
      Enum.find_value(fields(job), fn f ->
        v = values[f]

        cond do
          not is_binary(v) or String.trim(v) == "" -> "#{f} is needed."
          String.length(v) > @max_value -> "#{f} is longer than #{@max_value} characters."
          true -> nil
        end
      end)

    if bad do
      {:error, bad}
    else
      {:ok, Regex.replace(@placeholder, job.instructions, fn _, f -> String.trim(values[f]) end)}
    end
  end

  # --- runs ------------------------------------------------------------------------------------

  @doc "Queues a run of the job with these values, started by this person. {:ok, run} or {:error, reason}."
  def start(%Job{} = job, values, %{email: by}) do
    with {:ok, prompt} <- prompt(job, values) do
      run =
        Repo.insert!(%Run{
          job_id: job.id,
          job_name: job.name,
          map: job.map,
          credential: job.credential,
          prompt: prompt,
          values: Jason.encode!(Map.take(values, fields(job))),
          started_by: by,
          columns: job.results,
          status: "queued"
        })

      Aperture.Runner.poke()
      {:ok, run}
    end
  end

  # --- a list that starts a run for each row ------------------------------------------------------

  @max_rows 500
  @max_file 1_000_000
  # Columns the output adds beside the list's own.
  @added ~w(run status reported answer)

  @doc """
  Starts the job once for each row of a list (CSV text with a header row). The header must name
  every field of the job; other columns are kept and come back in the output. Nothing is started
  unless every row is good. {:ok, batch} or {:error, reasons}.
  """
  def start_batch(%Job{} = job, file_name, text, %{email: by}) when is_binary(text) do
    fields = fields(job)

    with :ok <-
           if(fields == [],
             do: {:error, ["This job has no fields, so a list has nothing to fill in."]},
             else: :ok
           ),
         :ok <-
           if(byte_size(text) > @max_file,
             do: {:error, ["The file is larger than 1 MB."]},
             else: :ok
           ),
         {:ok, [header | rows]} <- decoded(text),
         shown = Enum.map(header, &String.trim/1),
         # A column is a field's whatever its capitals: spreadsheets write Subject for subject.
         header =
           Enum.map(shown, &if(String.downcase(&1) in fields, do: String.downcase(&1), else: &1)),
         :ok <- header_ok(header, shown, fields, results(job)),
         :ok <- rows_ok(job, header, rows) do
      Repo.transaction(fn ->
        batch =
          Repo.insert!(%Batch{
            job_id: job.id,
            job_name: job.name,
            file_name: file_name |> Path.basename() |> String.slice(0, 120),
            started_by: by,
            header: Jason.encode!(shown),
            rows: Jason.encode!(rows),
            columns: job.results
          })

        for {row, index} <- Enum.with_index(rows) do
          values = header |> Enum.zip(row) |> Map.new() |> Map.take(fields)
          {:ok, prompt} = prompt(job, values)

          Repo.insert!(%Run{
            job_id: job.id,
            job_name: job.name,
            map: job.map,
            credential: job.credential,
            prompt: prompt,
            values: Jason.encode!(values),
            started_by: by,
            columns: job.results,
            status: "queued",
            batch_id: batch.id,
            row: index
          })
        end

        batch
      end)
      |> case do
        {:ok, batch} ->
          Aperture.Runner.poke()
          {:ok, batch}

        {:error, _} ->
          {:error, ["The list could not be saved."]}
      end
    end
  end

  defp decoded(text) do
    case Aperture.CSV.decode(text) do
      {:ok, [_header, _ | _] = rows} -> {:ok, rows}
      {:ok, _} -> {:error, ["The list needs a header row and at least one row under it."]}
      {:error, why} -> {:error, [why]}
    end
  end

  defp header_ok(header, shown, fields, results) do
    cond do
      "" in header ->
        {:error, ["A column in the header row has no name."]}

      (dup = Enum.find(header -- Enum.uniq(header), & &1)) != nil ->
        {:error, ["The column #{dup} is in the header row twice."]}

      (missing = fields -- header) != [] ->
        {:error,
         [
           "The header row lacks: #{Enum.join(missing, ", ")}. This job needs: #{Enum.join(fields, ", ")}. " <>
             "The header row has: #{Enum.join(shown, ", ")}." <> separator_hint(shown)
         ]}

      (clash = Enum.find(header, &(&1 in @added or &1 in results))) != nil ->
        {:error, ["The column #{clash} has a name the output uses. Rename it in the list."]}

      true ->
        :ok
    end
  end

  # A file separated by something else reads as one column.
  defp separator_hint([only]) do
    cond do
      String.contains?(only, ";") ->
        " It looks separated by semicolons; save it separated by commas."

      String.contains?(only, "\t") ->
        " It looks separated by tabs; save it separated by commas."

      true ->
        ""
    end
  end

  defp separator_hint(_), do: ""

  # Row numbers are the file's, where the header is row 1.
  defp rows_ok(job, header, rows) do
    width = length(header)

    problems =
      if length(rows) > @max_rows do
        ["The list has #{length(rows)} rows; at most #{@max_rows} can be started at once."]
      else
        rows
        |> Enum.with_index(2)
        |> Enum.flat_map(fn {row, line} ->
          with true <- length(row) == width,
               {:ok, _} <- prompt(job, header |> Enum.zip(row) |> Map.new()) do
            []
          else
            false -> ["Row #{line} has #{length(row)} cells; the header has #{width}."]
            {:error, why} -> ["Row #{line}: #{why}"]
          end
        end)
      end

    case problems do
      [] ->
        :ok

      _ ->
        {:error,
         Enum.take(problems, 10) ++
           if(length(problems) > 10, do: ["And #{length(problems) - 10} more."], else: [])}
    end
  end

  def batch(id), do: Repo.get(Batch, id)
  def batches(limit \\ 20), do: Repo.all(from b in Batch, order_by: [desc: b.id], limit: ^limit)

  def batch_runs(%Batch{id: id}),
    do: Repo.all(from r in Run, where: r.batch_id == ^id, order_by: r.row)

  @doc "How many of a batch's runs have each status."
  def batch_counts(%Batch{id: id}),
    do:
      Repo.all(
        from r in Run, where: r.batch_id == ^id, group_by: r.status, select: {r.status, count()}
      )
      |> Map.new()

  @doc "Stops every run of the batch that has not ended."
  def stop_batch(%Batch{} = batch) do
    # Last row first, so that stopping the one under way does not start the next.
    for run <- Enum.reverse(batch_runs(batch)),
        run.status in ~w(queued running),
        do: Aperture.Runner.stop(run.id)

    :ok
  end

  @doc "A batch as CSV: the list as it was uploaded, with for each row its run, how it ended and what was reported."
  def batch_csv(%Batch{} = batch) do
    columns = String.split(batch.columns, ",", trim: true)
    runs = Map.new(batch_runs(batch), &{&1.row, &1})

    rows =
      for {row, index} <- Enum.with_index(Jason.decode!(batch.rows)) do
        run = runs[index]
        reported = run && reported(run)

        row ++
          [run && run.id, run && run.status] ++
          Enum.map(columns, &(reported && reported[&1])) ++
          [if(reported, do: "yes", else: "no"), run && run.result]
      end

    Aperture.CSV.encode([
      Jason.decode!(batch.header) ++ ~w(run status) ++ columns ++ ~w(reported answer) | rows
    ])
  end

  def run(id), do: Repo.get(Run, id)
  def runs(limit \\ 50), do: Repo.all(from r in Run, order_by: [desc: r.id], limit: ^limit)
  def running, do: Repo.one(from r in Run, where: r.status == "running", limit: 1)

  def next_queued,
    do: Repo.one(from r in Run, where: r.status == "queued", order_by: r.id, limit: 1)

  def values(%Run{values: json}), do: Jason.decode!(json)

  def columns(%Run{columns: columns}), do: String.split(columns, ",", trim: true)

  @doc "What the agent reported for a run: a map of column to text, or nil if it reported nothing."
  def reported(%Run{report: nil}), do: nil
  def reported(%Run{report: json}), do: Jason.decode!(json)

  # --- the result the agent reports --------------------------------------------------------------

  @max_report 2000

  @doc "The run whose agent is at work now, for the `report` tool: set by the runner, nil otherwise."
  def reporting, do: :persistent_term.get({Aperture, :reporting}, nil)
  def reporting(run_id), do: :persistent_term.put({Aperture, :reporting}, run_id)

  @doc "The columns the agent at work now is to report, or [] when there is nothing to report."
  def report_columns do
    with id when not is_nil(id) <- reporting(),
         %Run{} = run <- run(id),
         do: columns(run),
         else: (_ -> [])
  end

  @doc """
  Takes what the agent reports: one text value for each of the run's columns and nothing else.
  A later report replaces an earlier one. The session writes the attempt to the audit log.
  """
  def report(values) when is_map(values) do
    values = Map.new(values, fn {k, v} -> {to_string(k), v} end)
    run = reporting() && run(reporting())
    columns = if run, do: columns(run), else: []

    problem =
      cond do
        columns == [] ->
          "There is nothing to report in this run."

        missing = Enum.find(columns, &(not is_binary(values[&1]))) ->
          "#{missing} is missing or is not text: give every column, with an empty text where there is nothing."

        extra = Enum.find(Map.keys(values), &(&1 not in columns)) ->
          "#{extra} is not one of the columns."

        long = Enum.find(columns, &(String.length(values[&1]) > @max_report)) ->
          "#{long} is longer than #{@max_report} characters."

        true ->
          nil
      end

    Aperture.Session.noted("report", values, problem)

    if problem do
      {:error, problem}
    else
      mark(run, report: Jason.encode!(values))
      :ok
    end
  end

  # --- what the agent needed and the map does not have -------------------------------------------

  @max_need 1000
  @max_requests 5

  @doc """
  Takes the agent's word that the task needs something no action does. It is kept as a request
  for whoever writes the map, with the page it was made on. Nothing becomes available because
  of it. The session writes the attempt to the audit log. :ok or {:error, reason}.
  """
  def ask(values) when is_map(values) do
    values = Map.new(values, fn {k, v} -> {to_string(k), v} end)
    run = reporting() && run(reporting())
    need = values["need"]

    problem =
      cond do
        is_nil(run) ->
          "There is no run to pass this on from."

        not is_binary(need) or String.trim(need) == "" ->
          "need is missing: say what you needed to do, and on which page."

        Map.keys(values) != ["need"] ->
          "Give need and nothing else."

        String.length(need) > @max_need ->
          "need is longer than #{@max_need} characters."

        length(asked(run)) >= @max_requests ->
          "This run has already asked #{@max_requests} times. Finish with what you can do."

        true ->
          nil
      end

    at = Aperture.Session.noted("request_action", values, problem)

    if problem do
      {:error, problem}
    else
      Repo.insert!(%Request{
        run_id: run.id,
        job_name: run.job_name,
        map: run.map,
        state: at.state,
        url: at.url,
        need: String.trim(need)
      })

      :ok
    end
  end

  @doc "What a run asked for, oldest first."
  def asked(%Run{id: id}), do: Repo.all(from q in Request, where: q.run_id == ^id, order_by: q.id)

  @doc "Requests, newest first: those still open, or with `:all` every one."
  def requests(which \\ :open) do
    query = from q in Request, order_by: [desc: q.id], limit: 200
    Repo.all(if which == :open, do: where(query, [q], q.status == "open"), else: query)
  end

  def request(id), do: Repo.get(Request, id)

  @doc "An author closes a request: the map now has the action (done), or it should not (dismissed)."
  def close(%Request{} = request, status, %{email: by}) when status in ~w(done dismissed),
    do: request |> Ecto.Changeset.change(status: status, closed_by: by) |> Repo.update!()

  @doc "A run as CSV: a header row and one row. Who, when, how it ended, its values, what was reported."
  def csv(%Run{} = run) do
    given = values(run)
    fields = Map.keys(given) |> Enum.sort()
    columns = columns(run)
    reported = reported(run)

    Aperture.CSV.encode([
      ~w(run job status started_by started_at finished_at) ++
        fields ++ columns ++ ~w(reported answer),
      [run.id, run.job_name, run.status, run.started_by, run.started_at, run.finished_at] ++
        Enum.map(fields, &given[&1]) ++
        Enum.map(columns, &(reported && reported[&1])) ++
        [if(reported, do: "yes", else: "no"), run.result]
    ])
  end

  @doc "Records how a run stands now."
  def mark(%Run{} = run, changes),
    do: run |> Ecto.Changeset.change(changes) |> Repo.update!()

  @doc """
  Called when the broker starts. A run that was under way when it last stopped did not finish,
  and one that was waiting is not started behind anyone's back: a person starts it again.
  """
  def fail_interrupted do
    for run <- Repo.all(from r in Run, where: r.status in ["running", "queued"]) do
      {status, why} =
        if run.status == "running",
          do: {"failed", "The broker stopped while this ran."},
          else: {"stopped", "The broker restarted before this started."}

      mark(run, status: status, result: why, finished_at: now())
    end
  end

  def now, do: DateTime.truncate(DateTime.utc_now(), :second)

  @doc "Where the agent's own output for a run is kept."
  def transcript_path(%Run{id: id}), do: Path.join([".local", "runs", "#{id}.jsonl"])

  @doc "What the agent did, read from its output: a list of {:call, name, args}, {:say, text} and {:final, text}."
  def transcript(%Run{} = run) do
    case File.read(transcript_path(run)) do
      {:ok, text} ->
        for line <- String.split(text, "\n", trim: true), item <- items(line), do: item

      _ ->
        []
    end
  end

  @doc """
  How a run ended, from the agent's exit status and output: {status, what to show}. An agent that
  started without Aperture's tools did nothing, whatever it says and however cleanly it ended.
  """
  def outcome(exit, out) do
    lines = String.split(out, "\n", trim: true)
    final = lines |> Enum.flat_map(&items/1) |> Enum.find(&match?({:final, _, _}, &1))

    cond do
      Enum.any?(lines, &no_tools?/1) ->
        {"failed", "The agent started without Aperture's tools, so it did nothing."}

      exit == :timeout ->
        {"failed", "The agent ran out of time."}

      match?({:final, _, false}, final) and exit == 0 ->
        {"done", elem(final, 1)}

      final ->
        {"failed", elem(final, 1)}

      true ->
        {"failed", "The agent ended without an answer (exit #{inspect(exit)})."}
    end
  end

  # Claude Code's first line lists the tools it started with.
  defp no_tools?(line) do
    case Jason.decode(line) do
      {:ok, %{"type" => "system", "subtype" => "init"} = init} ->
        not Enum.any?(init["tools"] || [], &String.starts_with?(&1, "mcp__aperture__"))

      _ ->
        false
    end
  end

  @doc false
  def items(line) do
    case Jason.decode(line) do
      {:ok, %{"type" => "assistant", "message" => %{"content" => content}}}
      when is_list(content) ->
        Enum.flat_map(content, fn
          %{"type" => "tool_use", "name" => name, "input" => input} ->
            [{:call, String.replace_prefix(name, "mcp__aperture__", ""), Jason.encode!(input)}]

          %{"type" => "text", "text" => text} ->
            [{:say, text}]

          _ ->
            []
        end)

      {:ok, %{"type" => "result"} = e} ->
        [{:final, to_string(e["result"] || ""), e["is_error"] == true}]

      _ ->
        []
    end
  end
end
