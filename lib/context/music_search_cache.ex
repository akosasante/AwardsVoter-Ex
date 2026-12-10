defmodule AwardsVoter.Context.MusicSearchCache do
  @moduledoc false
  use GenServer

  @ttl_ms 24 * 60 * 60 * 1_000
  @max_entries 1_000

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  def get(key, server \\ __MODULE__) do
    if server == __MODULE__ and Process.get(:durable_enrichment_cache) do
      AwardsVoter.Context.EnrichmentCache.get(key)
    else
      GenServer.call(server, {:get, key})
    end
  end

  def put(key, candidates, server \\ __MODULE__) do
    if server == __MODULE__ and Process.get(:durable_enrichment_cache) do
      AwardsVoter.Context.EnrichmentCache.put(key, candidates)
    else
      GenServer.call(server, {:put, key, candidates})
    end
  end

  @impl true
  def init(opts) do
    {:ok,
     %{
       entries: %{},
       ttl: Keyword.get(opts, :ttl, @ttl_ms),
       limit: Keyword.get(opts, :limit, @max_entries)
     }}
  end

  @impl true
  def handle_call({:get, key}, _from, state) do
    now = System.monotonic_time(:millisecond)

    case Map.get(state.entries, key) do
      {expires, _, candidates} when expires > now ->
        {:reply, {:ok, candidates}, state}

      _ ->
        {:reply, :miss, %{state | entries: Map.delete(state.entries, key)}}
    end
  end

  def handle_call({:put, key, candidates}, _from, state) do
    now = System.monotonic_time(:millisecond)
    entries = Map.reject(state.entries, fn {_, {expires, _, _}} -> expires <= now end)

    entries =
      Map.put(
        entries,
        key,
        {now + state.ttl, System.unique_integer([:monotonic, :positive]), candidates}
      )

    entries =
      if map_size(entries) > state.limit do
        {oldest, _} = Enum.min_by(entries, fn {_, {_, order, _}} -> order end)
        Map.delete(entries, oldest)
      else
        entries
      end

    {:reply, :ok, %{state | entries: entries}}
  end
end
