defmodule LanguageApp.Content.Speech.Azure do
  @moduledoc """
  Azure AI Speech adapter.

  Invokes `scripts/azure_tts_timing.py` through `System.cmd` (no shell), reads
  the timing JSON and MP3 produced in a temporary directory, normalizes the
  timings with `LanguageApp.Content.Timing.normalize/1`, and returns the MP3
  binary plus normalized word boundaries.

  Credentials are read from the environment by the script:
  `AZURE_SPEECH_KEY` and `AZURE_SPEECH_REGION` (loaded from `.env` in dev by
  `config/runtime.exs`). They are never logged by this module and never placed
  in command-line arguments.

  Options:

    * `:script` - path to the Python script (default `Speech.script_path/1`)
    * `:python` - interpreter path (default `python3` from PATH)
    * `:voice` - Azure voice (default `Speech.voice/1`; callers that want
      per-story variation use `Speech.story_voice/1` once per story)
    * `:backend` - `"auto"` | `"sdk"` | `"websocket"` (passed through)
    * `:timeout` - command timeout in ms (default 45_000)
    * `:check_env` - verify Azure env vars before running (default true)
  """

  @behaviour LanguageApp.Content.Speech

  alias LanguageApp.Content.{Speech, Timing}

  @default_timeout 45_000

  @impl true
  @spec synthesize(String.t(), keyword()) :: {:ok, Speech.result()} | {:error, term()}
  def synthesize(text, opts \\ []) when is_binary(text) do
    with :ok <- check_env(opts),
         {:ok, python} <- python_executable(opts),
         {:ok, script} <- script_file(opts) do
      voice = Speech.voice(opts)
      timeout = Keyword.get(opts, :timeout, @default_timeout)

      tmp_dir =
        Path.join(
          System.tmp_dir!(),
          "language_app_tts_#{System.unique_integer([:positive, :monotonic])}"
        )

      json_path = Path.join(tmp_dir, "timings.json")
      audio_path = Path.join(tmp_dir, "speech.mp3")

      try do
        with :ok <- mkdir_p(tmp_dir),
             {:ok, output} <-
               run_script(python, script, text, json_path, audio_path, voice, opts, timeout),
             {:ok, json_binary} <- read_file(json_path),
             {:ok, decoded} <- decode_json(json_binary),
             {:ok, normalized} <- normalize_timing(decoded),
             {:ok, audio} <- read_audio(audio_path) do
          {:ok,
           %{
             audio: audio,
             audio_duration_ms: normalized.audio_duration_ms,
             words: normalized.words,
             voice: normalized.voice || voice,
             audio_format: normalized.audio_format,
             text: normalized.text || text,
             command_output: truncate(output, 300)
           }}
        end
      after
        File.rm_rf(tmp_dir)
      end
    end
  end

  ## Internal

  defp check_env(opts) do
    if Keyword.get(opts, :check_env, true) do
      missing =
        Enum.filter(["AZURE_SPEECH_KEY", "AZURE_SPEECH_REGION"], fn name ->
          value = System.get_env(name)
          is_nil(value) or String.trim(value) == ""
        end)

      case missing do
        [] -> :ok
        names -> {:error, {:missing_azure_credentials, names}}
      end
    else
      :ok
    end
  end

  defp python_executable(opts) do
    case Keyword.get(opts, :python) do
      nil ->
        case System.find_executable("python3") || System.find_executable("python") do
          nil -> {:error, :python_not_found}
          path -> {:ok, path}
        end

      path ->
        if File.exists?(path) or System.find_executable(path) do
          {:ok, path}
        else
          {:error, {:python_not_found, path}}
        end
    end
  end

  defp script_file(opts) do
    script = Speech.script_path(opts)

    if File.exists?(script) do
      {:ok, script}
    else
      {:error, {:tts_script_not_found, script}}
    end
  end

  defp run_script(python, script, text, json_path, audio_path, voice, opts, timeout) do
    args =
      [
        script,
        "--text",
        text,
        "--out",
        json_path,
        "--audio",
        audio_path,
        "--voice",
        voice
      ] ++ backend_args(opts)

    result =
      Task.async_stream(
        [args],
        fn cmd_args -> System.cmd(python, cmd_args, stderr_to_stdout: true) end,
        timeout: timeout,
        on_timeout: :kill_task,
        max_concurrency: 1
      )
      |> Enum.to_list()

    case result do
      [{:ok, {output, 0}}] ->
        {:ok, output}

      [{:ok, {output, code}}] ->
        {:error, {:tts_failed, code, truncate(output, 500)}}

      [{:exit, :timeout}] ->
        {:error, :timeout}

      [{:exit, reason}] ->
        {:error, {:tts_failed, reason}}
    end
  end

  defp backend_args(opts) do
    case Keyword.get(opts, :backend) do
      nil -> []
      backend when is_binary(backend) -> ["--backend", backend]
      _ -> []
    end
  end

  defp mkdir_p(dir) do
    case File.mkdir_p(dir) do
      :ok -> :ok
      {:error, reason} -> {:error, {:tmp_dir_failed, reason}}
    end
  end

  defp read_file(path) do
    case File.read(path) do
      {:ok, binary} -> {:ok, binary}
      {:error, reason} -> {:error, {:timing_file_read_failed, reason}}
    end
  end

  defp read_audio(path) do
    case File.read(path) do
      {:ok, <<>>} -> {:error, :empty_audio}
      {:ok, binary} -> {:ok, binary}
      {:error, reason} -> {:error, {:audio_file_read_failed, reason}}
    end
  end

  defp decode_json(binary) do
    case Jason.decode(binary) do
      {:ok, %{} = map} -> {:ok, map}
      {:ok, _} -> {:error, :invalid_timing_json}
      {:error, _} -> {:error, :invalid_timing_json}
    end
  end

  defp normalize_timing(decoded) do
    case Timing.normalize(decoded) do
      {:ok, normalized} -> {:ok, normalized}
      {:error, reason} -> {:error, {:invalid_timings, reason}}
    end
  end

  defp truncate(value, max) when is_binary(value) do
    if String.length(value) > max do
      String.slice(value, 0, max) <> "…"
    else
      value
    end
  end

  defp truncate(value, max), do: value |> inspect() |> truncate(max)
end
