defmodule LanguageAppWeb.Mobile.CommunityController do
  @moduledoc """
  Public/optional-auth community story browser endpoints and authenticated
  upvote endpoints for the mobile API.

  Community entries are enriched with the complete story tree in batched
  queries (one query per association level, never per story) and serialized
  with snake_case wrappers + camelCase Story payloads via `MobileJSON`.
  """
  use LanguageAppWeb, :controller

  import Ecto.Query

  alias LanguageApp.CustomStories
  alias LanguageApp.CustomStories.Request
  alias LanguageApp.Languages
  alias LanguageApp.Moderation
  alias LanguageApp.Library.{Chapter, Sentence, Story, Token}
  alias LanguageApp.MobileAPI.ContentIds
  alias LanguageApp.Repo
  alias LanguageAppWeb.Mobile.Params
  alias LanguageAppWeb.MobileJSON

  def index(conn, params) do
    viewer = conn.assigns[:current_user]
    viewer_id = viewer && viewer.id
    level = level_param(params)

    language = ContentIds.current_language()

    stories =
      level
      |> CustomStories.list_community_stories(viewer_id: viewer_id, language: language)
      |> enrich_entries()
      |> Enum.map(&MobileJSON.community_entry(&1, conn))

    liked =
      if viewer_id do
        viewer_id
        |> CustomStories.list_liked_community_stories(level, language: language)
        |> enrich_entries()
        |> Enum.map(&MobileJSON.community_entry(&1, conn))
      else
        []
      end

    conn
    |> put_status(:ok)
    |> json(%{stories: stories, liked: liked})
  end

  def liked(conn, params) do
    user = conn.assigns.current_user
    level = level_param(params)

    stories =
      user.id
      |> CustomStories.list_liked_community_stories(level,
        language: ContentIds.current_language()
      )
      |> enrich_entries()
      |> Enum.map(&MobileJSON.community_entry(&1, conn))

    conn
    |> put_status(:ok)
    |> json(%{stories: stories})
  end

  def levels(conn, _params) do
    viewer = conn.assigns[:current_user]
    language = ContentIds.current_language()

    counts =
      CustomStories.community_level_counts(
        language: language,
        viewer_id: viewer && viewer.id
      )
      |> Map.new()

    levels =
      Enum.map(Languages.levels(language), fn level ->
        %{level: level, count: Map.get(counts, level, 0)}
      end)

    conn
    |> put_status(:ok)
    |> json(%{levels: levels})
  end

  def report(conn, param_map) when is_map(param_map) do
    user = conn.assigns.current_user

    with {:ok, db_story_id} <- decode_story_id(Map.get(param_map, "id")),
         %Story{} = story <- fetch_reportable_story(db_story_id) do
      attrs = Map.take(body_params(conn), ["reason", "details"])

      case Moderation.report_story(user.id, story.id, attrs) do
        {:ok, _report} ->
          conn
          |> put_status(:created)
          |> json(%{reported: true})

        {:error, :not_found} ->
          MobileJSON.error(conn, 404, "story_not_found", "Community story not found.")

        {:error, changeset} ->
          MobileJSON.validation_error(conn, changeset)
      end
    else
      _ ->
        MobileJSON.error(conn, 404, "story_not_found", "Community story not found.")
    end
  end

  def report(conn, _params) do
    MobileJSON.error(conn, 404, "story_not_found", "Community story not found.")
  end

  defp body_params(conn) do
    case conn.body_params do
      %Plug.Conn.Unfetched{} -> %{}
      params when is_map(params) -> params
      _ -> %{}
    end
  end

  def block(conn, %{"username" => username}) when is_binary(username) do
    user = conn.assigns.current_user

    with true <- String.valid?(username),
         trimmed = String.trim(username),
         {:ok, _normalized} <- Moderation.normalize_username(trimmed) do
      apply_block_action(conn, user, trimmed)
    else
      _ -> MobileJSON.validation_error(conn, %{username: ["is invalid"]})
    end
  end

  def block(conn, _params) do
    MobileJSON.validation_error(conn, %{username: ["is invalid"]})
  end

  defp apply_block_action(%{method: "DELETE"} = conn, user, username) do
    case Moderation.unblock_author(user.id, username) do
      {:ok, _normalized} ->
        conn
        |> put_status(:ok)
        |> json(%{blocked: false, username: username})

      {:error, _changeset} ->
        MobileJSON.validation_error(conn, %{username: ["is invalid"]})
    end
  end

  defp apply_block_action(conn, user, username) do
    case Moderation.block_author(user.id, username) do
      {:ok, _blocked} ->
        conn
        |> put_status(:ok)
        |> json(%{blocked: true, username: username})

      {:error, _changeset} ->
        MobileJSON.validation_error(conn, %{username: ["is invalid"]})
    end
  end

  defp fetch_reportable_story(story_id) do
    Repo.get_by(Story,
      id: story_id,
      status: "published",
      source: "custom",
      language_code: ContentIds.current_language()
    )
  end

  def upvote(conn, %{"id" => id}) do
    user = conn.assigns.current_user

    case decode_story_id(id) do
      {:ok, db_story_id} ->
        case CustomStories.toggle_upvote(db_story_id, user.id) do
          {:ok, %{upvoted?: upvoted, upvotes_count: count}} ->
            conn
            |> put_status(:ok)
            |> json(%{upvoted: upvoted, upvotes_count: count})

          {:error, _reason} ->
            MobileJSON.not_found(conn, "Story not found.")
        end

      :error ->
        MobileJSON.not_found(conn, "Story not found.")
    end
  end

  def upvote(conn, _params) do
    MobileJSON.not_found(conn, "Story not found.")
  end

  defp decode_story_id(id) do
    case Params.parse_positive_int(id) do
      {:ok, parsed} -> ContentIds.decode_custom_story_id(parsed)
      :error -> :error
    end
  end

  @valid_levels ~w(1 2 3 4 5 6 7 8 9)

  defp level_param(params) do
    case Map.get(params, "level") do
      nil ->
        nil

      "" ->
        nil

      value when is_binary(value) ->
        trimmed = String.trim(value)

        cond do
          trimmed == "" -> nil
          String.downcase(trimmed) == "all" -> nil
          trimmed in @valid_levels -> trimmed
          true -> "invalid"
        end

      _invalid_type ->
        # Duplicate/nested query params (e.g. level[]=...) parse to lists/maps;
        # treat them as an invalid level so the context returns empty results
        # instead of raising a FunctionClauseError.
        "invalid"
    end
  end

  ## Batched full-tree enrichment

  defp enrich_entries([]), do: []

  defp enrich_entries(entries) do
    story_ids = Enum.map(entries, & &1.story.id)

    tokens_query = from t in Token, order_by: t.position, preload: [:dictionary_entry]
    sentences_query = from s in Sentence, order_by: s.position, preload: [tokens: ^tokens_query]

    chapters_query =
      from c in Chapter, order_by: c.position, preload: [sentences: ^sentences_query]

    loaded =
      Repo.all(
        from s in Story,
          where: s.id in ^story_ids,
          preload: [chapters: ^chapters_query]
      )
      |> Map.new(&{&1.id, &1})

    request_times = request_inserted_times(story_ids)

    Enum.map(entries, fn entry ->
      story = Map.get(loaded, entry.story.id, entry.story)
      created_at = story.published_at || Map.get(request_times, story.id)

      entry
      |> Map.put(:story, story)
      |> Map.put(:created_at, created_at)
    end)
  end

  defp request_inserted_times(story_ids) do
    Repo.all(
      from r in Request,
        where: r.story_id in ^story_ids,
        order_by: [desc: r.updated_at, desc: r.id],
        select: {r.story_id, r.inserted_at}
    )
    |> Enum.reduce(%{}, fn {story_id, inserted_at}, acc ->
      Map.put_new(acc, story_id, inserted_at)
    end)
  end
end
