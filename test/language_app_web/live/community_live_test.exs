defmodule LanguageAppWeb.CommunityLiveTest do
  use LanguageAppWeb.ConnCase, async: false

  alias LanguageApp.{Accounts, CustomStories, Moderation}
  alias LanguageApp.ContentFixtures

  setup do
    ContentFixtures.insert_test_dictionary!()
    author = user_fixture(%{username: "story_maker"})
    {:ok, author} = Accounts.accept_terms(author)
    {:ok, author} = Accounts.update_credits(author, 10_000)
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

    test "blocks an author from the viewer's story list and level filters only", %{
      conn: conn,
      author: author
    } do
      viewer = user_fixture()
      blocked_story = community_story(author, %{hsk_level: 3, title_en: "Blocked Level"})
      visible_author = user_fixture(%{username: "visible_#{System.unique_integer([:positive])}"})
      {:ok, visible_author} = Accounts.accept_terms(visible_author)
      {:ok, visible_author} = Accounts.update_credits(visible_author, 10_000)
      visible_story = community_story(visible_author, %{hsk_level: 5, title_en: "Visible Level"})
      {:ok, _} = Moderation.block_author(viewer.id, author.username)

      {:ok, view, _html} = conn |> log_in_user(viewer) |> live(~p"/community")

      refute has_element?(view, "#community-story-#{blocked_story.id}")
      refute has_element?(view, "#community-filter-hsk-3")
      assert has_element?(view, "#community-filter-hsk-5")
      assert has_element?(view, "#community-story-#{visible_story.id}")

      {:ok, guest_view, _html} = live(conn, ~p"/community")

      assert has_element?(guest_view, "#community-story-#{blocked_story.id}")
      assert has_element?(guest_view, "#community-filter-hsk-3")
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
      assert has_element?(view, "#community-liked-section")
      assert has_element?(view, "#community-liked-count", "1 liked story")
      assert has_element?(view, "#community-liked-story-#{story.id}")
      assert has_element?(view, "#community-liked-upvote-#{story.id}[aria-pressed='true']")

      assert has_element?(
               view,
               "#community-liked-story-link-#{story.id}[href='/stories/#{story.id}']"
             )

      refute has_element?(view, "#community-liked-empty")
    end

    test "signed-in learners have a Liked stories section updated by upvotes", %{
      conn: conn,
      author: author
    } do
      voter = user_fixture()
      story_one = community_story(author, %{title_en: "Liked Later", hsk_level: 1})
      story_two = community_story(author, %{title_en: "Not Liked", hsk_level: 2}, ["学校"])

      {:ok, view, _html} = conn |> log_in_user(voter) |> live(~p"/community")

      assert has_element?(view, "#community-liked-section")
      assert has_element?(view, "#community-liked-count", "No liked stories")
      assert has_element?(view, "#community-liked-empty")
      refute has_element?(view, "#community-liked-story-#{story_one.id}")

      view |> element("#community-upvote-#{story_one.id}") |> render_click()

      assert has_element?(view, "#community-liked-story-#{story_one.id}")
      assert has_element?(view, "#community-liked-count", "1 liked story")
      assert has_element?(view, "#community-liked-upvote-#{story_one.id}[aria-pressed='true']")
      refute has_element?(view, "#community-liked-story-#{story_two.id}")
      refute has_element?(view, "#community-liked-empty")

      view |> element("#community-liked-upvote-#{story_one.id}") |> render_click()

      refute has_element?(view, "#community-liked-story-#{story_one.id}")
      assert has_element?(view, "#community-liked-count", "No liked stories")
      assert has_element?(view, "#community-liked-empty")
      assert has_element?(view, "#community-upvote-#{story_one.id}[aria-pressed='false']")
    end

    test "liked stories respect the selected HSK filter", %{
      conn: conn,
      author: author
    } do
      voter = user_fixture()
      level_one = community_story(author, %{title_en: "Liked One", hsk_level: 1})
      level_two = community_story(author, %{title_en: "Liked Two", hsk_level: 2}, ["学校"])
      {:ok, _} = CustomStories.toggle_upvote(level_one.id, voter.id)
      {:ok, _} = CustomStories.toggle_upvote(level_two.id, voter.id)

      {:ok, view, _html} = conn |> log_in_user(voter) |> live(~p"/community")

      assert has_element?(view, "#community-liked-story-#{level_one.id}")
      assert has_element?(view, "#community-liked-story-#{level_two.id}")

      view |> element("#community-filter-hsk-1") |> render_click()

      assert has_element?(view, "#community-liked-story-#{level_one.id}")
      refute has_element?(view, "#community-liked-story-#{level_two.id}")
      assert has_element?(view, "#community-liked-count", "1 liked story")
    end

    test "signed-out visitors can see counts but cannot upvote", %{
      conn: conn,
      author: author
    } do
      story = community_story(author, %{title_en: "Guest Can't Vote", hsk_level: 1})

      {:ok, view, _html} = live(conn, ~p"/community")

      assert has_element?(view, "#community-upvote-count-#{story.id}", "0")
      refute has_element?(view, "#community-liked-section")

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
