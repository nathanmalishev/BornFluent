defmodule LanguageApp.Vocabulary.StoryLinkerTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.StoryLinker
  alias LanguageApp.Content.Workers.LinkVocabToStoriesWorker
  alias LanguageAppWeb.MobileJSON

  defp progress_for(user, entry), do: Vocabulary.get_user_progress(user.id, entry.id)

  test "links saved vocabulary via token entry id and token surface in published stories" do
    user = user_fixture()

    linked_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
    imported_entry = dictionary_entry_fixture(%{simplified: "躺平", pinyin: ""})

    story = story_fixture(%{status: "published"})
    chapter = chapter_fixture(story)

    entry_sentence =
      sentence_fixture(chapter, %{zh_text: "我吃苹果。", audio_url: "seed/audio/apple.mp3"})

    token_fixture(entry_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: linked_entry.id
    })

    surface_sentence = sentence_fixture(chapter, %{zh_text: "他选择躺平。"})

    token_fixture(surface_sentence, %{
      surface: "躺平",
      pinyin: "tǎng píng",
      dictionary_entry_id: nil
    })

    {:ok, _} = Vocabulary.mark_word(user.id, linked_entry.id, "learning")
    {:ok, _} = Vocabulary.mark_word(user.id, imported_entry.id, "learning")

    assert StoryLinker.link_missing() == %{scanned: 2, linked: 2, batches: 1}

    assert progress_for(user, linked_entry).reference_sentence_id == entry_sentence.id
    assert progress_for(user, imported_entry).reference_sentence_id == surface_sentence.id
  end

  test "prefers sentences with audio and never overwrites an existing reference" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

    earlier_without_audio = story_fixture(%{status: "published"})
    chapter_a = chapter_fixture(earlier_without_audio)
    silent = sentence_fixture(chapter_a, %{zh_text: "我看书。"})

    token_fixture(silent, %{
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: entry.id
    })

    later_with_audio = story_fixture(%{status: "published"})
    chapter_b = chapter_fixture(later_with_audio)

    audio_sentence =
      sentence_fixture(chapter_b, %{zh_text: "这是书。", audio_url: "seed/audio/book.mp3"})

    token_fixture(audio_sentence, %{
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: entry.id
    })

    other_entry = dictionary_entry_fixture(%{simplified: "水", pinyin: "shuǐ"})
    manual_sentence = sentence_fixture(chapter_b, %{zh_text: "我喝水。"})

    token_fixture(manual_sentence, %{
      surface: "水",
      pinyin: "shuǐ",
      dictionary_entry_id: other_entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

    # Reader-set reference on the second word must be preserved.
    {:ok, _} =
      Vocabulary.mark_word(user.id, other_entry.id, "learning",
        reference_sentence_id: manual_sentence.id
      )

    assert %{linked: 1} = StoryLinker.link_missing()

    assert progress_for(user, entry).reference_sentence_id == audio_sentence.id
    assert progress_for(user, other_entry).reference_sentence_id == manual_sentence.id
  end

  test "prefers the lowest HSK story when a word matches multiple sentences" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})

    harder_story = story_fixture(%{status: "published", hsk_level: 3})
    harder_chapter = chapter_fixture(harder_story)

    harder_sentence =
      sentence_fixture(harder_chapter, %{zh_text: "我在市场买苹果。", audio_url: "seed/audio/harder.mp3"})

    token_fixture(harder_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    easier_story = story_fixture(%{status: "published", hsk_level: 1})
    easier_chapter = chapter_fixture(easier_story)

    easier_sentence =
      sentence_fixture(easier_chapter, %{zh_text: "我吃苹果。", audio_url: "seed/audio/easier.mp3"})

    token_fixture(easier_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

    assert %{linked: 1} = StoryLinker.link_missing()
    assert progress_for(user, entry).reference_sentence_id == easier_sentence.id
  end

  test "lowest HSK story wins even when a harder matching sentence has audio" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})

    harder_story = story_fixture(%{status: "published", hsk_level: 3})
    harder_chapter = chapter_fixture(harder_story)

    harder_sentence =
      sentence_fixture(harder_chapter, %{
        zh_text: "我在市场买苹果。",
        audio_url: "seed/audio/harder.mp3"
      })

    token_fixture(harder_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    easier_story = story_fixture(%{status: "published", hsk_level: 1})
    easier_chapter = chapter_fixture(easier_story)
    easier_sentence = sentence_fixture(easier_chapter, %{zh_text: "我吃苹果。"})

    token_fixture(easier_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

    assert %{linked: 1} = StoryLinker.link_missing()
    assert progress_for(user, entry).reference_sentence_id == easier_sentence.id
  end

  test "falls back to the first match when stories share the same HSK level" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "书", pinyin: "shū"})

    first_story = story_fixture(%{status: "published", hsk_level: 2})
    first_chapter = chapter_fixture(first_story)

    first_sentence =
      sentence_fixture(first_chapter, %{zh_text: "我看书。", audio_url: "seed/audio/first.mp3"})

    token_fixture(first_sentence, %{
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: entry.id
    })

    second_story = story_fixture(%{status: "published", hsk_level: 2})
    second_chapter = chapter_fixture(second_story)

    second_sentence =
      sentence_fixture(second_chapter, %{zh_text: "这是书。", audio_url: "seed/audio/second.mp3"})

    token_fixture(second_sentence, %{
      surface: "书",
      pinyin: "shū",
      dictionary_entry_id: entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

    assert %{linked: 1} = StoryLinker.link_missing()
    assert progress_for(user, entry).reference_sentence_id == first_sentence.id
  end

  test "ignores draft stories, unrelated words, existing links, and new rows" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
    unrelated = dictionary_entry_fixture(%{simplified: "香蕉", pinyin: "xiāng jiāo"})

    draft = story_fixture(%{status: "draft"})
    draft_chapter = chapter_fixture(draft)

    draft_sentence =
      sentence_fixture(draft_chapter, %{zh_text: "我吃苹果。", audio_url: "seed/audio/draft.mp3"})

    token_fixture(draft_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
    {:ok, _} = Vocabulary.mark_word(user.id, unrelated.id, "learning")

    new_entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ two"})
    {:ok, _} = Vocabulary.mark_word(user.id, new_entry.id, "new")

    story = story_fixture(%{status: "published"})
    chapter = chapter_fixture(story)
    sentence = sentence_fixture(chapter, %{zh_text: "我吃苹果。", audio_url: "seed/audio/pub.mp3"})

    token_fixture(sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    assert StoryLinker.link_missing() == %{scanned: 2, linked: 1, batches: 1}

    assert progress_for(user, entry).reference_sentence_id == sentence.id
    assert progress_for(user, unrelated).reference_sentence_id == nil
    assert progress_for(user, new_entry).reference_sentence_id == nil
  end

  test "processes missing vocabulary in bounded batches" do
    user = user_fixture()

    story = story_fixture(%{status: "published"})
    chapter = chapter_fixture(story)

    entries =
      for _ <- 1..3 do
        entry = dictionary_entry_fixture()

        sentence =
          sentence_fixture(chapter, %{
            zh_text: "词#{entry.simplified}",
            audio_url: "seed/audio/#{entry.id}.mp3"
          })

        token_fixture(sentence, %{
          surface: entry.simplified,
          pinyin: entry.pinyin,
          dictionary_entry_id: entry.id
        })

        {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")
        {entry, sentence}
      end

    assert StoryLinker.link_missing(batch_size: 1, max_batches: 2) == %{
             scanned: 2,
             linked: 2,
             batches: 2
           }

    linked = Enum.filter(entries, fn {e, _s} -> progress_for(user, e).reference_sentence_id end)
    assert length(linked) == 2

    assert %{scanned: 1, linked: 1, batches: 1} = StoryLinker.link_missing()

    assert Enum.all?(entries, fn {e, s} -> progress_for(user, e).reference_sentence_id == s.id end)
  end

  test "worker links vocabulary and reports stats; invalid args fall back to defaults" do
    user = user_fixture()
    entry = dictionary_entry_fixture(%{simplified: "苹果", pinyin: "píng guǒ"})
    story = story_fixture(%{status: "published"})
    chapter = chapter_fixture(story)
    sentence = sentence_fixture(chapter, %{zh_text: "我吃苹果。", audio_url: "seed/audio/a.mp3"})

    token_fixture(sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, entry.id, "learning")

    assert {:ok, %{scanned: 1, linked: 1}} =
             perform_job(LinkVocabToStoriesWorker, %{
               "batch_size" => "1",
               "max_batches" => "5"
             })

    assert progress_for(user, entry).reference_sentence_id == sentence.id

    assert {:ok, %{scanned: 0, linked: 0}} =
             perform_job(LinkVocabToStoriesWorker, %{"batch_size" => "bogus"})
  end

  test "links saved words only to same-language stories in mixed batches" do
    user = user_fixture()

    zh_entry =
      dictionary_entry_fixture(%{
        language_code: "zh",
        simplified: "苹果",
        pinyin: "píng guǒ"
      })

    ru_entry =
      dictionary_entry_fixture(%{
        language_code: "ru",
        simplified: "яблоко",
        pinyin: "я́блоко"
      })

    zh_story = story_fixture(%{status: "published", language_code: "zh"})
    zh_chapter = chapter_fixture(zh_story)
    zh_sentence = sentence_fixture(zh_chapter, %{zh_text: "我吃苹果。"})

    token_fixture(zh_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: zh_entry.id
    })

    token_fixture(zh_sentence, %{
      surface: "яблоко",
      pinyin: "я́блоко",
      dictionary_entry_id: ru_entry.id
    })

    ru_story = story_fixture(%{status: "published", language_code: "ru"})
    ru_chapter = chapter_fixture(ru_story)
    ru_sentence = sentence_fixture(ru_chapter, %{zh_text: "Я ем яблоко."})

    token_fixture(ru_sentence, %{
      surface: "яблоко",
      pinyin: "я́блоко",
      dictionary_entry_id: ru_entry.id
    })

    token_fixture(ru_sentence, %{
      surface: "苹果",
      pinyin: "píng guǒ",
      dictionary_entry_id: zh_entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, zh_entry.id, "learning")
    {:ok, _} = Vocabulary.mark_word(user.id, ru_entry.id, "learning")

    assert %{linked: 2} = StoryLinker.link_missing()
    assert progress_for(user, zh_entry).reference_sentence_id == zh_sentence.id
    assert progress_for(user, ru_entry).reference_sentence_id == ru_sentence.id
  end

  test "cron schedules the worker every 15 minutes" do
    oban_config = Application.fetch_env!(:language_app, Oban)
    plugins = Keyword.get(oban_config, :plugins, [])

    assert Enum.any?(plugins, fn
             {Oban.Plugins.Cron, opts} ->
               Enum.any?(opts[:crontab] || [], fn
                 {"*/15 * * * *", worker} -> worker == LinkVocabToStoriesWorker
                 _ -> false
               end)

             _ ->
               false
           end)
  end

  test "serializes linked words with mobile sentence IDs matching the same story sentence" do
    ContentIds.reset()
    on_exit(fn -> ContentIds.reset() end)
    user = user_fixture()

    guo_entry = dictionary_entry_fixture(%{simplified: "过", pinyin: "guò"})

    guo_story =
      story_fixture(%{
        status: "published",
        source: "seed",
        title_zh: "你去过上海吗？",
        hsk_level: 2,
        cover_image_url: "seed/covers/authored-hsk2-04.svg"
      })

    guo_chapter = chapter_fixture(guo_story, %{position: 0})

    guo_sentence =
      sentence_fixture(guo_chapter, %{
        position: 0,
        zh_text: "李君，你去过上海吗？",
        audio_url: "seed/audio/hsk2-04/chapter-1/sentence-1.mp3"
      })

    token_fixture(guo_sentence, %{
      surface: "过",
      pinyin: "guò",
      dictionary_entry_id: guo_entry.id
    })

    huilai_entry = dictionary_entry_fixture(%{simplified: "回来", pinyin: "huílái"})

    huilai_story =
      story_fixture(%{
        status: "published",
        source: "seed",
        title_zh: "最后一份礼物",
        hsk_level: 3,
        cover_image_url: "seed/covers/hsk3-7.svg"
      })

    _chapter_0 = chapter_fixture(huilai_story, %{position: 0})
    huilai_chapter = chapter_fixture(huilai_story, %{position: 1})

    for position <- 0..2 do
      sentence_fixture(huilai_chapter, %{position: position, zh_text: "第#{position + 1}句。"})
    end

    huilai_sentence =
      sentence_fixture(huilai_chapter, %{
        position: 3,
        zh_text: "你回来了！快坐下，饭马上就好。",
        audio_url: "seed/audio/hsk3-7/chapter-2/sentence-4.mp3"
      })

    token_fixture(huilai_sentence, %{
      surface: "回来",
      pinyin: "huílái",
      dictionary_entry_id: huilai_entry.id
    })

    {:ok, _} = Vocabulary.mark_word(user.id, guo_entry.id, "learning")
    {:ok, _} = Vocabulary.mark_word(user.id, huilai_entry.id, "learning")

    assert %{linked: 2} = StoryLinker.link_missing()

    guo_progress = progress_for(user, guo_entry)
    huilai_progress = progress_for(user, huilai_entry)

    assert guo_progress.reference_sentence_id == guo_sentence.id
    assert huilai_progress.reference_sentence_id == huilai_sentence.id

    assert MobileJSON.word_progress(guo_progress).referenceSentenceId == 3_701_001
    assert MobileJSON.word_progress(huilai_progress).referenceSentenceId == 10_202_004
  end
end
