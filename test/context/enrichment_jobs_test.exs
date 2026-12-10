defmodule AwardsVoter.Context.EnrichmentJobsTest do
  use AwardsVoter.DataCase, async: false

  import AwardsVoter.Factory

  alias AwardsVoter.Context.{
    EnrichmentJobs,
    EnrichmentWorker,
    Tables.EnrichmentItem,
    Tables.ShowTable
  }

  alias AwardsVoter.Repo

  defmodule YouTube do
    def search(title, :game) do
      send(Application.fetch_env!(:awards_voter, :enrichment_test_pid), {:youtube_search, title})

      {:ok,
       [
         %{
           title: "Trailer",
           channel: "Studio",
           url: "https://www.youtube.com/watch?v=abcdefghijk"
         }
       ]}
    end
  end

  defmodule ThrottledYouTube do
    def search(_title, :game) do
      count = Agent.get_and_update(:enrichment_throttle_test, &{&1, &1 + 1})

      if count == 0 do
        AwardsVoter.Context.YouTubeSearch.handle_response({:ok, 429, [{"Retry-After", "90"}], ""})
      else
        {:ok, []}
      end
    end
  end

  defmodule NominationFetcher do
    def fetch("game-awards-2026") do
      {:ok,
       %{
         source: AwardsVoter.Context.NominationImport.sources()["game-awards-2026"],
         categories: [
           %{
             name: "First",
             contestants: [
               %{
                 name: "Example game",
                 links: [
                   %{name: "Example game", url: "https://en.wikipedia.org/wiki/Example_game"}
                 ]
               }
             ]
           }
         ]
       }}
    end
  end

  defmodule GrammyFetcher do
    def fetch("grammys-2027") do
      {:ok,
       %{
         source: AwardsVoter.Context.NominationImport.sources()["grammys-2027"],
         categories: [
           %{
             name: "Record of the Year",
             contestants: [
               %{
                 name: "\"Example\" – Artist",
                 links: [%{name: "Example", url: "https://en.wikipedia.org/wiki/Example"}]
               }
             ]
           }
         ]
       }}
    end
  end

  defmodule ThrottledMusic do
    def search("Example", "Artist", :song) do
      count = Agent.get_and_update(:enrichment_throttle_test, &{&1, &1 + 1})

      if count == 0 do
        {:error, %{message: "Apple returned HTTP 429.", retry_after: 90}}
      else
        {:ok,
         [%{title: "Example", artist: "Artist", album: nil, url: "https://music.apple.com/test"}]}
      end
    end
  end

  defmodule ThrottledIgdb do
    def fetch(_title), do: {:error, %{message: "IGDB returned HTTP 429.", retry_after: 75}}
  end

  setup do
    Application.put_env(:awards_voter, :youtube_search, YouTube)
    Application.put_env(:awards_voter, :enrichment_test_pid, self())

    on_exit(fn ->
      Application.delete_env(:awards_voter, :youtube_search)
      Application.delete_env(:awards_voter, :enrichment_test_pid)
      Application.delete_env(:awards_voter, :nomination_fetcher)
      Application.delete_env(:awards_voter, :music_search)
      Application.delete_env(:awards_voter, :igdb_achievements)
    end)

    facts =
      for metric <- ["IGDB user rating", "IGDB critic rating"] do
        %{
          "provider" => "IGDB",
          "metric" => metric,
          "value" => "90/100",
          "source_id" => "IGDB:#{metric}",
          "source_url" => "https://www.igdb.com/games/example",
          "retrieved_at" => "2026-01-01T00:00:00Z"
        }
      end

    nominee =
      build(:contestant,
        name: "Example game",
        wiki_url: nil,
        youtube_url: nil,
        sourced_achievements: facts
      )

    second = %{nominee | id: Ecto.UUID.generate(), name: " example GAME "}
    first_category = %{build(:category) | name: "First", contestants: [nominee]}
    second_category = %{build(:category) | name: "Second", contestants: [second]}

    show =
      build(:show,
        name: "Custom Awards",
        family: "Game Awards",
        subject_tags: ["Video Games"],
        categories: [first_category, second_category]
      )

    :ok = ShowTable.save([{show.id, show}])
    kinds = %{first_category.id => "game", second_category.id => "game"}
    %{show: show, kinds: kinds}
  end

  test "checkpoints individual results and reuses a durable search", %{show: show, kinds: kinds} do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, kinds)
    assert {:error, _} = EnrichmentJobs.start(show.id, :show, kinds)

    first = EnrichmentJobs.claim()
    assert first.source == "game-trailers"
    assert {:ok, _, _, _} = result = EnrichmentJobs.perform(first)
    assert :ok = EnrichmentJobs.finish(first, result)
    assert_receive {:youtube_search, "Example game"}

    second = EnrichmentJobs.claim()
    assert second.source == "game-trailers"
    assert {:ok, _, _, _} = result = EnrichmentJobs.perform(second)
    assert :ok = EnrichmentJobs.finish(second, result)
    refute_receive {:youtube_search, _}

    reloaded = EnrichmentJobs.get(show.id, job.id)
    assert Enum.count(reloaded.items, &(&1.status == "done")) == 2
    assert Enum.count(reloaded.items, &(&1.status == "waiting")) == 2
    assert Enum.all?(Enum.filter(reloaded.items, &(&1.status == "done")), &(&1.result != nil))
  end

  test "large fetches create ordered searches in bounded database batches" do
    contestants =
      for index <- 1..500 do
        build(:contestant,
          name: "Game #{index}",
          wiki_url: nil,
          youtube_url: nil,
          image_url: nil,
          sourced_achievements: []
        )
      end

    category = %{build(:category) | name: "Game of the Year", contestants: contestants}

    show =
      build(:show, family: "Game Awards", subject_tags: ["Video Games"], categories: [category])

    :ok = ShowTable.save([{show.id, show}])
    handler = "bulk-enrichment-#{Ecto.UUID.generate()}"
    pid = self()

    :ok =
      :telemetry.attach(
        handler,
        [:awards_voter, :repo, :query],
        fn _, _, metadata, _ -> send(pid, {:enrichment_query, metadata.query}) end,
        nil
      )

    on_exit(fn -> :telemetry.detach(handler) end)
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "game"})
    items = EnrichmentJobs.get(show.id, job.id).items
    assert length(items) == 1500
    assert Enum.count(items, &(&1.status == "waiting")) == 500

    assert Enum.take(Enum.map(items, & &1.source), 3) == [
             "wikidata-awards",
             "game-trailers",
             "igdb-games"
           ]

    queries = collect_queries([])

    item_inserts =
      Enum.filter(queries, &String.starts_with?(&1, ~s(INSERT INTO "enrichment_items")))

    assert length(item_inserts) == 6
    assert length(queries) < 30
  end

  defp collect_queries(acc) do
    receive do
      {:enrichment_query, query} -> collect_queries([query | acc])
    after
      0 -> acc
    end
  end

  test "a stale lease cannot overwrite a newer checkpoint", %{show: show, kinds: kinds} do
    assert {:ok, _job} = EnrichmentJobs.start(show.id, :show, kinds)
    first = EnrichmentJobs.claim()
    assert EnrichmentJobs.renew(first)
    assert :ok = EnrichmentJobs.finish(first, {:skipped, "Test skipped"})
    assert :stale = EnrichmentJobs.finish(first, {:skipped, "Stale result"})
  end

  test "pause and cancel preserve completed results", %{show: show, kinds: kinds} do
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, kinds)
    first = EnrichmentJobs.claim()
    result = EnrichmentJobs.perform(first)
    assert :ok = EnrichmentJobs.finish(first, result)
    assert {:ok, _} = EnrichmentJobs.transition(show.id, job.id, "pause")
    assert EnrichmentJobs.claim() == nil
    assert {:ok, _} = EnrichmentJobs.transition(show.id, job.id, "cancel")
    reloaded = EnrichmentJobs.get(show.id, job.id)
    assert reloaded.status == "cancelled"
    assert Enum.any?(reloaded.items, &(&1.status == "done" and &1.result != nil))
  end

  test "an expired claim is recovered with a new fencing token", %{show: show, kinds: kinds} do
    assert {:ok, _} = EnrichmentJobs.start(show.id, :show, kinds)
    original = EnrichmentJobs.claim()

    Repo.update_all(from(i in EnrichmentItem, where: i.id == ^original.id),
      set: [lease_until: DateTime.add(DateTime.utc_now(), -1)]
    )

    recovered = EnrichmentJobs.claim()
    assert recovered.id == original.id
    assert recovered.attempts == 2
    refute recovered.lease_token == original.lease_token
    assert :stale = EnrichmentJobs.finish(original, {:skipped, "stale"})
    assert :ok = EnrichmentJobs.finish(recovered, {:skipped, "recovered"})
  end

  test "a restarted worker resumes expired work without an open page", %{show: show, kinds: kinds} do
    assert {:ok, _} = EnrichmentJobs.start(show.id, :show, kinds)
    interrupted = EnrichmentJobs.claim()

    Repo.update_all(from(i in EnrichmentItem, where: i.id == ^interrupted.id),
      set: [lease_until: DateTime.add(DateTime.utc_now(), -1)]
    )

    start_supervised!({Task.Supervisor, name: AwardsVoter.EnrichmentTaskSupervisor})
    start_supervised!(EnrichmentWorker)
    assert_receive {:youtube_search, "Example game"}, 2_000
    assert wait_for_done(interrupted.id, 100)
    assert :stale = EnrichmentJobs.finish(interrupted, {:skipped, "interrupted"})
  end

  test "temporary provider failures are scheduled for retry and never cached", %{
    show: show,
    kinds: kinds
  } do
    start_supervised!(%{
      id: :enrichment_throttle_test,
      start: {Agent, :start_link, [fn -> 0 end, [name: :enrichment_throttle_test]]}
    })

    Application.put_env(:awards_voter, :youtube_search, ThrottledYouTube)
    assert {:ok, _} = EnrichmentJobs.start(show.id, :show, kinds)
    item = EnrichmentJobs.claim()
    assert {:error, message, 90} = result = EnrichmentJobs.perform(item)
    assert message =~ "429"
    assert :ok = EnrichmentJobs.finish(item, result)

    scheduled = Repo.get!(EnrichmentItem, item.id)
    assert scheduled.status == "pending"
    assert DateTime.diff(scheduled.next_attempt_at, DateTime.utc_now()) >= 89
    assert Enum.any?(EnrichmentJobs.cooldowns(), &(&1.provider == "youtube"))
    assert EnrichmentJobs.claim() == nil

    Repo.update_all(from(i in EnrichmentItem, where: i.id == ^item.id),
      set: [next_attempt_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    Repo.query!("DELETE FROM enrichment_provider_locks WHERE provider = 'cooldown:youtube'")

    retried = EnrichmentJobs.claim()
    assert retried.id == item.id
    assert {:ok, _, _, _} = result = EnrichmentJobs.perform(retried)
    assert :ok = EnrichmentJobs.finish(retried, result)
    assert Agent.get(:enrichment_throttle_test, & &1) == 2
  end

  test "a provider cooldown does not prevent other providers from progressing", %{
    show: show,
    kinds: kinds
  } do
    start_supervised!(%{
      id: :enrichment_throttle_test,
      start: {Agent, :start_link, [fn -> 0 end, [name: :enrichment_throttle_test]]}
    })

    Application.put_env(:awards_voter, :youtube_search, ThrottledYouTube)
    [category | _rest] = show.categories
    [nominee] = category.contestants
    nomination = AwardsVoter.Context.Entities.nomination(nominee.id)

    assert {:ok, _} =
             AwardsVoter.Context.Entities.approve(
               show.id,
               nominee.id,
               %{image_url: nil},
               nomination.entity_revision_id
             )

    assert {:ok, _} = EnrichmentJobs.start(show.id, :show, kinds)
    youtube = EnrichmentJobs.claim()
    assert youtube.source == "game-trailers"
    assert :ok = EnrichmentJobs.finish(youtube, EnrichmentJobs.perform(youtube))
    other = EnrichmentJobs.claim()
    assert other.source == "igdb-games"
    assert :ok = EnrichmentJobs.finish(other, {:skipped, "Test skipped"})
  end

  test "achievement provider retry deadlines reach the scheduler", %{show: show, kinds: kinds} do
    Application.put_env(:awards_voter, :igdb_achievements, ThrottledIgdb)
    [category | _rest] = show.categories
    [nominee] = category.contestants
    nomination = AwardsVoter.Context.Entities.nomination(nominee.id)

    assert {:ok, _} =
             AwardsVoter.Context.Entities.approve(
               show.id,
               nominee.id,
               %{image_url: nil},
               nomination.entity_revision_id
             )

    assert {:ok, _} = EnrichmentJobs.start(show.id, {:category, category.id}, kinds)
    trailer = EnrichmentJobs.claim()
    assert :ok = EnrichmentJobs.finish(trailer, {:skipped, "Test skipped"})
    igdb = EnrichmentJobs.claim()
    assert igdb.source == "igdb-games"
    assert {:error, "IGDB returned HTTP 429.", 75} = result = EnrichmentJobs.perform(igdb)
    assert :ok = EnrichmentJobs.finish(igdb, result)

    assert DateTime.diff(Repo.get!(EnrichmentItem, igdb.id).next_attempt_at, DateTime.utc_now()) >=
             74
  end

  test "approved Wikipedia links unblock dependent Wikidata work", %{show: show, kinds: kinds} do
    Application.put_env(:awards_voter, :nomination_fetcher, NominationFetcher)
    show = %{show | name: "The Game Awards 2026"}
    :ok = ShowTable.save([{show.id, show}])
    [category | _] = show.categories
    [nominee] = category.contestants
    assert {:ok, job} = EnrichmentJobs.start(show.id, {:category, category.id}, kinds)
    item = EnrichmentJobs.claim()
    assert item.source == "game-awards-2026"
    assert :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))

    assert Enum.any?(
             EnrichmentJobs.get(show.id, job.id).items,
             &(&1.source == "wikidata-awards" and &1.status == "waiting")
           )

    assert {:ok, _} =
             EnrichmentJobs.save_review(show.id, item.id, %{
               "contestant:#{nominee.id}:wiki_url" => "0"
             })

    assert Enum.any?(
             EnrichmentJobs.get(show.id, job.id).items,
             &(&1.source == "wikidata-awards" and &1.status == "pending")
           )
  end

  test "removed nominees do not leave dependent work waiting forever", %{show: show, kinds: kinds} do
    [category | rest] = show.categories
    assert {:ok, job} = EnrichmentJobs.start(show.id, {:category, category.id}, kinds)
    item = EnrichmentJobs.claim()
    assert :ok = EnrichmentJobs.finish(item, {:skipped, "Test skipped"})

    updated = %{show | categories: [%{category | contestants: []} | rest]}
    :ok = ShowTable.save([{show.id, updated}])
    EnrichmentJobs.wake_waiters(show.id)
    reloaded = EnrichmentJobs.get(show.id, job.id)
    assert reloaded.status == "completed"
    assert Enum.all?(reloaded.items, &(&1.status == "skipped"))
  end

  test "partial suggestions and drafts survive an automatic provider retry" do
    start_supervised!(%{
      id: :enrichment_throttle_test,
      start: {Agent, :start_link, [fn -> 0 end, [name: :enrichment_throttle_test]]}
    })

    Application.put_env(:awards_voter, :nomination_fetcher, GrammyFetcher)
    Application.put_env(:awards_voter, :music_search, ThrottledMusic)

    nominee =
      build(:contestant,
        name: "\"Example\" – Artist",
        wiki_url: nil,
        music_url: nil,
        embed_url: nil,
        spotify_url: nil
      )

    category = %{build(:category) | name: "Record of the Year", contestants: [nominee]}

    show =
      build(:show,
        name: "69th Annual Grammy Awards",
        family: "Grammy",
        subject_tags: ["Music"],
        categories: [category]
      )

    :ok = ShowTable.save([{show.id, show}])
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{category.id => "music"})
    first = EnrichmentJobs.claim()
    assert {:partial, _, _, _, _, 90} = result = EnrichmentJobs.perform(first)
    assert :ok = EnrichmentJobs.finish(first, result)

    partial = Repo.get!(EnrichmentItem, first.id)
    assert partial.status == "pending"
    assert partial.result != nil
    assert DateTime.diff(partial.next_attempt_at, DateTime.utc_now()) >= 89
    wiki_key = "contestant:#{nominee.id}:wiki_url"
    assert :ok = EnrichmentJobs.save_draft(show.id, first.id, %{wiki_key => "0"}, %{})

    Repo.update_all(from(i in EnrichmentItem, where: i.id == ^first.id),
      set: [next_attempt_at: DateTime.add(DateTime.utc_now(), -1)]
    )

    Repo.query!("DELETE FROM enrichment_provider_locks WHERE provider = 'cooldown:apple'")

    retried = EnrichmentJobs.claim()
    assert retried.id == first.id
    assert {:ok, _, _, _} = result = EnrichmentJobs.perform(retried)
    assert :ok = EnrichmentJobs.finish(retried, result)
    completed = Repo.get!(EnrichmentItem, first.id)
    assert completed.draft["selections"][wiki_key] == "0"

    assert {:ok, _} =
             EnrichmentJobs.save_review(show.id, completed.id, %{
               wiki_key => "0",
               "contestant:#{nominee.id}:music_url" => "0"
             })

    assert Enum.any?(
             EnrichmentJobs.get(show.id, job.id).items,
             &(&1.source == "wikidata-awards" and &1.status == "pending")
           )
  end

  defp wait_for_done(_id, 0), do: false

  defp wait_for_done(id, remaining) do
    if Repo.get!(EnrichmentItem, id).status == "done" do
      true
    else
      Process.sleep(20)
      wait_for_done(id, remaining - 1)
    end
  end
end
