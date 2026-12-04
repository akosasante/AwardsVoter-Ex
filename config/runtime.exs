import Config

if config_env() == :prod do
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise "SECRET_KEY_BASE must be set in production"

  config :awards_voter, AwardsVoter.Web.Endpoint,
    http: [port: String.to_integer(System.get_env("PORT", "4000"))],
    url: [host: System.get_env("PHX_HOST", "awards.akosua.xyz")],
    secret_key_base: secret_key_base
end
