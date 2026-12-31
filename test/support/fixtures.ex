defmodule LanguageApp.Fixtures do
  @moduledoc """
  Test fixtures/factories for core domain data.

  All functions insert records through the real contexts/changesets so tests
  exercise the same validations as production code. Attribute maps use atom
  keys. Every fixture generates unique default values (usernames, simplified
  forms, titles) so multiple fixtures can be created in one test without
  collisions.

  These helpers are available in `LanguageApp.DataCase` and
  `LanguageAppWeb.ConnCase` tests (both import this module).
  """

  import Ecto.Query

  alias LanguageApp.Accounts
  alias LanguageApp.Library
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.Repo
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.CedictEntry

  @doc "Returns a unique numeric suffix for generating fixture names."
  def unique_suffix, do: Integer.to_string(System.unique_integer([:positive]))

  @doc """
  Creates a user via `LanguageApp.Accounts.register_user/1`.

  Defaults: unique username `user_<n>`, password `"password1234"`.
  Override with `:username` and/or `:password`.
  """
  def user_fixture(attrs \\ %{}) do
    attrs =
      Map.merge(
        %{username: "user_#{unique_suffix()}", password: "password1234"},
        Map.new(attrs)
      )

    {:ok, user} = Accounts.register_user(attrs)
    user
  end

  @doc """
  Creates a dictionary entry via `LanguageApp.Vocabulary.create_dictionary_entry/1`.

  Defaults: unique simplified form, pinyin, `definitions: ["word"]`, `hsk_level: 1`.
  """
  def dictionary_entry_fixture(attrs \\ %{}) do
    n = unique_suffix()

    attrs =
      Map.merge(
        %{
          simplified: "词#{n}",
          pinyin: "ci#{n}",
          definitions: ["word #{n}"],
          hsk_level: 1
        },
        Map.new(attrs)
      )

    {:ok, entry} = Vocabulary.create_dictionary_entry(attrs)
    entry
  end

  @doc """
  Creates a CC-CEDICT entry via `CedictEntry.changeset/2` and inserts it.

  Defaults: unique simplified/traditional form, tone-marked pinyin, numbered
  pinyin, and a single definition.
  """
  def cedict_entry_fixture(attrs \\ %{}) do
    n = unique_suffix()

    attrs =
      Map.merge(
        %{
          traditional: "詞#{n}",
          simplified: "词#{n}",
          pinyin: "cí#{n}",
          pinyin_numbered: "ci2#{n}",
          definitions: ["word #{n}"]
        },
        Map.new(attrs)
      )

    %CedictEntry{}
    |> CedictEntry.changeset(attrs)
    |> Repo.insert!()
  end

  @doc """
  Creates a story via `LanguageApp.Library.system_create_story/1`.

  Defaults: unique Chinese/English titles, `hsk_level: 1`, `status: "draft"`,
  `source: "seed"`, `verification_status: "pending"`. When `status: "published"`
  is passed, `publish_story/1` is used so `published_at` is populated.
  """
  def story_fixture(attrs \\ %{}) do
    n = unique_suffix()

    attrs =
      Map.merge(
        %{
          title_zh: "故事#{n}",
          title_en: "Story #{n}",
          description: "A test story.",
          hsk_level: 1,
          status: "draft",
          source: "seed",
          verification_status: "pending"
        },
        Map.new(attrs)
      )

    {:ok, story} = Library.system_create_story(attrs)

    if story.status == "published" and is_nil(story.published_at) do
      {:ok, story} = Library.publish_story(story)
      story
    else
      story
    end
  end

  @doc """
  Creates a chapter for a story (accepts a `%Story{}` or story id).

  Defaults: next available `position`, titles `"第x章"`/`"Chapter x"`.
  """
  def chapter_fixture(story_or_id, attrs \\ %{}) do
    story_id = story_id(story_or_id)
    position = next_position(Chapter, :story_id, story_id)
    n = unique_suffix()

    attrs =
      Map.merge(
        %{
          position: position,
          title_zh: "第#{position}章",
          title_en: "Chapter #{position} #{n}"
        },
        Map.new(attrs)
      )

    {:ok, chapter} = Library.create_chapter(story_id, attrs)
    chapter
  end

  @doc """
  Creates a sentence for a chapter (accepts a `%Chapter{}` or chapter id).

  Defaults: next available `position`, `zh_text: "你好。"`,
  `pinyin: "nǐ hǎo."`, `en_text: "Hello."`.
  """
  def sentence_fixture(chapter_or_id, attrs \\ %{}) do
    chapter_id = chapter_id(chapter_or_id)
    position = next_position(Sentence, :chapter_id, chapter_id)

    attrs =
      Map.merge(
        %{
          position: position,
          zh_text: "你好。",
          pinyin: "nǐ hǎo.",
          en_text: "Hello."
        },
        Map.new(attrs)
      )

    {:ok, sentence} = Library.create_sentence(chapter_id, attrs)
    sentence
  end

  @doc """
  Creates a token for a sentence (accepts a `%Sentence{}` or sentence id).

  Defaults: next available `position`, `surface: "你好"`, `pinyin: "nǐ hǎo"`,
  `char_start: 0`, `char_end: 2`, `start_ms: 0`, `end_ms: 500`.
  Pass `:dictionary_entry_id` and `:hsk_level` to link/grade the token.
  """
  def token_fixture(sentence_or_id, attrs \\ %{}) do
    sentence_id = sentence_id(sentence_or_id)
    position = next_position(Token, :sentence_id, sentence_id)

    attrs =
      Map.merge(
        %{
          position: position,
          surface: "你好",
          pinyin: "nǐ hǎo",
          char_start: 0,
          char_end: 2,
          start_ms: 0,
          end_ms: 500
        },
        Map.new(attrs)
      )

    {:ok, token} = Library.create_token(sentence_id, attrs)
    token
  end

  @doc """
  Creates a published story with one chapter, one sentence, and two tokens
  (the first linked to a new dictionary entry with HSK level 1).

  Returns the `%Story{}` struct with the full content tree preloaded
  (`chapters -> sentences -> tokens -> dictionary_entry`).
  """
  def story_with_content_fixture(attrs \\ %{}) do
    story = story_fixture(Map.merge(%{status: "published", hsk_level: 1}, Map.new(attrs)))
    chapter = chapter_fixture(story)

    sentence =
      sentence_fixture(chapter, %{
        zh_text: "你好世界。",
        pinyin: "nǐ hǎo shì jiè.",
        en_text: "Hello world."
      })

    entry =
      dictionary_entry_fixture(%{
        simplified: "你好",
        pinyin: "nǐ hǎo #{unique_suffix()}",
        definitions: ["hello"],
        hsk_level: 1
      })

    token_fixture(sentence, %{
      position: 0,
      surface: "你好",
      pinyin: "nǐ hǎo",
      dictionary_entry_id: entry.id,
      hsk_level: 1,
      char_start: 0,
      char_end: 2,
      start_ms: 0,
      end_ms: 400
    })

    token_fixture(sentence, %{
      position: 1,
      surface: "世界",
      pinyin: "shì jiè",
      hsk_level: 1,
      char_start: 2,
      char_end: 4,
      start_ms: 400,
      end_ms: 800
    })

    Library.get_story_with_content(story.id)
  end

  defp story_id(%Story{id: id}), do: id
  defp story_id(id) when is_integer(id), do: id

  defp chapter_id(%Chapter{id: id}), do: id
  defp chapter_id(id) when is_integer(id), do: id

  defp sentence_id(%Sentence{id: id}), do: id
  defp sentence_id(id) when is_integer(id), do: id

  defp next_position(schema, fk_field, fk_id) do
    max_position =
      Repo.one(
        from record in schema,
          where: field(record, ^fk_field) == ^fk_id,
          select: max(field(record, :position))
      )

    (max_position || -1) + 1
  end
end
