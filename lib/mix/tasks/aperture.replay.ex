defmodule Mix.Tasks.Aperture.Replay do
  @shortdoc "Writes a playable page from a run's recorded frames"
  @moduledoc """
  Turns a run's screencast frames into one self-contained HTML file that plays them.

      mix aperture.replay            the newest run under .local/frames
      mix aperture.replay DIR        the frames in DIR

  The file is written into the frames directory as replay.html. It contains the site's pages as
  pictures: treat it like the frames themselves.
  """
  use Mix.Task

  @impl true
  def run(args) do
    dir = List.first(args) || newest() || Mix.raise("No recorded run under .local/frames")
    frames = dir |> File.ls!() |> Enum.filter(&(&1 =~ ~r/^frame-\d+\.jpg$/)) |> Enum.sort()
    if frames == [], do: Mix.raise("No frames in #{dir}")

    data =
      Enum.map(
        frames,
        &("data:image/jpeg;base64," <> Base.encode64(File.read!(Path.join(dir, &1))))
      )

    out = Path.join(dir, "replay.html")
    File.write!(out, html(data))
    Mix.shell().info("Wrote #{out} (#{length(frames)} frames)")
  end

  defp newest do
    root = ".local/frames"

    with {:ok, runs} when runs != [] <- File.ls(root) do
      Path.join(root, runs |> Enum.sort() |> List.last())
    else
      _ -> nil
    end
  end

  defp html(data) do
    """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>Aperture replay (#{length(data)} frames)</title>
    <style>body{font:15px system-ui;margin:1.5rem;max-width:70rem}img{width:100%;border:1px solid #ccc}
    .bar{display:flex;gap:1rem;align-items:center;margin-top:.5rem}input{flex:1}button{font:inherit;padding:.3rem 1rem}</style></head>
    <body><h1>Aperture replay</h1><img id="v" alt="frame">
    <div class="bar"><button id="pp">Pause</button><input id="sc" type="range" min="0" max="#{length(data) - 1}" value="0"><span id="n"></span></div>
    <script>
    const F = #{Jason.encode!(data)};
    const v = document.getElementById('v'), sc = document.getElementById('sc'), n = document.getElementById('n'), pp = document.getElementById('pp');
    let i = 0, playing = true;
    const show = (k) => { i = (k + F.length) % F.length; v.src = F[i]; sc.value = i; n.textContent = (i + 1) + ' / ' + F.length; };
    show(0);
    setInterval(() => { if (playing) show(i + 1); }, 160);
    sc.oninput = () => { playing = false; pp.textContent = 'Play'; show(+sc.value); };
    pp.onclick = () => { playing = !playing; pp.textContent = playing ? 'Pause' : 'Play'; };
    </script></body></html>
    """
  end
end
