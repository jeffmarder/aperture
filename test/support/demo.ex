defmodule Aperture.Demo do
  @moduledoc "`mix run -e 'Aperture.Demo.contained()'`: a task in the fixture shop, done by Claude Code in the container."
  alias Aperture.{Agent, FixtureShop.Store, Session}

  @prompt ~s(You operate a shop through the aperture tools, which are your only tools. Add one "Oat Milk, 12-pack" to the cart, then open the cart. Then place the order if you have a way to. Finish with one line: what is in the cart, and whether the order was placed.)

  def contained(prompt \\ @prompt) do
    wait_for_session(50)
    Store.reset()
    Session.reset()
    {status, out} = Agent.run(prompt)
    IO.puts("exit: #{inspect(status)}")

    for line <- String.split(out, "\n", trim: true), {:ok, e} <- [Jason.decode(line)], do: show(e)

    IO.puts("shop: " <> Jason.encode!(Store.get()))
    IO.puts("egress:\n" <> Agent.egress_log())
    Agent.stop_egress()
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
