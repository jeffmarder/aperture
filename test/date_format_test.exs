defmodule Aperture.DateFormatTest do
  use ExUnit.Case, async: true
  alias Aperture.DateFormat

  defp tokens(format) do
    assert {:ok, tokens} = DateFormat.parse(format)
    tokens
  end

  test "a date is written the way the format says" do
    day = ~D[2027-03-09]
    assert DateFormat.render(tokens("MM/dd/yyyy"), day) == "03/09/2027"
    assert DateFormat.render(tokens("d.M.yyyy"), day) == "9.3.2027"
    assert DateFormat.render(tokens("MMMM yyyy"), day) == "March 2027"
    assert DateFormat.render(tokens("EEE, MMM d"), day) == "Tue, Mar 9"

    assert DateFormat.render(tokens("'Choose' EEEE, MMMM do, yyyy"), day) ==
             "Choose Tuesday, March 9th, 2027"

    ordinals = for d <- [1, 2, 3, 4, 11, 12, 13, 21, 22, 23, 30, 31], do: "#{d}"

    written =
      for d <- ordinals,
          do: DateFormat.render(tokens("do"), Date.new!(2027, 1, String.to_integer(d)))

    assert written == ~w(1st 2nd 3rd 4th 11th 12th 13th 21st 22nd 23rd 30th 31st)
  end

  test "only the vocabulary, quoted text and punctuation" do
    assert {:error, why} = DateFormat.parse("DD/MM/YYYY")
    assert why =~ ~s(does not know "DD")
    assert {:error, _} = DateFormat.parse("d of MMMM")
    assert {:ok, _} = DateFormat.parse("d 'of' MMMM")
    assert {:error, quote} = DateFormat.parse("'Choose d")
    assert quote =~ "never closed"
    assert {:error, twice} = DateFormat.parse("d/dd/yyyy")
    assert twice =~ "twice"
    assert {:error, _} = DateFormat.parse("--")
    assert {:error, _} = DateFormat.parse(12)
    assert DateFormat.parts(tokens("EEE d MMM yyyy")) == [:weekday, :day, :month, :year]
  end

  test "text in the format is read back, and other text is not" do
    assert DateFormat.read(tokens("MMMM yyyy"), "March 2027") ==
             {:ok, %{year: 2027, month: 3, day: nil}}

    assert {:ok, %{month: 12, year: 2026}} = DateFormat.read(tokens("MMM yyyy"), "Dec 2026")
    assert {:ok, %{month: 5}} = DateFormat.read(tokens("MMM yyyy"), "May 2027")
    assert {:ok, %{month: 3, day: 9}} = DateFormat.read(tokens("MM/dd/yyyy"), "03/09/2027")
    assert :error = DateFormat.read(tokens("MMMM yyyy"), "March 2027 (today)")
    assert :error = DateFormat.read(tokens("MMMM yyyy"), "Marzo 2027")
    assert :error = DateFormat.read(tokens("MMMM yyyy"), nil)
  end

  test "the pattern matches what the format writes, and is anchored" do
    for format <- ["MMMM yyyy", "MM/dd/yyyy", "'Choose' EEEE, MMMM do, yyyy", "d.M.yyyy"] do
      re = Regex.compile!(DateFormat.pattern(tokens(format)))

      for day <- [~D[2027-03-09], ~D[2026-12-31], ~D[2028-02-29]] do
        written = DateFormat.render(tokens(format), day)
        assert Regex.match?(re, written)
        refute Regex.match?(re, "x" <> written)
      end
    end
  end
end
