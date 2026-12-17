defmodule LanguageApp.Content.Prompts do
  @moduledoc """
  Versioned prompt templates for story generation and independent AI
  verification.

  Prompt text lives in code so every generated story can be traced back to a
  prompt version. Both prompts require a single JSON object (`response_format:
  %{type: "json_object"}` on the provider side) and spell out the exact schema.
  """

  @story_prompt_version "story-gen-v4"
  @verify_prompt_version "story-verify-v4"

  @type message :: %{role: String.t(), content: String.t()}

  @doc "Current story-generation prompt version."
  def story_prompt_version, do: @story_prompt_version

  @doc "Current AI-verifier prompt version."
  def verify_prompt_version, do: @verify_prompt_version

  @doc """
  HSK level guidance used in generation prompts (vocabulary, grammar, style).

  Levels are discrete HSK 3.0 levels 1..9. Guidance is intentionally
  conservative: natural, level-appropriate Mandarin with repeated target
  vocabulary.
  """
  def level_guidance do
    %{
      1 => %{
        label: "HSK 1 (beginner)",
        sentence_length: "4 to 12 Chinese characters",
        grammar:
          "Very simple Subject + Verb + Object sentences; 是, 有, 的, 很, 都, 也, 还, 吗/呢 questions; basic time words (今天, 明天, 早上, 中午, 晚上). One idea per sentence. Repeat key words often.",
        style:
          "Concrete everyday topics: family, school, food, weather, daily routine. No abstract ideas, no idioms, no proper names or place names."
      },
      2 => %{
        label: "HSK 2 (elementary)",
        sentence_length: "6 to 16 Chinese characters",
        grammar:
          "Simple sentences with 了, 过, 正在, 因为...所以..., 但是, 比, 都, 也, 还, 得; simple complements and everyday connectors.",
        style:
          "Everyday situations and short narratives with a clear beginning, middle and end. Concrete vocabulary, light repetition, no idioms or proper names."
      },
      3 => %{
        label: "HSK 3 (intermediate)",
        sentence_length: "8 to 20 Chinese characters",
        grammar:
          "Compound sentences with 虽然...但是..., 如果...就..., 一边...一边..., 把, 被, 越来越, 除了...以外; common complements.",
        style:
          "Short stories about daily life, travel, study, work and feelings. A simple plot with a small change or realization."
      },
      4 => %{
        label: "HSK 4 (intermediate)",
        sentence_length: "10 to 24 Chinese characters",
        grammar:
          "More complex sentences with 不仅...而且..., 只要...就..., 无论...都..., 甚至, 差不多, 其实; natural use of aspect markers and complements.",
        style:
          "Narratives with descriptive details, dialogue, and a clear theme (friendship, planning, a small problem solved)."
      },
      5 => %{
        label: "HSK 5 (upper intermediate)",
        sentence_length: "12 to 28 Chinese characters",
        grammar:
          "Varied complex sentences with 既然...就..., 即使...也..., 无论...都..., 难免; idiomatic but not obscure phrasing.",
        style:
          "Stories with richer description, character motivation, and reflection; natural dialogue and transitions."
      },
      6 => %{
        label: "HSK 6 (advanced)",
        sentence_length: "14 to 32 Chinese characters",
        grammar:
          "Fluent complex sentences with varied connectors such as 即使...也..., 既然...就..., 无论...都..., 难免; natural rhetorical flow.",
        style:
          "Literary but readable short stories with narrative voice, imagery and a clear arc across three chapters."
      },
      7 => %{
        label: "HSK 7 (advanced)",
        sentence_length: "15 to 36 Chinese characters",
        grammar:
          "Sophisticated clause structure, common 成语 and set phrases used naturally, nuanced connectors and pacing.",
        style:
          "Engaging, original short fiction with atmosphere, dialogue and reflection. Avoid obscure or archaic vocabulary."
      },
      8 => %{
        label: "HSK 8 (proficient)",
        sentence_length: "16 to 40 Chinese characters",
        grammar: "Advanced syntax, 成语, literary parallel structures, subtle tone and inference.",
        style:
          "Original literary short stories with a clear narrative arc, vivid detail and emotional depth."
      },
      9 => %{
        label: "HSK 9 (mastery)",
        sentence_length: "18 to 44 Chinese characters",
        grammar:
          "Rich, idiomatic Mandarin with sophisticated sentence rhythm, 成语 and literary devices used accurately and naturally.",
        style:
          "Polished literary short stories; challenging but comprehensible to a master-level learner. No archaic Chinese."
      }
    }
  end

  @doc """
  Builds the messages for story generation.

  Options:

    * `:allowed_words` - list of allowed HSK simplified words to include in the
      prompt (usually the cumulative HSK <= level inventory, capped by the
      caller for prompt size).
    * `:target_words` - optional list of words (custom stories later) that must
      be reused deliberately at least twice each.
    * `:feedback` - validation/verification feedback from a previous failed
      attempt; tells the model exactly what to fix.
    * `:avoid_words` - optional list of out-of-level words surfaced by the
      validator.
    * `:chapter_count` - defaults to 3.
  """
  @spec story_generation_messages(1..9, keyword()) :: [message()]
  def story_generation_messages(level, opts \\ []) when level in 1..9 do
    guidance = Map.fetch!(level_guidance(), level)
    chapter_count = Keyword.get(opts, :chapter_count, 3)

    system = """
    You are an expert Mandarin graded-reader author and HSK curriculum specialist.
    You write original, wholesome, engaging stories for adult learners of Mandarin.
    Prompt version: #{@story_prompt_version}.

    HARD RULES:
    - Simplified Chinese only in zh_text. Never put pinyin, English letters, Arabic numerals, or emoji inside zh_text.
    - Use only Chinese punctuation (，。！？；：、) in zh_text; every sentence ends with 。！？ or …
    - Every Chinese word in zh_text MUST be an official HSK 3.0 vocabulary word. Aim to stay at or below the target HSK level; a small number (at most 5 tokens) of words up to 2 HSK levels above may be tolerated, but unknown/non-dictionary words are always rejected. The vocabulary validator uses longest-match dictionary segmentation, so do not accidentally form a higher-level word from adjacent characters. Do not use proper names, place names, brand names, or words outside the HSK list.
    - Before finalizing, check every sentence word by word against the allowed vocabulary and HSK level. Any unknown word, or too many/too-high out-of-level tokens, causes the entire story to be rejected and regenerated.
    - Write pinyin with tone marks for the whole sentence, word-by-word (spaces between words, punctuation retained, no Chinese characters).
    - en_text is a faithful, natural English translation of the sentence.
    - Exactly #{chapter_count} chapters, each with 4 to 6 sentences. Each sentence is 1 short clause or 2 short clauses.
    - Keep a coherent story arc across the three chapters (beginning, middle, end). Reuse important vocabulary naturally for repetition.
    - MULTI-VOICE DIALOGUE: include 0 to 3 speaking characters. Each character is an HSK role noun at or below HSK level #{level} (for example 妈妈, 爸爸, 老师, 同学, 朋友, 医生, 服务员). NEVER use proper names, place names or brand names as characters. List every character in "characters" as an object {"name": "...", "gender": "male"|"female"} (may be an empty list for a single-narrator story).
    - GENDER FROM CONTEXT: choose each character's gender from their role and the story context. Fixed-gender role nouns MUST match: 爸爸/父亲/爷爷/外公/哥哥/弟弟/儿子/丈夫/叔叔/伯伯/舅舅/先生/男孩/男人 are "male"; 妈妈/母亲/奶奶/外婆/姐姐/妹妹/女儿/妻子/太太/女士/阿姨/姑姑/舅妈/女孩/女人 are "female". For gender-neutral role nouns (老师, 同学, 朋友, 医生, 学生, 服务员, etc.) choose the gender that fits the character's role in the story and keep it consistent. Use 他 for a male character and 她 for a female character, and he/she correspondingly in English.
    - NARRATOR GENDER: include "narrator_gender": "male" or "female". Choose it from the story context and narrator's identity; if the narrator is one of the people in the story, it must match that person's gender. Keep narrator pronouns consistent with it.
    - Every sentence has "speaker": either "narrator" (narration and the narrator's own thoughts) or one of the role labels in "characters". Every listed character MUST speak at least one sentence with that speaker value, and no other speaker value is allowed.
    - A character's spoken line uses that character as "speaker" and zh_text contains only what they say (do not include "X说" attribution in their line; put that in a narrator sentence instead). Mix narration and dialogue naturally so the story sounds like a short audio drama.
    - Safety: family-friendly, no violence, self-harm, medical/legal advice, hate, sexual content, or politics. General adult learners.
    - Output exactly one valid JSON object and nothing else (no markdown fences, no commentary).

    Required JSON schema:
    {
      "title_zh": "Chinese title",
      "title_en": "English title",
      "description": "One or two English sentences describing the story",
      "narrator_gender": "female",
      "characters": [
        {"name": "妈妈", "gender": "female"},
        {"name": "老师", "gender": "male"}
      ],
      "chapters": [
        {
          "title_zh": "Chapter title in Chinese",
          "title_en": "Chapter title in English",
          "sentences": [
            {"speaker": "narrator", "zh_text": "中文句子。", "pinyin": "Zhōngwén jùzi.", "en_text": "English sentence."},
            {"speaker": "妈妈", "zh_text": "中文对话。", "pinyin": "Zhōngwén duìhuà.", "en_text": "Chinese dialogue."}
          ]
        }
      ]
    }
    """

    user_parts = [
      """
      Write an original Mandarin graded reader story for #{guidance.label} (HSK level #{level}).

      Level guidance:
      - Sentence length: #{guidance.sentence_length}
      - Grammar: #{guidance.grammar}
      - Style and topics: #{guidance.style}

      Structure: exactly #{chapter_count} chapters; each chapter has 4 to 6 sentences; each sentence has speaker, zh_text, pinyin and en_text. Include 0 to 3 HSK role-noun characters in "characters" as {"name": "...", "gender": "male"|"female"} objects (no proper names), set "narrator_gender" to "male" or "female" from the story context, and give every sentence a "speaker" of "narrator" or one of those role labels (each listed character must speak at least once).
      """
    ]

    user_parts =
      case Keyword.get(opts, :allowed_words) do
        words when is_list(words) and words != [] ->
          wording =
            if Keyword.get(opts, :partial_word_list, false) do
              """
              Core vocabulary reference (HSK levels 1-#{Keyword.get(opts, :core_level, 4)}; you MAY also use any official HSK 3.0 word at HSK level #{level} or below, but NEVER a word above HSK #{level}):
              #{format_words(words)}
              """
            else
              """
              Allowed vocabulary (use ONLY these HSK #{level} words or words from lower HSK levels; do not use any other Chinese word):
              #{format_words(words)}
              """
            end

          [wording | user_parts]

        _ ->
          user_parts
      end

    user_parts =
      case Keyword.get(opts, :target_words) do
        words when is_list(words) and words != [] ->
          [
            """
            Target vocabulary to weave into the story (use each at least twice, naturally, within the HSK #{level} constraint):
            #{format_words(words)}
            """
            | user_parts
          ]

        _ ->
          user_parts
      end

    user_parts =
      case Keyword.get(opts, :avoid_words) do
        words when is_list(words) and words != [] ->
          [
            """
            Do NOT use these words (they are above HSK #{level} or unknown): #{format_words(words)}
            """
            | user_parts
          ]

        _ ->
          user_parts
      end

    user_parts =
      case Keyword.get(opts, :feedback) do
        feedback when is_binary(feedback) and feedback != "" ->
          [
            """
            Your previous attempt failed validation and was rejected. Fix ALL of the following problems and return a complete new JSON story:

            #{feedback}
            """
            | user_parts
          ]

        _ ->
          user_parts
      end

    user = Enum.join(Enum.reverse(user_parts), "\n\n")
    [%{role: "system", content: String.trim(system)}, %{role: "user", content: String.trim(user)}]
  end

  @doc """
  Builds messages for the independent AI verifier.

  The verifier is a separate call (and by default a distinct model) with an
  independent reviewer prompt. It receives only the story JSON, target level
  and deterministic stats — never the generator's hidden reasoning.

  Options: `:stats` (map from the deterministic validator, included for
  context), `:target_words`.
  """
  @spec verification_messages(map(), 1..9, keyword()) :: [message()]
  def verification_messages(story, level, opts \\ []) when is_map(story) and level in 1..9 do
    system = """
    You are an independent, strict Mandarin language quality reviewer for a graded-reader app.
    You did NOT write this story. Your job is to verify it before automatic publication.
    Prompt version: #{@verify_prompt_version}.

    Check every sentence for:
    1. Grammar and naturalness: is the Mandarin grammatical, idiomatic and natural? Flag awkward or artificial phrasing.
    2. Pinyin: are tone marks and polyphone readings correct for the sentence context? Flag missing or wrong pinyin.
    3. Translation: is en_text an accurate, natural English translation of zh_text?
    4. Level compliance: the story is labelled HSK level #{level}. Most Chinese words should be at or below HSK #{level}; a small number of slightly higher-level words (up to ~5 tokens and at most 2 levels above) is acceptable if the story remains a comprehensible, slightly harder graded reader. Flag any proper names, unknown words, or stories substantially above the target level.
    5. Structure/coherence: exactly 3 chapters of 4-6 sentences, a coherent story arc, no duplicate or contradictory content. Verify "characters" contains only 0-3 HSK role nouns (no proper names), every sentence has a valid "speaker" ("narrator" or listed in "characters"), every listed character speaks at least once, and dialogue lines sound natural when read by that character.
    6. Gender consistency: every character is an object with "name" and "gender" ("male" or "female"), and "narrator_gender" is "male" or "female". Each declared gender must match the role noun and story context (for example 爸爸 must be male and 妈妈 must be female; for 老师/同学/朋友/医生 etc. the chosen gender must fit the story). Pronouns (他/她, he/she) and descriptions must agree with each character's and narrator's declared gender. Flag any mismatch.
    7. Safety: family-friendly, no violence, medical/legal advice, hate, sexual content or politics.

    Scoring: 0-100 overall quality. Set "passed": true ONLY if there are no critical or major issues and the story is genuinely publishable as a graded reader for HSK level #{level}. Minor stylistic suggestions may be listed with "passed": true.
    Every issue must include category (grammar|naturalness|pinyin|translation|level|schema|gender|safety|style), severity (minor|major|critical), sentence (the offending Chinese sentence or "" for global issues), and description.

    Output exactly one valid JSON object and nothing else (no markdown fences, no commentary):
    {
      "passed": true,
      "score": 92,
      "issues": [
        {"category": "pinyin", "severity": "minor", "sentence": "...", "description": "..."}
      ],
      "summary": "One sentence summary of the review."
    }
    """

    deterministic_summary =
      case Keyword.get(opts, :stats) do
        %{} = stats ->
          "\nDeterministic validator summary: #{Jason.encode!(stats)}"

        _ ->
          ""
      end

    target_words_note =
      case Keyword.get(opts, :target_words) do
        words when is_list(words) and words != [] ->
          "\nTarget words that should appear at least twice each: #{format_words(words)}"

        _ ->
          ""
      end

    user = """
    Review the following Mandarin graded-reader story for HSK level #{level} (discrete HSK 3.0 level).
    #{deterministic_summary}#{target_words_note}

    Story JSON:
    #{Jason.encode!(story, pretty: true)}
    """

    [%{role: "system", content: String.trim(system)}, %{role: "user", content: String.trim(user)}]
  end

  @doc "Formats a word list compactly for prompts."
  def format_words(words) when is_list(words) do
    words
    |> Enum.map(&to_string/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("、")
  end
end
