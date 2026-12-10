defmodule AwardsVoter.Context.EnrichmentCache do
  @moduledoc false

  alias AwardsVoter.Repo

  @ttl_seconds 86_400
  @limit 1_000

  def get(key) do
    hash = hash(key)

    case Repo.query!(
           "SELECT value FROM enrichment_cache WHERE key = $1 AND expires_at > now()",
           [hash]
         ).rows do
      [[value]] -> {:ok, :erlang.binary_to_term(value, [:safe])}
      [] -> :miss
    end
  end

  def put(key, value) do
    {:ok, _} =
      Repo.transaction(fn ->
        Repo.query!(
          """
          INSERT INTO enrichment_cache (key, value, expires_at, inserted_at)
          VALUES ($1, $2, now() + $3 * interval '1 second', now())
          ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value,
            expires_at = EXCLUDED.expires_at, inserted_at = EXCLUDED.inserted_at
          """,
          [hash(key), :erlang.term_to_binary(value), @ttl_seconds]
        )

        Repo.query!(
          """
          DELETE FROM enrichment_cache WHERE expires_at <= now() OR key IN
            (SELECT key FROM enrichment_cache ORDER BY inserted_at DESC OFFSET $1)
          """,
          [@limit]
        )
      end)

    :ok
  end

  defp hash(key), do: :crypto.hash(:sha256, :erlang.term_to_binary(key))
end
