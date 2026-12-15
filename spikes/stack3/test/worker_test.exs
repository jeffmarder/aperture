defmodule ApertureSpike.WorkerTest do
  use ExUnit.Case, async: true
  alias ApertureSpike.Worker

  @ok ~w(run --rm --network aperture-agents --read-only --cap-drop=ALL --security-opt=no-new-privileges -v /a:/x image)

  test "a hardened argument list passes" do
    assert :ok = Worker.assert_safe_spawn!(@ok, ["/a"])
  end

  test "weakening flags, other networks and other mounts are refused" do
    for bad <- [
          ["--privileged"],
          ["--cap-add=NET_ADMIN"],
          ["--network=host"],
          ["--network", "podman"],
          ["--dns", "1.1.1.1"],
          ["-v", "/etc:/x"]
        ] do
      assert_raise RuntimeError, fn -> Worker.assert_safe_spawn!(@ok ++ bad, ["/a"]) end
    end
  end

  test "a missing hardening flag is refused" do
    assert_raise RuntimeError, fn -> Worker.assert_safe_spawn!(@ok -- ["--read-only"], ["/a"]) end
  end

  test "Claude Code gets no built-in tools and only Aperture's MCP server" do
    args = Worker.claude_args("hi")
    assert ["--tools", ""] == Enum.slice(args, Enum.find_index(args, &(&1 == "--tools")), 2)
    assert "--strict-mcp-config" in args

    assert ["--allowedTools", "mcp__aperture__*"] ==
             Enum.slice(args, Enum.find_index(args, &(&1 == "--allowedTools")), 2)
  end

  test "loopback resolvers are left out" do
    assert ["10.0.0.1"] ==
             Worker.usable_resolvers(
               "nameserver 127.0.0.53\nnameserver 10.0.0.1\nnameserver ::1\n"
             )
  end
end
