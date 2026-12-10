defmodule AwardsVoter.Context.IgdbAchievementsTest do
  use AwardsVoter.DataCase, async: false

  alias AwardsVoter.Context.IgdbAchievements

  test "searches candidates and distinguishes user and critic ratings" do
    request = fn
      :post, "https://id.twitch.tv/oauth2/token", _, body, _ ->
        assert URI.decode_query(body) == %{
                 "client_id" => "id",
                 "client_secret" => "secret",
                 "grant_type" => "client_credentials"
               }

        {:ok, 200, [], ~s({"access_token":"token"})}

      :post, "https://api.igdb.com/v4/games", headers, body, _ ->
        assert {"client-id", "id"} in headers
        assert {"authorization", "Bearer token"} in headers
        assert body =~ ~s(search "Game \\"deluxe\\"";)
        assert body =~ "limit 5;"

        {:ok, 200, [],
         Jason.encode!([
           %{
             "id" => 7,
             "name" => "Game",
             "url" => "https://www.igdb.com/games/game",
             "first_release_date" => 1_577_836_800,
             "platforms" => [%{"name" => "PC"}],
             "cover" => %{"image_id" => "co1abc"},
             "rating" => 88.25,
             "rating_count" => 10,
             "aggregated_rating" => 91.0,
             "aggregated_rating_count" => 4
           }
         ])}

      :post, "https://id.twitch.tv/oauth2/revoke", _, body, _ ->
        assert URI.decode_query(body) == %{"client_id" => "id", "token" => "token"}
        {:ok, 200, [], ""}
    end

    assert {:ok, [candidate]} =
             IgdbAchievements.fetch(~s(Game "deluxe"), "id", "secret", request, & &1.())

    assert candidate.description == "2020-01-01 · PC"
    assert candidate.note =~ "not Metacritic"

    assert candidate.image_url ==
             "https://images.igdb.com/igdb/image/upload/t_cover_big/co1abc.jpg"

    assert candidate.image_source["source_id"] == "IGDB:game:7:cover"
    assert Enum.map(candidate.facts, & &1["metric"]) == ["IGDB user rating", "IGDB critic rating"]

    assert Enum.map(candidate.facts, & &1["value"]) == [
             "88.3/100 (10 ratings)",
             "91.0/100 (4 ratings)"
           ]
  end

  test "reports missing credentials, failures, and unsafe candidates" do
    no_request = fn _, _, _, _, _ -> flunk("unexpected request") end
    assert {:error, message} = IgdbAchievements.fetch("Game", nil, nil, no_request, & &1.())
    assert message =~ "IGDB_CLIENT_ID"

    for {response, expected} <- [
          {{:ok, 429, [], ""}, "429"},
          {{:ok, 200, [],
            Jason.encode!([
              %{"id" => 1, "name" => "Game", "url" => "https://evil.test/games/game"}
            ])}, "invalid"},
          {{:ok, 200, [], ~s({"error":"bad"})}, "unexpected"}
        ] do
      request = fn
        :post, "https://id.twitch.tv/oauth2/token", _, _, _ ->
          {:ok, 200, [], ~s({"access_token":"token"})}

        :post, "https://api.igdb.com/v4/games", _, _, _ ->
          response

        :post, "https://id.twitch.tv/oauth2/revoke", _, _, _ ->
          {:ok, 200, [], ""}
      end

      assert {:error, message} = IgdbAchievements.fetch("Game", "id", "secret", request, & &1.())
      assert message =~ expected
    end
  end

  test "preserves a provider retry deadline" do
    request = fn
      :post, "https://id.twitch.tv/oauth2/token", _, _, _ ->
        {:ok, 200, [], ~s({"access_token":"token"})}

      :post, "https://api.igdb.com/v4/games", _, _, _ ->
        {:ok, 429, [{"retry-after", "75"}], ""}

      :post, "https://id.twitch.tv/oauth2/revoke", _, _, _ ->
        {:ok, 200, [], ""}
    end

    assert {:error, %{message: message, retry_after: 75}} =
             IgdbAchievements.fetch("Game", "id", "secret", request, & &1.())

    assert message =~ "429"
  end

  test "retries empty searches using the game title and explains the fallback" do
    for {nominee, title} <- [
          {"007 First Light – IO Interactive", "007 First Light"},
          {"Phantom Blade Zero — S-Game", "Phantom Blade Zero"},
          {"Control Resonant - Remedy Entertainment", "Control Resonant"},
          {"Patrick Gibson as James Bond – 007 First Light", "007 First Light"}
        ] do
      request = fn
        :post, "https://id.twitch.tv/oauth2/token", _, _, _ ->
          {:ok, 200, [], ~s({"access_token":"token"})}

        :post, "https://api.igdb.com/v4/games", _, body, _ ->
          cond do
            String.starts_with?(body, "search #{Jason.encode!(nominee)};") ->
              send(self(), :full_search)
              {:ok, 200, [], "[]"}

            String.starts_with?(body, "search #{Jason.encode!(title)};") ->
              send(self(), :fallback_search)

              {:ok, 200, [],
               Jason.encode!([
                 %{"id" => 1, "name" => title, "url" => "https://www.igdb.com/games/example"}
               ])}

            true ->
              flunk("Unexpected search")
          end

        :post, "https://id.twitch.tv/oauth2/revoke", _, _, _ ->
          {:ok, 200, [], ""}
      end

      assert {:ok, [candidate]} =
               IgdbAchievements.fetch(nominee, "id", "secret", request, & &1.())

      assert candidate.name == title
      assert candidate.note =~ "searched \"#{title}\""
      assert_receive :full_search
      assert_receive :fallback_search
      refute_receive :fallback_search
    end
  end

  test "does not retry successful searches, provider errors, or titles without a credit separator" do
    for {title, response} <- [
          {"Game – Studio",
           {:ok, 200, [], ~s([{"id":1,"name":"Game","url":"https://www.igdb.com/games/game"}])}},
          {"Game – Studio", {:ok, 429, [], ""}},
          {"Spider-Man", {:ok, 200, [], "[]"}}
        ] do
      request = fn
        :post, "https://id.twitch.tv/oauth2/token", _, _, _ ->
          {:ok, 200, [], ~s({"access_token":"token"})}

        :post, "https://api.igdb.com/v4/games", _, _, _ ->
          send(self(), :search)
          response

        :post, "https://id.twitch.tv/oauth2/revoke", _, _, _ ->
          {:ok, 200, [], ""}
      end

      IgdbAchievements.fetch(title, "id", "secret", request, & &1.())
      assert_receive :search
      refute_receive :search
    end
  end

  test "database-coordinated requests are serialized and spaced" do
    parent = self()

    1..3
    |> Task.async_stream(
      fn _ ->
        Ecto.Adapters.SQL.Sandbox.unboxed_run(AwardsVoter.Repo, fn ->
          IgdbAchievements.limited_request(fn ->
            send(parent, {:request_at, System.monotonic_time(:millisecond)})
            :ok
          end)
        end)
      end,
      max_concurrency: 3,
      timeout: 10_000
    )
    |> Enum.each(fn result -> assert result == {:ok, :ok} end)

    times =
      for _ <- 1..3,
          do:
            (
              assert_receive {:request_at, time}
              time
            )

    assert Enum.chunk_every(times, 2, 1, :discard) |> Enum.all?(fn [a, b] -> b - a >= 350 end)
  end
end
