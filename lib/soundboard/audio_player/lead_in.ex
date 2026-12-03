defmodule Soundboard.AudioPlayer.LeadIn do
  @moduledoc """
  Finds the silence at the start of a local clip so playback can seek past it.
  Many downloaded clips open with 0.1-3.5 s of digital silence, which otherwise
  plays as a delay after every click. Offsets are cached per file version.
  """

  @table :sound_lead_in_cache
  # Quieter than this is inaudible in a voice channel.
  @threshold "-60dB"
  # Keep a little silence so the first transient is not clipped.
  @keep_seconds 0.01
  @min_skip_seconds 0.03
  @scan_seconds 10

  @doc "Creates the offset cache; call from a long-lived process."
  def ensure_table do
    if :ets.whereis(@table) == :undefined do
      :ets.new(@table, [:set, :named_table, :public, read_concurrency: true])
    end

    :ok
  end

  @doc "ffmpeg input options that skip the leading silence of `input`."
  def seek_args(input) do
    case offset(input) do
      skip when skip > 0 -> ["-ss", :erlang.float_to_binary(skip, decimals: 3)]
      _ -> []
    end
  end

  @doc "Seconds of leading silence to skip; 0.0 for URLs and unreadable files."
  def offset(input) do
    with {:ok, %File.Stat{type: :regular, size: size, mtime: mtime}} <- File.stat(input),
         ffmpeg when is_binary(ffmpeg) <- System.find_executable("ffmpeg") do
      cached({input, size, mtime}, fn -> detect(ffmpeg, input) end)
    else
      _ -> 0.0
    end
  end

  defp cached(key, compute) do
    if :ets.whereis(@table) == :undefined do
      compute.()
    else
      case :ets.lookup(@table, key) do
        [{^key, skip}] ->
          skip

        [] ->
          skip = compute.()
          :ets.insert(@table, {key, skip})
          skip
      end
    end
  end

  defp detect(ffmpeg, input) do
    args =
      ["-nostdin", "-hide_banner", "-t", "#{@scan_seconds}", "-i", input, "-vn"] ++
        ["-af", "silencedetect=n=#{@threshold}:d=0.02", "-f", "null", "-"]

    case System.cmd(ffmpeg, args, stderr_to_stdout: true) do
      {log, 0} -> parse(log)
      _ -> 0.0
    end
  end

  @doc false
  def parse(log) do
    with {start, _} <- capture(~r/silence_start: (\S+)/, log),
         true <- start <= 0.001,
         {stop, _} <- capture(~r/silence_end: (\S+)/, log),
         true <- stop < @scan_seconds - 0.1,
         skip when skip >= @min_skip_seconds <- stop - @keep_seconds do
      Float.round(skip, 3)
    else
      _ -> 0.0
    end
  end

  defp capture(regex, log) do
    case Regex.run(regex, log) do
      [_, value] -> Float.parse(value)
      nil -> :error
    end
  end
end
