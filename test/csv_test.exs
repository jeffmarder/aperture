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

  test "CSV text is read into rows of cells" do
    assert CSV.decode("a,b\r\n1,2\r\n") == {:ok, [["a", "b"], ["1", "2"]]}
    assert CSV.decode("a,b\n1,2") == {:ok, [["a", "b"], ["1", "2"]]}
    assert CSV.decode(<<0xEF, 0xBB, 0xBF>> <> "a\nb\n") == {:ok, [["a"], ["b"]]}

    assert CSV.decode(~s|"a,b","say ""hi""","two\nlines"\n|) ==
             {:ok, [["a,b", ~s(say "hi"), "two\nlines"]]}

    # Empty cells stay; lines with nothing on them go; a quoted empty cell is a cell.
    assert CSV.decode("a,,c\n\n,\n\"\"\n\n") == {:ok, [["a", "", "c"], ["", ""], [""]]}
    assert CSV.decode("") == {:ok, []}

    assert CSV.decode(~s|a\n"never closed\n|) ==
             {:error, "A quoted cell in row 2 is never closed."}

    assert CSV.decode(<<0xFF, 0xFE, 0x41>>) == {:error, "The file is not text in UTF-8."}
    # What is written can be read back.
    rows = [["x", "a,b", ~s(q"q), "l\nl", ""]]
    assert CSV.decode(CSV.encode(rows)) == {:ok, rows}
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
