defmodule Mix.Tasks.Dev.Seed do
  @shortdoc "Seed local development accounts and sample learner state (idempotent)"
  @moduledoc """
  Seeds deterministic local-development accounts and sample learner data on top
  of the offline content seed. Intended for local development / manual testing
  and for workmux `post_create` hooks; it refuses to run in production.

      mix dev.seed
      mix dev.seed --no-content

  Accounts created (password `password1234`):

    * `learner` - fresh empty account
    * `learner_active` - populated account with sample vocabulary, reading
      progress, accepted custom-story terms, and non-default reader settings
    * `demo` - mobile API contract demo account (default settings, terms
      accepted, 150 credits, sample vocabulary, progress for stories 1 and 2)
    * `demo_writer` - author of the seeded published community story

  By default this runs `LanguageApp.Release.sync/0` first so the HSK dictionary
  and any missing seed stories exist even if `mix setup` has not seeded the
  worktree yet. Pass `--no-content` to skip that step.

  Safe to re-run: existing accounts, settings, word progress, and story
  progress are preserved; only missing rows are inserted.
  """

  use Mix.Task

  alias LanguageApp.DevSeed

  @impl Mix.Task
  def run(args) do
    if Mix.env() == :prod do
      Mix.raise("mix dev.seed is for local development only and refuses to run in prod")
    end

    {opts, rest, invalid} =
      OptionParser.parse(args, strict: [content: :boolean])

    if invalid != [] do
      Mix.raise("invalid options: #{inspect(invalid)}")
    end

    if rest != [] do
      Mix.raise("unexpected arguments: #{inspect(rest)}")
    end

    Mix.Task.run("app.start")
    report = DevSeed.seed!(ensure_content: Keyword.get(opts, :content, true))

    Mix.shell().info("""
    Dev seed complete (idempotent, local development only):
      accounts:
    #{format_accounts(report.accounts)}
    """)
  end

  defp format_accounts(accounts) do
    accounts
    |> Enum.map(fn account ->
      details =
        case account do
          %{words_seeded: words, stories_scheduled: stories} ->
            " (words seeded: #{words}, stories scheduled: #{stories})"

          %{community_story_seeded: :created} ->
            " (community story seeded)"

          %{community_story_seeded: :present} ->
            " (community story present)"

          %{community_story_seeded: :skipped_missing_content} ->
            " (community story skipped (missing content))"

          _ ->
            " (fresh empty account)"
        end

      credentials =
        case account.password do
          :unchanged -> "#{account.username} (password unchanged)"
          password -> "#{account.username} / #{password}"
        end

      "    - #{credentials} [#{account.status}]#{details}"
    end)
    |> Enum.join("\n")
  end
end
