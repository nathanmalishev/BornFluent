defmodule LanguageApp.Content.WordLookupTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.{DeepSeek, WordLookup}
  alias LanguageApp.Content.DeepSeek.Fake, as: DeepSeekFake
  alias LanguageApp.Content.Workers.LookupWordDefinitionsWorker
  alias LanguageApp.Vocabulary
  alias LanguageApp.Vocabulary.{CedictEntry, DictionaryEntry}

  setup do
    start_supervised!(DeepSeekFake)
    DeepSeekFake.reset()

    old_deepseek = Application.get_env(:language_app, DeepSeek)
    Application.put_env(:language_app, DeepSeek, adapter: DeepSeekFake)

    on_exit(fn ->
      if is_nil(old_deepseek) do
        Application.delete_env(:language_app, DeepSeek)
      else
        Application.put_env(:language_app, DeepSeek, old_deepseek)
      end
    end)

    :ok
  end

  describe "fill_entries/2" do
    test "sends all missing words in one batched lookup and fills definitions, pinyin, and HSK level" do
      missing_a =
        dictionary_entry_fixture(%{
          simplified: "躺平",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      missing_b =
        dictionary_entry_fixture(%{
          simplified: "佛系",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      existing =
        dictionary_entry_fixture(%{
          simplified: "书",
          pinyin: "shū",
          definitions: ["book"],
          hsk_level: 1
        })

      DeepSeekFake.set(
        lookup: [
          %{
            "words" => [
              %{
                "simplified" => "躺平",
                "pinyin" => "tǎng píng",
                "definitions" => ["to lie flat", "to opt out"],
                "hsk_level" => 7
              },
              %{
                "simplified" => "佛系",
                "pinyin" => "fó xì",
                "definitions" => ["Buddha-like", "laid-back"],
                "hsk_level" => 7
              }
            ]
          }
        ]
      )

      assert :ok = WordLookup.subscribe()
      assert missing_a.simplified in ["躺平", "佛系"]

      assert {:ok, %{requested: 2, updated: 2, unresolved_ids: []}} =
               WordLookup.fill_entries([missing_a.id, missing_b.id, existing.id])

      assert_receive {:word_definitions_updated, updated_ids}
      assert MapSet.new(updated_ids) == MapSet.new([missing_a.id, missing_b.id])

      assert [%{type: :lookup, input: words}] = DeepSeekFake.calls()
      assert Enum.sort(words) == ["佛系", "躺平"]

      updated_a = Vocabulary.get_dictionary_entry(missing_a.id)
      assert updated_a.pinyin == "tǎng píng"
      assert updated_a.definitions == ["to lie flat", "to opt out"]
      assert updated_a.hsk_level == 7

      updated_b = Vocabulary.get_dictionary_entry(missing_b.id)
      assert updated_b.pinyin == "fó xì"
      assert updated_b.definitions == ["Buddha-like", "laid-back"]

      assert Vocabulary.get_dictionary_entry(existing.id).definitions == ["book"]
    end

    test "preserves existing pinyin and HSK level while filling only missing definitions" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "测试",
          pinyin: "cè shì",
          definitions: [],
          hsk_level: 3
        })

      DeepSeekFake.set(
        lookup: [
          %{
            words: [
              %{
                simplified: "测试",
                pinyin: "wrong pinyin",
                definitions: ["test", "to test"],
                hsk_level: 1
              }
            ]
          }
        ]
      )

      assert {:ok, %{updated: 1}} = WordLookup.fill_entries([entry.id])

      updated = Vocabulary.get_dictionary_entry(entry.id)
      assert updated.definitions == ["test", "to test"]
      assert updated.pinyin == "cè shì"
      assert updated.hsk_level == 3
    end

    test "skips unusable responses and returns unresolved ids" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "未知词",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      DeepSeekFake.set(lookup: [%{"words" => [%{"simplified" => "未知词", "definitions" => []}]}])

      assert {:ok, %{requested: 1, updated: 0, updated_ids: [], unresolved_ids: [id]}} =
               WordLookup.fill_entries([entry.id])

      assert id == entry.id
      assert Vocabulary.get_dictionary_entry(entry.id).definitions == []
      assert DeepSeekFake.calls() |> length() == 1
    end

    test "returns adapter errors and does not update entries" do
      entry =
        dictionary_entry_fixture(%{simplified: "错误", pinyin: "", definitions: [], hsk_level: nil})

      DeepSeekFake.set(lookup: [{:error, :timeout}])

      assert {:error, :timeout} = WordLookup.fill_entries([entry.id])
      assert Vocabulary.get_dictionary_entry(entry.id).definitions == []
      assert Vocabulary.get_dictionary_entry(entry.id).definition_lookup_attempts == 1
    end

    test "resolves known words from local CC-CEDICT without calling DeepSeek or spending an attempt" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "同学",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      insert_cedict!(%{
        traditional: "同學",
        simplified: "同学",
        pinyin: "tóng xué",
        pinyin_numbered: "tong2 xue2",
        definitions: ["classmate", "fellow student"]
      })

      DeepSeekFake.set(lookup: [{:error, :should_not_be_called}])

      assert {:ok, %{requested: 1, updated: 1, updated_ids: [id], unresolved_ids: []}} =
               WordLookup.fill_entries([entry.id])

      assert id == entry.id
      assert DeepSeekFake.calls() == []

      updated = Vocabulary.get_dictionary_entry(entry.id)
      assert updated.definitions == ["classmate", "fellow student"]
      assert updated.pinyin == "tóng xué"
      assert updated.hsk_level == nil
      assert updated.definition_lookup_attempts == 0
    end

    test "only sends words missing from CC-CEDICT to DeepSeek" do
      known =
        dictionary_entry_fixture(%{
          simplified: "同学",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      unknown =
        dictionary_entry_fixture(%{
          simplified: "网络词",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      insert_cedict!(%{
        traditional: "同學",
        simplified: "同学",
        pinyin: "tóng xué",
        pinyin_numbered: "tong2 xue2",
        definitions: ["classmate"]
      })

      DeepSeekFake.set(
        lookup: %{
          "words" => [
            %{
              "simplified" => "网络词",
              "pinyin" => "wǎng luò cí",
              "definitions" => ["internet slang"],
              "hsk_level" => 6
            }
          ]
        }
      )

      assert {:ok, %{requested: 2, updated: 2, updated_ids: updated_ids, unresolved_ids: []}} =
               WordLookup.fill_entries([known.id, unknown.id])

      assert MapSet.new(updated_ids) == MapSet.new([known.id, unknown.id])
      assert [%{type: :lookup, input: ["网络词"]}] = DeepSeekFake.calls()

      known_updated = Vocabulary.get_dictionary_entry(known.id)
      assert known_updated.definitions == ["classmate"]
      assert known_updated.definition_lookup_attempts == 0

      unknown_updated = Vocabulary.get_dictionary_entry(unknown.id)
      assert unknown_updated.definitions == ["internet slang"]
      assert unknown_updated.definition_lookup_attempts == 1
    end

    test "increments attempts and stops calling DeepSeek after the hard cap of 5" do
      entry =
        dictionary_entry_fixture(%{simplified: "怪词", pinyin: "", definitions: [], hsk_level: nil})

      DeepSeekFake.set(lookup: %{"words" => [%{"simplified" => "怪词", "definitions" => []}]})

      for attempt <- 1..5 do
        assert {:ok, %{requested: 1, unresolved_ids: [id]}} =
                 WordLookup.fill_entries([entry.id])

        assert id == entry.id
        assert Vocabulary.get_dictionary_entry(entry.id).definition_lookup_attempts == attempt
      end

      assert length(DeepSeekFake.calls()) == 5

      assert {:ok, %{requested: 0, updated: 0, updated_ids: [], unresolved_ids: []}} =
               WordLookup.fill_entries([entry.id])

      assert length(DeepSeekFake.calls()) == 5
      assert Vocabulary.get_dictionary_entry(entry.id).definition_lookup_attempts == 5
    end
  end

  describe "fill_entries/2 language grouping" do
    test "splits mixed-language batches and passes each language to its lookup" do
      zh_entry =
        dictionary_entry_fixture(%{
          simplified: "妈妈",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      ru_entry =
        dictionary_entry_fixture(%{
          language_code: "ru",
          simplified: "мама",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      DeepSeekFake.set(
        lookup: fn words, opts ->
          language = opts[:language] || "zh"

          {:ok,
           %{
             "words" =>
               Enum.map(words, fn word ->
                 %{
                   "simplified" => word,
                   "pinyin" => if(language == "ru", do: "ма́ма", else: "māma"),
                   "definitions" => ["definition-" <> language],
                   "hsk_level" => 1
                 }
               end)
           }}
        end
      )

      assert {:ok, %{requested: 2, updated: 2, unresolved_ids: []}} =
               WordLookup.fill_entries([zh_entry.id, ru_entry.id])

      calls = DeepSeekFake.calls()
      assert length(calls) == 2
      assert Enum.find(calls, &(&1.opts[:language] == "zh")).input == ["妈妈"]
      assert Enum.find(calls, &(&1.opts[:language] == "ru")).input == ["мама"]

      assert Vocabulary.get_dictionary_entry(zh_entry.id).definitions == ["definition-zh"]
      assert Vocabulary.get_dictionary_entry(ru_entry.id).definitions == ["definition-ru"]
    end
  end

  describe "enqueue_if_missing/1" do
    test "enqueues a job only when the entry lacks definitions" do
      missing =
        dictionary_entry_fixture(%{
          simplified: "缺释义",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      present = dictionary_entry_fixture(%{simplified: "有释义", definitions: ["defined"]})

      assert :ok = WordLookup.enqueue_if_missing(missing.id)
      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [missing.id]

      assert :ok = WordLookup.enqueue_if_missing(present.id)
      assert length(all_enqueued(worker: LookupWordDefinitionsWorker)) == 1
    end
  end

  describe "lookup status broadcasts" do
    test "broadcast_lookup_finished/1 is received on the lookup status topic" do
      WordLookup.subscribe_lookup_status()

      assert :ok = WordLookup.broadcast_lookup_finished([1, 2])
      assert_receive {:word_lookup_finished, [1, 2]}
      refute_receive {:word_definitions_updated, _}, 50
    end

    test "broadcast_lookup_finished/1 is not delivered to definition-update subscribers" do
      WordLookup.subscribe()

      assert :ok = WordLookup.broadcast_lookup_finished([3])
      refute_receive {:word_lookup_finished, _}, 50
      refute_receive {:word_definitions_updated, _}, 50
    end
  end

  describe "pending_entry_ids/1" do
    test "returns pending job entry ids restricted to the requested ids" do
      a = dictionary_entry_fixture(%{simplified: "甲", definitions: []})
      b = dictionary_entry_fixture(%{simplified: "乙", definitions: []})
      c = dictionary_entry_fixture(%{simplified: "丙", definitions: []})

      assert WordLookup.pending_entry_ids([]) == MapSet.new()
      assert WordLookup.pending_entry_ids([a.id]) == MapSet.new()

      assert :ok = WordLookup.enqueue_entries([a.id, b.id])

      {:ok, _job} =
        Oban.insert(
          LookupWordDefinitionsWorker.new(%{
            "entry_ids" => [to_string(c.id)],
            "batch_key" => "string-args-#{c.id}"
          })
        )

      assert WordLookup.pending_entry_ids([a.id, b.id, c.id]) ==
               MapSet.new([a.id, b.id, c.id])

      assert WordLookup.pending_entry_ids([a.id, c.id]) == MapSet.new([a.id, c.id])
      assert WordLookup.pending_entry_ids([999_999]) == MapSet.new()
    end

    test "filters by id in the database for integer and numeric-string entry ids" do
      target = dictionary_entry_fixture(%{simplified: "目标词", definitions: []})
      string_target = dictionary_entry_fixture(%{simplified: "字符串词", definitions: []})

      enqueue_lookup_job([target.id, 999_998])
      enqueue_lookup_job([to_string(string_target.id)])

      for _ <- 1..60 do
        unrelated = dictionary_entry_fixture(%{definitions: []})
        enqueue_lookup_job([unrelated.id])
      end

      assert WordLookup.pending_entry_ids([target.id]) == MapSet.new([target.id])

      assert WordLookup.pending_entry_ids([string_target.id]) ==
               MapSet.new([string_target.id])

      assert WordLookup.pending_entry_ids([target.id, string_target.id]) ==
               MapSet.new([target.id, string_target.id])

      assert WordLookup.pending_entry_ids([999_999]) == MapSet.new()

      Repo.update_all(
        from(j in Oban.Job,
          where: j.worker == ^inspect(LookupWordDefinitionsWorker),
          where: fragment("json_extract(?, '$.entry_ids[0]') = ?", j.args, ^target.id)
        ),
        set: [state: "completed"]
      )

      assert WordLookup.pending_entry_ids([target.id]) == MapSet.new()

      assert WordLookup.pending_entry_ids([string_target.id]) ==
               MapSet.new([string_target.id])
    end

    test "excludes malformed or missing entry_ids job args" do
      entry = dictionary_entry_fixture(%{simplified: "正常词", definitions: []})
      enqueue_lookup_job([entry.id])

      for args <- [
            %{"entry_ids" => "not-a-list"},
            %{"entry_ids" => ["not-an-id", 0, -1]},
            %{
              "entry_ids" => [],
              "batch_key" => "empty-#{System.unique_integer([:positive])}"
            },
            %{"batch_key" => "missing-#{System.unique_integer([:positive])}"}
          ] do
        {:ok, _job} = Oban.insert(LookupWordDefinitionsWorker.new(args))
      end

      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new([entry.id])
      assert WordLookup.pending_entry_ids([999_999]) == MapSet.new()
    end

    test "tracks pending job states and excludes completed and discarded jobs" do
      entry = dictionary_entry_fixture(%{simplified: "状态词", definitions: []})
      assert :ok = WordLookup.enqueue_entries([entry.id])

      set_job_state("retryable")
      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new([entry.id])

      set_job_state("executing")
      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new([entry.id])

      set_job_state("available")
      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new([entry.id])

      set_job_state("completed")
      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new()

      set_job_state("discarded")
      assert WordLookup.pending_entry_ids([entry.id]) == MapSet.new()
    end
  end

  defp enqueue_lookup_job(entry_ids) do
    {:ok, _job} =
      Oban.insert(
        LookupWordDefinitionsWorker.new(%{
          "entry_ids" => entry_ids,
          "batch_key" => "test-#{System.unique_integer([:positive])}"
        })
      )

    :ok
  end

  defp set_job_state(state) do
    Repo.update_all(
      from(j in Oban.Job, where: j.worker == ^inspect(LookupWordDefinitionsWorker)),
      set: [state: state]
    )
  end

  describe "enqueueing" do
    test "enqueues one batched job for missing entries only" do
      missing =
        dictionary_entry_fixture(%{simplified: "空词", pinyin: "", definitions: [], hsk_level: nil})

      existing = dictionary_entry_fixture(%{simplified: "已有", definitions: ["existing"]})

      assert :ok = WordLookup.enqueue_entries([missing.id, existing.id])

      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [missing.id]
      assert is_binary(job.args["batch_key"])
    end

    test "enqueues missing entries that still have attempts remaining" do
      capped =
        dictionary_entry_fixture(%{simplified: "封顶词", pinyin: "", definitions: []})

      eligible =
        dictionary_entry_fixture(%{simplified: "可重试词", pinyin: "", definitions: []})

      set_lookup_attempts(capped.id, 5)
      set_lookup_attempts(eligible.id, 4)

      assert :ok = WordLookup.enqueue_entries([capped.id, eligible.id])

      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [eligible.id]
    end

    test "enqueue_for_user only queues saved words missing definitions" do
      user = user_fixture()
      missing = dictionary_entry_fixture(%{simplified: "生词", pinyin: "", definitions: []})
      existing = dictionary_entry_fixture(%{simplified: "熟词", definitions: ["familiar"]})
      capped = dictionary_entry_fixture(%{simplified: "封顶生词", pinyin: "", definitions: []})
      set_lookup_attempts(capped.id, 5)

      {:ok, _} = Vocabulary.mark_word(user.id, missing.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, existing.id, "learning")
      {:ok, _} = Vocabulary.mark_word(user.id, capped.id, "learning")

      assert :ok = WordLookup.enqueue_for_user(user.id)

      assert [job] = all_enqueued(worker: LookupWordDefinitionsWorker)
      assert job.args["entry_ids"] == [missing.id]
    end
  end

  defp set_lookup_attempts(entry_id, attempts) do
    Repo.update_all(
      from(d in DictionaryEntry, where: d.id == ^entry_id),
      set: [definition_lookup_attempts: attempts]
    )
  end

  defp insert_cedict!(attrs) do
    %CedictEntry{}
    |> CedictEntry.changeset(attrs)
    |> Repo.insert!()
  end

  describe "LookupWordDefinitionsWorker" do
    test "performs a batched lookup for the job entry ids" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "网络词",
          pinyin: "",
          definitions: [],
          hsk_level: nil
        })

      DeepSeekFake.set(
        lookup: [
          %{
            "words" => [
              %{
                "simplified" => "网络词",
                "pinyin" => "wǎng luò cí",
                "definitions" => ["internet slang"],
                "hsk_level" => 6
              }
            ]
          }
        ]
      )

      assert {:ok, %{updated: 1}} =
               LookupWordDefinitionsWorker.perform(%Oban.Job{
                 args: %{"entry_ids" => [entry.id]}
               })

      updated = Vocabulary.get_dictionary_entry(entry.id)
      assert updated.definitions == ["internet slang"]
      assert updated.pinyin == "wǎng luò cí"
      assert updated.hsk_level == 6
    end

    test "cancels jobs without entry ids" do
      assert {:cancel, _reason} =
               LookupWordDefinitionsWorker.perform(%Oban.Job{args: %{"entry_ids" => []}})
    end
  end
end
