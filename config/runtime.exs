import Config

if config_env() == :prod do
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "SECRET_KEY_BASE must be set in production"

  host = System.get_env("PHX_HOST", "awards.akosua.xyz")
  origins = ["https://#{host}"]

  origins =
    case System.get_env("PHX_ADDITIONAL_ORIGIN") do
      nil -> origins
      origin -> [origin | origins]
    end

  config :awards_voter, AwardsVoter.Web.Endpoint,
    http: [port: String.to_integer(System.get_env("PORT", "4000"))],
    url: [host: host],
    check_origin: origins,
    secret_key_base: secret_key_base
end
