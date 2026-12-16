defmodule Aperture.Repo do
  @moduledoc """
  Where Aperture keeps its records: the people who may sign in, jobs and their runs, requests,
  and sites' credentials with their passwords encrypted. One SQLite file, `.local/aperture.db`
  unless APERTURE_DB names another.
  """
  use Ecto.Repo, otp_app: :aperture, adapter: Ecto.Adapters.SQLite3

  @impl true
  def init(_type, config) do
    path = System.get_env("APERTURE_DB") || config[:database] || ".local/aperture.db"
    File.mkdir_p!(Path.dirname(path))
    # Queries are never logged: they carry password hashes.
    {:ok, Keyword.merge(config, database: path, log: false)}
  end
end
