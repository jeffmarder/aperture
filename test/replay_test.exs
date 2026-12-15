defmodule Aperture.ReplayTest do
  use ExUnit.Case, async: true

  @tag :tmp_dir
  test "a run's frames become one file that plays them", %{tmp_dir: dir} do
    File.write!(Path.join(dir, "frame-00000.jpg"), <<0xFF, 0xD8, 1>>)
    File.write!(Path.join(dir, "frame-00001.jpg"), <<0xFF, 0xD8, 2>>)
    File.write!(Path.join(dir, "latest.jpg"), <<0xFF, 0xD8, 2>>)

    ExUnit.CaptureIO.capture_io(fn -> Mix.Tasks.Aperture.Replay.run([dir]) end)

    html = File.read!(Path.join(dir, "replay.html"))
    assert html =~ "2 frames"
    assert html =~ "data:image/jpeg;base64," <> Base.encode64(<<0xFF, 0xD8, 1>>)
    refute html =~ "latest"
  end
end
