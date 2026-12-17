defmodule LanguageAppWeb.Admin.ObanLive do
  @moduledoc """
  Admin Oban jobs view (`/#{ADMIN_PREFIX}/oban`).

  Displays job state counts, queue filters, and a newest-first job table with
  retry and cancel actions. Jobs are read through `LanguageApp.Admin` and
  actions delegate to Oban's `retry_job/1` and `cancel_job/1`.
  """
  use LanguageAppWeb, :live_view

  import LanguageAppWeb.AdminComponents

  alias LanguageApp.Admin

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Oban Jobs · Admin")
      |> assign(:noindex, true)
      |> assign(:states, Admin.oban_states())
      |> stream_configure(:oban_jobs, dom_id: &"oban-job-#{&1.id}")
      |> load_jobs(nil, nil)

    {:ok, socket}
  end

  @impl true
  def handle_event("filter", params, socket) do
    state = normalize_state(params["state"], socket.assigns.states)
    queue = normalize_queue(params["queue"])

    {:noreply, load_jobs(socket, state, queue)}
  end

  def handle_event("retry_job", %{"id" => id}, socket) do
    case parse_id(id) do
      nil ->
        {:noreply, put_flash(socket, :error, gettext("Invalid job id."))}

      job_id ->
        Admin.retry_oban_job(job_id)

        {:noreply,
         socket
         |> put_flash(:info, gettext("Job #%{id} queued for retry.", id: job_id))
         |> load_jobs(socket.assigns.state, socket.assigns.queue)}
    end
  end

  def handle_event("cancel_job", %{"id" => id}, socket) do
    case parse_id(id) do
      nil ->
        {:noreply, put_flash(socket, :error, gettext("Invalid job id."))}

      job_id ->
        Admin.cancel_oban_job(job_id)

        {:noreply,
         socket
         |> put_flash(:info, gettext("Job #%{id} cancelled.", id: job_id))
         |> load_jobs(socket.assigns.state, socket.assigns.queue)}
    end
  end

  defp load_jobs(socket, state, queue) do
    jobs = Admin.list_oban_jobs(state: state, queue: queue)

    socket
    |> assign(:state, state)
    |> assign(:queue, queue)
    |> assign(:queues, Admin.oban_queues())
    |> assign(:job_counts, Admin.oban_state_counts())
    |> assign(:filtered_count, length(jobs))
    |> stream(:oban_jobs, jobs, reset: true)
  end

  defp normalize_state(state, states) do
    if is_binary(state) and state in states, do: state, else: nil
  end

  defp normalize_queue(queue) when is_binary(queue) do
    case String.trim(queue) do
      "" -> nil
      value -> value
    end
  end

  defp normalize_queue(_), do: nil

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {integer, ""} when integer > 0 -> integer
      _ -> nil
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0, do: id
  defp parse_id(_), do: nil

  defp retryable?(state), do: state not in ["available", "executing"]
  defp cancellable?(state), do: state in ["available", "executing", "scheduled", "retryable"]

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} admin_nav={:oban}>
      <div id="admin-oban-page" class="mx-auto max-w-7xl space-y-5">
        <header class="space-y-1">
          <p class="text-xs font-medium uppercase tracking-[0.18em] text-primary">
            {gettext("Admin")}
          </p>
          <h1 class="text-2xl font-semibold tracking-tight">{gettext("Oban Jobs")}</h1>
          <p class="text-sm text-base-content/65">
            {gettext("Background job queue health, failures, and retry controls.")}
          </p>
        </header>

        <section class="grid gap-2.5 sm:grid-cols-3 xl:grid-cols-7">
          <div
            :for={state <- @states}
            id={"admin-oban-count-#{state}"}
            class="rounded-2xl border border-base-300/70 bg-base-200/40 p-3 shadow-sm"
          >
            <.admin_badge tone={oban_state_tone(state)}>{state}</.admin_badge>
            <p class="mt-2 text-xl font-semibold tabular-nums">
              {Map.get(@job_counts, state, 0)}
            </p>
          </div>
        </section>

        <form id="oban-filter-form" phx-change="filter" class="flex flex-wrap items-end gap-3">
          <div class="flex min-w-40 flex-col gap-1">
            <label for="oban-state-filter" class="text-xs font-medium text-base-content/55">
              {gettext("State")}
            </label>
            <select id="oban-state-filter" name="state" class="select select-sm w-full">
              <option value="" selected={is_nil(@state)}>{gettext("All states")}</option>
              <option
                :for={state <- @states}
                value={state}
                selected={@state == state}
              >
                {state}
              </option>
            </select>
          </div>
          <div class="flex min-w-40 flex-col gap-1">
            <label for="oban-queue-filter" class="text-xs font-medium text-base-content/55">
              {gettext("Queue")}
            </label>
            <select id="oban-queue-filter" name="queue" class="select select-sm w-full">
              <option value="" selected={is_nil(@queue)}>{gettext("All queues")}</option>
              <option :for={queue <- @queues} value={queue} selected={@queue == queue}>
                {queue}
              </option>
            </select>
          </div>
          <p id="admin-oban-filtered-count" class="ml-auto text-xs text-base-content/50">
            {gettext("%{count} jobs shown", count: @filtered_count)}
          </p>
        </form>

        <div class="overflow-x-auto rounded-2xl border border-base-300/70 bg-base-200/25 shadow-sm">
          <table id="admin-oban-table" class="table w-full">
            <thead>
              <tr class="text-[0.68rem] uppercase tracking-wider text-base-content/50">
                <th>{gettext("ID")}</th>
                <th>{gettext("State")}</th>
                <th>{gettext("Worker")}</th>
                <th>{gettext("Queue")}</th>
                <th>{gettext("Attempt")}</th>
                <th>{gettext("Inserted")}</th>
                <th>{gettext("Details")}</th>
                <th class="w-0"></th>
              </tr>
            </thead>
            <tbody id="admin-oban-jobs" phx-update="stream">
              <tr id="admin-oban-empty" class="hidden only:table-row">
                <td colspan="8" class="py-8 text-center text-sm text-base-content/50">
                  {gettext("No jobs match these filters.")}
                </td>
              </tr>
              <tr :for={{dom_id, job} <- @streams.oban_jobs} id={dom_id} class="align-top">
                <td class="font-mono text-xs text-base-content/65">#{job.id}</td>
                <td>
                  <span id={"oban-job-state-#{job.id}"}>
                    <.admin_badge tone={oban_state_tone(job.state)}>{job.state}</.admin_badge>
                  </span>
                </td>
                <td class="max-w-56">
                  <p class="truncate font-mono text-xs" title={job.worker}>{job.worker}</p>
                  <p class="mt-0.5 text-[0.7rem] text-base-content/45">
                    {format_datetime(job.attempted_at || job.completed_at || job.scheduled_at)}
                  </p>
                </td>
                <td class="text-xs text-base-content/65">{job.queue}</td>
                <td class="text-xs tabular-nums text-base-content/65">
                  {job.attempt}/{job.max_attempts}
                </td>
                <td class="whitespace-nowrap text-xs text-base-content/65">
                  {format_datetime(job.inserted_at)}
                </td>
                <td class="max-w-80">
                  <p class="break-all font-mono text-[0.68rem] text-base-content/55">
                    {job_args(job.args)}
                  </p>
                  <p
                    :if={job.errors != []}
                    class="mt-1 break-words text-[0.68rem] text-error"
                  >
                    {job_error(job)}
                  </p>
                </td>
                <td class="whitespace-nowrap">
                  <div class="flex items-center justify-end gap-1.5">
                    <button
                      :if={retryable?(job.state)}
                      id={"oban-retry-job-#{job.id}"}
                      type="button"
                      phx-click="retry_job"
                      phx-value-id={job.id}
                      class="rounded-lg border border-base-300/70 px-2 py-1 text-xs font-medium text-base-content/70 transition-colors hover:border-primary/35 hover:text-base-content"
                    >
                      {gettext("Retry")}
                    </button>
                    <button
                      :if={cancellable?(job.state)}
                      id={"oban-cancel-job-#{job.id}"}
                      type="button"
                      phx-click="cancel_job"
                      phx-value-id={job.id}
                      class="rounded-lg border border-error/30 px-2 py-1 text-xs font-medium text-error transition-colors hover:bg-error/10"
                    >
                      {gettext("Cancel")}
                    </button>
                  </div>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
