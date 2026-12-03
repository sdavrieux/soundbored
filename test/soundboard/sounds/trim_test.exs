defmodule Soundboard.Sounds.TrimTest do
  use ExUnit.Case, async: true

  alias Soundboard.Sounds.Trim

  setup do
    dir = Path.join(System.tmp_dir!(), "soundboard-trim-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  test "parse/1 keeps a few milliseconds before the first sound" do
    log = "[silencedetect] silence_start: 0\n[silencedetect] silence_end: 0.52381 | dur: 0.52381"
    assert Trim.parse(log) == 0.514
    assert Trim.parse("silence_start: -2.1e-05\nsilence_end: 1.3 | dur") == 1.29
  end

  test "parse/1 ignores clips that start with sound or barely-silent heads" do
    assert Trim.parse("silence_start: 1.2\nsilence_end: 1.5") == 0.0
    assert Trim.parse("silence_start: 0\nsilence_end: 0.02") == 0.0
    assert Trim.parse("silence_start: 0\n") == 0.0
    assert Trim.parse("") == 0.0
  end

  for ext <- ~w(.mp3 .wav .ogg .m4a) do
    test "cuts leading silence from #{ext} files in place", %{dir: dir} do
      path = tone_after_silence(dir, "late#{unquote(ext)}")

      assert {:ok, seconds} = Trim.leading_silence(path)
      assert_in_delta seconds, 0.99, 0.03
      assert_in_delta duration(path), 1.0, 0.08
      assert {:ok, +0.0} = Trim.leading_silence(path)
      assert File.ls!(dir) == ["late#{unquote(ext)}"]
    end
  end

  test "reports missing files", %{dir: dir} do
    assert {:error, "Sound file not found"} = Trim.leading_silence(Path.join(dir, "nope.mp3"))
  end

  defp tone_after_silence(dir, name) do
    path = Path.join(dir, name)

    assert {_, 0} =
             System.cmd(System.find_executable("ffmpeg"), [
               "-v",
               "error",
               "-f",
               "lavfi",
               "-i",
               "sine=frequency=440:duration=1,adelay=1000:all=1",
               path
             ])

    path
  end

  defp duration(path) do
    {out, 0} =
      System.cmd(System.find_executable("ffmpeg"), ["-i", path, "-f", "null", "-"],
        stderr_to_stdout: true
      )

    [_, h, m, s] =
      Regex.run(~r/time=(\d+):(\d+):([\d.]+)/, out |> String.split("\r") |> List.last())

    String.to_integer(h) * 3600 + String.to_integer(m) * 60 + String.to_float(s)
  end
end
