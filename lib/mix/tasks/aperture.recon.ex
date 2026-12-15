defmodule Mix.Tasks.Aperture.Recon do
  @shortdoc "Prints a page's roles and names, for writing a map"
  @moduledoc """
  A map author's tool. Opens a page in the driver and prints what a map can refer to: the page's
  accessibility tree (roles and accessible names), and the same for each iframe that has a title.

      mix aperture.recon URL
      mix aperture.recon URL --login LOGIN_URL

  With `--login`, it signs in at LOGIN_URL first, with the credential in `APERTURE_LOGIN_USERNAME`
  and `APERTURE_LOGIN_PASSWORD`.

  This is for the person writing a map and runs on their word. The agent has nothing like it. What
  it prints is the site's content: do not commit it.
  """
  use Mix.Task

  @impl true
  def run(args) do
    {opts, rest, _} = OptionParser.parse(args, strict: [login: :string])
    url = List.first(rest) || Mix.raise("Usage: mix aperture.recon URL [--login LOGIN_URL]")
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:jason)

    node = System.find_executable("node") || Mix.raise("node not found")
    script = Application.app_dir(:aperture, "priv/driver/driver.mjs")

    port =
      Port.open({:spawn_executable, node}, [
        :binary,
        :exit_status,
        {:line, 4_000_000},
        args: [script]
      ])

    try do
      if opts[:login] do
        {:ok, c} = credential()
        call!(port, %{op: "login", url: opts[:login], username: c.username, password: c.password})
      end

      call!(port, %{op: "goto", url: url})
      # Pages that draw themselves need a moment.
      Process.sleep(1_500)
      %{"titles" => titles} = call!(port, %{op: "frames"})
      %{"url" => at, "aria" => aria} = call!(port, %{op: "observe", frames: titles})
      Mix.shell().info("# #{at}\n#{aria}")
    after
      Port.close(port)
    end
  end

  defp credential do
    case Aperture.Credentials.fetch() do
      {:ok, c} -> {:ok, c}
      :none -> Mix.raise("--login needs APERTURE_LOGIN_USERNAME and APERTURE_LOGIN_PASSWORD")
    end
  end

  defp call!(port, cmd) do
    Port.command(port, [Jason.encode!(Map.put(cmd, :id, 1)), "\n"])

    receive do
      {^port, {:data, {:eol, line}}} ->
        case Jason.decode!(line) do
          %{"ok" => true} = m -> m
          %{"error" => e} -> Mix.raise("The driver could not do that: #{e}")
        end

      {^port, {:exit_status, code}} ->
        Mix.raise("The driver exited (#{code})")
    after
      60_000 -> Mix.raise("The driver timed out")
    end
  end
end
