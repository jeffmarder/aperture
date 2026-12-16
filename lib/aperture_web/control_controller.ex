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
    person = conn.assigns.current_user
    run = Aperture.Jobs.running()
    back = if run, do: "/runs/#{run.id}", else: "/"

    cond do
      # Where the setting is on, whoever started the run cannot be the one who approves it.
      run && Aperture.separate_approval?() && run.started_by == person.email ->
        conn
        |> put_flash(:error, "You started this run, so another approver decides this.")
        |> redirect(to: back)

      Session.decide(id, String.to_existing_atom(decision), person.email) == :ok ->
        redirect(conn, to: back)

      true ->
        conn |> put_flash(:error, "That action is no longer waiting.") |> redirect(to: back)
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
