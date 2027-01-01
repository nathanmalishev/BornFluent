defmodule LanguageAppWeb.NumberSpotLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.Content.Speech
  alias LanguageApp.Content.Speech.Fake, as: SpeechFake
  alias LanguageApp.Numbers

  setup do
    start_supervised!(SpeechFake)
    SpeechFake.reset()

    old_speech = Application.get_env(:language_app, Speech)
    Application.put_env(:language_app, Speech, adapter: SpeechFake)

    on_exit(fn ->
      if is_nil(old_speech) do
        Application.delete_env(:language_app, Speech)
      else
        Application.put_env(:language_app, Speech, old_speech)
      end
    end)

    %{user: user_fixture()}
  end

  defp query_of(path) do
    path |> URI.parse() |> Map.get(:query, "") |> URI.decode_query()
  end

  defp start_run(conn, user, level) do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers/spot")
    view |> element("#spot-level-#{level}") |> render_click()
    path = assert_patch(view)
    {view, path, query_of(path)}
  end

  test "signed out redirects to login", %{conn: conn} do
    assert redirected_to(get(conn, ~p"/vocab/listen/numbers/spot")) == "/users/log-in"
  end

  test "starts a run, plays, and accepts a correct tap", %{conn: conn, user: user} do
    {view, _path, query} = start_run(conn, user, "easy")

    assert query["phase"] == "ready"
    assert query["lives"] == "3"
    assert query["r"] == "0"
    assert has_element?(view, "#spot-target")
    assert has_element?(view, "#spot-start")

    view |> element("#spot-start") |> render_click()
    playing_path = assert_patch(view)
    assert query_of(playing_path)["phase"] == "playing"
    assert has_element?(view, "#spot-tap")
    assert has_element?(view, "#spot-game[data-phase='playing']")

    # Reload during playback restores the same playing round.
    {:ok, reloaded, _html} = conn |> log_in_user(user) |> live(playing_path)
    assert has_element?(reloaded, "#spot-game[data-phase='playing']")

    assert reloaded |> element("#spot-target") |> render() ==
             view |> element("#spot-target") |> render()

    seed = String.to_integer(query["seed"])
    sequence = Numbers.spot_round(:easy, seed, total: 8, target_count: 1)
    target_item = Enum.find(sequence.items, & &1.target?)

    reloaded
    |> render_hook("tap", %{"clip_index" => target_item.index, "offset_ms" => 120})

    result_path = assert_patch(reloaded)
    result_query = query_of(result_path)
    assert result_query["phase"] == "result"
    assert result_query["result"] == "correct"
    assert has_element?(reloaded, "#spot-result[data-result='correct']")
    assert has_element?(reloaded, "#spot-next")

    reloaded |> element("#spot-next") |> render_click()
    next_query = query_of(assert_patch(reloaded))
    assert next_query["r"] == "1"
    assert next_query["lives"] == "3"
    assert next_query["phase"] == "ready"
  end

  test "wrong taps and timeouts cost lives until game over", %{conn: conn, user: user} do
    {view, _path, query} = start_run(conn, user, "easy")

    view |> element("#spot-start") |> render_click()
    assert_patch(view)
    seed = String.to_integer(query["seed"])
    sequence = Numbers.spot_round(:easy, seed, total: 8, target_count: 1)
    wrong_item = Enum.find(sequence.items, &(not &1.target?))

    view
    |> render_hook("tap", %{"clip_index" => wrong_item.index, "offset_ms" => 100})

    path = assert_patch(view)
    query = query_of(path)
    assert query["lives"] == "2"
    assert query["result"] == "wrong"
    assert has_element?(view, "#spot-result[data-result='wrong']")

    view |> element("#spot-next") |> render_click()
    assert_patch(view)
    view |> element("#spot-start") |> render_click()
    assert_patch(view)
    view |> render_hook("timeout", %{})
    path = assert_patch(view)
    query = query_of(path)
    assert query["lives"] == "1"
    assert query["result"] == "timeout"
    assert has_element?(view, "#spot-result[data-result='timeout']")

    view |> element("#spot-next") |> render_click()
    assert_patch(view)
    view |> element("#spot-start") |> render_click()
    assert_patch(view)
    view |> render_hook("timeout", %{})
    path = assert_patch(view)
    assert query_of(path)["lives"] == "0"
    assert has_element?(view, "#spot-game-over")
  end

  test "too-late taps on the target count as slow and completion shows summary", %{
    conn: conn,
    user: user
  } do
    {view, _path, query} = start_run(conn, user, "medium")

    view |> element("#spot-start") |> render_click()
    assert_patch(view)
    seed = String.to_integer(query["seed"])
    sequence = Numbers.spot_round(:medium, seed, total: 8, target_count: 1)
    target_item = Enum.find(sequence.items, & &1.target?)

    view
    |> render_hook("tap", %{
      "clip_index" => target_item.index,
      "offset_ms" => target_item.duration_ms + 5000
    })

    path = assert_patch(view)
    assert query_of(path)["result"] == "slow"
    assert query_of(path)["lives"] == "2"

    # Jump to the final round result and advance to completion.
    final_path =
      path
      |> then(fn _ ->
        "/vocab/listen/numbers/spot?" <>
          URI.encode_query(%{
            "level" => "medium",
            "seed" => query["seed"],
            "r" => "4",
            "lives" => "3",
            "phase" => "result",
            "result" => "correct"
          })
      end)

    {:ok, final_view, _html} = conn |> log_in_user(user) |> live(final_path)
    assert has_element?(final_view, "#spot-result[data-result='correct']")

    final_view |> element("#spot-next") |> render_click()
    completed_path = assert_patch(final_view)
    assert query_of(completed_path)["r"] == "5"
    assert has_element?(final_view, "#spot-complete")
  end

  test "audio errors do not cost a life and can be retried", %{conn: conn, user: user} do
    {view, _path, query} = start_run(conn, user, "easy")
    view |> element("#spot-start") |> render_click()
    assert_patch(view)

    target_html = view |> element("#spot-target") |> render()
    round_html = view |> element("#spot-round") |> render()
    lives_html = view |> element("#spot-lives") |> render()

    view |> render_hook("audio_error", %{"clip_index" => 0})
    path = assert_patch(view)
    result_query = query_of(path)
    assert result_query["phase"] == "audio_error"
    assert result_query["lives"] == query["lives"]
    assert has_element?(view, "#spot-audio-error")
    assert has_element?(view, "#spot-retry-audio")

    {:ok, restored, _html} = conn |> log_in_user(user) |> live(path)
    assert has_element?(restored, "#spot-audio-error")
    assert restored |> element("#spot-target") |> render() == target_html
    assert restored |> element("#spot-round") |> render() == round_html
    assert restored |> element("#spot-lives") |> render() == lives_html

    restored |> element("#spot-retry-audio") |> render_click()
    retry_path = assert_patch(restored)
    assert query_of(retry_path)["phase"] == "playing"
    assert query_of(retry_path)["lives"] == query["lives"]
    assert has_element?(restored, "#spot-game[data-phase='playing']")
  end

  test "result replay control keeps the graded result unchanged", %{conn: conn, user: user} do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers/spot")
    view |> element("#spot-level-easy") |> render_click()
    path = assert_patch(view)
    query = query_of(path)

    result_path =
      "/vocab/listen/numbers/spot?" <>
        URI.encode_query(%{
          "level" => "easy",
          "seed" => query["seed"],
          "r" => "0",
          "lives" => "3",
          "phase" => "result",
          "result" => "correct"
        })

    {:ok, result_view, _html} = conn |> log_in_user(user) |> live(result_path)
    assert has_element?(result_view, "#spot-replay-result[data-spot-replay]")

    result_view |> element("#spot-replay-result") |> render_click()
    assert has_element?(result_view, "#spot-result[data-result='correct']")
    refute has_element?(result_view, "#spot-tap")
  end

  test "canonicalizes invalid params and supports restart", %{conn: conn, user: user} do
    assert {:error, {:live_redirect, %{to: "/vocab/listen/numbers/spot"}}} =
             conn |> log_in_user(user) |> live("/vocab/listen/numbers/spot?foo=bar")

    {view, _path, _query} = start_run(conn, user, "hard")
    view |> element("#spot-start") |> render_click()
    assert_patch(view)

    view |> element("#spot-change-level") |> render_click()
    assert_patch(view, ~p"/vocab/listen/numbers/spot")
    assert has_element?(view, "#spot-setup")
  end

  test "Spanish spot round shows Spanish target words, uses es clips, and accepts a correct tap",
       %{
         conn: conn,
         user: user
       } do
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    tmp_root =
      Path.join(System.tmp_dir!(), "spot_live_es_#{System.unique_integer([:positive])}")

    Application.put_env(:language_app, LanguageApp.Storage,
      adapter: LanguageApp.Storage.Local,
      local: [root: tmp_root]
    )

    on_exit(fn ->
      File.rm_rf(tmp_root)
      if old_storage, do: Application.put_env(:language_app, LanguageApp.Storage, old_storage)
    end)

    {:ok, view, _html} = conn |> log_in_user(user) |> live("/es/vocab/listen/numbers/spot")
    assert has_element?(view, "#spot-setup")
    view |> element("#spot-level-easy") |> render_click()
    path = assert_patch(view)
    assert String.starts_with?(path, "/es/vocab/listen/numbers/spot?")
    query = query_of(path)
    seed = String.to_integer(query["seed"])

    sequence = Numbers.spot_round(:easy, seed, total: 8, target_count: 1, language: "es")

    for item <- sequence.items do
      assert {:ok, _clip} =
               LanguageApp.Content.NumberAudio.generate_clip(item.zh_text, language: "es")
    end

    {:ok, view, _html} = conn |> log_in_user(user) |> live(path)
    assert has_element?(view, "#spot-target")
    assert view |> element("#spot-target-chinese") |> render() =~ sequence.target_chinese
    refute view |> element("#spot-target") |> render() =~ "font-cjk"

    game_html = view |> element("#spot-game") |> render()
    assert game_html =~ "es/seed/audio/numbers"
    assert game_html =~ sequence.target_chinese

    view |> element("#spot-start") |> render_click()
    playing_path = assert_patch(view)
    assert String.starts_with?(playing_path, "/es/vocab/listen/numbers/spot?")
    assert query_of(playing_path)["phase"] == "playing"
    assert has_element?(view, "#spot-tap")

    target_item = Enum.find(sequence.items, & &1.target?)

    view
    |> render_hook("tap", %{"clip_index" => target_item.index, "offset_ms" => 120})

    result_path = assert_patch(view)
    assert query_of(result_path)["result"] == "correct"
    assert has_element?(view, "#spot-result[data-result='correct']")

    {:ok, restored, _html} = conn |> log_in_user(user) |> live(result_path)
    assert has_element?(restored, "#spot-result[data-result='correct']")
  end

  test "French spot round shows French target words, uses fr clips, and accepts a correct tap",
       %{
         conn: conn,
         user: user
       } do
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    tmp_root =
      Path.join(System.tmp_dir!(), "spot_live_fr_#{System.unique_integer([:positive])}")

    Application.put_env(:language_app, LanguageApp.Storage,
      adapter: LanguageApp.Storage.Local,
      local: [root: tmp_root]
    )

    on_exit(fn ->
      File.rm_rf(tmp_root)
      if old_storage, do: Application.put_env(:language_app, LanguageApp.Storage, old_storage)
    end)

    {:ok, view, _html} = conn |> log_in_user(user) |> live("/fr/vocab/listen/numbers/spot")
    assert has_element?(view, "#spot-setup")
    view |> element("#spot-level-easy") |> render_click()
    path = assert_patch(view)
    assert String.starts_with?(path, "/fr/vocab/listen/numbers/spot?")
    query = query_of(path)
    seed = String.to_integer(query["seed"])

    sequence = Numbers.spot_round(:easy, seed, total: 8, target_count: 1, language: "fr")
    pregen = Numbers.pregen_texts("fr")

    for item <- sequence.items do
      assert item.zh_text in pregen

      assert {:ok, _clip} =
               LanguageApp.Content.NumberAudio.generate_clip(item.zh_text, language: "fr")
    end

    assert Enum.any?(SpeechFake.calls(), fn call ->
             call.opts[:language] == "fr" and call.opts[:voice] == "fr-FR-DeniseNeural"
           end)

    {:ok, view, _html} = conn |> log_in_user(user) |> live(path)
    assert has_element?(view, "#spot-target")
    assert view |> element("#spot-target-chinese") |> render() =~ sequence.target_chinese
    refute view |> element("#spot-target") |> render() =~ "font-cjk"

    game_html = view |> element("#spot-game") |> render()
    assert game_html =~ "fr/seed/audio/numbers"
    assert game_html =~ sequence.target_chinese
    assert game_html =~ ~s(data-audio-lang="fr-FR")

    view |> element("#spot-start") |> render_click()
    playing_path = assert_patch(view)
    assert String.starts_with?(playing_path, "/fr/vocab/listen/numbers/spot?")
    assert query_of(playing_path)["phase"] == "playing"
    assert has_element?(view, "#spot-tap")

    target_item = Enum.find(sequence.items, & &1.target?)

    view
    |> render_hook("tap", %{"clip_index" => target_item.index, "offset_ms" => 120})

    result_path = assert_patch(view)
    assert query_of(result_path)["result"] == "correct"
    assert has_element?(view, "#spot-result[data-result='correct']")

    {:ok, restored, _html} = conn |> log_in_user(user) |> live(result_path)
    assert has_element?(restored, "#spot-result[data-result='correct']")
  end

  test "Russian spot game is still redirected", %{conn: conn, user: user} do
    assert {:error, {:redirect, %{to: "/ru"}}} =
             conn |> log_in_user(user) |> live("/ru/vocab/listen/numbers/spot")
  end
end
