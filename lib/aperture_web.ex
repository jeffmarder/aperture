defmodule ApertureWeb do
  @moduledoc """
  The pages people use: signing in, the control room, the people page. Everything here depends on
  the broker (`Aperture.*`); nothing in the broker depends on this.

  Settings, all from the environment:

      APERTURE_CONTROL_PORT    the port (4750)
      APERTURE_CONTROL_BIND    the address to listen on (127.0.0.1)
      APERTURE_PUBLIC_URL      the address people use when there is a proxy in front, such as
                               https://aperture.example.org. With https, the cookie is marked secure.
      APERTURE_SECRET_KEY_BASE signs the cookie. Without it, a key is made once and kept in
                               .local/secret_key_base.
  """

  def port, do: String.to_integer(System.get_env("APERTURE_CONTROL_PORT", "4750"))

  @doc "Where a person on this machine, or behind the proxy, finds the pages."
  def url, do: System.get_env("APERTURE_PUBLIC_URL") || "http://127.0.0.1:#{port()}"

  @doc "The endpoint's configuration, worked out when the application starts."
  def endpoint_config(extra \\ []) do
    public = URI.parse(url())

    {:ok, ip} =
      System.get_env("APERTURE_CONTROL_BIND", "127.0.0.1")
      |> to_charlist()
      |> :inet.parse_address()

    Keyword.merge(
      [
        adapter: Bandit.PhoenixAdapter,
        http: [ip: ip, port: port()],
        url: [scheme: public.scheme, host: public.host, port: public.port],
        # A page on another origin cannot open the live connection.
        check_origin:
          if(System.get_env("APERTURE_PUBLIC_URL"),
            do: [url()],
            else: ["//127.0.0.1", "//localhost"]
          ),
        secret_key_base: secret_key_base(),
        live_view: [signing_salt: "aperture live view"],
        render_errors: [formats: [html: ApertureWeb.ErrorHTML], layout: false],
        server: true
      ],
      extra
    )
  end

  @doc "The cookie that holds a signed-in person's session. Signed, not encrypted: it holds an id and a stamp."
  def session_options,
    do: [
      store: :cookie,
      key: "_aperture",
      signing_salt: "aperture session",
      same_site: "Lax",
      http_only: true,
      secure: String.starts_with?(url(), "https://")
    ]

  defp secret_key_base do
    System.get_env("APERTURE_SECRET_KEY_BASE") ||
      case File.read(".local/secret_key_base") do
        {:ok, key} when byte_size(key) >= 64 ->
          key

        _ ->
          key = Base.url_encode64(:crypto.strong_rand_bytes(64))
          File.mkdir_p!(".local")
          File.write!(".local/secret_key_base", key)
          File.chmod!(".local/secret_key_base", 0o600)
          key
      end
  end
end
