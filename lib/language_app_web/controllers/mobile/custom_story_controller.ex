defmodule LanguageAppWeb.Mobile.CustomStoryController do
  @moduledoc """
  Bearer-authenticated custom-story endpoints: options, word-list validation,
  request create/list/show.
  """
  use LanguageAppWeb, :controller

  alias LanguageApp.Accounts
  alias LanguageApp.Content.{Speech, StoryLength}
  alias LanguageApp.CustomStories
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.CustomStories.Request
  alias LanguageApp.MobileAPI.WordListValidation
  alias LanguageAppWeb.Mobile.Params
  alias LanguageAppWeb.MobileJSON

  @max_tag_ids 50
  @max_tag_id 9_223_372_036_854_775_807

  @doc "GET /api/v1/custom/options"
  def options(conn, _params) do
    language = ContentIds.current_language()

    voices =
      Enum.map(Speech.voice_options(language), fn {label, voice} ->
        %{id: voice, label: label}
      end)

    conn
    |> put_status(:ok)
    |> json(%{
      voices: voices,
      max_story_tokens: %{
        min: StoryLength.min_tokens(),
        max: StoryLength.max_tokens(),
        default: StoryLength.default_tokens()
      },
      credit_cost_per_token: 1
    })
  end

  @doc "POST /api/v1/custom/word-list/validate"
  def validate_word_list(conn, params) when is_map(params) do
    conn
    |> put_status(:ok)
    |> json(WordListValidation.validate(params, language: ContentIds.current_language()))
  end

  def validate_word_list(conn, _params) do
    conn
    |> put_status(:ok)
    |> json(%{recognized: [], unrecognized: [], hsk_level_hint: nil})
  end

  @doc "POST /api/v1/custom/requests"
  def create(conn, params) when is_map(params) do
    user = conn.assigns.current_user

    case build_create_attrs(params) do
      {:ok, attrs} ->
        do_create(conn, user, attrs)

      {:error, fields} ->
        MobileJSON.validation_error(conn, fields)
    end
  end

  def create(conn, _params) do
    MobileJSON.error(conn, 400, "invalid_request", "Invalid request.")
  end

  defp do_create(conn, user, attrs) do
    case CustomStories.create_request(user.id, attrs) do
      {:ok, request} ->
        conn
        |> put_status(:created)
        |> json(%{request: MobileJSON.custom_request(request)})

      {:error, %Ecto.Changeset{} = changeset} ->
        MobileJSON.validation_error(conn, changeset)

      {:error, {:enqueue_failed, _reason}} ->
        MobileJSON.error(
          conn,
          500,
          "internal_server_error",
          "Could not queue your story. Please try again."
        )
    end
  end

  @doc "GET /api/v1/custom/requests?limit=10"
  def index(conn, params) do
    user = conn.assigns.current_user
    limit = parse_limit(Map.get(params, "limit"))

    language = ContentIds.current_language()

    requests =
      user.id
      |> CustomStories.list_user_requests(limit: limit, language: language)
      |> Enum.map(&MobileJSON.custom_request/1)

    credits =
      case Accounts.get_user(user.id) do
        %{credits: credits} when is_integer(credits) -> credits
        _ -> user.credits
      end

    conn
    |> put_status(:ok)
    |> json(%{requests: requests, credits: credits})
  end

  @doc "GET /api/v1/custom/requests/:id"
  def show(conn, %{"id" => id}) do
    user = conn.assigns.current_user

    case Params.parse_positive_int(id) do
      {:ok, request_id} ->
        case CustomStories.get_request(request_id) do
          %Request{} = request ->
            if request.user_id == user.id do
              conn
              |> put_status(:ok)
              |> json(%{request: MobileJSON.custom_request(request)})
            else
              MobileJSON.not_found(conn, "Custom story request not found.")
            end

          _ ->
            MobileJSON.not_found(conn, "Custom story request not found.")
        end

      :error ->
        MobileJSON.not_found(conn, "Custom story request not found.")
    end
  end

  def show(conn, _params) do
    MobileJSON.not_found(conn, "Custom story request not found.")
  end

  defp build_create_attrs(params) do
    with {:ok, normalized_params} <- validate_create_field_types(params) do
      attrs =
        Enum.reduce(
          ["kind", "format", "hsk_level", "max_story_tokens", "vocab_preference", "voice"],
          %{},
          fn key, acc ->
            if Map.has_key?(normalized_params, key),
              do: Map.put(acc, key, Map.get(normalized_params, key)),
              else: acc
          end
        )

      language = ContentIds.current_language()

      attrs =
        attrs
        |> Map.put("language_code", language)
        |> Map.put("title", normalize_optional_text(Map.get(params, "title")))
        |> Map.put("prompt", normalize_optional_text(Map.get(params, "prompt")))

      attrs =
        case fetch_tag_ids_param(params) do
          {:ok, tag_ids} -> Map.put(attrs, "tag_ids", tag_ids)
          :error -> attrs
        end

      attrs =
        cond do
          known_words_kind?(params) ->
            Map.put(attrs, "word_list", [])

          present_word_list_text?(params) ->
            Map.put(
              attrs,
              "word_list",
              CustomStories.parse_word_list(params["word_list_text"],
                language: ContentIds.current_language()
              )
            )

          present_word_list?(params) ->
            Map.put(
              attrs,
              "word_list",
              CustomStories.parse_word_list(params["word_list"],
                language: ContentIds.current_language()
              )
            )

          true ->
            attrs
        end

      {:ok, attrs}
    end
  end

  defp validate_create_field_types(params) do
    string_fields = ["kind", "format", "title", "prompt", "vocab_preference", "voice"]

    errors =
      Enum.reduce(string_fields, %{}, fn key, errors ->
        case Map.fetch(params, key) do
          {:ok, value} when not is_nil(value) and not is_binary(value) ->
            Map.put(errors, key, ["is invalid"])

          _ ->
            errors
        end
      end)

    errors =
      errors
      |> validate_word_list_field_type(params, "word_list_text")
      |> validate_word_list_field_type(params, "word_list")
      |> validate_tag_ids_field_type(params)

    with {:ok, normalized_params, errors} <- normalize_hsk_level(params, errors),
         {:ok, normalized_params, errors} <- normalize_max_story_tokens(normalized_params, errors) do
      if errors == %{}, do: {:ok, normalized_params}, else: {:error, errors}
    end
  end

  # Only validate fields that are actually present. Missing or nil values keep
  # their existing context default/required-field behavior.
  defp normalize_hsk_level(params, errors) do
    case Map.fetch(params, "hsk_level") do
      :error ->
        {:ok, params, errors}

      {:ok, nil} ->
        {:ok, params, errors}

      {:ok, value} ->
        case Params.parse_hsk_level(value, ContentIds.current_language()) do
          {:ok, level} -> {:ok, Map.put(params, "hsk_level", level), errors}
          :error -> {:ok, params, Map.put(errors, "hsk_level", ["is invalid"])}
        end
    end
  end

  defp normalize_max_story_tokens(params, errors) do
    case Map.fetch(params, "max_story_tokens") do
      :error ->
        {:ok, params, errors}

      {:ok, nil} ->
        {:ok, params, errors}

      {:ok, value} ->
        case Params.parse_integer(value) do
          {:ok, tokens} -> {:ok, Map.put(params, "max_story_tokens", tokens), errors}
          :error -> {:ok, params, Map.put(errors, "max_story_tokens", ["is invalid"])}
        end
    end
  end

  defp fetch_tag_ids_param(params) do
    cond do
      Map.has_key?(params, "tag_ids") -> {:ok, Map.get(params, "tag_ids")}
      Map.has_key?(params, "tagIds") -> {:ok, Map.get(params, "tagIds")}
      true -> :error
    end
  end

  defp validate_tag_ids_field_type(errors, params) do
    case fetch_tag_ids_param(params) do
      :error ->
        errors

      {:ok, nil} ->
        errors

      {:ok, value} when is_list(value) ->
        if length(value) <= @max_tag_ids and Enum.all?(value, &valid_tag_id_value?/1) do
          errors
        else
          Map.put(errors, "tag_ids", ["is invalid"])
        end

      {:ok, value} when is_binary(value) ->
        tokens = String.split(value, [",", " "], trim: true)

        if length(tokens) <= @max_tag_ids and Enum.all?(tokens, &valid_tag_id_value?/1) do
          errors
        else
          Map.put(errors, "tag_ids", ["is invalid"])
        end

      {:ok, _value} ->
        Map.put(errors, "tag_ids", ["is invalid"])
    end
  end

  defp valid_tag_id_value?(value) when is_integer(value) and value > 0 and value <= @max_tag_id,
    do: true

  defp valid_tag_id_value?(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} when int > 0 and int <= @max_tag_id -> true
      _ -> false
    end
  end

  defp valid_tag_id_value?(_value), do: false

  defp validate_word_list_field_type(errors, params, key) do
    case Map.fetch(params, key) do
      {:ok, nil} ->
        errors

      {:ok, value} when is_binary(value) ->
        errors

      {:ok, list} when is_list(list) ->
        if Enum.all?(list, &is_binary/1) do
          errors
        else
          Map.put(errors, "word_list", ["is invalid"])
        end

      {:ok, _invalid} ->
        Map.put(errors, "word_list", ["is invalid"])

      :error ->
        errors
    end
  end

  defp known_words_kind?(params) do
    is_binary(params["kind"]) and String.trim(params["kind"]) == "known_words"
  end

  defp present_word_list_text?(params) do
    Map.has_key?(params, "word_list_text") and not is_nil(params["word_list_text"])
  end

  defp present_word_list?(params) do
    Map.has_key?(params, "word_list") and not is_nil(params["word_list"])
  end

  defp normalize_optional_text(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp normalize_optional_text(_value), do: nil

  defp parse_limit(value) when is_integer(value), do: value |> max(1) |> min(50)

  defp parse_limit(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {parsed, ""} -> parsed |> max(1) |> min(50)
      _ -> 10
    end
  end

  defp parse_limit(_value), do: 10
end
