defmodule Mix.Tasks.Aperture.Record do
  @shortdoc "Records what you click in a browser and writes the draft of a map"
  @moduledoc """
  A map author's tool. Opens a browser window on a page. Click, type and choose as the agent
  should later be able to; each thing is printed as it is noted. Close the window when done, and
  the draft of a map is written.

      mix aperture.record URL
      mix aperture.record URL --out drafts/shop.yaml --app shop

  Without `--out` the draft is written to `.local/drafts/`. What is typed is never noted, only
  which field was typed into.

  The draft validates, and it is a draft: read the comments at its top. Sign in by hand in the
  window if the site needs it, and take the sign-in's own actions out of the draft afterwards;
  the broker signs in for the agent (a map's `login`).

  This is for the person writing a map and runs on their word. The agent has nothing like it. A
  draft holds the site's own words: do not commit one from a site that is not yours.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: [out: :string, app: :string])

    url =
      List.first(rest) || Mix.raise("Usage: mix aperture.record URL [--out FILE] [--app NAME]")

    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:jason)

    node = System.find_executable("node") || Mix.raise("node not found")
    script = Application.app_dir(:aperture, "priv/driver/record.mjs")

    # The recorder's own lines (what it noted) go straight to the terminal; its result comes back.
    {out, status} = System.cmd(node, [script, url])
    if status != 0, do: Mix.raise("The recorder stopped (#{status}).")

    recording =
      with line when is_binary(line) <- out |> String.split("\n", trim: true) |> List.last(),
           {:ok, %{"start" => _, "events" => events} = recording} when is_list(events) <-
             Jason.decode(line) do
        recording
      else
        _ -> Mix.raise("The recorder ended without a recording.")
      end

    {yaml, notes} = Aperture.Recorder.draft(recording, opts[:app])

    path =
      opts[:out] ||
        Path.join([".local", "drafts", "#{System.os_time(:second)}.yaml"])

    File.mkdir_p!(Path.dirname(path))
    File.write!(path, yaml)

    unused =
      if notes == [],
        do: "",
        else: " #{length(notes)} things could not be used; see the end of the file."

    case Aperture.MapFile.parse(yaml) do
      {:ok, map} ->
        Mix.shell().info(
          "Wrote #{path}: #{map_size(map.states)} pages, #{map_size(map.actions)} actions." <>
            unused
        )

      {:error, errors} ->
        Mix.shell().info(
          "Wrote #{path}, which is not a map yet: #{Enum.join(errors, "; ")}." <> unused
        )
    end
  end
end
