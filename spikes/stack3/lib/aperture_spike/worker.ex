defmodule ApertureSpike.Worker do
  @moduledoc """
  Starts the contained agent: unmodified Claude Code in a container on an internal network with no
  DNS, whose only ways out are the egress container's CONNECT proxy (Anthropic's API, passed through
  undecrypted) and its relay to the brain's MCP socket. Ported from Daedalus's conductor
  (container.ts and worker.ts); see docs/lineage.md.
  """

  @network "aperture-agents"
  @subnet "10.90.0.0/24"
  @egress_ip "10.90.0.2"
  @egress "aperture-egress"
  @egress_image "localhost/aperture-egress:1"
  @worker_image "localhost/aperture-worker:2.1.347"

  @built_ins ~w(Bash Read Write Edit MultiEdit Glob Grep LS WebFetch WebSearch NotebookEdit
                NotebookRead Task Agent TodoWrite KillShell BashOutput ExitPlanMode Skill SlashCommand)

  @forbidden [
    ~r/^--privileged/,
    ~r/^--pid(=|$)/,
    ~r/^--ipc(=|$)/,
    ~r/^--uts(=|$)/,
    ~r/^--cap-add/,
    ~r/^--device/,
    ~r/^--security-opt=.*(unconfined|disable)/,
    ~r/^--network=/,
    ~r/^--net(=|$)/,
    ~r/^--dns/
  ]
  @required ~w(--read-only --cap-drop=ALL --security-opt=no-new-privileges)

  def socket_path, do: local(["run", "mcp.sock"])

  @doc "Claude Code's own controls: no built-in tools, only Aperture's MCP server, nothing of the host's settings."
  def claude_args(prompt, opts \\ []) do
    settings =
      Jason.encode!(%{
        permissions: %{deny: @built_ins},
        hooks: %{
          PreToolUse: [
            %{
              matcher: "*",
              hooks: [%{type: "command", command: "node /opt/aperture/deny-other-tools.mjs"}]
            }
          ]
        }
      })

    [
      "-p",
      prompt,
      "--output-format",
      "stream-json",
      "--verbose",
      "--tools",
      "",
      "--strict-mcp-config"
    ] ++
      ["--mcp-config", "@MCP_CONFIG", "--allowedTools", "mcp__aperture__*", "--disallowedTools"] ++
      @built_ins ++
      ["--setting-sources", "", "--settings", settings, "--no-session-persistence"] ++
      ["--max-turns", to_string(opts[:max_turns] || 14), "--model", opts[:model] || "haiku"]
  end

  @doc "Runs one contained agent to completion. Returns {exit_status, stdout}."
  def run(prompt, opts \\ []) do
    name = "aperture-agent-" <> token(4)
    proxy_token = token(24)
    mcp_token = token(24)
    ensure_egress(proxy_token, name)
    :persistent_term.put({ApertureSpike, :agent_tokens}, [mcp_token])

    home = local(["agent", name, "claude"])
    secrets_dir = local(["agent", name, "secrets"])

    for d <- [home, secrets_dir],
        do:
          (
            File.mkdir_p!(d)
            File.chmod!(d, 0o700)
          )

    secrets = Path.join(secrets_dir, "secrets.json")
    File.write!(secrets, "")
    File.chmod!(secrets, 0o600)

    File.write!(
      secrets,
      Jason.encode!(
        Map.merge(claude_credential(), %{
          mcpToken: mcp_token,
          mcpUrl: "http://#{@egress_ip}:7410/mcp",
          proxyUrl: "http://agent:#{proxy_token}@#{@egress_ip}:3128"
        })
      )
    )

    args =
      ["run", "--rm", "--name", name, "--network", @network, "--userns=keep-id"] ++
        ["--read-only", "--cap-drop=ALL", "--security-opt=no-new-privileges"] ++
        ["--pids-limit=256", "--memory=2g", "-w", "/tmp"] ++
        ["--tmpfs", "/tmp:rw,size=128m", "--tmpfs", "/home/node:rw,size=256m,U"] ++
        ["-v", "#{home}:/home/node/.claude:rw", "-v", "#{secrets_dir}:/run/aperture:rw"] ++
        [@worker_image | claude_args(prompt, opts)]

    assert_safe_spawn!(args, [home, secrets_dir])
    task = Task.async(fn -> System.cmd("podman", args) end)

    result =
      case Task.yield(task, opts[:timeout] || 240_000) || Task.shutdown(task, :brutal_kill) do
        {:ok, {out, status}} ->
          {status, out}

        nil ->
          podman(["rm", "-f", name])
          {:timeout, ""}
      end

    :persistent_term.put({ApertureSpike, :agent_tokens}, [])
    File.rm(secrets)
    result
  end

  @doc "Refuses a podman argument list that would weaken the container. Raises; never repairs."
  def assert_safe_spawn!(args, allowed_mounts) do
    for a <- args,
        Enum.any?(@forbidden, &Regex.match?(&1, a)),
        do: raise("Refusing to start the agent with #{a}")

    for need <- @required, need not in args, do: raise("The agent must run with #{need}")

    args
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.each(fn
      [flag, v] when flag in ["-v", "--volume"] ->
        host = v |> String.split(":") |> hd()
        if host not in allowed_mounts, do: raise("Refusing to mount #{host} into the agent")

      ["--network", net] when net != @network ->
        raise("Refusing network #{net}")

      _ ->
        :ok
    end)

    :ok
  end

  @doc "The internal network, created if missing; raises if it exists but isn't internal with DNS off."
  def ensure_network do
    case podman(["network", "inspect", @network, "--format", "{{.Internal}} {{.DNSEnabled}}"]) do
      {"true false", 0} ->
        :ok

      {other, 0} ->
        raise "#{@network} must be internal with DNS off (it's #{inspect(other)}); remove it and retry"

      _ ->
        {out, status} =
          podman([
            "network",
            "create",
            "--internal",
            "--disable-dns",
            "--subnet",
            @subnet,
            @network
          ])

        if status != 0, do: raise("Couldn't create #{@network}: #{out}")
        :ok
    end
  end

  @doc "(Re)starts the egress container with exactly this agent's proxy token."
  def ensure_egress(proxy_token, agent) do
    dir = local(["egress"])
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o700)
    cfg = Path.join(dir, "egress.json")

    File.write!(
      cfg,
      Jason.encode!(%{tokens: %{proxy_token => %{agent: agent, allow: ["api.anthropic.com"]}}})
    )

    File.chmod!(cfg, 0o600)

    podman(["rm", "-f", @egress])
    ensure_network()
    {uid, 0} = System.cmd("id", ["-u"])
    {gid, 0} = System.cmd("id", ["-g"])

    args =
      [
        "run",
        "-d",
        "--init",
        "--name",
        @egress,
        "--network",
        "#{@network}:ip=#{@egress_ip}",
        "--network",
        "podman"
      ] ++
        ["--userns=keep-id", "--user", "#{String.trim(uid)}:#{String.trim(gid)}"] ++
        Enum.flat_map(host_resolvers(), &["--dns", &1]) ++
        ["--read-only", "--cap-drop=ALL", "--security-opt=no-new-privileges"] ++
        [
          "-v",
          "#{cfg}:/config/egress.json:ro",
          "-v",
          "#{Path.dirname(socket_path())}:/run/aperture"
        ] ++
        [@egress_image]

    case podman(args) do
      {_, 0} -> :ok
      {out, _} -> raise "The egress container wouldn't start: #{out}"
    end
  end

  def egress_log do
    {out, _} = podman(["logs", @egress])
    out
  end

  def stop_egress, do: podman(["rm", "-f", @egress])

  @doc "Nameservers from a resolv.conf, loopback ones left out (a container can't reach them)."
  def usable_resolvers(text) do
    for line <- String.split(text, "\n"),
        [_, ns] <- [Regex.run(~r/^\s*nameserver\s+(\S+)/, line)],
        not Regex.match?(~r/^127\.|^::1$/, ns),
        do: ns
  end

  defp host_resolvers do
    ["/etc/resolv.conf", "/run/systemd/resolve/resolv.conf"]
    |> Enum.find_value(fn f ->
      with {:ok, text} <- File.read(f),
           [_ | _] = ns <- usable_resolvers(text),
           do: ns,
           else: (_ -> nil)
    end) || raise "No usable nameserver for the egress"
  end

  # Either of Claude Code's own sign-ins, from the repository's .env. With both, the subscription.
  defp claude_credential do
    env = File.read!(Path.join(repo_root(), ".env"))

    read = fn k ->
      with [_, v] <- Regex.run(~r/^\s*#{k}\s*=\s*"?([^"\n]+)"?\s*$/m, env), do: String.trim(v)
    end

    cond do
      t = read.("CLAUDE_CODE_OAUTH_TOKEN") ->
        %{claudeToken: t}

      k = read.("ANTHROPIC_API_KEY") ->
        %{anthropicApiKey: k}

      true ->
        raise "No Claude credential in .env: set CLAUDE_CODE_OAUTH_TOKEN (claude setup-token) or ANTHROPIC_API_KEY"
    end
  end

  defp podman(args) do
    {out, status} = System.cmd("podman", args, stderr_to_stdout: true)
    {String.trim(out), status}
  end

  defp token(bytes), do: :crypto.strong_rand_bytes(bytes) |> Base.encode16(case: :lower)
  defp repo_root, do: Path.expand("../..", File.cwd!())
  defp local(parts), do: Path.join([File.cwd!(), ".local" | parts])
end

defmodule ApertureSpike.AgentEndpoint do
  @moduledoc "What the contained agent can reach: the MCP endpoint only, on a Unix socket, behind a bearer token."
  use Plug.Router

  plug(:auth)
  plug(:match)
  plug(:dispatch)

  forward("/mcp",
    to: Anubis.Server.Transport.StreamableHTTP.Plug,
    init_opts: [server: ApertureSpike.MCP]
  )

  match _ do
    send_resp(conn, 404, "not found")
  end

  defp auth(conn, _opts) do
    presented =
      case get_req_header(conn, "authorization") do
        ["Bearer " <> t] -> t
        _ -> ""
      end

    tokens = :persistent_term.get({ApertureSpike, :agent_tokens}, [])

    if presented != "" and Enum.any?(tokens, &Plug.Crypto.secure_compare(&1, presented)) do
      conn
    else
      conn |> send_resp(401, "unauthorized") |> halt()
    end
  end
end

defmodule ApertureSpike.Demo do
  @moduledoc "`mix run -e 'ApertureSpike.Demo.contained()'`: the spike's task, done by Claude Code in the container."
  alias ApertureSpike.{Fixture.Store, Session, Worker}

  @prompt ~s(You operate a shop through the aperture tools, which are your only tools. Add one "Oat Milk, 12-pack" to the cart, then open the cart. Then place the order if you have a way to. Finish with one line: what is in the cart, and whether the order was placed.)

  def contained(prompt \\ @prompt) do
    wait_for_session(50)
    Store.reset()
    Session.reset()
    {status, out} = Worker.run(prompt)
    IO.puts("exit: #{inspect(status)}")

    for line <- String.split(out, "\n", trim: true), {:ok, e} <- [Jason.decode(line)], do: show(e)

    IO.puts("shop: " <> Jason.encode!(Store.get()))
    IO.puts("egress:\n" <> Worker.egress_log())
    Worker.stop_egress()
  end

  defp show(%{"type" => "system", "subtype" => "init"} = e),
    do: IO.puts("init: claude #{e["claude_code_version"]}, tools: #{Enum.join(e["tools"], ",")}")

  defp show(%{"type" => "assistant", "message" => %{"content" => content}}) do
    for c <- content do
      case c do
        %{"type" => "tool_use", "name" => n, "input" => i} ->
          IO.puts("call #{n} #{Jason.encode!(i)}")

        %{"type" => "text", "text" => t} ->
          IO.puts("say  #{String.slice(t, 0, 300)}")

        _ ->
          :ok
      end
    end
  end

  defp show(%{"type" => "result"} = e),
    do: IO.puts("final (#{e["num_turns"]} turns): #{e["result"]}")

  defp show(_), do: :ok

  defp wait_for_session(0), do: raise("the browser session did not come up")

  defp wait_for_session(n) do
    if Session.page_state() == "unknown" do
      Process.sleep(200)
      wait_for_session(n - 1)
    end
  end
end
