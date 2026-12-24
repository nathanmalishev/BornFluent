defmodule LanguageApp.MobileAPI.SeedReadiness do
  @moduledoc """
  Tracks whether packaged seed media objects are ready to be advertised by the
  mobile API.

  Local disk storage is always ready immediately. Remote object storage (R2)
  starts unready until the boot seed-asset sync finishes successfully, so the
  media manifest never advertises keys whose objects may still be missing from
  the bucket.
  """

  alias LanguageApp.Storage
  alias LanguageApp.Storage.Local

  @ready_key {__MODULE__, :ready}

  @doc "Returns true when seed media can be served/advertised."
  def ready? do
    if remote_storage?() do
      :persistent_term.get(@ready_key, false) == true
    else
      true
    end
  end

  @doc "Marks remote seed asset publication as ready."
  def mark_ready do
    :persistent_term.put(@ready_key, true)
    :ok
  end

  @doc "Marks remote seed asset publication as unready."
  def mark_unready do
    :persistent_term.put(@ready_key, false)
    :ok
  end

  @doc "Clears the readiness flag (remote storage defaults to unready)."
  def reset do
    :persistent_term.erase(@ready_key)
    :ok
  end

  @doc "Returns true when configured storage is not local disk."
  def remote_storage?, do: Storage.adapter() != Local
end
