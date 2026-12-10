defmodule AwardsVoter.Context.EnrichmentWorker do
  @moduledoc false
  use GenServer

  alias AwardsVoter.Context.EnrichmentJobs
  require Logger

  @poll_ms 3_000
  @renew_ms 30_000
  @waiters_ms 30_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @impl true
  def init(_opts) do
    send(self(), :poll)
    Process.send_after(self(), :wake_waiters, @waiters_ms)
    {:ok, %{task: nil, item: nil}}
  end

  @impl true
  def handle_info(:poll, %{task: nil} = state) do
    case EnrichmentJobs.claim() do
      nil ->
        Process.send_after(self(), :poll, @poll_ms)
        {:noreply, state}

      item ->
        task =
          Task.Supervisor.async_nolink(AwardsVoter.EnrichmentTaskSupervisor, fn ->
            EnrichmentJobs.perform(item)
          end)

        Process.send_after(self(), {:renew, task.ref}, @renew_ms)
        {:noreply, %{state | task: task, item: item}}
    end
  end

  def handle_info(:poll, state), do: {:noreply, state}

  def handle_info({:renew, ref}, %{task: %{ref: ref} = task, item: item} = state) do
    if EnrichmentJobs.renew(item) do
      Process.send_after(self(), {:renew, ref}, @renew_ms)
      {:noreply, state}
    else
      Logger.warning("Lost enrichment lease for item #{item.id}; stopping the request")
      Task.shutdown(task, :brutal_kill)
      Process.send_after(self(), :poll, @poll_ms)
      {:noreply, %{state | task: nil, item: nil}}
    end
  end

  def handle_info({:renew, _ref}, state), do: {:noreply, state}

  def handle_info({ref, result}, %{task: %{ref: ref}, item: item} = state) do
    Process.demonitor(ref, [:flush])
    EnrichmentJobs.finish(item, result)
    Process.send_after(self(), :poll, @poll_ms)
    {:noreply, %{state | task: nil, item: nil}}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{task: %{ref: ref}, item: item} = state) do
    Logger.error("Enrichment item #{item.id} failed: #{inspect(reason)}")
    EnrichmentJobs.finish(item, {:error, "The background request failed. Please retry.", nil})
    Process.send_after(self(), :poll, @poll_ms)
    {:noreply, %{state | task: nil, item: nil}}
  end

  def handle_info(:wake_waiters, state) do
    EnrichmentJobs.wake_all_waiters()
    Process.send_after(self(), :wake_waiters, @waiters_ms)
    {:noreply, state}
  end
end
