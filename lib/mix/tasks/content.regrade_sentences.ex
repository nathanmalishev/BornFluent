defmodule Mix.Tasks.Content.RegradeSentences do
  @shortdoc "Regrade each sentence's HSK level from its tokens"
  @moduledoc """
  Regrades every sentence's persisted `hsk_level` from its token levels (the
  maximum token HSK level, falling back to the story level when a sentence has
  no tokens).

      mix content.regrade_sentences
  """

  use Mix.Task

  alias LanguageApp.Library

  @impl Mix.Task
  def run(_args) do
    Mix.Task.run("app.start")
    summary = Library.regrade_all_sentence_hsk_levels()

    Mix.shell().info("Regraded sentences: updated #{summary.updated} of #{summary.total}.")
  end
end
