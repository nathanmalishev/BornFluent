defmodule LanguageApp.VocabularyTest do
  use LanguageApp.DataCase

  alias LanguageApp.Content.Workers.LookupWordDefinitionsWorker
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{DictionaryEntry, Tag, UserWordProgress, WordTag}

  describe "dictionary entries" do
    test "creates an entry and round-trips JSON definitions" do
      assert {:ok, %DictionaryEntry{} = entry} =
               Vocabulary.create_dictionary_entry(%{
                 simplified: "你好",
                 traditional: "你好",
                 pinyin: "nǐ hǎo",
                 definitions: ["hello", "hi"],
                 hsk_level: 1,
                 pos: "interj",
                 frequency_rank: 12
               })

      assert entry.definitions == ["hello", "hi"]
      assert entry.hsk_level == 1
      assert entry.pos == "interj"
      assert entry.frequency_rank == 12

      reloaded = Vocabulary.get_dictionary_entry!(entry.id)
      assert reloaded.definitions == ["hello", "hi"]
    end

    test "definitions accept maps and default to an empty list" do
      {:ok, entry} =
        Vocabulary.create_dictionary_entry(%{
          simplified: "打",
          pinyin: "dǎ",
          definitions: [%{"pos" => "v", "en" => ["to hit", "to play"]}]
        })

      assert Vocabulary.get_dictionary_entry!(entry.id).definitions == [
               %{"pos" => "v", "en" => ["to hit", "to play"]}
             ]

      {:ok, empty} = Vocabulary.create_dictionary_entry(%{simplified: "空", pinyin: "kōng"})
      assert Vocabulary.get_dictionary_entry!(empty.id).definitions == []
    end

    test "rejects invalid definitions JSON values" do
      assert {:error, changeset} =
               Vocabulary.create_dictionary_entry(%{simplified: "错", definitions: 123})

      assert Map.has_key?(errors_on(changeset), :definitions)
    end

    test "requires simplified and validates HSK level 1..9 when present" do
      assert {:error, changeset} = Vocabulary.create_dictionary_entry(%{pinyin: "x"})
      assert "can't be blank" in errors_on(changeset).simplified

      for bad <- [0, 10] do
        assert {:error, changeset} =
                 Vocabulary.create_dictionary_entry(%{simplified: "词", hsk_level: bad})

        assert Map.has_key?(errors_on(changeset), :hsk_level)
      end

      # HSK level is optional (names/unknown words may not be graded)
      assert {:ok, entry} = Vocabulary.create_dictionary_entry(%{simplified: "张三"})
      assert entry.hsk_level == nil
      assert entry.pinyin == ""
    end

    test "defaults nil pinyin to an empty string" do
      assert {:ok, entry} =
               Vocabulary.create_dictionary_entry(%{simplified: "嗯", pinyin: nil})

      assert entry.pinyin == ""
    end

    test "validates frequency_rank" do
      assert {:error, changeset} =
               Vocabulary.create_dictionary_entry(%{simplified: "词", frequency_rank: 0})

      assert Map.has_key?(errors_on(changeset), :frequency_rank)
    end

    test "enforces unique (simplified, pinyin) while allowing polyphonic entries" do
      {:ok, _} = Vocabulary.create_dictionary_entry(%{simplified: "行", pinyin: "xíng"})
      {:ok, second} = Vocabulary.create_dictionary_entry(%{simplified: "行", pinyin: "háng"})

      assert {:error, changeset} =
               Vocabulary.create_dictionary_entry(%{simplified: "行", pinyin: "xíng"})

      assert "has already been taken" in errors_on(changeset).simplified

      assert Vocabulary.get_dictionary_entry_by_simplified("行", "háng").id == second.id
      assert Vocabulary.get_dictionary_entry_by_simplified("行", "xíng").pinyin == "xíng"
      assert Vocabulary.get_dictionary_entry_by_simplified("行") != nil
      assert Vocabulary.get_dictionary_entry_by_simplified("无") == nil
    end

    test "get_dictionary_entry/1 returns nil for missing ids" do
      assert Vocabulary.get_dictionary_entry(-1) == nil
      assert Vocabulary.get_dictionary_entry(nil) == nil
      assert_raise Ecto.NoResultsError, fn -> Vocabulary.get_dictionary_entry!(-1) end
    end

    test "get_or_create_dictionary_entry/1 returns the existing row or creates it" do
      assert {:ok, created} =
               Vocabulary.get_or_create_dictionary_entry(%{
                 "simplified" => "学习",
                 "pinyin" => "xué xí",
                 "definitions" => ["to study"],
                 "hsk_level" => 2
               })

      assert {:ok, again} =
               Vocabulary.get_or_create_dictionary_entry(%{
                 simplified: "学习",
                 pinyin: "xué xí",
                 definitions: ["different"],
                 hsk_level: 9
               })

      assert again.id == created.id
      assert again.definitions == ["to study"]
      assert Repo.aggregate(DictionaryEntry, :count, :id) == 1
    end

    test "get_or_create_dictionary_entry/1 returns validation errors" do
      assert {:error, changeset} =
               Vocabulary.get_or_create_dictionary_entry(%{pinyin: "no-simplified"})

      assert Map.has_key?(errors_on(changeset), :simplified)
    end

    test "update_dictionary_entry/2 updates fields" do
      entry = dictionary_entry_fixture()

      assert {:ok, updated} =
               Vocabulary.update_dictionary_entry(entry, %{
                 definitions: ["updated"],
                 hsk_level: 3
               })

      assert updated.definitions == ["updated"]
      assert updated.hsk_level == 3
    end

    test "changing language_code invalidates content ID mappings" do
      entry = dictionary_entry_fixture()
      LanguageApp.MobileAPI.ContentIds.reset()

      mobile_id = LanguageApp.MobileAPI.ContentIds.db_entry_to_mobile_dict_id(entry)
      assert LanguageApp.MobileAPI.ContentIds.build_count() == 1

      assert {:ok, updated} =
               Vocabulary.update_dictionary_entry(entry, %{language_code: "ru"})

      assert updated.language_code == "ru"
      assert LanguageApp.MobileAPI.ContentIds.build_count() == 0
      assert :error = LanguageApp.MobileAPI.ContentIds.mobile_dict_to_db_entry(mobile_id)
    end
  end

  describe "list_dictionary_entries/1 and search_dictionary_entries/2" do
    setup do
      one =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          traditional: "蘋果",
          pinyin: "píng guǒ",
          definitions: ["apple"],
          hsk_level: 1,
          frequency_rank: 100
        })

      two =
        dictionary_entry_fixture(%{
          simplified: "香蕉",
          traditional: "香蕉",
          pinyin: "xiāng jiāo",
          definitions: ["banana"],
          hsk_level: 2,
          frequency_rank: 50
        })

      three =
        dictionary_entry_fixture(%{
          simplified: "学习",
          traditional: "學習",
          pinyin: "xué xí",
          definitions: ["to study"],
          hsk_level: 2
        })

      %{one: one, two: two, three: three}
    end

    test "lists ordered by frequency rank nulls last then simplified", %{
      one: one,
      two: two,
      three: three
    } do
      entries = Vocabulary.list_dictionary_entries()
      ids = Enum.map(entries, & &1.id)
      assert two.id in ids
      assert one.id in ids
      assert three.id in ids
      # frequency 50 (two) before 100 (one), then null frequency (three)
      assert Enum.find_index(ids, &(&1 == two.id)) < Enum.find_index(ids, &(&1 == one.id))
      assert Enum.find_index(ids, &(&1 == one.id)) < Enum.find_index(ids, &(&1 == three.id))
    end

    test "filters by hsk_level and applies limit/offset", %{one: one, two: two, three: three} do
      level_two = Vocabulary.list_dictionary_entries(hsk_level: 2)
      assert Enum.map(level_two, & &1.id) |> Enum.sort() == Enum.sort([two.id, three.id])

      assert Enum.map(Vocabulary.list_dictionary_entries(limit: 1), & &1.id) == [two.id]

      offset = Vocabulary.list_dictionary_entries(limit: 1, offset: 1)
      assert Enum.map(offset, & &1.id) == [one.id]

      assert length(Vocabulary.list_dictionary_entries(limit: nil)) == 3
    end

    test "searches by simplified, traditional, pinyin, and English definitions", %{
      one: one,
      two: two,
      three: three
    } do
      assert Enum.map(Vocabulary.search_dictionary_entries("苹果"), & &1.id) == [one.id]
      assert Enum.map(Vocabulary.search_dictionary_entries("蘋果"), & &1.id) == [one.id]
      assert Enum.map(Vocabulary.search_dictionary_entries("píng"), & &1.id) == [one.id]
      assert Enum.map(Vocabulary.search_dictionary_entries("study"), & &1.id) == [three.id]
      assert Enum.map(Vocabulary.search_dictionary_entries("banana"), & &1.id) == [two.id]
      # SQLite LIKE is case-insensitive for ASCII
      assert Enum.map(Vocabulary.search_dictionary_entries("STUDY"), & &1.id) == [three.id]
    end

    test "blank query falls back to listing and hsk_level filter applies to search", %{
      three: three
    } do
      assert length(Vocabulary.search_dictionary_entries("")) == 3
      assert length(Vocabulary.search_dictionary_entries(nil)) == 3

      results = Vocabulary.search_dictionary_entries("study", hsk_level: 2)
      assert Enum.map(results, & &1.id) == [three.id]
      assert Vocabulary.search_dictionary_entries("study", hsk_level: 1) == []
    end

    test "escapes LIKE wildcards in search queries" do
      assert Vocabulary.search_dictionary_entries("%") == []
      assert Vocabulary.search_dictionary_entries("_") == []
    end
  end

  describe "mark_word/3 and user progress" do
    setup do
      %{user: user_fixture(), entry: dictionary_entry_fixture()}
    end

    test "enqueues a definition lookup when marking a word with no definition", %{user: user} do
      entry =
        dictionary_entry_fixture(%{
          simplified: "缺释义词",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      assert {:ok, _progress} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [entry.id]

      defined = dictionary_entry_fixture(%{simplified: "有释义词", definitions: ["word"]})
      assert {:ok, _progress} = Vocabulary.mark_word(user.id, defined.id, "learning")
      assert length(all_enqueued(worker: LookupWordDefinitionsWorker)) == 1
    end

    test "creates a learning row with due_at set", %{user: user, entry: entry} do
      assert {:ok, %UserWordProgress{} = progress} =
               Vocabulary.mark_word(user.id, entry.id, "learning")

      assert progress.user_id == user.id
      assert progress.dictionary_entry_id == entry.id
      assert progress.status == "learning"
      assert %DateTime{} = progress.due_at
      assert progress.reps == 0
      assert progress.lapses == 0
      assert progress.ease_factor == 2.5
      assert progress.interval_days == 0.0
    end

    test "needs_practice sets due_at, and marking again updates the same row", %{
      user: user,
      entry: entry
    } do
      {:ok, progress} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      assert %DateTime{} = progress.due_at

      assert {:ok, updated} = Vocabulary.mark_word(user.id, entry.id, :known)
      assert updated.id == progress.id
      assert updated.status == "known"
      # due_at is preserved on an existing row when marked known
      assert updated.due_at == progress.due_at

      assert Repo.aggregate(UserWordProgress, :count, :id) == 1
    end

    test "marking new clears due_at", %{user: user, entry: entry} do
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert {:ok, progress} = Vocabulary.mark_word(user.id, entry.id, "new")
      assert progress.status == "new"
      assert progress.due_at == nil
    end

    test "marking needs_practice or learning resets a future due_at to now", %{
      user: user,
      entry: entry
    } do
      now = DateTime.utc_now()
      {:ok, reviewed} = Vocabulary.review_word(user.id, entry.id, :good, now: now)
      assert DateTime.compare(reviewed.due_at, now) == :gt

      {:ok, marked} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      assert marked.status == "needs_practice"
      assert DateTime.compare(marked.due_at, DateTime.utc_now()) != :gt
      assert DateTime.compare(marked.due_at, reviewed.due_at) == :lt
      assert Enum.any?(Vocabulary.due_words(user.id), &(&1.dictionary_entry_id == entry.id))
      assert Vocabulary.count_due_words(user.id) == 1
    end

    test "marking learning on a known word with a future due_at makes it due now", %{
      user: user,
      entry: entry
    } do
      past = DateTime.add(DateTime.utc_now(), -3600, :second)

      insert_progress(user, entry,
        status: "known",
        due_at: DateTime.add(DateTime.utc_now(), 86_400, :second)
      )

      assert {:ok, marked} = Vocabulary.mark_word(user.id, entry.id, "learning")
      assert marked.status == "learning"
      assert DateTime.compare(marked.due_at, DateTime.utc_now()) != :gt
      assert DateTime.compare(marked.due_at, past) == :gt
      assert Enum.any?(Vocabulary.due_words(user.id), &(&1.dictionary_entry_id == entry.id))
    end

    test "marking needs_practice preserves an already-past due_at", %{user: user, entry: entry} do
      past = ~U[2020-01-01 00:00:00Z]
      insert_progress(user, entry, status: "learning", due_at: past)

      assert {:ok, marked} = Vocabulary.mark_word(user.id, entry.id, "needs_practice")
      assert marked.status == "needs_practice"
      assert marked.due_at == past
    end

    test "manual status changes reset the known streak", %{user: user, entry: entry} do
      now = ~U[2026-03-01 08:00:00Z]
      {:ok, first} = Vocabulary.review_word(user.id, entry.id, :good, now: now)
      {:ok, second} = Vocabulary.review_word(user.id, entry.id, :good, now: first.due_at)
      assert second.known_streak == 2

      {:ok, marked} = Vocabulary.mark_word(user.id, entry.id, "learning")

      assert marked.status == "learning"
      assert marked.known_streak == 0
    end

    test "marking known leaves a future due_at and status semantics intact", %{
      user: user,
      entry: entry
    } do
      now = DateTime.utc_now()
      {:ok, reviewed} = Vocabulary.review_word(user.id, entry.id, :good, now: now)

      assert {:ok, marked} = Vocabulary.mark_word(user.id, entry.id, "known")
      assert marked.status == "known"
      assert marked.due_at == reviewed.due_at
      assert Vocabulary.due_words(user.id) == []
      assert Vocabulary.count_due_words(user.id) == 0
    end

    test "stores and preserves a reference sentence", %{user: user, entry: entry} do
      story = story_fixture(%{status: "published"})
      chapter = chapter_fixture(story)
      sentence_one = sentence_fixture(chapter, %{zh_text: "我吃苹果。"})
      sentence_two = sentence_fixture(chapter, %{zh_text: "苹果很好吃。"})

      assert {:ok, progress} =
               Vocabulary.mark_word(user.id, entry.id, "learning",
                 reference_sentence_id: sentence_one.id
               )

      assert progress.reference_sentence_id == sentence_one.id

      # Marking from a screen without a sentence (e.g. vocabulary list) keeps it.
      assert {:ok, updated} = Vocabulary.mark_word(user.id, entry.id, "known")
      assert updated.reference_sentence_id == sentence_one.id

      # Marking from a new sentence updates the reference.
      assert {:ok, moved} =
               Vocabulary.mark_word(user.id, entry.id, "needs_practice",
                 sentence_id: sentence_two.id
               )

      assert moved.reference_sentence_id == sentence_two.id

      assert {:error, changeset} =
               Vocabulary.mark_word(user.id, entry.id, "learning", reference_sentence_id: 999_999)

      assert "does not exist" in errors_on(changeset).reference_sentence_id
    end

    test "imported words have no reference sentence", %{user: user} do
      assert {:ok, _report} = Vocabulary.import_words(user.id, "苹果")

      entry = Vocabulary.get_dictionary_entry_by_simplified("苹果")
      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress.reference_sentence_id == nil
    end

    test "rejects invalid statuses", %{user: user, entry: entry} do
      assert {:error, changeset} = Vocabulary.mark_word(user.id, entry.id, "bogus")
      assert "is invalid" in errors_on(changeset).status
    end

    test "returns changeset errors for unknown users or entries", %{user: user, entry: entry} do
      assert {:error, changeset} = Vocabulary.mark_word(-1, entry.id, "learning")
      assert "does not exist" in errors_on(changeset).user_id

      assert {:error, changeset} = Vocabulary.mark_word(user.id, -1, "learning")
      assert "does not exist" in errors_on(changeset).dictionary_entry_id
    end

    test "get_user_progress/1 and /2 preload entries", %{user: user, entry: entry} do
      assert Vocabulary.get_user_progress(user.id) == []
      assert Vocabulary.get_user_progress(user.id, entry.id) == nil

      {:ok, progress} = Vocabulary.mark_word(user.id, entry.id, "learning")

      progress_row = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress_row.id == progress.id
      assert progress_row.dictionary_entry.id == entry.id

      assert [listed] = Vocabulary.get_user_progress(user.id)
      assert listed.id == progress.id
      assert listed.dictionary_entry.simplified == entry.simplified
    end

    test "list_saved_words/2 excludes new rows and filters by status", %{user: user} do
      learning = dictionary_entry_fixture()
      known = dictionary_entry_fixture()
      needs_practice = dictionary_entry_fixture()
      new_entry = dictionary_entry_fixture()

      {:ok, _} = Vocabulary.mark_word(user.id, learning.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, known.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, needs_practice.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, new_entry.id, "new")

      saved_ids = Vocabulary.list_saved_words(user.id) |> Enum.map(& &1.dictionary_entry_id)

      assert learning.id in saved_ids
      assert known.id in saved_ids
      assert needs_practice.id in saved_ids
      refute new_entry.id in saved_ids

      known_only = Vocabulary.list_saved_words(user.id, status: :known)
      assert Enum.map(known_only, & &1.dictionary_entry_id) == [known.id]

      learning_or_needs =
        Vocabulary.list_saved_words(user.id, status: ["learning", "needs_practice"])
        |> Enum.map(& &1.dictionary_entry_id)

      assert Enum.sort(learning_or_needs) == Enum.sort([learning.id, needs_practice.id])

      all_ids =
        Vocabulary.list_saved_words(user.id, status: :all) |> Enum.map(& &1.dictionary_entry_id)

      assert length(all_ids) == 4

      assert Enum.all?(saved_ids, fn id -> id in all_ids end)
    end

    test "list_saved_words_page/2 paginates in the database and clamps pages", %{user: user} do
      entries =
        for _ <- 1..7 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      page1 = Vocabulary.list_saved_words_page(user.id, page: 1, page_size: 3)
      assert page1.total == 7
      assert page1.total_pages == 3
      assert page1.page == 1
      assert length(page1.words) == 3

      assert Enum.map(page1.words, & &1.dictionary_entry_id) ==
               entries |> Enum.reverse() |> Enum.take(3) |> Enum.map(& &1.id)

      page3 = Vocabulary.list_saved_words_page(user.id, page: 3, page_size: 3)
      assert page3.page == 3
      assert length(page3.words) == 1

      clamped = Vocabulary.list_saved_words_page(user.id, page: 99, page_size: 3)
      assert clamped.page == 3
      assert length(clamped.words) == 1

      above_max = Vocabulary.list_saved_words_page(user.id, page: 1, page_size: 500)
      assert above_max.page_size == 100

      empty_user = user_fixture()
      empty = Vocabulary.list_saved_words_page(empty_user.id)
      assert empty.total == 0
      assert empty.total_pages == 0
      assert empty.page == 1
      assert empty.words == []
    end

    test "list_saved_words_page/2 filters by status, search, and tags", %{user: user} do
      apple =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"]
        })

      book = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū", definitions: ["book"]})
      {:ok, _} = Vocabulary.mark_word(user.id, apple.id, "needs_practice")
      {:ok, _} = Vocabulary.mark_word(user.id, book.id, "known")
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.add_word_tag(user.id, apple.id, tag.id)

      known = Vocabulary.list_saved_words_page(user.id, status: "known")
      assert Enum.map(known.words, & &1.dictionary_entry_id) == [book.id]

      by_search = Vocabulary.list_saved_words_page(user.id, query: "APPLE")
      assert Enum.map(by_search.words, & &1.dictionary_entry_id) == [apple.id]

      by_tag = Vocabulary.list_saved_words_page(user.id, tags: [tag.id])
      assert Enum.map(by_tag.words, & &1.dictionary_entry_id) == [apple.id]

      untagged = Vocabulary.list_saved_words_page(user.id, tags: :untagged)
      assert Enum.map(untagged.words, & &1.dictionary_entry_id) == [book.id]
    end

    test "list_saved_words_page/2 search is Unicode case-insensitive", %{user: user} do
      russian =
        dictionary_entry_fixture(%{
          simplified: "москва",
          pinyin: "moskva",
          definitions: [%{"pos" => "n", "en" => "Moscow city"}],
          language_code: "ru"
        })

      russian_second =
        dictionary_entry_fixture(%{
          simplified: "москва-река",
          pinyin: "moskva-reka",
          definitions: ["Moscow river"],
          language_code: "ru"
        })

      spanish =
        dictionary_entry_fixture(%{
          simplified: "españa",
          pinyin: "espana",
          definitions: ["Spain"],
          language_code: "es"
        })

      for entry <- [russian, russian_second, spanish] do
        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      end

      for query <- ["Москва", "москва"] do
        result = Vocabulary.list_saved_words_page(user.id, query: query)
        ids = Enum.map(result.words, & &1.dictionary_entry_id)
        assert russian.id in ids
        refute spanish.id in ids
      end

      for query <- ["España", "españa"] do
        result = Vocabulary.list_saved_words_page(user.id, query: query)
        assert Enum.map(result.words, & &1.dictionary_entry_id) == [spanish.id]
      end

      # Structured map definitions are formatted like the card display.
      by_definition = Vocabulary.list_saved_words_page(user.id, query: "MOSCOW CITY")
      assert Enum.map(by_definition.words, & &1.dictionary_entry_id) == [russian.id]

      # Pagination totals are computed after Unicode filtering.
      first_page = Vocabulary.list_saved_words_page(user.id, query: "Москва", page_size: 1)
      assert first_page.total == 2
      assert first_page.total_pages == 2
      assert first_page.page == 1
      assert length(first_page.words) == 1

      second_page =
        Vocabulary.list_saved_words_page(user.id, query: "Москва", page: 2, page_size: 1)

      assert second_page.page == 2
      assert second_page.total == 2
      assert length(second_page.words) == 1

      clamped =
        Vocabulary.list_saved_words_page(user.id, query: "Москва", page: 99, page_size: 1)

      assert clamped.page == 2
      assert length(clamped.words) == 1
    end

    test "saved_word_page_for_entry/3 returns the page under active filters", %{user: user} do
      entries =
        for _ <- 1..5 do
          entry = dictionary_entry_fixture()
          {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
          entry
        end

      [oldest, second_oldest, _middle, _second_newest, newest] = entries

      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id, page_size: 2) == 1
      assert Vocabulary.saved_word_page_for_entry(user.id, oldest.id, page_size: 2) == 3

      assert Vocabulary.saved_word_page_for_entry(user.id, second_oldest.id, page_size: 2) ==
               2

      # Missing entry or another user's entry returns nil.
      assert Vocabulary.saved_word_page_for_entry(user.id, 999_999, page_size: 2) == nil
      other_user = user_fixture()
      assert Vocabulary.saved_word_page_for_entry(other_user.id, newest.id) == nil

      # Status filter excludes the word.
      {:ok, _} = Vocabulary.mark_word(user.id, newest.id, "known")

      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id,
               status: "learning",
               page_size: 2
             ) == nil

      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id,
               status: "known",
               page_size: 2
             ) == 1

      # Tag filter excludes untagged words and includes tagged ones.
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")
      {:ok, _} = Vocabulary.add_word_tag(user.id, newest.id, tag.id)

      assert Vocabulary.saved_word_page_for_entry(user.id, oldest.id,
               tags: [tag.id],
               page_size: 2
             ) == nil

      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id,
               tags: [tag.id],
               page_size: 2
             ) == 1

      # Search uses the same Unicode-aware filtering as list_saved_words_page/2.
      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id,
               query: "nope",
               page_size: 2
             ) == nil

      assert Vocabulary.saved_word_page_for_entry(user.id, newest.id,
               query: String.upcase(newest.simplified),
               page_size: 2
             ) == 1
    end

    test "saved_word_stats/2 aggregates totals, tag counts, and untagged counts", %{user: user} do
      a = dictionary_entry_fixture()
      b = dictionary_entry_fixture()
      c = dictionary_entry_fixture()
      {:ok, _} = Vocabulary.mark_word(user.id, a.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, b.id, "known")
      {:ok, _} = Vocabulary.mark_word(user.id, c.id, "needs_practice")
      {:ok, tag} = Vocabulary.create_tag(user.id, "T")
      {:ok, _} = Vocabulary.add_word_tag(user.id, a.id, tag.id)

      stats = Vocabulary.saved_word_stats(user.id)

      assert stats.counts == %{all: 3, learning: 1, known: 1, needs_practice: 1}
      assert stats.tag_counts == %{tag.id => 1}
      assert stats.untagged_count == 2
    end
  end

  describe "due_words/2 and count_due_words/2" do
    setup do
      user = user_fixture()
      now = ~U[2026-02-01 12:00:00Z]
      %{user: user, now: now}
    end

    test "returns learning/needs_practice words due at or before now ordered by due_at", %{
      user: user,
      now: now
    } do
      due_early = dictionary_entry_fixture()
      due_late = dictionary_entry_fixture()
      future = dictionary_entry_fixture()
      known = dictionary_entry_fixture()

      insert_progress(user, due_early,
        status: "learning",
        due_at: DateTime.add(now, -3600, :second)
      )

      insert_progress(user, due_late, status: "needs_practice", due_at: now)
      insert_progress(user, future, status: "learning", due_at: DateTime.add(now, 3600, :second))
      insert_progress(user, known, status: "known", due_at: DateTime.add(now, -3600, :second))

      due = Vocabulary.due_words(user.id, now: now)
      assert Enum.map(due, & &1.dictionary_entry_id) == [due_early.id, due_late.id]
      assert Enum.all?(due, &(&1.dictionary_entry != nil))

      assert Enum.map(Vocabulary.due_words(user.id, now: now, limit: 1), & &1.dictionary_entry_id) ==
               [
                 due_early.id
               ]

      assert Vocabulary.count_due_words(user.id, now: now) == 2
      assert Vocabulary.count_due_words(user.id, now: DateTime.add(now, -7200, :second)) == 0
    end

    test "excludes rows with nil due_at and duplicate word progress is impossible", %{
      user: user,
      now: now
    } do
      entry = dictionary_entry_fixture()
      insert_progress(user, entry, status: "learning", due_at: nil)

      assert Vocabulary.due_words(user.id, now: now) == []

      duplicate =
        %UserWordProgress{user_id: user.id, dictionary_entry_id: entry.id}
        |> UserWordProgress.changeset(%{})
        |> Repo.insert()

      assert {:error, changeset} = duplicate
      assert "has already been taken" in errors_on(changeset).dictionary_entry_id
    end

    test "filters due words and counts by tags (any, all, untagged, or all)", %{
      user: user,
      now: now
    } do
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, foreign} = Vocabulary.create_tag(other.id, "Foreign")

      both_word = dictionary_entry_fixture()
      food_word = dictionary_entry_fixture()
      travel_word = dictionary_entry_fixture()
      untagged_word = dictionary_entry_fixture()
      future_food = dictionary_entry_fixture()

      insert_progress(user, both_word,
        status: "learning",
        due_at: DateTime.add(now, -2400, :second),
        tag_ids: [food.id, travel.id]
      )

      insert_progress(user, food_word,
        status: "learning",
        due_at: DateTime.add(now, -1800, :second),
        tag_ids: [food.id]
      )

      insert_progress(user, travel_word,
        status: "needs_practice",
        due_at: DateTime.add(now, -3600, :second),
        tag_ids: [travel.id]
      )

      insert_progress(user, untagged_word,
        status: "learning",
        due_at: DateTime.add(now, -600, :second)
      )

      insert_progress(user, future_food,
        status: "learning",
        due_at: DateTime.add(now, 3600, :second),
        tag_ids: [food.id]
      )

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, tags: [food.id]),
               & &1.dictionary_entry_id
             ) == [both_word.id, food_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, tags: [travel.id]),
               & &1.dictionary_entry_id
             ) == [travel_word.id, both_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, tags: :untagged),
               & &1.dictionary_entry_id
             ) == [untagged_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, tags: []),
               & &1.dictionary_entry_id
             ) == [travel_word.id, both_word.id, food_word.id, untagged_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id,
                 now: now,
                 tags: [food.id, travel.id],
                 tag_match: :all
               ),
               & &1.dictionary_entry_id
             ) == [both_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id,
                 now: now,
                 tags: [food.id, travel.id],
                 tag_match: :any
               ),
               & &1.dictionary_entry_id
             ) == [travel_word.id, both_word.id, food_word.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, limit: 1, tags: [food.id]),
               & &1.dictionary_entry_id
             ) == [both_word.id]

      assert Vocabulary.due_words(user.id, now: now, tags: [to_string(travel.id)]) !=
               []

      assert Vocabulary.due_words(user.id, now: now, tags: [foreign.id]) == []
      assert Vocabulary.due_words(user.id, now: now, tags: [999_999]) == []
      assert Vocabulary.due_words(user.id, now: now, tags: ["bogus"]) == []

      assert Vocabulary.count_due_words(user.id, now: now, tags: [food.id]) == 2
      assert Vocabulary.count_due_words(user.id, now: now, tags: [travel.id]) == 2
      assert Vocabulary.count_due_words(user.id, now: now, tags: :untagged) == 1

      assert Vocabulary.count_due_words(user.id,
               now: now,
               tags: [food.id, travel.id],
               tag_match: :all
             ) == 1

      assert Vocabulary.count_due_words(user.id, now: now) == 4

      assert Vocabulary.due_tag_counts(user.id, now: now) == %{
               all: 4,
               untagged: 1,
               tags: %{food.id => 2, travel.id => 2}
             }

      assert Vocabulary.due_tag_counts(other.id, now: now) == %{
               all: 0,
               untagged: 0,
               tags: %{}
             }
    end

    test "filters due words, counts, and breakdowns by HSK level", %{
      user: user,
      now: now
    } do
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")

      food_h1 =
        dictionary_entry_fixture(%{hsk_level: 1})

      food_h2 =
        dictionary_entry_fixture(%{hsk_level: 2})

      untagged_h1 =
        dictionary_entry_fixture(%{hsk_level: 1})

      future_h2 =
        dictionary_entry_fixture(%{hsk_level: 2})

      insert_progress(user, food_h1,
        status: "learning",
        due_at: DateTime.add(now, -1800, :second),
        tag_ids: [food.id]
      )

      insert_progress(user, food_h2,
        status: "needs_practice",
        due_at: DateTime.add(now, -1200, :second),
        tag_ids: [food.id]
      )

      insert_progress(user, untagged_h1,
        status: "learning",
        due_at: DateTime.add(now, -600, :second)
      )

      insert_progress(user, future_h2,
        status: "learning",
        due_at: DateTime.add(now, 3600, :second),
        tag_ids: [food.id]
      )

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, hsk_level: 1),
               & &1.dictionary_entry_id
             ) ==
               [food_h1.id, untagged_h1.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, hsk_level: 2),
               & &1.dictionary_entry_id
             ) ==
               [food_h2.id]

      assert Enum.map(
               Vocabulary.due_words(user.id, now: now, hsk_level: 2, tags: [food.id]),
               & &1.dictionary_entry_id
             ) == [food_h2.id]

      assert Vocabulary.count_due_words(user.id, now: now, hsk_level: 1) == 2
      assert Vocabulary.count_due_words(user.id, now: now, hsk_level: 2) == 1
      assert Vocabulary.count_due_words(user.id, now: now, hsk_level: 3) == 0

      assert Vocabulary.due_tag_counts(user.id, now: now, hsk_level: 1) == %{
               all: 2,
               untagged: 1,
               tags: %{food.id => 1}
             }

      assert Vocabulary.due_tag_counts(user.id, now: now, hsk_level: 2) == %{
               all: 1,
               untagged: 0,
               tags: %{food.id => 1}
             }

      assert Vocabulary.due_level_counts(user.id, now: now) == %{
               all: 3,
               levels: %{1 => 2, 2 => 1}
             }

      assert Vocabulary.due_level_counts(user.id, now: now, tags: [food.id]) == %{
               all: 2,
               levels: %{1 => 1, 2 => 1}
             }

      assert Vocabulary.due_level_counts(user.id, now: now, tags: :untagged) == %{
               all: 1,
               levels: %{1 => 1}
             }
    end

    test "reports untagged word presence", %{user: user} do
      refute Vocabulary.has_untagged_words?(user.id)

      entry = dictionary_entry_fixture()
      {:ok, tag} = Vocabulary.create_tag(user.id, "Food")
      insert_progress(user, entry, status: "learning", tag_ids: [tag.id])
      refute Vocabulary.has_untagged_words?(user.id)

      other_entry = dictionary_entry_fixture()
      insert_progress(user, other_entry, status: "learning")
      assert Vocabulary.has_untagged_words?(user.id)
    end
  end

  describe "review_word/4 and update_srs/3" do
    setup do
      %{user: user_fixture(), entry: dictionary_entry_fixture(), now: ~U[2026-03-01 08:00:00Z]}
    end

    test "review_word creates progress when absent and applies the SRS schedule", %{
      user: user,
      entry: entry,
      now: now
    } do
      assert {:ok, %UserWordProgress{} = progress} =
               Vocabulary.review_word(user.id, entry.id, :good, now: now)

      assert progress.status == "learning"
      assert progress.reps == 1
      assert progress.lapses == 0
      assert progress.interval_days == 1.0
      assert progress.ease_factor == 2.5
      assert progress.last_reviewed_at == now
      assert progress.due_at == ~U[2026-03-02 08:00:00Z]
      assert Repo.aggregate(UserWordProgress, :count, :id) == 1
    end

    test "update_srs/3 with again marks needs_practice and schedules 10 minutes later", %{
      user: user,
      entry: entry,
      now: now
    } do
      {:ok, progress} = Vocabulary.review_word(user.id, entry.id, :good, now: now)

      later = DateTime.add(now, 3600, :second)

      assert {:ok, updated} = Vocabulary.update_srs(progress, :again, now: later)
      assert updated.status == "needs_practice"
      assert updated.lapses == 1
      assert updated.reps == 0
      assert updated.ease_factor == 2.3
      assert updated.last_reviewed_at == later
      assert updated.due_at == DateTime.add(later, 600, :second)
    end

    test "successive good reviews grow the interval", %{user: user, entry: entry, now: now} do
      {:ok, first} = Vocabulary.review_word(user.id, entry.id, :good, now: now)
      {:ok, second} = Vocabulary.review_word(user.id, entry.id, "good", now: first.due_at)

      assert second.reps == 2
      assert second.interval_days == 2.5
      assert second.due_at == DateTime.add(first.due_at, round(2.5 * 86_400), :second)
    end

    test "easy and hard ratings update ease and status", %{user: user, entry: entry, now: now} do
      {:ok, easy} = Vocabulary.review_word(user.id, entry.id, :easy, now: now)
      assert easy.interval_days == 4.0
      assert easy.ease_factor == 2.65
      assert easy.status == "learning"

      {:ok, hard} = Vocabulary.review_word(user.id, entry.id, :hard, now: easy.due_at)
      assert hard.interval_days == 4.8
      assert hard.ease_factor == 2.5
      assert hard.reps == 2
    end

    test "three consecutive good/easy reviews promote the word to known", %{
      user: user,
      entry: entry,
      now: now
    } do
      {:ok, first} = Vocabulary.review_word(user.id, entry.id, :good, now: now)
      assert first.status == "learning"
      assert first.known_streak == 1

      {:ok, second} = Vocabulary.review_word(user.id, entry.id, :easy, now: first.due_at)
      assert second.status == "learning"
      assert second.known_streak == 2

      {:ok, third} = Vocabulary.review_word(user.id, entry.id, :good, now: second.due_at)
      assert third.status == "known"
      assert third.known_streak == 3

      assert Enum.map(
               Vocabulary.list_saved_words(user.id, status: :known),
               & &1.dictionary_entry_id
             ) ==
               [entry.id]
    end

    test "hard resets the known streak without counting toward promotion", %{
      user: user,
      entry: entry,
      now: now
    } do
      {:ok, first} = Vocabulary.review_word(user.id, entry.id, :good, now: now)
      {:ok, second} = Vocabulary.review_word(user.id, entry.id, :good, now: first.due_at)
      assert second.known_streak == 2

      {:ok, hard} = Vocabulary.review_word(user.id, entry.id, :hard, now: second.due_at)
      assert hard.status == "learning"
      assert hard.known_streak == 0

      {:ok, third} = Vocabulary.review_word(user.id, entry.id, :good, now: hard.due_at)
      assert third.status == "learning"
      assert third.known_streak == 1
    end

    test "review_word returns changeset errors for unknown users/entries", %{
      user: user,
      entry: entry
    } do
      assert {:error, changeset} = Vocabulary.review_word(-1, entry.id, :good)
      assert "does not exist" in errors_on(changeset).user_id

      assert {:error, changeset} = Vocabulary.review_word(user.id, -1, :good)
      assert "does not exist" in errors_on(changeset).dictionary_entry_id
    end

    test "update_srs raises on invalid ratings", %{user: user, entry: entry} do
      {:ok, progress} = Vocabulary.mark_word(user.id, entry.id, "learning")

      assert_raise ArgumentError, ~r/invalid SRS rating/, fn ->
        Vocabulary.update_srs(progress, :bogus)
      end
    end
  end

  describe "tags" do
    test "creates and lists per-user tags with trimmed unique names" do
      user = user_fixture()
      other = user_fixture()

      assert {:ok, tag} = Vocabulary.create_tag(user.id, "  Lesson 1  ")
      assert tag.name == "Lesson 1"

      assert {:error, changeset} = Vocabulary.create_tag(user.id, "Lesson 1")
      assert "has already been taken" in errors_on(changeset).name

      assert {:ok, again} = Vocabulary.get_or_create_tag(user.id, " Lesson 1 ")
      assert again.id == tag.id

      assert {:ok, other_tag} = Vocabulary.create_tag(other.id, "Lesson 1")
      assert Vocabulary.get_tag(user.id, other_tag.id) == nil
      assert Enum.map(Vocabulary.list_tags(user.id), & &1.id) == [tag.id]
    end

    test "validates the tag name" do
      user = user_fixture()

      assert {:error, changeset} = Vocabulary.create_tag(user.id, "   ")
      assert Map.has_key?(errors_on(changeset), :name)
    end

    test "renames a tag with trimmed unique names scoped to its owner" do
      user = user_fixture()
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, travel} = Vocabulary.create_tag(user.id, "Travel")
      {:ok, other_food} = Vocabulary.create_tag(other.id, "Food")

      assert {:ok, renamed} = Vocabulary.update_tag(user.id, food.id, %{name: "  Meals  "})
      assert renamed.id == food.id
      assert renamed.name == "Meals"
      assert Vocabulary.get_tag(user.id, food.id).name == "Meals"

      # Duplicate names are rejected per user, but allowed for another user.
      assert {:error, changeset} =
               Vocabulary.update_tag(user.id, travel.id, %{name: "Meals"})

      assert "has already been taken" in errors_on(changeset).name

      assert {:ok, other_renamed} =
               Vocabulary.update_tag(other.id, other_food.id, %{name: "Meals"})

      assert other_renamed.name == "Meals"

      # Blank and overly long names are rejected.
      assert {:error, changeset} = Vocabulary.update_tag(user.id, food.id, %{name: "   "})
      assert Map.has_key?(errors_on(changeset), :name)

      long_name = String.duplicate("a", 41)

      assert {:error, changeset} =
               Vocabulary.update_tag(user.id, food.id, %{name: long_name})

      assert Map.has_key?(errors_on(changeset), :name)

      # Foreign and missing ids are treated as not found.
      assert {:error, :not_found} =
               Vocabulary.update_tag(user.id, other_food.id, %{name: "X"})

      assert {:error, :not_found} = Vocabulary.update_tag(user.id, -1, %{name: "X"})
      assert {:error, :not_found} = Vocabulary.update_tag(user.id, nil, %{name: "X"})
    end

    test "deletes a tag, keeps words with their remaining tags, and scopes to its owner" do
      user = user_fixture()
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, class} = Vocabulary.create_tag(user.id, "Class 5")
      {:ok, other_food} = Vocabulary.create_tag(other.id, "Food")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      other_entry = dictionary_entry_fixture(%{simplified: "书"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
      {:ok, _} = Vocabulary.mark_word(other.id, other_entry.id, "learning")
      {:ok, _} = Vocabulary.set_word_tags(user.id, entry.id, [food.id, class.id])
      {:ok, _} = Vocabulary.set_word_tags(other.id, other_entry.id, [other_food.id])

      # Another user cannot delete the tag.
      assert {:error, :not_found} = Vocabulary.delete_tag(other.id, food.id)
      assert Vocabulary.get_tag(user.id, food.id)

      assert {:ok, deleted} = Vocabulary.delete_tag(user.id, food.id)
      assert deleted.id == food.id
      assert Repo.get(Tag, food.id) == nil

      # The word row keeps its other tag and the join row is gone.
      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress.status == "learning"
      assert Enum.map(progress.tags, & &1.id) == [class.id]
      assert Repo.get_by(WordTag, user_word_progress_id: progress.id, tag_id: food.id) == nil

      # The other user's tag and assignment are untouched.
      assert Vocabulary.get_tag(other.id, other_food.id)

      assert Enum.map(Vocabulary.get_user_progress(other.id, other_entry.id).tags, & &1.id) == [
               other_food.id
             ]

      assert {:error, :not_found} = Vocabulary.delete_tag(user.id, food.id)
      assert {:error, :not_found} = Vocabulary.delete_tag(user.id, nil)
    end

    test "attaches, toggles, and replaces multiple tags on a saved word" do
      user = user_fixture()
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, class} = Vocabulary.create_tag(user.id, "Class 5")
      {:ok, foreign} = Vocabulary.create_tag(other.id, "Foreign")
      entry = dictionary_entry_fixture(%{simplified: "苹果"})
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

      assert {:ok, progress} = Vocabulary.add_word_tag(user.id, entry.id, food.id)
      assert Enum.map(progress.tags, & &1.id) == [food.id]

      assert {:ok, progress} = Vocabulary.add_word_tag(user.id, entry.id, class.id)
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([food.id, class.id])

      # Idempotent add.
      assert {:ok, progress} = Vocabulary.add_word_tag(user.id, entry.id, class.id)
      assert length(progress.tags) == 2

      assert {:ok, progress} = Vocabulary.toggle_word_tag(user.id, entry.id, food.id)
      assert Enum.map(progress.tags, & &1.id) == [class.id]

      assert {:ok, progress} = Vocabulary.toggle_word_tag(user.id, entry.id, food.id)
      assert Enum.sort(Enum.map(progress.tags, & &1.id)) == Enum.sort([food.id, class.id])

      assert {:ok, progress} = Vocabulary.set_word_tags(user.id, entry.id, [class.id])
      assert Enum.map(progress.tags, & &1.id) == [class.id]

      assert {:ok, progress} = Vocabulary.remove_word_tag(user.id, entry.id, class.id)
      assert progress.tags == []

      assert {:error, :invalid_tag} = Vocabulary.add_word_tag(user.id, entry.id, foreign.id)
      assert {:error, :invalid_tag} = Vocabulary.set_word_tags(user.id, entry.id, [foreign.id])
      assert {:error, :not_found} = Vocabulary.add_word_tag(user.id, -1, class.id)
    end
  end

  describe "import_words/3" do
    test "enqueues definition lookups after import for words missing definitions" do
      user = user_fixture()

      assert {:ok, report} = Vocabulary.import_words(user.id, "新词甲, 新词乙")
      assert length(report.entry_ids) == 2

      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert Enum.sort(job.args["entry_ids"]) == Enum.sort(report.entry_ids)
    end

    test "parses comma-separated words, reuses entries, and assigns zero or more new tags" do
      user = user_fixture()

      existing =
        dictionary_entry_fixture(%{
          simplified: "苹果",
          pinyin: "píng guǒ",
          definitions: ["apple"]
        })

      assert {:ok, report} =
               Vocabulary.import_words(user.id, "苹果, 香蕉，书 , 苹果", tag_names: "Lesson 1, Food")

      assert report.imported == 3
      assert report.created_entries == 2
      assert report.invalid == []
      assert Enum.map(report.tags, & &1.name) |> Enum.sort() == ["Food", "Lesson 1"]
      assert length(report.entry_ids) == 3
      assert existing.id in report.entry_ids

      progress = Vocabulary.get_user_progress(user.id, existing.id)
      assert progress.status == "learning"
      assert Enum.map(progress.tags, & &1.name) |> Enum.sort() == ["Food", "Lesson 1"]
      assert progress.dictionary_entry.definitions == ["apple"]

      assert Vocabulary.get_dictionary_entry_by_simplified("香蕉")
      assert Vocabulary.get_dictionary_entry_by_simplified("书")
    end

    test "uses existing tags, creates new tags, and skips invalid tokens" do
      user = user_fixture()
      other = user_fixture()
      {:ok, food} = Vocabulary.create_tag(user.id, "Food")
      {:ok, other_tag} = Vocabulary.create_tag(other.id, "Food")
      long = "这是一个超过十六个字符的非常长的中文词语"

      assert {:ok, report} =
               Vocabulary.import_words(user.id, "面, hello, #{long}, 面",
                 tag_ids: [food.id],
                 tag_names: "Teacher Mary"
               )

      assert report.imported == 1
      assert report.invalid == ["hello", long]
      assert Enum.any?(report.tags, &(&1.id == food.id))
      assert Enum.any?(report.tags, &(&1.name == "Teacher Mary"))

      entry = Vocabulary.get_dictionary_entry_by_simplified("面")
      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert Enum.map(progress.tags, & &1.name) |> Enum.sort() == ["Food", "Teacher Mary"]

      assert {:error, :invalid_tag} =
               Vocabulary.import_words(user.id, "面", tag_ids: [other_tag.id])

      assert {:error, :invalid_tag} =
               Vocabulary.import_words(user.id, "面", tag_names: [String.duplicate("x", 41)])

      assert {:error, :empty} = Vocabulary.import_words(user.id, " , ， ")
    end

    test "imports words with an explicit app status" do
      user = user_fixture()

      assert {:ok, %{imported: 1}} =
               Vocabulary.import_words(user.id, "书", status: "saved")

      book = Vocabulary.get_dictionary_entry_by_simplified("书")
      assert Vocabulary.get_user_progress(user.id, book.id).status == "saved"

      assert {:ok, %{imported: 1}} =
               Vocabulary.import_words(user.id, "知道", status: "known")

      know = Vocabulary.get_dictionary_entry_by_simplified("知道")
      assert Vocabulary.get_user_progress(user.id, know.id).status == "known"

      assert {:error, :invalid_status} =
               Vocabulary.import_words(user.id, "苹果", status: "bogus")
    end

    test "skips words already in the user's vocabulary without changing progress or tags" do
      user = user_fixture()
      entry = dictionary_entry_fixture(%{simplified: "知道"})
      {:ok, review} = Vocabulary.create_tag(user.id, "Review")
      {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "known")

      assert {:ok, report} =
               Vocabulary.import_words(user.id, "知道", tag_ids: [review.id])

      assert report.imported == 0
      assert report.created_entries == 0
      assert report.duplicates == ["知道"]
      assert report.entry_ids == []

      progress = Vocabulary.get_user_progress(user.id, entry.id)
      assert progress.status == "known"
      assert progress.tags == []
    end

    test "add_to_existing adds missing tags to existing words without dropping tags" do
      user = user_fixture()
      {:ok, old_tag} = Vocabulary.create_tag(user.id, "Old")
      {:ok, target_tag} = Vocabulary.create_tag(user.id, "Target")
      entry = dictionary_entry_fixture(%{simplified: "知道"})

      progress =
        insert_progress(user, entry,
          status: "known",
          tag_ids: [old_tag.id],
          reps: 3,
          interval_days: 12.0
        )

      assert {:ok, report} =
               Vocabulary.import_words(user.id, "知道, 书",
                 tag_ids: [target_tag.id],
                 add_to_existing: true
               )

      assert report.imported == 1
      assert report.updated == 1
      assert report.duplicates == []
      assert report.imported_entry_ids == [Vocabulary.get_dictionary_entry_by_simplified("书").id]
      assert entry.id in report.entry_ids
      assert entry.id not in report.imported_entry_ids

      updated = Vocabulary.get_user_progress(user.id, entry.id)

      assert Enum.map(updated.tags, & &1.id) |> Enum.sort() ==
               Enum.sort([old_tag.id, target_tag.id])

      assert updated.status == "known"
      assert updated.reps == 3
      assert updated.interval_days == 12.0

      saved = Vocabulary.list_saved_words(user.id, status: :all)
      assert Enum.count(saved, &(&1.dictionary_entry_id == entry.id)) == 1

      # A word already carrying all target tags is still a duplicate.
      assert {:ok, already_there} =
               Vocabulary.import_words(user.id, "知道",
                 tag_ids: [target_tag.id],
                 add_to_existing: true
               )

      assert already_there.imported == 0
      assert already_there.updated == 0
      assert already_there.duplicates == ["知道"]
      _ = progress
    end

    test "deduplicates words already saved for the user across imports" do
      user = user_fixture()

      assert {:ok, first} = Vocabulary.import_words(user.id, "苹果，香蕉")
      assert first.imported == 2
      assert first.duplicates == []

      assert {:ok, second} = Vocabulary.import_words(user.id, "苹果，书")
      assert second.imported == 1
      assert second.duplicates == ["苹果"]
      assert second.created_entries == 1

      saved = Vocabulary.list_saved_words(user.id, status: :all)
      assert length(saved) == 3
      assert length(Enum.uniq_by(saved, & &1.dictionary_entry_id)) == 3
    end
  end

  defp insert_progress(user, entry, attrs) do
    {tag_ids, attrs} = Map.pop(Map.new(attrs), :tag_ids, [])

    progress =
      %UserWordProgress{user_id: user.id, dictionary_entry_id: entry.id}
      |> UserWordProgress.changeset(attrs)
      |> Repo.insert!()

    Enum.each(tag_ids, fn tag_id ->
      %WordTag{user_word_progress_id: progress.id, tag_id: tag_id}
      |> WordTag.changeset(%{})
      |> Repo.insert!()
    end)

    progress
  end
end
