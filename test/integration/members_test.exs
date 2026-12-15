defmodule Aperture.Integration.MembersTest do
  @moduledoc "The broker signs in with its own credential; the agent works on a signed-in page and never sees the login or the credential."
  use ExUnit.Case, async: false
  import Aperture.TestSupport
  alias Aperture.FixtureMembers
  alias Aperture.FixtureMembers.Store

  @moduletag :integration
  @moduletag timeout: 120_000

  setup do
    {:ok, _} = Application.ensure_all_started(:aperture)
    Store.reset()
    on_exit(fn -> Application.delete_env(:aperture, :credentials) end)
  end

  defp audit_text, do: File.read!(".local/audit.jsonl")

  test "the session starts signed in, through a two-step login" do
    secret = FixtureMembers.credentials().password
    Application.put_env(:aperture, :credentials, FixtureMembers.credentials())
    start("test/support/fixture_members.yaml")
    c = connect()

    # Signing in is not a tool, and neither is signing out.
    assert tools(c) == ~w(back_home look open_invoices)

    assert {:ok, %{"state" => "home", "page" => page}} = call(c, "look")
    assert page =~ "Signed in as ada@example.com"
    assert %{logins: 1, failures: 0} = Store.get()

    assert {:ok, %{"state" => "invoices", "page" => invoices}} = call(c, "open_invoices")
    assert invoices =~ "Invoice 1042"

    # The audit log says that the broker signed in, and never with what.
    assert audit_text() =~ ~s("login":true)
    refute audit_text() =~ secret
    refute page =~ secret
  end

  test "a wrong credential leaves the session with nothing, and the reason names no secret" do
    Application.put_env(:aperture, :credentials, %{
      username: "ada@example.com",
      password: "wrong-guess-1234"
    })

    start("test/support/fixture_members.yaml", :up)
    c = connect()

    assert {:ok, %{"state" => "unknown", "available" => [], "error" => why}} = call(c, "look")
    assert why =~ "sign-in probably failed"
    refute why =~ "wrong-guess-1234"
    assert %{"login" => true, "ok" => false} = last_audit()
    assert {:error, _} = call(c, "open_invoices")
    assert %{logins: 0, failures: 1} = Store.get()
    refute audit_text() =~ "wrong-guess-1234"
  end

  test "no credential at all: the session has nothing, and nothing was tried" do
    Application.delete_env(:aperture, :credentials)
    start("test/support/fixture_members.yaml", :up)
    c = connect()

    assert {:ok, %{"state" => "unknown", "error" => why}} = call(c, "look")
    assert why =~ "has no credential"
    assert %{logins: 0, failures: 0} = Store.get()
  end
end
