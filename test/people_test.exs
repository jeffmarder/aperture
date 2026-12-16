defmodule Aperture.PeopleTest do
  use ExUnit.Case, async: false
  alias Aperture.People
  alias Aperture.People.Person

  setup do
    Aperture.TestSupport.ensure_repo()
    Aperture.Repo.delete_all(Person)
    :ok
  end

  test "a person is added with roles and a password that is shown once and stored only as a hash" do
    assert {:ok, ada, password} = People.add(" Ada@Example.com ", ~w(admin approver))
    assert ada.email == "ada@example.com"
    assert People.roles(ada) == ~w(approver admin)
    assert String.length(password) == 20
    refute ada.password_hash =~ password
    refute inspect(ada) =~ ada.password_hash

    assert {:ok, %Person{email: "ada@example.com"}} =
             People.authenticate("ADA@example.com", password)

    assert :error = People.authenticate("ada@example.com", "not-the-password")
    assert :error = People.authenticate("nobody@example.com", password)
    assert :error = People.authenticate("ada@example.com", nil)
  end

  test "an address must be one, must be new, and a role must exist" do
    assert {:error, "That is not an e-mail address."} = People.add("ada", [])
    assert {:ok, _, _} = People.add("ada@example.com", [])
    assert {:error, "ada@example.com is already here"} = People.add("ADA@example.com", [])

    assert {:error, "There is no role called root."} =
             People.add("bo@example.com", ~w(admin root))
  end

  test "roles decide what a person may do; someone turned off may do nothing" do
    {:ok, bo, password} = People.add("bo@example.com", ~w(operator))
    assert People.role?(bo, "operator")
    refute People.role?(bo, "approver")
    refute People.role?(nil, "operator")

    assert {:ok, bo} = People.update(bo, ~w(operator approver), true)
    assert People.role?(bo, "approver")

    assert {:ok, off} = People.update(bo, ~w(operator approver), false)
    refute People.role?(off, "approver")
    assert :error = People.authenticate("bo@example.com", password)
  end

  test "the last admin cannot be demoted or turned off" do
    {:ok, ada, _} = People.add("ada@example.com", ~w(admin))
    assert {:error, only} = People.update(ada, ~w(operator), true)
    assert only =~ "ada@example.com is the only admin"
    assert {:error, _} = People.update(ada, ~w(admin), false)

    {:ok, _, _} = People.add("bo@example.com", ~w(admin))
    assert {:ok, _} = People.update(ada, ~w(operator), true)
  end

  test "a password is changed by its owner, or reset; either ends the old one and its sessions" do
    {:ok, ada, first} = People.add("ada@example.com", ~w(admin))
    stamp = People.stamp(ada)

    assert {:error, "The current password is not right."} =
             People.change_password(ada, "wrong", "a new long password")

    assert {:error, "A password needs at least 12 characters."} =
             People.change_password(ada, first, "short")

    assert {:error, _same} = People.change_password(ada, first, first)
    assert {:ok, ada} = People.change_password(ada, first, "a new long password")
    assert People.stamp(ada) != stamp
    assert :error = People.authenticate("ada@example.com", first)
    assert {:ok, _} = People.authenticate("ada@example.com", "a new long password")

    assert {:ok, reset} = People.reset_password(ada)
    assert :error = People.authenticate("ada@example.com", "a new long password")
    assert {:ok, _} = People.authenticate("ada@example.com", reset)
  end
end
