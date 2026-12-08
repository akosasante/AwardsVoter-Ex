defmodule AwardsVoter.Context.Models.ContestantTest do
  use AwardsVoter.DataCase

  alias AwardsVoter.Context.Models.Contestant

  describe "Contestant.changeset/2" do
    test "should return valid changeset if params are valid" do
      cs = Contestant.changeset(%Contestant{}, params_for(:contestant))

      assert cs.valid?
      assert %Ecto.Changeset{} = cs
    end

    test "should return errors if the required params are not provided" do
      contestant = params_for(:contestant) |> Map.update!(:name, fn _ -> nil end)
      cs = Contestant.changeset(%Contestant{}, contestant)

      refute cs.valid?
      assert errors_on(cs) == %{name: ["can't be blank"]}
    end

    test "rejects malformed or unsafe sourced achievements" do
      fact = %{
        "provider" => "TMDB",
        "metric" => "Rating",
        "value" => "7/10",
        "source_url" => "https://www.themoviedb.org/movie/1",
        "source_id" => "TMDB:movie:1:rating",
        "retrieved_at" => "2026-12-07T00:00:00Z"
      }

      assert Contestant.changeset(%Contestant{}, %{name: "Film", sourced_achievements: [fact]}).valid?

      for invalid <- [
            Map.put(fact, "value", %{}),
            Map.put(fact, "source_url", "https://evil.test/movie/1")
          ] do
        cs = Contestant.changeset(%Contestant{}, %{name: "Film", sourced_achievements: [invalid]})
        refute cs.valid?

        assert errors_on(cs) == %{
                 sourced_achievements: ["contains an invalid sourced achievement"]
               }
      end
    end

    test "validates sourced image metadata and rejects unsupported image URLs" do
      image = %{
        "provider" => "TMDB",
        "source_id" => "TMDB:movie:1:poster",
        "source_url" => "https://www.themoviedb.org/movie/1",
        "image_url" => "https://image.tmdb.org/t/p/w500/poster.jpg",
        "retrieved_at" => "2026-12-07T00:00:00Z",
        "attribution" => "TMDB poster"
      }

      assert Contestant.changeset(%Contestant{}, %{name: "Film", sourced_image: image}).valid?

      for invalid <- [
            Map.put(image, "provider", "Other"),
            Map.put(image, "image_url", "http://image.tmdb.org/t/p/w500/poster.jpg"),
            Map.put(image, "image_url", "https://evil.test/poster.jpg")
          ] do
        cs = Contestant.changeset(%Contestant{}, %{name: "Film", sourced_image: invalid})
        refute cs.valid?
      end

      contestant = %Contestant{
        name: "Film",
        image_url: "https://old.test/image.jpg",
        sourced_image: image
      }

      assert {:ok, changed} =
               Contestant.update(contestant, %{image_url: "https://manual.test/image.jpg"})

      assert changed.sourced_image == nil

      assert {:ok, cleared} = Contestant.update(contestant, %{image_url: ""})
      assert cleared.image_url == nil
      assert cleared.sourced_image == nil
    end
  end

  describe "Contestant.create/2" do
    test "returns applied changes if changeset is valid" do
      params = params_for(:contestant)
      assert {:ok, contestant} = Contestant.create(params)
      assert contestant.name == params.name
    end

    test "returns changeset errors if changeset is invalid" do
      contestant = params_for(:contestant) |> Map.update!(:name, fn _ -> nil end)

      assert {:errors, cs} = Contestant.create(contestant)
      refute cs.valid?
      assert cs.action == :create
      assert errors_on(cs) == %{name: ["can't be blank"]}
    end
  end

  describe "Contestant.update/2" do
    test "clears an unchanged example label when the music URL changes" do
      contestant =
        build(:contestant,
          music_url: "https://music.apple.com/us/song/old/1",
          music_label: "Old song - Artist"
        )

      assert {:ok, updated} =
               Contestant.update(contestant, %{
                 music_url: "https://music.apple.com/us/artist/artist/2",
                 music_label: contestant.music_label
               })

      assert updated.music_label == nil

      assert {:ok, updated} =
               Contestant.update(contestant, %{
                 music_url: "https://music.apple.com/us/song/new/3",
                 music_label: "New song - Artist"
               })

      assert updated.music_label == "New song - Artist"
    end

    test "returns applied changes if changeset is valid" do
      orig_contestant = build(:contestant)
      updated_contestant = %{orig_contestant | name: "Updated Contestant"} |> Map.from_struct()

      assert {:ok, contestant} = Contestant.update(orig_contestant, updated_contestant)
      assert ^contestant = struct!(%Contestant{}, updated_contestant)
    end

    test "returns changeset errors if changeset is invalid" do
      orig_contestant = build(:contestant)
      updated_contestant = %{orig_contestant | name: nil} |> Map.from_struct()

      assert {:errors, cs} = Contestant.update(orig_contestant, updated_contestant)
      refute cs.valid?
      assert cs.action == :update
      assert errors_on(cs) == %{name: ["can't be blank"]}
    end
  end
end
