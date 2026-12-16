defmodule ApertureWeb.WebTest do
  @moduledoc "The pages, without a browser session behind them: signing in, roles, the people page."
  use ExUnit.Case, async: false
  import Phoenix.ConnTest
  alias Aperture.People
  alias Aperture.People.Person

  @endpoint ApertureWeb.Endpoint

  setup do
    Aperture.TestSupport.ensure_web()
    Aperture.TestSupport.runner_off()
    Aperture.Repo.delete_all(Person)
    :ok
  end

  defp signed_in(roles) do
    {:ok, person, password} = People.add("#{Enum.join(roles, "-")}@example.com", roles)
    conn = post(build_conn(), "/sign-in", %{email: person.email, password: password})
    assert redirected_to(conn) == "/"
    {conn, person, password}
  end

  test "nothing but the sign-in page is served to someone who is not signed in" do
    for path <- ["/", "/frame", "/people", "/password"] do
      assert redirected_to(get(build_conn(), path)) == "/sign-in"
    end

    assert redirected_to(post(build_conn(), "/decide", %{held: "x", decision: "approve"})) ==
             "/sign-in"

    page = html_response(get(build_conn(), "/sign-in"), 200)
    assert page =~ "Nobody can sign in yet"
    assert page =~ "mix aperture.user"
  end

  test "signing in needs the right password; signing out ends the session" do
    {:ok, _, password} = People.add("ada@example.com", ~w(admin))

    wrong = post(build_conn(), "/sign-in", %{email: "ada@example.com", password: "nope"})
    assert redirected_to(wrong) == "/sign-in"
    assert redirected_to(get(wrong, "/people")) == "/sign-in"
    refute html_response(get(wrong, "/sign-in"), 200) =~ "Nobody can sign in yet"

    conn = post(build_conn(), "/sign-in", %{email: "ada@example.com", password: password})
    assert html_response(get(conn, "/people"), 200) =~ "ada@example.com"

    out = post(conn, "/sign-out")
    assert redirected_to(out) == "/sign-in"
    assert redirected_to(get(out, "/people")) == "/sign-in"
  end

  test "only an admin reaches the people page, and only an approver may decide" do
    {operator, _, _} = signed_in(~w(operator author))
    assert response(get(operator, "/people"), 403) =~ "Only an admin can do that."
    assert response(post(operator, "/people", %{email: "x@example.com"}), 403)

    assert response(post(operator, "/decide", %{held: "x", decision: "approve"}), 403) =~
             "Only an approver can do that."

    assert People.by_email("x@example.com") == nil
  end

  test "an admin adds people, sets roles and resets passwords; a password is shown once" do
    {admin, _, _} = signed_in(~w(admin))

    added =
      html_response(post(admin, "/people", %{email: "bo@example.com", roles: ~w(approver)}), 200)

    [_, password] = Regex.run(~r/this password: <code>([^<]+)<\/code>/, added)
    assert {:ok, bo} = People.authenticate("bo@example.com", password)
    assert People.roles(bo) == ~w(approver)
    refute html_response(get(admin, "/people"), 200) =~ password

    assert redirected_to(post(admin, "/people/#{bo.id}", %{roles: ~w(operator), active: "true"})) ==
             "/people"

    assert People.roles(People.get(bo.id)) == ~w(operator)

    reset = html_response(post(admin, "/people/#{bo.id}/reset"), 200)
    [_, second] = Regex.run(~r/this password: <code>([^<]+)<\/code>/, reset)
    assert :error = People.authenticate("bo@example.com", password)
    assert {:ok, _} = People.authenticate("bo@example.com", second)

    assert response(post(admin, "/people/999999/reset"), 404)
    again = post(admin, "/people", %{email: "bo@example.com"})
    assert Phoenix.Flash.get(again.assigns.flash, :error) == "bo@example.com is already here"
  end

  test "an author defines jobs, an operator starts them, and neither does the other's part" do
    Aperture.Repo.delete_all(Aperture.Jobs.Request)
    Aperture.Repo.delete_all(Aperture.Jobs.Run)
    Aperture.Repo.delete_all(Aperture.Jobs.Batch)
    Aperture.Repo.delete_all(Aperture.Jobs.Job)
    {author, _, _} = signed_in(~w(author))
    {operator, op, _} = signed_in(~w(operator))

    job = %{
      name: "File a ticket",
      map: "fixture_desk.yaml",
      instructions: "Create a ticket with the subject {{subject}}.",
      fields: "subject",
      results: "ticket_number"
    }

    assert response(post(operator, "/jobs", job), 403) =~ "Only an author can do that."
    assert response(get(operator, "/jobs/new"), 403)

    assert html_response(get(author, "/jobs/new"), 200) =~ "fixture_desk.yaml"
    bad = post(author, "/jobs", %{job | fields: ""})
    assert html_response(bad, 200) =~ "which is not one of the fields"
    assert redirected_to(post(author, "/jobs", job)) == "/jobs"
    [saved] = Aperture.Jobs.list()

    assert redirected_to(post(author, "/jobs/#{saved.id}", %{job | name: "File it"})) == "/jobs"
    assert html_response(get(author, "/jobs/#{saved.id}/edit"), 200) =~ "File it"

    # The author sees the job and no way to start it; the operator sees the field and Start.
    refute html_response(get(author, "/jobs"), 200) =~ "<button>Start</button>"
    page = html_response(get(operator, "/jobs"), 200)
    assert page =~ "File it"
    assert page =~ ~s(name="values[subject]")
    assert page =~ "Start"
    refute page =~ "Change</a>"

    assert response(post(author, "/jobs/#{saved.id}/start", %{values: %{subject: "S"}}), 403) =~
             "Only an operator can do that."

    missing = post(operator, "/jobs/#{saved.id}/start", %{})
    assert Phoenix.Flash.get(missing.assigns.flash, :error) == "subject is needed."

    started = post(operator, "/jobs/#{saved.id}/start", %{values: %{subject: "Printer jam"}})
    [run] = Aperture.Jobs.runs()
    assert redirected_to(started) == "/runs/#{run.id}"
    assert run.status == "queued"
    assert run.started_by == op.email
    assert run.prompt == "Create a ticket with the subject Printer jam."

    # The pages that list and show runs are for anyone signed in.
    assert html_response(get(author, "/runs"), 200) =~ "File it"
    shown = html_response(get(author, "/runs/#{run.id}"), 200)
    assert shown =~ "queued"
    assert shown =~ "Printer jam"
    refute shown =~ "Stop this run"
    assert html_response(get(operator, "/runs/#{run.id}"), 200) =~ "Stop this run"
    assert html_response(get(author, "/runs/999999"), 200) =~ "There is no such run."

    # The job says what it reports; the run says nothing was reported yet, and downloads as CSV.
    assert page =~ "Reports: ticket_number"
    assert shown =~ "Not reported yet."
    assert redirected_to(get(build_conn(), "/runs/#{run.id}/result.csv")) == "/sign-in"
    file = get(author, "/runs/#{run.id}/result.csv")
    assert Plug.Conn.get_resp_header(file, "content-type") == ["text/csv; charset=utf-8"]

    assert Plug.Conn.get_resp_header(file, "content-disposition") == [
             ~s(attachment; filename="run-#{run.id}.csv")
           ]

    assert response(file, 200) =~ "subject,ticket_number,reported,answer\r\n"
    assert response(file, 200) =~ ",Printer jam,,no,"
    assert response(get(author, "/runs/999999/result.csv"), 404)

    # A list is uploaded by an operator: one run for each row, or a reason and none.
    assert page =~ ~s(enctype="multipart/form-data")
    path = Path.join(System.tmp_dir!(), "aperture-web-test-list.csv")
    on_exit(fn -> File.rm(path) end)

    upload = fn text ->
      File.write!(path, text)
      %Plug.Upload{path: path, filename: "customers.csv", content_type: "text/csv"}
    end

    assert response(
             post(author, "/jobs/#{saved.id}/batch", %{list: upload.("subject\nA\n")}),
             403
           )

    bad = post(operator, "/jobs/#{saved.id}/batch", %{list: upload.("topic\nA\n")})
    assert Phoenix.Flash.get(bad.assigns.flash, :error) =~ "The header row lacks: subject."
    none = post(operator, "/jobs/#{saved.id}/batch", %{})
    assert Phoenix.Flash.get(none.assigns.flash, :error) == "Choose a CSV file to upload."

    good =
      post(operator, "/jobs/#{saved.id}/batch", %{
        list: upload.("subject,customer\nJam,Ada\nLeak,Bo\n")
      })

    [batch] = Aperture.Jobs.batches()
    assert redirected_to(good) == "/batches/#{batch.id}"
    shown = html_response(get(author, "/batches/#{batch.id}"), 200)
    assert shown =~ "customers.csv"
    assert shown =~ "2 rows: 2 queued."
    assert shown =~ "Leak"
    refute shown =~ "Stop the rows"

    assert html_response(get(operator, "/batches/#{batch.id}"), 200) =~
             "Stop the rows that have not finished"

    assert html_response(get(author, "/runs"), 200) =~ "customers.csv"
    assert html_response(get(author, "/batches/999999"), 200) =~ "There is no such batch."

    assert response(get(author, "/batches/#{batch.id}/result.csv"), 200) =~
             "subject,customer,run,status,ticket_number,reported,answer\r\nJam,Ada,"

    assert redirected_to(get(build_conn(), "/batches/#{batch.id}/result.csv")) == "/sign-in"
  end

  test "requests are read by anyone signed in and closed by an author" do
    Aperture.Repo.delete_all(Aperture.Jobs.Request)
    {author, person, _} = signed_in(~w(author))
    {operator, _, _} = signed_in(~w(operator))
    assert redirected_to(get(build_conn(), "/requests")) == "/sign-in"
    assert html_response(get(operator, "/requests"), 200) =~ "None are open."

    request =
      Aperture.Repo.insert!(%Aperture.Jobs.Request{
        job_name: "File a ticket",
        map: "fixture_desk.yaml",
        state: "form",
        url: "http://127.0.0.1:4749/desk",
        need: "<b>Attach</b> a file."
      })

    # The agent's words are shown as text, never as markup.
    page = html_response(get(operator, "/requests"), 200)
    assert page =~ "&lt;b&gt;Attach&lt;/b&gt; a file."
    refute page =~ "It should not exist"
    assert html_response(get(author, "/requests"), 200) =~ "It should not exist"

    assert response(post(operator, "/requests/#{request.id}", %{status: "dismissed"}), 403)

    assert redirected_to(post(author, "/requests/#{request.id}", %{status: "dismissed"})) ==
             "/requests"

    assert %{status: "dismissed", closed_by: by} = Aperture.Jobs.request(request.id)
    assert by == person.email
    assert html_response(get(author, "/requests"), 200) =~ "None are open."
    assert html_response(get(author, "/requests?all"), 200) =~ "dismissed by #{person.email}"
    assert response(post(author, "/requests/999999", %{status: "done"}), 404)
  end

  test "only an admin stores credentials; a password goes in and is never shown; an author sees names" do
    Aperture.Repo.delete_all(Aperture.Jobs.Run)
    Aperture.Repo.delete_all(Aperture.Jobs.Job)
    Aperture.Repo.delete_all(Aperture.Credentials.Credential)
    Aperture.Repo.delete_all(Aperture.Credentials.Change)
    on_exit(fn -> Application.delete_env(:aperture, :master_key) end)
    {admin, admin_person, _} = signed_in(~w(admin))
    {author, _, _} = signed_in(~w(author operator approver))

    form = %{
      name: "members",
      origin: "http://127.0.0.1:4752",
      username: "ada@example.com",
      password: "a password nobody sees"
    }

    assert response(get(author, "/credentials"), 403) =~ "Only an admin can do that."
    assert response(post(author, "/credentials", form), 403)
    assert redirected_to(get(build_conn(), "/credentials")) == "/sign-in"
    refute html_response(get(author, "/jobs"), 200) =~ ~s(href="/credentials")

    # With no key the page says so, offers no form, and a post stores nothing.
    Application.delete_env(:aperture, :master_key)
    page = html_response(get(admin, "/credentials"), 200)
    assert page =~ "The broker has no key"
    refute page =~ ~s(name="password")
    refused = post(admin, "/credentials", form)
    assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "APERTURE_MASTER_KEY"
    assert Aperture.Credentials.list() == []

    Application.put_env(:aperture, :master_key, Aperture.Credentials.new_key())
    stored = post(admin, "/credentials", form)
    assert redirected_to(stored) == "/credentials"
    refute stored.resp_body =~ form.password
    page = html_response(get(admin, "/credentials"), 200)
    assert page =~ "members"
    assert page =~ "ada@example.com"
    assert page =~ "added by #{admin_person.email}"
    refute page =~ form.password
    [credential] = Aperture.Credentials.list()

    # The author chooses it by name for a job on that site; the form shows no username.
    choose = html_response(get(author, "/jobs/new"), 200)
    assert choose =~ "members (http://127.0.0.1:4752)"
    refute choose =~ "ada@example.com"

    job = %{
      name: "Read invoices",
      map: "fixture_members.yaml",
      instructions: "Say which invoices there are.",
      credential: "members"
    }

    wrong = post(author, "/jobs", %{job | map: "fixture_desk.yaml"})
    assert html_response(wrong, 200) =~ "has no login"
    assert redirected_to(post(author, "/jobs", job)) == "/jobs"
    jobs = html_response(get(author, "/jobs"), 200)
    assert jobs =~ "Signs in with the credential"
    refute jobs =~ "ada@example.com"

    in_use = post(admin, "/credentials/#{credential.id}/delete")
    assert Phoenix.Flash.get(in_use.assigns.flash, :error) =~ "used by: Read invoices"

    replaced =
      post(admin, "/credentials/#{credential.id}", %{form | password: "another nobody sees"})

    assert Phoenix.Flash.get(replaced.assigns.flash, :info) == "members is replaced."
    page = html_response(get(admin, "/credentials"), 200)
    assert page =~ "replaced by #{admin_person.email}"
    refute page =~ "another nobody sees"
    assert response(post(admin, "/credentials/999999/delete"), 404)
  end

  test "a session ends when its person is turned off or gets a new password" do
    {:ok, _, _} = People.add("ada@example.com", ~w(admin))
    {conn, bo, _} = signed_in(~w(admin operator))
    assert html_response(get(conn, "/people"), 200)

    {:ok, _} = People.reset_password(bo)
    assert redirected_to(get(conn, "/people")) == "/sign-in"

    {conn, cy, _} = signed_in(~w(approver))
    assert html_response(get(conn, "/password"), 200)
    {:ok, _} = People.update(cy, ~w(approver), false)
    assert redirected_to(get(conn, "/password")) == "/sign-in"
  end

  test "a person changes their own password and stays signed in" do
    {conn, person, password} = signed_in(~w(operator))

    bad = post(conn, "/password", %{current: "wrong", new: "a new long password"})
    assert Phoenix.Flash.get(bad.assigns.flash, :error) == "The current password is not right."

    done = post(conn, "/password", %{current: password, new: "a new long password"})
    assert redirected_to(done) == "/"
    assert html_response(get(done, "/password"), 200)
    assert {:ok, _} = People.authenticate(person.email, "a new long password")
    # The session from before the change is over.
    assert redirected_to(get(conn, "/password")) == "/sign-in"
  end

  test "the control room says what the agent can do, what is held, and what happened; all of it escaped" do
    {:ok, map} = Aperture.MapFile.load("test/support/fixture_desk.yaml")

    assigns = %{
      __changed__: nil,
      csrf: "token",
      approver: true,
      map: map,
      info: %{run: "r1", state: "ticket", url: "http://127.0.0.1:4749/desk", frames: nil},
      held: %{
        id: "h1",
        action: "delete_ticket",
        args: %{"note" => "<script>alert(1)</script>"},
        from: "ticket",
        since: "2026-12-15T10:00:00Z",
        expires: "2026-12-15T10:10:00Z",
        page: "- heading \"Ticket #1\" <b>"
      },
      entries: [
        %{
          "ts" => "2026-12-15T10:00:00.000Z",
          "action" => "new_ticket",
          "args" => %{},
          "ok" => true,
          "to" => "form"
        },
        %{
          "ts" => "2026-12-15T10:00:01.000Z",
          "action" => "open_ticket",
          "args" => %{"title" => "<i>x"},
          "refused" => "no"
        },
        %{"ts" => "2026-12-15T10:00:02.000Z", "dismiss" => "cookies", "ok" => true},
        %{
          "ts" => "2026-12-15T10:00:03.000Z",
          "action" => "delete_ticket",
          "decision" => "refuse",
          "by" => "ada@example.com"
        }
      ]
    }

    render = fn assigns ->
      assigns
      |> ApertureWeb.ControlRoomLive.room()
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()
    end

    html = render.(assigns)
    assert html =~ "Waiting for approval: delete_ticket"
    assert html =~ ~s(value="approve")
    assert html =~ "held for a person each time"
    assert html =~ "The screencast is off."
    assert html =~ "done, now on form"
    assert html =~ "refused: no"
    assert html =~ "dismissed cookies"
    assert html =~ "refused by ada@example.com"
    assert html =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
    refute html =~ "<script>alert(1)"
    refute html =~ "<i>x"
    refute html =~ "<b>"

    watching = render.(%{assigns | approver: false})
    assert watching =~ "An approver decides this."
    refute watching =~ ~s(value="approve")
  end
end
