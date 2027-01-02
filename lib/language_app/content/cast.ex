defmodule LanguageApp.Content.Cast do
  @moduledoc """
  Story cast and per-speaker voice assignment for multi-voice narration.

  Cast shape (stored on `stories.cast` and in manifest records):

      %{
        "characters" => ["妈妈", "老师"],
        "genders" => %{"narrator" => "female", "妈妈" => "female", "老师" => "male"},
        "voices" => %{
          "narrator" => "zh-CN-XiaoxiaoNeural",
          "妈妈" => "zh-CN-XiaoyiNeural",
          "老师" => "zh-CN-YunxiNeural"
        }
      }

  `"narrator"` is always implicit and never listed in `"characters"`.
  `"genders"` records each speaker's gender (male/female) selected from the
  story context; it is optional for legacy casts, where fixed-gender role
  nouns (妈妈, 爸爸, 爷爷, 奶奶, ...) are inferred automatically.

  Characters are HSK role nouns (no proper names) validated by
  `LanguageApp.Content.Validator`.

  Voice assignment rules:

    * Explicit pinned voice (`opts[:voice]`) or non-blank
      `AZURE_SPEECH_VOICE` (when no `:main_voice` is given) is used for every
      speaker (legacy single-voice behavior).
    * `opts[:main_voice]` assigns the narrator's voice and picks gender-aware
      character voices (female roles -> female voices, male roles -> male
      voices, neutral roles from the remaining pool).
    * Existing voice assignments for speakers in the cast are preserved when
      they match the speaker's gender, so regenerating audio for a story keeps
      each character's voice. Wrong-gender legacy assignments are corrected.
    * Missing speakers get distinct voices from the matching-gender pool in
      `Speech.voices/1`; ambiguous genders fall back to any unused voice.
  """

  alias LanguageApp.Content.Speech

  @narrator "narrator"
  @max_characters 3

  @male_roles ~w(
    爸爸 父亲 祖父 爷爷 外公 姥爷 外祖父 哥哥 弟弟 儿子 丈夫 先生
    叔叔 伯伯 舅舅 男孩 男生 男人 男子 男朋友 小伙子 男同学 男老师
    老爸 老爹 新郎
    padre papá abuelo hermano hijo tío primo amigo novio chico niño hombre
    profesor doctor señor
    père papa grand-père arrière-grand-père frère fils mari oncle cousin ami
    copain voisin professeur étudiant garçon homme monsieur docteur serveur
  )

  @female_roles ~w(
    妈妈 母亲 祖母 奶奶 外婆 姥姥 外祖母 姐姐 妹妹 女儿 妻子 太太
    夫人 女士 阿姨 姑姑 舅妈 女孩 女生 女人 女子 女朋友 老妈 大娘
    大婶 新娘
    madre mamá abuela hermana hija tía prima amiga novia chica niña mujer
    profesora doctora señora
    mère maman grand-mère arrière-grand-mère sœur fille épouse femme tante
    cousine amie copine voisine professeure étudiante dame madame docteure
    serveuse
  )

  @type t :: %{String.t() => term()}

  @doc "Speaker label used for narration."
  def narrator, do: @narrator

  @doc "Maximum number of speaking characters per story (plus narrator)."
  def max_characters, do: @max_characters

  @doc """
  Estimated gender for a character role noun as an atom (`:female`, `:male`,
  or `:neutral` when the role does not imply a gender).
  """
  @spec role_gender(String.t() | term()) :: :female | :male | :neutral
  def role_gender(role) do
    case gender_for_role(role) do
      "female" -> :female
      "male" -> :male
      _ -> :neutral
    end
  end

  @doc "Normalizes any cast-ish value into a cast map."
  @spec normalize(term()) :: %{String.t() => term()}
  def normalize(%{} = cast) do
    {characters, character_genders} =
      cast
      |> Map.get("characters", Map.get(cast, :characters, []))
      |> normalize_characters()

    explicit_genders =
      cast
      |> Map.get("genders", Map.get(cast, :genders, %{}))
      |> normalize_genders()

    narrator_gender =
      cast
      |> Map.get("narrator_gender", Map.get(cast, :narrator_gender))
      |> normalize_gender_string()

    genders =
      character_genders
      |> Map.merge(explicit_genders)
      |> maybe_put_narrator_gender(narrator_gender)

    voices =
      cast
      |> Map.get("voices", Map.get(cast, :voices, %{}))
      |> case do
        %{} = map ->
          Map.new(map, fn {speaker, voice} -> {to_string(speaker), voice} end)

        _ ->
          %{}
      end

    base = %{"characters" => characters, "voices" => voices}

    if map_size(genders) > 0, do: Map.put(base, "genders", genders), else: base
  end

  def normalize(_), do: %{"characters" => [], "voices" => %{}}

  @doc "Returns the ordered list of characters in a cast/story record."
  @spec characters(map()) :: [String.t()]
  def characters(%{} = cast_or_story) do
    cast =
      case Map.get(cast_or_story, "cast") do
        nil -> cast_or_story
        value -> value
      end

    normalize(cast)["characters"]
  end

  def characters(_), do: []

  @doc """
  Returns character entries suitable for prompts/manifest JSON: each entry is
  `%{"name" => name, "gender" => "male" | "female"}` when the gender is known,
  otherwise the bare role-noun string (legacy casts).
  """
  @spec character_entries(map()) :: [String.t() | map()]
  def character_entries(%{} = cast_or_story) do
    cast =
      case Map.get(cast_or_story, "cast") do
        nil -> cast_or_story
        value -> value
      end

    cast = normalize(cast)

    Enum.map(cast["characters"], fn name ->
      case Map.get(cast["genders"] || %{}, name) || gender_for_role(name) do
        gender when is_binary(gender) -> %{"name" => name, "gender" => gender}
        _ -> name
      end
    end)
  end

  def character_entries(_), do: []

  @doc "Returns the list of speaker labels for a cast (narrator first)."
  @spec speakers(map()) :: [String.t()]
  def speakers(cast) do
    [@narrator | characters(cast)]
  end

  @doc """
  Returns the declared or role-inferred gender (`"male"` / `"female"`) for
  `speaker`, or nil when unknown.
  """
  @spec gender(map(), String.t() | nil) :: String.t() | nil
  def gender(cast, speaker) when is_binary(speaker) do
    cast = normalize(cast)
    Map.get(cast["genders"] || %{}, speaker) || gender_for_role(speaker)
  end

  def gender(_cast, _speaker), do: nil

  @doc """
  Returns the fixed gender (`"male"` / `"female"`) implied by a gendered role
  noun (妈妈, 爸爸, 爷爷, 奶奶, ...), or nil for gender-neutral roles.
  """
  @spec gender_for_role(term()) :: String.t() | nil
  def gender_for_role(role) when is_binary(role) do
    role = String.trim(role)

    cond do
      role in @male_roles -> "male"
      role in @female_roles -> "female"
      true -> nil
    end
  end

  def gender_for_role(_), do: nil

  @doc """
  Returns an updated cast with a complete voice map for every speaker.

  Existing voice assignments are preserved unless a voice is pinned via
  `opts[:voice]` / `AZURE_SPEECH_VOICE`, in which case every speaker uses that
  voice. `opts[:main_voice]` pins the narrator while assigning gender-aware
  character voices. Assignments that contradict a speaker's gender are
  replaced with a matching-gender voice.
  """
  @spec assign_voices(map(), keyword()) :: %{String.t() => term()}
  def assign_voices(cast, opts \\ []) do
    cast = normalize(cast)
    language = Keyword.get(opts, :language, "zh")
    needed = speakers(cast)
    existing = Map.take(cast["voices"], needed)

    voices =
      cond do
        pinned = explicit_pinned_voice(opts) ->
          Map.new(needed, fn speaker -> {speaker, pinned} end)

        main_voice = main_voice(opts) ->
          assign_with_main_voice(cast, needed, existing, main_voice, language)

        pinned = Speech.pinned_voice(opts) ->
          Map.new(needed, fn speaker -> {speaker, pinned} end)

        true ->
          assign_gender_aware(cast, needed, existing, language)
      end

    result = Map.put(cast, "voices", voices)
    if Map.has_key?(cast, "genders"), do: result, else: Map.delete(result, "genders")
  end

  defp assign_gender_aware(cast, needed, existing, language) do
    expected = Map.new(needed, fn speaker -> {speaker, gender(cast, speaker)} end)

    existing =
      Enum.reduce(existing, %{}, fn {speaker, voice}, acc ->
        if compatible_voice?(voice, Map.get(expected, speaker)) do
          Map.put(acc, speaker, voice)
        else
          acc
        end
      end)

    missing = Enum.reject(needed, &Map.has_key?(existing, &1))
    assigned = assign_missing(missing, expected, Map.values(existing), Speech.voices(language))

    Map.merge(existing, assigned)
  end

  defp assign_with_main_voice(cast, needed, existing, main_voice, language) do
    expected = Map.new(needed, fn speaker -> {speaker, gender(cast, speaker)} end)

    kept_characters =
      existing
      |> Enum.reject(fn {speaker, voice} -> speaker == @narrator or voice == main_voice end)
      |> Enum.reduce(%{}, fn {speaker, voice}, acc ->
        if compatible_voice?(voice, Map.get(expected, speaker)) do
          Map.put(acc, speaker, voice)
        else
          acc
        end
      end)

    missing =
      needed
      |> Enum.reject(&(&1 == @narrator or Map.has_key?(kept_characters, &1)))

    used_voices = [main_voice | Map.values(kept_characters)]
    assigned = assign_missing(missing, expected, used_voices, Speech.voices(language))

    kept_characters
    |> Map.merge(assigned)
    |> Map.put(@narrator, main_voice)
  end

  defp explicit_pinned_voice(opts) do
    case Keyword.get(opts, :voice) do
      voice when is_binary(voice) and voice != "" -> voice
      _ -> nil
    end
  end

  defp main_voice(opts) do
    case Keyword.get(opts, :main_voice) do
      voice when is_binary(voice) and voice != "" ->
        Speech.resolve_voice(voice, Keyword.get(opts, :language, "zh"))

      _ ->
        nil
    end
  end

  @doc "Voice for `speaker` from a cast, falling back to the narrator voice."
  @spec voice_for(map(), String.t() | nil) :: String.t() | nil
  def voice_for(cast, speaker) do
    cast = normalize(cast)
    voices = cast["voices"]
    voices[speaker] || voices[@narrator]
  end

  @doc "Whether `speaker` is a valid cast speaker (`\"narrator\"` or listed)."
  @spec member?(map(), term()) :: boolean()
  def member?(cast, speaker) when is_binary(speaker) do
    speaker == @narrator or speaker in characters(cast)
  end

  def member?(_cast, _speaker), do: false

  defp normalize_characters(list) when is_list(list) do
    {names, genders} =
      Enum.reduce(list, {[], %{}}, fn entry, {names_acc, genders_acc} ->
        case normalize_character_entry(entry) do
          nil ->
            {names_acc, genders_acc}

          {name, gender} when is_binary(name) and name != "" ->
            genders_acc =
              if is_binary(gender), do: Map.put(genders_acc, name, gender), else: genders_acc

            {names_acc ++ [name], genders_acc}

          _ ->
            {names_acc, genders_acc}
        end
      end)

    {names, genders}
  end

  defp normalize_characters(_), do: {[], %{}}

  defp normalize_character_entry(value) when is_binary(value) do
    {String.trim(value), nil}
  end

  defp normalize_character_entry(%{} = entry) do
    name =
      Map.get(entry, "name") || Map.get(entry, :name) ||
        Map.get(entry, "character") || Map.get(entry, :character) ||
        Map.get(entry, "role") || Map.get(entry, :role)

    raw_gender =
      Map.get(entry, "gender") || Map.get(entry, :gender)

    gender =
      case normalize_gender(raw_gender) do
        nil -> nil
        value -> Atom.to_string(value)
      end

    if is_binary(name), do: {String.trim(name), gender}, else: nil
  end

  defp normalize_character_entry(_), do: nil

  defp normalize_genders(%{} = genders) do
    Enum.reduce(genders, %{}, fn {speaker, gender}, acc ->
      with true <- is_binary(speaker) or is_atom(speaker),
           normalized when is_binary(normalized) <- normalize_gender_string(gender) do
        Map.put(acc, to_string(speaker), normalized)
      else
        _ -> acc
      end
    end)
  end

  defp normalize_genders(_), do: %{}

  defp maybe_put_narrator_gender(genders, gender) when is_binary(gender) do
    Map.put(genders, @narrator, gender)
  end

  defp maybe_put_narrator_gender(genders, _), do: genders

  @doc "Normalizes a gender value to `:male`, `:female`, or nil."
  @spec normalize_gender(term()) :: :male | :female | nil
  def normalize_gender(value) do
    Speech.normalize_gender(value)
  end

  defp normalize_gender_string(value) do
    case normalize_gender(value) do
      nil -> nil
      gender -> Atom.to_string(gender)
    end
  end

  defp compatible_voice?(voice, nil), do: is_binary(voice)

  defp compatible_voice?(voice, expected) do
    case Speech.voice_gender(voice) do
      nil -> true
      gender -> Atom.to_string(gender) == expected
    end
  end

  defp assign_missing([], _expected, _used, _pool), do: %{}

  defp assign_missing(missing, expected, used_voices, pool) do
    {assigned, _used} =
      Enum.reduce(missing, {%{}, MapSet.new(used_voices)}, fn speaker, {acc, used} ->
        gender = Map.get(expected, speaker)
        candidates = candidates_for(gender, pool, used)
        voice = Enum.random(candidates)
        {Map.put(acc, speaker, voice), MapSet.put(used, voice)}
      end)

    assigned
  end

  defp candidates_for(gender, pool, used) do
    case Speech.normalize_gender(gender) do
      nil ->
        unused_or_all(pool, used)

      normalized ->
        same_gender = Enum.filter(pool, &(Speech.voice_gender(&1) == normalized))
        available = Enum.reject(same_gender, &MapSet.member?(used, &1))

        cond do
          available != [] -> available
          same_gender != [] -> same_gender
          true -> unused_or_all(pool, used)
        end
    end
  end

  defp unused_or_all(pool, used) do
    available = Enum.reject(pool, &MapSet.member?(used, &1))
    if available == [], do: pool, else: available
  end
end
