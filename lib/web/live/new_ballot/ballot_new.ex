defmodule AwardsVoter.Web.BallotNew do
  use AwardsVoter.Web, :live_view
  on_mount {AwardsVoter.Web.PublicShowAccess, :vote}

  alias AwardsVoter.Context.Admin
  alias AwardsVoter.Context.Ballots
  alias AwardsVoter.Context.Models.Ballot
  alias AwardsVoter.Web.Router.Helpers, as: Routes

  require Logger

  def render(assigns) do
    AwardsVoter.Web.BallotView.render("new_ballot.html", assigns)
  end

  def mount(%{"show_id" => show_id}, _session, socket) do
    socket = assign_new(socket, :show, fn -> Admin.get_show_by_id(show_id) end)
    socket = assign_new(socket, :ballot_changeset, fn -> Ballots.new_ballot() end)
    {:ok, socket}
  end

  def handle_event(
        "submit_new_ballot",
        %{
          "ballot_voter" => ballot_name,
          "userId" => user_id,
          "go_to_view" => redirect_to_view_ballot,
          "email" => email
        },
        %{assigns: %{show: show}} = socket
      ) do
    result =
      Ballots.with_open_show(show.id, fn _show ->
        find_or_create_ballot(user_id, show.id, ballot_name, email)
      end)

    case result do
      {:ok, {ballot_type, %Ballot{} = ballot}} ->
        flash =
          case ballot_type do
            :new -> "Ballot created successfully."
            :existing -> "Existing ballot opened."
          end

        socket = put_flash(socket, :info, flash)

        socket =
          if redirect_to_view_ballot do
            redirect(socket, to: Routes.ballot_path(socket, :get_ballot, ballot.id))
          else
            push_navigate(socket,
              to: Routes.live_path(socket, AwardsVoter.Web.BallotEdit, ballot.id)
            )
          end

        {:noreply, socket}

      {:error, :voting_unavailable} ->
        {:noreply, socket |> put_flash(:error, "Voting is unavailable.") |> redirect(to: "/")}

      {:ok, {_type, error}} ->
        Logger.error("Error creating ballot: #{inspect(error)}")
        {:noreply, put_flash(socket, :error, "Couldn't create ballot.")}
    end
  end

  def handle_event(
        "submit_new_ballot",
        %{"errorMessage" => errMessage, "errorCode" => errCode},
        socket
      ) do
    Logger.error("Error when submitting a new ballot: code=#{errCode} message=#{errMessage}")

    socket =
      socket
      |> put_flash(:error, errMessage)

    {:noreply, socket}
  end

  defp find_or_create_ballot(user_id, show_id, ballot_name, email) do
    case Ballots.find_ballot_by_voter_and_show(user_id, show_id) do
      nil ->
        name = if String.length(ballot_name) > 0, do: ballot_name, else: email

        {:new,
         Ballots.create_ballot(%{"voter" => user_id, "show_id" => show_id, "ballot_name" => name})}

      ballot ->
        if String.length(ballot_name) > 0 do
          Ballots.save_ballot(%Ballot{ballot | ballot_name: ballot_name})
        end

        {:existing, ballot}
    end
  end
end
