defmodule Aperture.Credentials.Credential do
  @moduledoc "A username and password for one site, kept by the broker. The password is stored encrypted."
  use Ecto.Schema

  schema "credentials" do
    field :name, :string
    # The only origin this credential may be used on: scheme://host[:port].
    field :origin, :string
    field :username, :string
    # A nonce, the tag and the encrypted password. See Aperture.Credentials.
    field :secret, :binary, redact: true
    field :updated_by, :string
    timestamps(type: :utc_datetime)
  end
end

defmodule Aperture.Credentials.Change do
  @moduledoc "That someone added, replaced or deleted a credential. No username and no password."
  use Ecto.Schema

  schema "credential_changes" do
    field :name, :string
    field :origin, :string
    # added, replaced or deleted
    field :change, :string
    field :by, :string
    timestamps(type: :utc_datetime, updated_at: false)
  end
end

defmodule Aperture.Credentials do
  @moduledoc """
  The credentials the broker signs in with, where a map has a `login`. An admin stores them by
  name; a job names the one its runs use. A password is encrypted with AES-256-GCM under a key
  that comes from the broker's environment (`APERTURE_MASTER_KEY`, 32 bytes in base64) and is
  never written to disk by the broker. Without the key nothing can be stored or read.

  A credential belongs to one origin and is refused on a map with another: otherwise someone who
  writes maps could point one at a site of their own and collect the password.

  A password is decrypted when a session signs in, goes to the driver for that, and to nobody
  else: not the agent, the audit log, any log, or any page. It is never shown back.

  A session with no named credential uses the one in the broker's environment
  (`APERTURE_LOGIN_USERNAME`, `APERTURE_LOGIN_PASSWORD`), if there is one. That is for the demos
  and the tests, and is tied to no origin.
  """
  import Ecto.Query
  alias Aperture.Credentials.{Change, Credential}
  alias Aperture.Repo

  @name ~r/^[a-z][a-z0-9_-]{0,39}$/
  @nonce 12
  @tag 16

  # --- the key ---------------------------------------------------------------------------------

  @doc "{:ok, key}, :none where there is none, or {:error, reason} where it is not a key."
  def key do
    case Application.get_env(:aperture, :master_key) || System.get_env("APERTURE_MASTER_KEY") do
      empty when empty in [nil, ""] ->
        :none

      text ->
        case Base.decode64(String.trim(text)) do
          {:ok, <<key::binary-size(32)>>} ->
            {:ok, key}

          _ ->
            {:error, "APERTURE_MASTER_KEY is not 32 bytes in base64 (mix aperture.key makes one)"}
        end
    end
  end

  @doc "A new key, in base64, for whoever runs the broker to put in its environment."
  def new_key, do: Base.encode64(:crypto.strong_rand_bytes(32))

  # --- what an admin does ------------------------------------------------------------------------

  @doc "Every credential, by name. The passwords stay encrypted."
  def list, do: Repo.all(from c in Credential, order_by: c.name)

  def get(id), do: Repo.get(Credential, id)
  def by_name(name) when is_binary(name), do: Repo.get_by(Credential, name: name)

  @doc "The last `count` changes, newest first."
  def changes(count \\ 50),
    do: Repo.all(from c in Change, order_by: [desc: c.id], limit: ^count)

  @doc "Stores a new credential. {:ok, credential} or {:error, reason}."
  def add(attrs, %{email: by}) do
    name = attrs |> Map.get("name", "") |> String.trim()

    with :ok <- if(Regex.match?(@name, name), do: :ok, else: {:error, bad_name()}),
         {:ok, fields} <- fields(name, attrs),
         {:ok, credential} <-
           %Credential{name: name, updated_by: by}
           |> Ecto.Changeset.change(fields)
           |> Ecto.Changeset.unique_constraint(:name)
           |> Repo.insert()
           |> taken(name) do
      changed(credential, "added", by)
      {:ok, credential}
    end
  end

  @doc "Gives a credential a new origin, username and password. All three, each time: nothing is read back."
  def replace(%Credential{} = credential, attrs, %{email: by}) do
    with {:ok, fields} <- fields(credential.name, attrs),
         :ok <- unused_elsewhere(credential, fields.origin) do
      credential =
        credential
        |> Ecto.Changeset.change(Map.put(fields, :updated_by, by))
        |> Repo.update!()

      changed(credential, "replaced", by)
      {:ok, credential}
    end
  end

  @doc "Deletes a credential no job names. :ok or {:error, reason}."
  def delete(%Credential{} = credential, %{email: by}) do
    case jobs_using(credential.name) do
      [] ->
        Repo.delete!(credential)
        changed(credential, "deleted", by)
        :ok

      jobs ->
        {:error,
         "#{credential.name} is used by: #{Enum.join(jobs, ", ")}. Change those jobs first."}
    end
  end

  @doc "The names of the jobs that sign in with this credential."
  def jobs_using(name),
    do: Repo.all(from j in Aperture.Jobs.Job, where: j.credential == ^name, select: j.name)

  # --- what a job and a session do -----------------------------------------------------------------

  @doc """
  Whether a job on this map may name this credential. `nil` names none, which is always allowed.
  :ok or {:error, reason}. Reads no password.
  """
  def check(nil, _map), do: :ok

  def check(name, map) do
    case by_name(name) do
      nil ->
        {:error, "There is no credential called #{name}."}

      _ when is_nil(map.login) ->
        {:error, "The map of #{map.app} has no login, so a credential has no use there."}

      %{origin: origin} when origin != map.origin ->
        {:error, "#{name} is for #{origin}, and this map is for #{map.origin}."}

      _ ->
        :ok
    end
  end

  @doc """
  What a session signs in with on this map: {:ok, %{username: ..., password: ...}}, :none, or
  {:error, reason}. With a name it is that credential or nothing, never the environment's.
  """
  def fetch(nil, _map), do: fetch()

  def fetch(name, map) do
    with :ok <- check(name, map),
         credential = by_name(name),
         {:ok, password} <- decrypt(credential) do
      {:ok, %{username: credential.username, password: password}}
    end
  end

  @doc "The credential in the broker's environment: {:ok, %{username: ..., password: ...}} or :none."
  def fetch do
    case Application.get_env(:aperture, :credentials) do
      %{username: u, password: p} when is_binary(u) and is_binary(p) ->
        {:ok, %{username: u, password: p}}

      nil ->
        with u when is_binary(u) and u != "" <- System.get_env("APERTURE_LOGIN_USERNAME"),
             p when is_binary(p) and p != "" <- System.get_env("APERTURE_LOGIN_PASSWORD") do
          {:ok, %{username: u, password: p}}
        else
          _ -> :none
        end
    end
  end

  # --- inside ----------------------------------------------------------------------------------

  defp fields(name, attrs) do
    origin = attrs |> Map.get("origin", "") |> String.trim() |> String.downcase()
    username = attrs |> Map.get("username", "") |> String.trim()
    password = Map.get(attrs, "password", "")

    cond do
      not origin?(origin) ->
        {:error, "The site must be written as scheme://host[:port], with no path."}

      username == "" or String.length(username) > 200 ->
        {:error, "A credential needs a username of at most 200 characters."}

      not is_binary(password) or password == "" or String.length(password) > 1000 ->
        {:error, "A credential needs a password of at most 1000 characters."}

      true ->
        with {:ok, secret} <- encrypt(name, origin, password),
             do: {:ok, %{origin: origin, username: username, secret: secret}}
    end
  end

  defp origin?(origin) do
    case URI.parse(origin) do
      %URI{scheme: scheme, host: host, path: nil, query: nil, fragment: nil, userinfo: nil}
      when scheme in ["http", "https"] and is_binary(host) and host != "" ->
        true

      _ ->
        false
    end
  end

  # A job's map was checked against the old origin: a new one would leave the job broken.
  defp unused_elsewhere(%{origin: origin}, origin), do: :ok

  defp unused_elsewhere(credential, _origin) do
    case jobs_using(credential.name) do
      [] ->
        :ok

      jobs ->
        {:error,
         "#{credential.name} is used by: #{Enum.join(jobs, ", ")}. Its site cannot change while they use it."}
    end
  end

  defp taken({:ok, credential}, _name), do: {:ok, credential}
  defp taken({:error, _}, name), do: {:error, "There is already a credential called #{name}."}

  defp bad_name,
    do:
      "A credential's name starts with a lowercase letter and has lowercase letters, digits, _ and -."

  defp changed(credential, change, by),
    do:
      Repo.insert!(%Change{
        name: credential.name,
        origin: credential.origin,
        change: change,
        by: by
      })

  # The name and the origin are sealed in with the password: a row moved to another name or
  # pointed at another site in the database does not decrypt.
  defp sealed_with(name, origin), do: "aperture credential\0" <> name <> "\0" <> origin

  defp encrypt(name, origin, password) do
    case key() do
      {:ok, key} ->
        nonce = :crypto.strong_rand_bytes(@nonce)

        {text, tag} =
          :crypto.crypto_one_time_aead(
            :aes_256_gcm,
            key,
            nonce,
            password,
            sealed_with(name, origin),
            @tag,
            true
          )

        {:ok, nonce <> tag <> text}

      :none ->
        {:error,
         "The broker has no key to encrypt a password with. Set APERTURE_MASTER_KEY (mix aperture.key makes one) and start it again."}

      {:error, why} ->
        {:error, why}
    end
  end

  defp decrypt(
         %Credential{secret: <<nonce::binary-size(@nonce), tag::binary-size(@tag), text::binary>>} =
           c
       ) do
    with {:ok, key} <- key(),
         password when is_binary(password) <-
           :crypto.crypto_one_time_aead(
             :aes_256_gcm,
             key,
             nonce,
             text,
             sealed_with(c.name, c.origin),
             tag,
             false
           ) do
      {:ok, password}
    else
      :none -> {:error, "the broker has no key to read the credential #{c.name} with"}
      {:error, why} -> {:error, why}
      :error -> {:error, "the credential #{c.name} cannot be read with the broker's key"}
    end
  end

  defp decrypt(c), do: {:error, "the credential #{c.name} cannot be read with the broker's key"}
end
