defmodule AwardsVoter.Context.EntitiesTest do
  use AwardsVoter.DataCase, async: false
  alias AwardsVoter.Context.{Entities, EnrichmentJobs}
  alias AwardsVoter.Context.Tables.{ShowTable, BallotTable}
  alias AwardsVoter.Context.Records.{EntityRevision, Nomination}
  alias AwardsVoter.Repo

  defmodule Trailers do
    def search(_, :game),
      do:
        {:ok,
         [
           %{
             title: "Trailer",
             channel: "Studio",
             url: "https://www.youtube.com/watch?v=abcdefghijk"
           }
         ]}
  end

  setup do
    first =
      build(:contestant,
        name: "Example game",
        description: nil,
        image_url: nil,
        wiki_url: nil,
        youtube_url: nil,
        spotify_url: nil,
        billboard_stats: nil
      )

    second = %{first | id: Ecto.UUID.generate()}
    a = %{build(:category) | name: "Best Narrative", contestants: [first]}
    b = %{build(:category) | name: "Best Game Direction", contestants: [second]}
    show = build(:show, subject_tags: ["Video Games"], categories: [a, b])
    :ok = ShowTable.save([{show.id, show}])
    primary = Entities.nomination(first.id)
    assert {:ok, _} = Entities.link(show.id, [first.id, second.id], primary.entity_id)
    %{show: show, a: a, b: b, first: first, second: second, entity_id: primary.entity_id}
  end

  test "one provider search and approval updates all linked nominations", %{
    show: show,
    a: a,
    b: b,
    first: first,
    second: second
  } do
    Application.put_env(:awards_voter, :youtube_search, Trailers)
    on_exit(fn -> Application.delete_env(:awards_voter, :youtube_search) end)
    assert {:ok, job} = EnrichmentJobs.start(show.id, :show, %{a.id => "game", b.id => "game"})
    items = EnrichmentJobs.get(show.id, job.id).items
    assert Enum.count(items, &(&1.source == "game-trailers")) == 1
    item = EnrichmentJobs.claim()
    assert Enum.sort(item.targets) == Enum.sort([first.id, second.id])
    assert :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))

    assert {:ok, _} =
             EnrichmentJobs.save_review(show.id, item.id, %{
               "contestant:#{item.contestant_id}:youtube_url" => "0"
             })

    saved = ShowTable.get(show.id)

    assert Enum.all?(
             saved.categories,
             &(hd(&1.contestants).youtube_url == "https://www.youtube.com/watch?v=abcdefghijk")
           )

    assert Entities.nomination(first.id).entity_revision_id ==
             Entities.nomination(second.id).entity_revision_id
  end

  test "new shows reuse approved details while older shows retain their pinned image", %{
    show: show,
    first: first,
    entity_id: entity_id
  } do
    base = Entities.nomination(first.id).entity_revision_id

    assert {:ok, revision1} =
             Entities.approve(
               show.id,
               first.id,
               %{image_url: "https://example.com/one.jpg"},
               base
             )

    another_nominee = %{first | id: Ecto.UUID.generate()}
    another_category = %{build(:category) | contestants: [another_nominee]}
    another_show = build(:show, categories: [another_category])
    :ok = ShowTable.save([{another_show.id, another_show}])
    assert {:ok, _} = Entities.link(another_show.id, [another_nominee.id], entity_id)
    assert Entities.nomination(another_nominee.id).entity_revision_id == revision1.id

    assert hd(hd(ShowTable.get(another_show.id).categories).contestants).image_url ==
             "https://example.com/one.jpg"

    assert {:ok, revision2} =
             Entities.approve(
               another_show.id,
               another_nominee.id,
               %{image_url: "https://example.com/two.jpg"},
               revision1.id
             )

    assert hd(hd(ShowTable.get(show.id).categories).contestants).image_url ==
             "https://example.com/one.jpg"

    assert {:error, _} =
             Entities.apply_to_shows(another_show.id, another_nominee.id, revision2.id, [
               Ecto.UUID.generate()
             ])

    assert {:ok, _} =
             Entities.apply_to_shows(another_show.id, another_nominee.id, revision2.id, [show.id])

    assert hd(hd(ShowTable.get(show.id).categories).contestants).image_url ==
             "https://example.com/two.jpg"

    assert Repo.get!(EntityRevision, revision1.id).image_url == "https://example.com/one.jpg"
  end

  test "overrides including suppression survive approvals and invalid associations are rejected",
       %{show: show, first: first, second: second} do
    base = Entities.nomination(first.id).entity_revision_id

    assert {:ok, _} =
             Entities.set_context(show.id, second.id, [], %{
               "image_url" => nil,
               "youtube_url" => "https://www.youtube.com/watch?v=abcdefghijk"
             })

    assert {:ok, _} =
             Entities.approve(
               show.id,
               first.id,
               %{image_url: "https://example.com/shared.jpg"},
               base
             )

    [a, b] = ShowTable.get(show.id).categories
    assert hd(a.contestants).image_url == "https://example.com/shared.jpg"
    assert hd(b.contestants).image_url == nil
    assert hd(b.contestants).youtube_url == "https://www.youtube.com/watch?v=abcdefghijk"

    assert {:error, _} =
             Entities.set_context(
               show.id,
               first.id,
               [
                 %{
                   "role" => "work",
                   "entity_id" => Ecto.UUID.generate(),
                   "entity_revision_id" => base
                 }
               ],
               %{}
             )

    assert {:error, _} = Entities.set_context(show.id, first.id, [], %{"unsupported" => "value"})
  end

  test "unrelated approvals merge but conflicting field updates fail", %{show: show, first: first} do
    base = Entities.nomination(first.id).entity_revision_id

    assert {:ok, _} =
             Entities.approve(
               show.id,
               first.id,
               %{wiki_url: "https://en.wikipedia.org/wiki/Example"},
               base
             )

    assert {:ok, _} =
             Entities.approve(
               show.id,
               first.id,
               %{image_url: "https://example.com/one.jpg"},
               base
             )

    nominee = hd(hd(ShowTable.get(show.id).categories).contestants)
    assert nominee.wiki_url == "https://en.wikipedia.org/wiki/Example"
    assert nominee.image_url == "https://example.com/one.jpg"

    assert {:error, _} =
             Entities.approve(
               show.id,
               first.id,
               %{image_url: "https://example.com/two.jpg"},
               base
             )
  end

  test "person-work associations retain separate primary facts", %{
    show: show,
    first: first,
    second: second,
    entity_id: game
  } do
    game_revision = Entities.nomination(first.id).entity_revision_id
    assert {:ok, person} = Entities.create_and_link(show.id, second.id, "person")
    assert person.id != game

    association = %{
      "role" => "associated_work",
      "entity_id" => game,
      "entity_revision_id" => game_revision,
      "context" => %{"credit_type" => "performance"}
    }

    assert {:ok, _} = Entities.set_context(show.id, second.id, [association], %{})

    assert {:ok, _} =
             Entities.approve(
               show.id,
               first.id,
               %{image_url: "https://example.com/game.jpg"},
               game_revision
             )

    assert Repo.get!(Nomination, second.id).entity_id == person.id
    assert hd(Enum.at(ShowTable.get(show.id).categories, 1).contestants).image_url == nil
  end

  test "a renamed nominee retains its vote and winning identity", %{
    show: show,
    a: a,
    b: b,
    first: first
  } do
    a = %{a | winner: first}
    :ok = ShowTable.save([{show.id, %{show | categories: [a, b]}}])
    vote = build(:vote, category: a, contestant: first)
    ballot = build(:ballot, show_id: show.id, votes: [vote])
    :ok = BallotTable.save([{ballot.id, ballot}])
    renamed = %{first | name: "Renamed game"}

    :ok =
      ShowTable.save([
        {show.id, %{show | categories: [%{a | contestants: [renamed], winner: renamed}, b]}}
      ])

    saved = BallotTable.get_by_id(ballot.id)
    assert hd(saved.votes).contestant.id == first.id
    assert hd(saved.votes).contestant.name == "Renamed game"
    assert AwardsVoter.Context.Ballots.count_correct_votes(saved) == 1
    :ok = ShowTable.delete(show.id)
    assert ShowTable.get(show.id) == :not_found
    assert hd(BallotTable.get_by_id(ballot.id).votes).contestant.id == first.id
  end

  test "a suppressed target does not prevent an eligible linked target from being searched",
       context do
    hidden = %{
      "image_url" => nil,
      "youtube_url" => nil,
      "wiki_url" => nil,
      "sourced_achievements" => nil
    }

    assert {:ok, _} = Entities.set_context(context.show.id, context.first.id, [], hidden)

    assert {:ok, job} =
             EnrichmentJobs.start(context.show.id, :show, %{
               context.a.id => "game",
               context.b.id => "game"
             })

    items = EnrichmentJobs.get(context.show.id, job.id).items
    image = Enum.find(items, &(&1.source == "igdb-games"))
    assert "image" in image.fields
    assert image.targets == [context.second.id]
  end

  test "a fully suppressed plan completes rather than remaining active forever", context do
    hidden = %{
      "image_url" => nil,
      "youtube_url" => nil,
      "wiki_url" => nil,
      "sourced_achievements" => nil
    }

    for nominee <- [context.first, context.second] do
      assert {:ok, _} = Entities.set_context(context.show.id, nominee.id, [], hidden)
    end

    assert {:ok, job} =
             EnrichmentJobs.start(context.show.id, :show, %{
               context.a.id => "game",
               context.b.id => "game"
             })

    assert job.status == "completed"
    assert EnrichmentJobs.get(context.show.id, job.id).items == []
  end

  test "changing a known work to a person retains the work separately instead of copying its facts",
       context do
    assert {:ok, _} =
             EnrichmentJobs.start(context.show.id, :show, %{
               context.a.id => "game",
               context.b.id => "game"
             })

    base = Entities.nomination(context.first.id).entity_revision_id

    assert {:ok, revision} =
             Entities.approve(
               context.show.id,
               context.first.id,
               %{image_url: "https://example.com/game.jpg"},
               base
             )

    assert {:ok, person} = Entities.create_and_link(context.show.id, context.first.id, "person")
    info = Entities.info(context.show.id, context.first.id)
    assert person.kind == "person"
    assert info.revision.image_url == nil

    assert [%{"entity_id" => old, "entity_revision_id" => old_revision}] =
             info.nomination.associations

    assert old == context.entity_id
    assert old_revision == revision.id
  end

  test "immutable revisions reject direct SQL mutation", context do
    id = Entities.nomination(context.first.id).entity_revision_id
    {:ok, uuid} = Ecto.UUID.dump(id)

    assert {:error, %Postgrex.Error{}} =
             Repo.query(
               "UPDATE entity_revisions SET description = 'changed' WHERE id = $1",
               [uuid],
               mode: :savepoint
             )

    assert Repo.get!(EntityRevision, id).description == nil
  end

  test "a confirmed person is not searched for game ratings even with a game category selection",
       context do
    assert {:ok, _} = Entities.create_and_link(context.show.id, context.first.id, "person")

    assert {:ok, job} =
             EnrichmentJobs.start(context.show.id, {:category, context.a.id}, %{
               context.a.id => "game"
             })

    items = EnrichmentJobs.get(context.show.id, job.id).items
    game_items = Enum.filter(items, &(&1.source in ["igdb-games", "game-trailers"]))
    assert length(game_items) == 2

    assert Enum.all?(
             game_items,
             &(&1.status == "skipped" and String.contains?(&1.error, "person"))
           )
  end

  test "confirmed provider identifiers reuse subjects without conflating movie and TV namespaces" do
    nominee = fn namespace ->
      image = %{
        "provider" => "TMDB",
        "source_id" => "TMDB:#{namespace}:42:poster",
        "source_url" => "https://www.themoviedb.org/#{namespace}/42",
        "image_url" => "https://image.tmdb.org/t/p/w500/poster42.jpg",
        "retrieved_at" => "2026-12-09T00:00:00Z"
      }

      build(:contestant,
        name: "Same title",
        sourced_achievements: [],
        sourced_image: image,
        image_url: image["image_url"]
      )
    end

    assert {:ok, _} =
             Entities.transaction(fn ->
               {movie, revision} = Entities.create_from(nominee.("movie"))
               {same_movie, same_revision} = Entities.create_from(nominee.("movie"))
               {tv, _} = Entities.create_from(nominee.("tv"))
               assert same_movie.id == movie.id
               assert same_revision.id == revision.id
               assert tv.id != movie.id
               suppressed = %Nomination{overrides: %{"image_url" => nil}}

               assert %{image_url: nil, sourced_image: nil} =
                        Entities.effective(suppressed, revision)

               overridden = %Nomination{
                 overrides: %{"image_url" => "https://example.com/custom.jpg"}
               }

               assert %{image_url: "https://example.com/custom.jpg", sourced_image: nil} =
                        Entities.effective(overridden, revision)
             end)
  end

  test "an explicit suppression added during fetching rejects stale approval", context do
    Application.put_env(:awards_voter, :youtube_search, Trailers)
    on_exit(fn -> Application.delete_env(:awards_voter, :youtube_search) end)

    assert {:ok, _} =
             EnrichmentJobs.start(context.show.id, :show, %{
               context.a.id => "game",
               context.b.id => "game"
             })

    item = EnrichmentJobs.claim()
    assert :ok = EnrichmentJobs.finish(item, EnrichmentJobs.perform(item))

    assert {:ok, _} =
             Entities.set_context(context.show.id, item.contestant_id, [], %{"youtube_url" => nil})

    assert {:error, message} =
             EnrichmentJobs.save_review(context.show.id, item.id, %{
               "contestant:#{item.contestant_id}:youtube_url" => "0"
             })

    assert message =~ "changed since fetching"
  end
end
