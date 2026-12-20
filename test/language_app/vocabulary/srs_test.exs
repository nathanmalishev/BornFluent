defmodule LanguageApp.Vocabulary.SRSTest do
  use ExUnit.Case, async: true

  alias LanguageApp.Vocabulary.SRS

  @now ~U[2026-01-15 12:00:00Z]

  describe "new_state/0" do
    test "returns default SM-2-like state" do
      state = SRS.new_state()
      assert state.interval_days == 0.0
      assert state.ease_factor == 2.5
      assert state.reps == 0
      assert state.lapses == 0
      assert state.known_streak == 0
    end

    test "exposes the known promotion streak threshold" do
      assert SRS.known_promotion_streak() == 3
    end
  end

  describe "review/3 for a new word" do
    test "good graduates to a 1 day interval" do
      result = SRS.review(SRS.new_state(), :good, now: @now)

      assert result.interval_days == 1.0
      assert result.ease_factor == 2.5
      assert result.reps == 1
      assert result.lapses == 0
      assert result.status == "learning"
      assert result.last_reviewed_at == @now
      assert result.due_at == ~U[2026-01-16 12:00:00Z]
    end

    test "hard gives a 0.5 day interval and lowers ease" do
      result = SRS.review(SRS.new_state(), :hard, now: @now)

      assert result.interval_days == 0.5
      assert result.ease_factor == 2.35
      assert result.reps == 1
      assert result.lapses == 0
      assert result.status == "learning"
      assert result.due_at == ~U[2026-01-16 00:00:00Z]
    end

    test "easy gives a 4 day interval and raises ease" do
      result = SRS.review(SRS.new_state(), :easy, now: @now)

      assert result.interval_days == 4.0
      assert result.ease_factor == 2.65
      assert result.reps == 1
      assert result.status == "learning"
      assert result.due_at == ~U[2026-01-19 12:00:00Z]
    end

    test "again schedules a 10 minute learning step and counts a lapse" do
      result = SRS.review(SRS.new_state(), :again, now: @now)

      assert_in_delta result.interval_days, 600 / 86_400, 0.0001
      assert result.ease_factor == 2.3
      assert result.reps == 0
      assert result.lapses == 1
      assert result.status == "needs_practice"
      assert result.due_at == ~U[2026-01-15 12:10:00Z]
    end
  end

  describe "known promotion" do
    test "three consecutive good/easy reviews promote a word to known" do
      first = SRS.review(SRS.new_state(), :good, now: @now)
      assert first.status == "learning"
      assert first.known_streak == 1

      second = SRS.review(first, :easy, now: first.due_at)
      assert second.status == "learning"
      assert second.known_streak == 2

      third = SRS.review(second, :good, now: second.due_at)
      assert third.status == "known"
      assert third.known_streak == 3
    end

    test "hard and again reset the known streak" do
      first = SRS.review(SRS.new_state(), :good, now: @now)
      second = SRS.review(first, :easy, now: first.due_at)
      assert second.known_streak == 2

      hard = SRS.review(second, :hard, now: second.due_at)
      assert hard.status == "learning"
      assert hard.known_streak == 0

      good = SRS.review(hard, :good, now: hard.due_at)
      assert good.known_streak == 1
      assert good.status == "learning"

      again = SRS.review(good, :again, now: good.due_at)
      assert again.status == "needs_practice"
      assert again.known_streak == 0
    end

    test "known words stay known on non-again ratings" do
      known = SRS.review(%{SRS.new_state() | known_streak: 2}, :good, now: @now)
      assert known.status == "known"

      hard = SRS.review(Map.put(known, :status, "known"), :hard, now: known.due_at)
      assert hard.status == "known"

      again = SRS.review(Map.put(known, :status, "known"), :again, now: known.due_at)
      assert again.status == "needs_practice"
    end
  end

  describe "review/3 progression" do
    test "good multiplies by ease factor and keeps ease" do
      state = %{interval_days: 1.0, ease_factor: 2.5, reps: 1, lapses: 0}
      result = SRS.review(state, :good, now: @now)

      assert result.interval_days == 2.5
      assert result.ease_factor == 2.5
      assert result.reps == 2
      assert result.due_at == ~U[2026-01-18 00:00:00Z]
    end

    test "hard multiplies by 1.2 with a 1 day minimum" do
      state = %{interval_days: 2.5, ease_factor: 2.5, reps: 2, lapses: 0}
      result = SRS.review(state, :hard, now: @now)

      assert result.interval_days == 3.0
      assert result.ease_factor == 2.35
      assert result.reps == 3

      tiny =
        SRS.review(%{interval_days: 0.5, ease_factor: 2.5, reps: 1, lapses: 0}, :hard, now: @now)

      assert tiny.interval_days == 1.0
    end

    test "easy multiplies by ease * 1.3 with a 4 day minimum" do
      state = %{interval_days: 10.0, ease_factor: 2.5, reps: 3, lapses: 0}
      result = SRS.review(state, :easy, now: @now)

      assert result.interval_days == 32.5
      assert result.ease_factor == 2.65
      assert result.reps == 4

      small =
        SRS.review(%{interval_days: 1.0, ease_factor: 2.5, reps: 1, lapses: 0}, :easy, now: @now)

      assert small.interval_days == 4.0
    end

    test "again after a long interval resets reps and increases lapses" do
      state = %{interval_days: 30.0, ease_factor: 2.65, reps: 5, lapses: 1}
      result = SRS.review(state, :again, now: @now)

      assert_in_delta result.interval_days, 600 / 86_400, 0.0001
      assert result.reps == 0
      assert result.lapses == 2
      assert result.ease_factor == 2.45
      assert result.due_at == ~U[2026-01-15 12:10:00Z]
    end

    test "ease factor is clamped between 1.3 and 3.0" do
      low = %{interval_days: 1.0, ease_factor: 1.3, reps: 1, lapses: 0}
      assert SRS.review(low, :again, now: @now).ease_factor == 1.3
      assert SRS.review(low, :hard, now: @now).ease_factor == 1.3

      high = %{interval_days: 1.0, ease_factor: 3.0, reps: 1, lapses: 0}
      assert SRS.review(high, :easy, now: @now).ease_factor == 3.0
    end

    test "accepts string ratings" do
      assert SRS.review(SRS.new_state(), "good", now: @now).interval_days == 1.0
      assert SRS.review(SRS.new_state(), "Easy", now: @now).interval_days == 4.0
    end

    test "raises on unknown ratings" do
      assert_raise ArgumentError, ~r/invalid SRS rating/, fn ->
        SRS.review(SRS.new_state(), :impossible, now: @now)
      end
    end

    test "accepts a struct/map with missing fields by falling back to defaults" do
      result = SRS.review(%{}, :good, now: @now)
      assert result.interval_days == 1.0
      assert result.ease_factor == 2.5
    end

    test "due_at/2 handles sub-day intervals deterministically" do
      assert SRS.due_at(@now, 600 / 86_400) == ~U[2026-01-15 12:10:00Z]
      assert SRS.due_at(@now, 1.0) == ~U[2026-01-16 12:00:00Z]
      assert SRS.due_at(@now, 2.5) == ~U[2026-01-18 00:00:00Z]
    end
  end
end
