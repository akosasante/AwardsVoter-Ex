defmodule AwardsVoter.Context.Models.Show do
  @moduledoc """
    Schema for the show model and any methods for directly transforming/getting data from the model
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias __MODULE__
  alias AwardsVoter.Context.Models.Category
  alias Ecto.Changeset

  @subject_tags ["TV", "Film", "Video Games", "Books", "Music"]

  @primary_key {:id, :binary_id, autogenerate: false}

  @type t :: %__MODULE__{
          id: String.t() | nil,
          name: String.t() | nil,
          family: String.t() | nil,
          subject_tags: list(String.t()),
          description: String.t() | nil,
          air_datetime: String.t() | nil,
          categories: list(Category.t()),
          voting_enabled?: boolean,
          published?: boolean
        }
  @type change_result :: {:ok, Show.t()} | {:errors, Changeset.t()}

  embedded_schema do
    field :name, :string
    field :family, :string
    field :subject_tags, {:array, :string}, default: []
    field :description, :string
    field :air_datetime, :string
    field :voting_enabled?, :boolean, default: false
    field :published?, :boolean, default: false
    embeds_many :categories, Category, on_replace: :delete
  end

  @spec changeset(Show.t(), map()) :: Ecto.Changeset.t()
  def changeset(show, attrs) do
    show
    |> cast(attrs, [
      :id,
      :name,
      :family,
      :subject_tags,
      :description,
      :air_datetime,
      :voting_enabled?,
      :published?
    ])
    |> validate_required([:name])
    |> validate_change(:air_datetime, fn :air_datetime, value ->
      case DateTime.from_iso8601(value <> ":00Z") do
        {:ok, _, 0} -> []
        _ -> [air_datetime: "must be a valid UTC date and time"]
      end
    end)
    |> validate_change(:subject_tags, fn :subject_tags, tags ->
      if Enum.all?(tags, &(&1 in @subject_tags)) and length(tags) == length(Enum.uniq(tags)),
        do: [],
        else: [subject_tags: "contains an unsupported or duplicate tag"]
    end)
    |> cast_embed(:categories)
  end

  def subject_tags, do: @subject_tags

  def suggested_subject_tags(%Show{family: "Game Awards"}), do: ["Video Games"]
  def suggested_subject_tags(%Show{family: "Grammy"}), do: ["Music"]
  def suggested_subject_tags(%Show{}), do: []

  @spec to_changeset(Show.t()) :: Changeset.t()
  def to_changeset(%Show{} = show) do
    Show.changeset(show, %{})
  end

  @spec create(map()) :: change_result()
  def create(attrs \\ %{}) do
    cs = Show.changeset(%Show{}, attrs)

    if cs.valid? do
      {:ok, Changeset.apply_changes(cs)}
    else
      cs = %{cs | action: :create}
      {:errors, cs}
    end
  end

  @spec update(Show.t(), map()) :: change_result()
  def update(%Show{} = orig_show, attrs) do
    cs = Show.changeset(orig_show, attrs)

    if cs.valid? do
      {:ok, Changeset.apply_changes(cs)}
    else
      cs = %{cs | action: :update}
      {:errors, cs}
    end
  end

  def add_id(%Show{} = show) do
    categories =
      Enum.map(show.categories, fn category ->
        contestants = Enum.map(category.contestants, &%{&1 | id: &1.id || Ecto.UUID.generate()})

        winner =
          if category.winner,
            do:
              Enum.find(
                contestants,
                &if(category.winner.id,
                  do: &1.id == category.winner.id,
                  else: &1.name == category.winner.name
                )
              )

        %{
          category
          | id: category.id || Ecto.UUID.generate(),
            contestants: contestants,
            winner: winner
        }
      end)

    %{show | id: show.id || Ecto.UUID.generate(), categories: categories}
  end

  def to_map(%Show{} = show) do
    if Enum.empty?(show.categories) do
      Map.from_struct(show)
    else
      category_maps = Enum.map(show.categories, &Category.to_map/1)

      show
      |> Map.put(:categories, category_maps)
      |> Map.from_struct()
    end
  end
end
