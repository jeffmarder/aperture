defmodule Aperture.Unmapped do
  @moduledoc """
  Records a call to a name that is no tool. The MCP library answers such a call itself, so the
  broker would never hear of it: an attempt nobody recorded. This plug stands in front of the
  library, reads the request, and has the session write the attempt to the audit log. It then
  hands the request on untouched; the library still gives the answer.
  """
  @behaviour Plug
  import Plug.Conn

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%{method: "POST"} = conn, _opts) do
    case read_body(conn, length: 4_000_000) do
      {:ok, body, conn} ->
        note(body)
        # The library takes a body that was already read from here.
        %{conn | body_params: body}

      _ ->
        conn |> send_resp(413, "request too large") |> halt()
    end
  end

  def call(conn, _opts), do: conn

  defp note(body) do
    with {:ok, %{"method" => "tools/call", "params" => %{"name" => name} = params}} <-
           Jason.decode(body),
         true <- is_binary(name) and name not in Aperture.MCP.tool_names() do
      args = if is_map(params["arguments"]), do: params["arguments"], else: %{}

      try do
        Aperture.Session.noted(String.slice(name, 0, 80), args, :unknown)
      catch
        :exit, _ -> :ok
      end
    end

    :ok
  end
end
