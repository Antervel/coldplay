defmodule Cara.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    :opentelemetry_logger_metadata.setup()
    OpentelemetryPhoenix.setup()
    OpentelemetryEcto.setup([:cara, :repo])

    children = [
      CaraWeb.Telemetry,
      Cara.Repo,
      {DNSCluster, query: Application.get_env(:cara, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Cara.PubSub},
      {Task.Supervisor, name: Cara.TaskSupervisor},
      Cara.Audit.PendingWrites,
      CaraWeb.Endpoint
    ]

    opts = [strategy: :one_for_one, name: Cara.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    CaraWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
