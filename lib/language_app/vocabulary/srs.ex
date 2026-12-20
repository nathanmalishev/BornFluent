defmodule LanguageApp.Vocabulary.SRS do
  @moduledoc """
  Deterministic SM-2-like spaced-repetition scheduling.

  The module is pure: given the current SRS state and a rating it returns the
  next state and a `due_at` timestamp based on the supplied `:now` (defaults to
  `DateTime.utc_now/0`). It is used by `LanguageApp.Vocabulary.update_srs/3`
  and can be unit-tested without a database.

  ## Ratings and scheduling

  Four ratings are supported (as atoms or strings): `:again`, `:hard`, `:good`,
  `:easy`.

    * `:again` - lapse: returns to a 10-minute learning step, `reps` resets to 0,
      `known_streak` resets to 0, `lapses` increments, ease decreases by 0.20,
      and status becomes `"needs_practice"`.
    * `:hard` - first review gives 0.5 days; later reviews multiply the current
      interval by 1.2 (minimum 1 day). Ease decreases by 0.15 and the known
      streak resets to 0 because `:hard` does not count toward promotion.
    * `:good` - first review gives 1 day; later reviews multiply by the current
      ease factor (minimum 1 day). Ease unchanged.
    * `:easy` - first review gives 4 days; later reviews multiply by
      `interval * ease * 1.3` (minimum 4 days). Ease increases by 0.15.

  `:good` and `:easy` increment `known_streak`; after 3 consecutive good/easy
  reviews (`known_promotion_streak/0`) status becomes `"known"`. `:again` and
  `:hard` reset the streak. A word already marked `"known"` stays `"known"` on
  non-again ratings.

  `ease_factor` is clamped to `[1.3, 3.0]`. Otherwise status is `"learning"`.
  `interval_days` is a float number of days (sub-day intervals are allowed,
  e.g. 10 minutes ≈ 0.0069 days) and `due_at` is
  `now + round(interval_days * 86_400)` seconds.

  ## Example

      state = SRS.new_state()
      result = SRS.review(state, :good, now: ~U[2026-01-01 12:00:00Z])
      result.interval_days #=> 1.0
      result.due_at        #=> ~U[2026-01-02 12:00:00Z]
  """

  @type rating :: :again | :hard | :good | :easy
  @type state :: %{
          required(:interval_days) => float(),
          required(:ease_factor) => float(),
          required(:reps) => non_neg_integer(),
          required(:lapses) => non_neg_integer(),
          optional(:known_streak) => non_neg_integer(),
          optional(:status) => String.t()
        }
  @type result :: %{
          interval_days: float(),
          ease_factor: float(),
          reps: non_neg_integer(),
          lapses: non_neg_integer(),
          known_streak: non_neg_integer(),
          due_at: DateTime.t(),
          last_reviewed_at: DateTime.t(),
          status: String.t()
        }

  @ratings [:again, :hard, :good, :easy]
  @known_promotion_streak 3
  # 10-minute learning step expressed in days.
  @again_interval_days 600 / 86_400
  @min_ease 1.3
  @max_ease 3.0
  @default_ease 2.5
  @seconds_per_day 86_400

  @doc "Returns the default SRS state for an unseen word."
  @spec new_state() :: state()
  def new_state do
    %{
      interval_days: 0.0,
      ease_factor: @default_ease,
      reps: 0,
      lapses: 0,
      known_streak: 0
    }
  end

  @doc "Returns the supported ratings."
  @spec ratings() :: [rating()]
  def ratings, do: @ratings

  @doc "Number of consecutive Good/Easy reviews required to promote a word to Known."
  @spec known_promotion_streak() :: pos_integer()
  def known_promotion_streak, do: @known_promotion_streak

  @doc """
  Calculates the due timestamp for an interval in days.

  Sub-day intervals are rounded to the nearest second.
  """
  @spec due_at(DateTime.t(), number()) :: DateTime.t()
  def due_at(%DateTime{} = now, interval_days) when is_number(interval_days) do
    DateTime.add(now, round(interval_days * @seconds_per_day), :second)
  end

  @doc """
  Applies a review rating to the current SRS state.

  `state` may be a `LanguageApp.Vocabulary.UserWordProgress` struct or any map
  containing `interval_days`, `ease_factor`, `reps`, and `lapses` (missing
  fields fall back to `new_state/0`).

  Options:

    * `:now` - the review timestamp (defaults to `DateTime.utc_now/0`); pass a
      fixed `DateTime` for deterministic tests.

  Returns a map with the updated scheduling fields plus `status` and
  `last_reviewed_at`. Raises `ArgumentError` for an unknown rating.
  """
  @spec review(map(), rating() | String.t(), keyword()) :: result()
  def review(state, rating, opts \\ []) when is_map(state) do
    now = Keyword.get(opts, :now, DateTime.utc_now())

    interval = state_number(state, :interval_days, 0.0)
    ease = state_number(state, :ease_factor, @default_ease)
    reps = state_integer(state, :reps, 0)
    lapses = state_integer(state, :lapses, 0)
    known_streak = state_integer(state, :known_streak, 0)
    current_status = Map.get(state, :status)
    normalized_rating = normalize_rating!(rating)

    {interval, ease, reps, lapses, known_streak, status} =
      schedule(normalized_rating, interval, ease, reps, lapses, known_streak)

    status =
      if current_status == "known" and normalized_rating != :again do
        "known"
      else
        status
      end

    %{
      interval_days: interval,
      ease_factor: ease,
      reps: reps,
      lapses: lapses,
      known_streak: known_streak,
      due_at: due_at(now, interval),
      last_reviewed_at: now,
      status: status
    }
  end

  @doc "Normalizes a rating atom or string to one of `:again`, `:hard`, `:good`, `:easy`."
  @spec normalize_rating!(rating() | String.t()) :: rating()
  def normalize_rating!(rating) when rating in @ratings, do: rating

  def normalize_rating!(rating) when is_binary(rating) do
    rating = rating |> String.trim() |> String.downcase()

    case rating do
      "again" -> :again
      "hard" -> :hard
      "good" -> :good
      "easy" -> :easy
      _ -> raise ArgumentError, "invalid SRS rating: #{inspect(rating)}"
    end
  end

  def normalize_rating!(rating) do
    raise ArgumentError, "invalid SRS rating: #{inspect(rating)}"
  end

  defp schedule(:again, _interval, ease, _reps, lapses, _known_streak) do
    {@again_interval_days, clamp_ease(ease - 0.2), 0, lapses + 1, 0, "needs_practice"}
  end

  defp schedule(:hard, interval, ease, reps, lapses, _known_streak) do
    next_interval =
      if reps == 0 or interval <= 0.0 do
        0.5
      else
        max(interval * 1.2, 1.0)
      end

    {round_interval(next_interval), clamp_ease(ease - 0.15), reps + 1, lapses, 0, "learning"}
  end

  defp schedule(:good, interval, ease, reps, lapses, known_streak) do
    next_interval =
      if reps == 0 or interval <= 0.0 do
        1.0
      else
        max(interval * ease, 1.0)
      end

    promote_success(
      round_interval(next_interval),
      clamp_ease(ease),
      reps + 1,
      lapses,
      known_streak
    )
  end

  defp schedule(:easy, interval, ease, reps, lapses, known_streak) do
    next_interval =
      if reps == 0 or interval <= 0.0 do
        4.0
      else
        max(interval * ease * 1.3, 4.0)
      end

    promote_success(
      round_interval(next_interval),
      clamp_ease(ease + 0.15),
      reps + 1,
      lapses,
      known_streak
    )
  end

  defp promote_success(interval, ease, reps, lapses, known_streak) do
    next_streak = known_streak + 1
    status = if next_streak >= @known_promotion_streak, do: "known", else: "learning"
    {interval, ease, reps, lapses, next_streak, status}
  end

  defp clamp_ease(ease) do
    ease
    |> min(@max_ease)
    |> max(@min_ease)
    |> round_ease()
  end

  defp round_ease(ease), do: Float.round(ease * 1.0, 2)
  defp round_interval(interval), do: Float.round(interval * 1.0, 4)

  defp state_number(state, key, default) do
    case Map.get(state, key) do
      value when is_number(value) -> value * 1.0
      _ -> default
    end
  end

  defp state_integer(state, key, default) do
    case Map.get(state, key) do
      value when is_integer(value) -> value
      _ -> default
    end
  end
end
