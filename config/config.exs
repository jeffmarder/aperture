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

# The MCP library logs every message at debug level.
config :logger, level: :info
