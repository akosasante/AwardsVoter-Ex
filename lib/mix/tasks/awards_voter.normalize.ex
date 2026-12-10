defmodule Mix.Tasks.AwardsVoter.Normalize do
  @moduledoc "Inspect, import and verify legacy data during the one-time relational transition."
  use Mix.Task

  @shortdoc "Check or import the saved test data into normalized storage"
  def run(args) do
    Mix.Task.run("app.config")
    {:ok, _} = Application.ensure_all_started(:ecto_sql)

    case AwardsVoter.Repo.start_link() do
      {:ok, _} -> :ok
      {:error, {:already_started, _}} -> :ok
    end

    case args do
      ["--check"] ->
        AwardsVoter.Context.LegacyData.report()
        |> Enum.sort()
        |> Enum.each(fn {key, value} -> Mix.shell().info("#{key}: #{value}") end)

      ["--apply"] ->
        case AwardsVoter.Context.LegacyData.import() do
          {:ok, counts} ->
            Mix.shell().info("Imported #{counts.shows} shows and #{counts.ballots} ballots.")

          {:error, reason} ->
            Mix.raise("Import stopped without saving changes: #{reason}")
        end

      ["--verify"] ->
        AwardsVoter.Context.LegacyData.verify!()
        |> Enum.each(fn {key, value} -> Mix.shell().info("#{key}: #{value}") end)

      _ ->
        Mix.raise(
          "Use --check for a read-only inspection or --apply after backing up and migrating the schema."
        )
    end
  end
end
