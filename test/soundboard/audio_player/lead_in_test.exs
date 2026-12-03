defmodule Soundboard.AudioPlayer.LeadInTest do
  use ExUnit.Case, async: true

  alias Soundboard.AudioPlayer.LeadIn

  test "parse/1 skips leading silence but keeps a few milliseconds" do
    log = "[silencedetect] silence_start: 0\n[silencedetect] silence_end: 0.52381 | dur: 0.52381"
    assert LeadIn.parse(log) == 0.514
    assert LeadIn.parse("silence_start: -2.1e-05\nsilence_end: 1.3 | dur") == 1.29
  end

  test "parse/1 keeps clips that start with sound, barely-silent heads and silent files" do
    assert LeadIn.parse("silence_start: 1.2\nsilence_end: 1.5") == 0.0
    assert LeadIn.parse("silence_start: 0\nsilence_end: 0.02") == 0.0
    assert LeadIn.parse("silence_start: 0\n") == 0.0
    assert LeadIn.parse("silence_start: 0\nsilence_end: 10") == 0.0
    assert LeadIn.parse("") == 0.0
  end

  test "seek_args/1 leaves URLs and missing files untouched" do
    assert LeadIn.seek_args("https://example.com/clip.mp3") == []
    assert LeadIn.seek_args("/nonexistent/clip.mp3") == []
  end
end
