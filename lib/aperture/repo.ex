defmodule Aperture.Repo do
  @moduledoc """
  Where the people who may use Aperture are kept: one SQLite file, `.local/aperture.db` unless
  APERTURE_DB names another. Nothing about a site, a session or a credential is stored in it.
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
