defmodule AwardsVoter.Repo.Migrations.CreateShowsAndBallots do
  use Ecto.Migration

  def change do
    create table(:shows, primary_key: false) do
      add(:id, :string, primary_key: true)
      add(:data, :map, null: false)
    end

    create table(:ballots, primary_key: false) do
      add(:id, :string, primary_key: true)
      add(:voter, :string)
      add(:show_id, :string)
      add(:data, :map, null: false)
    end

    create(index(:ballots, [:voter]))
    create(index(:ballots, [:show_id]))
  end
end
