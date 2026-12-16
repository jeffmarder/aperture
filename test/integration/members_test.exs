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

  describe "a job's stored credential" do
    setup do
      Aperture.Repo.delete_all(Aperture.Jobs.Request)
      Aperture.Repo.delete_all(Aperture.Jobs.Run)
      Aperture.Repo.delete_all(Aperture.Jobs.Job)
      Aperture.Repo.delete_all(Aperture.Credentials.Credential)
      Application.put_env(:aperture, :master_key, Aperture.Credentials.new_key())
      # Nothing in the environment: whatever signs in below is the stored credential.
      Application.delete_env(:aperture, :credentials)
      start("test/support/fixture_shop.yaml")
      test = self()

      agent_script(fn c, _prompt ->
        send(test, :agent_started)
        {:ok, %{"state" => "home", "page" => page}} = call(c, "look")
        {:ok, %{"state" => "invoices", "page" => invoices}} = call(c, "open_invoices")
        send(test, {:agent_saw, tools(c), page <> invoices})
        "I read the invoices."
      end)

      on_exit(fn ->
        for run <- Aperture.Jobs.runs(500),
            run.status in ~w(queued running),
            do: Aperture.Runner.stop(run.id)

        for key <- ~w(agent agent_stop fake_agent_script master_key)a,
            do: Application.delete_env(:aperture, key)
      end)

      :ok
    end

    defp job_with(password) do
      by = %{email: "admin@example.com"}

      {:ok, _} =
        Aperture.Credentials.add(
          %{
            "name" => "members",
            "origin" => "http://127.0.0.1:4752",
            "username" => FixtureMembers.credentials().username,
            "password" => password
          },
          by
        )

      {:ok, job} =
        Aperture.Jobs.save(
          nil,
          %{
            "name" => "Read invoices",
            "map" => "fixture_members.yaml",
            "instructions" => "Say which invoices there are.",
            "credential" => "members"
          },
          by
        )

      job
    end

    test "the run starts signed in with it; the agent has no login and never sees the password" do
      secret = FixtureMembers.credentials().password
      {:ok, run} = Aperture.Jobs.start(job_with(secret), %{}, %{email: "op@example.com"})

      run = await_run(run.id, ~w(done failed))
      assert run.status == "done"
      assert run.credential == "members"
      assert_received :agent_started
      assert_received {:agent_saw, tools, seen}
      assert tools == ~w(back_home look open_invoices request_action)
      assert seen =~ "Signed in as ada@example.com"
      assert seen =~ "Invoice 1042"
      refute seen =~ secret
      assert %{logins: 1, failures: 0} = Store.get()

      assert audit_text() =~ ~s("credential":"members")
      refute audit_text() =~ secret
      refute File.read!(Aperture.Jobs.transcript_path(run)) =~ secret
    end

    test "a wrong password fails the run before any agent is started" do
      {:ok, run} =
        Aperture.Jobs.start(job_with("not the password"), %{}, %{email: "op@example.com"})

      run = await_run(run.id, ~w(done failed))
      assert run.status == "failed"
      assert run.result =~ "sign-in probably failed"
      refute run.result =~ "not the password"
      refute_received :agent_started
      assert %{logins: 0, failures: 1} = Store.get()
      refute audit_text() =~ "not the password"
    end

    test "a credential deleted behind a job fails its run with the reason, and nothing is tried" do
      job = job_with(FixtureMembers.credentials().password)
      Aperture.Repo.delete_all(Aperture.Credentials.Credential)
      {:ok, run} = Aperture.Jobs.start(job, %{}, %{email: "op@example.com"})

      run = await_run(run.id, ~w(done failed))
      assert run.status == "failed"
      assert run.result == "There is no credential called members."
      refute_received :agent_started
      assert %{logins: 0, failures: 0} = Store.get()
    end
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
