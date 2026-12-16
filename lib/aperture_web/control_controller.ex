defmodule ApertureWeb.ControlController do
  @moduledoc "The two plain requests behind the control room: the picture of the browser, and a decision."
  use Phoenix.Controller, formats: [:html]
  alias Aperture.Session

  @doc "The newest frame of the screencast."
  def frame(conn, _params) do
    with %{frames: dir} when is_binary(dir) <- Session.info(),
         {:ok, jpeg} <- File.read(Path.join(dir, "latest.jpg")) do
      conn |> put_resp_content_type("image/jpeg") |> send_resp(200, jpeg)
    else
      _ -> send_resp(conn, 404, "no frame")
    end
  end

  @doc "An approver's decision on the held action. The audit log records who made it."
  def decide(conn, %{"held" => id, "decision" => decision}) when decision in ~w(approve refuse) do
    case Session.decide(id, String.to_existing_atom(decision), conn.assigns.current_user.email) do
      :ok ->
        redirect(conn, to: "/")

      {:error, :not_held} ->
        conn |> put_flash(:error, "That action is no longer waiting.") |> redirect(to: "/")
    end
  end

  def decide(conn, _), do: conn |> put_status(400) |> text("bad request")

  @doc false
  def script(conn, _params),
    do:
      conn
      |> put_resp_content_type("text/javascript")
      |> send_resp(200, ApertureWeb.Layouts.script())
end
