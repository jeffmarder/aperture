defmodule Aperture.CSVTest do
  use ExUnit.Case, async: true
  alias Aperture.CSV

  test "cells are quoted where they need to be" do
    assert CSV.encode([["a", "b"], [1, nil]]) == "a,b\r\n1,\r\n"
    assert CSV.cell("plain") == "plain"
    assert CSV.cell("a,b") == ~s("a,b")
    assert CSV.cell(~s(say "hi")) == ~s("say ""hi""")
    assert CSV.cell("two\nlines") == ~s("two\nlines")
  end

  test "a cell a spreadsheet would take for a formula is written as text" do
    assert CSV.cell("=1+1") == "'=1+1"
    assert CSV.cell(~s|=HYPERLINK("http://x","y")|) == ~s|"'=HYPERLINK(""http://x"",""y"")"|
    assert CSV.cell("+44 20 7946 0000") == "'+44 20 7946 0000"
    assert CSV.cell("-12.50") == "'-12.50"
    assert CSV.cell("@name") == "'@name"
    assert CSV.cell("\tx") == "'\tx"
    assert CSV.cell("\rx") == ~s("'\rx")
    # Only at the start.
    assert CSV.cell("a=b") == "a=b"
    assert CSV.cell("12.50") == "12.50"
  end
end
