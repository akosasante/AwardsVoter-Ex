defmodule AwardsVoter.Context.Tables.ShowTable do
  @moduledoc """
  Manages persistence of award show data.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias AwardsVoter.Context.Models.Show
  alias AwardsVoter.Repo

  @primary_key {:id, :string, autogenerate: false}
  schema "shows" do
    embeds_one :data, Show, on_replace: :update
  end

  @type show_tuple :: {id :: String.t(), show :: Show.t()}

  @spec all() :: list(Show.t())
  def all, do: Enum.map(Repo.all(__MODULE__), & &1.data)

  @spec get(String.t()) :: Show.t() | :not_found
  def get(key) do
    case Repo.get(__MODULE__, key) do
      nil -> :not_found
      record -> record.data
    end
  end

  @spec save(nonempty_list(show_tuple())) :: :ok
  def save(shows) do
    Repo.transaction(fn ->
      Enum.each(shows, fn {id, show} ->
        %__MODULE__{id: id}
        |> change()
        |> put_embed(:data, show)
        |> Repo.insert!(on_conflict: {:replace, [:data]}, conflict_target: :id)
      end)
    end)
    |> case do
      {:ok, _} ->
        Enum.each(shows, fn {id, _show} ->
          AwardsVoter.Web.Endpoint.broadcast!("show:#{id}", "show_access_changed", %{})
        end)

        :ok
      {:error, reason} -> raise "Failed to save shows: #{inspect(reason)}"
    end
  end

  @spec delete(String.t()) :: :ok
  def delete(key) do
    import Ecto.Query
    Repo.delete_all(from record in __MODULE__, where: record.id == ^key)
    AwardsVoter.Web.Endpoint.broadcast!("show:#{key}", "show_access_changed", %{})
    :ok
  end
end
