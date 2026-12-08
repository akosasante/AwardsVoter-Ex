defmodule AwardsVoter.Web.PublicShowAccess do
  @moduledoc false

  import Phoenix.LiveView
  alias AwardsVoter.Context.{Admin, Ballots}
  alias AwardsVoter.Context.Models.{Ballot, Show}

  def on_mount(mode, params, _session, socket) do
    with {:ok, ids} <- show_ids(params, mode),
         true <- allowed?(ids, mode) do
      if connected?(socket) do
        Enum.each(ids, &AwardsVoter.Web.Endpoint.subscribe("show:#{&1}"))
      end

      socket =
        socket
        |> attach_hook(:public_show_event, :handle_event, fn _, _, socket ->
          authorize(socket, ids, mode)
        end)
        |> attach_hook(:public_show_params, :handle_params, fn _, _, socket ->
          authorize(socket, ids, mode)
        end)
        |> attach_hook(:public_show_change, :handle_info, fn
          %Phoenix.Socket.Broadcast{event: "show_access_changed"}, socket ->
            {:halt, refresh_access(socket, ids, mode)}

          _, socket ->
            {:cont, socket}
        end)

      {:cont, socket}
    else
      _ -> {:halt, unavailable(socket)}
    end
  end

  defp refresh_access(socket, ids, mode) do
    if allowed?(ids, mode), do: socket, else: unavailable(socket)
  end

  defp authorize(socket, ids, mode) do
    if allowed?(ids, mode), do: {:cont, socket}, else: {:halt, unavailable(socket)}
  end

  defp unavailable(socket) do
    socket
    |> put_flash(:error, "This show or ballot is unavailable.")
    |> redirect(to: "/")
  end

  defp allowed?(ids, mode) do
    Enum.all?(ids, fn id ->
      case Admin.get_show_by_id(id) do
        %Show{published?: true, voting_enabled?: voting} ->
          mode not in [:vote, :ballot_vote] or voting

        _ ->
          false
      end
    end)
  end

  defp show_ids(%{"first_ballot" => first, "second_ballot" => second}, _) do
    with {:ok, first_id} <- ballot_show(first),
         {:ok, second_id} <- ballot_show(second) do
      {:ok, Enum.uniq([first_id, second_id])}
    end
  end

  defp show_ids(%{"show_id" => id}, _), do: {:ok, [id]}

  defp show_ids(%{"id" => id}, :ballot_vote), do: ballot_ids(id)
  defp show_ids(%{"id" => id}, _), do: {:ok, [id]}
  defp show_ids(_, _), do: :error

  defp ballot_ids(id) do
    with {:ok, show_id} <- ballot_show(id), do: {:ok, [show_id]}
  end

  defp ballot_show(id) do
    case Ballots.get_ballot(id) do
      %Ballot{show_id: show_id} -> {:ok, show_id}
      _ -> :error
    end
  end
end
