import Config

# In development and test, Aperture drives the fixtures in test/support and loads the shop's map.
if config_env() in [:dev, :test] do
  config :aperture,
    map: "test/support/fixture_shop.yaml",
    extra_children: [
      Aperture.FixtureShop.Store,
      Aperture.FixtureShop,
      Aperture.FixtureDesk.Store,
      Aperture.FixtureDesk,
      Aperture.FixturePortal.Store,
      Aperture.FixturePortal,
      Aperture.FixtureMembers.Store,
      Aperture.FixtureMembers
    ]
end

config :aperture, ecto_repos: [Aperture.Repo]
config :phoenix, :json_library, Jason

# Tests keep their people apart from the ones a developer signs in as.
if config_env() == :test do
  config :aperture, Aperture.Repo, database: ".local/test/aperture.db"
  # Hashing a password is slow on purpose; tests do it many times.
  config :pbkdf2_elixir, rounds: 1
end

# The MCP library logs every message at debug level.
config :logger, level: :info
