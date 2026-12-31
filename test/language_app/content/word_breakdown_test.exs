defmodule LanguageApp.Content.WordBreakdownTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.Content.WordBreakdown

  defp seed_haoxiang_data do
    cedict_entry_fixture(%{
      traditional: "好像",
      simplified: "好像",
      pinyin: "hǎo xiàng",
      pinyin_numbered: "hao3 xiang4",
      definitions: ["to seem", "to be like"]
    })

    cedict_entry_fixture(%{
      traditional: "好",
      simplified: "好",
      pinyin: "hǎo",
      pinyin_numbered: "hao3",
      definitions: ["good", "well"]
    })

    cedict_entry_fixture(%{
      traditional: "像",
      simplified: "像",
      pinyin: "xiàng",
      pinyin_numbered: "xiang4",
      definitions: ["to resemble", "image"]
    })

    cedict_entry_fixture(%{
      traditional: "女",
      simplified: "女",
      pinyin: "nǚ",
      pinyin_numbered: "nv3",
      definitions: ["female", "woman"]
    })

    cedict_entry_fixture(%{
      traditional: "子",
      simplified: "子",
      pinyin: "zǐ",
      pinyin_numbered: "zi3",
      definitions: ["son", "child"]
    })

    cedict_entry_fixture(%{
      traditional: "亻",
      simplified: "亻",
      pinyin: "rén",
      pinyin_numbered: "ren2",
      definitions: ["person radical"]
    })

    cedict_entry_fixture(%{
      traditional: "象",
      simplified: "象",
      pinyin: "xiàng",
      pinyin_numbered: "xiang4",
      definitions: ["elephant", "shape"]
    })
  end

  describe "build_cards/2" do
    test "builds a card with aligned character pinyin, components, and etymology" do
      seed_haoxiang_data()

      cards =
        WordBreakdown.build_cards(
          [
            %{
              surface: "好像",
              pinyin: "hǎo xiàng",
              definitions: ["to seem", "to be like"],
              hsk_level: 2,
              entry_id: 42
            }
          ],
          "zh"
        )

      assert %{"e42|好像|hǎo xiàng" => card} = cards
      assert card.surface == "好像"
      assert card.pinyin == "hǎo xiàng"
      assert card.definitions == ["to seem", "to be like"]
      assert card.hsk_level == 2
      assert card.traditional == "好像"
      assert card.language == "zh"
      assert length(card.chars) == 2

      [hao, xiang] = card.chars

      assert hao.char == "好"
      assert hao.pinyin == "hǎo"
      assert "good" in hao.definitions
      assert hao.decomposition == "⿰女子"
      assert hao.radical == "女"
      assert hao.hint =~ "woman"
      assert hao.etymology_type == "ideographic"

      assert [%{char: "女", pinyin: "nǚ"}, %{char: "子", pinyin: "zǐ"}] = hao.components
      assert Enum.any?(hao.components, &(&1.definitions |> Enum.join(" ") =~ "woman"))

      assert xiang.char == "像"
      assert xiang.pinyin == "xiàng"
      assert "to resemble" in xiang.definitions
      assert xiang.decomposition == "⿰亻象"
      assert xiang.radical == "亻"

      assert [%{char: "亻", pinyin: "rén"}, %{char: "象", pinyin: "xiàng"}] =
               xiang.components
    end

    test "falls back to CC-CEDICT for words without a dictionary entry" do
      seed_haoxiang_data()

      cards =
        WordBreakdown.build_cards(
          [%{surface: "好像", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|好像|" => card} = cards
      assert card.pinyin == "hǎo xiàng"
      assert card.definitions == ["to seem", "to be like"]
      assert [%{char: "好", pinyin: "hǎo"}, %{char: "像", pinyin: "xiàng"}] = card.chars
    end

    test "prefers provided token pinyin, definition, and HSK level over CC-CEDICT" do
      seed_haoxiang_data()

      cards =
        WordBreakdown.build_cards(
          [
            %{
              surface: "好像",
              pinyin: "token-reading",
              definitions: ["token definition"],
              hsk_level: 1,
              entry_id: 7
            }
          ],
          "zh"
        )

      assert %{"e7|好像|token-reading" => card} = cards
      assert card.pinyin == "token-reading"
      assert card.definitions == ["token definition"]
      assert card.hsk_level == 1
    end

    test "uses the token reading to pick the right CC-CEDICT polyphone definitions" do
      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk", "to go"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "行", pinyin: "háng", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|行|háng" => card} = cards
      assert card.definitions == ["row", "line"]
      assert [%{char: "行", pinyin: "háng", definitions: ["row", "line"]}] = card.chars
    end

    test "segments concatenated pinyin and picks the matching character reading" do
      cedict_entry_fixture(%{
        traditional: "銀行",
        simplified: "银行",
        pinyin: "yínháng",
        pinyin_numbered: "yin2hang2",
        definitions: ["bank"]
      })

      cedict_entry_fixture(%{
        traditional: "銀",
        simplified: "银",
        pinyin: "yín",
        pinyin_numbered: "yin2",
        definitions: ["silver"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "银行", pinyin: "yínháng", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|银行|yínháng" => card} = cards
      assert card.definitions == ["bank"]
      assert [yin, hang] = card.chars
      assert yin.char == "银"
      assert yin.pinyin == "yín"
      assert hang.char == "行"
      assert hang.pinyin == "háng"
      assert hang.definitions == ["row", "line"]
    end

    test "resolves ambiguous syllable boundaries using character readings" do
      for {char, pinyin, numbered, defs} <- [
            {"可", "kě", "ke3", ["can"]},
            {"能", "néng", "neng2", ["can; able"]},
            {"西", "xī", "xi1", ["west"]},
            {"南", "nán", "nan2", ["south"]},
            {"别", "bié", "bie2", ["other"]},
            {"人", "rén", "ren2", ["person"]}
          ] do
        cedict_entry_fixture(%{
          traditional: char,
          simplified: char,
          pinyin: pinyin,
          pinyin_numbered: numbered,
          definitions: defs
        })
      end

      cards =
        WordBreakdown.build_cards(
          [
            %{surface: "可能", pinyin: "kěnéng", definitions: [], hsk_level: nil, entry_id: nil},
            %{surface: "西南", pinyin: "xīnán", definitions: [], hsk_level: nil, entry_id: nil},
            %{surface: "别人", pinyin: "biérén", definitions: [], hsk_level: nil, entry_id: nil}
          ],
          "zh"
        )

      assert %{"s|可能|kěnéng" => %{chars: [ke, neng]}} = cards
      assert {ke.char, ke.pinyin, ke.definitions} == {"可", "kě", ["can"]}
      assert {neng.char, neng.pinyin, neng.definitions} == {"能", "néng", ["can; able"]}

      assert %{"s|西南|xīnán" => %{chars: [xi, nan]}} = cards
      assert {xi.char, xi.pinyin, xi.definitions} == {"西", "xī", ["west"]}
      assert {nan.char, nan.pinyin, nan.definitions} == {"南", "nán", ["south"]}

      assert %{"s|别人|biérén" => %{chars: [bie, ren]}} = cards
      assert {bie.char, bie.pinyin, bie.definitions} == {"别", "bié", ["other"]}
      assert {ren.char, ren.pinyin, ren.definitions} == {"人", "rén", ["person"]}
    end

    test "keeps independent er syllables when fallback alignment is used" do
      cards =
        WordBreakdown.build_cards(
          [%{surface: "而且", pinyin: "érqiě", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|而且|érqiě" => %{chars: [er, qie]}} = cards
      assert er.pinyin == "ér"
      assert qie.pinyin == "qiě"
    end

    test "exposes dictionary candidate dependency ids even when CC-CEDICT supplies content" do
      entry =
        dictionary_entry_fixture(%{
          simplified: "好",
          pinyin: "",
          definitions: [],
          hsk_level: 3
        })

      cedict_entry_fixture(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["cedict good"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "好", pinyin: "hǎo", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|好|hǎo" => %{chars: [hao]}} = cards
      assert hao.definitions == ["cedict good"]
      assert hao.hsk_level == nil
      assert hao.entry_id == nil
      assert hao.dependency_ids == [entry.id]
    end

    test "matches blank-pinyin character fallback definitions to the selected dictionary reading" do
      dictionary_entry_fixture(%{
        simplified: "行",
        pinyin: "xíng",
        definitions: [],
        hsk_level: 1
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "行行", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|行行|" => %{chars: [first, second]}} = cards

      for char <- [first, second] do
        assert char.char == "行"
        assert char.pinyin == "xíng"
        assert char.definitions == ["to walk"]
        assert char.hsk_level == 1
      end
    end

    test "keeps component pinyin and fallback definitions on the same reading" do
      dictionary_entry_fixture(%{
        simplified: "行",
        pinyin: "xíng",
        definitions: [],
        hsk_level: 1
      })

      # Insert the other reading first so a reading-free fallback would pick it.
      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "街", pinyin: "jiē", definitions: ["street"], hsk_level: 2, entry_id: nil}],
          "zh"
        )

      assert %{"s|街|jiē" => %{chars: [jie]}} = cards
      component = Enum.find(jie.components, &(&1.char == "行"))

      assert component.pinyin == "xíng"
      assert component.definitions == ["to walk"]
    end

    test "uses suffixless lookup readings for erhua while preserving display readings" do
      # Insert the wrong-tone entry first so a bad lookup would pick kōng.
      dictionary_entry_fixture(%{
        simplified: "空",
        pinyin: "kōng",
        definitions: ["empty; air; sky"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        simplified: "空",
        pinyin: "kòng",
        definitions: ["empty; vacant"],
        hsk_level: 4
      })

      cedict_entry_fixture(%{
        traditional: "空",
        simplified: "空",
        pinyin: "kōng",
        pinyin_numbered: "kong1",
        definitions: ["empty; air; sky"]
      })

      cedict_entry_fixture(%{
        traditional: "空",
        simplified: "空",
        pinyin: "kòng",
        pinyin_numbered: "kong4",
        definitions: ["empty; vacant"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "空儿", pinyin: "kòngr", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|空儿|kòngr" => %{chars: [kong, er]}} = cards
      assert kong.char == "空"
      assert kong.pinyin == "kòngr"
      assert kong.definitions == ["empty; vacant"]
      assert kong.hsk_level == 4
      assert er.pinyin == "r"
    end

    test "prefers an exact CC-CEDICT reading over a dictionary entry with a different syllable" do
      dictionary_entry_fixture(%{
        simplified: "乐",
        pinyin: "lè",
        definitions: ["happy; cheerful"],
        hsk_level: 3
      })

      cedict_entry_fixture(%{
        traditional: "樂",
        simplified: "乐",
        pinyin: "yuè",
        pinyin_numbered: "yue4",
        definitions: ["music"]
      })

      cedict_entry_fixture(%{
        traditional: "樂",
        simplified: "乐",
        pinyin: "lè",
        pinyin_numbered: "le4",
        definitions: ["happy; cheerful"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "音乐", pinyin: "yīnyuè", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|音乐|yīnyuè" => %{chars: [_yin, yue]}} = cards
      assert yue.pinyin == "yuè"
      assert yue.definitions == ["music"]
      assert yue.hsk_level == nil
    end

    test "prefers an exact CC-CEDICT reading over a differently toned dictionary entry" do
      dictionary_entry_fixture(%{
        simplified: "假",
        pinyin: "jiǎ",
        definitions: ["fake"],
        hsk_level: 2
      })

      cedict_entry_fixture(%{
        traditional: "假",
        simplified: "假",
        pinyin: "jià",
        pinyin_numbered: "jia4",
        definitions: ["holiday"]
      })

      cedict_entry_fixture(%{
        traditional: "假",
        simplified: "假",
        pinyin: "jiǎ",
        pinyin_numbered: "jia3",
        definitions: ["fake"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "假期", pinyin: "jiàqī", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|假期|jiàqī" => %{chars: [jia, _qi]}} = cards
      assert jia.pinyin == "jià"
      assert jia.definitions == ["holiday"]
      assert jia.hsk_level == nil
    end

    test "keeps neutral-tone dictionary character fallback for 东西/dōngxi" do
      dictionary_entry_fixture(%{
        simplified: "西",
        pinyin: "xī",
        definitions: ["west"],
        hsk_level: 1
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "东西", pinyin: "dōngxi", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|东西|dōngxi" => %{chars: [_dong, xi]}} = cards
      assert xi.pinyin == "xi"
      assert xi.definitions == ["west"]
      assert xi.hsk_level == 1
    end

    test "selects tone-distinct dictionary character readings for words like 爱好/àihào" do
      dictionary_entry_fixture(%{
        simplified: "好",
        pinyin: "hǎo",
        definitions: ["good"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        simplified: "好",
        pinyin: "hào",
        definitions: ["to be fond of"],
        hsk_level: 4
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "爱好", pinyin: "àihào", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|爱好|àihào" => %{chars: [_ai, hao]}} = cards
      assert hao.char == "好"
      assert hao.pinyin == "hào"
      assert hao.definitions == ["to be fond of"]
      assert hao.hsk_level == 4
    end

    test "prepares character lookups from the resolved fallback word reading" do
      cedict_entry_fixture(%{
        traditional: "湖泊",
        simplified: "湖泊",
        pinyin: "hú pō",
        pinyin_numbered: "hu2 po1",
        definitions: ["lakes"]
      })

      # Insert bó first so it would win the untagged default lookup by id.
      cedict_entry_fixture(%{
        traditional: "泊",
        simplified: "泊",
        pinyin: "bó",
        pinyin_numbered: "bo2",
        definitions: ["to moor"]
      })

      cedict_entry_fixture(%{
        traditional: "泊",
        simplified: "泊",
        pinyin: "pō",
        pinyin_numbered: "po1",
        definitions: ["lake"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "湖泊", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|湖泊|" => card} = cards
      assert card.pinyin == "hú pō"
      assert card.definitions == ["lakes"]
      assert [_hu, po] = card.chars
      assert po.pinyin == "pō"
      assert po.definitions == ["lake"]
    end

    test "keeps same-surface cards separate by reading and selects matching dictionary characters" do
      dictionary_entry_fixture(%{
        simplified: "行",
        pinyin: "xíng",
        definitions: ["to walk"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        simplified: "行",
        pinyin: "háng",
        definitions: ["row", "line"],
        hsk_level: 5
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "xíng",
        pinyin_numbered: "xing2",
        definitions: ["to walk"]
      })

      cedict_entry_fixture(%{
        traditional: "行",
        simplified: "行",
        pinyin: "háng",
        pinyin_numbered: "hang2",
        definitions: ["row", "line"]
      })

      cards =
        WordBreakdown.build_cards(
          [
            %{surface: "行", pinyin: "xíng", definitions: [], hsk_level: nil, entry_id: 1},
            %{surface: "行", pinyin: "háng", definitions: [], hsk_level: nil, entry_id: 2}
          ],
          "zh"
        )

      assert %{
               "e1|行|xíng" => %{
                 definitions: ["to walk"],
                 chars: [%{pinyin: "xíng", definitions: ["to walk"], hsk_level: 1}]
               },
               "e2|行|háng" => %{
                 definitions: ["row", "line"],
                 chars: [%{pinyin: "háng", definitions: ["row", "line"], hsk_level: 5}]
               }
             } = cards
    end

    test "handles missing entries, punctuation, and duplicates without crashing" do
      cards =
        WordBreakdown.build_cards(
          [
            %{surface: "未知", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil},
            %{surface: "未知", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil},
            %{surface: "！", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil}
          ],
          "zh"
        )

      assert map_size(cards) == 2
      assert %{definitions: [], chars: [wu, zhi]} = cards["s|未知|"]
      assert wu.char == "未"
      assert zhi.char == "知"
      assert %{chars: []} = cards["s|！|"]
    end

    test "returns no character breakdown for non-Chinese languages" do
      cards =
        WordBreakdown.build_cards(
          [
            %{
              surface: "привет",
              pinyin: "",
              definitions: ["hello"],
              hsk_level: 1,
              entry_id: 9,
              lemma: "привет"
            }
          ],
          "ru"
        )

      assert %{"e9|привет|" => card} = cards
      assert card.language == "ru"
      assert card.lemma == "привет"
      assert card.definitions == ["hello"]
      assert card.chars == []
    end

    test "keys cards by entry id and surface so shared entries keep distinct surfaces" do
      cards =
        WordBreakdown.build_cards(
          [
            %{
              surface: "привет",
              pinyin: "",
              definitions: ["hello"],
              hsk_level: 1,
              entry_id: 5
            },
            %{
              surface: "привета",
              pinyin: "",
              definitions: ["hello"],
              hsk_level: 1,
              entry_id: 5
            }
          ],
          "ru"
        )

      assert %{"e5|привет|" => %{surface: "привет"}, "e5|привета|" => %{surface: "привета"}} =
               cards
    end

    test "prefers single-character dictionary entries and picks the best duplicate" do
      # Lower HSK level wins even when inserted later.
      dictionary_entry_fixture(%{
        simplified: "好",
        pinyin: "hào",
        definitions: ["to like"],
        hsk_level: 5
      })

      dictionary_entry_fixture(%{
        simplified: "好",
        pinyin: "hǎo",
        definitions: ["dictionary good"],
        hsk_level: 1
      })

      cedict_entry_fixture(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["cedict good"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "好", pinyin: "hǎo", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|好|hǎo" => %{chars: [hao]}} = cards
      assert hao.definitions == ["dictionary good"]
      assert hao.hsk_level == 1
    end

    test "uses dictionary char readings when word pinyin is missing and cedict fallback for empty char glosses" do
      dictionary_entry_fixture(%{
        simplified: "你",
        pinyin: "nǐ",
        definitions: ["you"],
        hsk_level: 1
      })

      dictionary_entry_fixture(%{
        simplified: "好",
        pinyin: "hǎo",
        definitions: [],
        hsk_level: 1
      })

      cedict_entry_fixture(%{
        traditional: "好",
        simplified: "好",
        pinyin: "hǎo",
        pinyin_numbered: "hao3",
        definitions: ["cedict good"]
      })

      cards =
        WordBreakdown.build_cards(
          [%{surface: "你好", pinyin: "", definitions: [], hsk_level: nil, entry_id: nil}],
          "zh"
        )

      assert %{"s|你好|" => %{pinyin: "", chars: [ni, hao]}} = cards
      assert ni.pinyin == "nǐ"
      assert ni.definitions == ["you"]
      assert hao.pinyin == "hǎo"
      assert hao.definitions == ["cedict good"]
      assert hao.hsk_level == 1
    end

    test "empty input returns an empty map" do
      assert WordBreakdown.build_cards([], "zh") == %{}
      assert WordBreakdown.build_cards([%{surface: ""}], "zh") == %{}
    end
  end

  describe "card_key/2" do
    test "keys dictionary entries and raw surfaces distinctly" do
      assert WordBreakdown.card_key(12, "你好") == "e12|你好|"
      assert WordBreakdown.card_key(12, " 你好 ", " nǐ hǎo ") == "e12|你好|nǐ hǎo"
      assert WordBreakdown.card_key(nil, "你好") == "s|你好|"
      assert WordBreakdown.card_key(nil, nil) == "s||"
    end
  end
end
