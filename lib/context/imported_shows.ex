defmodule AwardsVoter.Context.ImportedShows do
  @moduledoc false

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Repo
  require Logger

  def possible_matches(source, shows) do
    Enum.filter(shows, fn show ->
      name = String.downcase(show.name)
      family = String.downcase(source.family)

      name == String.downcase(source.name) or
        (String.contains?(name, family) and String.contains?(name, source.year)) or
        (is_binary(show.description) and String.contains?(show.description, source.url))
    end)
  end

  def create(_key, preview, name, air_datetime, selected)
      when is_binary(name) and is_binary(air_datetime) and is_list(selected) do
    categories = Enum.filter(preview.categories, &(&1.name in selected and not &1.pending))
    available = Enum.map(categories, & &1.name)

    cond do
      String.trim(name) == "" ->
        {:error, "Enter a show name."}

      categories == [] ->
        {:error, "Select at least one available category."}

      not valid_selection?(selected, available) ->
        {:error, "Invalid category selection. Please review the nominations again."}

      not valid_air_datetime?(air_datetime) ->
        {:error, "Enter a valid UTC air time, or leave it blank."}

      true ->
        save(preview, name, air_datetime, categories)
    end
  end

  def create(_, _, _, _, _),
    do: {:error, "Invalid show details. Please review the nominations again."}

  defp valid_selection?(selected, available) do
    length(Enum.uniq(selected)) == length(selected) and Enum.all?(selected, &(&1 in available))
  end

  defp save(preview, name, air_datetime, categories) do
    result =
      Repo.transaction(fn ->
        Repo.query!("SELECT pg_advisory_xact_lock(hashtext($1))", ["awardsvoter-import"])
        existing = Admin.get_all_shows()

        if possible_matches(preview.source, existing) != [] or
             Enum.any?(
               existing,
               &(String.downcase(&1.name) == String.downcase(String.trim(name)))
             ) do
          Repo.rollback(:duplicate)
        end

        case Admin.create_show(show_attrs(preview, name, air_datetime, categories)) do
          %Show{} = show -> show
          error -> Repo.rollback({:invalid_show, error})
        end
      end)

    case result do
      {:ok, show} ->
        {:ok, show}

      {:error, :duplicate} ->
        {:error,
         "A possible matching show already exists. Compare it before importing; no changes were made."}

      {:error, reason} ->
        Logger.error("Failed to create imported show: #{inspect(reason)}")
        {:error, "The show could not be saved. No changes were made."}
    end
  end

  defp show_attrs(preview, name, air_datetime, categories) do
    %{
      "name" => String.trim(name),
      "family" => preview.source.family,
      "air_datetime" => if(air_datetime == "", do: nil, else: air_datetime),
      "voting_enabled?" => false,
      "description" =>
        "Nomination data from Wikipedia contributors: #{preview.source.url} " <>
          "(retrieved #{DateTime.to_iso8601(preview.fetched_at)}). " <>
          "Wikipedia content is available under CC BY-SA: https://creativecommons.org/licenses/by-sa/4.0/.",
      "categories" =>
        Enum.map(categories, fn category ->
          %{
            "name" => category.name,
            "contestants" =>
              Enum.map(category.contestants, fn contestant ->
                %{"name" => contestant.name, "description" => contestant.description}
              end)
          }
        end)
    }
  end

  defp valid_air_datetime?(""), do: true

  defp valid_air_datetime?(value) do
    case DateTime.from_iso8601(value <> ":00Z") do
      {:ok, _, 0} -> true
      _ -> false
    end
  end
end
