defmodule LanguageApp.ModerationTest do
  use LanguageApp.DataCase, async: false

  alias LanguageApp.{Accounts, CustomStories, Moderation}
  alias LanguageApp.Moderation.{UserBlockedAuthor, UserStoryReport}

  setup do
    author = user_fixture()
    {:ok, author} = Accounts.accept_terms(author)
    {:ok, author} = Accounts.update_credits(author, 10_000)
    viewer = user_fixture()
    other = user_fixture()

    story =
      story_fixture(%{
        status: "published",
        source: "custom",
        author_id: author.id,
        hsk_level: 2,
        title_en: "Moderated Story",
        title_zh: "故事"
      })

    %{author: author, viewer: viewer, other: other, story: story}
  end

  describe "report_story/3" do
    test "validates reason and trims details", %{viewer: viewer, story: story} do
      for attrs <- [
            %{},
            %{"reason" => nil},
            %{"reason" => "not-a-reason"},
            %{"reason" => 123}
          ] do
        assert {:error, changeset} = Moderation.report_story(viewer.id, story.id, attrs)
        assert {"is invalid", _} = changeset.errors[:reason]
      end

      assert {:error, changeset} =
               Moderation.report_story(viewer.id, story.id, %{
                 "reason" => "other",
                 "details" => String.duplicate("x", 1001)
               })

      assert {"should be at most %{count} character(s)", opts} = changeset.errors[:details]
      assert opts[:count] == 1000

      assert {:ok, report} =
               Moderation.report_story(viewer.id, story.id, %{
                 "reason" => " spam ",
                 "details" => "  bad  "
               })

      assert report.reason == "spam"
      assert report.details == "bad"
      assert report.status == "open"
      assert report.reporter_id == viewer.id
      assert report.story_id == story.id
      assert %DateTime{} = report.inserted_at

      assert {:ok, blank_details} =
               Moderation.report_story(viewer.id, story.id, %{
                 "reason" => "other",
                 "details" => "   "
               })

      assert is_nil(blank_details.details)
      assert length(Moderation.list_story_reports(story.id)) == 2
      assert Repo.aggregate(UserStoryReport, :count, :id) == 2
    end

    test "returns a controlled error when the story disappears before insert", %{
      viewer: viewer
    } do
      assert {:error, :not_found} =
               Moderation.report_story(viewer.id, 999_999, %{"reason" => "spam"})

      assert Repo.aggregate(UserStoryReport, :count, :id) == 0
    end
  end

  describe "block/unblock" do
    test "normalizes usernames, is idempotent, and supports unknown usernames", %{
      viewer: viewer,
      author: author
    } do
      assert Moderation.normalize_username("  StoryMaker  ") == {:ok, "storymaker"}
      assert Moderation.normalize_username("   ") == :error
      assert Moderation.normalize_username(String.duplicate("a", 31)) == :error
      assert Moderation.normalize_username(nil) == :error

      assert {:ok, blocked} =
               Moderation.block_author(viewer.id, "  #{String.upcase(author.username)} ")

      assert blocked.blocked_username == author.username
      assert Moderation.blocked?(viewer.id, author.username)
      assert Moderation.blocked?(viewer.id, String.upcase(author.username))

      assert {:ok, _same} = Moderation.block_author(viewer.id, author.username)

      assert Repo.aggregate(
               from(b in UserBlockedAuthor, where: b.blocker_id == ^viewer.id),
               :count,
               :id
             ) == 1

      assert {:ok, _unknown} = Moderation.block_author(viewer.id, "not_registered_yet")
      assert Moderation.blocked?(viewer.id, "not_registered_yet")

      assert {:error, changeset} = Moderation.block_author(viewer.id, "   ")
      assert {"is invalid", _} = changeset.errors[:blocked_username]

      assert {:error, changeset} = Moderation.block_author(viewer.id, String.duplicate("a", 31))
      assert {"is invalid", _} = changeset.errors[:blocked_username]

      assert {:ok, unblocked} =
               Moderation.unblock_author(viewer.id, " #{String.upcase(author.username)} ")

      assert unblocked == author.username
      refute Moderation.blocked?(viewer.id, author.username)
      assert {:ok, _} = Moderation.unblock_author(viewer.id, author.username)
      assert {:error, _} = Moderation.unblock_author(viewer.id, "  ")
    end

    test "filters blocked authors from community stories, liked lists, levels, and counts", %{
      viewer: viewer,
      other: other,
      author: author,
      story: story
    } do
      {:ok, _} = CustomStories.toggle_upvote(story.id, viewer.id)
      {:ok, _} = CustomStories.toggle_upvote(story.id, other.id)

      assert Enum.map(
               CustomStories.list_community_stories(nil, viewer_id: viewer.id),
               & &1.story.id
             ) == [story.id]

      [liked] = CustomStories.list_liked_community_stories(viewer.id)
      assert liked.story.id == story.id

      assert CustomStories.list_community_hsk_levels(language: "zh", viewer_id: viewer.id) == [2]

      assert CustomStories.community_level_counts(language: "zh", viewer_id: viewer.id) == [
               {2, 1}
             ]

      {:ok, _} = Moderation.block_author(viewer.id, String.upcase(author.username))

      assert CustomStories.list_community_stories(nil, viewer_id: viewer.id) == []

      assert CustomStories.list_liked_community_stories(viewer.id) == []
      assert CustomStories.list_community_hsk_levels(language: "zh", viewer_id: viewer.id) == []
      assert CustomStories.community_level_counts(language: "zh", viewer_id: viewer.id) == []

      # Other viewers and guests are unaffected.
      assert Enum.map(
               CustomStories.list_community_stories(nil, viewer_id: other.id),
               & &1.story.id
             ) == [story.id]

      assert Enum.map(
               CustomStories.list_liked_community_stories(other.id),
               & &1.story.id
             ) == [story.id]

      assert CustomStories.list_community_stories() |> Enum.map(& &1.story.id) == [story.id]

      assert CustomStories.list_community_hsk_levels(language: "zh", viewer_id: other.id) == [2]

      assert CustomStories.community_level_counts(language: "zh", viewer_id: other.id) == [{2, 1}]

      assert {:ok, _} = Moderation.unblock_author(viewer.id, author.username)

      assert Enum.map(
               CustomStories.list_community_stories(nil, viewer_id: viewer.id),
               & &1.story.id
             ) == [story.id]

      assert Enum.map(
               CustomStories.list_liked_community_stories(viewer.id),
               & &1.story.id
             ) == [story.id]
    end
  end
end
