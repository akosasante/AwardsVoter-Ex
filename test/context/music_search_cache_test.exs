defmodule AwardsVoter.Context.MusicSearchCacheTest do
  use ExUnit.Case, async: true

  alias AwardsVoter.Context.MusicSearchCache

  test "expires entries and bounds memory by evicting the oldest" do
    {:ok, cache} = GenServer.start_link(MusicSearchCache, ttl: 30, limit: 2)
    assert :miss = MusicSearchCache.get(:one, cache)
    assert :ok = MusicSearchCache.put(:one, [], cache)
    assert :ok = MusicSearchCache.put(:two, [%{title: "Two"}], cache)
    assert {:ok, []} = MusicSearchCache.get(:one, cache)
    assert :ok = MusicSearchCache.put(:three, [], cache)
    assert :miss = MusicSearchCache.get(:one, cache)
    assert {:ok, [%{title: "Two"}]} = MusicSearchCache.get(:two, cache)
    Process.sleep(40)
    assert :miss = MusicSearchCache.get(:two, cache)
  end
end
