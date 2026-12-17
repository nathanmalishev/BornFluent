defmodule LanguageAppWeb.CommunityLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, CustomStories}
  alias LanguageApp.ContentFixtures

  setup do
    ContentFixtures.insert_test_dictionary!()
    author = user_fixture(%{username: "story_maker"})
    {:ok, author} = Accounts.accept_terms(author)
    {:ok, author} = Accounts.update_credits(author, 100)
    %{author: author}
  end

  defp community_story(author, attrs, words \\ ["学校", "老师"]) do
    attrs = Map.new(attrs)
    level = Map.get(attrs, :hsk_level, 1)

    {:ok, request} =
      CustomStories.create_request(author.id, %{
        "word_list" => Enum.join(words, " "),
        "hsk_level" => level,
        "voice" => "zh-CN-XiaoxiaoNeural"
      })

    story =
      story_fixture(
        Map.merge(
          %{
            status: "published",
            source: "custom",
            author_id: author.id
          },
          attrs
        )
      )

    {:ok, _} = CustomStories.attach_story(request, story.id)
    CustomStories.mark_published_for_story(story)
    story
  end

  describe "community browser (/community)" do
    test "is public and lists published custom stories with author and word list", %{
      conn: conn,
      author: author
    } do
      story =
        community_story(author, %{
          title_en: "A Community Story",
          title_zh: "社区故事",
          description: "Made from a learner word list.",
          hsk_level: 1
        })

      chapter_fixture(story)

      story_fixture(%{status: "published", source: "seed"})
      story_fixture(%{status: "published", source: "generated", author_id: author.id})
      story_fixture(%{status: "draft", source: "custom", author_id: author.id})

      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-page")
      assert has_element?(view, "#community-brand[href='/']")
      assert has_element?(view, "#community-count", "1 community story")
      assert has_element?(view, "#community-story-#{story.id}")

      assert has_element?(
               view,
               "#community-story-link-#{story.id}[href='/stories/#{story.id}']"
             )

      assert has_element?(view, "#community-story-author-#{story.id}", "story_maker")
      assert has_element?(view, "#community-story-title-#{story.id}", "A Community Story")

      card = view |> element("#community-story-#{story.id}") |> render()
      assert card =~ "社区故事"
      assert card =~ "Made from a learner word list."
      assert card =~ "HSK 1"
      assert card =~ "学校"
      assert card =~ "老师"
      assert card =~ "1 chapter"

      assert has_element?(view, "#community-create-link[href='/custom']")
      refute has_element?(view, "#community-empty")
    end

    test "shows an empty state when there are no published custom stories", %{conn: conn} do
      story_fixture(%{status: "published", source: "seed"})

      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-empty")
      assert has_element?(view, "#community-count", "No community stories")
      assert has_element?(view, "#community-empty-create-link[href='/custom']")
    end

    test "filters community stories by discrete HSK level", %{conn: conn, author: author} do
      level_one =
        community_story(author, %{hsk_level: 1, title_en: "Level One"})

      level_two =
        community_story(author, %{hsk_level: 2, title_en: "Level Two"}, ["学校"])

      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-story-#{level_one.id}")
      assert has_element?(view, "#community-story-#{level_two.id}")
      assert has_element?(view, "#community-filter-hsk-1")
      assert has_element?(view, "#community-filter-hsk-2")

      view |> element("#community-filter-hsk-1") |> render_click()

      assert has_element?(view, "#community-filter-hsk-1[aria-pressed='true']")
      assert has_element?(view, "#community-story-#{level_one.id}")
      refute has_element?(view, "#community-story-#{level_two.id}")
      assert has_element?(view, "#community-count", "1 community story")

      view |> element("#community-filter-hsk-2") |> render_click()
      refute has_element?(view, "#community-story-#{level_one.id}")
      assert has_element?(view, "#community-story-#{level_two.id}")

      view |> element("#community-filter-hsk-all") |> render_click()
      assert has_element?(view, "#community-story-#{level_one.id}")
      assert has_element?(view, "#community-story-#{level_two.id}")
    end

    test "signed-in learners can toggle an upvote and see the count", %{
      conn: conn,
      author: author
    } do
      voter = user_fixture()
      story = community_story(author, %{title_en: "Upvote Me", hsk_level: 1})

      {:ok, view, _html} = conn |> log_in_user(voter) |> live(~p"/community")

      assert has_element?(view, "#community-upvote-#{story.id}[aria-pressed='false']")
      assert has_element?(view, "#community-upvote-count-#{story.id}", "0")

      view |> element("#community-upvote-#{story.id}") |> render_click()

      assert has_element?(view, "#community-upvote-#{story.id}[aria-pressed='true']")
      assert has_element?(view, "#community-upvote-count-#{story.id}", "1")
      assert CustomStories.upvoted?(story.id, voter.id)

      view |> element("#community-upvote-#{story.id}") |> render_click()

      assert has_element?(view, "#community-upvote-#{story.id}[aria-pressed='false']")
      assert has_element?(view, "#community-upvote-count-#{story.id}", "0")
      refute CustomStories.upvoted?(story.id, voter.id)
    end

    test "shows counts and the voter's active state on load", %{
      conn: conn,
      author: author
    } do
      voter = user_fixture()
      story = community_story(author, %{title_en: "Already Upvoted", hsk_level: 1})
      {:ok, _} = CustomStories.toggle_upvote(story.id, voter.id)

      {:ok, view, _html} = conn |> log_in_user(voter) |> live(~p"/community")

      assert has_element?(view, "#community-upvote-#{story.id}[aria-pressed='true']")
      assert has_element?(view, "#community-upvote-count-#{story.id}", "1")
    end

    test "signed-out visitors can see counts but cannot upvote", %{
      conn: conn,
      author: author
    } do
      story = community_story(author, %{title_en: "Guest Can't Vote", hsk_level: 1})

      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-upvote-count-#{story.id}", "0")

      view |> element("#community-upvote-#{story.id}") |> render_click()

      assert has_element?(view, "#flash-error")
      assert CustomStories.upvotes_count(story.id) == 0
    end

    test "refreshes the list live when a new custom story is published", %{
      conn: conn,
      author: author
    } do
      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-empty")

      story = community_story(author, %{title_en: "Fresh Story", hsk_level: 1})

      assert has_element?(view, "#community-story-#{story.id}")
      refute has_element?(view, "#community-empty")
    end
  end
end
