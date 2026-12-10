defmodule AwardsVoter.Context.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  def start(_type, _args) do
    web_children = [
      # Start the Telemetry supervisor
      AwardsVoter.Web.Telemetry,
      # Start the PubSub system
      {Phoenix.PubSub, name: AwardsVoter.PubSub},
      # Start the Endpoint (http/https)
      AwardsVoter.Web.Endpoint
      # Start a worker by calling: AwardsVoter.Worker.start_link(arg)
      # {AwardsVoter.Worker, arg}
    ]

    migrator =
      if Application.get_env(:awards_voter, :start_migrator, false) do
        [{Ecto.Migrator, repos: [AwardsVoter.Repo]}]
      else
        []
      end

    enrichment_children =
      if Application.get_env(:awards_voter, :start_enrichment_worker, true) do
        [
          {Task.Supervisor, name: AwardsVoter.EnrichmentTaskSupervisor},
          AwardsVoter.Context.EnrichmentWorker
        ]
      else
        []
      end

    children =
      [AwardsVoter.Repo, AwardsVoter.Context.MusicSearchCache] ++
        migrator ++ web_children ++ enrichment_children

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: AwardsVoter.Context.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  def config_change(changed, _new, removed) do
    AwardsVoter.Web.Endpoint.config_change(changed, removed)
    :ok
  end
end
