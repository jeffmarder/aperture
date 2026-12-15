# Integration tests start the application and a browser. Run them with: mix test --include integration
# The MCP library logs every message at debug level.
Logger.configure(level: :info)
ExUnit.start(exclude: [:integration])
