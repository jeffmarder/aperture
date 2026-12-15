import Config

# In development and test, Aperture drives the fixture shop in test/support and loads its map.
if config_env() in [:dev, :test] do
  config :aperture,
    map: "test/support/fixture_shop.yaml",
    extra_children: [Aperture.FixtureShop.Store, Aperture.FixtureShop]
end
