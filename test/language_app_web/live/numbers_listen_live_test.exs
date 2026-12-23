defmodule LanguageAppWeb.NumbersListenLiveTest do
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

      :rand.seed(:exsss, {1, 2, 3})
    end)

    %{user: user_fixture()}
  end

  defp query_of(path) do
    path |> URI.parse() |> Map.get(:query, "") |> URI.decode_query()
  end

  test "signed out redirects to login", %{conn: conn} do
    assert redirected_to(get(conn, ~p"/vocab/listen/numbers")) == "/users/log-in"
  end

  test "setup shows ranges and starts a deterministic session", %{conn: conn, user: user} do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")

    assert has_element?(view, "#numbers-setup")
    assert has_element?(view, "#numbers-level-easy")
    assert has_element?(view, "#numbers-level-medium")
    assert has_element?(view, "#numbers-level-hard")

    view |> element("#numbers-level-easy") |> render_click()
    path = assert_patch(view)
    query = query_of(path)

    assert query["level"] == "easy"
    assert query["q"] == "0"
    assert is_binary(query["seed"])
    assert length(String.split(query["o"], ",")) == 10
    assert has_element?(view, "#numbers-question")
    assert has_element?(view, "#numbers-progress", "Question 1 of 10")
    assert has_element?(view, "#numbers-replay")
  end

  test "grades digits, Chinese variants, pinyin, and restores state from URL", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")
    view |> element("#numbers-level-easy") |> render_click()
    path = assert_patch(view)
    values = query_of(path)["o"] |> String.split(",") |> Enum.map(&String.to_integer/1)
    first = hd(values)

    view
    |> form("#numbers-answer-form", %{"answer" => Integer.to_string(first)})
    |> render_submit()

    graded_path = assert_patch(view)
    assert query_of(graded_path)["s"] == "100"
    assert has_element?(view, "#numbers-result[data-correct='true']")
    assert has_element?(view, "#numbers-score", "100 / 100")

    {:ok, restored, _html} = conn |> log_in_user(user) |> live(graded_path)
    assert has_element?(restored, "#numbers-result[data-correct='true']")
    assert has_element?(restored, "#numbers-submitted-answer", Integer.to_string(first))

    restored |> element("#numbers-next") |> render_click()
    next_path = assert_patch(restored)
    next_query = query_of(next_path)
    assert next_query["q"] == "1"
    assert next_query["o"] == query_of(path)["o"]

    second = Enum.at(values, 1)

    restored
    |> form("#numbers-answer-form", %{"answer" => Numbers.colloquial(second)})
    |> render_submit()

    assert query_of(assert_patch(restored))["s"] == "100"

    restored |> element("#numbers-next") |> render_click()
    assert_patch(restored)
    third = Enum.at(values, 2)

    restored
    |> form("#numbers-answer-form", %{"answer" => Numbers.to_pinyin(Numbers.to_chinese(third))})
    |> render_submit()

    assert query_of(assert_patch(restored))["s"] == "100"
  end

  test "marks wrong answers incorrect and shows all accepted readings", %{conn: conn, user: user} do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")
    view |> element("#numbers-level-medium") |> render_click()
    path = assert_patch(view)
    first = query_of(path)["o"] |> String.split(",") |> hd()

    view
    |> form("#numbers-answer-form", %{"answer" => "999999"})
    |> render_submit()

    graded_path = assert_patch(view)
    assert query_of(graded_path)["s"] == "0"
    assert has_element?(view, "#numbers-result[data-correct='false']")
    assert has_element?(view, "#numbers-correct-value", first)
    assert has_element?(view, "#numbers-correct-variants")
  end

  test "recomputes missing score from a restored answer", %{conn: conn, user: user} do
    first = LanguageApp.Numbers.list_rounds(:easy, 1, 10) |> hd() |> Map.fetch!(:value)

    assert {:error, {:live_redirect, %{to: to}}} =
             conn
             |> log_in_user(user)
             |> live("/vocab/listen/numbers?level=easy&seed=1&a=#{first}")

    {:ok, view, _html} = conn |> log_in_user(user) |> live(to)
    assert has_element?(view, "#numbers-result[data-correct='true']")
    assert has_element?(view, "#numbers-score", "100 / 100")
  end

  test "rejects unsupported numbers in a saved snapshot without crashing", %{
    conn: conn,
    user: user
  } do
    assert {:error, {:live_redirect, %{to: to}}} =
             conn
             |> log_in_user(user)
             |> live("/vocab/listen/numbers?level=easy&seed=1&o=100000")

    {:ok, view, _html} = conn |> log_in_user(user) |> live(to)
    assert has_element?(view, "#numbers-question")
    refute has_element?(view, "#numbers-unavailable")
  end

  test "shows an audio error with retry when the clip is missing and clears it when available", %{
    conn: conn,
    user: user
  } do
    old_storage = Application.get_env(:language_app, LanguageApp.Storage)

    tmp_root =
      Path.join(System.tmp_dir!(), "numbers_live_missing_#{System.unique_integer([:positive])}")

    Application.put_env(:language_app, LanguageApp.Storage,
      adapter: LanguageApp.Storage.Local,
      local: [root: tmp_root]
    )

    on_exit(fn ->
      File.rm_rf(tmp_root)
      if old_storage, do: Application.put_env(:language_app, LanguageApp.Storage, old_storage)
    end)

    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")
    view |> element("#numbers-level-easy") |> render_click()
    path = assert_patch(view)
    query = query_of(path)
    first = query["o"] |> String.split(",") |> hd()
    current = Numbers.build_round(String.to_integer(first), String.to_integer(query["seed"]), 0)

    assert has_element?(view, "#numbers-audio-error")
    assert has_element?(view, "#numbers-audio-retry")
    refute has_element?(view, "#numbers-answer-form")

    view |> render_hook("submit_answer", %{"answer" => first})
    refute has_element?(view, "#numbers-result")

    view |> element("#numbers-audio-retry") |> render_click()
    assert has_element?(view, "#numbers-audio-error")

    assert {:ok, _clip} = LanguageApp.Content.NumberAudio.generate_clip(current.zh_text)

    view |> element("#numbers-audio-retry") |> render_click()
    retry_path = assert_patch(view)
    refute Map.has_key?(query_of(retry_path), "e")
    refute has_element?(view, "#numbers-audio-error")
    assert has_element?(view, "#numbers-answer-form")
    assert has_element?(view, "#numbers-question[data-audio-blocked='false']")
    refute has_element?(view, "#numbers-question[data-audio-url='']")
  end

  test "browser playback errors block scoring and restore from the URL", %{
    conn: conn,
    user: user
  } do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")
    view |> element("#numbers-level-easy") |> render_click()
    path = assert_patch(view)
    query = query_of(path)
    first = query["o"] |> String.split(",") |> hd()

    refute has_element?(view, "#numbers-question[data-audio-url='']")

    view |> render_hook("audio_error", %{})
    error_path = assert_patch(view)
    assert query_of(error_path)["e"] == "1"
    assert has_element?(view, "#numbers-audio-error")
    refute has_element?(view, "#numbers-answer-form")

    view |> render_hook("submit_answer", %{"answer" => first})
    refute has_element?(view, "#numbers-result")

    {:ok, restored, _html} = conn |> log_in_user(user) |> live(error_path)
    assert has_element?(restored, "#numbers-audio-error")
    refute has_element?(restored, "#numbers-answer-form")

    restored |> element("#numbers-audio-retry") |> render_click()
    retry_path = assert_patch(restored)
    refute Map.has_key?(query_of(retry_path), "e")
    assert_push_event(restored, "audio_retry", %{})
    refute has_element?(restored, "#numbers-audio-error")
    assert has_element?(restored, "#numbers-answer-form")
  end

  test "rejects empty answers and canonicalizes invalid params", %{conn: conn, user: user} do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen/numbers")
    view |> element("#numbers-level-easy") |> render_click()
    assert_patch(view)

    view |> form("#numbers-answer-form", %{"answer" => "   "}) |> render_submit()
    assert has_element?(view, "#numbers-answer-error")

    assert {:error, {:live_redirect, %{to: "/vocab/listen/numbers"}}} =
             conn |> log_in_user(user) |> live("/vocab/listen/numbers?foo=bar")
  end

  test "listening hub links to number games", %{conn: conn, user: user} do
    {:ok, view, _html} = conn |> log_in_user(user) |> live(~p"/vocab/listen")

    assert has_element?(view, "#listening-numbers-practice-link[href='/vocab/listen/numbers']")
    assert has_element?(view, "#listening-numbers-spot-link[href='/vocab/listen/numbers/spot']")
  end
end
