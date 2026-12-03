defmodule Soundboard.Sounds.Trim do
  @moduledoc """
  Cuts the silence at the start of a local sound file, in place.
  Many downloaded clips open with up to a few seconds of digital silence.
  """

  require Logger

  # Quieter than this is inaudible in a voice channel.
  @threshold "-60dB"
  # Keep a little silence so the first transient is not clipped.
  @keep_seconds 0.01
  @min_trim_seconds 0.03
  @scan_seconds 30

  @doc """
  Rewrites `path` without its leading silence.
  Returns the seconds removed; `{:ok, 0.0}` leaves the file untouched.
  """
  @spec leading_silence(String.t()) :: {:ok, float()} | {:error, String.t()}
  def leading_silence(path) do
    with {:ok, ffmpeg} <- ffmpeg(),
         true <- File.regular?(path) || {:error, "Sound file not found"},
         {:ok, seconds} <- detect(ffmpeg, path) do
      if seconds > 0, do: cut(ffmpeg, path, seconds), else: {:ok, 0.0}
    end
  end

  @doc false
  def parse(log) do
    with {start, _} <- capture(~r/silence_start: (\S+)/, log),
         true <- start <= 0.001,
         {stop, _} <- capture(~r/silence_end: (\S+)/, log),
         seconds when seconds >= @min_trim_seconds <- stop - @keep_seconds do
      Float.round(seconds, 3)
    else
      _ -> 0.0
    end
  end

  defp detect(ffmpeg, path) do
    args =
      ["-nostdin", "-hide_banner", "-t", "#{@scan_seconds}", "-i", path, "-vn"] ++
        ["-af", "silencedetect=n=#{@threshold}:d=0.02", "-f", "null", "-"]

    case System.cmd(ffmpeg, args, stderr_to_stdout: true) do
      {log, 0} -> {:ok, parse(log)}
      _ -> {:error, "Could not read this sound"}
    end
  end

  defp cut(ffmpeg, path, seconds) do
    tmp =
      Path.join(
        Path.dirname(path),
        ".trim-#{System.unique_integer([:positive])}-#{Path.basename(path)}"
      )

    # silenceremove cuts at the exact sample; seeking with -ss lands early on MP3.
    filter =
      "silenceremove=start_periods=1:start_threshold=#{@threshold}:" <>
        "start_silence=#{@keep_seconds}:detection=peak"

    args =
      ["-nostdin", "-v", "error", "-y", "-i", path, "-vn", "-af", filter] ++
        ["-map_metadata", "0"] ++ codec_args(Path.extname(path)) ++ [tmp]

    with {_, 0} <- System.cmd(ffmpeg, args, stderr_to_stdout: true),
         :ok <- File.rename(tmp, path) do
      {:ok, seconds}
    else
      error ->
        File.rm(tmp)
        Logger.error("Trimming #{path} failed: #{inspect(error)}")
        {:error, "Could not trim this sound"}
    end
  end

  # Re-encode at a high quality so the cut costs no audible detail.
  defp codec_args(ext) do
    case String.downcase(ext) do
      ".mp3" -> ["-c:a", "libmp3lame", "-q:a", "2"]
      ".ogg" -> ["-c:a", "libopus", "-b:a", "160k"]
      ".m4a" -> ["-c:a", "aac", "-b:a", "192k"]
      _ -> []
    end
  end

  defp capture(regex, log) do
    case Regex.run(regex, log) do
      [_, value] -> Float.parse(value)
      nil -> :error
    end
  end

  defp ffmpeg do
    path =
      case Application.get_env(:soundboard, :ffmpeg_executable, :system) do
        :system -> System.find_executable("ffmpeg")
        path when is_binary(path) -> path
        _ -> nil
      end

    if path, do: {:ok, path}, else: {:error, "ffmpeg is not installed on this host"}
  end
end
