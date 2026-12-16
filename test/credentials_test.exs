defmodule Aperture.CredentialsTest do
  use ExUnit.Case, async: false
  alias Aperture.{Credentials, Jobs}
  alias Aperture.Credentials.{Change, Credential}

  @by %{email: "admin@example.com"}
  @members %{app: "members", origin: "http://127.0.0.1:4752", login: "/login"}
  @password "tr0ub4dor & 3 horses"
  @good %{
    "name" => "members",
    "origin" => "http://127.0.0.1:4752",
    "username" => "ada@example.com",
    "password" => @password
  }

  setup do
    Aperture.TestSupport.ensure_repo()
    Aperture.TestSupport.runner_off()
    Aperture.Repo.delete_all(Jobs.Run)
    Aperture.Repo.delete_all(Jobs.Job)
    Aperture.Repo.delete_all(Credential)
    Aperture.Repo.delete_all(Change)
    Application.put_env(:aperture, :master_key, Credentials.new_key())

    on_exit(fn ->
      Application.delete_env(:aperture, :master_key)
      Application.delete_env(:aperture, :credentials)
    end)
  end

  test "without a key nothing is stored, and a key that is not one is said to be wrong" do
    Application.delete_env(:aperture, :master_key)
    assert Credentials.key() == :none
    assert {:error, why} = Credentials.add(@good, @by)
    assert why =~ "APERTURE_MASTER_KEY"
    assert Credentials.list() == []

    Application.put_env(:aperture, :master_key, Base.encode64("too short"))
    assert {:error, why} = Credentials.key()
    assert why =~ "not 32 bytes"
    assert {:error, _} = Credentials.add(@good, @by)
    assert Credentials.list() == []
  end

  test "a password is stored encrypted, comes back only for a sign-in, and is in no printed form" do
    assert {:ok, stored} = Credentials.add(@good, @by)
    refute stored.secret =~ @password
    refute inspect(stored) =~ @password
    refute inspect(stored) =~ Base.encode64(stored.secret)
    assert [%{name: "members", change: "added", by: "admin@example.com"}] = Credentials.changes()
    refute inspect(Credentials.changes()) =~ "ada@example.com"

    assert {:ok, %{username: "ada@example.com", password: @password}} =
             Credentials.fetch("members", @members)

    # The same password twice does not encrypt to the same bytes.
    assert {:ok, again} = Credentials.add(%{@good | "name" => "members-2"}, @by)

    assert binary_part(again.secret, 12, byte_size(again.secret) - 12) !=
             binary_part(stored.secret, 12, byte_size(stored.secret) - 12)
  end

  test "what is not a credential is refused with the reason" do
    for {change, said} <- [
          {%{"name" => "Members"}, "starts with a lowercase letter"},
          {%{"name" => ""}, "starts with a lowercase letter"},
          {%{"origin" => "http://127.0.0.1:4752/login"}, "with no path"},
          {%{"origin" => "ftp://example.com"}, "scheme://host"},
          {%{"origin" => "example.com"}, "scheme://host"},
          {%{"origin" => "https://user:pw@example.com"}, "scheme://host"},
          {%{"username" => " "}, "needs a username"},
          {%{"password" => ""}, "needs a password"}
        ] do
      assert {:error, why} = Credentials.add(Map.merge(@good, change), @by)
      assert why =~ said
    end

    assert {:ok, _} = Credentials.add(@good, @by)
    assert {:error, "There is already a credential called members."} = Credentials.add(@good, @by)
  end

  test "a credential is used on its own site and nowhere else" do
    assert {:ok, _} = Credentials.add(@good, @by)
    assert :ok = Credentials.check("members", @members)
    assert :ok = Credentials.check(nil, @members)

    elsewhere = %{@members | origin: "http://127.0.0.1:9999"}
    assert {:error, why} = Credentials.check("members", elsewhere)

    assert why ==
             "members is for http://127.0.0.1:4752, and this map is for http://127.0.0.1:9999."

    assert {:error, ^why} = Credentials.fetch("members", elsewhere)

    assert {:error, why} = Credentials.check("members", %{@members | login: nil})
    assert why =~ "has no login"

    assert {:error, "There is no credential called nobody."} =
             Credentials.fetch("nobody", @members)

    # A named credential that cannot be used is never made up for from the environment.
    Application.put_env(:aperture, :credentials, %{username: "env", password: "env-password"})
    assert {:error, _} = Credentials.fetch("nobody", @members)
    assert {:ok, %{username: "env"}} = Credentials.fetch(nil, @members)
  end

  test "a row changed in the database, or another key, gives no password" do
    assert {:ok, stored} = Credentials.add(@good, @by)

    # Pointed at another site behind the broker's back: it no longer decrypts.
    stored |> Ecto.Changeset.change(origin: "http://127.0.0.1:9999") |> Aperture.Repo.update!()
    moved = %{@members | origin: "http://127.0.0.1:9999"}
    assert {:error, why} = Credentials.fetch("members", moved)
    assert why == "the credential members cannot be read with the broker's key"
    refute why =~ @password

    assert {:ok, _} = Credentials.add(%{@good | "name" => "other"}, @by)
    Application.put_env(:aperture, :master_key, Credentials.new_key())
    assert {:error, why} = Credentials.fetch("other", @members)
    assert why =~ "cannot be read"

    Application.delete_env(:aperture, :master_key)
    assert {:error, why} = Credentials.fetch("other", @members)
    assert why =~ "no key"
  end

  test "a job names a credential for its own map's site, and its runs carry the name" do
    assert {:ok, members} = Credentials.add(@good, @by)

    assert {:ok, _} =
             Credentials.add(
               %{@good | "name" => "elsewhere", "origin" => "https://example.com"},
               @by
             )

    job = %{
      "name" => "Read invoices",
      "map" => "fixture_members.yaml",
      "instructions" => "Say which invoices there are."
    }

    assert {:error, why} = Jobs.save(nil, Map.put(job, "credential", "elsewhere"), @by)
    assert why =~ "elsewhere is for https://example.com"

    assert {:error, "There is no credential called nobody."} =
             Jobs.save(nil, Map.put(job, "credential", "nobody"), @by)

    assert {:error, why} =
             Jobs.save(
               nil,
               %{job | "map" => "fixture_desk.yaml"} |> Map.put("credential", "members"),
               @by
             )

    assert why =~ "has no login"

    assert {:ok, saved} = Jobs.save(nil, Map.put(job, "credential", "members"), @by)
    assert saved.credential == "members"
    assert {:ok, run} = Jobs.start(saved, %{}, @by)
    assert run.credential == "members"

    # While a job names it, it is not deleted and not moved to another site.
    assert {:error, why} = Credentials.delete(members, @by)
    assert why =~ "used by: Read invoices"

    assert {:error, why} =
             Credentials.replace(members, %{@good | "origin" => "https://example.com"}, @by)

    assert why =~ "cannot change while they use it"

    assert {:ok, replaced} =
             Credentials.replace(members, %{@good | "password" => "a new one"}, @by)

    assert {:ok, %{password: "a new one"}} = Credentials.fetch("members", @members)
    assert replaced.id == members.id

    assert {:ok, cleared} = Jobs.save(saved, Map.put(job, "credential", ""), @by)
    assert cleared.credential == nil
    assert :ok = Credentials.delete(replaced, @by)
    assert Credentials.by_name("members") == nil

    assert ["deleted", "replaced", "added", "added"] =
             Enum.map(Credentials.changes(), & &1.change)
  end
end
